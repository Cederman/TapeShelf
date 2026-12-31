// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

final class Reports: @unchecked Sendable {
    let lock = NSLock()
    private var rows = [CaptureProgress]()
    private let pending = DispatchSemaphore(value:0)
    func add(_ p: CaptureProgress) {
        lock.withLock { rows.append(p) }
        pending.signal()
    }
    func wait(_ phase: CaptureProgress.Phase? = nil) -> CaptureProgress {
        while pending.wait(timeout:.now()+20) == .success {
            let p = lock.withLock { rows.removeFirst() }
            if p.done || p.phase == phase { return p }
        }
        fatalError("Timed out waiting for the recorder")
    }
}

@main enum RecorderTests {
    static let output = URL(fileURLWithPath:".build",isDirectory:true)
        .appendingPathComponent("capture-fixture-"+UUID().uuidString,isDirectory:true)
    static let quiet = Data(repeating:0,count:384*4)

    static func image(_ n: Int) -> Data {
        var pixels = Data(repeating:128,count:PALTransport.videoSize)
        pixels.withUnsafeMutableBytes { raw in
            let data = raw.bindMemory(to:UInt8.self)
            for y in 0..<576 {
                for x in stride(from:0,to:720,by:2) {
                    let i = (720*y+x)*2
                    data[i] = UInt8(90 + x/16)
                    data[i+1] = UInt8((x+y+n)%254 + 1)
                    data[i+2] = UInt8(90 + y/8)
                    data[i+3] = UInt8((x+y+n+1)%254 + 1)
                }
            }
        }
        return pixels
    }

    static func fixture(id: Int, tools: MediaTools, video: Bool, audio: Bool) throws {
        let writer = try SegmentWriter(folder:output,id:id,start:0)
        var clock = InputClock(origin:1_000_000_000)
        for t in 0..<125 {
            if audio {
                let at = 1_008_000_000 + t * 8_000_000 + (t >= 80 ? 32_000_000 : 0)
                let s = IncomingBlock(video:false,hostNS:UInt64(at),payload:quiet,intact:true)
                try writer.write(clock.time(s))
            }
            if video && t%5 == 4 {
                let at = 1_012_000_000 + t*8_000_000 + (t >= 60 ? 24_000_000 : 0)
                let v = IncomingBlock(video:true,hostNS:UInt64(at),payload:image(t),intact:t != 34)
                try writer.write(clock.time(v))
            }
        }
        let part = try writer.finish()
        precondition(part.videoFrames == (video ? 25 : 0))
        precondition(part.soundFrames == (audio ? 48000 : 0))
        precondition(part.audioLimits == (audio ? AudioLimits() : nil))
        precondition(part.damaged == (video ? 1 : 0))
        precondition(part.events.contains { $0.track == "Video" })
        precondition(part.events.contains { $0.track == "Audio" })
        let done = try tools.finalize(part,folder:output)
        precondition(done.verified && done.masterSHA256 != nil)
        let paths = SegmentPaths(output,part)
        let fileHash = try LocalStore.hash(paths.master)
        precondition(fileHash == done.masterSHA256)
        var falseExpectation = done
        if video { falseExpectation.pictureSHA256 = "wrong" } else { falseExpectation.soundSHA256 = "wrong" }
        do {
            try tools.verify(falseExpectation,movie:paths.master,journal:paths.journal)
            fatalError("Mismatching hash accepted")
        } catch { precondition(error.localizedDescription.contains("Decoded samples")) }
        print("PASS lossless recording, index, timestamps, track flags, independent read-back and wrong-hash detection",done.videoFrames,done.soundFrames)
    }

