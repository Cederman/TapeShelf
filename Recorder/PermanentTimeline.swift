// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A saved exclusion is half open. The clock stops at the last actual
// packet, even when playback rounds the last PAL tick up to 40 ms.
struct PermanentTimeline: Sendable {
    let map: ReviewMap
    let cuts: [ReviewedCut]
    let length: Int

    init(_ project: RecordingProject, session: ArchiveSession) throws {
        guard project.matches(session), session.portable, session.failure == nil,
              session.media == .elgatoPAL, session.finished, project.originMS == 0 else {
            throw ArchiveError("To delete excluded parts, open a finished PAL project that starts at zero.")
        }
        let marks = project.moments.map(\.atMS) + session.moments.map(\.atMS)
        guard !project.edits.removals.isEmpty else { throw ArchiveError("Exclude a section first.") }
        try project.edits.checked(duration:project.durationMS,marks:marks)
        cuts = project.edits.cuts
        map = try ReviewMap(cuts,duration:project.durationMS)
        length = project.durationMS - cuts.reduce(0) { $0 + ($1.endMS - $1.startMS) }
        guard length > 0, (length+39)/40*40 == map.duration,
              marks.allSatisfy({ (0..<project.durationMS).contains($0) }) else {
            throw ArchiveError("Check the saved cuts and bookmarks before continuing.")
        }
        _ = try excerpt(project.trim)
    }

    var ending: Bool { map.spans.count == 1 && map.spans[0].source.lowerBound == 0 }
    var beginning: Bool { map.spans.count == 1 && map.spans[0].source.upperBound == map.sourceLength }

    // A boundary inside an exclusion collapses to the join. A bookmark
    // inside an exclusion must instead stop the operation.
    func boundary(_ point: Int) -> Int {
        map.keptBefore(point)
    }

    func excerpt(_ original: ClipRange) throws -> ClipRange {
        guard original.trimmed else { return original }
        let source = try original.checked(map.sourceLength)
        let lower = boundary(source.lowerBound), upper = boundary(source.upperBound)
        guard upper > lower else {
            throw ArchiveError("The exclusions cover your entire saved excerpt. Change its In and Out points or restore the section first.")
        }
        return ClipRange(start:lower,end:original.end == nil ? nil : upper)
    }

    func events(_ old: [ArchiveEvent]) -> [ArchiveEvent] {
        old.compactMap { event in
            var moved = event
            if let end = event.throughMS, end > event.atMS {
                let start = boundary(event.atMS), until = boundary(end)
                guard start < until else { return nil }
                moved.atMS = start
                moved.throughMS = until
            } else {
                guard let start = map.editedMS(at:event.atMS) else { return nil }
                moved.atMS = start
                if event.throughMS != nil { moved.throughMS = start }
            }
            return moved
        }
    }

    func decisions(_ old: TapeEdits) throws -> TapeEdits {
        var next = TapeEdits()
        let splitPoints = Set((old.splits ?? []).compactMap(map.editedMS(at:)).filter { $0 > 0 && $0 < length })
        next.splits = splitPoints.isEmpty ? nil : splitPoints.sorted()
        next.kept = Set(old.kept.compactMap(map.editedMS(at:)))
        next.dismissed = Set(old.dismissed.compactMap(map.editedMS(at:)))
        func evidence(_ old: ChapterEvidence) -> ChapterEvidence {
            ChapterEvidence(beforeMS:old.beforeMS.flatMap(map.editedMS(at:)),kind:old.kind)
        }
        next.possible = old.possible?.compactMap { item in
            guard let time = map.editedMS(at:item.atMS) else { return nil }
            return TapeEdits.Possible(atMS:time,evidence:evidence(item.evidence),dismissed:item.dismissed)
        }
        next.chapters = try old.chapters.map { chapter in
            guard let time = map.editedMS(at:chapter.atMS) else {
                throw ArchiveError("Move the chapter out of the excluded section first.")
            }
            var result = chapter
            result.atMS = time
            result.suggestedMS = chapter.suggestedMS.flatMap(map.editedMS(at:))
            result.evidence = chapter.evidence.map(evidence)
            if result.suggestedMS == nil { result.automatic = nil }
            return result
        }
        next.renumber(origin:0)
        try next.checked(duration:length)
        return next
    }

