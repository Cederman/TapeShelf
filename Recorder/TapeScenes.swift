// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// One sample per second of the unedited master. RGB24, 48 × 36, row major.
struct SceneFrame: Sendable {
    let atMS: Int
    let rgb: [UInt8]
}

struct TapeChapter: Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case scene, resume

        var reason: String {
            self == .resume ? "The picture changed after a break in the signal." :
                "The picture changed and the new scene continued."
        }
    }
    let atMS: Int
    var id: Int { atMS }
    let kind: Kind
    let strength: Double  // Relative ranking, not a calibrated probability.
    let detail: String
    var possible = false
    var beforeMS: Int?
}

// Only times and the kind of break travel with the project. The reference
// picture can be fetched again from a checked original.
struct ChapterEvidence: Codable, Equatable, Sendable {
    let beforeMS: Int?
    let kind: TapeChapter.Kind

    init(beforeMS: Int?, kind: TapeChapter.Kind) {
        self.beforeMS = beforeMS
        self.kind = kind
    }

    init(_ scene: TapeChapter) {
        beforeMS = scene.beforeMS
        kind = scene.kind
    }
}

// The PAL fallback samples one picture a second. The background scan and
// Find Scenes check both fields of every frame. Neither selects any cuts.
enum TapeScenes {
    static let samplesPerSide = 10
    private static let spacingMS = 20_000

    // A PAL frame can be equally close on either side of the midpoint.
    // Keep the first in a tie, including across part boundaries.
    static func second(_ ms: Int) -> Int { ms/1_000 }
    static func nearerMidpoint(_ ms: Int, than prior: Int?) -> Bool {
        guard let prior else { return true }
        return abs(ms%1_000-500) < abs(prior%1_000-500)
    }

    // Ordered inputs retain one picture. A missing picture can close the
    // preceding second without becoming a sample itself.
    struct Sampler<Picture> {
        private var pending: (ms:Int,picture:Picture)?

        mutating func observe(_ picture: Picture?, at ms: Int) -> Picture? {
            var completed: Picture?
            if let prior = pending, second(prior.ms) != second(ms) { completed = finish() }
            if let picture, nearerMidpoint(ms,than:pending?.ms) { pending = (ms,picture) }
            return completed
        }

        mutating func finish() -> Picture? {
            defer { pending = nil }
            return pending?.picture
        }
    }

    static func bluePixel(_ r: Int, _ g: Int, _ b: Int) -> Bool {
        r < 50 && g < 55 && b > 130
    }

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
        private var previousMS: Int?
        private var beforeLoss = [Appearance]()
        private var returnsChecked = [(span:ClosedRange<Int>,change:TapeChapter?)]()

        init(clock: RecordingFormat.Clock = .arrivalEnd) { self.clock = clock }

        mutating func reset() {
            previousMS = nil
            context.removeAll(keepingCapacity:true)
            beforeLoss.removeAll(keepingCapacity:true)
        }

        mutating func observe(_ frame: SceneFrame) {
            guard frame.rgb.count == 48*36*3, ArchiveSession.times.contains(frame.atMS) else { reset(); return }
            if let previousMS, !(700...1_300).contains(frame.atMS-previousMS) { reset() }
            previousMS = frame.atMS
            // A skipped sample or pause resets both sides. A recorded blue,
            // dark or noisy picture still lets us compare what came back.
            guard let next = Appearance(frame) else {
                if context.count >= samplesPerSide { beforeLoss = Array(context.suffix(samplesPerSide)) }
                context.removeAll(keepingCapacity:true)
                return
            }
            context.append(next)
            if context.count == samplesPerSide, let prior = beforeLoss.last {
                let span = prior.atMS...context[0].atMS
                let change = change(in:beforeLoss+context,clock:clock).map { found in
                    TapeChapter(atMS:found.atMS,kind:.resume,strength:found.strength,
                        detail:"A different scene followed a break in the picture.",possible:true,beforeMS:found.beforeMS)
                }
                returnsChecked.append((span,change))
                beforeLoss.removeAll(keepingCapacity:true)
            }
            if context.count == samplesPerSide*2 {
                if let change = change(in:context,clock:clock) {
                    candidates.append((context[0].atMS...next.atMS,change))
                }
                context.removeFirst()
            }
        }

