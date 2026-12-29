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
        if let playbackCheck {
            switch playbackCheck.kind {
            case .unstable: return "Unstable picture"
            case .held: return "Held picture"
            case .darkMotion: return "Dark and quiet"
            }
        }
        return candidate?.label ?? "Manual cut"
    }
}

struct ChapterChoice: Identifiable {
    let approval: ApprovedChapter
    var number = 0
    var derived = false
    var id: String { approval.suggestedMS.map { "hint-\($0)" } ?? approval.id.uuidString }
    var atMS: Int { approval.atMS }
    var title: String { approval.title }
    var label: String {
        let name = "Chapter \(number)"
        return title == name ? name : name + " · " + title
    }

    static func current(_ rows: [Self], at ms: Int) -> Self? {
        var low = 0, high = rows.count
        while low < high {
            let i = (low+high)/2
            if rows[i].atMS <= ms { low = i+1 } else { high = i }
        }
        return low == 0 ? nil : rows[low-1]
    }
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

    init(previous: TapeEdits, saved: TapeEdits, duration: Int, undo: Bool, origin: Int = 0, redo: Bool = false) {
        let trim = previous.removals != saved.removals || previous.kept != saved.kept
        let split = previous.splits != saved.splits
        page = trim ? .gaps : split ? .notes : .chapters
        if undo {
            title = "Change undone"
        } else if redo {
            title = "Change redone"
        } else if split {
            title = (saved.splits?.count ?? 0) > (previous.splits?.count ?? 0) ? "Split saved" : "Sections joined"
        } else if trim {
            title = previous.removals == saved.removals ? "Section kept" : "Trim saved"
        } else {
            title = previous.chapters == saved.chapters ? "Suggestions updated" : "Chapters updated"
        }
        if trim {
            let omitted = Self.omitted(by:saved,duration:duration)
            announcement = title + ". " + Spoken.count(saved.removals.count,"cut") + ", " + Spoken.time(omitted,precise:true) + " excluded from edited playback."
        } else if split {
            announcement = title + ". " + Spoken.count(saved.sections(duration:duration).count,"section") + "."
        } else {
            announcement = title + ". " + Spoken.count(saved.chapterList(origin:origin).count,"chapter") + " saved."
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
    @Published var sectionRange: Range<Int>?
    @Published var showStorage = false
    @Published var showTV = false
    var popoverOpen: Bool { showStorage || showTV }
    let trimDrag = TrimDrag()
    @Published private(set) var originMS = 0
    @Published var checkingStart: Int?
    // Choosing the same flag again should reveal a card scrolled out of view.
    @Published private(set) var flagRequest = UUID()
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
        // Tape and chapter names share the same commit points, including
        // switching clips, opening a sheet and quitting the app.
        if self === model.reviewDraft.desk && !model.saveTapeTitle() { return false }
        guard let draft = pendingName else { return true }
        guard self === model.reviewDraft.desk, let clip = model.take,
              let row = chapters(clip.edits).first(where:{ $0.approval.id == draft.id }) else { return false }
        var chapter = row.approval
        let text = draft.text.trimmingCharacters(in:.whitespacesAndNewlines)
        chapter.title = text.isEmpty ? "Chapter \(row.number)" : text
        if chapter.title == row.title { pendingName = nil; return true }
        chapter.numbered = text.isEmpty ? true : nil
        if row.derived { chapter.id = UUID() }
        guard edit(model,{ try $0.approve(chapter,origin:originMS,resetName:text.isEmpty) }) else { return false }
        if row.derived { chapterID = chapter.id.uuidString }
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
        guard zoomed, clip.duration > 0, let session, !fixture else { return }
        let span = viewport(clip.duration)
        let times = (0..<14).map { span.lowerBound+(2*$0+1)*span.count/28 }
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
    typealias HistoryEntry = (edits:TapeEdits,selection:String?,section:Range<Int>?)
    @Published private(set) var changes = [HistoryEntry]()
    @Published private var future = [HistoryEntry]()
    @Published private(set) var savedEdit: SavedReviewEdit?
    @Published var zoomed = false
    @Published var centerMS = 0
    // The viewport and playhead are independent. Screen positions round once,
    // on the source clock. This also keeps an anchor still on repeated zooms.
    @Published var zoomMS = 60_000
    var scrubbing = false

    func viewport(_ length: Int) -> Range<Int> {
        let duration = max(1,length)
        let size = zoomed ? min(duration,max(1,zoomMS)) : duration
        let start = min(duration-size,max(0,centerMS-size/2))
        return start..<(start+size)
    }

    func zoom(to size: Int, anchor: Int, length: Int) {
        let old = viewport(length)
        let next = min(max(1,length),max(1_000,size))
        let point = old.contains(anchor) || anchor == old.upperBound ? anchor : old.lowerBound+old.count/2
        let offset = Double(point-old.lowerBound)/Double(old.count)
        let start = max(0,min(length-next,point-Int((offset*Double(next)).rounded())))
        zoomMS = next
        centerMS = start+next/2
        zoomed = next < length
    }

    func pan(to start: Int, length: Int) {
        let old = viewport(length)
        let origin = max(0,min(length-old.count,start))
        if old.lowerBound != origin { centerMS = origin+old.count/2 }
    }

    func toggleDetail(at point: Int, length: Int) {
        if zoomed { zoomed = false }
        else {
            zoomMS = max(1_000,min(60_000,length/2))
            centerMS = point
            zoomed = zoomMS < length
        }
    }

    @Published var fixture = false
    private var current: DeskSource?
    private var historyID: UUID?
    private var historyKey: String?
    private var historyPath: String?

    private func ownsHistory(_ clip: TakeLink) -> Bool {
        historyID == clip.id && historyKey == clip.key && historyPath == clip.path
    }
    var sceneSearchResult: String? {
        guard analyzed else { return nil }
        return suggestions.isEmpty ? "No scene suggestions found" : Spoken.count(suggestions.count,"scene suggestion") + " found"
    }
    func savedEdit(for clip: TakeLink) -> SavedReviewEdit? {
        ownsHistory(clip) ? savedEdit : nil
    }

    func canEdit(in model: ShelfModel) -> Bool {
        // AppKit still routes bare Q and W to the Archive menu behind popovers.
        !popoverOpen && !model.screen.airPickerOpen && (fixture || model.canReviewOriginal)
    }

    func canPlayChapter(_ clip: TakeLink, in model: ShelfModel) -> Bool {
        canEdit(in:model) && model.player.available && model.player.link == clip.id && !model.transferring
    }

    func canUndo(_ clip: TakeLink) -> Bool {
        ownsHistory(clip) && !changes.isEmpty
    }
    func canRedo(_ clip: TakeLink) -> Bool {
        ownsHistory(clip) && !future.isEmpty
    }

    func addChapter(_ model: ShelfModel) {
        guard self === model.reviewDraft.desk, model.inReview, !model.reviewDraft.changing,
              canEdit(in:model), !model.player.auditioning, !findingScenes,
              let clip = model.take, clip.duration > 0, saveName(model) else { return }
        model.player.pause()
        let time = model.chapterPoint(model.player.editPoint,in:clip)
        placeChapter(nil,at:time,model:model)
        if issue == nil && page != .chapters {
            // The outgoing inspector may be much taller than the chapter
            // list. Mount its replacement at the final size before scrolling.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { page = .chapters }
        }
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
        let checks = plan.playbackChecks(activity?.playbackChecks ?? []).map { ReviewSlice(candidate:nil,omission:nil,playbackCheck:$0) }
        let other = plan.removals.filter { !known.contains($0.candidateMS ?? -1) }
            .map { ReviewSlice(candidate:nil,omission:$0) }
        return (list+checks+other).sorted { $0.start < $1.start }
    }

    func chapters(_ plan: TapeEdits) -> [ChapterChoice] {
        let list = plan.chapterList(origin:originMS)
        return list.enumerated().map { index,chapter in
            ChapterChoice(approval:chapter,number:index+1,derived:index == 0 && list.count > plan.chapters.count)
        }
    }

    func chapterPreviewTitle(at ms: Int) -> String {
        ms == originMS ? "Preview opening" : "Preview transition"
    }

    enum ChapterAction { case editTitle, seek, play, preview }

    func select(_ row: ChapterChoice, in model: ShelfModel, action: ChapterAction = .editTitle) {
        guard saveName(model) else { return }
        if action != .editTitle {
            if let field = titleField, field.currentEditor() != nil { field.window?.makeFirstResponder(nil) }
            chapterID = row.id
            focus = nil
        }
        checkingStart = nil
        centerMS = row.atMS
        if action == .preview {
            model.player.toggleChapterPreview(atMS:row.atMS)
            return
        }
        model.player.pause()
        model.player.seek(row.atMS)
        if action == .editTitle { focusChapter(row.id) }
        else { flagRequest = UUID() }
        if action == .play { model.player.play() }
    }

    func check(_ item: TapeEdits.Possible, in model: ShelfModel) {
        guard saveName(model) else { return }
        model.player.pause()
        if let clip = model.take { chapterID = ChapterChoice.current(chapters(clip.edits),at:item.atMS)?.id }
        checkingStart = item.atMS
        flagRequest = UUID()
        centerMS = item.atMS
        model.player.seek(item.atMS)
    }

    func decide(_ item: TapeEdits.Possible, at time: Int?, in model: ShelfModel) {
        guard saveName(model), let clip = model.take, clip.edits.pending.contains(item) else { return }
        if let time, !(originMS..<clip.duration).contains(time) { issue = "Choose a frame in this recording."; return }
        let saved = edit(model) { plan in
            if let time {
                let entry = ApprovedChapter(atMS:time,title:ApprovedChapter.openingTitle,suggestedMS:item.atMS,
                    numbered:true,evidence:item.evidence)
                try plan.approve(entry,origin:originMS)
            } else { plan.dismiss(item) }
        }
        guard saved else { return }
        checkingStart = nil
        if let time {
            focusChapter("hint-\(item.atMS)")
            model.player.pause()
            model.player.seek(time)
        } else { chapterID = ChapterChoice.current(chapters(clip.edits),at:item.atMS)?.id }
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
        guard !row.derived, saveName(model) else { return }
        model.player.pause()
        chapterID = row.id
        guard edit(model,{ $0.removeChapter(row.approval.id,origin:originMS) }), let clip = model.take else { return }
        checkingStart = nil
        let rest = chapters(clip.edits)
        if let next = rest.first(where:{ $0.atMS > row.atMS }) ?? rest.last {
            focusChapter(next.id)
            model.player.seek(next.atMS)
        } else { chapterID = nil }
    }

    func removeDetected(_ model: ShelfModel) {
        guard saveName(model) else { return }
        model.player.pause()
        if edit(model,{ $0.removeAutomaticChapters(origin:originMS) }), let clip = model.take {
            checkingStart = nil
            chapterID = selectedChapter(chapters(clip.edits))?.id
        }
    }

    func applyScenes(_ found: [TapeChapter], model: ShelfModel) {
        // A rescan can finish while the user is typing. Leave the field
        // editor and its Undo history alone.
        guard self === model.reviewDraft.desk else { return }
        guard edit(model,detected:true,{
            $0.addScenes(found,origin:originMS,replacing:true,editing:pendingName?.id)
        }) else { return }
        suggestions = found
        checkingStart = nil
        analyzed = true
        if let clip = model.take { chapterID = selectedChapter(chapters(clip.edits))?.id }
    }

    func placeChapter(_ row: ChapterChoice?, at time: Int, model: ShelfModel) {
        guard saveName(model), let clip = model.take else { return }
        guard time >= originMS, time < clip.duration else { issue = "Choose a point inside the recording."; return }
        if row == nil, let existing = chapters(clip.edits).first(where:{ $0.atMS == time }) {
            select(existing,in:model)
            return
        }
        if row == nil, let item = clip.edits.pending.first(where:{ $0.atMS == time }) {
            decide(item,at:time,in:model)
            return
        }
        model.player.pause()
        var chapter = row.flatMap { entry in clip.edits.chapters.first { $0.id == entry.approval.id } }
            ?? ApprovedChapter(atMS:time,title:ApprovedChapter.openingTitle,numbered:true)
        chapter.atMS = time
        if edit(model,{ try $0.approve(chapter,origin:originMS) }) {
            checkingStart = nil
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
        if !ownsHistory(clip) {
            changes.removeAll()
            future.removeAll()
            historyPath = clip.path
            savedEdit = nil
            historyID = clip.id
            historyKey = clip.key
        }
        let previous = clip.edits
        var next = previous
        do {
            try change(&next)
            if next.chapters != previous.chapters { next.renumber(origin:originMS) }
            guard next != previous else { issue = nil; return true }
            let marks = (model.ready?.session?.moments.map(\.atMS) ?? []) + clip.moments.map(\.atMS)
            try next.checked(duration:clip.duration,marks:marks)
            guard apply(next,model:model,clip:clip) else { return false }
            future.removeAll()
            if next.chapters != previous.chapters && model.latest == clip.mkv { model.latest = nil }
            if detected && !previous.chapters.contains(where:\.isAutomatic) && previous.possible == nil {
                let existing = Set(previous.chapters.map(\.id))
                let added = next.chapters.filter { $0.isAutomatic && !existing.contains($0.id) }
                changes = changes.map { old in
                    var plan = old.edits
                    plan.mergeDetected(added,origin:originMS)
                    plan.possible = next.possible
                    return (plan,old.selection,old.section)
                }
            } else {
                changes = Array(changes.suffix(19)) + [(previous,chapterID,sectionRange)]
            }
            issue = nil
            savedEdit = SavedReviewEdit(previous:previous,saved:next,duration:clip.duration,undo:false,origin:originMS)
            return true
        } catch { issue = error.localizedDescription; return false }
    }
    func undo(_ model: ShelfModel) { restore(model,redo:false) }
    func redo(_ model: ShelfModel) { restore(model,redo:true) }

    private func restore(_ model: ShelfModel, redo: Bool) {
        guard self === model.reviewDraft.desk, !model.reviewDraft.changing, saveName(model),
              let (prior,selection,section) = redo ? future.last : changes.last,
              let clip = model.take, ownsHistory(clip) else { return }
        do {
            let marks = (model.ready?.session?.moments.map(\.atMS) ?? []) + clip.moments.map(\.atMS)
            try prior.checked(duration:clip.duration,marks:marks)
            // AppKit still owns the displayed string in a focused field.
            // End that editing session before restoring a saved title.
            if let field = titleField, field.currentEditor() != nil {
                field.window?.makeFirstResponder(nil)
            }
            if apply(prior,model:model,clip:clip) {
                if redo {
                    changes.append((clip.edits,chapterID,sectionRange))
                    future.removeLast()
                } else {
                    future.append((clip.edits,chapterID,sectionRange))
                    changes.removeLast()
                }
                sectionRange = section
                if prior.chapters != clip.edits.chapters && model.latest == clip.mkv { model.latest = nil }
                checkingStart = nil
                if page == .chapters && prior.chapters != clip.edits.chapters {
                    let rows = chapters(prior)
                    if let row = rows.first(where:{ $0.id == selection }) ?? selectedChapter(rows) {
                        model.player.pause()
                        model.player.seek(row.atMS)
                        focusChapter(row.id)
                    } else { chapterID = nil }
                }
                issue = nil
                savedEdit = SavedReviewEdit(previous:clip.edits,saved:prior,duration:clip.duration,undo:!redo,origin:originMS,redo:redo)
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
        guard model.canReviewOriginal, let session = model.ready?.session,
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
        originMS = session?.segments.first?.startMS ?? clip.project?.originMS ?? 0
        guard source.ready, let session, session.finished, clip.matches(session) else {
            if !source.ready { stopScan() }
            return
        }
        if current == source && (activity != nil || loadIssue != nil) && !film.isEmpty { return }
        let moved = current?.key != source.key || current?.path != source.path
        if moved {
            if !ownsHistory(clip) {
                changes.removeAll()
                future.removeAll()
                savedEdit = nil
            }
            stopScan()
            resetScan()
            activity = nil; loadIssue = nil; film = []; pair = []; checkingStart = nil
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
        let id = scanID
        scanProgress = 0
        findingScenes = true
        scanIssue = nil
        scanner = Task.detached(priority:.utility) { [weak self,weak model] in
            do {
                var last = -1
                let result = try TapeScanner.chapters(folder:clip.folder,session:session,check:{ try Task.checkCancellation() }) { value in
                    let percent = Int(99*value)
                    guard percent > last else { return }
                    last = percent
                    Task { @MainActor [weak self] in
                        guard let self, self.scanID == id, self.findingScenes else { return }
                        self.scanProgress = max(self.scanProgress ?? 0,Double(percent)/100)
                    }
                }
                try Task.checkCancellation()
                await self?.finish(id,clip:clip,found:result.chapters,film:result.thumbnails,error:nil,model:model)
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
        return pair.first { $0.atMS == ms }
    }
    func loadPair(at times: [Int], clip: TakeLink, session: ArchiveSession?) async {
        guard !fixture, !times.allSatisfy({ comparisonFrame(at:$0) != nil }) else { return }
        pair = []
        guard !times.isEmpty, let session, !Task.isCancelled else { return }
        do {
            try await Task.sleep(for:.milliseconds(170))
            let job = Task.detached(priority:.utility) {
                try TapeScanner.preview(folder:clip.folder,session:session,atMS:times,playbackClock:true,check:{ try Task.checkCancellation() })
            }
            let result = try await withTaskCancellationHandler(operation:{ try await job.value },onCancel:{ job.cancel() })
            if !Task.isCancelled { pair = result }
        } catch {
            guard !Task.isCancelled else { return }
            scanIssue = error.localizedDescription
        }
    }
}
