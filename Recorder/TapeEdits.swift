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
    var removals = [Omission]()
    var kept = Set<Int>()
    var chapters = [ApprovedChapter]()
    var dismissed = Set<Int>()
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
        let sourceTimes = removals.compactMap(\.candidateMS)
        guard Set(sourceTimes).count == sourceTimes.count, sourceTimes.allSatisfy({ (0..<duration).contains($0) && !kept.contains($0) }),
              dismissed.isDisjoint(with:chapters.compactMap(\.suggestedMS)) else {
            throw ArchiveError("Review each suggestion once. Undo the earlier choice to change it.")
        }
        let list = cuts
        _ = try ReviewedCut.retainedMS(list,duration:duration)
        _ = try MovieChapter.mapped(chapters,duration:duration,cuts:list)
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
        run.protected || chapters.contains { $0.atMS >= run.startMS-2_000 && $0.atMS <= run.endMS+2_000 }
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

    mutating func approve(_ chapter: ApprovedChapter) throws {
        var entry = chapter
        entry.title = try ApprovedChapter.normalizedTitle(chapter.title)
        if let original = chapter.suggestedMS { dismissed.remove(original) }
        chapters.removeAll { $0.id == chapter.id }
        chapters.append(entry)
        chapters.sort { $0.atMS < $1.atMS }
    }
}
