// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI
import Combine

@MainActor final class ShelfModel: ObservableObject {
    @Published var index = FamilyCatalog() {
        didSet {
            cachedNotes = nil
            guard cachedResults != nil || cachedSummary != nil else { return }
            let changed = oldValue.tapes != index.tapes
            if changed { cachedSummary = nil }
            if changed || oldValue.sort != index.sort || oldValue.groupEras != index.groupEras { cachedResults = nil }
        }
    }
    @Published var entries = [UUID:ShelfEntry]() { didSet { cachedResults = nil; cachedNotes = nil } }
    @Published var search = "" { didSet { if oldValue != search { cachedResults = nil } } }
    @Published var filter = ShelfFilter.all { didSet { if oldValue != filter { cachedResults = nil } } }
    @Published var notice: String?
    @Published var progress: String?
    private(set) var exportClips = Set<UUID>()
    @Published var latest: URL?
    @Published var loading = false
    @Published var checking = false
    @Published var blocked = false
    @Published var inReview = false
    @Published private(set) var reviewDraft = ReviewDraft()
    #if PREVIEW_TEST
    var rehearsalSeed: ((ReviewDesk,TakeLink) -> Void)?
    #endif
    @Published var transferring = false
    @Published var picks = Set<UUID>()
    @Published private(set) var previousIndex: UUID?
    let player = FamilyPlayer()
    private var listeners = Set<AnyCancellable>()
    private var pending = [(URL,URL?,Bool)]()
    private var locations = [URL]()
    private var afterShelfWrites: (() -> Void)?
    private var saveFailed = false
    // An idle interface alone doesn't mean the last recording is filed.
    var archiveSaved: Bool {
        booted && !saveFailed && !busy && pending.isEmpty && locations.isEmpty &&
            afterShelfWrites == nil && previousIndex == nil
    }
    private let store: CatalogStore
    let screen: Screen
    let movies: URL
    var live: () -> Void = {}
    var current: TapeCard? { index.tapes.first { $0.id == index.selected } }
    var take: TakeLink? {
        current?.takes.first { $0.id == index.focused } ?? current?.takes.first
    }
    var ready: ShelfEntry? { take.flatMap { entries[$0.id] } }
    // Both the inspector and retained AppKit shortcuts ask for the same
    // sorted snapshot. A bookmark edit or a file rescan invalidates it.
    private var cachedNotes: [RibbonNote]?
    var reviewNotes: [RibbonNote] {
        if let cachedNotes { return cachedNotes }
        guard let clip = take else { return [] }
        let notes = RibbonNote.list(clip,entries[clip.id]?.session)
        cachedNotes = notes
        return notes
    }
    func footprint(for tape: TapeCard) -> RecordingFootprint {
        RecordingFootprint.total(tape.takes.map { entries[$0.id]?.footprint })
    }
    private var cachedResults: ShelfResults?
    private var cachedSummary: ArchiveSummary?
    var summary: ArchiveSummary {
        if let cachedSummary { return cachedSummary }
        let current = ArchiveSummary(index.tapes)
        cachedSummary = current
        return current
    }
    var results: ShelfResults {
        if let cachedResults { return cachedResults }
        let current = ShelfResults(index,entries:entries,search:search,filter:filter)
        cachedResults = current
        return current
    }
    var visible: [TapeCard] { results.cards }
    var busy: Bool { progress != nil || loading || checking }
    var fileBusy: Bool { busy || transferring || blocked }
    private var booted = false

    init(screen: Screen, store: CatalogStore = .personal, movies: URL? = nil) {
        self.screen = screen
        self.store = store
        self.movies = movies ?? FileManager.default.urls(for:.moviesDirectory,in:.userDomainMask)[0]
        self.player.live = screen
        screen.titleOnShelf = { [weak self] clip in
            guard let self, let (index,_) = self.index.positions(clip) else { return nil }
            return self.index.tapes[index].label.name
        }
        screen.nameOnShelf = { [weak self] clip,title in
            guard let self else { return "Archive is closed." }
            let success = self.change { book in
                guard let (index,_) = book.positions(clip) else {
                    throw ArchiveError("Use Add Recording in Archive to locate this tape.")
                }
                book.tapes[index].label.name = title.trimmingCharacters(in:.whitespacesAndNewlines)
                try book.tapes[index].label.validate()
            }
            return success ? nil : self.notice ?? "Couldn’t save the tape label."
        }
        screen.$capture.map { $0?.done == false }.removeDuplicates()
            .sink { [weak self] value in
                self?.transferring = value
                if value { self?.player.pause() }
            }.store(in:&listeners)
        screen.$backgroundWork.map { $0 != nil }.removeDuplicates()
            .sink { [weak self] value in self?.blocked = value }.store(in:&listeners)
    }

