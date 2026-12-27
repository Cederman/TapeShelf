// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

enum ReviewPage: String, CaseIterable {
    case notes = "Tape", gaps = "Smart Trim", chapters = "Chapters"
}

extension TapeRun {
    var label: String {
        switch kind {
        case .idle: return suggested ? "Likely blank" : "Idle video"
        case .still: return "Quiet still"
        case .dark: return "Dark picture"
        case .camera: return "Quiet camera"
        default: return "Check input"
        }
    }
    var explanation: String {
        switch kind {
        case .idle:
            if protected { return "A marked moment is nearby, so Tape Shelf leaves this section out of automatic suggestions." }
            if !stableAudio { return "The audio level changed. Listen for a faint soundtrack." }
            if !before && !after { return "Play this back to check for movement and sound. The log couldn’t confirm both together." }
            if !suggested { return "A brief signal loss can interrupt a real scene." }
            if !before { return "Idle input before the first scene with sound." }
            if after { return "The video was out of sync and the sound was low and steady. There’s another scene after this." }
            return "The video was out of sync and the sound was low and steady. The log found no later scene with both motion and sound."
        case .dark: return "Play the dark section before deciding whether to cut it."
        case .camera: return "This quiet, stable picture may be the camera’s lens view after you press Stop."
        default: return "Little movement and low sound. Titles and photographs can look like this."
        }
    }
}

struct ReviewSlice: Identifiable {
    let candidate: TapeRun?
    let omission: TapeEdits.Omission?
    var playbackCheck: TapePlaybackCheck? = nil
    var id: String {
        if let playbackCheck { return "playback-\(playbackCheck.interval.lowerBound)" }
        return candidate.map { "gap-\($0.id)" } ?? omission?.id.uuidString ?? ""
    }
    var start: Int { omission?.cut.startMS ?? candidate?.startMS ?? playbackCheck?.interval.lowerBound ?? 0 }
    var end: Int { omission?.cut.endMS ?? candidate?.endMS ?? playbackCheck?.interval.upperBound ?? 0 }
    var title: String {
        if let playbackCheck { return playbackCheck.kind == .unstable ? "Unstable picture" : "Held picture" }
        return candidate?.label ?? "Manual cut"
    }
}

struct ChapterChoice: Identifiable {
    let approval: ApprovedChapter
    var id: String { approval.suggestedMS.map { "hint-\($0)" } ?? approval.id.uuidString }
    var atMS: Int { approval.atMS }
    var title: String { approval.title }
}

struct DeskSource: Hashable {
    let clip: UUID
    let path: String
    let key: String?
    let marks: [Int]
    let ready: Bool
}

struct SavedReviewEdit: Identifiable, Equatable {
    let id = UUID()
    let page: ReviewPage
    let title: String
    let announcement: String

    init(previous: TapeEdits, saved: TapeEdits, duration: Int, undo: Bool) {
        let trim = previous.removals != saved.removals || previous.kept != saved.kept
        page = trim ? .gaps : .chapters
        if undo {
            title = "Change undone"
        } else if trim {
            title = previous.removals == saved.removals ? "Section kept" : "Trim saved"
        } else {
            title = previous.chapters == saved.chapters ? "Suggestions updated" : "Chapters updated"
        }
        if trim {
            let omitted = Self.omitted(by:saved,duration:duration)
            announcement = title + ". " + Spoken.count(saved.removals.count,"cut") + ", " + Spoken.time(omitted,precise:true) + " omitted from the reviewed MP4."
        } else {
            announcement = title + ". " + Spoken.count(saved.chapters.count,"chapter") + " saved."
        }
    }

    static func omitted(by plan: TapeEdits,duration: Int) -> Int {
        guard let full = try? ReviewedCut.retainedMS([],duration:duration),
              let kept = try? ReviewedCut.retainedMS(plan.cuts,duration:duration) else { return 0 }
        return full-kept
    }
}

@MainActor final class ReviewDesk: ObservableObject {
    @Published var page: ReviewPage = .notes
    @Published var signalTools: Set<ReviewPage> = [.gaps]
    var showsSignals: Bool { signalTools.contains(page) }
    func toggleSignals() {
        if showsSignals { signalTools.remove(page) }
        else { signalTools.insert(page) }
    }
    @Published var gapID: String?
    @Published var chapterID: String?
    struct ChapterFocus: Equatable {
        let id: String
        let request = UUID()
    }
    @Published private(set) var focus: ChapterFocus?
    var consumedFocus: UUID?
    let chapterPictures = ChapterPictures()
    weak var titleField: NSTextField?
    var pendingName: (id:UUID,text:String)?
    func focusChapter(_ id: String) {
        chapterID = id
        focus = ChapterFocus(id:id)
    }