    static func feed(_ writer: CaptureWriter, start: Int, count: Int) {
        let frame = image(start)
        for i in start..<(start+count) {
            let ns = UInt64(1_000_000_000+i*40_000_000)
            for j in 1...5 {
                quiet.withUnsafeBytes { a in
                    writer.receive(video:false,time:ns+UInt64(j*8_000_000),bytes:a.baseAddress!,length:a.count,intact:true)
                }
            }
            frame.withUnsafeBytes { p in
                writer.receive(video:true,time:ns+40_000_000,bytes:p.baseAddress!,length:p.count,intact:true)
            }
        }
    }

    // At 20->61 ms the next picture falls just over a grid boundary.
    // At 101->140 ms both pictures share the same playback tick. Keep
    // the original journal, pixels and PCM in both cases.
    static func cadenceChecks(_ tools: MediaTools) throws {
        let folder = output.appendingPathComponent("Grid test")
        try LocalStore.directory(folder)
        var session = ArchiveSession(profile:CaptureProfile())
        let pictures = [20,61,101,140,180,220]
        for (i,range) in [0..<40,40..<120,120..<280].enumerated() {
            let writer = try SegmentWriter(folder:folder,id:i+1,start:range.lowerBound)
            for ms in range {
                for v in [false,true] where v ? pictures.contains(ms) : ms%8 == 0 {
                    let block = IncomingBlock(video:v,hostNS:UInt64(ms+(v ? 40 : 8))*1_000_000,
                                              payload:v ? image(ms) : quiet,intact:true)
                    try writer.write(TimestampedBlock(source:block,ms:ms))
                }
            }
            let part = try writer.finish()
            session.segments.append(try tools.finalize(part,folder:folder))
        }
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = 280
        try session.save(folder)
        let full = try ReviewJob().export(folder:folder)
        guard let log = CatalogStore.playbackLog(full,for:session) else { fatalError("Missing complete playback map.") }
        precondition(log.frames == 14 && log.heldPictureMS == [40] && log.droppedPictureMS == [120])
        precondition(log.droppedVideo == 1 && log.silentSamples == 0 && log.blackFrames == 2)
        let prior = try SavedMoment(name:"held",at:59,in:session,folder:folder)
        precondition(prior.part == 1 && prior.frame == 1 && !prior.uncertain)
        let later = try SavedMoment(name:"latest",at:124,in:session,folder:folder)
        precondition(later.part == 3 && later.frame == 1 && !later.uncertain)
        let cut = try ReviewJob().export(folder:folder,options:ReviewOptions(gaps:.remove,fromMS:40,untilMS:200))
        let note: ReviewLog = try LocalStore.load(cut.deletingPathExtension().appendingPathExtension("json"))
        precondition(note.heldPictureMS == [40] && note.frames == 8 && note.blackFrames == 0 && note.removedTicks == 0)
        for part in session.segments {
            let paths = SegmentPaths(folder,part)
            let sha = try LocalStore.hash(paths.master)
            precondition(sha == part.masterSHA256)
        }
        print("PASS 41/39 ms picture cadence across parts. MP4 holds, collisions, trims and bookmark references checked. All masters unchanged.")
    }

