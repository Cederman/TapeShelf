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
        precondition(rescued.captureLog == nil && rescued.ffv1Coder == nil)
        print("PASS failed encoder retained the spool. Recovered all 5 frames without inventing log history for an older session.")

        try compressionRecovery(under:root,tools:tools)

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

    private static func compressionRecovery(under root: URL, tools: MediaTools) throws {
        let notices = Reports()
        let options = WriteOptions(ffv1Coder:.range,segmentMS:1000,preserveStaging:true)
        let writer = CaptureWriter(destination:root,profile:CaptureProfile(),options:options) { notices.add($0) }
        writer.begin()
        precondition(notices.wait(.writing).phase == .writing)
        feed(writer,start:0,count:50)
        writer.finish()
        let done = notices.wait()
        precondition(done.phase == .verified && done.video == 50 && done.audio == 96_000)
        let folder = done.folder!
        let session = try ArchiveSession.read(folder)
        precondition(session.ffv1Coder == .range && session.segments.count == 2)

        // Encode identical packets with the default. Both streams must
        // decode to the same samples, with different FFV1 headers.
        let first = session.segments[0], paths = SegmentPaths(folder,first)
        let standard = root.appendingPathComponent("Standard.mkv")
        try tools.encode(first,paths:paths,temp:standard)
        try tools.verify(first,movie:standard,journal:paths.journal)
        func header(_ file: URL) throws -> String {
            try tools.text(tools.probe,["-v","error","-select_streams","v:0","-show_data_hash","sha256",
                "-show_entries","stream=extradata_hash","-of","csv=p=0",file.path])
        }
        let compact = try header(paths.master), normal = try header(standard)
        precondition(!normal.isEmpty && !compact.isEmpty && compact != normal)

        // Recreate one part from its spool and copy the other unchanged.
        // The MKV export rejects a change of header between parts.
        let last = SegmentPaths(folder,session.segments[1])
        try FileManager.default.removeItem(at:last.master)
        let copy = try ArchiveRecovery.recover(folder,to:root,tools:tools)
        let recovered = try ArchiveSession.read(copy)
        precondition(recovered.finished && recovered.ffv1Coder == .range && recovered.segments.count == 2)
        precondition(recovered.segments.map(\.pictureSHA256) == session.segments.map(\.pictureSHA256))
        precondition(recovered.segments.map(\.soundSHA256) == session.segments.map(\.soundSHA256))
        let request = try MKVExport(folder:copy,session:recovered,chapters:[],destination:root.appendingPathComponent("Compact.mkv"))
        try ReviewJob().exportMKV(request)
        print("PASS both FFV1 settings preserve every sample. Recovered parts share a header and export to a single MKV.")
    }
}
