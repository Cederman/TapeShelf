// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI
import Combine

// Only the field observes typing. Other views need to know when a rename
// starts or ends so a menu or sheet can finish it before taking a snapshot.
@MainActor final class TapeTitleDraft: ObservableObject {
    let id: UUID
    let original: TapeLabel
    @Published var text: String
    var fault: String?

    init(_ tape: TapeCard) {
        id = tape.id
        original = tape.label
        text = tape.label.name
    }
}

@MainActor final class ShelfModel: ObservableObject {
    @Published private(set) var renaming: TapeTitleDraft?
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
    @Published var trimReview: TrimReview?
    @Published private(set) var exportPage: ArchiveExport?
    var showingExport: Bool { exportPage?.minimized == false }
    var exportReturnTitle: String {
        if exportPage?.outcome == nil { return inReview ? "Review While Exporting" : "Browse While Exporting" }
        return inReview ? "Back to Review" : "Back to Archive"
    }
    @Published var latest: URL?
    @Published var loading = false
    @Published var checking = false
    @Published var blocked = false
    @Published var inReview = false
    @Published private(set) var reviewDraft = ReviewDraft()
    #if PREVIEW_TEST
    var rehearsalSeed: ((ReviewDesk,TakeLink) -> Void)?

    func rehearseExport(_ job: ReviewJob, outcome: ArchiveExport.Outcome? = nil) {
        guard rehearsalSeed != nil else { return }
        if exportPage?.job !== job {
            guard let take else { return }
            exportPage = ArchiveExport(job:job,title:current?.label.name ?? take.title,rehearsal:true)
        }
        if let outcome {
            exportPage?.finish(outcome)
            screen.exportResult = outcome.feedback
            screen.exportJob = nil
            progress = nil
        } else {
            screen.exportJob = job
            progress = "Interface rehearsal"
        }
    }
    #endif
    @Published var transferring = false
    @Published var picks = Set<UUID>()
    @Published private(set) var previousIndex: UUID?
    let player = FamilyPlayer()
    private var listeners = Set<AnyCancellable>()
    private var pending = [(folder:URL,copy:URL?,open:Bool,expectedID:UUID?)]()
    private var locations = [URL]()
    private var documents = [(file:URL, locating:TakeLink?)]()
    // A Finder copy or a project with missing media is its own review
    // context, even when its recording ID is already on this shelf.
    @Published private(set) var alternate: OpenedProject? { didSet { cachedNotes = nil } }
    private var afterShelfWrites: (() -> Void)?
    private var saveFailed = false
    private var showLastReview = false
    private(set) var quitSaveError: String?
    // An idle interface alone doesn't mean the last recording is filed.
    var archiveSaved: Bool {
        booted && !saveFailed && !busy && pending.isEmpty && documents.isEmpty && locations.isEmpty &&
            afterShelfWrites == nil && previousIndex == nil
    }
    private let store: CatalogStore
    let screen: Screen
    let movies: URL
    var live: () -> Void = {}
    var current: TapeCard? { alternate?.card ?? index.tapes.first { $0.id == index.selected } }
    var take: TakeLink? {
        current?.takes.first { $0.id == index.focused } ?? current?.takes.first
    }
    func entry(for clip: TakeLink) -> ShelfEntry? {
        if let alternate, alternate.take.path == clip.path && alternate.take.id == clip.id { return alternate.entry }
        return entries[clip.id]
    }
    var ready: ShelfEntry? { take.flatMap(entry) }
    // Both the inspector and retained AppKit shortcuts ask for the same
    // sorted snapshot. A bookmark edit or a file rescan invalidates it.
    private var cachedNotes: [RibbonNote]?
    var reviewNotes: [RibbonNote] {
        if let cachedNotes { return cachedNotes }
        guard let clip = take else { return [] }
        let notes = RibbonNote.list(clip,ready?.session)
        cachedNotes = notes
        return notes
    }
    func footprint(for tape: TapeCard) -> RecordingFootprint {
        RecordingFootprint.total(tape.takes.map { entry(for:$0)?.footprint })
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
    var busy: Bool { progress != nil || loading || checking || trimReview != nil }
    var fileBusy: Bool { busy || transferring || blocked }
    var canPlanRecording: Bool {
        !fileBusy && !reviewDraft.changing && alternate == nil && screen.canPlan
    }
    private var booted = false

    init(screen: Screen, store: CatalogStore = .personal, movies: URL? = nil) {
        self.screen = screen
        self.store = store
        self.movies = movies ?? FileManager.default.urls(for:.moviesDirectory,in:.userDomainMask)[0]
        self.player.live = screen
        screen.storageEstimate = { [weak self] coder in .recent(in:self?.entries ?? [:],matching:coder) }
        screen.$wide.removeDuplicates().sink { [weak self] wide in self?.player.wide = wide }.store(in:&listeners)
        screen.titleOnShelf = { [weak self] clip,folder in
            guard let self, let (index,take) = self.index.positions(clip),
                  self.index.tapes[index].takes[take].path == folder.standardizedFileURL.path else { return nil }
            return self.index.tapes[index].label.name
        }
        screen.nameOnShelf = { [weak self] clip,folder,title in
            guard let self else { return "Archive is closed." }
            let success = self.change { book in
                guard let (index,take) = book.positions(clip) else {
                    throw ArchiveError("Use Add Recording in Archive to locate this tape.")
                }
                guard book.tapes[index].takes[take].path == folder.standardizedFileURL.path else {
                    throw ArchiveError("Archive points to another copy. Use Locate Recording in Archive to switch folders first.")
                }
                book.tapes[index].label.name = title.trimmingCharacters(in:.whitespacesAndNewlines)
                try book.tapes[index].label.validate()
            }
            return success ? nil : self.notice ?? "Couldn’t save the tape label."
        }
        screen.$capture.combineLatest(screen.$movie)
            .map { $0?.done == false || $1?.busy == true }.removeDuplicates()
            .sink { [weak self] value in
                self?.transferring = value
                self?.player.captureChanged(value)
            }.store(in:&listeners)
        screen.$backgroundWork.map { $0 != nil }.removeDuplicates()
            .sink { [weak self] value in self?.blocked = value }.store(in:&listeners)
        // Keep Archive's recording actions in sync without repainting a
        // full shelf for every video or scan sample.
        Publishers.CombineLatest4(screen.$routing,screen.$scan.map { $0 != nil },
                                   screen.$archiveWindow,screen.$exportJob.map { $0 != nil })
            .map { $0 || $1 || $2 || $3 }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }.store(in:&listeners)
    }