    static func writerChecks() throws {
        let reports = Reports()
        var paused = WriteOptions()
        let resume = DispatchSemaphore(value:0)
        var firstCheck = true
        paused.space = { _ in
            if firstCheck {
                firstCheck = false
                precondition(resume.wait(timeout:.now()+5) == .success)
            }
            return 5_000_000_000
        }
        let direct = CaptureWriter(destination:output,profile:CaptureProfile(),options:paused,update:{ reports.add($0) })
        direct.begin()
        precondition(direct.recording)
        feed(direct,start:0,count:12)
        direct.mark(host:1_300_000_000,stale:true)
        direct.finish()
        resume.signal()
        let instant = reports.wait()
        precondition(instant.phase == .verified && instant.video == 12 && instant.audio == 23040 && instant.verifiedMS == 480)
        precondition(instant.moments == 1 && instant.uncertainMark)
        print("PASS 12 frames and 23,040 PCM sample frames delivered entirely during paused preflight, Finish before disk check, all verified.")
        var opts = WriteOptions()
        let tapeID = UUID()
        opts.tapeID = tapeID
        opts.segmentMS = 400
        let w = CaptureWriter(destination:output,profile:CaptureProfile(),options:opts,update:{ reports.add($0) })
        w.begin()
        let ready = reports.wait(.writing)
        guard let folder = ready.folder, w.recording else { fatalError(ready.warning ?? "Cannot start writer") }
        do {
            _ = try DiskLease(folder)
            fatalError("Accepted duplicate writer")
        } catch { precondition(error.localizedDescription.contains("already using")) }
        feed(w,start:0,count:15)
        w.mark(host:1_600_000_000)
        feed(w,start:15,count:10)
        w.finish()
        w.finish()
        let done = reports.wait()
        guard done.phase == .verified else { fatalError(done.warning ?? done.phase.rawValue) }
        precondition(done.moments == 1 && !done.uncertainMark)
        let session = try ArchiveSession.read(folder)
        precondition(session.tapeID == tapeID)
        precondition(session.finished && session.segments.count==3 && session.verifiedMS==1000 && session.moments.count==1)
        precondition(session.moments[0].part == 2 && session.moments[0].frame == 5 && session.moments[0].atMS == 560 && !session.moments[0].estimated)
        precondition(session.segments.map(\.videoFrames)==[10,10,5] && session.segments.map(\.soundFrames).reduce(0,+)==48000)
        for s in session.segments {
            let p = SegmentPaths(folder,s)
            precondition(!FileManager.default.fileExists(atPath:p.staging.path))
            let hash = try LocalStore.hash(p.master)
            precondition(hash==s.masterSHA256)
        }
        print("PASS concurrent segment finalization, duplicate-writer exclusion, mark, double finish and verified spool retirement.")
        let movie = try ReviewJob().export(folder:folder)
        let joined: ReviewLog = try LocalStore.load(movie.deletingPathExtension().appendingPathExtension("json"))
        precondition(joined.frames == 50 && joined.spans.count == 1 && joined.blackFrames == 0 && joined.silentSamples == 0)
        let clip = try ReviewJob().export(folder:folder,options:ReviewOptions(audio:.stereo,fromMS:360,untilMS:840))
        let selected: ReviewLog = try LocalStore.load(clip.deletingPathExtension().appendingPathExtension("json"))
        precondition(clip != movie && selected.frames == 24 && selected.spans[0].sourceStart == 360 && selected.spans[0].sourceEnd == 840)
        let cancelled = ReviewJob()
        do {
            _ = try cancelled.export(folder:folder) { _ in cancelled.cancel() }
            fatalError("Export continued after cancel")
        } catch { precondition(error.localizedDescription.contains("cancelled")) }
        let recording = folder.deletingLastPathComponent()
        precondition(folder.lastPathComponent == "Capture" && movie.deletingLastPathComponent().lastPathComponent == "Exports")
        let project = try RecordingProject.load(recording.appendingPathComponent("Recording.tapeshelf"))
        precondition(project.matches(session))
        let filenames = try FileManager.default.contentsOfDirectory(atPath:movie.deletingLastPathComponent().path)
        precondition(filenames.filter{$0.hasSuffix(".mp4")}.count==2 && !filenames.contains{$0.contains(".partial.")})
        for s in session.segments {
            let checksum = try LocalStore.hash(SegmentPaths(folder,s).master)
            precondition(checksum == s.masterSHA256)
        }
        print("PASS mono 50p MP4, 3-part joins, non-destructive stereo clip, cancelled export and intact masters.")
        try CatalogTests.run(session,folder:folder,copy:movie,trim:clip,root:output)
        try damagedFolderChecks(folder,session)

        let resumed = CaptureWriter(destination:output,profile:CaptureProfile(),update:{ reports.add($0) })
        resumed.begin()
        precondition(reports.wait(.writing).phase == .writing)
        feed(resumed,start:0,count:5)
        resumed.suspend()
        precondition(reports.wait(.interrupted).phase == .interrupted && !resumed.recording)
        resumed.resume(profile:CaptureProfile())
        precondition(reports.wait(.writing).phase == .writing && resumed.recording)
        feed(resumed,start:30,count:5)
        resumed.finish()
        let gapResult = reports.wait()
        let gapped = try ArchiveSession.read(gapResult.folder!)
        precondition(gapResult.phase == .review && gapped.finished && gapped.segments.count == 2 && gapped.events.first?.atMS == 200)
        precondition(gapped.segments.map(\.videoFrames).reduce(0,+)==10 && gapped.segments.map(\.soundFrames).reduce(0,+)==19200)
        print("PASS simulated USB gap, separate verified parts and no invented frames or sound.")
        let keep = try ReviewJob().export(folder:gapResult.folder!)
        let keepLog: ReviewLog = try LocalStore.load(keep.deletingPathExtension().appendingPathExtension("json"))
        precondition(keepLog.frames == 70 && keepLog.blackFrames == 50 && keepLog.silentSamples == 48000)
        let mp4Hash = try LocalStore.hash(keep)
        precondition(keepLog.mp4SHA256 == mp4Hash)
        do {
            _ = try ReviewJob().export(folder:gapResult.folder!,options:ReviewOptions(fromMS:400,untilMS:800))
            fatalError("Exported only content that never arrived.")
        } catch { precondition(error.localizedDescription.contains("gap")) }
        print("PASS a silent black gap alone cannot masquerade as an export. Full MP4 checksum matches.")
        let cut = try ReviewJob().export(folder:gapResult.folder!,options:ReviewOptions(gaps:.remove))
        let cutLog: ReviewLog = try LocalStore.load(cut.deletingPathExtension().appendingPathExtension("json"))
        precondition(cutLog.frames == 20 && cutLog.removedTicks == 25 && cutLog.spans.count == 3)
        precondition(cutLog.movieMS(at:200) == nil && cutLog.sourceMS(at:200) == 1200 && cutLog.movieMS(at:1200)==200)
        precondition(keepLog.sourceMS(at:200)==200 && keepLog.movieMS(at:1200)==1200)
        let inGap = try SavedMoment(name:"Gap",at:320,in:gapped,folder:gapResult.folder!)
        precondition(inGap.uncertain && inGap.part == nil && inGap.frame == nil)
        print("PASS MP4 gap modes. The one-second gap was mapped to black and silence or removed explicitly.")
        let selectionA = MovieSelection(folder,session:session,range:ClipRange(start:320,end:800))
        let selectionB = MovieSelection(gapResult.folder!,session:gapped,range:ClipRange(start:80,end:1320))
        let ordered = [selectionB, selectionA]
        let joinedFile = try ReviewJob().export(selections:ordered,
            options:ReviewOptions(audio:.stereo,gaps:.remove,shape:.wide,field:.bottom,destination:output))
        let family: FamilyMovieLog = try LocalStore.load(joinedFile.deletingPathExtension().appendingPathExtension("json"))
        let familyHash = try LocalStore.hash(joinedFile)
        precondition(family.mp4SHA256 == familyHash)
        precondition(family.clips.count == 2 && family.frames == 36)
        precondition(family.clips[0].movie.width == 1024 && family.clips[1].movie.field == ReviewOptions.Field.bottom.rawValue)
        precondition(family.source(at:0)?.session == gapped.id && family.source(at:0)?.time == 80)
        precondition(family.source(at:119)?.time == 199 && family.source(at:120)?.time == 1200)
        precondition(family.source(at:239)?.time == 1319 && family.source(at:240)?.time == 320)
        precondition(family.source(at:240)?.session == session.id && family.source(at:720)==nil)
        let continuousFile = try ReviewJob().export(selections:ordered.reversed(),options:ReviewOptions(destination:output))
        let continuous: FamilyMovieLog = try LocalStore.load(continuousFile.deletingPathExtension().appendingPathExtension("json"))
        precondition(continuous.frames == 86 && continuous.clips[1].movie.blackFrames == 50)
        precondition(continuous.source(at:479)?.session == session.id && continuous.source(at:480)?.session == gapped.id)
        precondition(continuous.source(at:480)?.time == 80 && continuous.source(at:560)?.time == 160)
        let stale = MovieSelection(folder,session:gapped)
        do {
            _ = try ReviewJob().export(selections:[stale,selectionA])
            fatalError("Changed source used")
        } catch { precondition(error.localizedDescription.contains("no longer matches")) }
        let midway = ReviewJob()
        do {
            _ = try midway.export(selections:ordered,options:ReviewOptions(destination:output)) { label in
                if label.hasPrefix("Clip 2") { midway.cancel() }
            }
            fatalError("Cancellation ignored between recordings")
        } catch { precondition(error.localizedDescription.contains("cancelled")) }
        for pair in [(folder,session),(gapResult.folder!,gapped)] {
            for part in pair.1.segments {
                let path = SegmentPaths(pair.0,part)
                let hash = try LocalStore.hash(path.master)
                let journal = try LocalStore.hash(path.journal)
                precondition(hash == part.masterSHA256 && journal == part.indexSHA256)
            }
        }
        print("PASS joins across two recordings in both orders, 4:3 and 16:9, both field order choices, cut and preserved gaps, exact maps, stale link, cancel at second clip and original hashes.")

        let single = CaptureWriter(destination:output,profile:CaptureProfile(),options:opts,update:{ reports.add($0) })
        single.begin()
        precondition(reports.wait(.writing).phase == .writing)
        feed(single,start:0,count:10)
        for i in 51...100 {
            quiet.withUnsafeBytes { a in
                single.receive(video:false,time:UInt64(1_000_000_000+i*8_000_000),bytes:a.baseAddress!,length:a.count,intact:true)
            }
        }
        feed(single,start:20,count:10)
        single.finish()
        let one = reports.wait()
        guard let oneFolder = one.folder, one.phase == .review else { fatalError("One track gap unreported") }
        let included = try ReviewJob().export(folder:oneFolder)
        let soundLog: ReviewLog = try LocalStore.load(included.deletingPathExtension().appendingPathExtension("json"))
        precondition(soundLog.frames == 60 && soundLog.blackFrames == 20 && soundLog.silentSamples == 0)
        print("PASS MP4 keeps all received audio through a 400 ms picture dropout.")

        opts.space = { _ in 500_000_000 }
        let low = CaptureWriter(destination:output,profile:CaptureProfile(),options:opts,update:{ reports.add($0) })
        low.begin()
        feed(low,start:0,count:3)
        let denied = reports.wait()
        precondition(denied.phase == .failed && denied.folder == nil && !low.recording && denied.video == 0)
        var checks = 0
        opts.space = { _ in checks += 1; return checks > 2 ? 1_000_000_000 : 5_000_000_000 }
        let runOut = CaptureWriter(destination:output,profile:CaptureProfile(),options:opts,update:{ reports.add($0) })
        runOut.begin()
        precondition(reports.wait(.writing).phase == .writing)
        feed(runOut,start:0,count:35)
        runOut.finish()
        let stopped = reports.wait()
        let partial = try ArchiveSession.read(stopped.folder!)
        precondition(!partial.finished && partial.activePart != nil && partial.segments.filter(\.verified).count == 2)
        precondition(stopped.warning?.contains("Low disk space") == true)
        print("PASS preflight refusal and simulated storage loss. Closed parts survived. Pending bytes retained.")
        let stage = SegmentPaths(stopped.folder!,SegmentInfo(id:3,startMS:0,endMS:0)).staging
        let original = try LocalStore.hash(stage)
        let recovered = try ArchiveRecovery.recover(stopped.folder!,to:output,tools:MediaTools.locate())
        let after = try LocalStore.hash(stage)
        let salvaged = try ArchiveSession.read(recovered)
        precondition(original == after && salvaged.finished && salvaged.segments.count==3)
        precondition(salvaged.segments.map(\.videoFrames).reduce(0,+)==25)
        print("PASS recovered the first 25 frames, including a partial segment, without changing the source spool.")
        opts = WriteOptions()
        opts.simulatedDelayUS = 5000
        opts.memoryLimit = 900000
        let slow = CaptureWriter(destination:output,profile:CaptureProfile(),options:opts,update:{ reports.add($0) })
        slow.begin()
        precondition(reports.wait(.writing).phase == .writing)
        feed(slow,start:0,count:25)
        let overflow = reports.wait()
        precondition(overflow.warning?.contains("queue filled") == true && !slow.recording && overflow.video < 25)
        print("PASS bounded memory and explicit stop with a slow simulated disk.")
    }

