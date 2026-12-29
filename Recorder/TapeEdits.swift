// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Every position lives on the unedited source clock. This metadata travels
// with one TakeLink (UUID and verified part fingerprint) through relinking.
struct TapeEdits: Codable, Equatable, Sendable {
    struct Omission: Identifiable, Codable, Equatable, Sendable {
        var id = UUID()
        var candidateMS: Int?  // nil for a manual cut
        var cut: ReviewedCut
    }
    // Older projects have no split list. Splitting changes only the
    // selectable sections. A boundary alone never shortens a movie.
    var splits: [Int]?
    var removals = [Omission]()
    var kept = Set<Int>()
    var chapters = [ApprovedChapter]()
    var dismissed = Set<Int>()
    struct Possible: Codable, Equatable, Identifiable, Sendable {
        let atMS: Int
        let evidence: ChapterEvidence
        var dismissed = false
        var id: Int { atMS }
    }
    var possible: [Possible]?
    var hasDismissed: Bool { !dismissed.isEmpty || possible?.contains(where:\.dismissed) == true }
    var pending: [Possible] {
        guard let possible else { return [] }
        let list = cuts
        let claimed = Set(chapters.map(\.atMS)).union(chapters.compactMap(\.suggestedMS)).union(dismissed)
        return possible.filter { item in
            !item.dismissed && !claimed.contains(item.atMS) &&
                !list.contains { ($0.startMS..<$0.endMS).contains(item.atMS) }
        }
    }
    var cuts: [ReviewedCut] { removals.map(\.cut).sorted { $0.startMS < $1.startMS } }
    var custom: Bool { !removals.isEmpty || !chapters.isEmpty }

    func checked(duration: Int, marks: [Int] = []) throws {
        guard duration > 0, ArchiveSession.times.contains(duration),
              removals.count <= 10_000, kept.count <= 100_000, dismissed.count <= 100_000,
              kept.allSatisfy({ (0..<duration).contains($0) }),
              dismissed.allSatisfy({ (0..<duration).contains($0) }),
              removals.allSatisfy({ !$0.cut.reason.isEmpty && $0.cut.reason.utf8.count <= 150 }),
              Set(removals.map(\.id)).count == removals.count else {
            throw ArchiveError("These changes do not match the saved recording.")
        }
        if let splits {
            guard splits.count <= 10_000, splits.allSatisfy({ $0 > 0 && $0 < duration && $0 % 40 == 0 }),
                  zip(splits,splits.dropFirst()).allSatisfy({ $0 < $1 }) else {
                throw ArchiveError("Check the split points in this recording.")
            }
        }
        let sourceTimes = removals.compactMap(\.candidateMS)
        guard Set(sourceTimes).count == sourceTimes.count, sourceTimes.allSatisfy({ (0..<duration).contains($0) && !kept.contains($0) }),
              dismissed.isDisjoint(with:chapters.compactMap(\.suggestedMS)) else {
            throw ArchiveError("Review each suggestion once. Undo the earlier choice to change it.")
        }
        let list = cuts
        let proposals = possible ?? []
        guard proposals.count <= 10_000, Set(proposals.map(\.atMS)).count == proposals.count,
              proposals.allSatisfy({ (0..<duration).contains($0.atMS) &&
                  ($0.evidence.beforeMS.map { (0..<duration).contains($0) } ?? true) }),
              chapters.allSatisfy({ $0.evidence?.beforeMS.map { (0..<duration).contains($0) } ?? true }) else {
            throw ArchiveError("Check the suggested chapter times in this recording.")
        }
        _ = try ReviewedCut.retainedMS(list,duration:duration)
        _ = try MovieChapter.mapped(chapters,duration:duration,cuts:list,forMP4:false)
        try Self.checkMarks(marks,cuts:list)
    }

    static func checkMarks(_ marks: [Int], cuts list: [ReviewedCut]) throws {
        if !marks.isEmpty {
            let sorted = marks.sorted()
            var index = 0
            for cut in list {
                while index < sorted.count && sorted[index] < cut.startMS { index += 1 }
                if index < sorted.count && sorted[index] < cut.endMS {
                    throw ArchiveError("This cut contains a marked moment. Adjust its edges or keep the section.")
                }
            }
        }
    }

    // A one-second measurement can straddle the last or the next scene.
    // Leave an additional second at each interior edge, and round inward.
    static func interval(_ run: TapeRun, duration: Int) -> ReviewedCut? {
        let start = run.startMS == 0 ? 0 : (run.startMS+1_000+39)/40*40
        let end = run.endMS == duration ? duration : (run.endMS-1_000)/40*40
        guard start >= 0, start < end, end <= duration, end-start < duration else { return nil }
        return ReviewedCut(startMS:start,endMS:end,reason:run.kind.rawValue)
    }

