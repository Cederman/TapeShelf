// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// One sample per second of the unedited master. RGB24, 48 × 36, row major.
struct SceneFrame: Sendable {
    let atMS: Int
    let rgb: [UInt8]
}

struct TapeChapter: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case scene, resume }
    let atMS: Int
    var id: Int { atMS }
    let kind: Kind
    let strength: Double  // Relative ranking, not a calibrated probability.
    let detail: String
}

// Suggestions describe signal evidence. They cannot identify a location,
// distinguish a recording break from a stopped player, or establish a cut
// more precisely than the sampling interval. Never use them as edit points.
enum TapeScenes {
    private static let side = 10
    private static let spacingMS = 20_000

    static func identify(frames: [SceneFrame], activity: TapeActivity?, durationMS: Int) -> [TapeChapter] {
        guard ArchiveSession.times.contains(durationMS), durationMS > 0,
              activity == nil || activity?.durationMS == durationMS else { return [] }
        var detector = Detector()
        let ordered = frames.sorted { $0.atMS < $1.atMS }
        for (index, frame) in ordered.enumerated() {
            if index % 128 == 0 && Task.isCancelled { return [] }
            let t = frame.atMS
            guard (0..<durationMS).contains(t) else { continue }
            if (index > 0 && ordered[index-1].atMS == t) ||
               (index+1 < ordered.count && ordered[index+1].atMS == t) {
                detector.reset()
            } else { detector.observe(frame) }
        }
        return detector.results(activity:activity)
    }

    // Keep twenty small picture descriptions and the time span of each
    // likely break. During capture the verified log arrives after the video.
    struct Detector {
        private let clock: RecordingFormat.Clock
        private var context = [Appearance]()
        private var candidates = [(span:ClosedRange<Int>,chapter:TapeChapter)]()

        init(clock: RecordingFormat.Clock = .arrivalEnd) { self.clock = clock }

        mutating func reset() { context.removeAll(keepingCapacity:true) }

        mutating func observe(_ frame: SceneFrame) {
            guard let next = Appearance(frame) else { reset(); return }
            if let previous = context.last, !(700...1_300).contains(next.atMS-previous.atMS) { reset() }
            context.append(next)
            if context.count == side*2 {
                if let change = change(in:context,clock:clock) {
                    candidates.append((context[0].atMS...next.atMS,change))
                }
                context.removeFirst()
            }
        }

        func results(activity: TapeActivity?, limit: Int = .max) -> [TapeChapter] {
            var found = activity.map(returns) ?? []
            // A loss of signal can fall between two pictures. Reject any
            // comparison that spans even a short gap or damaged interval.
            let excluded = activity?.samples.filter { !$0.sceneContext } ?? []
            var cursor = 0
            for (span,chapter) in candidates {
                while cursor < excluded.count && excluded[cursor].endMS <= span.lowerBound { cursor += 1 }
                if cursor < excluded.count && excluded[cursor].startMS <= span.upperBound { continue }
                if let activity, span.upperBound >= activity.durationMS { continue }
                found.append(chapter)
            }
            return strongest(found,limit:limit)
        }
    }

    private static func strongest(_ found: [TapeChapter], limit: Int) -> [TapeChapter] {
        // Give returns priority over nearby changes and retain the strongest
        // change in a burst of edits. Adjacent buckets suffice at any length.
        var kept = [Int: TapeChapter]()
        for candidate in found.sorted(by: {
            if $0.kind != $1.kind { return $0.kind == .resume }
            if $0.strength != $1.strength { return $0.strength > $1.strength }
            return $0.atMS < $1.atMS
        }) {
            let bin = candidate.atMS / spacingMS
            let nearby = (bin-1...bin+1).contains { i in
                guard let other = kept[i] else { return false }
                return abs(candidate.atMS-other.atMS) < spacingMS
            }
            if !nearby { kept[bin] = candidate }
            if kept.count >= limit { break }
        }
        return kept.values.sorted { $0.atMS < $1.atMS }
    }

    private static func snap(_ ms: Int) -> Int { (ms+20)/40*40 }

    // The automatic trim decision and its bookmark veto are independent of
    // this navigation hint. Demand evidence close to BOTH sides of the gap.
    private static func returns(_ activity: TapeActivity) -> [TapeChapter] {
        let rows = activity.samples
        var index = 0
        var result = [TapeChapter]()
        for gap in activity.runs where gap.kind == .idle && gap.stableAudio &&
            gap.durationMS >= 15_000 && gap.before && gap.after {
            while index < rows.count && rows[index].endMS <= gap.startMS { index += 1 }
            let before = index-1
            while index < rows.count && rows[index].endMS <= gap.endMS { index += 1 }

            // The one-second interval straddling a transition can have
            // sound but little motion. Never bridge damaged or missing data.
            func sustained(_ start: Int, direction: Int) -> Bool {
                var j = start, lead = 0, active = 0
                while rows.indices.contains(j) {
                    let row = rows[j]
                    let length = row.endMS-row.startMS
                    if row.movingWithSound {
                        active += length
                        if active >= 2_000 { return true }
                    } else {
                        lead += length
                        if active > 0 || !row.material || lead > 2_000 { return false }
                    }
                    j += direction
                }
                return false
            }
            guard sustained(before, direction: -1), sustained(index, direction: 1) else { continue }
            let seconds = gap.durationMS/1_000
            result.append(TapeChapter(atMS: snap(gap.endMS), kind: .resume,
                strength: min(1, 0.8+Double(seconds)/300),
                detail: "Picture and sound returned after \(seconds) seconds of quiet blue input."))
        }
        return result
    }