    @discardableResult
    func saveName(_ model: ShelfModel) -> Bool {
        guard let draft = pendingName else { return true }
        guard self === model.reviewDraft.desk, let clip = model.take,
              let index = clip.edits.chapters.firstIndex(where:{ $0.id == draft.id }) else { return false }
        var chapter = clip.edits.chapters[index]
        let text = draft.text.trimmingCharacters(in:.whitespacesAndNewlines)
        chapter.title = text.isEmpty ? "Chapter \(index+1)" : text
        guard edit(model,{ try $0.approve(chapter) }) else { return false }
        pendingName = nil
        return true
    }
    @Published var activity: TapeActivity? { didSet { cachedSpan = nil } }
    private var cachedSpan: Range<Int>?
    private var cachedTrace = LevelTrace(nil,in:0..<1)
    func trace(for span: Range<Int>) -> LevelTrace {
        if span != cachedSpan { cachedSpan = span; cachedTrace = LevelTrace(activity,in:span) }
        return cachedTrace
    }
    private(set) var tiles: [(time:Int,image:CGImage)] = []
    private func pictures(_ frames: [TapeThumbnail]) -> [(time:Int,image:CGImage)] {
        frames.compactMap { tile in tile.image.map { (tile.atMS,$0) } }
    }
    @Published var focusTiles: [(time:Int,image:CGImage)] = []
    func detail(clip: TakeLink, session: ArchiveSession?) async {
        focusTiles = []
        guard zoomed, clip.duration > 60_000, let session, !fixture else { return }
        let start = max(0,min(clip.duration-60_000,centerMS-30_000))
        let times = (0..<14).map { start+(2*$0+1)*60_000/28 }
        do {
            try await Task.sleep(for:.milliseconds(290))
            let worker = Task.detached(priority:.utility) {
                try TapeScanner.preview(folder:clip.folder,session:session,atMS:times,check:{ try Task.checkCancellation() })
            }
            let result = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
            if !Task.isCancelled { focusTiles = pictures(result) }
        } catch { if !Task.isCancelled { scanIssue = error.localizedDescription } }
    }
    @Published var loadIssue: String?
    @Published var scanIssue: String?
    @Published var scanProgress: Double?
    @Published var findingScenes = false
    @Published var analyzed = false
    @Published var suggestions = [TapeChapter]()
    @Published var film = [TapeThumbnail]() { didSet { tiles = pictures(film) } }
    @Published var pair = [TapeThumbnail]()
    @Published var loadingFilm = false
    @Published var readingLog = false
    @Published var issue: String?
    @Published private(set) var changes = [(edits:TapeEdits,selection:String?)]()
    @Published private(set) var savedEdit: SavedReviewEdit?
    @Published var zoomed = false
    @Published var centerMS = 0
    @Published var fixture = false
    private var current: DeskSource?
    private var historyID: UUID?
    private var historyKey: String?
    var sceneSearchResult: String? {
        guard analyzed else { return nil }
        return suggestions.isEmpty ? "No scene suggestions found" : Spoken.count(suggestions.count,"scene suggestion") + " found"
    }
    func savedEdit(for clip: TakeLink) -> SavedReviewEdit? {
        historyID == clip.id && historyKey == clip.key ? savedEdit : nil
    }
    func canUndo(_ clip: TakeLink) -> Bool {
        historyID == clip.id && historyKey == clip.key && !changes.isEmpty
    }
    func currentSuggestions(for clip: TakeLink) -> [TapeEdits.Omission] {
        let source = DeskSource(clip:clip.id,path:clip.path,key:clip.key,marks:clip.moments.map(\.atMS),ready:true)
        guard fixture || (!readingLog && source == current && loadIssue == nil) else { return [] }
        return clip.edits.suggestions(activity?.runs ?? [],duration:clip.duration)
    }
    private var scanner: Task<Void,Never>?
    private var scanID = UUID()

