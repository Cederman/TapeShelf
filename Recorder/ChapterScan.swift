// SPDX-License-Identifier: GPL-2.0-or-later
import Accelerate
import Foundation
import Vision

// Capture and Find Scenes feed verified parts in order. Keep the fields
// separate to catch frames that straddle a break. Only a description of
// each sampled second survives the analysis.
final class ChapterScan {
    private let media: RecordingFormat
    private var pending: (tile:TapeThumbnail,complete:Bool)?
    private var lastField: Field?
    private var lastGood: Int?
    private var interruption: Loss?
    private var candidate: Edge?
    private var run = 0
    private var edges = [Edge]()
    private var sampleOrigin: Int?
    private var sampler = TapeScenes.Sampler<TapeThumbnail>()
    private var context = [Observation]()

    private var sound = [(ms:Int,db:Double)]()
    private var joins = [Int]()
    private var section: Int { joins.count }
    private(set) var featurePrints = 0
    var sampleCount: Int { context.count }

    init(media: RecordingFormat) {
        self.media = media
    }

    private func flush() {
        if let prior = pending { process(prior.tile,complete:prior.complete); pending = nil }
        if let last = sampler.finish() { takeSample(last) }
    }

    // Ordinary file boundaries are continuous. Never compare the end of
    // one take with the first picture after a pause or a disconnected input.
    func breakContinuity(at ms: Int) {
        flush()
        joins.append(time(ms))
        lastField = nil
        lastGood = nil
        interruption = nil
        candidate = nil
        run = 0
    }

    // A lasting shift in level can support a change of setting. A pop, a
    // quiet gap or an absent log cannot establish a chapter on its own.
    private func soundChanged(_ edge: Edge) -> Bool {
        func median(from t: Int, for seconds: Int) -> Double? {
            // A change across a pause belongs to two separate takes.
            if edge.section > 0 && t < joins[edge.section-1] { return nil }
            if edge.section < joins.count && t+seconds*1_000 > joins[edge.section] { return nil }
            var low = 0, high = sound.count
            while low < high {
                let i = (low+high)/2
                if sound[i].ms < t { low = i+1 } else { high = i }
            }
            let values = sound[low...].prefix(while:{ $0.ms < t+seconds*1_000 }).map(\.db).sorted()
            return values.count*2 >= seconds ? values[values.count/2] : nil
        }
        func difference(_ seconds: Int) -> Double? {
            guard let before = median(from:edge.beforeMS-1_000-seconds*1_000,for:seconds),
                  let after = median(from:edge.atMS+1_000,for:seconds) else { return nil }
            return after-before
        }
        guard let near = difference(10), let far = difference(25) else { return false }
        return near*far > 0 && min(abs(near),abs(far)) >= 6
    }

    private func time(_ ms: Int) -> Int {
        TapeScenes.snap(ms,clock:media.clock)
    }

    func observe(_ tile: TapeThumbnail, complete: Bool) {
        // ReviewGrid keeps the last packet when two fall on the same tick.
        if let prior = pending, time(prior.tile.atMS) != time(tile.atMS) {
            process(prior.tile,complete:prior.complete)
        }
        pending = (tile,complete)
    }

    private struct Field {
        let pixels: [SIMD3<Int16>]
        let blue: Bool
        let blank: Bool
        let noisy: Bool

        init(_ rgb: [UInt8], parity: Int) {
            // Omit head switching at the edges. Look for a blue band even
            // when the rest of the field still carries a picture.
            var values = [SIMD3<Int16>]()
            values.reserveCapacity(38*26)
            var flat = 0, light = 0, square = 0, grain = 0
            var middle = 0, middleSquare = 0, middleGrain = 0
            for y in stride(from:8+parity,to:112,by:4) {
                var last = 0
                for x in stride(from:4,to:156,by:4) {
                    let i = (160*y+x)*3
                    let r = Int(rgb[i]), g = Int(rgb[i+1]), b = Int(rgb[i+2])
                    if TapeScenes.bluePixel(r,g,b) { flat += 1 }
                    let l = (3*r+6*g+b)/10
                    light += l
                    square += l*l
                    let difference = x == 4 ? 0 : abs(l-last)
                    grain += difference
                    last = l
                    if y >= 32 && y < 88 {
                        middle += l
                        middleSquare += l*l
                        middleGrain += difference
                    }
                    values.append(SIMD3(Int16(l),Int16(r-g),Int16(b-g)))
                }
            }
            pixels = values
            let count = values.count
            let mean = light/count
            let variance = (square*count-light*light)/(count*count)
            let center = 14*38
            let detail = (middleSquare*center-middle*middle)/(center*center)
            blue = flat*8 >= count
            blank = mean < 15 || mean > 244 || variance < 12 || (mean < 26 && variance < 22)
            // Black bars can make static look well composed. Compare the
            // texture inside them with the contrast of the same region.
            let roughness = middleGrain/center
            noisy = grain/count > 30 && variance < 1100 ||
                roughness >= 16 && roughness*roughness >= detail ||
                detail < 12 && variance > 50 && variance < 1200
        }