    static func damagedFolderChecks(_ folder: URL, _ session: ArchiveSession) throws {
        let files = FileManager.default
        let broken = output.appendingPathComponent("VHS incomplete copy",isDirectory:true)
        try files.copyItem(at:folder,to:broken)
        let index = broken.appendingPathComponent(ArchiveSession.indexName)
        let middle = SegmentPaths(broken,session.segments[1])
        try files.moveItem(at:middle.master,to:broken.appendingPathComponent("Unavailable.mkv"))
        precondition(ArchiveRecovery.missingParts(session,in:broken) == [2])
        let oldIndex = try LocalStore.hash(index)
        let recovered = try ArchiveRecovery.recover(broken,to:output,tools:MediaTools.locate())
        let afterIndex = try LocalStore.hash(index)
        let kept = try ArchiveSession.read(recovered)
        precondition(oldIndex == afterIndex && kept.finished && kept.hasIssues && kept.id != session.id)
        precondition(kept.tapeID == session.tapeID && kept.segments.map(\.startMS) == [0,800])
        precondition(kept.verifiedMS == 600 && kept.events.contains { $0.atMS == 400 && $0.throughMS == 800 })
        let watch = try ReviewJob().export(folder:recovered)
        let log: ReviewLog = try LocalStore.load(watch.deletingPathExtension().appendingPathExtension("json"))
        precondition(log.blackFrames == 20 && log.silentSamples == 19200 && log.frames == 50)
        for (src,dst) in zip([0,2],kept.segments) {
            let hashed = try LocalStore.hash(SegmentPaths(recovered,dst).master)
            precondition(hashed == session.segments[src].masterSHA256)
        }
        print("PASS missing middle part. Both intact neighbours kept their timestamps and bytes. Playback copy identifies the gap.")

        try files.copyItem(at:broken.appendingPathComponent("Unavailable.mkv"),to:middle.master)
        var ending = session
        ending.closed = nil
        ending.activePart = 4
        try ending.save(broken)
        let empty = try ArchiveRecovery.recover(broken,to:output,tools:MediaTools.locate())
        let final = try ArchiveSession.read(empty)
        precondition(final.finished && final.hasIssues && final.segments.count == 3 && final.activePart == nil)
        precondition(final.events.contains { $0.reason.contains("part 4 not recovered") })
        print("PASS empty active part after interruption. Prior verified files remained exportable.")

        func mustFail(_ action: () throws -> Void) {
            do { try action(); fatalError("Invalid metadata accepted") } catch { }
        }
        for n in 0..<6 {
            var bad = session
            switch n {
            case 0: bad.segments[0].soundFrames = Int.max
            case 1: bad.segments[0].endMS = Int.max
            case 2: bad.segments[0].bytes = UInt64.max
            case 3: bad.segments[0].startMS = -1
            case 4: bad.activePart = 3
            default: bad.segments[1].masterSHA256 = nil
            }
            try bad.save(broken)
            mustFail { _ = try ArchiveSession.read(broken) }
        }
        var stale = session.segments[1]
        stale.startMS += 100
        mustFail { _ = try PacketInfo.checkedRows(middle.journal,part:stale) }
        try files.moveItem(at:index,to:broken.appendingPathComponent("Broken.json"))
        try files.createSymbolicLink(at:index,withDestinationURL:folder.appendingPathComponent(ArchiveSession.indexName))
        mustFail { _ = try ArchiveSession.read(broken) }
        print("PASS rejected linked, overflowing and inconsistent recording indexes before export.")
    }