    func gaps(_ plan: TapeEdits) -> [ReviewSlice] {
        let runs = activity?.runs ?? []
        let known = Set(runs.map(\.id))
        let bySource = Dictionary(plan.removals.compactMap { row in row.candidateMS.map { ($0,row) } },
                                  uniquingKeysWith: { first,_ in first })
        let list = runs.map { ReviewSlice(candidate:$0,omission:bySource[$0.id]) }
        let checks = (activity?.playbackChecks ?? []).map { ReviewSlice(candidate:nil,omission:nil,playbackCheck:$0) }
        let other = plan.removals.filter { !known.contains($0.candidateMS ?? -1) }
            .map { ReviewSlice(candidate:nil,omission:$0) }
        return (list+checks+other).sorted { $0.start < $1.start }
    }

    func chapters(_ plan: TapeEdits) -> [ChapterChoice] {
        plan.chapters.map(ChapterChoice.init).sorted { $0.atMS < $1.atMS }
    }

    func select(_ row: ChapterChoice, in model: ShelfModel, editTitle: Bool = true) {
        guard saveName(model) else { return }
        model.player.pause()
        model.player.seek(row.atMS)
        centerMS = row.atMS
        if editTitle { focusChapter(row.id) }
        else { chapterID = row.id; focus = nil }
    }

    func select(_ gap: ReviewSlice, in model: ShelfModel) {
        gapID = gap.id
        model.player.pause()
        model.player.seek(max(0,gap.start-2_000))
        centerMS = gap.start
        issue = nil
    }

    // AppKit can keep the first button action after the picker moves.
    // Read the current list and selection each time the shortcut fires.
    func step(_ delta: Int, in model: ShelfModel) {
        guard self === model.reviewDraft.desk, model.inReview, let clip = model.take else { return }
        func neighbor<T: Identifiable>(_ list: [T], _ id: String?) -> T? where T.ID == String {
            let index = (list.firstIndex { $0.id == id } ?? 0) + delta
            return list.indices.contains(index) ? list[index] : nil
        }
        switch page {
        case .chapters:
            if let row = neighbor(chapters(clip.edits),chapterID) { select(row,in:model) }
        case .gaps:
            if let gap = neighbor(gaps(clip.edits),gapID) { select(gap,in:model) }
        case .notes: break
        }
    }

    func removeChapter(_ row: ChapterChoice, model: ShelfModel) {
        guard saveName(model) else { return }
        model.player.pause()
        chapterID = row.id
        guard edit(model,{ plan in
            plan.chapters.removeAll { $0.id == row.approval.id }
            if let time = row.approval.suggestedMS { plan.dismissed.insert(time) }
        }), let clip = model.take else { return }
        let rest = chapters(clip.edits)
        if let next = rest.first(where:{ $0.atMS > row.atMS }) ?? rest.last {
            focusChapter(next.id)
            model.player.seek(next.atMS)
        } else { chapterID = nil }
    }

    func removeDetected(_ model: ShelfModel) {
        guard saveName(model) else { return }
        model.player.pause()
        if edit(model,{ $0.removeAutomaticChapters() }), let clip = model.take {
            chapterID = selectedChapter(chapters(clip.edits))?.id
        }
    }

    func applyScenes(_ found: [TapeChapter], model: ShelfModel) {
        // A rescan can finish while the user is typing. Leave the field
        // editor and its Undo history alone.
        guard self === model.reviewDraft.desk else { return }
        let origin = model.ready?.session?.segments.first?.startMS ?? 0
        guard edit(model,detected:true,{ $0.addScenes(found,origin:origin) }) else { return }
        suggestions = found
        analyzed = true
        if let clip = model.take { chapterID = selectedChapter(chapters(clip.edits))?.id }
    }

    func placeChapter(_ row: ChapterChoice?, at time: Int, model: ShelfModel) {
        guard saveName(model), let clip = model.take else { return }
        let origin = model.ready?.session?.segments.first?.startMS ?? 0
        guard time >= origin, time < clip.duration else { issue = "Choose a point inside the recording."; return }
        model.player.pause()
        var chapter = row.flatMap { entry in clip.edits.chapters.first { $0.id == entry.approval.id } }
            ?? ApprovedChapter(atMS:time,title:clip.edits.nextTitle)
        chapter.atMS = time
        if edit(model,{ try $0.approve(chapter) }) {
            focusChapter(ChapterChoice(approval:chapter).id)
            model.player.seek(time)
        }
    }