    func item(_ run: TapeRun) -> Omission? { removals.first { $0.candidateMS == run.id } }
    func protects(_ run: TapeRun) -> Bool {
        run.protected || chapters.contains { chapter in
            // A verified return can be later than the final measured
            // blank. Keep the marker on that picture. A manual change
            // restores the full protection around the chapter.
            if chapter.isAutomatic && run.after {
                if abs(chapter.atMS-run.endMS) <= 20 { return false }
                if chapter.evidence?.kind == .resume && chapter.atMS >= run.endMS { return false }
            }
            return chapter.atMS >= run.startMS-2_000 && chapter.atMS <= run.endMS+2_000
        }
    }

    mutating func keep(_ run: TapeRun) {
        removals.removeAll { $0.candidateMS == run.id }
        kept.insert(run.id)
    }
    mutating func include(_ item: Omission) {
        if let position = item.candidateMS { kept.remove(position) }
        removals.removeAll { $0.id == item.id || (item.candidateMS != nil && $0.candidateMS == item.candidateMS) }
        removals.append(item)
        removals.sort { $0.cut.startMS < $1.cut.startMS }
    }

    // Batch selection respects a previous explicit Keep, custom boundaries,
    // manual cuts, marked moments, and every chapter the user approved.
    func suggestions(_ runs: [TapeRun], duration: Int) -> [Omission] {
        let handled = Set(removals.compactMap(\.candidateMS)).union(kept)
        let current = cuts
        var index = 0
        var result = [Omission]()
        for run in runs where run.suggested && !handled.contains(run.id) && !protects(run) {
            guard let cut = Self.interval(run,duration:duration) else { continue }
            while index < current.count && current[index].endMS <= cut.startMS { index += 1 }
            if index < current.count && current[index].startMS < cut.endMS { continue }
            result.append(Omission(candidateMS:run.id,cut:cut))
        }
        return result
    }

    // The full movie has an opening even when its first saved marker is
    // later. Derive it without putting a bookmark in a possible head cut.
    func chapterList(origin: Int) -> [ApprovedChapter] {
        var list = ApprovedChapter.numbered(chapters,origin:origin)
        if let first = list.first, first.atMS > origin {
            list.insert(ApprovedChapter(id:Self.openingID,atMS:origin,title:ApprovedChapter.openingTitle,numbered:true),at:0)
        }
        return list
    }

    static let openingID = UUID(uuidString:"812BC50B-D471-417B-92CB-2AC1E4A2CA95")!

    mutating func renumber(origin: Int) {
        chapters = ApprovedChapter.numbered(chapters,origin:origin)
    }

    // A rescan may move the estimate from a one-second sample to the
    // adjacent frame. Match the original suggestion even after a user move.
    mutating func addScenes(_ scenes: [TapeChapter], origin: Int = 0,
                            replacing: Bool = false, editing: UUID? = nil) {
        let old = chapters.filter { $0.isAutomatic && $0.generated && $0.id != editing }
        var choices = possible ?? []
        if replacing {
            chapters.removeAll { $0.isAutomatic && $0.generated && $0.id != editing }
            choices.removeAll { !$0.dismissed }
        }
        var handled = Set(chapters.compactMap(\.suggestedMS)).union(dismissed)
        handled.formUnion(choices.map(\.atMS))
        let sorted = handled.sorted()
        let manual = chapters.indices.filter { chapters[$0].suggestedMS == nil }
        let list = cuts
        var entries = [Int:ApprovedChapter]()
        var assigned = Set<UUID>()
        var cursor = 0, cut = 0
        for scene in scenes.sorted(by:{ $0.atMS < $1.atMS }) {
            let t = scene.atMS
            guard t >= origin, ArchiveSession.times.contains(t) else { continue }
            while cut < list.count && list[cut].endMS <= t { cut += 1 }
            guard cut == list.count || t < list[cut].startMS else { continue }
            let lower = min(t-1_200,scene.beforeMS ?? t)
            while cursor < sorted.count && sorted[cursor] < t-1_200 { cursor += 1 }
            if cursor < sorted.count && sorted[cursor] <= t+1_200 { continue }
            if lower < t-1_200 && sorted[..<cursor].last.map({ $0 >= lower }) == true { continue }
            guard handled.insert(t).inserted else { continue }
            if let i = manual.first(where:{ chapters[$0].suggestedMS == nil && abs(chapters[$0].atMS-t) <= 1_200 }) {
                chapters[i].suggestedMS = t
                continue
            }
            guard !chapters.contains(where:{ $0.atMS == t }) else { continue }
            let evidence = ChapterEvidence(scene)
            if scene.possible {
                choices.append(Possible(atMS:t,evidence:evidence))
            } else {
                let prior = old.first { (lower...t+1_200).contains($0.atMS) && !assigned.contains($0.id) }
                let id = prior?.id ?? UUID()
                assigned.insert(id)
                entries[t] = ApprovedChapter(id:id,atMS:t,title:ApprovedChapter.openingTitle,suggestedMS:t,
                    automatic:true,numbered:true,evidence:evidence)
            }
        }
        possible = choices.isEmpty ? nil : choices.sorted { $0.atMS < $1.atMS }
        chapters.append(contentsOf:entries.values)
        renumber(origin:origin)
    }

