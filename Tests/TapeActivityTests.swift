// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Numeric observations only. These tests never open a camera, a family
// recording, a media helper or an audio device.
enum TapeActivityTests {
    static func reading(idle: Bool) -> CaptureReading {
        CaptureReading(endHostNS:"1",intervalMS:1_000,
            classification:idle ? "uncertain" : "movingWithAudio",
            blankState:"watching",idleRunMS:0,playbackSeen:false,
            polls:4,stablePAL:idle ? 0 : 4,failedReads:0,vcr:4,vcrPolls:4,
            colour:idle ? 0 : 4,colourPolls:4,videoFrames:25,incompleteFrames:0,
            idleFrames:idle ? 25 : 0,videoUSBErrors:0,audioUSBErrors:0,shortFields:0,longFields:0,
            longestFrameMS:41,meanLumaChange:idle ? 0 : 7,spatialLumaDifference:idle ? 0 : 9,
            slantedFrames:0,analysedFrames:25,chromaRowDifference:0,
            lumaSamples:1_000,lumaP01:35,lumaP99:idle ? 35 : 212,lowLimitSamples:0,highLimitSamples:0,
            pcmFrames:48_000,leftRMSDBFS:idle ? -53.4 : -20,rightRMSDBFS:nil,
            leftPeakDBFS:idle ? -41.7 : -6.1,rightPeakDBFS:nil,leftFullScale:0,rightFullScale:0,
            flags:idle ? ["idleVideo","unstableSync"] : [],tapeFlag:!idle,quietCamera:false,
            audioStatus:"activity on left only")
    }

    private static func classify() {
        func check(_ expected: TapeSample.Kind, idle: Bool = true, _ adjust: (inout CaptureReading) -> Void) {
            var m = reading(idle:idle)
            adjust(&m)
            let s = TapeSample(m,startMS:0,endMS:1_000)
            precondition(s.kind == expected,"Expected \(expected), got \(s.kind)")
        }
        check(.idle) { _ in }
        check(.idle) { $0.vcr = 0 }
        check(.idle) { $0.leftRMSDBFS = nil; $0.leftPeakDBFS = nil; $0.audioStatus = "digital silence" }
        check(.program,idle:false) { _ in }
        check(.motion,idle:false) { $0.leftRMSDBFS = -67; $0.leftPeakDBFS = -51 }
        check(.still,idle:false) { $0.leftRMSDBFS = -70; $0.leftPeakDBFS = -58; $0.meanLumaChange = 0 }
        check(.camera,idle:false) { $0.leftRMSDBFS = -70; $0.leftPeakDBFS = -58; $0.meanLumaChange = 0; $0.vcr = 0 }
        check(.dark,idle:false) {
            $0.leftRMSDBFS = -67; $0.leftPeakDBFS = -52; $0.meanLumaChange = 1
            $0.lumaP01 = 15; $0.lumaP99 = 21
        }
        check(.sound,idle:false) { $0.meanLumaChange = 0; $0.lumaP01 = 14; $0.lumaP99 = 21 }
        check(.sound) { $0.leftPeakDBFS = -27 }
        check(.sound) { $0.rightRMSDBFS = -25; $0.rightPeakDBFS = -9 }
        check(.sound) { $0.rightRMSDBFS = -63; $0.rightPeakDBFS = -24 }
        check(.unknown) { $0.leftPeakDBFS = nil }
        check(.unknown) { $0.leftPeakDBFS = nil; $0.leftRMSDBFS = nil; $0.audioStatus = nil }
        check(.unknown) { $0.leftPeakDBFS = .nan }
        check(.unknown) { $0.intervalMS = 0 }
        check(.unknown) { $0.pcmFrames = 0 }
        check(.unknown) { $0.audioStatus = "audio unavailable" }
        check(.unknown) { $0.stablePAL = 4 }
        check(.unknown) { $0.stablePAL = 1 }
        check(.unknown) { $0.vcr = 2 }
        check(.unknown) { $0.idleFrames = 24 }
        check(.unknown) { $0.failedReads = 1 }
        check(.unknown) { $0.audioUSBErrors = 1 }
        check(.unknown) { $0.videoUSBErrors = 1 }
        check(.unknown) { $0.shortFields = 1 }
        check(.unknown) { $0.incompleteFrames = 1 }
        check(.unknown) { $0.longestFrameMS = nil }
        check(.unknown) { $0.longestFrameMS = 71 }
        check(.unknown) { $0.transport = ["audioDiscardedBytes":3] }
        check(.unknown) { $0.flags.append("fieldLength") }
        check(.unknown) { $0.videoFrames = .min }
        check(.unknown) { $0.vcr = .max }
        print("PASS idle signature, both audio channels, faint peaks, quiet motion, dark frames, stills, lens and damaged input.")
    }