    func selectedGap(_ list: [ReviewSlice]) -> ReviewSlice? {
        list.first { $0.id == gapID } ?? list.first
    }
    func selectedChapter(_ list: [ChapterChoice]) -> ChapterChoice? {
        list.first { $0.id == chapterID } ?? list.first
    }

    // Only edits persist. Activity and pictures live in this workspace.
    @discardableResult
    func edit(_ model: ShelfModel, detected: Bool = false, _ change: (inout TapeEdits) throws -> Void) -> Bool {
        guard let clip = model.take else { return false }
        if historyID != clip.id || historyKey != clip.key {
            changes.removeAll()
            savedEdit = nil
            historyID = clip.id
            historyKey = clip.key
        }
        let previous = clip.edits
        var next = previous
        do {
            try change(&next)
            guard next != previous else { issue = nil; return true }
            let marks = (model.ready?.session?.moments.map(\.atMS) ?? []) + clip.moments.map(\.atMS)
            try next.checked(duration:clip.duration,marks:marks)
            guard apply(next,model:model,clip:clip) else { return false }
            if next.chapters != previous.chapters && model.latest == clip.mkv { model.latest = nil }
            if detected {
                let existing = Set(previous.chapters.map(\.id))
                let added = next.chapters.filter { $0.isAutomatic && !existing.contains($0.id) }
                changes = changes.map { old in
                    var plan = old.edits
                    plan.mergeDetected(added)
                    return (plan,old.selection)
                }
            } else {
                changes = Array(changes.suffix(19)) + [(previous,chapterID)]
            }
            issue = nil
            savedEdit = SavedReviewEdit(previous:previous,saved:next,duration:clip.duration,undo:false)
            return true
        } catch { issue = error.localizedDescription; return false }
    }
    func undo(_ model: ShelfModel) {
        guard saveName(model), let (prior,selection) = changes.last, let clip = model.take, historyID == clip.id, historyKey == clip.key else { return }
        do {
            let marks = (model.ready?.session?.moments.map(\.atMS) ?? []) + clip.moments.map(\.atMS)
            try prior.checked(duration:clip.duration,marks:marks)
            // AppKit still owns the displayed string in a focused field.
            // End that editing session before restoring a saved title.
            if let field = titleField, field.currentEditor() != nil {
                field.window?.makeFirstResponder(nil)
            }
            if apply(prior,model:model,clip:clip) {
                changes.removeLast()
                if page == .chapters {
                    let rows = chapters(prior)
                    if let row = rows.first(where:{ $0.id == selection }) ?? selectedChapter(rows) {
                        model.player.pause()
                        model.player.seek(row.atMS)
                        focusChapter(row.id)
                    } else { chapterID = nil }
                }
                issue = nil
                savedEdit = SavedReviewEdit(previous:clip.edits,saved:prior,duration:clip.duration,undo:true)
            }
        } catch { issue = error.localizedDescription }
    }

    private func apply(_ value: TapeEdits, model: ShelfModel, clip: TakeLink) -> Bool {
        #if PREVIEW_TEST
        if fixture {
            do {
                try model.index.edit(clip.id) { $0.decisions = value }
                return true
            } catch { issue = error.localizedDescription; return false }
        }
        #endif
        guard !model.fileBusy, model.ready?.state.canReview == true, let session = model.ready?.session,
              clip.matches(session), clip.key != nil else {
            issue = "Finish any file work and locate the original recording first."
            return false
        }
        return model.changeRecording(clip.id) { item in
            guard item.key == clip.key else { throw ArchiveError("This recording changed. Reopen it before editing.") }
            item.decisions = value
        }
    }