    func boot() {
        guard !booted, !busy else { return }
        booted = true
        refresh(fromDisk:true)
    }

    private func settle() {
        if !busy, booted, !locations.isEmpty {
            let roots = locations
            locations.removeAll()
            for root in roots { remember(root) }
        }
        if let action = pending.first, !busy {
            pending.removeFirst()
            receive(action.0,copy:action.1,open:action.2)
        }
        if !busy, let finished = afterShelfWrites {
            afterShelfWrites = nil
            finishForQuit(finished)
        }
    }

    // Called after the recorder, export and still-save guards. Let the
    // current scan, queued roots and new-take registrations commit in order.
    // Snapshot the final layout only after their catalog revisions arrive.
    func finishForQuit(_ completion: @escaping () -> Void) {
        guard !busy else { afterShelfWrites = completion; return }
        guard booted, !index.tapes.isEmpty else { completion(); return }
        let db = store, snapshot = index
        loading = true
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { try db.commit(snapshot) }
            DispatchQueue.main.async { [self] in
                loading = false
                switch result {
                case .success(let committed): index = committed
                case .failure(let issue):
                    saveFailed = true
                    notice = issue.localizedDescription
                }
                // A just-finished take can arrive while the final layout
                // is being saved. Let it merge before replying to Quit.
                if !pending.isEmpty || !locations.isEmpty {
                    afterShelfWrites = completion
                    settle()
                } else { completion() }
            }
        }
    }

    // Keep the new destination discoverable even if capture never finalizes.
    // A catalog commit can sync two files. Serialize it with ordinary shelf
    // edits but leave the recording, status and navigation threads free.
    func remember(_ root: URL,
                  commit: @escaping @Sendable (CatalogStore,FamilyCatalog) throws -> FamilyCatalog = { try $0.commit($1) }) {
        let path = root.standardizedFileURL.path
        guard path != movies.standardizedFileURL.path, !index.roots.contains(path) else { return }
        guard !busy, booted else { if !locations.contains(root) { locations.append(root) }; return }
        let db = store, original = index
        loading = true
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result {
                var proposed = original
                proposed.roots.append(path)
                return try commit(db,proposed)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loading = false
                defer { self.settle() }
                switch result {
                case .success(let committed):
                    // Sorting, layout and focus may have moved during fsync.
                    guard self.index.revision == original.revision else { return }
                    var merged = self.index
                    merged.roots = committed.roots
                    merged.revision = committed.revision
                    self.index = merged
                case .failure(let error):
                    self.saveFailed = true
                    self.notice = error.localizedDescription
                }
            }
        }
    }

    func restoreIndex() {
        guard let revision = previousIndex, !fileBusy else { return }
        do {
            _ = try store.restorePrevious(matching:revision)
            previousIndex = nil
            refresh(fromDisk:true)
        } catch { notice = error.localizedDescription }
    }

    func revealIndex() {
        NSWorkspace.shared.activateFileViewerSelecting([store.index])
    }

    func receive(_ folder: URL, copy: URL? = nil, open: Bool = false) {
        if busy { pending.append((folder,copy,open)); return }
        refresh(specific:[folder],copy:copy,open:open)
    }

    func refresh(fromDisk: Bool = false, specific: [URL] = [], copy: URL? = nil, open: Bool = false, addRoot: URL? = nil) {
        guard !busy else { return }
        loading = true
        let ignore = screen.hasCapture ? screen.capture?.folder : nil
        let snapshot = index
        let readIndex = fromDisk || !booted
        let root = movies
        let db = store
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result: Result<ShelfSnapshot,Error> = Result {
                var old = readIndex ? try db.load() : snapshot
                if let new = addRoot?.standardizedFileURL, !old.roots.contains(new.path), new.path != root.path {
                    _ = try LocalStore.free(new)
                    old.roots.append(new.path)
                }
                var refreshed = CatalogStore.refresh(old,roots:[root],specific:specific,exclude:ignore)
                if let url = specific.first, let item = try? ArchiveSession.read(url),
                   let (i,j) = refreshed.catalog.positions(item.id) {
                    let mapped = refreshed.catalog.tapes[i].takes[j]
                    if open {
                        refreshed.catalog.selected = refreshed.catalog.tapes[i].id
                        refreshed.catalog.focused = item.id
                    }
                    if let copy, mapped.path == url.standardizedFileURL.path, CatalogStore.playbackLog(copy,for:item) != nil {
                        try refreshed.catalog.edit(item.id) { $0.viewingCopy = copy.path }
                        refreshed.entries[item.id]?.copy = copy
                        refreshed.entries[item.id]?.viewingCopyBytes = RecordingFootprint.viewingCopyBytes(copy)
                    }
                }
                if !refreshed.catalog.tapes.isEmpty || !refreshed.catalog.roots.isEmpty {
                    refreshed.catalog = try db.commit(refreshed.catalog)
                }
                return refreshed
            }
            let rescue = Self.rescueRevision(after:result,readIndex:readIndex,store:db)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.loading = false
                switch result {
                case let .failure(error):
                    self.saveFailed = true
                    self.notice = error.localizedDescription
                    if readIndex {
                        self.booted = false
                        self.previousIndex = rescue
                    }
                case let .success(data):
                    self.booted = true
                    self.previousIndex = nil
                    self.index = data.catalog
                    self.entries = data.entries
                    self.notice = data.notes.isEmpty ? nil : data.notes.prefix(2).joined(separator:" ")
                    if open, let url = specific.first,
                       self.take?.folder.standardizedFileURL.path == url.standardizedFileURL.path {
                        self.search = ""
                        self.filter = .all
                        self.picks = []
                        self.inReview = self.current != nil
                    }
                    if self.inReview { self.bindPlayer() }
                }
                self.settle()
            }
        }
    }

    private nonisolated static func rescueRevision(after result: Result<ShelfSnapshot,Error>,readIndex: Bool,
                                                   store: CatalogStore) -> UUID? {
        guard readIndex, case .failure = result, (try? store.load()) == nil else { return nil }
        return (try? store.previous())?.revision
    }

    func persist() {
        guard booted, !busy, !index.tapes.isEmpty else { return }
        do { index = try store.commit(index) } catch { notice = error.localizedDescription }
    }

    @discardableResult
    func change(_ update: (inout FamilyCatalog) throws -> Void) -> Bool {
        guard !busy, booted else { notice = "Wait for the shelf to finish loading."; return false }
        do {
            var next = index
            try update(&next)
            index = try store.commit(next)
            notice = nil
            return true
        } catch { notice = error.localizedDescription; return false }
    }

    func select(_ tape: TapeCard, take id: UUID? = nil, show: Bool = true) {
        guard !busy else { return }
        if index.selected != tape.id && !picks.isEmpty { picks = [] }
        let requested = id ?? index.focused
        let target = tape.takes.contains(where:{ $0.id == requested }) ? requested : tape.takes.first?.id
        if index.selected != tape.id || index.focused != target {
            var next = index
            next.selected = tape.id
            next.focused = target
            index = next
        }
        if inReview != show { inReview = show }
        if show { bindPlayer() }
    }

    func bindPlayer() {
        let media = ready?.state.canReview == true ? ready?.copy : nil
        if take?.id != player.link {
            reviewDraft.desk.cancelIfNeeded()
            reviewDraft = ReviewDraft()
            #if PREVIEW_TEST
            if let take { rehearsalSeed?(reviewDraft.desk,take) }
            #endif
        }
        if media == player.url && take?.id == player.link { return }
        player.load(clip:take?.id,copy:media,duration:take?.duration ?? 0,session:ready?.session)
    }

    func back() {
        reviewDraft.desk.cancelIfNeeded()
        reviewDraft = ReviewDraft()
        player.clear()
        inReview = false
    }

    func associate(_ id: UUID, with tape: UUID?) {
        guard change({ try $0.move(id,to:tape) }) else { return }
        picks = []
        bindPlayer()
    }

    func importFolder(collection: Bool) {
        guard !fileBusy else { return }
        if let folder = screen.chooseFolder(collection ? "Choose the folder that holds your recording folders. Tape Shelf checks one level down." : "Choose the folder containing Capture.json",
                                            prompt:collection ? "Add Location" : "Add Recording",initial:movies) {
            if collection { refresh(addRoot:folder) }
            else { receive(folder,open:true) }
        }
    }

    func locate(_ item: TakeLink) {
        guard !fileBusy else { return }
        guard let folder = screen.chooseFolder("Choose the recording folder. Tape Shelf will check that the files match this entry.",
                                               prompt:"Check Folder",initial:movies) else { return }
        check(item,at:folder)
    }

    func check(_ item: TakeLink, at folder: URL) {
        guard !fileBusy else { return }
        checking = true
        progress = "Checking the selected folder…"
        screen.backgroundWork = "Checking files in Archive…"
        screen.libraryExport = true
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result {
                try CatalogStore.relink(item,at:folder) { [weak self] text in
                    DispatchQueue.main.async { [weak self] in self?.progress = text }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.screen.backgroundWork = nil
                self.screen.libraryExport = false
                self.progress = nil
                self.checking = false
                switch result {
                case let .success(updated):
                    if self.change({ try $0.edit(item.id) { $0 = updated } }) {
                        self.receive(folder,open:true)
                    }
                case let .failure(error): self.notice = error.localizedDescription
                }
                self.settle()
            }
        }
    }
    func capture(again: Bool) {
        guard !fileBusy, !screen.archiveWindow else { return }
        player.pause()
        live()
        screen.recordingSetup(tape:again ? current : nil)
    }

    func restore(_ item: TakeLink) {
        guard !fileBusy else { return }
        player.pause()
        screen.openCapture(item.folder)
        live()
    }

    func mark(name: String, at time: Int) {
        guard let take, let session = ready?.session, session.finished else { return }
        do {
            let held = player.link == take.id && player.holds.contains(time/40*40)
            let item = try SavedMoment(name:name,at:time,in:session,folder:take.folder,heldPicture:held)
            change { catalog in try catalog.edit(take.id) { $0.moments.append(item) } }
        } catch { notice = error.localizedDescription }
    }

    func options(for ordered: [TakeLink], useEdits: Bool) -> [MovieSelection] {
        ordered.compactMap { clip in
            guard let entry = entries[clip.id],entry.state.canReview,let source = entry.session else { return nil }
            return MovieSelection(clip.folder,session:source,range:useEdits ? clip.trim : ClipRange())
        }
    }
    func makeMovie(_ requests: [MovieSelection], options: ReviewOptions) {
        guard !fileBusy, !screen.archiveWindow, !requests.isEmpty else {
            notice = "Finish setting up the recording or wait for the current file task to finish."
            return
        }
        player.pause()
        reviewDraft.desk.cancelIfNeeded()
        let job = ReviewJob()
        exportClips = Set(requests.map(\.id))
        screen.libraryExport = true
        screen.backgroundWork = "Making a movie in Archive…"
        screen.exportJob = job
        progress = "Preparing movie…"
        latest = nil
        notice = nil
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result {
                try job.export(selections:requests,options:options) { [weak self] text in
                    DispatchQueue.main.async { [weak self] in self?.progress = text }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.screen.backgroundWork = nil
                self.exportClips.removeAll()
                self.screen.libraryExport = false
                self.screen.exportJob = nil
                self.progress = nil
                switch result {
                case let .success(movie):
                    self.latest = movie
                    if requests.count == 1, let request = requests.first,
                       !request.range.trimmed, request.cuts.isEmpty, request.chapters.isEmpty,
                       options.gaps == .maintain {
                        self.receive(request.folder,copy:movie)
                    }
                case let .failure(error): self.notice = error.localizedDescription
                }
                self.settle()
            }
        }
    }
}