    private static func group() {
        func sample(_ start: Int, _ end: Int, _ kind: TapeSample.Kind) -> TapeSample {
            TapeSample(startMS:start,endMS:end,kind:kind)
        }
        let moving = sample(0,2_000,.program), idle = sample(2_000,20_000,.idle)
        let after = sample(20_000,22_000,.program)
        let mixed = TapeActivity(durationMS:22_000,samples:[after,idle,moving])
        precondition(mixed.hasMaterial && mixed.coveredMS == 22_000 && mixed.runs.count == 1)
        precondition(mixed.suggestedMS == 18_000 && mixed.runs[0].before && mixed.runs[0].after)
        let tail = TapeActivity(durationMS:20_000,samples:[moving,idle])
        precondition(tail.runs[0].suggested && tail.runs[0].before && !tail.runs[0].after)
        let head = TapeActivity(durationMS:22_000,samples:[idle,after])
        precondition(head.runs[0].suggested && !head.runs[0].before && head.runs[0].after)
        let all = TapeActivity(durationMS:20_000,samples:[idle])
        precondition(!all.hasMaterial && all.runs.count == 1 && all.suggestedMS == 0)
        let brief = TapeActivity(durationMS:20_000,samples:[sample(0,1_000,.program),idle])
        precondition(!brief.hasMaterial && brief.suggestedMS == 0)
        let near = TapeActivity(durationMS:22_000,samples:[moving,idle,after],bookmarks:[21_500])
        precondition(near.runs[0].protected && near.suggestedMS == 0)
        let hole = TapeActivity(durationMS:23_000,samples:[
            moving,sample(2_000,11_000,.idle),sample(12_000,20_000,.idle),after])
        precondition(hole.coveredMS == 21_000 && hole.suggestedMS == 0)
        precondition(hole.runs.map(\.durationMS) == [9_000,8_000])
        precondition(hole.samples.last?.kind == .unknown)
        let conflict = TapeActivity(durationMS:20_000,samples:[moving,idle,sample(9_000,10_000,.sound)])
        precondition(conflict.coveredMS == 2_000 && conflict.runs.isEmpty)
        let partial = TapeActivity(durationMS:16_999,samples:[moving,idle])
        precondition(partial.suggestedMS == 0 && partial.runs[0].durationMS == 14_999)
        let inspection = TapeActivity(durationMS:62_000,samples:[
            moving,sample(2_000,14_000,.dark),sample(14_000,32_000,.camera),sample(32_000,62_000,.still)])
        precondition(inspection.runs.map(\.kind) == [.dark,.still] && inspection.suggestedMS == 0)
        // The loudest channel never changes here. Fluctuations on the
        // quieter channel still disqualify an automatic suggestion.
        var noise = [moving]
        for i in 2..<20 {
            var m = reading(idle:true)
            m.rightRMSDBFS = i%2 == 0 ? -61 : -55
            m.rightPeakDBFS = -45
            noise.append(TapeSample(m,startMS:i*1_000,endMS:(i+1)*1_000))
        }
        let fluctuating = TapeActivity(durationMS:20_000,samples:noise)
        precondition(fluctuating.suggestedMS == 0 && !fluctuating.runs[0].stableAudio)
        print("PASS context, later scenes, timing holes, inspection-only spans, bookmark margin and independent noise floors.")
    }

    private static func playbackReading(_ second: Int) -> CaptureReading {
        var m = reading(idle:false)
        // Quiet stable motion on each side still carries valid picture.
        m.leftRMSDBFS = -67
        m.leftPeakDBFS = -54
        if (3..<5).contains(second) {
            m.stablePAL = 1
            m.idleFrames = 2
        } else if (8..<12).contains(second) {
            m.meanLumaChange = 0.3
        }
        return m
    }

