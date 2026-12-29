// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

struct EditSection: Equatable, Identifiable {
    let range: Range<Int>
    let omission: TapeEdits.Omission?
    var id: Int { range.lowerBound }
    var excluded: Bool { omission != nil }
}

enum TrimEdge { case start, end }

extension TapeEdits {
    // A long dark ending can contain many separate observations. After a
    // trim only offer checks that still have a minute of retained footage.
    // Recompute from the original observations so Undo restores them too.
    func playbackChecks(_ checks: [TapePlaybackCheck]) -> [TapePlaybackCheck] {
        guard !removals.isEmpty, checks.contains(where:{ $0.kind == .darkMotion }) else { return checks }
        let removed = cuts
        var result = [TapePlaybackCheck](), i = 0
        for check in checks {
            guard check.kind == .darkMotion else { result.append(check); continue }
            let end = check.interval.upperBound
            var start = check.interval.lowerBound
            func keep(to limit: Int) {
                if limit-start >= TapePlaybackCheck.minimumDarkMS {
                    result.append(.init(kind:.darkMotion,interval:start..<limit))
                }
            }
            // Both the signal checks and validated cuts are in source order.
            while i < removed.count && removed[i].startMS < end {
                let cut = removed[i]
                keep(to:cut.startMS)
                start = max(start,cut.endMS)
                if start >= end { break }
                i += 1
            }
            keep(to:end)
        }
        return result
    }

    // Keep each saved cut independently restorable. Boundaries covered by
    // a later cut reappear when that cut is restored.
    func sections(duration: Int) -> [EditSection] {
        let points = splits ?? []
        var result = [EditSection]()
        var cursor = 0, index = 0
        func kept(to end: Int) {
            while index < points.count, points[index] <= end {
                let ms = points[index]
                index += 1
                if ms > cursor {
                    result.append(EditSection(range:cursor..<ms,omission:nil))
                    cursor = ms
                }
            }
            if cursor < end { result.append(EditSection(range:cursor..<end,omission:nil)) }
        }
        for item in removals.sorted(by:{ $0.cut.startMS < $1.cut.startMS }) {
            kept(to:item.cut.startMS)
            result.append(EditSection(range:item.cut.startMS..<item.cut.endMS,omission:item))
            cursor = item.cut.endMS
        }
        kept(to:duration)
        return result
    }

    mutating func split(at ms: Int, duration: Int) throws {
        guard ms%40 == 0, sections(duration:duration).contains(where:{
            !$0.excluded && $0.id < ms && ms < $0.range.upperBound
        }) else { throw ArchiveError("Choose a frame inside a kept section.") }
        splits = ((splits ?? []) + [ms]).sorted()
    }

    mutating func join(at ms: Int) {
        splits?.removeAll { $0 == ms }
        if splits?.isEmpty == true { splits = nil }
    }

    mutating func toggle(_ section: EditSection, duration: Int) throws {
        guard sections(duration:duration).contains(section) else {
            throw ArchiveError("Select the section again. Its boundaries have changed.")
        }
        if let item = section.omission {
            removals.removeAll { $0.id == item.id }
            if let source = item.candidateMS { kept.insert(source) }
        } else {
            guard section.range.count < duration else { throw ArchiveError("Split the recording before excluding a section.") }
            include(.init(cut:ReviewedCut(startMS:section.id,endMS:section.range.upperBound,reason:"Excluded section")))
        }
    }

    // Moving a handle outwards restores only the newly exposed interval.
    // Moving it inwards appends the skipped material without coalescing
    // existing decisions or losing their Smart Trim provenance.
    mutating func trim(_ edge: TrimEdge, to ms: Int, duration: Int) throws {
        let timeline = try ReviewMap(cuts,duration:duration)
        let start = timeline.spans.first!.source.lowerBound
        let end = timeline.spans.last!.source.upperBound
        guard ms >= 0, ms <= duration, ms%40 == 0 || ms == duration,
              edge == .start ? ms < end : ms > start else {
            throw ArchiveError("Keep at least one frame between the trim handles.")
        }
        let old = edge == .start ? start : end
        guard ms != old else { return }
        let delta = min(old,ms)..<max(old,ms)
        let inward = edge == .start ? ms > old : ms < old
        if inward {
            for span in timeline.spans {
                let range = span.source.clamped(to:delta)
                if range.isEmpty { continue }
                removals.append(.init(cut:ReviewedCut(startMS:range.lowerBound,endMS:range.upperBound,
                                                       reason:edge == .start ? "Trim start" : "Trim end")))
            }
            removals.sort { $0.cut.startMS < $1.cut.startMS }
        } else {
            var result = [Omission]()
            for var item in removals {
                let cut = item.cut
                guard delta.overlaps(cut.startMS..<cut.endMS) else { result.append(item); continue }
                let a = edge == .start ? cut.startMS : ms
                let b = edge == .start ? ms : cut.endMS
                if a < b {
                    item.cut = ReviewedCut(startMS:a,endMS:b,reason:cut.reason)
                    result.append(item)
                } else if let source = item.candidateMS { kept.insert(source) }
            }
            removals = result
        }
    }
}