    static func manualAndArmedChecks() throws {
        let notices = Reports()
        var options = WriteOptions()
        options.waitForPlayback = true
        options.leadInMS = 400
        let root = output.appendingPathComponent("armed",isDirectory:true)
        try LocalStore.directory(root)
        func session(_ config: WriteOptions) -> CaptureWriter {
            CaptureWriter(destination:root,profile:CaptureProfile(),options:config,update:{ notices.add($0) })
        }
        for disconnect in [true,false] {
            let idle = session(options)
            idle.begin()
            precondition(notices.wait(.armed).folder == nil && idle.armed && !idle.recording)
            feed(idle,start:0,count:15)
            if disconnect { idle.suspend() } else { idle.finish() }
            idle.trigger()
            precondition(notices.wait().phase == .disarmed && !idle.recording && !idle.armed)
        }
        let contents = try FileManager.default.contentsOfDirectory(atPath:root.path)
        precondition(contents.isEmpty)
        print("PASS arming stores no files. Both cancellation and USB loss discarded the RAM buffer.")

        options.maximumMS = 1000
        let w = session(options)
        w.begin()
        precondition(notices.wait(.armed).phase == .armed)
        feed(w,start:0,count:15)
        w.trigger()
        w.trigger()
        precondition(notices.wait(.writing).phase == .writing)
        feed(w,start:15,count:25)
        let done = notices.wait()
        let kept = try ArchiveSession.read(done.folder!)
        precondition(kept.finished && kept.segments.count==1 && kept.incomingMS==1000)
        precondition(kept.segments[0].videoFrames==25 && kept.segments[0].soundFrames==48000)
        precondition(kept.originNS==1_200_000_000 && kept.bufferedMS==392 && kept.requestedLimitMS==1000)
        precondition(kept.finishReason?.contains("limit") == true && done.stoppedForTime && !w.recording)
        print("PASS armed start, bounded lead-in, duplicate trigger and timed finish. Exactly 25 frames and 48000 PCM frames preserved.")

        options.waitForPlayback = false
        options.maximumMS = 400
        let timed = session(options)
        timed.begin()
        precondition(notices.wait(.writing).phase == .writing)
        feed(timed,start:0,count:4)
        let end = notices.wait()
        let halted = try ArchiveSession.read(end.folder!)
        precondition(halted.finished && halted.finishReason?.contains("limit") == true && end.stoppedForTime && end.video == 4 && !timed.recording)
        print("PASS time limit also closes the recording if the input stops delivering data.")
    }