    private static func darkChecks() {
        func frames(_ change: (inout CaptureReading) -> Void) -> TapeActivity {
            var dark = playbackReading(0)
            dark.vcr = 0
            dark.tapeFlag = false
            dark.lumaP01 = 10
            dark.lumaP99 = 28
            dark.meanLumaChange = 4
            var middle = dark
            change(&middle)
            let rows = (0..<80).map { i in TapeSample(i == 40 ? middle : dark,startMS:i*1000,endMS:(i+1)*1000) }
            return TapeActivity(durationMS:80_000,samples:rows)
        }
        let quiet = frames { _ in }
        precondition(quiet.playbackChecks == [TapePlaybackCheck(kind:.darkMotion,interval:0..<80_000)])
        precondition(quiet.samples.allSatisfy { $0.kind == .motion && $0.material })
        precondition(quiet.suggestedMS == 0 && quiet.runs.isEmpty)
        var edits = TapeEdits()
        let tail = TapeEdits.Omission(cut:ReviewedCut(startMS:3_040,endMS:80_000,reason:"Trim end"))
        edits.include(tail)
        precondition(edits.playbackChecks(quiet.playbackChecks).isEmpty)
        edits.removals.removeAll()
        precondition(edits.playbackChecks(quiet.playbackChecks) == quiet.playbackChecks)
        let observations = [
            TapePlaybackCheck(kind:.darkMotion,interval:0..<160_000),
            TapePlaybackCheck(kind:.unstable,interval:162_000..<165_000),
            TapePlaybackCheck(kind:.darkMotion,interval:170_000..<260_000),
            TapePlaybackCheck(kind:.darkMotion,interval:310_000..<400_000)
        ]
        for (start,end) in [(60_000,80_000),(145_000,333_000),(393_040,400_000)] {
            edits.include(.init(cut:ReviewedCut(startMS:start,endMS:end,reason:"Excluded")))
        }
        precondition(edits.playbackChecks(observations) == [
            .init(kind:.darkMotion,interval:0..<60_000),
            .init(kind:.darkMotion,interval:80_000..<145_000),
            observations[1],
            .init(kind:.darkMotion,interval:333_000..<393_040)
        ])
        precondition(frames { $0.rightRMSDBFS = -60; $0.rightPeakDBFS = -42 }.playbackChecks.isEmpty)
        precondition(frames { $0.lumaP99 = 110 }.playbackChecks.isEmpty)
        precondition(frames { $0.incompleteFrames = 1 }.playbackChecks.isEmpty)
        precondition(frames { $0.tapeFlag = true }.playbackChecks.isEmpty)
        precondition(frames { $0.lumaSamples = 0 }.playbackChecks.isEmpty)
        precondition(frames { $0.pcmFrames = 0 }.playbackChecks.isEmpty)
        print("PASS dark noisy video stays protected motion. Faint audio, picture, tape flag and missing evidence break the review-only interval.")
    }

    private static func playbackChecks() {
        darkChecks()
        let rows = (0..<16).map { i in TapeSample(playbackReading(i),startMS:i*1_000,endMS:(i+1)*1_000) }
        let expected = [TapePlaybackCheck(kind:.unstable,interval:3_000..<5_000),
                        TapePlaybackCheck(kind:.held,interval:8_000..<12_000)]
        func check(_ input: [TapeSample]) -> TapeActivity {
            TapeActivity(durationMS:16_000,samples:input)
        }
        let activity = check(rows)
        precondition(activity.playbackChecks == expected && activity.suggestedMS == 0 && activity.runs.isEmpty)
        precondition(TapeEdits().suggestions(activity.runs,duration:activity.durationMS).isEmpty)

        var faults = rows
        var transport = playbackReading(3)
        transport.videoUSBErrors = 1
        faults[3] = TapeSample(transport,startMS:3_000,endMS:4_000)
        // One fault splits the unstable span. Missing data also breaks context.
        precondition(check(faults).playbackChecks == [expected[1]])
        faults.remove(at:13)
        precondition(check(faults).playbackChecks.isEmpty)
        precondition(check(Array(rows.dropFirst(2))).playbackChecks == [expected[1]])

        let quietMotion = (0..<16).map { i in TapeSample(playbackReading(0),startMS:i*1_000,endMS:(i+1)*1_000) }
        precondition(check(quietMotion).playbackChecks.isEmpty)
        let longStill = (0..<16).map { i in TapeSample(playbackReading(8),startMS:i*1_000,endMS:(i+1)*1_000) }
        precondition(check(longStill).playbackChecks.isEmpty)
        print("PASS review-only playback checks for unstable and held picture, quiet motion, and missing or faulty input.")
    }

