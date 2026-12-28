// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

extension RecorderTests {
    // Sparse fixtures exercise the same size checks as a catalog refresh.
    // The part contents are never decoded.
    private static func storageEstimates() throws {
        let folder = output.appendingPathComponent("Planning")
        try LocalStore.directory(folder)
        var session = ArchiveSession(profile:CaptureProfile())
        session.closed = Date()
        session.evidence = CaptureEvidence(windows:75,changingWithAudio:55,idle:15)
        try session.save(folder)
        func measure() -> RecordingFootprint? { RecordingFootprint.measure(session,in:folder) }
        func file(_ url: URL,_ size: UInt64) throws {
            let handle = try LocalStore.writer(url)
            defer { try? handle.close() }
            try handle.truncate(atOffset:size)
        }
        for (i,mb) in [95,105,110,120,4].enumerated() {
            var part = SegmentInfo(id:i+1,startMS:i*15_000,endMS:(i+1)*15_000)
            part.videoFrames = 375
            part.soundFrames = 720_000
            part.verified = true
            let files = SegmentPaths(folder,part)
            try file(files.master,UInt64(mb*1_000_000-100_000))
            try file(files.journal,90_000)
            try file(files.index,10_000)
            session.segments.append(part)
            if i < 3 { precondition(measure()?.typicalPALBytesPerMinute == nil) }
            if i == 3 { precondition(measure()?.typicalPALBytesPerMinute == 430_000_000) }
        }
        let files = SegmentPaths(folder,session.segments[0])
        try file(files.staging,314_000_000)
        let sample = ShelfEntry(state:.review,session:session,footprint:measure())
        var entries = [session.id:sample]
        let recent = StorageEstimate.recent(in:entries)
        precondition(recent.archiveRate == 420_000_000 && recent.bytes(seconds:3600) == 25_200_000_000)
        precondition(recent.bytes(seconds:12) == 84_000_000 && recent.bytes(seconds:-1) == 0)
        precondition(StorageEstimate(archiveRate:.max).archiveRate == nil)
        session.id = UUID()
        session.created.addTimeInterval(10)
        session.segments.removeLast()
        entries[session.id] = ShelfEntry(state:.ready,session:session,footprint:measure())
        precondition(StorageEstimate.recent(in:entries).archiveRate == 430_000_000)
        entries[session.id]?.session?.ffv1Coder = .range
        precondition(StorageEstimate.recent(in:entries).archiveRate == recent.archiveRate)
        precondition(StorageEstimate.recent(in:entries,matching:.range).archiveRate == 430_000_000)
        entries[session.id]?.state = .missing
        precondition(StorageEstimate.recent(in:entries,matching:.range).coder == .rice)
        precondition(StorageEstimate.recent(in:entries).archiveRate == recent.archiveRate)
        let playback = session.evidence
        for evidence: CaptureEvidence? in [nil, CaptureEvidence(windows:60,changingWithAudio:1),
                                          CaptureEvidence(windows:60,changingWithAudio:20,idle:30),
                                          CaptureEvidence(windows:60,changingWithAudio:5,idle:55)] {
            session.evidence = evidence
            precondition(measure()?.typicalPALBytesPerMinute == nil)
        }
        session.evidence = playback
        session.segments[0].endMS = 9_999
        precondition(measure()?.typicalPALBytesPerMinute == nil)
        session.segments[0].endMS = 15_000
        session.segments[0].verified = false
        precondition(measure()?.typicalPALBytesPerMinute == nil)
        session.segments[0].verified = true
        session.profile = .sourceTimed(.interlaced480)
        precondition(measure()?.typicalPALBytesPerMinute == nil)
        session.profile = CaptureProfile()
        session.segments[0].soundFrames = 0
        precondition(measure()?.typicalPALBytesPerMinute == nil)
        session.segments[0].soundFrames = 720_000
        session.closed = nil
        precondition(measure()?.typicalPALBytesPerMinute == nil)
        session.closed = Date()
        precondition(measure()?.typicalPALBytesPerMinute == 430_000_000)
        try FileManager.default.removeItem(at:files.master)
        precondition(measure()?.typicalPALBytesPerMinute == nil)
        try FileManager.default.createSymbolicLink(at:files.master,withDestinationURL:files.staging)
        precondition(measure()?.typicalPALBytesPerMinute == nil)
        print("PASS Plan uses recent verified PAL sizes. Skipped short, mostly idle, incomplete, sparse and other-format captures.")
    }