    static func crash(_ folder: URL) throws {
        let writer = try SegmentWriter(folder:folder,id:1,start:0)
        for i in 0..<4 {
            let frame = IncomingBlock(video:true,hostNS:UInt64((i+1)*40_000_000),payload:image(i),intact:true)
            try writer.write(TimestampedBlock(source:frame,ms:i*40))
        }
        let url = SegmentPaths(folder,writer.part).staging
        let f = try FileHandle(forWritingTo:url)
        try f.truncate(atOffset:writer.part.bytes-100)
        // Simulate process death before close and a torn final packet.
        _exit(17)
    }

    static func crashChecks() throws {
        let source = output.appendingPathComponent("VHS interrupted fixture",isDirectory:true)
        try LocalStore.directory(source)
        var session = ArchiveSession(profile:CaptureProfile())
        session.activePart = 1
        try session.save(source)
        let run = Process()
        run.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
        run.arguments = ["--fixture-crash",source.path]
        try run.run()
        run.waitUntilExit()
        precondition(run.terminationStatus==17)
        let interrupted = try ArchiveSession.read(source)
        precondition(!interrupted.finished)
        let folder = try ArchiveRecovery.recover(source,to:output,tools:MediaTools.locate())
        let kept = try ArchiveSession.read(folder)
        precondition(kept.finished && kept.hasIssues && kept.segments[0].videoFrames == 3 && kept.segments[0].soundFrames == 0)
        print("PASS abrupt child exit with the final frame truncated. All three whole frames verified in a new recovery folder.")
    }
    static func main() throws {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--recording-volume" {
            do { try recordingVolumeChecks(in:URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)) }
            catch { print("FAIL",error.localizedDescription); exit(1) }
            return
        }
        if CommandLine.arguments.dropFirst().first == "--projects" { try ProjectTests.run(); return }
        if CommandLine.arguments.dropFirst().first == "--mkv" { try MKVTests.run(); return }
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--interrupt-mkv" {
            try MKVTests.interrupt(URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true))
            return
        }
        if CommandLine.arguments.dropFirst().first == "--review-export" { try FullReviewTests.run(); return }
        var estimate = StorageRate()
        let budget = Int64(23_100_000_000)
        estimate.record(bytes:240_000_000,ms:15000,pictures:375,samples:720000)
        precondition(estimate.estimate(budget) == nil)
        estimate.record(bytes:240_000_000,ms:15000,pictures:375,samples:720000)
        precondition(estimate.estimate(budget) == 1155 && estimate.estimate(-1) == 0)
        for _ in 0..<4 { estimate.record(bytes:1_000_000,ms:15000,pictures:375,samples:720000) }
        precondition(estimate.estimate(budget) == 2000)
        estimate.record(bytes:1_000_000,ms:15000,pictures:0,samples:720000)
        precondition(estimate.estimate(budget) == nil)
        print("PASS independent raw and recent disk budgets, sample minimum, 25% margin, blank cap and single-track reset.")
        var stats = AudioLimits()
        var block = Data(repeating:0,count:4*192)
        block[48*4+1] = 128
        block[49*4] = 255
        block[49*4+1] = 127
        block[112*4+2] = 254
        block[112*4+3] = 127
        stats.add(block,packetMS:103)
        stats.add(block,packetMS:107)
        precondition(stats.left.peak == 32768 && stats.left.firstMS == 104)
        precondition(stats.left.hits == 4 && stats.left.blocks == 2 && stats.right.peak == 32766)
        precondition(stats.right.hits == 0 && stats.right.firstMS == nil && stats.right.blocks == 0)
        print("PASS exact left and right endpoint counts, peak, distinct packets and first timestamp.")
        setbuf(stdout,nil)
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1]=="--fixture-writer-exit" {
            try abruptRecording(in:URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true))
            return
        }
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1]=="--fixture-crash" {
            try crash(URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true))
            return
        }
        let tools = try MediaTools.locate()
        try tools.ready()
        try LocalStore.directory(output)
        print("Synthetic session",output.path)
        try fixture(id:1,tools:tools,video:true,audio:true)
        try fixture(id:2,tools:tools,video:false,audio:true)
        try fixture(id:3,tools:tools,video:true,audio:false)
        print("PASS single-track segments preserve only the track received.")
        try writerChecks()
        try cadenceChecks(tools)
        try CutExportTests.run(tools, root: output)
        try TapeActivityTests.run()
        try TapeEditTests.run()
        try TapeScenesTests.run()
        try TapeScannerTests.run()
        try ChapterExportTests.run()
        try crashChecks()
        try restartChecks(tools)
        try manualAndArmedChecks()
        try storageAndPauseChecks()
        try FileManager.default.removeItem(at:output)
    }
}