    private static func archive(in folder: URL, seconds: Int,
                                change: (Int,inout CaptureReading) -> Void = { _,_ in }) throws -> ArchiveSession {
        var session = ArchiveSession(profile:CaptureProfile())
        let log = try CaptureLog(folder:folder,sessionID:session.id)
        func row(_ kind: String, _ at: Int) -> CaptureLogEntry {
            CaptureLogEntry(seq:0,kind:kind,sessionID:session.id,tapeID:session.tapeID,loggedUTC:"",atMS:at)
        }
        var header = row("opened",0)
        header.format = CaptureFormat()
        try log.append(header,checkpoint:true)
        for n in 0..<seconds {
            if n%15 == 0 {
                let duration = min(15,seconds-n)
                var part = SegmentInfo(id:session.segments.count+1,startMS:n*1_000,endMS:(n+duration)*1_000)
                part.verified = true
                part.videoFrames = duration*25
                part.soundFrames = duration*48_000
                session.segments.append(part)
            }
            let i = n%3_600
            let blue = (10..<50).contains(i) || (2_000..<2_180).contains(i)
            var reading = reading(idle:blue)
            if blue { reading.leftRMSDBFS = n%2 == 0 ? -53.2 : -53.7 }
            change(n,&reading)
            reading.endHostNS = String(9_007_199_254_740_993 + UInt64(n+1)*1_000_000_000)
            let start = n*1_000 + (n%2 == 0 ? 0 : 2)
            var entry = row("sample",start)
            entry.throughMS = start+1_000
            entry.reading = reading
            try log.append(entry,checkpoint:false)
        }
        try log.append(row("closed",seconds*1_000),checkpoint:true)
        try log.close()
        session.captureLog = log.info
        session.closed = Date()
        return session
    }

    private static func verify(in folder: URL) throws {
        let source = try archive(in:folder,seconds:60)
        func scan(_ session: ArchiveSession) throws -> TapeActivity {
            try TapeActivity.read(folder:folder,session:session)
        }
        func reject(_ item: ArchiveSession) {
            do { _ = try scan(item); preconditionFailure("An invalid log was accepted") }
            catch { }
        }
        let activity = try scan(source)
        precondition(activity.runs.count == 1 && activity.suggestedMS == 39_998)
        precondition(activity.runs[0].startMS == 10_002 && activity.runs[0].endMS == 50_000)
        var item = source
        item.moments.append(ArchiveMark(atMS:33_000,name:"Keep"))
        let marked = try scan(item)
        precondition(marked.runs.first?.protected == true && marked.suggestedMS == 0)
        let extra = try TapeActivity.read(folder:folder,session:source,bookmarks:[35_500])
        precondition(extra.runs.first?.protected == true && extra.suggestedMS == 0)
        item = source
        item.segments[1].damaged = 1
        item.segments[2].events.append(ArchiveEvent(atMS:39_000,throughMS:40_040,track:"Video",reason:"Missing frames"))
        let damaged = try scan(item)
        precondition(damaged.suggestedMS == 0 && damaged.coveredMS < 45_000)
        item = source
        item.id = UUID()
        item.segments.remove(at:1)
        let recovered = try scan(item)
        precondition(recovered.suggestedMS > 0 && recovered.runs[0].startMS >= 30_000)
        item = source
        item.captureLog?.sha256 = nil
        reject(item)
        item = source
        item.tapeID = UUID()
        reject(item)
        item = source
        item.captureLog?.measurements += 1
        reject(item)
        item = source
        item.captureLog?.entries -= 1
        reject(item)
        item = source
        item.captureLog?.schemaVersion = 2
        reject(item)
        item = source
        item.captureLog?.file = "../Different.jsonl"
        reject(item)
        item = source
        item.captureLog?.sha256 = String(repeating:"0",count:64)
        reject(item)
        item = source
        item.captureLog?.issue = "Interrupted"
        reject(item)
        var calls = 0
        do {
            _ = try TapeActivity.read(folder:folder,session:source) {
                calls += 1
                if calls > 1 { throw CancellationError() }
            }
            preconditionFailure("Cancellation ignored")
        } catch is CancellationError { }
        let url = folder.appendingPathComponent(CaptureLogInfo.filename)
        let bytes = try Data(contentsOf:url)
        for (old,new) in [("\"seq\":2,","\"seq\":3,"),("\"schemaVersion\":1","\"schemaVersion\":2"),
                          (source.id.uuidString,UUID().uuidString),("\"kind\":\"closed\"","\"kind\":\"finishing\"")] {
            let modified = Data(String(decoding:bytes,as:UTF8.self).replacingOccurrences(of:old,with:new).utf8)
            precondition(modified != bytes)
            try modified.write(to:url)
            item = source
            item.captureLog?.sha256 = try LocalStore.hash(url)
            reject(item)
        }
        try bytes.dropLast().write(to:url)
        item = source
        item.captureLog?.sha256 = try LocalStore.hash(url)
        reject(item)
        try bytes.write(to:url)
        let moved = folder.appendingPathComponent("moved.jsonl")
        try FileManager.default.moveItem(at:url,to:moved)
        try FileManager.default.createSymbolicLink(at:url,withDestinationURL:moved)
        reject(source)
        print("PASS Smart Trim checks complete sealed logs, IDs, sequence, schema, counts, cancellation, recovery gaps and broken links.")
    }