    func load(_ source: DeskSource, clip: TakeLink, session: ArchiveSession?) async {
        guard !fixture else { return }
        guard source.ready, let session, session.finished, clip.matches(session) else {
            if !source.ready { stopScan() }
            return
        }
        if current == source && (activity != nil || loadIssue != nil) && !film.isEmpty { return }
        let moved = current?.key != source.key || current?.path != source.path
        if moved {
            if historyID != clip.id || historyKey != clip.key {
                changes.removeAll()
                savedEdit = nil
            }
            stopScan()
            resetScan()
            activity = nil; loadIssue = nil; film = []; pair = []
        }
        let same = current == source
        current = source
        if !same || (activity == nil && loadIssue == nil) {
            readingLog = true
            activity = nil
            loadIssue = nil
            let job = Task.detached(priority:.utility) {
                try TapeActivity.read(folder:clip.folder,session:session,bookmarks:source.marks) {
                    try Task.checkCancellation()
                }
            }
            do {
                let report = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
                guard !Task.isCancelled, current == source else { return }
                activity = report
                loadIssue = nil
            } catch {
                guard !Task.isCancelled, current == source else { return }
                activity = nil
                loadIssue = error.localizedDescription
            }
            readingLog = false
        }
        guard film.isEmpty, !Task.isCancelled, !findingScenes else { return }
        loadingFilm = true
        let times = (0..<14).map { (2*$0+1)*clip.duration/28 }
        let worker = Task.detached(priority:.utility) {
            try TapeScanner.preview(folder:clip.folder,session:session,atMS:times,check:{ try Task.checkCancellation() })
        }
        do {
            let slides = try await withTaskCancellationHandler(operation:{ try await worker.value },onCancel:{ worker.cancel() })
            guard !Task.isCancelled, current == source else { return }
            if !analyzed { film = slides }
        } catch {
            if !Task.isCancelled && current == source && !analyzed { scanIssue = error.localizedDescription }
        }
        if current == source { loadingFilm = false }
    }

    func cancelIfNeeded() {
        readingLog = false
        loadingFilm = false
        stopScan()
    }
    func stopScan() {
        scanID = UUID()
        scanner?.cancel()
        scanner = nil
        scanProgress = nil
        findingScenes = false
    }
    private func resetScan() {
        analyzed = false; scanIssue = nil; suggestions = []
    }

    func scan(clip: TakeLink, session: ArchiveSession, model: ShelfModel) {
        guard !findingScenes, !readingLog, !loadingFilm, !fixture else { return }
        stopScan()
        let id = scanID, report = activity
        scanProgress = 0
        findingScenes = true
        scanIssue = nil
        scanner = Task.detached(priority:.utility) { [weak self,weak model] in
            do {
                var last = -1
                var detector = TapeScenes.Detector(clock:session.media.clock)
                let tiles = try TapeScanner.scan(folder:clip.folder,session:session,check:{ try Task.checkCancellation() },
                                                 receive:{ detector.observe($0) }) { value in
                    let percent = Int(99*value)
                    guard percent > last else { return }
                    last = percent
                    Task { @MainActor [weak self] in
                        guard let self, self.scanID == id, self.findingScenes else { return }
                        self.scanProgress = max(self.scanProgress ?? 0,Double(percent)/100)
                    }
                }
                try Task.checkCancellation()
                let found = detector.results(activity:report)
                try Task.checkCancellation()
                await self?.finish(id,clip:clip,found:found,film:tiles,error:nil,model:model)
            } catch {
                await self?.finish(id,clip:clip,found:nil,film:[],error:error.localizedDescription,model:model)
            }
        }
    }
    private func finish(_ id: UUID, clip: TakeLink, found: [TapeChapter]?, film: [TapeThumbnail],
                        error: String?, model: ShelfModel?) {
        guard scanID == id else { return }
        stopScan()
        guard let model, self === model.reviewDraft.desk, let selected = model.take,
              selected.id == clip.id, selected.key == clip.key, selected.path == clip.path else { return }
        scanIssue = error
        guard let found else { return }
        self.film = film
        applyScenes(found,model:model)
    }

    func comparisonFrame(at ms: Int) -> TapeThumbnail? {
        if fixture { return film.min { abs($0.atMS-ms) < abs($1.atMS-ms) } }
        return pair.last { $0.atMS <= ms && ms-$0.atMS < 40 }
    }
    func loadPair(at times: [Int], clip: TakeLink, session: ArchiveSession?) async {
        guard !fixture, !times.allSatisfy({ comparisonFrame(at:$0) != nil }) else { return }
        pair = []
        guard !times.isEmpty, let session, !Task.isCancelled else { return }
        do {
            try await Task.sleep(for:.milliseconds(170))
            let job = Task.detached(priority:.utility) {
                try TapeScanner.preview(folder:clip.folder,session:session,atMS:times,check:{ try Task.checkCancellation() })
            }
            let result = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
            if !Task.isCancelled { pair = result }
        } catch {
            guard !Task.isCancelled else { return }
            scanIssue = error.localizedDescription
        }
    }
}