    func boot() {
        guard !booted, !busy else { return }
        booted = true
        refresh(fromDisk:true)
    }

    // Defer all media access until Archive is requested. Opening Tape
    // Shelf for capture must never start playback or reconnect a TV.
    func resumeReview() {
        guard !busy else { showLastReview = true; return }
        showLastReview = false
        guard !inReview, !transferring, alternate == nil, let saved = index.review,
              let tape = current, let clip = take, saved.matches(clip),
              ready?.state.canReview == true else { return }
        select(tape,take:clip.id)
        restoreReview()
    }

    private func restoreReview() {
        guard inReview, let clip = take, player.link == clip.id, let saved = index.review,
              saved.matches(clip), ready?.state.canReview == true else { return }
        player.muted = saved.muted
        player.audio = saved.stereo ? .stereo : .mono
        player.seek(saved.time)
        let desk = reviewDraft.desk
        desk.page = ReviewPage(rawValue:saved.page) ?? .notes
        desk.zoomed = saved.zoomed
        desk.zoomMS = min(max(1,clip.duration),max(1_000,saved.visibleMS ?? 60_000))
        desk.centerMS = max(0,min(clip.duration,saved.center))
        desk.chapterID = saved.chapter
        desk.gapID = saved.gap
        reviewDraft.showNotes = saved.notesExpanded
        if let note = saved.note, reviewNotes.contains(where:{ $0.id == note && $0.time == player.point }) {
            reviewDraft.selectedNote = note
        }
        picks = Set((current?.takes ?? []).filter {
            saved.included.contains($0.id) && entry(for:$0)?.state.canReview == true
        }.map(\.id))
        if let range = saved.trimDraft, (try? range.checked(clip.duration)) != nil {
            reviewDraft.trim = range
            reviewDraft.changing = true
            desk.page = .notes
        }
    }

    func leaveArchive() {
        _ = saveTapeTitle()
        showLastReview = false
        player.pause()
        player.stopTV()
    }

    private func rememberWorkspace() {
        index.search = search.isEmpty ? nil : search
        index.filter = filter == .all ? nil : filter.rawValue
        guard inReview, let clip = take, let key = clip.key, player.link == clip.id,
              ready?.state.canReview == true else { return }
        let desk = reviewDraft.desk
        index.review = ReviewLocation(clip:clip.id,key:key,path:clip.document?.path ?? clip.path,
            time:player.point,page:desk.page.rawValue,
            zoomed:desk.zoomed,center:desk.centerMS,visibleMS:desk.zoomMS,chapter:desk.chapterID,gap:desk.gapID,
            note:reviewDraft.selectedNote,notesExpanded:reviewDraft.showNotes,included:picks,
            trimDraft:reviewDraft.changing ? reviewDraft.trim : nil,muted:player.muted,stereo:player.audio == .stereo)
    }

    private func rememberReplay() {
        guard let source = screen.replay.source, source.snapshot.final,
              let (i,j) = index.positions(source.id) else { return }
        let tape = index.tapes[i], clip = tape.takes[j]
        guard let key = clip.key, clip.folder.standardizedFileURL.path == source.folder.standardizedFileURL.path,
              entries[clip.id]?.state.canReview == true else { return }
        let position = ReviewLocation(clip:clip.id,key:key,path:clip.document?.path ?? clip.path,
            time:screen.replay.time,page:ReviewPage.notes.rawValue,zoomed:false,center:0,
            chapter:nil,gap:nil,note:nil,notesExpanded:false,included:[],trimDraft:nil,
            muted:screen.replay.muted,stereo:screen.air.stereo)
        if inReview {
            // Keep the open editing desk, including unsaved trim choices.
            if take?.id != clip.id { index.replay = position }
        } else {
            index.selected = tape.id
            index.focused = clip.id
            index.review = position
            index.replay = nil
        }
    }

    private func settle() {
        if !busy, booted, !locations.isEmpty {
            let roots = locations
            locations.removeAll()
            for root in roots { remember(root) }
        }
        if booted, let action = pending.first, !busy {
            pending.removeFirst()
            receive(action.folder,copy:action.copy,open:action.open,expectedID:action.expectedID)
        }
        if !busy, !documents.isEmpty {
            let request = documents.removeFirst()
            if booted { openProject(request.file,locating:request.locating) }
            else { documents.removeAll() }
        }
        if !busy, showLastReview { resumeReview() }
        if !busy, let finished = afterShelfWrites {
            afterShelfWrites = nil
            finishForQuit(finished)
        }
    }