    private static func watchChecks() {
        var clock = 0, watch = EndWatch()
        var policy = EndWatch.Policy.idle(120)
        @discardableResult func read(_ m: CaptureReading,skip: Int = 0) -> EndWatch.Decision {
            clock += 1+skip
            return watch.add(TapeSample(m,startMS:0,endMS:m.intervalMS),second:clock,receivedMS:clock*1000,policy:policy)
        }
        let idle = reading(idle:true), play = reading(idle:false)
        func scene() {
            precondition(read(play) == .watch && read(play) == .watch)
            precondition(watch.witnessed && !watch.alert && watch.lastSceneMS == clock*1000)
        }

        for _ in 1...400 { precondition(read(idle) == .watch) }
        precondition(watch.checkInput && !watch.possibleEnd)
        scene()
        policy = .alertOnly
        for n in 1...7200 {
            precondition(read(idle) == .watch)
            precondition(watch.possibleEnd == (n >= 45))
        }
        precondition(watch.timerMS == 0)
        for seconds in EndWatch.limits + EndWatch.shortLimits {
            policy = EndWatch.shortLimits.contains(seconds) ? .shortTest(seconds) : .idle(seconds)
            let grace = EndWatch.shortLimits.contains(seconds) ? seconds-20 : EndWatch.grace
            scene()
            for n in 1..<seconds {
                precondition(read(idle) == (n < seconds-grace ? .watch : .countdown(seconds-n)))
            }
            precondition(read(idle) == .finish)
        }
        policy = .idle(120)
        scene()
        for _ in 1...110 { read(idle) }
        watch.keep()
        for _ in 1...300 { precondition(read(idle) == .watch && !watch.alert) }
        read(play)
        for _ in 1...130 { precondition(read(idle) == .watch && !watch.alert) }
        scene()
        for _ in 1...119 { read(idle) }
        var sound = idle
        sound.rightRMSDBFS = -27; sound.rightPeakDBFS = -10
        precondition(read(sound) == .watch && watch.timerMS == 0)
        for _ in 1...119 { read(idle) }
        precondition(read(play) == .watch && watch.timerMS == 0)
        for _ in 1...118 { read(idle) }
        watch.select(.alertOnly)
        precondition(read(idle) == .watch && watch.timerMS == 1_000)
        precondition(read(idle,skip:1) == .watch && !watch.witnessed)
        for _ in 1...180 { precondition(read(idle) == .watch) }
        scene()
        var fluctuating = idle
        fluctuating.rightRMSDBFS = -55; fluctuating.rightPeakDBFS = -49
        for n in 1...210 { precondition(read(n%2 == 0 ? idle : fluctuating) == .watch && !watch.alert) }
        for change: (inout CaptureReading) -> Void in [
            { $0.failedReads = 1 }, { $0.audioUSBErrors = 1 }, { $0.videoUSBErrors = 1 },
            { $0.pcmFrames = 0 }, { $0.longestFrameMS = nil }, { $0.incompleteFrames = 1 }
        ] {
            scene()
            for _ in 1...119 { read(idle) }
            var invalid = idle; change(&invalid)
            for _ in 1...4 { precondition(read(invalid) == .watch) }
            precondition(!watch.witnessed && !watch.alert && watch.timerMS == 0)
        }
        for kind in [TapeSample.Kind.dark,.still,.camera,.motion,.unknown,.sound] {
            scene()
            for _ in 1...300 {
                clock += 1
                let event = watch.add(TapeSample(startMS:0,endMS:1_000,kind:kind),second:clock,receivedMS:clock*1000,policy:.idle(120))
                precondition(event == .watch)
            }
            precondition(watch.longPause == [.still,.dark,.camera].contains(kind))
        }
        print("PASS end watch, 2 h alert-only hold, idle and short limits, restart, pause, countdown return, drift, right-only audio and missing signals.")

        // Same uninterrupted decoder blue, with a single audio peak.
        // The picture clock must agree across modes. Only the opt-in rule
        // can finish before another ten uninterrupted quiet minutes.
        var spike = idle
        spike.leftPeakDBFS = -14
        let sample = TapeSample(spike,startMS:0,endMS:1000)
        precondition(sample.kind == .sound && sample.videoLost && sample.material)
        for rule in [EndWatch.Policy.idle(600),.videoLoss(600)] {
            policy = rule
            scene()
            for n in 1...600 {
                let decision = read(n == 208 ? spike : idle)
                let expected: EndWatch.Decision = !rule.videoOnly || n < 570 ? .watch :
                    n == 600 ? .finish : .countdown(600-n)
                precondition(decision == expected)
            }
            precondition(watch.videoLossMS == 600_000 && watch.idleMS == 392_000)
        }
        for seconds in EndWatch.limits {
            policy = .videoLoss(seconds)
            watch.reset()
            for _ in 1...seconds { precondition(read(sound) == .watch) }
            precondition(watch.checkInput && watch.timerMS == 0)
            scene()
            for n in 1..<seconds {
                precondition(read(n%2 == 0 ? idle : fluctuating) == (n < seconds-30 ? .watch : .countdown(seconds-n)))
            }
            precondition(read(sound) == .finish)
        }
        policy = .videoLoss(120)
        for change: (inout CaptureReading) -> Void in [
            { $0.stablePAL = 4 }, { $0.stablePAL = 1 }, { $0.idleFrames = 24 },
            { $0.vcr = 2 }, { $0.lumaP99 = 60 }, { $0.failedReads = 1 },
            { $0.pcmFrames = 0 }, { $0.incompleteFrames = 1 }, { $0.videoUSBErrors = 1 },
            { $0.audioUSBErrors = 1 }, { $0.longestFrameMS = nil }, { $0.leftPeakDBFS = nil }
        ] {
            scene()
            for _ in 1...119 { read(sound) }
            var invalid = sound
            change(&invalid)
            precondition(read(invalid) == .watch && watch.timerMS == 0 && watch.videoLossMS == 0)
        }
        scene()
        for _ in 1...119 { read(sound) }
        watch.keep()
        for _ in 1...130 { precondition(read(sound) == .watch && !watch.alert) }
        scene()
        for _ in 1...119 { read(idle) }
        policy = .idle(120)
        precondition(read(idle) == .watch && watch.timerMS == 1_000)
        policy = .videoLoss(120)
        precondition(read(sound) == .watch && watch.timerMS == 1_000)
        precondition(read(sound,skip:1) == .watch && !watch.witnessed && watch.timerMS == 0)
        precondition(EndWatch.Policy.videoLoss(35).limit == nil)
        // A short polling interval must not count as a full second.
        // Some players lower the VCR flag when the picture disappears.
        scene()
        var short = sound
        short.intervalMS = 999
        short.vcr = 0
        for _ in 1...119 { read(short) }
        precondition(read(short) == .countdown(1) && watch.timerMS == 119_880)
        precondition(read(short) == .finish)
        print("PASS video loss ignores sound only by request. Four limits, playback gate, new picture, signal faults, Keep Recording and timer changes checked.")
    }

