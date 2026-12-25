// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

extension RecorderTests {
    // Exit only a disposable copy of this test program. It has no USB code.
    static func abruptRecording(in parent: URL) throws {
        let notices = Reports()
        let w = CaptureWriter(destination:parent,profile:CaptureProfile()) { notices.add($0) }
        w.begin()
        let live = notices.wait(.writing)
        guard live.phase == .writing else { throw ArchiveError("Missing test recorder.") }
        for i in 0..<76 {
            feed(w,start:i,count:1)
            if i % 25 == 24 { w.control("testCheckpoint") }
            usleep(40_000)
        }
        w.mark(host:2_000_000_000)
        while notices.wait(.writing).moments == 0 { }
        _exit(18)
    }

    static func restartChecks(_ tools: MediaTools) throws {
        let root = output.appendingPathComponent("interrupted-writer",isDirectory:true)
        try LocalStore.directory(root)
        let run = Process()
        run.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
        run.arguments = ["--fixture-writer-exit",root.path]
        try run.run()
        run.waitUntilExit()
        precondition(run.terminationStatus == 18)
        let sessions = try ArchiveRecovery.sessions(in:root)
        precondition(sessions.count == 1)
        let (source, old) = sessions[0]
        precondition(!old.finished && old.activePart == 1 && old.captureLog?.sha256 == nil)
        let location = source.appendingPathComponent(CaptureLogInfo.filename)
        // Simulate the final log write being torn during power loss.
        let tail = try FileHandle(forWritingTo:location)
        try tail.seekToEnd()
        try tail.write(contentsOf:Data("{\"kind\":".utf8))
        try tail.close()
        let prior = try LocalStore.hash(location)
        let new = try ArchiveRecovery.recover(source,to:root,tools:tools)
        let kept = try ArchiveSession.read(new)
        let copied = try LocalStore.hash(new.appendingPathComponent(CaptureLogInfo.filename))
        let original = try LocalStore.hash(location)
        precondition(kept.finished && kept.hasIssues && kept.segments.count == 1)
        precondition(kept.captureLog?.sourceSessionID == old.id && kept.captureLog?.issue != nil && kept.captureLog?.sha256 == nil)
        precondition(prior == original && prior == copied)
        let part = kept.segments[0]
        precondition((67...76).contains(part.videoFrames) && (125_000...145_920).contains(part.soundFrames))
        print("PASS abrupt recording writer exit after 76 frames and 145920 PCM frames. Verified \(part.videoFrames) frames, \(part.soundFrames) PCM frames in a new folder. Torn log preserved unsealed, source unchanged.")

        // A helper exit must leave independent, recoverable incoming data.
        let scratch = root.appendingPathComponent("helper-failure",isDirectory:true)
        try LocalStore.directory(scratch)
        let helper = MediaTools(folder:scratch)
        try FileManager.default.createSymbolicLink(at:helper.ffmpeg,withDestinationURL:URL(fileURLWithPath:"/usr/bin/false"))
        let staged = try SegmentWriter(folder:scratch,id:1,start:0)
        for i in 0..<5 {
            let frame = IncomingBlock(video:true,hostNS:UInt64((i+1)*40_000_000),payload:image(i),intact:true)
            try staged.write(TimestampedBlock(source:frame,ms:i*40))
        }
        let sourcePart = try staged.finish()
        var session = ArchiveSession(profile:CaptureProfile())
        session.segments = [sourcePart]
        try session.save(scratch)
        let spool = SegmentPaths(scratch,sourcePart).staging
        let before = try LocalStore.hash(spool)
        do {
            _ = try helper.finalize(sourcePart,folder:scratch)
            fatalError("False helper reported success.")
        } catch { precondition(error.localizedDescription.contains("Encoding stopped. Incoming data was kept.")) }
        let rescue = try ArchiveRecovery.recover(scratch,to:root,tools:tools)
        let rescued = try ArchiveSession.read(rescue)
        let after = try LocalStore.hash(spool)
        precondition(rescued.finished && rescued.segments[0].videoFrames == 5 && before == after)
        precondition(rescued.captureLog == nil)
        print("PASS failed encoder retained the spool. Recovered all 5 frames without inventing log history for an older session.")

        // Damage a disposable sidecar only. Media verification must remain independent.
        let notices = Reports()
        let w = CaptureWriter(destination:root,profile:CaptureProfile()) { notices.add($0) }
        w.begin()
        let open = notices.wait(.writing)
        let log = open.folder!.appendingPathComponent(CaptureLogInfo.filename)
        let handle = try FileHandle(forWritingTo:log)
        try handle.write(contentsOf:Data([0x21]))
        try handle.close()
        feed(w,start:0,count:12)
        w.finish()
        let done = notices.wait()
        let damaged = try ArchiveSession.read(done.folder!)
        precondition(done.phase == .review && done.logWarning != nil && done.checked == 1)
        precondition(damaged.captureLog?.issue != nil && damaged.captureLog?.sha256 == nil)
        precondition(damaged.finished && damaged.segments[0].videoFrames == 12 && damaged.segments[0].soundFrames == 23040)
        print("PASS altered signal log flagged independently. All 12 video and 23040 PCM frames still verified.")
    }
}