    // Called after the recorder, export and still-save guards. Let the
    // current scan, queued roots and new-take registrations commit in order.
    // Snapshot the final layout only after their catalog revisions arrive.
    func finishForQuit(_ completion: @escaping () -> Void) {
        if trimReview?.working == false { trimReview = nil }
        guard !busy else { afterShelfWrites = completion; return }
        let retry = quitSaveError != nil
        if let prior = quitSaveError, notice == prior { notice = nil }
        quitSaveError = nil
        guard booted else {
            // Never replace an unreadable index with an empty one. Keep
            // queued registrations until a retry can load the real shelf.
            if !pending.isEmpty || !locations.isEmpty {
                if retry {
                    afterShelfWrites = completion
                    boot()
                    return
                }
                quitSaveError = notice ?? "Open Archive and check the shelf before quitting."
            }
            completion()
            return
        }
        rememberWorkspace()
        rememberReplay()
        let db = store, snapshot = index
        loading = true
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { try db.commit(snapshot) }
            DispatchQueue.main.async { [self] in
                loading = false
                switch result {
                case .success(let committed):
                    index = committed
                    saveFailed = false
                case .failure(let issue):
                    saveFailed = true
                    quitSaveError = issue.localizedDescription
                    notice = issue.localizedDescription
                }
                // A just-finished take can arrive while the final layout
                // is being saved. Let it merge before replying to Quit.
                if !pending.isEmpty || !locations.isEmpty || !documents.isEmpty {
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
                    // Keep the destination in the next snapshot for retry.
                    if !self.index.roots.contains(path) { self.index.roots.append(path) }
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

    func openProject(_ file: URL, locating item: TakeLink? = nil) {
        guard !transferring, !screen.archiveWindow else {
            notice = "Finish the recording before opening a project."
            return
        }
        if busy { documents.append((file,item)); return }
        guard booted else { documents.append((file,item)); boot(); return }
        guard canReplaceReview() else { return }
        player.pause()
        reviewDraft.desk.cancelIfNeeded()
        let db = store, snapshot = index
        checking = true
        progress = "Checking the recording…"
        screen.backgroundWork = "Opening a recording in Archive…"
        screen.libraryExport = true
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = Result {
                var next = snapshot
                var document = file
                if var item {
                    item.path = RecordingFolder.capture(in:file).standardizedFileURL.path
                    try item.loadProject()
                    guard let resolved = item.document else { throw ArchiveError("Choose the folder with the matching project.") }
                    document = resolved
                }
                let opened = try CatalogStore.openProject(document,in:&next,locate:item != nil) { [weak self] message in
                    DispatchQueue.main.async { [weak self] in self?.progress = message }
                }
                if opened.location == .archive { next = try db.commit(next) }
                return (opened,next)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.screen.libraryExport = false
                self.screen.backgroundWork = nil
                self.checking = false
                self.progress = nil
                defer { self.settle() }
                switch result {
                case let .failure(error): self.notice = error.localizedDescription
                case let .success((opened,next)):
                    self.player.clear()
                    if self.exportPage != nil { self.exportPage?.minimized = true }
                    else { self.latest = nil }
                    self.picks = []
                    self.search = ""
                    self.filter = .all
                    self.notice = opened.notice
                    if opened.location == .archive {
                        self.alternate = nil
                        self.index = next
                        self.entries[opened.take.id] = opened.entry
                    } else { self.alternate = opened }
                    self.inReview = true
                    self.bindPlayer()
                    self.reviewDraft.desk.page = .chapters
                    self.restoreReview()
                    if opened.location == .archive, next.removed.count < snapshot.removed.count,
                       let card = self.current, card.takes.count > 1 {
                        // Reload the other projects on a restored grouped tape.
                        self.refresh()
                    }
                }
            }
        }
    }

    // A Finder Open or a receipt can arrive on top of a retained review.
    // Filing a completed recording in the background must still be allowed.
    private func canReplaceReview() -> Bool {
        guard !reviewDraft.changing else {
            notice = "Save or cancel the range before opening another recording."
            return false
        }
        return reviewDraft.desk.saveName(self)
    }

    func receive(_ folder: URL, copy: URL? = nil, open: Bool = false, expectedID: UUID? = nil) {
        // Keep the requested identity even if Archive is still filing the take
        // and the user leaves the summary before the queued open runs.
        let summary = screen.recordingSummary
        let match = open && summary?.folder.standardizedFileURL.path == folder.standardizedFileURL.path
        let target = expectedID ?? (match ? summary?.id : nil)
        guard booted, !busy else {
            pending.append((folder,copy,open,target))
            if !booted { boot() }
            return
        }
        if open && !canReplaceReview() { return }
        let source = target == nil ? RecordingFolder.capture(in:folder) : folder
        if open, source != folder, let project = try? FileManager.default.contentsOfDirectory(at:folder,
                includingPropertiesForKeys:nil,options:[.skipsHiddenFiles]).filter({ $0.pathExtension.lowercased() == "tapeshelf" }),
           project.count == 1 { openProject(project[0]); return }
        refresh(specific:[source],copy:copy,open:open,expectedID:target)
    }

    private enum RefreshResult {
        case shelf(ShelfSnapshot,String?)
        case project(URL)
        case differentRecording
    }

    func refresh(fromDisk: Bool = false, specific: [URL] = [], copy: URL? = nil, open: Bool = false,
                 addRoot: URL? = nil, expectedID: UUID? = nil) {
        guard !busy else { return }
        loading = true
        let ignore = screen.hasCapture ? screen.capture?.folder : nil
        let snapshot = index
        let readIndex = fromDisk || !booted
        let root = movies
        let db = store
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result: Result<RefreshResult,Error> = Result {
                let recovering = db.hasPendingTrim
                var suspended: UUID?
                var pendingIssue: String?
                if recovering {
                    do { try db.resumeTrim() }
                    catch {
                        guard let clip = try? db.pendingClip(in:db.load(projects:false)) else { throw CatalogStore.trimInProgress }
                        suspended = clip.id
                        pendingIssue = db.pendingIssue(error,for:clip)
                    }
                }
                var old = readIndex || recovering ? try db.load() : snapshot
                if let new = addRoot?.standardizedFileURL, !old.roots.contains(new.path), new.path != root.path {
                    _ = try LocalStore.free(new)
                    old.roots.append(new.path)
                }
                let session = specific.first.flatMap { try? ArchiveSession.read($0) }
                // A drive can disappear or be replaced while the summary is open.
                if let expectedID, session?.id != expectedID { return .differentRecording }
                if open, let url = specific.first, let item = session, item.portable, item.finished,
                   let link = old.savedLink(item.id), link.path != url.standardizedFileURL.path {
                    // A Finder copy shares its ID with the registered original.
                    // Use the project verifier before opening the other path.
                    var take = TakeLink(item,at:url)
                    try take.loadProject()
                    guard let document = take.document else { throw ArchiveError("Open the matching .tapeshelf project.") }
                    return .project(document)
                }
                var refreshed = CatalogStore.refresh(old,roots:[root],specific:specific,exclude:ignore,
                                                    pendingTrim:suspended,restoreRemoved:open)
                if let url = specific.first, let item = session,
                   let (i,j) = refreshed.catalog.positions(item.id) {
                    let mapped = refreshed.catalog.tapes[i].takes[j]
                    if open && mapped.path == url.standardizedFileURL.path {
                        refreshed.catalog.selected = refreshed.catalog.tapes[i].id
                        refreshed.catalog.focused = item.id
                    }
                    if let copy, mapped.path == url.standardizedFileURL.path, CatalogStore.playbackLog(copy,for:item) != nil {
                        try refreshed.catalog.edit(item.id) { $0.rememberCopy(copy) }
                        refreshed.entries[item.id]?.copy = copy
                        refreshed.entries[item.id]?.viewingCopyBytes = RecordingFootprint.viewingCopyBytes(copy)
                    }
                }
                if !refreshed.catalog.tapes.isEmpty || !refreshed.catalog.roots.isEmpty {
                    do { refreshed.catalog = try db.commit(refreshed.catalog) }
                    catch {
                        // A completed take is already safe on disk. Keep its
                        // registration in memory so the final save can retry.
                        return .shelf(refreshed,error.localizedDescription)
                    }
                }
                return .shelf(refreshed,pendingIssue)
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
                case .success(.differentRecording):
                    self.notice = "The saved recording is missing from this folder. Reconnect its drive or locate it in Archive."
                case let .success(.project(document)):
                    self.openProject(document)
                case let .success(.shelf(data,issue)):
                    self.booted = true
                    self.saveFailed = issue != nil
                    self.previousIndex = nil
                    self.index = data.catalog
                    self.entries = data.entries
                    self.restoreRecordingSummary()
                    // Plan can open while Archive is still checking a slow disk.
                    if self.screen.archiveWindow && !self.screen.hasCapture {
                        self.screen.choice.estimate = self.screen.storageEstimate(self.screen.choice.ffv1Coder)
                    }
                    if readIndex && !open && self.search.isEmpty && self.filter == .all {
                        self.search = data.catalog.search ?? ""
                        self.filter = ShelfFilter(rawValue:data.catalog.filter ?? "") ?? .all
                    }
                    self.notice = issue ?? (data.notes.isEmpty ? nil : data.notes.prefix(2).joined(separator:" "))
                    if open, let url = specific.first, let id = data.catalog.focused,
                       let (i,j) = data.catalog.positions(id),
                       data.catalog.tapes[i].takes[j].path == url.standardizedFileURL.path {
                        self.exportPage?.minimized = true
                        if self.alternate != nil { self.back() }
                        self.player.pause()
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

    private nonisolated static func rescueRevision<Value>(after result: Result<Value,Error>,readIndex: Bool,
                                                   store: CatalogStore) -> UUID? {
        guard readIndex, case .failure = result, (try? store.load()) == nil else { return nil }
        return (try? store.previous())?.revision
    }

    @discardableResult
    func persist() -> Bool {
        guard booted, !busy else { return false }
        rememberWorkspace()
        do {
            index = try store.commit(index)
            saveFailed = false
            return true
        } catch { notice = error.localizedDescription; return false }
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

    @discardableResult
    func changeRecording(_ id: UUID, _ update: (inout TakeLink) throws -> Void) -> Bool {
        guard var opened = alternate else { return change { try $0.edit(id,update) } }
        guard opened.take.id == id, opened.location == .copy, !fileBusy else {
            notice = "Locate the recording before making changes."
            return false
        }
        do {
            try update(&opened.take)
            try opened.take.saveProject()
            alternate = opened
            return true
        } catch { notice = error.localizedDescription; return false }
    }

    var canReviewOriginal: Bool { !fileBusy && ready?.state.canReview == true }

    // Chapter placement uses the frame at the playhead, including at the end.
    func chapterPoint(_ ms: Int, in clip: TakeLink) -> Int {
        let time = max(0,min(clip.duration-1,ms))
        return ready?.session?.media.clock == .sessionPTS ? time : time/40*40
    }

    var canEditRange: Bool {
        guard inReview, !showingExport, let take, take.duration > 0, ready?.state.canReview == true,
              ready?.session?.media.playbackLimit == nil else { return false }
        return !busy && !transferring && (!blocked || reviewDraft.desk.fixture)
    }

    func saveRange() {
        guard reviewDraft.changing, canEditRange, let clip = take else { return }
        let range = reviewDraft.trim
        do {
            _ = try range.checked(clip.duration)
            #if PREVIEW_TEST
            if reviewDraft.desk.fixture {
                try index.edit(clip.id) { $0.trim = range }
                reviewDraft.changing = false
                return
            }
            #endif
            if changeRecording(clip.id,{ $0.trim = range }) { reviewDraft.changing = false }
        } catch { notice = error.localizedDescription }
    }

    func cancelRange() {
        reviewDraft.trim = take?.trim ?? ClipRange()
        reviewDraft.changing = false
    }

    func openResult(_ tape: TapeCard) {
        guard !busy, !inReview, !showingExport, let card = results.cards.first(where:{ $0.id == tape.id }) else { return }
        let hit = results.positions[tape.id]
        select(card,take:hit?.clip)
        guard let hit, inReview, take?.id == hit.clip, player.link == hit.clip else { return }
        switch hit.target {
        case .moment(let id):
            player.pause()
            player.seek(hit.time)
            reviewDraft.desk.page = .notes
            reviewDraft.selectedNote = id
        case .chapter(let row):
            reviewDraft.desk.page = .chapters
            reviewDraft.desk.select(row,in:self,action:.seek)
        }
    }

    func select(_ tape: TapeCard, take id: UUID? = nil, show: Bool = true) {
        guard alternate == nil, !reviewDraft.changing else { return }
        guard !busy, reviewDraft.desk.saveName(self) else { return }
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
        let media = ready?.state.canReview == true && ready?.session?.finished == true ? take?.folder : nil
        if inReview, let result = screen.recordingSummary, take?.id == result.id,
           media?.standardizedFileURL.path == result.folder.standardizedFileURL.path {
            screen.dismissSummary(result.id)
        }
        if take?.id != player.link {
            reviewDraft.desk.cancelIfNeeded()
            reviewDraft = ReviewDraft()
            #if PREVIEW_TEST
            if let take { rehearsalSeed?(reviewDraft.desk,take) }
            #endif
        }
        if media == player.folder && take?.id == player.link && player.message == nil { return }
        player.load(clip:take?.id,folder:media,duration:take?.duration ?? 0,session:ready?.session)
        if media != nil, let clip = take, let saved = index.replay, saved.matches(clip) {
            index.replay = nil
            player.muted = saved.muted
            player.audio = saved.stereo ? .stereo : .mono
            player.seek(saved.time)
        }
    }

    func back() {
        guard trimReview == nil, !showingExport, !reviewDraft.changing, reviewDraft.desk.saveName(self) else { return }
        reviewDraft.desk.cancelIfNeeded()
        reviewDraft = ReviewDraft()
        if alternate == nil || take.map({ index.review?.matches($0) == true }) == true { index.review = nil }
        player.clear()
        inReview = false
        if alternate != nil { alternate = nil; notice = nil }
    }

    func associate(_ id: UUID, with tape: UUID?) {
        guard change({ try $0.move(id,to:tape) }) else { return }
        picks = []
        bindPlayer()
    }

    func importFolder(collection: Bool) {
        guard !fileBusy else { return }
        if let folder = screen.chooseFolder(collection ? "Choose the folder that holds your recording folders. Tape Shelf checks one level down." : "Choose a recording folder, including its project and Capture folder.",
                                            prompt:collection ? "Add Location" : "Add Recording",initial:movies) {
            if collection { refresh(addRoot:folder) }
            else { receive(folder,open:true) }
        }
    }

    func locate(_ item: TakeLink) {
        guard !fileBusy else { return }
        guard let folder = screen.chooseFolder("Choose the recording folder. Tape Shelf will check that the files match this entry.",
                                               prompt:"Check Folder",initial:movies) else { return }
        if item.portable && item.key != nil { openProject(folder,locating:item) }
        else { check(item,at:folder) }
    }

    func check(_ item: TakeLink, at folder: URL) {
        guard !fileBusy else { return }
        if alternate != nil, let file = item.document { openProject(file); return }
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
        guard canPlanRecording, !again || current != nil, reviewDraft.desk.saveName(self) else { return }
        player.pause()
        live()
        screen.recordingSetup(tape:again ? current : nil)
    }

    func restore(_ item: TakeLink) {
        guard screen.camera == nil, !fileBusy else { return }
        player.pause()
        screen.openCapture(item.folder,verified:entry(for:item)?.session)
        live()
    }

    func mark(name: String, at time: Int) {
        guard let take, let session = ready?.session, session.finished else { return }
        do {
            let item = try SavedMoment(name:name,at:time,in:session,folder:take.folder)
            changeRecording(take.id) { $0.moments.append(item) }
        } catch { notice = error.localizedDescription }
    }

    func options(for ordered: [TakeLink], useEdits: Bool) -> [MovieSelection] {
        ordered.compactMap { clip in
            guard let entry = entry(for:clip),entry.state.canReview,let source = entry.session else { return nil }
            return MovieSelection(clip.folder,session:source,range:useEdits ? clip.trim : ClipRange())
        }
    }
    func makeMovie(_ requests: [MovieSelection], options: ReviewOptions) {
        export(ids:Set(requests.map(\.id)),lossless:false) { job,status in
            try job.makeMP4(selections:requests,options:options,status:status)
        } saved: { [weak self] movie in
            guard let self, requests.count == 1, let request = requests.first,
                  !request.range.trimmed, request.cuts.isEmpty, request.chapters.isEmpty,
                  options.gaps == .maintain else { return }
            if self.alternate?.take.folder == request.folder {
                if self.changeRecording(request.id,{ $0.rememberCopy(movie) }) {
                    self.alternate?.entry.copy = movie
                    self.alternate?.entry.viewingCopyBytes = RecordingFootprint.viewingCopyBytes(movie)
                    self.bindPlayer()
                }
            } else { self.receive(request.folder,copy:movie) }
        }
    }

    func makeMKV(_ request: MKVExport, replacing prior: MKVExport.Existing?) {
        guard take?.folder == request.folder, take?.key == request.key, ready?.state.canReview == true else {
            notice = "Open the verified recording before exporting."
            return
        }
        export(ids:[request.id],lossless:true) { job,status in
            let file = try job.exportMKV(request,replacing:prior,status:status)
            return ExportSummary(file:file,durationMS:request.duration,chapters:request.markers.count)
        } saved: { [weak self] _ in
            guard let self else { return }
            if let project = request.project {
                // Both files are already on disk. Update only the matching
                // in-memory copy, even if the user left review during export.
                if self.alternate?.take.folder == request.folder {
                    self.alternate?.take.attach(project.saved)
                } else if let (i,j) = self.index.positions(request.id),
                          self.index.tapes[i].takes[j].folder == request.folder {
                    self.index.tapes[i].takes[j].attach(project.saved)
                }
            } else {
                self.change { book in
                    try book.edit(request.id) { $0.lastExport = RecordingProject.Export(chapters:request.markers) }
                }
            }
        }
    }

    func returnToReview(_ job: ReviewJob) {
        guard let page = exportPage, page.job === job else { return }
        if page.outcome == nil {
            exportPage?.minimized = true
        } else {
            exportPage = nil
            latest = nil
        }
    }

    func showExport(_ job: ReviewJob) {
        guard exportPage?.job === job, reviewDraft.desk.saveName(self) else { return }
        player.pause()
        exportPage?.minimized = false
    }

    private func export(ids: Set<UUID>, lossless: Bool,
                        work: @escaping @Sendable (ReviewJob, @escaping @Sendable (String) -> Void) throws -> ExportSummary,
                        saved: @escaping (URL) -> Void) {
        guard !showingExport, !fileBusy, !screen.archiveWindow, !ids.isEmpty else {
            notice = "Finish setting up the recording or wait for the current file task to finish."
            return
        }
        player.pause()
        reviewDraft.desk.cancelIfNeeded()
        let job = ReviewJob()
        if lossless { job.update(.prepare,0,0,"Preparing MKV",lossless:true) }
        reviewDraft.movie = nil
        if inReview, let tape = current {
            exportPage = ArchiveExport(job:job,title:tape.label.name)
        }
        screen.libraryExport = true
        screen.backgroundWork = "Making a movie in Archive…"
        screen.exportJob = job
        progress = "Preparing movie…"
        latest = nil
        notice = nil
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result {
                try work(job) { [weak self] text in
                    DispatchQueue.main.async { [weak self] in self?.progress = text }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.screen.backgroundWork = nil
                self.screen.libraryExport = false
                self.progress = nil
                let outcome: ArchiveExport.Outcome
                switch result {
                case let .success(summary):
                    outcome = .saved(summary)
                    self.latest = summary.file
                    saved(summary.file)
                case let .failure(error):
                    outcome = job.progress.cancelling ? .cancelled : .failed(error.localizedDescription)
                    if self.exportPage?.job !== job { self.notice = error.localizedDescription }
                }
                if self.exportPage?.job === job { self.exportPage?.finish(outcome) }
                self.screen.exportResult = outcome.feedback
                self.screen.exportJob = nil
                self.settle()
            }
        }
    }
}

extension ShelfModel {
    private var archiveIdle: Bool { filesIdle(exceptExportSheet:false) }

    private func filesIdle(exceptExportSheet: Bool) -> Bool {
        !transferring && !blocked && !screen.archiveWindow && screen.exportJob == nil &&
        !screen.hasCapture && !screen.stills.busy && !screen.watchingReplay &&
        !player.onTV && !player.checkingTV && !screen.airPickerOpen && !player.auditioning &&
        !reviewDraft.changing && (exceptExportSheet || reviewDraft.movie == nil) && !reviewDraft.desk.findingScenes &&
        reviewDraft.desk.trimDrag.preview == nil
    }

    func beginRename(_ id: UUID) {
        guard alternate == nil, !busy, !showingExport, reviewDraft.desk.saveName(self),
              let tape = index.tapes.first(where:{ $0.id == id }) else { return }
        renaming = TapeTitleDraft(tape)
    }

    func cancelRename(_ draft: TapeTitleDraft) {
        guard renaming === draft else { return }
        if let fault = draft.fault, notice == fault { notice = nil }
        renaming = nil
    }

    func saveTapeTitle() -> Bool {
        guard let draft = renaming else { return true }
        var updated = draft.original
        updated.name = draft.text.trimmingCharacters(in:.whitespacesAndNewlines)
        if updated != draft.original, !saveLabel(updated,for:draft.id,replacing:draft.original) {
            draft.fault = notice
            return false
        }
        cancelRename(draft)
        return true
    }

    func saveLabel(_ updated: TapeLabel, for id: UUID, replacing prior: TapeLabel) -> Bool {
        guard alternate == nil else { return false }
        return change { book in
            guard let i = book.tapes.firstIndex(where:{ $0.id == id }), book.tapes[i].label == prior else {
                throw ArchiveError("This tape label changed. Reopen it before saving.")
            }
            try updated.validate()
            book.tapes[i].label = updated
        }
    }

    var canManageTapes: Bool {
        archiveSaved && archiveIdle && alternate == nil && exportPage == nil && !reviewDraft.desk.fixture
    }

    func canRemove(_ tape: TapeCard) -> Bool {
        canManageTapes && (!inReview || index.selected == tape.id) &&
            !tape.takes.contains(where:{ entries[$0.id]?.state == .busy })
    }

    func removeFromArchive(_ tape: TapeCard) -> Bool {
        guard canRemove(tape), reviewDraft.desk.saveName(self),
              change({ try $0.removeTape(tape) }) else { return false }
        if inReview {
            reviewDraft.desk.cancelIfNeeded()
            reviewDraft = ReviewDraft()
            player.clear()
            inReview = false
        }
        let clips = Set(tape.takes.map(\.id))
        picks.subtract(clips)
        entries = entries.filter { !clips.contains($0.key) }
        if index.tapes.isEmpty { search = ""; filter = .all }
        return true
    }

    func restoreToArchive(_ id: UUID) -> Bool {
        guard canManageTapes, !inReview, saveTapeTitle(), change({ book in
            try book.restoreTape(id)
            book.selected = id
            book.focused = book.tapes.last?.takes.first?.id
        }) else { return false }
        search = ""
        filter = .all
        picks = []
        refresh()
        return true
    }

    var recordingMKV: URL? {
        guard ready?.state.canReview == true, ready?.session?.master != nil, let clip = take else { return nil }
        return clip.folder.appendingPathComponent(RecordingMaster.filename)
    }

    var needsChapterUpdate: Bool {
        guard let master = ready?.session?.master else { return false }
        return master.chapters != take?.project?.snapshot
    }

    var consolidationAction: String {
        if recordingMKV == nil { return "Consolidate Recording…" }
        return needsChapterUpdate ? "Update MKV Chapters…" : "Show Recording MKV"
    }

    func canConsolidate(fromExport: Bool = false) -> Bool {
        let draft = reviewDraft
        guard archiveSaved, filesIdle(exceptExportSheet:fromExport), inReview, alternate == nil,
              !showingExport, !draft.desk.fixture, !draft.desk.readingLog, !draft.desk.loadingFilm,
              let clip = take, clip.portable, clip.finished, player.link == clip.id, canReviewOriginal else { return false }
        return recordingMKV == nil || needsChapterUpdate
    }

    // Present the storage confirmation only after the export sheet has
    // closed. Its primary button always remains an independent export.
    func exportSheetClosed(_ draft: ReviewDraft) {
        let id = draft.consolidationID
        draft.consolidationID = nil
        guard let id, draft === reviewDraft, take?.id == id else { return }
        reviewConsolidation()
    }

    func reviewConsolidation() {
        guard canConsolidate(), reviewDraft.desk.saveName(self), let clip = take else { return }
        player.pause()
        let review = TrimReview(title:current?.label.name ?? clip.title,clip:clip,
                                multipleClips:(current?.takes.count ?? 0) > 1,
                                operation:recordingMKV == nil ? .consolidate : .update)
        trimReview = review
        let db = store, snapshot = index
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                let plan = try Consolidation(clip:clip)
                try plan.recheck(snapshot,store:db)
                return plan
            }
            DispatchQueue.main.async { [weak self] in
                guard self?.trimReview === review else { return }
                switch result {
                case .success(let plan): review.phase = .storage(plan)
                case .failure(let error): review.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func consolidate(_ review: TrimReview) {
        guard trimReview === review, case let .storage(plan) = review.phase else { return }
        guard archiveIdle, inReview, alternate == nil, take == plan.clip,
              !reviewDraft.desk.readingLog, !reviewDraft.desk.loadingFilm,
              player.link == plan.clip.id, plan.free > plan.workspace else {
            review.phase = .failed("Finish other file work, then reopen the recording and check available space.")
            return
        }
        let db = store, snapshot = index, job = ReviewJob()
        review.phase = .working(job,plan.source.session.segments.count)
        screen.backgroundWork = plan.updating ? "Updating the recording’s chapters…" : "Consolidating the recording…"
        screen.libraryExport = true
        player.pause()
        let position = player.point, edited = player.edited, note = reviewDraft.selectedNote
        // Pause alone leaves a pending seek alive. Invalidate its generation
        // without dropping the current review, its selection or Undo history.
        player.captureChanged(true)
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                try plan.apply(to:snapshot,store:db,job:job,status:{ value in
                    DispatchQueue.main.async { review.report(value) }
                })
            }
            let issue: String?
            if case let .failure(error) = result, db.hasPendingTrim {
                issue = db.pendingIssue(error,for:plan.clip)
            } else { issue = nil }
            DispatchQueue.main.async { [self] in
                screen.libraryExport = false
                screen.backgroundWork = nil
                let clip = plan.clip
                switch result {
                case .failure(let error):
                    if let issue {
                        saveFailed = true
                        entries[clip.id] = ShelfEntry(state:.busy)
                        notice = issue
                        review.phase = .failed(issue)
                    } else if job.progress.cancelling {
                        review.phase = .cancelled
                    } else { review.phase = .failed(error.localizedDescription) }
                case .success(let entry):
                    if screen.capture?.folder == clip.folder || screen.archive?.id == clip.id {
                        screen.returnToPreview()
                    }
                    if plan.adopting != nil {
                        if latest == clip.mkv { latest = nil }
                        if case let .saved(summary) = exportPage?.outcome, summary.file == clip.mkv { exportPage = nil }
                    }
                    entries[clip.id] = entry
                    review.phase = .stored(plan.movie)
                }
                guard take?.id == clip.id, inReview else { return }
                // A storage change deliberately preserves the ID and path.
                // Recreate the decoder even though bindPlayer would reuse it.
                let folder = ready?.state.canReview == true ? clip.folder : nil
                player.load(clip:clip.id,folder:folder,duration:clip.duration,session:ready?.session)
                if folder != nil {
                    player.setEdited(edited)
                    player.seek(position)
                    reviewDraft.selectedNote = note
                }
            }
        }
    }

    var canFreeSpace: Bool {
        guard archiveSaved, archiveIdle, alternate == nil, !reviewDraft.desk.fixture,
              reviewDraft.desk.canCut(self), let clip = take else { return false }
        return clip.portable && !clip.edits.removals.isEmpty
    }

    var trimHelp: String {
        if alternate != nil || take?.portable != true { return "Open the original recording project in Archive." }
        if take?.edits.removals.isEmpty != false { return "Exclude part of the recording first." }
        if player.onTV || player.checkingTV || screen.watchingReplay { return "Stop Replay or AirPlay first." }
        return canFreeSpace ? "Review all excluded sections on this clip. Nothing is deleted until you confirm. Actual free space may vary." :
            "Finish any recording, export or other edits first."
    }

    func reviewExclusions() {
        guard canFreeSpace, reviewDraft.desk.saveName(self), let clip = take else { return }
        player.pause()
        let review = TrimReview(title:current?.label.name ?? clip.title,clip:clip,
                                multipleClips:(current?.takes.count ?? 0) > 1)
        trimReview = review
        let db = store, snapshot = index
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                let plan = try PermanentTrim(clip:clip)
                try plan.recheck(snapshot,store:db)
                return plan
            }
            DispatchQueue.main.async { [weak self] in
                guard self?.trimReview === review else { return }
                switch result {
                case .success(let plan): review.phase = .ready(plan)
                case .failure(let error): review.phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    func trimDismissed() {
        guard trimReview == nil else { return }
        settle()
    }

    func deleteExclusions(_ review: TrimReview) {
        guard trimReview === review, case let .ready(plan) = review.phase else { return }
        guard archiveIdle, inReview, alternate == nil, take == plan.clip, player.link == plan.clip.id else {
            review.phase = .failed("Finish other file work, then reopen the recording and check the exclusions again.")
            return
        }
        let db = store, snapshot = index, job = ReviewJob()
        review.phase = .working(job,plan.session.segments.count)
        screen.backgroundWork = "Shortening the recording in Archive…"
        screen.libraryExport = true
        player.pause()
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                try plan.apply(to:snapshot,store:db,job:job) { status in
                    DispatchQueue.main.async { review.report(status) }
                }
            }
            let needsRefresh = db.hasPendingTrim
            DispatchQueue.main.async { [self] in
                screen.libraryExport = false
                screen.backgroundWork = nil
                switch result {
                case let .failure(error):
                    if needsRefresh {
                        saveFailed = true
                        entries[plan.clip.id] = ShelfEntry(state:.busy)
                        bindPlayer()
                        notice = CatalogStore.trimInProgress.description
                        review.phase = .failed(CatalogStore.trimInProgress.description)
                    } else if job.progress.cancelling {
                        review.phase = .cancelled
                    } else { review.phase = .failed(error.localizedDescription) }
                case let .success(receipt):
                    let old = plan.clip.id, page = reviewDraft.desk.page
                    if screen.capture?.folder == plan.clip.folder || screen.archive?.id == old {
                        screen.returnToPreview()
                    }
                    player.clear()
                    entries.removeValue(forKey:old)
                    entries[receipt.clip.id] = receipt.entry
                    if picks.remove(old) != nil { picks.insert(receipt.clip.id) }
                    index = receipt.catalog
                    saveFailed = needsRefresh
                    notice = receipt.warning
                    bindPlayer()
                    reviewDraft.desk.page = page
                    let join = plan.timeline.boundary(plan.timeline.cuts[0].startMS)
                    player.seek(min(join,(receipt.clip.duration-1)/40*40))
                    review.phase = .finished(receipt.clip.duration,receipt.reduction,receipt.warning)
                }
            }
        }
    }
}