    private static func darkWatchChecks() {
        var watch = EndWatch(), policy = EndWatch.Policy.idle(600), clock = 0
        @discardableResult func read(_ m: CaptureReading, skip: Int = 0, countTime: Bool = true) -> EndWatch.Decision {
            clock += 1+skip
            return watch.add(TapeSample(m,startMS:0,endMS:m.intervalMS),second:clock,
                             receivedMS:clock*1_000,policy:policy,countTime:countTime)
        }
        var play = reading(idle:false)
        play.rightRMSDBFS = -75; play.rightPeakDBFS = -63
        var still = play
        still.meanLumaChange = 3; still.classification = "tapeSignal"
        var change = still
        change.vcr = 2; change.tapeFlag = false
        change.videoFrames = 23; change.analysedFrames = 23
        change.longFields = 2; change.longestFrameMS = 80
        change.flags = ["fieldLength","lowDelivery"]
        var dark = still
        dark.classification = "uncertain"; dark.quietCamera = true
        dark.vcr = 0; dark.tapeFlag = false; dark.uniformDark = true
        dark.lumaP01 = 12; dark.lumaP99 = 30
        dark.spatialLumaDifference = 4; dark.chromaRowDifference = 0.25
        dark.leftRMSDBFS = -74; dark.leftPeakDBFS = -60; dark.audioStatus = "both channels quiet"
        // Analogue noise can look like motion. Keep the existing editing
        // classification and don't rely on the blank detector's playbackSeen.
        let sample = TapeSample(dark,startMS:0,endMS:1_000)
        precondition(sample.kind == .motion && sample.material && !sample.videoLost)
        func scene() {
            read(play); read(play)
            precondition(watch.witnessed && !watch.dismissed)
        }
        func staysOpen(_ seconds: Int) {
            for _ in 1...seconds { precondition(read(dark) == .watch && watch.timerMS == 0) }
        }
        staysOpen(650)
        for rule in [EndWatch.Policy.alertOnly,.videoLoss(600),.idle(120),.idle(300),.shortTest(35)] {
            policy = rule
            scene()
            staysOpen(1_210)
        }
        for limit in [600,1_200] {
            policy = .idle(limit)
            scene()
            for _ in 1...20 { read(still) }
            if limit == 600 { precondition(read(change) == .watch) }
            for second in 1..<limit {
                let expected: EndWatch.Decision = second < limit-30 ? .watch : .countdown(limit-second)
                precondition(read(dark) == expected)
                precondition(watch.darkMS == second*1_000 && watch.timerMS == watch.darkMS)
                precondition(watch.possibleEnd == (second >= 45) && !watch.longPause)
            }
            precondition(read(dark) == .finish && watch.idleMS == 0 && watch.videoLossMS == 0)
        }
        policy = .idle(600)
        var short = dark, long = dark
        short.intervalMS = 999; long.intervalMS = 1_001
        for exact in [false,true] {
            scene()
            read(short)
            for _ in 1...598 { read(dark) }
            if exact { precondition(read(long) == .finish && watch.timerMS == 600_000) }
            else {
                precondition(read(dark) == .countdown(1) && watch.timerMS == 599_999)
                precondition(read(play) == .watch && watch.timerMS == 0)
            }
        }
        // Every veto on the final reading cancels the stop. Another stretch
        // of quiet alone must not resurrect the expired transition.
        let vetoes: [(inout CaptureReading) -> Void] = [
            { $0.vcr = 1 }, { $0.vcr = 4; $0.tapeFlag = true }, { $0.vcrPolls = 3 },
            { $0.stablePAL = 3 }, { $0.colour = 3 }, { $0.colourPolls = 0; $0.colour = 0 },
            { $0.idleFrames = 1 }, { $0.uniformDark = nil }, { $0.uniformDark = false },
            { $0.meanLumaChange = 0 }, { $0.meanLumaChange = 4.1 }, { $0.meanLumaChange = nil },
            { $0.spatialLumaDifference = 0 }, { $0.spatialLumaDifference = 6.1 },
            { $0.lumaP99 = 33 }, { $0.lumaP01 = 29 }, { $0.lumaSamples = 0 },
            { $0.analysedFrames = 24 }, { $0.chromaRowDifference = 0.51 }, { $0.slantedFrames = 1 },
            { $0.leftRMSDBFS = -65 }, { $0.rightRMSDBFS = -65 },
            { $0.leftRMSDBFS = -70 }, { $0.rightRMSDBFS = -71 },
            { $0.leftPeakDBFS = -47 }, { $0.rightPeakDBFS = -47 }, { $0.leftFullScale = 1 },
            { $0.leftRMSDBFS = nil; $0.leftPeakDBFS = nil }, { $0.rightRMSDBFS = nil; $0.rightPeakDBFS = nil },
            { $0.leftPeakDBFS = .nan }, { $0.rightPeakDBFS = nil }, { $0.audioStatus = nil },
            { $0.audioStatus = "digital silence"; $0.leftRMSDBFS = nil; $0.leftPeakDBFS = nil
              $0.rightRMSDBFS = nil; $0.rightPeakDBFS = nil },
            { $0.failedReads = 1 }, { $0.longestFrameMS = 71 }, { $0.pcmFrames = 0 },
            { $0.videoUSBErrors = 1 }, { $0.audioUSBErrors = 1 }, { $0.incompleteFrames = 1 },
            { $0.shortFields = 1 }, { $0.flags = ["lowDelivery"] }, { $0.transport = ["audioDiscardedBytes":4] }
        ]
        for (index,veto) in vetoes.enumerated() {
            scene()
            for _ in 1...599 { read(dark) }
            precondition(watch.timerMS == 599_000)
            var last = dark
            veto(&last)
            precondition(read(last) == .watch && watch.timerMS == 0,"Missed dark input veto \(index)")
            staysOpen(605)
        }
        var noFlag = play
        noFlag.vcr = 0; noFlag.tapeFlag = false
        read(noFlag); read(noFlag); staysOpen(610)
        read(play); read(still); staysOpen(610)
        scene(); read(change); read(change); staysOpen(610)
        scene(); for _ in 1...61 { read(still) }; staysOpen(610)
        for fault: (inout CaptureReading) -> Void in [
            { $0.failedReads = 1 }, { $0.audioUSBErrors = 1 }, { $0.longFields = 3 },
            { $0.rightPeakDBFS = nil }, { $0.longestFrameMS = 101 }, { $0.incompleteFrames = 1 }
        ] {
            scene()
            var bad = change
            fault(&bad); read(bad); staysOpen(610)
        }
        scene()
        change.vcr = 1
        read(change); read(dark)
        precondition(watch.timerMS == 1_000)
        scene()
        change.vcr = 3; change.tapeFlag = true
        read(change)
        for _ in 1...599 { read(dark) }
        precondition(watch.timerMS == 599_000)
        let blue = reading(idle:true)
        precondition(read(blue) == .watch && watch.timerMS == 1_000 && watch.darkMS == 0)
        for _ in 1...598 { read(blue) }
        staysOpen(610)
        scene()
        for _ in 1...580 { read(dark) }
        watch.keep(); staysOpen(610)
        scene()
        policy = .alertOnly
        staysOpen(600)
        policy = .idle(600)
        read(dark,countTime:false)
        precondition(watch.timerMS == 0 && watch.darkMS == 601_000)
        for _ in 1...599 { read(dark) }
        precondition(watch.timerMS == 599_000)
        precondition(read(dark,skip:1) == .watch && !watch.witnessed)
        staysOpen(610)
        print("PASS dark PAL transition, 10 and 20 minute timers, \(vetoes.count) final-second vetoes, late settings, cancellation and reacquisition.")
    }

