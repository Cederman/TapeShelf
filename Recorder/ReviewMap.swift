// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A read-only edit decision list on the PAL recording clock. Every entry
// pairs a retained source interval with its position in the edited movie.
// Unmeasured gaps stay on the clock. Only explicitly excluded time closes.
struct ReviewMap: Equatable, Sendable {
    struct Span: Equatable, Sendable {
        let source: Range<Int>
        let edited: Range<Int>
    }
    let spans: [Span]
    let duration: Int
    let sourceLength: Int
    let joins: Set<Int>

    init(_ cuts: [ReviewedCut], duration: Int, range: ClipRange = ClipRange()) throws {
        self.duration = try ReviewedCut.retainedMS(cuts,duration:duration,range:range)
        sourceLength = duration
        let selection = try range.checked(duration)
        var source = selection.lowerBound/40*40, time = 0, entries = [Span]()
        func keep(until end: Int) {
            guard source < end else { return }
            let next = time+(end-source)
            entries.append(Span(source:source..<end,edited:time..<next))
            time = next
        }
        for cut in cuts {
            keep(until:cut.startMS)
            source = cut.endMS
        }
        keep(until:selection.upperBound)
        guard !entries.isEmpty, (time+39)/40*40 == self.duration else {
            throw ArchiveError("Check the cut boundaries in this recording.")
        }
        spans = entries
        joins = Set(cuts.map(\.endMS))
    }

    private func index(at time: Int, by key: KeyPath<Span,Range<Int>>) -> Int {
        var low = 0, high = spans.count
        while low < high {
            let mid = (low+high)/2
            if spans[mid][keyPath:key].upperBound <= time { low = mid+1 } else { high = mid }
        }
        return low
    }

    func editedMS(at point: Int) -> Int? {
        let i = index(at:point,by:\.source)
        guard i < spans.count, spans[i].source.contains(point) else { return nil }
        return spans[i].edited.lowerBound + (point-spans[i].source.lowerBound)
    }

    // Excluded time collapses to the join. Use the actual endpoint, since
    // playback can round the last partial frame up to a full PAL tick.
    func keptBefore(_ point: Int) -> Int {
        let i = index(at:point,by:\.source)
        guard i < spans.count else { return spans.last!.edited.upperBound }
        return spans[i].edited.lowerBound + max(0,point-spans[i].source.lowerBound)
    }

    func sourceMS(at time: Int) -> Int? {
        let i = index(at:time,by:\.edited)
        guard i < spans.count, spans[i].edited.contains(time) else { return nil }
        return spans[i].source.lowerBound + (time-spans[i].edited.lowerBound)
    }

    // On a join prefer the first retained picture to the right. A trailing
    // exclusion has no successor, so show the last kept frame instead.
    func retainedPoint(_ point: Int) -> Int {
        let i = index(at:point,by:\.source)
        guard i < spans.count else { return (spans.last!.source.upperBound-1)/40*40 }
        return max(point,spans[i].source.lowerBound)
    }

    func playback(from point: Int) -> [Range<Int>] {
        let i = index(at:point,by:\.source)
        guard i < spans.count else { return [] }
        var result = spans[i...].map(\.source)
        result[0] = max(point,result[0].lowerBound)..<result[0].upperBound
        return result
    }
}