        func results(activity: TapeActivity?) -> [TapeChapter] {
            var found = [TapeChapter]()
            let measured = activity.map { returns($0.samples,clock:clock) } ?? []
            var index = 0
            for item in returnsChecked {
                while index < measured.count && measured[index].atMS < item.span.lowerBound {
                    found.append(measured[index])
                    index += 1
                }
                let match = index < measured.count && measured[index].atMS <= item.span.upperBound + 1_000
                if match {
                    // A long idle interval can interrupt the very same shot.
                    if let change = item.change {
                        var chapter = measured[index]
                        chapter.beforeMS = change.beforeMS
                        found.append(chapter)
                    }
                    index += 1
                } else if let change = item.change { found.append(change) }
            }
            found.append(contentsOf:measured.dropFirst(index))
            // Keep the clean-shot test strict. A warning on its own tells
            // us nothing about the footage on either side.
            let excluded = activity?.samples.filter { !$0.sceneContext } ?? []
            var cursor = 0
            for (span,chapter) in candidates {
                while cursor < excluded.count && excluded[cursor].endMS <= span.lowerBound { cursor += 1 }
                if cursor < excluded.count && excluded[cursor].startMS <= span.upperBound { continue }
                if let activity, span.upperBound >= activity.durationMS { continue }
                found.append(chapter)
            }
            return strongest(found)
        }
    }

    private static func preferred(_ a: TapeChapter, _ b: TapeChapter) -> Bool {
        if a.possible != b.possible { return !a.possible }
        if a.kind != b.kind { return a.kind == .resume }
        if a.strength != b.strength { return a.strength > b.strength }
        return a.atMS < b.atMS
    }

    // Leave room for the opening in a reviewed MP4. Preserve the exact
    // starts from either detector, including closely spaced Vision results.
    static func recordingStarts(_ found: [TapeChapter]) -> [TapeChapter] {
        let limit = ApprovedChapter.maximumCount-1
        guard found.count > limit else { return found }
        return found.sorted(by:preferred).prefix(limit).sorted { $0.atMS < $1.atMS }
    }

    private static func strongest(_ found: [TapeChapter]) -> [TapeChapter] {
        // Give returns priority over nearby changes and retain the strongest
        // change in a burst of edits. Adjacent buckets suffice at any length.
        var kept = [Int: TapeChapter]()
        for candidate in found.sorted(by:preferred) {
            let bin = candidate.atMS / spacingMS
            let nearby = (bin-1...bin+1).contains { i in
                guard let other = kept[i] else { return false }
                return abs(candidate.atMS-other.atMS) < spacingMS
            }
            if !nearby { kept[bin] = candidate }
        }
        return kept.values.sorted { $0.atMS < $1.atMS }
    }

    static func snap(_ ms: Int, clock: RecordingFormat.Clock = .arrivalEnd) -> Int {
        clock == .sessionPTS ? ms : (ms+19)/40*40
    }

    // Capture can skip pictures under load. Use only the signal readings
    // for this fallback. A bookmark, cut or trim suggestion is irrelevant
    // to whether the picture and sound returned.
    private static func returns(_ rows: [TapeSample],clock: RecordingFormat.Clock) -> [TapeChapter] {
        var index = 0
        var result = [TapeChapter]()
        while index < rows.count {
            let start = index
            index += 1
            guard rows[start].kind == .idle else { continue }
            while index < rows.count && rows[index].kind == .idle { index += 1 }
            let duration = rows[index-1].endMS-rows[start].startMS
            guard duration >= 15_000, start > 0, index < rows.count else { continue }
            let quiet = rows[start..<index]
            func steady(_ key: KeyPath<TapeSample,Double>) -> Bool {
                let levels = quiet.lazy.map { $0[keyPath:key] }
                return (levels.max() ?? 0)-(levels.min() ?? 0) <= 3
            }
            guard steady(\.leftFloorDB), steady(\.rightFloorDB) else { continue }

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
            guard sustained(start-1, direction: -1), sustained(index, direction: 1) else { continue }
            let seconds = duration/1_000
            let before = max(0,rows[start].startMS-1_000)
            let after = rows[index].startMS
            result.append(TapeChapter(atMS:snap(after,clock:clock),kind:.resume,
                strength: min(1, 0.8+Double(seconds)/300),
                detail:"Picture and sound returned after \(seconds) seconds of quiet blue input.",
                beforeMS:snap(before,clock:clock)))
        }
        return result
    }

    // A cut must stand out from camera motion on both sides. A different
    // look must then persist across both short and long comparisons. The
    // last two comparisons veto an excursion that returns to the same shot.
    static func change(in frames: [Appearance], clock: RecordingFormat.Clock) -> TapeChapter? {
        guard frames.count == samplesPerSide*2 else { return nil }
        let left = frames[samplesPerSide-1], right = frames[samplesPerSide]
        let step = left.distance(to: right)
        guard step >= 0.34 else { return nil }
        var variation: Float = 0
        var separation: Float = 0
        var votes = 0
        for offset in [1, 2, 4, 6, 8, 9] {
            let a = frames[samplesPerSide-1-offset], b = frames[samplesPerSide+offset]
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
        return TapeChapter(atMS:snap(right.atMS,clock:clock),kind:.scene,strength:strength,
            detail:"The picture changed sharply and stayed different for about ten seconds.",
            beforeMS:snap(left.atMS,clock:clock))
    }

    // Crop the edges where head switching and borders can dominate. A
    // softly binned palette captures overall colour independently of camera
    // position. Twenty local patches preserve coarse spatial composition.
    struct Appearance {
        let atMS: Int
        private let tiles: [SIMD3<Float>]
        private let palette: [Float]

        init?(_ frame: SceneFrame) {
            let rgb = frame.rgb
            guard rgb.count == 48*36*3 else { return nil }
            var blocks = [SIMD3<Float>]()
            blocks.reserveCapacity(20)
            var mean: Float = 0, square: Float = 0
            var noise = 0, bluePixels = 0
            for y in stride(from: 2, to: 34, by: 8) {
                for x in stride(from: 4, to: 44, by: 8) {
                    var r = 0, g = 0, b = 0
                    for row in y..<y+8 {
                        var i = (row*48+x)*3
                        var previous = 0
                        for pixel in 0..<8 {
                            let red = Int(rgb[i]), green = Int(rgb[i+1]), blue = Int(rgb[i+2])
                            if bluePixel(red,green,blue) { bluePixels += 1 }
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
            guard bluePixels < 256, mean > 15, mean < 240, contrast > 3,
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