    static func run() throws {
        watchChecks()
        darkWatchChecks()
        classify()
        group()
        playbackChecks()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("TapeActivity-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(tmp)
        defer { try? FileManager.default.removeItem(at:tmp) }
        let small = tmp.appendingPathComponent("short",isDirectory:true)
        try LocalStore.directory(small)
        try verify(in:small)
        let interrupted = tmp.appendingPathComponent("playback",isDirectory:true)
        try LocalStore.directory(interrupted)
        var playback = try archive(in:interrupted,seconds:16) { i, reading in reading = playbackReading(i) }
        let scan = try TapeActivity.read(folder:interrupted,session:playback)
        precondition(scan.playbackChecks.map(\.kind) == [.unstable,.held] && scan.suggestedMS == 0)
        playback.events.append(ArchiveEvent(atMS:3_100,throughMS:3_200,track:"Both",reason:"USB connection interrupted"))
        let excluded = try TapeActivity.read(folder:interrupted,session:playback)
        precondition(excluded.playbackChecks.map(\.kind) == [.held])
        let long = try archive(in:tmp,seconds:10_800)
        let start = Date()
        let activity = try TapeActivity.read(folder:tmp,session:long)
        precondition(activity.coveredMS == 10_800_000 && activity.samples.count == 10_800)
        precondition(activity.suggestedMS == 660_000-6*2 && activity.runs.count == 6)
        precondition(activity.runs.allSatisfy { $0.before && $0.after && $0.suggested })
        print(String(format:"PASS 3 h of numeric observations, 10,800 reads, 6 idle runs and 6 playback returns in %.3f s.",Date().timeIntervalSince(start)))
    }
}