    // A cut must stand out from camera motion on both sides. A different
    // look must then persist across both short and long comparisons. The
    // last two comparisons veto an excursion that returns to the same shot.
    private static func change(in frames: [Appearance], clock: RecordingFormat.Clock) -> TapeChapter? {
        let left = frames[side-1], right = frames[side]
        let step = left.distance(to: right)
        guard step >= 0.34 else { return nil }
        var variation: Float = 0
        var separation: Float = 0
        var votes = 0
        for offset in [1, 2, 4, 6, 8, 9] {
            let a = frames[side-1-offset], b = frames[side+offset]
            let same = (left.distance(to: a) + right.distance(to: b)) / 2
            let opposite = (left.distance(to: b) + right.distance(to: a)) / 2
            let across = a.distance(to: b)
            let margin = (opposite+across)/2 - same
            if margin >= 0.15 && across >= 0.26 { votes += 1 }
            else if offset >= 8 { return nil }
            variation += same
            separation += margin
        }
        variation /= 6
        separation /= 6
        guard votes >= 5, step > 1.6*variation+0.14, separation >= 0.24 else { return nil }
        let strength = min(1, Double(0.35*step+0.65*separation))
        return TapeChapter(atMS:clock == .sessionPTS ? right.atMS : snap(right.atMS),kind:.scene,strength:strength,
            detail: "The picture changed sharply and stayed different for about ten seconds.")
    }

    // Crop the edges where head switching and borders can dominate. A
    // softly binned palette captures overall colour independently of camera
    // position. Twenty local patches preserve coarse spatial composition.
    private struct Appearance {
        let atMS: Int
        private let tiles: [SIMD3<Float>]
        private let palette: [Float]

        init?(_ frame: SceneFrame) {
            let rgb = frame.rgb
            guard rgb.count == 48*36*3 else { return nil }
            var blocks = [SIMD3<Float>]()
            blocks.reserveCapacity(20)
            var mean: Float = 0, square: Float = 0
            var noise = 0
            for y in stride(from: 2, to: 34, by: 8) {
                for x in stride(from: 4, to: 44, by: 8) {
                    var r = 0, g = 0, b = 0
                    for row in y..<y+8 {
                        var i = (row*48+x)*3
                        var previous = 0
                        for pixel in 0..<8 {
                            let red = Int(rgb[i]), green = Int(rgb[i+1]), blue = Int(rgb[i+2])
                            r += red
                            g += green
                            b += blue
                            let luma = (red*3+green*6+blue)/10
                            if pixel > 0 { noise += abs(luma-previous) }
                            previous = luma
                            i += 3
                        }
                    }
                    let light = Float(r*3+g*6+b)/640
                    let scale = Float(max(r+g+b, 64*120))
                    mean += light
                    square += light*light
                    blocks.append(SIMD3(Float(r-g)/scale, Float(b-g)/scale, light))
                }
            }
            mean /= 20
            let contrast = sqrt(max(0, square/20-mean*mean))
            let grain = Float(noise)/1_120
            // Suppress black, white flashes, uniform decoder screens and
            // snow with large local differences but little spatial structure.
            guard mean > 15, mean < 240, contrast > 3,
                  grain < 24 || grain < 2*contrast+7 else { return nil }

            var bins = [Float](repeating: 0, count: 7*7)
            for i in blocks.indices {
                let tile = blocks[i]
                blocks[i].z = (tile.z-mean)/max(18,contrast)
                let u = max(0, min(5.999, tile.x*8+3))
                let v = max(0, min(5.999, tile.y*8+3))
                let base = Int(v)*7+Int(u)
                let dx = u-Float(Int(u)), dy = v-Float(Int(v))
                bins[base] += (1-dx)*(1-dy)
                bins[base+1] += dx*(1-dy)
                bins[base+7] += (1-dx)*dy
                bins[base+8] += dx*dy
            }
            self.atMS = frame.atMS
            tiles = blocks
            palette = bins
        }

        func distance(to other: Appearance) -> Float {
            var colour: Float = 0, local: Float = 0, layout: Float = 0
            var profile: Float = 0, band: Float = 0
            for i in palette.indices { colour += abs(palette[i]-other.palette[i]) }
            for i in tiles.indices {
                let d = tiles[i]-other.tiles[i]
                local += min(1, 3*(abs(d.x)+abs(d.y)))
                layout += min(1, 0.75*abs(d.z))
                band += d.z
                if i%5 == 4 {
                    profile += min(1, 0.75*abs(band/5))
                    band = 0
                }
            }
            // A monochrome change must also alter the broad distribution
            // of light from top to bottom. A sideways pan rarely does.
            let chromatic = 0.48*(colour/40) + 0.24*(local/20) + 0.28*(layout/20)
            let structural = 0.3*(layout/20) + 0.3*(profile/4)
            return max(chromatic, structural)
        }
    }
}