        func difference(from other: Self) -> Float {
            var sum = 0
            for i in pixels.indices {
                let d = pixels[i] &- other.pixels[i]
                sum += 3*abs(Int(d.x)) + abs(Int(d.y)) + abs(Int(d.z))
            }
            return Float(sum)/Float(3*pixels.count)
        }
    }

    private struct Loss {
        var blue = false
        var dark = false
        var damaged = false
        var jump: Float = 0
    }

    private struct Edge {
        let section: Int
        let atMS: Int
        let beforeMS: Int
        let loss: Loss
        let jump: Float
        var gap: Int { atMS-beforeMS }
    }

    private func process(_ tile: TapeThumbnail, complete: Bool) {
        let t = time(tile.atMS)
        // A recovered recording can start partway through a clock second.
        // Anchor the sampling cadence to its first packet, including a dark
        // leader. Keep every result on the original playback clock.
        let origin = sampleOrigin ?? tile.atMS
        sampleOrigin = origin
        let first = media.fields == .bottomFirst ? 1 : 0
        let a = Field(tile.rgb,parity:first)
        let b = Field(tile.rgb,parity:1-first)
        let jump = lastField.map { a.difference(from:$0) } ?? 0
        let inside = b.difference(from:a)
        let mixed = inside > 30 && inside > 2.2*jump
        // After a blue burst, adjacent fields may alternate between two
        // different pictures for a while. A complete packet can still
        // belong to that burst. Avoid treating fast motion during normal
        // playback as signal loss.
        let rolling = (interruption?.blue == true || candidate?.loss.blue == true) && inside > 36
        let bad = !complete || a.blue || b.blue || a.blank || b.blank || a.noisy || b.noisy || mixed || rolling
        defer { lastField = b }

        if bad {
            var loss = interruption ?? candidate?.loss ?? Loss()
            loss.blue = loss.blue || a.blue || b.blue
            loss.dark = loss.dark || a.blank || b.blank
            loss.damaged = loss.damaged || !complete || a.noisy || b.noisy || rolling
            if mixed { loss.jump = max(loss.jump,inside) }
            interruption = loss
            candidate = nil
            run = 0
            return
        }

        if let prior = sampler.observe(tile,at:tile.atMS-origin) { takeSample(prior) }
        if let prior = lastGood, candidate == nil {
            var loss = interruption ?? Loss()
            if t-prior > 60 && !loss.dark && loss.jump == 0 { loss.damaged = true }
            if interruption != nil || loss.damaged || (jump > 22 && jump > 1.65*inside) {
                candidate = Edge(section:section,atMS:t,beforeMS:prior,loss:loss,jump:max(jump,loss.jump))
                run = 0
            }
        }
        interruption = nil
        run += 1
        // A sustained loss needs a longer run to rule out a false lock.
        // Keep the first whole frame, even when a short hole follows.
        if let edge = candidate {
            let required = edge.loss.blue && edge.gap >= 400 ? 5 : 3
            guard run >= required else { return }
            if let prior = edges.last, prior.section == section, edge.atMS-prior.atMS < 800 {
                // A short hole in the new scene must not displace its first
                // intact frame. A second blue burst can end a false return.
                if edge.loss.blue || (!prior.loss.blue && prior.jump < 22 && edge.jump > 34) {
                    edges[edges.count-1] = edge
                }
            } else { edges.append(edge) }
            candidate = nil
        }
        lastGood = t
    }