    func session(_ old: ArchiveSession, parts: [SegmentInfo], in folder: URL) throws -> ArchiveSession {
        var next = old
        next.projectLayout = 1
        next.master = nil
        next.id = UUID()
        next.segments = parts
        next.incomingMS = length
        guard next.finished, next.lengthMS == length, parts.first?.startMS == 0 else {
            throw ArchiveError("The cut ends in a signal gap. Move the cut to a nearby frame and try again.")
        }
        next.events = events(old.events)
        next.manualJoinsMS = old.manualJoinsMS?.compactMap(map.editedMS(at:))
        next.clockEvidence = nil
        next.evidence = nil
        if let log = old.captureLog {
            let clock = try SignalClock(log.retained,length:old.lengthMS)
            next.captureLog?.retained = try clock.retaining(map.spans)
        }
        next.finishReason = "Permanently shortened from \(ArchiveSession.time(old.lengthMS)). The capture log, when present, uses the original times."
        next.moments = try old.moments.map { mark in
            let reference = try bookmark(mark.atMS,in:next,folder:folder)
            var moved = mark
            moved.atMS = reference.atMS
            moved.part = reference.part
            moved.frame = reference.frame
            moved.uncertain = mark.uncertain == true || reference.uncertain
            return moved
        }
        next.state = next.hasIssues ? "Saved with issues" : "Verified"
        return next
    }

    private func bookmark(_ point: Int, in session: ArchiveSession, folder: URL) throws -> SavedMoment {
        guard let time = map.editedMS(at:point) else { throw ArchiveError("Restore the section containing the bookmark first.") }
        return try SavedMoment(name:"",at:time,in:session,folder:folder)
    }

    func project(_ old: RecordingProject, session: ArchiveSession, in folder: URL) throws -> RecordingProject {
        var next = try RecordingProject(session)
        next.notes = old.notes
        next.trim = try excerpt(old.trim)
        next.edits = try decisions(old.edits)
        next.moments = try old.moments.map { mark in
            var moved = try bookmark(mark.atMS,in:session,folder:folder)
            moved.id = mark.id
            moved.name = mark.name
            moved.uncertain = mark.uncertain || moved.uncertain
            return moved
        }
        try next.edits.checked(duration:length,marks:session.moments.map(\.atMS)+next.moments.map(\.atMS))
        return next
    }
}

// Translate the original measurements without changing the sealed log.
// A measurement across a join cannot describe the new picture or sound.
struct SignalClock {
    private let spans: [ReviewMap.Span]
    init(_ saved: [Range<Int>]?, length: Int) throws {
        let intervals = saved ?? [0..<length]
        var offset = 0, previous = 0, result = [ReviewMap.Span]()
        for range in intervals {
            guard range.lowerBound >= previous, range.upperBound <= ArchiveSession.times.upperBound,
                  !range.isEmpty, range.count <= length-offset else {
                throw ArchiveError("The signal log times don’t match the recording.")
            }
            result.append(.init(source:range,edited:offset..<(offset+range.count)))
            offset += range.count
            previous = range.upperBound
        }
        guard offset == length else { throw ArchiveError("The recording and signal log have different lengths.") }
        spans = result
    }

    func time(_ start: Int, through end: Int) -> Int? {
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo+hi)/2
            if spans[mid].source.upperBound <= start { lo = mid+1 } else { hi = mid }
        }
        guard lo < spans.count, spans[lo].source.contains(start), end <= spans[lo].source.upperBound else { return nil }
        return spans[lo].edited.lowerBound + start-spans[lo].source.lowerBound
    }

    func boundary(_ point: Int) -> Int {
        var lo = 0, hi = spans.count
        while lo < hi {
            let mid = (lo+hi)/2
            if spans[mid].source.upperBound <= point { lo = mid+1 } else { hi = mid }
        }
        guard lo < spans.count else { return spans.last?.edited.upperBound ?? 0 }
        return spans[lo].edited.lowerBound + max(0,point-spans[lo].source.lowerBound)
    }

    func retaining(_ kept: [ReviewMap.Span]) throws -> [Range<Int>] {
        var result = [Range<Int>](), i = 0
        for span in kept {
            while i < spans.count && spans[i].edited.upperBound <= span.source.lowerBound { i += 1 }
            while i < spans.count && spans[i].edited.lowerBound < span.source.upperBound {
                let overlap = spans[i].edited.clamped(to:span.source)
                let shift = spans[i].source.lowerBound-spans[i].edited.lowerBound
                result.append((overlap.lowerBound+shift)..<(overlap.upperBound+shift))
                if spans[i].edited.upperBound > span.source.upperBound { break }
                i += 1
            }
        }
        guard result.count <= 100_000 else { throw ArchiveError("Too many separate cuts to preserve the signal log.") }
        return result
    }
}