    static func storageAndPauseChecks() throws {
        try storageEstimates()
        let hour = StorageBudget(free:86_160_000_000)
        precondition(hour.seconds == 3600 && hour.requirement(seconds:3600) == hour.free)
        let busy = StorageBudget(free:hour.free,pendingRaw:2_000_000_000)
        precondition(busy.workspace == 3_300_000_000 && busy.seconds < hour.seconds)
        precondition(StorageBudget(free:.max,reserve:.max,pendingRaw:.max).seconds > 0)
        precondition(StorageBudget(free:.min,reserve:-1).threshold == 3_000_000_000)
        precondition(!StorageBudget(free:3_000_000_000).mayRecord)
        precondition(StorageText.size(2_000_000_000) == "2 GB")
        precondition(StorageText.perMinute(720_000_000) == "720 MB/min")
        precondition(StorageText.duration(5400) == "1 hr 30 min")
        print("PASS 60 min at 23.1 MB/s, reserve, encoder backlog, floor, duration and decimal size/min.")

        // Force a low reading while more data is being admitted. Prove the
        // stopping boundary cannot strand the in-flight block or partial part.
        let reports = Reports()
        let checking = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
        var budget = WriteOptions()
        budget.storageReserve = 5_000_000_000
        budget.segmentMS = 600
        var probes = 0
        budget.space = { _ in
            probes += 1
            if probes <= 2 { return 12_000_000_000 }
            if probes == 3 {
                checking.signal()
                precondition(release.wait(timeout:.now()+5) == .success)
            }
            return 5_870_000_000
        }
        let profile = CaptureProfile(captureDevice:"Studio Capture Test",usbID:"eeee:0038")
        let guarded = CaptureWriter(destination:output,profile:profile,options:budget,update:{ reports.add($0) })
        guarded.begin()
        precondition(reports.wait(.writing).storage?.reserve == budget.storageReserve)
        feed(guarded,start:0,count:32)
        precondition(checking.wait(timeout:.now()+5) == .success)
        feed(guarded,start:32,count:8)
        release.signal()
        let closed = reports.wait()
        precondition(closed.stoppedForSpace && closed.phase == .verified && closed.warning == nil)
        precondition(closed.video == 40 && closed.audio == 76_800 && closed.verifiedMS == 1600 && closed.stagingBytes == 0)
        precondition(closed.checkedBytes > 0 && closed.checkedBytesPerMinute == Int64(Double(closed.checkedBytes)*60_000/1600))
        precondition(!guarded.finish() && !guarded.recording)
        let folder = closed.folder!
        let capture = try ArchiveSession.read(folder)
        precondition(capture.finished && capture.failure == nil && capture.finishReason == StorageBudget.stopNote)
        precondition(capture.profile == profile)
        var lengths: Int64 = 0, indexes: Int64 = 0
        for part in capture.segments {
            let paths = SegmentPaths(folder,part)
            precondition(!FileManager.default.fileExists(atPath:paths.staging.path))
            for file in [paths.master,paths.journal,paths.index] {
                let bytes = Int64(try file.resourceValues(forKeys:[.fileSizeKey]).fileSize!)
                lengths += bytes
                if file != paths.master { indexes += bytes }
            }
        }
        precondition(lengths == closed.checkedBytes)
        precondition(closed.checkedAudioBytes == 76_800*4 && closed.checkedIndexBytes == indexes)
        let log = try String(contentsOf:folder.appendingPathComponent(CaptureLogInfo.filename),encoding:.utf8)
        precondition(log.contains("storageLimitReached") && log.contains("verifiedBytes") && log.contains("eeee:0038"))
        print("PASS automatic 5 GB reserve stop, late Finish ignored, 40 frames, 76,800 samples and 3 parts verified. Actual bytes and reported rate agree.")

        let lock = NSLock()
        var room: Int64 = 12_000_000_000
        var settings = WriteOptions()
        settings.space = { _ in
            let bytes = lock.withLock { room }
            guard bytes >= 0 else { throw ArchiveError("Recording drive unavailable.") }
            return bytes
        }
        settings.resumeOnPlayback = true
        settings.maximumMS = 2000
        let paused = CaptureWriter(destination:output,profile:profile,options:settings,update:{ reports.add($0) })
        paused.begin()
        precondition(reports.wait(.writing).phase == .writing)
        feed(paused,start:0,count:12)
        paused.pause()
        let pause = reports.wait(.paused)
        precondition(pause.receivedMS == 480 && !paused.recording)
        paused.resume(profile:profile,automatic:true)
        feed(paused,start:12,count:4)
        lock.withLock { room = 1_000_000_000 }
        paused.resume(profile:profile)
        // The encoder may finish a part and emit another paused report
        // before the next free-space probe. Wait for the reading, not a row.
        func waitForDisk(_ matches: (CaptureProgress) -> Bool) -> CaptureProgress {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline {
                let row = reports.wait(.paused)
                precondition(row.phase == .paused && !paused.recording)
                if matches(row) { return row }
            }
            fatalError("Timed out waiting for the paused recorder to recheck the disk.")
        }
        let refusal = waitForDisk { $0.storage?.mayRecord == false }
        precondition(refusal.warning != nil && refusal.blockedForSpace)
        lock.withLock { room = -1 }
        let offline = waitForDisk { $0.storage == nil }
        precondition(offline.blockedForSpace && offline.warning != nil)
        lock.withLock { room = 12_000_000_000 }
        let restored = waitForDisk { $0.storage?.mayRecord == true }
        precondition(!restored.blockedForSpace && restored.warning == nil)
        paused.resume(profile:profile)
        precondition(reports.wait(.writing).phase == .writing && paused.recording)
        feed(paused,start:137,count:13)
        paused.pause()
        precondition(reports.wait(.paused).receivedMS == 1000)
        paused.resume(profile:profile)
        precondition(reports.wait(.writing).phase == .writing)
        feed(paused,start:250,count:25)
        paused.finish()
        let result = reports.wait()
        let joined = try ArchiveSession.read(result.folder!)
        precondition(result.phase == .verified && joined.incomingMS == 2000 && joined.verifiedMS == 2000)
        precondition(result.video == 50 && result.audio == 96_000 && joined.manualJoinsMS == [480,1000])
        precondition(joined.events.isEmpty && joined.segments.allSatisfy { $0.events.isEmpty })
        let rows = try PacketInfo.checkedRows(SegmentPaths(result.folder!,joined.segments[1]).journal,part:joined.segments[1])
        precondition(rows.first?.sessionMS == 480 && rows.first?.host == 6_488_000_000)
        let journal = try String(contentsOf:result.folder!.appendingPathComponent(CaptureLogInfo.filename),encoding:.utf8)
        for key in ["manualPause","manualResume","lowDiskSpace","manualJoin","pausedHostNS"] { precondition(journal.contains(key)) }
        print("PASS manual Pause twice, no automatic resume, retry after low space, unchanged input timestamps, adjacent PAL/PCM joins, no false USB break.")
        try resumeLoss(profile)
    }

