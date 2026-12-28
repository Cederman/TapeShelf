// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Synthetic RGB thumbnails and numeric signal observations only.
enum TapeScenesTests {
    private static func image(_ pixel: (Int, Int) -> (Int, Int, Int)) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(48*36*3)
        for y in 0..<36 {
            for x in 0..<48 {
                let (r,g,b) = pixel(x,y)
                bytes.append(UInt8(clamping: r))
                bytes.append(UInt8(clamping: g))
                bytes.append(UInt8(clamping: b))
            }
        }
        return bytes
    }

    private static func coast(_ offset: Int) -> [UInt8] {
        image { x,y in
            if (x+offset)%48 < 6 && y < 24 { return (95,107,55) }
            if y < 14 { return (128,192,226) }
            if y < 23 { return (54,130,165) }
            return (218,188,135)
        }
    }

    private static let room = image { x,y in
        if x < 12 { return (59,41,33) }
        if (23..<34).contains(x) && y < 19 { return (230,208,156) }
        if y >= 27 { return (99,63,38) }
        return (173,102,64)
    }

    private static func activity(_ parts: [(Int,TapeSample.Kind)], marks: [Int] = []) -> TapeActivity {
        var cursor = 0
        let rows = parts.map { length, kind in
            defer { cursor += length }
            return TapeSample(startMS: cursor, endMS: cursor+length, kind: kind)
        }
        return TapeActivity(durationMS: cursor, samples: rows, bookmarks: marks)
    }

    private static func frames(_ seconds: Int, _ rgb: (Int) -> [UInt8]) -> [SceneFrame] {
        (0..<seconds).map { SceneFrame(atMS: $0*1_000+107, rgb: rgb($0)) }
    }

    private static func changes(_ rows: [SceneFrame], _ seconds: Int, _ log: TapeActivity? = nil) -> [TapeChapter] {
        TapeScenes.identify(frames: rows, activity: log, durationMS: seconds*1_000)
    }

    private static func returns() {
        func hints(_ activity: TapeActivity) -> [TapeChapter] {
            TapeScenes.identify(frames: [], activity: activity, durationMS: activity.durationMS)
        }
        let good = activity([(11_036,.program),(15_000,.idle),(1_000,.sound),(9_000,.program)], marks:[19_000])
        let hint = hints(good)
        precondition(good.suggestedMS == 0 && hint.count == 1)
        precondition(hint[0].atMS == 26_040 && hint[0].kind == .resume && hint[0].detail.contains("15 seconds"))
        precondition(hint[0].beforeMS == 10_040)
        let unmarked = activity([(11_036,.program),(15_000,.idle),(1_000,.sound),(9_000,.program)])
        precondition(unmarked.suggestedMS == 15_000 && hints(unmarked) == hint)
        // A trip through a player menu, missing evidence or a long dark
        // passage cannot establish that the recording stopped and resumed.
        for kind in [TapeSample.Kind.dark, .camera, .still, .unknown, .sound, .motion] {
            precondition(hints(activity([(8_000,.program),(40_000,kind),(8_000,.program)])).isEmpty)
        }
        precondition(hints(activity([(8_000,.program),(12_000,.idle),(8_000,.program)])).isEmpty)
        precondition(hints(activity([(8_000,.program),(30_000,.idle)])).isEmpty)
        precondition(hints(activity([(30_000,.idle),(8_000,.program)])).isEmpty)
        precondition(hints(activity([(8_000,.program),(30_000,.idle),(1_000,.unknown),(8_000,.program)])).isEmpty)
        precondition(hints(activity([(8_000,.program),(4_000,.sound),(30_000,.idle),(8_000,.program)])).isEmpty)
        let variable = TapeActivity(durationMS: 40_000, samples: [
            TapeSample(startMS: 0, endMS: 10_000, kind: .program),
            TapeSample(startMS: 10_000, endMS: 22_000, kind: .idle, rmsDB: -53),
            TapeSample(startMS: 22_000, endMS: 30_000, kind: .idle, rmsDB: -48),
            TapeSample(startMS: 30_000, endMS: 40_000, kind: .program)])
        precondition(hints(variable).isEmpty)
    }

    private static func visual() {
        let coast = (0..<48).map(Self.coast)
        let cut = frames(51) { $0 < 25 ? coast[$0] : room }
        let result = changes(cut.reversed(),51)
        precondition(result.count == 1 && result[0].atMS == 25_120)
        var source = TapeScenes.Detector(clock:.sessionPTS)
        for frame in cut { source.observe(frame) }
        precondition(source.results(activity:nil).map(\.atMS) == [25_107])
        precondition(result[0].kind == .scene && result[0].id == result[0].atMS)
        precondition((0...1).contains(result[0].strength) && !result[0].detail.isEmpty)
        precondition(changes(cut,51,activity([(51_000,.motion)])) == result)
        precondition(changes(cut,51,activity([(51_000,.sound)])) == result)
        // Strong silent changes are useful as chapter hints. A static shot
        // does not become a blank segment just because no one is talking.
        let locked = frames(51) { $0 < 25 ? coast[0] : room }
        let quiet = activity([(51_000,.still)])
        precondition(changes(locked,51,quiet).map(\.atMS) == [25_120])
        precondition(quiet.suggestedMS == 0 && changes(locked,51,quiet) == changes(locked,51))
        precondition(changes(cut,51,activity([(26_000,.program),(1_000,.still),(24_000,.program)])) == result)
        // Reject misleading transitions near missing, stale or damaged data.
        for kind in [TapeSample.Kind.unknown, .idle, .dark, .camera] {
            let log = activity([(26_000,.program),(1_000,kind),(24_000,.program)])
            precondition(changes(cut,51,log).isEmpty)
        }
        precondition(changes(cut.filter { $0.atMS != 24_107 },51).isEmpty)
        precondition(changes(cut+[cut[25]],51).isEmpty)
        let shortLoss = activity([(24_700,.program),(180,.unknown),(26_120,.program)])
        precondition(changes(cut,51,shortLoss).isEmpty)
        var malformed = cut
        malformed[25] = SceneFrame(atMS: 25_107, rgb: [200])
        precondition(changes(malformed,51).isEmpty)
        let extra = [SceneFrame(atMS: .min, rgb: []), SceneFrame(atMS: .max, rgb: [])]
        precondition(changes(cut+extra,51) == result)
        precondition(changes(cut,29).isEmpty)
        precondition(changes(cut,51,activity([(60_000,.program)])).isEmpty)
        precondition(TapeScenes.identify(frames: cut, activity: nil, durationMS: .min).isEmpty)
        precondition(TapeScenes.identify(frames: cut, activity: nil, durationMS: .max).isEmpty)

        for length in 1...9 {
            let excursion = frames(52) { (20..<20+length).contains($0) ? room : coast[0] }
            precondition(changes(excursion,52).isEmpty)
        }
        let pan = frames(62) { coast[$0%48] }
        let jump = frames(62) { coast[$0 < 35 ? 4 : 33] }
        let rapid = frames(62) { ($0/4)%2 == 0 ? coast[0] : room }
        precondition(changes(pan,62).isEmpty && changes(jump,62).isEmpty && changes(rapid,62).isEmpty)
        let dim = room.map { UInt8(Int($0)*3/5) }
        let exposure = frames(50) { $0 < 25 ? dim : room }
        precondition(changes(exposure,50).isEmpty)
        let horizontal = image { _,y in y < 18 ? (180,180,180) : (45,45,45) }
        let vertical = image { x,_ in x < 24 ? (180,180,180) : (45,45,45) }
        let monochrome = frames(50) { $0 < 25 ? horizontal : vertical }
        precondition(changes(monochrome,50).map(\.atMS) == [25_120])
        let fade = frames(50) { second in
            let amount = min(9, abs(second-25))
            return room.map { UInt8(Int($0)*amount/9) }
        }
        precondition(changes(fade,50).isEmpty)
        let snow = image { x,y in
            let phase = (x*319+y*371+x*y*13)%251
            return (phase,phase,phase)
        }
        for mask in [snow, image { _,_ in (0,0,180) }, image { _,_ in (250,250,250) }, image { _,_ in (3,3,3) }] {
            let interruption = frames(68) { (26..<45).contains($0) ? mask : coast[0] }
            precondition(changes(interruption,68).isEmpty)
        }
        let many = frames(120) { ($0/12)%2 == 0 ? coast[0] : room }
        let chapters = changes(many,120)
        precondition(!chapters.isEmpty && chapters.count <= 5)
        for (a,b) in zip(chapters,chapters.dropFirst()) { precondition(b.atMS-a.atMS >= 20_000) }
        let overlapping = frames(95) { $0 < 30 || (43..<68).contains($0) ? coast[0] : room }
        let log = activity([(15_000,.program),(15_000,.idle),(65_000,.program)])
        let mixed = changes(overlapping,95,log)
        precondition(mixed.map(\.atMS) == [30_000,68_120] && mixed.map(\.kind) == [.resume,.scene])
        var detector = TapeScenes.Detector()
        for frame in overlapping { detector.observe(frame) }
        precondition(detector.results(activity:log) == mixed)
        let full = (1..<ApprovedChapter.maximumCount).map {
            TapeChapter(atMS:$0*12_000,kind:.scene,strength:0.6,detail:"")
        }
        let resume = TapeChapter(atMS:4_000_000,kind:.resume,strength:0.5,detail:"")
        let tentative = TapeChapter(atMS:4_020_000,kind:.scene,strength:1,detail:"",possible:true)
        precondition(TapeScenes.recordingStarts(full) == full)
        precondition(TapeScenes.recordingStarts(full + [resume,tentative]) == full.dropLast() + [resume])

        // A manual pause can join two very different pictures on adjacent
        // frames. A missed sample can also break the evidence for a scene.
        let continuous = activity([(51_000,.program)])
        var joined = TapeScenes.Detector(), skipped = TapeScenes.Detector()
        for (index,frame) in cut.enumerated() {
            if index == 25 { joined.reset() }
            joined.observe(frame)
            if index != 24 { skipped.observe(frame) }
        }
        precondition(joined.results(activity:continuous).isEmpty)
        precondition(skipped.results(activity:continuous).isEmpty)
        print("PASS incremental scene checks respect pauses, missing seconds and the priority of a return after a gap.")
    }

    private static func longSession() {
        let coast = Self.coast(0)
        let hours = 6
        let seconds = 3_600*hours
        let continuous = frames(seconds) { ($0/3_600)%2 == 0 ? coast : room }
        let program = (0..<seconds).map {
            TapeSample(startMS: $0*1_000, endMS: ($0+1)*1_000, kind: .program)
        }
        let result = changes(continuous,seconds,TapeActivity(durationMS: seconds*1_000, samples: program))
        precondition(result.map(\.atMS) == (1..<hours).map { $0*3_600_000+120 })
    }

    // Both PAL fields, including a cut in the second field, an unreliable
    // packet just after a clean return, and a long blue tail. No log needed.
    private static func fields() throws {
        func expand(_ image: [UInt8]) -> [UInt8] {
            var rgb = [UInt8]()
            for y in 0..<120 {
                for x in 0..<160 {
                    let i = (y*36/120*48+x*48/160)*3
                    rgb.append(contentsOf:image[i..<(i+3)])
                }
            }
            return rgb
        }
        let a = expand(coast(0)), b = expand(room)
        let blue = expand(image { _,_ in (0,0,180) })
        var mixed = b
        for y in stride(from:24,to:90,by:2) {
            let row = y*480..<(y+1)*480
            mixed.replaceSubrange(row,with:blue[row])
        }
        let scan = ChapterScan(media:.elgatoPAL)
        for t in stride(from:0,to:115_000,by:40) {
            if t == 62_160 { continue }
            let rgb: [UInt8]
            switch t {
            case 19_960: rgb = mixed
            case 20_000..<40_000, 42_000..<60_000: rgb = b
            case 40_000..<42_000, 60_000..<62_000, 100_000...: rgb = blue
            default: rgb = a
            }
            scan.observe(TapeThumbnail(atMS:t+4,rgb:rgb),complete:t != 61_960)
        }
        let found = try scan.results(check:{})
        precondition(found.map(\.atMS) == [20_000,62_000], "Wrong field starts \(found.map(\.atMS))")
        precondition(found.allSatisfy { $0.kind == .resume && !$0.possible })
        precondition(found.map(\.beforeMS) == [19_920,59_960])
        print("PASS one blue field, same event returning, damage, a later missing tick and a blue tail.")

        // A brief false lock and alternating fields can follow a blue
        // burst. The first fully settled frame belongs to the new scene.
        var rolling = a
        for y in stride(from:0,to:120,by:2) {
            let row = y*480..<(y+1)*480
            rolling.replaceSubrange(row,with:b[row])
        }
        let noisy = ChapterScan(media:.elgatoPAL)
        for t in stride(from:0,to:43_000,by:40) {
            let rgb: [UInt8]
            switch t {
            case 0..<20_000: rgb = a
            case 20_000..<20_800: rgb = blue
            case 20_800..<20_920: rgb = b
            case 20_920..<21_600: rgb = rolling
            default: rgb = b
            }
            noisy.observe(TapeThumbnail(atMS:t,rgb:rgb),complete:true)
        }
        let returns = try noisy.results(check:{})
        precondition(returns.map(\.atMS) == [21_600] && returns.first?.beforeMS == 19_960)

        // The middle of a second can show a different view from its
        // beginning. Relinking the same pictures at a nonzero source
        // origin must not change which views provide the context.
        func atOrigin(_ origin: Int) throws -> [Int] {
            let scan = ChapterScan(media:.elgatoPAL)
            for t in stride(from:0,to:48_000,by:40) {
                let picture = t < 20_000 || t%1_000 < 320 ? a : b
                scan.observe(TapeThumbnail(atMS:origin+t,rgb:picture),complete:true)
            }
            return try scan.results(check:{}).map { $0.atMS-origin }
        }
        let zero = try atOrigin(0), shifted = try atOrigin(12_360)
        precondition(!zero.isEmpty && zero == shifted,"The source origin changed chapter context.")

        // A manual pause can join unrelated pictures at consecutive ticks.
        // Compare within the new section again after the join.
        let joined = ChapterScan(media:.elgatoPAL)
        for t in stride(from:0,to:60_000,by:40) {
            if t == 20_000 { joined.breakContinuity(at:t) }
            joined.observe(TapeThumbnail(atMS:t,rgb:(20_000..<40_000).contains(t) ? b : a),complete:true)
        }
        let joinedStarts = try joined.results(check:{}).map(\.atMS)
        precondition(joinedStarts == [40_000])
        print("PASS a pause breaks chapter comparisons. A later scene change still starts on its first frame.")

        let timed = ChapterScan(media:.interlaced480)
        for i in 0..<1_200 {
            let ms = (i*1_001+15)/30
            let rgb = i < 599 ? a : i == 599 ? mixed : b
            timed.observe(TapeThumbnail(atMS:ms,rgb:rgb),complete:true)
        }
        let sourceTimes = try timed.results(check:{})
        precondition(sourceTimes.map(\.atMS) == [20_020])
        print("PASS rolling fields, false lock and bottom-field-first source clock.")

        let inserts = ChapterScan(media:.elgatoPAL)
        for t in stride(from:0,to:112_000,by:40) {
            let rgb = (18_000..<18_240).contains(t) || (50_000..<61_000).contains(t) ? b : a
            inserts.observe(TapeThumbnail(atMS:t,rgb:rgb),complete:true)
        }
        let cutaways = try inserts.results(check:{})
        precondition(cutaways.allSatisfy(\.possible) && cutaways.count <= 1,
                     "A flash or brief cutaway split the same scene: \(cutaways.map(\.atMS))")
        print("PASS a flash and an insert returning to the same shot do not split the event.")
    }

    private static func sampling() {
        var sampler = TapeScenes.Sampler<Int>()
        precondition(sampler.observe(0,at:0) == nil)
        precondition(sampler.observe(480,at:480) == nil)
        precondition(sampler.observe(520,at:520) == nil)
        precondition(sampler.observe(nil,at:1_000) == 480)
        precondition(sampler.observe(2_960,at:2_960) == nil)
        precondition(sampler.observe(3_500,at:3_500) == 2_960)
        precondition(sampler.finish() == 3_500 && sampler.finish() == nil)
        print("PASS one picture per second, first on ties, missing pictures and the final sample.")
    }

    static func run() throws {
        sampling()
        returns()
        visual()
        try fields()
        longSession()
    }
}