    mutating func restoreScenes(origin: Int) {
        if var items = possible {
            for i in items.indices { items[i].dismissed = false }
            possible = items
        }
        let times = dismissed
        dismissed.removeAll()
        addSceneTimes(Array(times),origin:origin)
        // A cut may still cover a suggestion.
        dismissed = times.subtracting(chapters.compactMap(\.suggestedMS))
    }

    mutating func removeChapter(_ id: UUID, origin: Int) {
        guard let index = chapters.firstIndex(where:{ $0.id == id }) else { return }
        let removed = chapters.remove(at:index)
        if let source = removed.suggestedMS { dismissed.insert(source) }
        renumber(origin:origin)
    }

    mutating func removeAutomaticChapters(origin: Int = 0) {
        dismissed.formUnion(chapters.filter(\.isAutomatic).map(\.atMS))
        chapters.removeAll { $0.isAutomatic }
        renumber(origin:origin)
    }

    mutating func dismiss(_ item: Possible) {
        if let i = possible?.firstIndex(where:{ $0.atMS == item.atMS }) { possible?[i].dismissed = true }
    }

    // Carry a new scan through older Undo entries. Keep the same chapter
    // IDs and names when an unrelated trim or title edit is undone.
    mutating func mergeDetected(_ added: [ApprovedChapter], origin: Int = 0) {
        let entries = Dictionary(uniqueKeysWithValues:added.map { ($0.atMS,$0) })
        addSceneTimes(Array(entries.keys),origin:origin,entries:entries)
    }

    private mutating func addSceneTimes(_ times: [Int], origin: Int, entries: [Int:ApprovedChapter] = [:]) {
        var handled = Set(chapters.compactMap(\.suggestedMS)).union(dismissed)
        var occupied = Set(chapters.map(\.atMS))
        let manual = Dictionary(chapters.indices.compactMap { i in
            chapters[i].suggestedMS == nil ? (chapters[i].atMS,i) : nil
        },uniquingKeysWith:{ first,_ in first })
        let cuts = self.cuts
        var position = 0
        for time in times.sorted() {
            while position < cuts.count && cuts[position].endMS <= time { position += 1 }
            guard time >= origin, position == cuts.count || time < cuts[position].startMS,
                  handled.insert(time).inserted else { continue }
            if let index = manual[time] {
                // A manual marker already covers this suggestion. Remember
                // the match so a later move or removal also survives a rescan.
                chapters[index].suggestedMS = time
                continue
            }
            guard occupied.insert(time).inserted else { continue }
            if let entry = entries[time] {
                chapters.append(entry)
                continue
            }
            chapters.append(ApprovedChapter(atMS:time,title:ApprovedChapter.openingTitle,suggestedMS:time,automatic:true,numbered:true))
        }
        renumber(origin:origin)
    }

    mutating func approve(_ chapter: ApprovedChapter, origin: Int = 0, resetName: Bool = false) throws {
        var entry = chapter
        entry.title = try ApprovedChapter.normalizedTitle(chapter.title)
        if let prior = chapters.first(where:{ $0.id == chapter.id }) {
            if prior.title != entry.title { entry.numbered = resetName ? true : nil }
            else if prior.generated { entry.numbered = true }
            if prior.atMS != entry.atMS || prior.title != entry.title { entry.automatic = nil }
        }
        if let original = chapter.suggestedMS { dismissed.remove(original) }
        possible?.removeAll { $0.atMS == chapter.suggestedMS || $0.atMS == chapter.atMS }
        if possible?.isEmpty == true { possible = nil }
        chapters.removeAll { $0.id == chapter.id }
        chapters.append(entry)
        renumber(origin:origin)
    }
}
