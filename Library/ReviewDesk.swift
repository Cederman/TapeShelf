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
    let suggestion: TapeChapter?
    let approval: ApprovedChapter?
    var id: String {
        if let source = suggestion?.atMS ?? approval?.suggestedMS { return "hint-\(source)" }
        return approval?.id.uuidString ?? ""
    }
    var atMS: Int { approval?.atMS ?? suggestion?.atMS ?? 0 }
    var title: String { approval?.title ?? (suggestion?.kind == .resume ? "Possible restart" : "Scene change") }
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
            announcement = title + ". " + Spoken.count(saved.removals.count,"cut") + ", " + Spoken.time(omitted,precise:true) + " omitted from export."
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
    @Published var gapID: String?
    @Published var chapterID: String?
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
    @Published private(set) var changes = [TapeEdits]()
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
        let map = Dictionary(suggestions.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        let used = Set(plan.chapters.compactMap(\.suggestedMS)).union(plan.dismissed)
        let saved = plan.chapters.map { ChapterChoice(suggestion:$0.suggestedMS.flatMap { map[$0] },approval:$0) }
        let proposed = suggestions.filter { !used.contains($0.id) }.map { ChapterChoice(suggestion:$0,approval:nil) }
        return (saved+proposed).sorted { $0.atMS < $1.atMS }
    }

    func selectedGap(_ list: [ReviewSlice]) -> ReviewSlice? {
        list.first { $0.id == gapID } ?? list.first
    }
    func selectedChapter(_ list: [ChapterChoice]) -> ChapterChoice? {
        list.first { $0.id == chapterID } ?? list.first
    }

    // Only explicit decisions are written, in the shelf index. Measurements,
    // thumbnails and unreviewed scene changes live in this open workspace.
    @discardableResult
    func edit(_ model: ShelfModel, _ change: (inout TapeEdits) throws -> Void) -> Bool {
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
            changes = Array(changes.suffix(19)) + [previous]
            issue = nil
            savedEdit = SavedReviewEdit(previous:previous,saved:next,duration:clip.duration,undo:false)
            return true
        } catch { issue = error.localizedDescription; return false }
    }
    func undo(_ model: ShelfModel) {
        guard let prior = changes.last, let clip = model.take, historyID == clip.id, historyKey == clip.key else { return }
        do {
            let marks = (model.ready?.session?.moments.map(\.atMS) ?? []) + clip.moments.map(\.atMS)
            try prior.checked(duration:clip.duration,marks:marks)
            if apply(prior,model:model,clip:clip) {
                changes.removeLast()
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
        return model.change { book in
            try book.edit(clip.id) { item in
                guard item.key == clip.key else { throw ArchiveError("This recording changed. Reopen it before editing.") }
                item.decisions = value
            }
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
                if !analyzed { suggestions = TapeScenes.identify(frames:[],activity:report,durationMS:clip.duration) }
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

    func scan(clip: TakeLink, session: ArchiveSession) {
        guard !findingScenes, !readingLog, !loadingFilm, !fixture else { return }
        stopScan()
        let id = scanID, report = activity
        scanProgress = 0
        findingScenes = true
        scanIssue = nil
        scanner = Task.detached(priority:.utility) { [weak self] in
            do {
                var last = -1
                let result = try TapeScanner.scan(folder:clip.folder,session:session,check:{ try Task.checkCancellation() }) { value in
                    let percent = Int(99*value)
                    guard percent > last else { return }
                    last = percent
                    Task { @MainActor [weak self] in
                        guard let self, self.scanID == id, self.findingScenes else { return }
                        self.scanProgress = max(self.scanProgress ?? 0,Double(percent)/100)
                    }
                }
                try Task.checkCancellation()
                let found = TapeScenes.identify(frames:result.frames,activity:report,durationMS:clip.duration)
                try Task.checkCancellation()
                await self?.finish(id,found:found,film:result.thumbnails,error:nil)
            } catch {
                await self?.finish(id,found:nil,film:[],error:error.localizedDescription)
            }
        }
    }
    private func finish(_ id: UUID, found: [TapeChapter]?, film: [TapeThumbnail], error: String?) {
        guard scanID == id else { return }
        if let found { suggestions = found; self.film = film; analyzed = true }
        scanIssue = error
        stopScan()
    }

    func loadPair(at times: [Int], clip: TakeLink, session: ArchiveSession?) async {
        guard !fixture else { return }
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