    // Hold the real resume path inside the storage probe. Disconnect twice
    // before releasing it. No samples may enter until a fresh request.
    private static func resumeLoss(_ profile: CaptureProfile) throws {
        for manual in [true,false] {
            let reports = Reports(), lock = NSLock()
            let entered = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
            var block = false
            var options = WriteOptions()
            options.resumeOnPlayback = true
            options.space = { _ in
                if lock.withLock({ let held = block; block = false; return held }) {
                    entered.signal()
                    precondition(release.wait(timeout:.now()+6) == .success)
                }
                return 12_000_000_000
            }
            let writer = CaptureWriter(destination:output,profile:profile,options:options,update:{ reports.add($0) })
            writer.begin()
            precondition(reports.wait(.writing).phase == .writing)
            feed(writer,start:0,count:5)
            writer.pause(manual:manual)
            let phase: CaptureProgress.Phase = manual ? .paused : .interrupted
            precondition(reports.wait(phase).phase == phase)
            lock.withLock { block = true }
            writer.resume(profile:profile,automatic:!manual)
            precondition(entered.wait(timeout:.now()+5) == .success)
            writer.resume(profile:profile,automatic:!manual)
            writer.suspend()
            writer.suspend()
            release.signal()
            precondition(reports.wait(phase).phase == phase && !writer.recording)
            feed(writer,start:5,count:4)
            writer.resume(profile:profile,automatic:!manual)
            precondition(reports.wait(.writing).phase == .writing && writer.recording)
            feed(writer,start:30,count:5)
            writer.finish()
            let last = reports.wait()
            let saved = try ArchiveSession.read(last.folder!)
            let log = try String(contentsOf:last.folder!.appendingPathComponent(CaptureLogInfo.filename),encoding:.utf8)
            precondition(saved.finished && last.video == 10 && last.audio == 19_200)
            precondition(log.contains("transportChanged") && log.components(separatedBy:"resumeRequested").count == 2)
            precondition(last.phase == (manual ? .verified : .review))
        }
        print("PASS loss during manual and automatic Resume, stale and queued requests cancelled, one fresh resume and ten frames each.")
    }
}