    private struct Observation {
        let section: Int
        let ms: Int
        let appearance: TapeScenes.Appearance
        let features: [Float]
        let categories: [String:Float]
    }

    private func takeSample(_ tile: TapeThumbnail) {
        let frame = SceneFrame(atMS:tile.atMS,rgb:TapeScanner.reduced(tile.rgb))
        guard let appearance = TapeScenes.Appearance(frame) else { return }
        let (features,categories) = autoreleasepool { Self.features(tile) }
        if !features.isEmpty { featurePrints += 1 }
        context.append(Observation(section:section,ms:time(tile.atMS),appearance:appearance,features:features,categories:categories))
    }

    // Vision compares pictures locally. Never name or identify subjects.
    // The colour and layout comparison also works without a feature print.
    private static func features(_ tile: TapeThumbnail) -> ([Float],[String:Float]) {
        guard let image = tile.image else { return ([],[:]) }
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFill
        let classify = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage:image,options:[:])
        guard (try? handler.perform([request,classify])) != nil, let result = request.results?.first,
              result.elementType == .float, result.elementCount == 768 else { return ([],[:]) }
        let values = result.data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
        var categories = [String:Float]()
        for item in (classify.results ?? []).prefix(10) where item.confidence >= 0.15 {
            categories[item.identifier] = item.confidence
        }
        return (values,categories)
    }

    private struct Contrast {
        let left: [Observation]
        let right: [Observation]

        // A short insert can have two very clean edits. Check whether
        // either side returns to the same shot just beyond the insert.
        var cutaway: Bool {
            guard min(left.count,right.count) >= 16 else { return false }
            func returns(_ a: [Observation],_ b: [Observation]) -> Bool {
                var matching = 0
                for i in 0..<4 {
                    let near = a[i].appearance
                    let later = b[12+i].appearance
                    if near.distance(to:later) < 0.09 && near.distance(to:b[i].appearance) > 0.26 {
                        matching += 1
                    }
                }
                return matching >= 3
            }
            return returns(left,right) || returns(right,left)
        }

        func setting(_ count: Int) -> Float {
            let n = min(count,left.count,right.count)
            var delta = [String:Float]()
            for i in 0..<n {
                for (key,value) in left[i].categories { delta[key,default:0] += value }
                for (key,value) in right[i].categories { delta[key,default:0] -= value }
            }
            return sqrt(delta.values.reduce(0) { $0 + $1*$1 })/Float(max(n,1))
        }

        // Distance between the two average pictures falls as similar shots
        // recur on both sides. A camera cut alone often has a large first
        // step but very little separation over the next minute.
        func difference(_ count: Int, skipping start: Int = 0) -> [Float] {
            let n = min(count,left.count,right.count)
            var delta = [Float](repeating:0,count:768)
            guard n > start else { return delta }
            var used = 0
            for i in start..<n {
                let a = left[i].features, b = right[i].features
                guard !a.isEmpty, !b.isEmpty else { continue }
                vDSP.add(delta,a,result:&delta)
                vDSP.subtract(delta,b,result:&delta)
                used += 1
            }
            if used > 0 { vDSP.divide(delta,Float(used),result:&delta) }
            return delta
        }

        func separation(_ count: Int) -> Float {
            vDSP.sumOfSquares(difference(count))
        }

        // Check the interior of both sections independently of the shots
        // nearest the edit. A return to the same activity cancels the
        // first contrast, even if the close-up was very different.
        var persistence: Float {
            let n = min(left.count,right.count)
            guard n >= 45 else { return separation(min(12,n)) }
            let a = difference(18)
            let b = difference(50,skipping:18)
            if n < 65 { return vDSP.dot(a,b) }
            let c = difference(100,skipping:50)
            return (vDSP.dot(a,b)+vDSP.dot(b,c)+vDSP.dot(a,c))/3
        }

        func appearance(_ count: Int) -> Float {
            let n = min(count,left.count,right.count)
            guard n > 0 else { return 0 }
            var margin: Float = 0
            for i in 0..<n {
                let a = left[i].appearance, b = right[i].appearance
                let within = a.distance(to:left[0].appearance) + b.distance(to:right[0].appearance)
                let across = a.distance(to:right[0].appearance) + b.distance(to:left[0].appearance)
                margin += (across-within)*0.5
            }
            return margin/Float(n)
        }

        // Check a possible split against the contents of the chapter.
        // Compare separate stretches so one close-up can't supply both
        // the initial contrast and the evidence that it lasted. Repeated
        // shots on both sides cancel out in the average.
        func review(_ chapter: TapeChapter) -> TapeChapter? {
            let n = min(left.count,right.count)
            guard n >= 90 else { return chapter }
            let blocks = n/25
            var sum = [Float](repeating:0,count:768)
            var energy: Float = 0
            for i in 0..<blocks {
                let delta = difference((i+1)*n/blocks,skipping:i*n/blocks)
                energy += vDSP.sumOfSquares(delta)
                vDSP.add(sum,delta,result:&sum)
            }
            guard energy > 0 else { return chapter }
            let total = vDSP.sumOfSquares(sum)
            let change = total / Float(blocks*blocks)
            // Mean dot product of all pairs of distinct blocks.
            let agreement = (total-energy) / Float(blocks*(blocks-1))
            if chapter.kind == .scene && change < 0.08 && agreement < 0.06 { return nil }
            var reviewed = chapter
            let supported = chapter.kind == .resume || chapter.strength >= 0.35
            if supported && agreement > 0.075 && change > 0.10 && change*Float(n) > 15 {
                reviewed.possible = false
            }
            return reviewed
        }
    }

    private func evaluate(_ edge: Edge, _ sides: Contrast) -> TapeChapter? {
        guard min(sides.left.count,sides.right.count) >= 9 else { return nil }
        let immediate = sides.separation(4)
        let short = sides.separation(12)
        let medium = sides.separation(40)
        let long = sides.separation(100)
        let count = TapeScenes.samplesPerSide
        let layout = sides.appearance(count)
        let near = sides.setting(20), far = sides.setting(80)
        let score = 0.15*immediate + 0.2*short + 0.25*medium + 0.2*long + 0.1*near + 0.1*far
        let held = sides.persistence
        let persistent = medium >= 0.18 && long >= 0.17 && held >= 0.09
        let signal = edge.loss.blue || (edge.loss.dark || edge.loss.damaged) && edge.gap >= 400
        let cut = immediate >= 0.3 && short >= 0.26 && (edge.jump > 34 || edge.loss.damaged)
        // A locked shot may be very simple. Use the same strict colour
        // and layout test as capture for two internally steady shots,
        // including a Mac that couldn't return any Vision features.
        let steady = layout > 0.30 && TapeScenes.change(in:sides.left.prefix(count).reversed().map(\.appearance) +
            sides.right.prefix(count).map(\.appearance),clock:media.clock) != nil
        let obvious = steady && (layout > 0.50 || short > 0.65 || medium > 0.4 && long > 0.20 ||
            immediate == 0 && short == 0)
        let corroborated = soundChanged(edge) && immediate > 0.35 && short > 0.22
        // Two indoor events can share similar colours and surroundings.
        // Require independent evidence from picture layout, setting and
        // sustained sound before splitting those scenes.
        let activityChange = corroborated && layout > 0.22 && min(near,far) > 0.60 && held > 0.05
        let newSetting = cut && (persistent || activityChange || corroborated && medium > 0.18 && far > 0.45)
        let clearReturn = persistent && short > 0.34 && (immediate > 0.4 || edge.gap > 15_000)
        let confirmed = obvious || signal && (clearReturn || edge.loss.blue && edge.gap < 400 && cut ||
            corroborated && edge.gap < 2_000 && long > 0.10) || !signal && newSetting
        // A new activity can begin in the same room. The first minute
        // can alternate between familiar views and the new subject.
        // Offer a check if the change holds across the longer interval,
        // without promoting it on the strength of one hard cut.
        let sustainedShot = short > 0.30 && (medium > 0.27 && long > 0.10 && held > 0.06 ||
            long >= 0.17 && held >= 0.09)
        let changedSetting = far > 0.5 && (corroborated && layout > 0.20 || held > 0.10 && medium > 0.20)
        let distinctShot = (immediate > 0.75 || corroborated && near > 0.50) &&
            short > 0.32 && medium > 0.16 && long > 0.10 && held > 0.05
        let possible = signal && (short > 0.20 || layout > 0.16) ||
            cut && (sustainedShot || changedSetting || distinctShot) ||
            layout > 0.30 && medium > 0.20 && long > 0.12 && held > 0.09
        guard confirmed || possible else { return nil }
        let cutaway = sides.cutaway
        if cutaway && !signal { return nil }
        let kind: TapeChapter.Kind = signal ? .resume : .scene
        return TapeChapter(atMS:edge.atMS,kind:kind,strength:min(1,Double(max(layout,score))),
            detail:kind.reason,possible:!confirmed || cutaway,beforeMS:edge.beforeMS)
    }

    func results(readings: [TapeSample] = [], check: () throws -> Void) throws -> [TapeChapter] {
        try check()
        flush()
        // The signal log is sealed only after the last part is verified.
        sound = readings.compactMap { sample in
            guard sample.kind != .unknown, let db = sample.rmsDB, db.isFinite else { return nil }
            return (sample.startMS,db)
        }
        var found = [(chapter:TapeChapter,blue:Bool,section:Int)]()
        var cursor = 0
        for edge in edges {
            try check()
            while cursor < context.count && context[cursor].ms < edge.atMS { cursor += 1 }
            let left = context[..<cursor].reversed()
                .drop(while:{ $0.ms > edge.beforeMS }).prefix(100)
                .prefix(while:{ $0.section == edge.section && $0.ms >= edge.beforeMS-110_000 })
            let right = context[cursor...].prefix(100)
                .prefix(while:{ $0.section == edge.section && $0.ms <= edge.atMS+110_000 })
            let contrast = Contrast(left:Array(left),right:Array(right))
            if let item = evaluate(edge,contrast) { found.append((item,edge.loss.blue,edge.section)) }
        }
        try check()
        var chosen = [TapeChapter]()
        var lastSection: Int?
        for (item,blue,section) in found {
            if let prior = chosen.last, lastSection == section {
                let gap = item.atMS-prior.atMS
                let separate = !item.possible && !prior.possible && min(item.strength,prior.strength) > 0.55
                // Repeated fades and cuts within an establishing sequence
                // compete for one flag. Keep a distinct blue return for
                // review even just after a confirmed change of setting.
                let keepReturn = blue && !prior.possible && gap >= 12_000
                let window = item.possible && prior.possible ? 45_000 : 35_000
                if gap < 12_000 || gap < window && !keepReturn && !separate {
                    if prior.possible && (!item.possible || blue && prior.kind == .scene) ||
                        prior.possible == item.possible && item.strength > prior.strength + 0.025 && prior.kind != .resume {
                        chosen[chosen.count-1] = item
                    }
                    continue
                }
            }
            chosen.append(item)
            lastSection = section
        }
        return try reviewInteriors(chosen,check:check)
    }

    // Compare up to four minutes of usable pictures each way. Never borrow
    // evidence from a different event across a confirmed chapter boundary.
    private func reviewInteriors(_ starts: [TapeChapter], check: () throws -> Void) throws -> [TapeChapter] {
        var result = [TapeChapter]()
        var cursor = 0, next = 0
        for (index,start) in starts.enumerated() {
            try check()
            guard start.possible else { result.append(start); continue }
            next = max(next,index+1)
            while next < starts.count && starts[next].possible { next += 1 }
            while cursor < context.count && context[cursor].ms < start.atMS { cursor += 1 }
            guard cursor < context.count else { continue }
            let section = context[cursor].section
            let before = start.beforeMS ?? start.atMS
            let low = max(before-250_000,result.last(where:{ !$0.possible })?.atMS ?? 0)
            let high = min(start.atMS+250_000,next < starts.count ? starts[next].atMS : Int.max)
            let left = context[..<cursor].reversed().drop(while:{ $0.ms > before })
                .prefix(240).prefix(while:{ $0.section == section && $0.ms >= low })
            let right = context[cursor...].prefix(240).prefix(while:{ $0.section == section && $0.ms < high })
            if let item = Contrast(left:Array(left),right:Array(right)).review(start) { result.append(item) }
        }
        return result
    }
}
