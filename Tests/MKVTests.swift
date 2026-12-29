// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum MKVTests {
    static let names = ["Åsa #1; O=K \\[CHAPTER]","海辺 🏖️","Kväll i Malmö"]
    static let chapters = zip([2_040,5_016,6_520],names).map { ApprovedChapter(atMS:$0.0,title:$0.1) }

    // Sound starts the second part while the preceding picture is still
    // on screen. Both tracks stop for about a second before part three.
    static func fixture(_ folder: URL, audioOnly: Bool = false) throws -> ArchiveSession {
        let tools = try MediaTools.locate()
        var session = ArchiveSession(profile:CaptureProfile())
        session.title = "Private title"
        session.moments = [ArchiveMark(atMS:320,name:"Private moment")]
        for (i,start) in [0,2_016,5_016].enumerated() {
            let writer = try SegmentWriter(folder:folder,id:i+1,start:start)
            let pcm = Data(repeating:UInt8(2+i),count:384*4)
            for ms in stride(from:0,to:i == 0 ? 2_016 : 2_000,by:8) {
                for video in [false,true] {
                    if video && ((audioOnly && i == 1) || ms%40 != (i == 1 ? 24 : 0)) { continue }
                    let data = video ? RecorderTests.image((start+ms)/40) : pcm
                    let block = IncomingBlock(video:video,hostNS:UInt64(start+ms)*1_000_000,payload:data,intact:true)
                    try writer.write(TimestampedBlock(source:block,ms:start+ms))
                }
            }
            session.segments.append(try tools.finalize(writer.finish(),folder:folder))
            try FileManager.default.removeItem(at:SegmentPaths(folder,session.segments[i]).staging)
        }
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = 7_016
        try session.save(folder)
        return session
    }

    private static func reject(_ message: String, _ action: () throws -> Void) {
        do { try action(); preconditionFailure("Accepted an invalid MKV export") }
        catch { precondition(error.localizedDescription.localizedCaseInsensitiveContains(message),error.localizedDescription) }
    }

    static func interrupt(_ folder: URL) throws {
        let request = try MKVExport(folder:folder,session:ArchiveSession.read(folder),chapters:[],
                                    destination:folder.deletingLastPathComponent().appendingPathComponent("Recording.mkv"))
        try ReviewJob().exportMKV(request,replacing:request.existing(),beforePublish:{ _exit(23) })
    }

    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("Åsa's film #1 "+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? fm.removeItem(at:root) }
        let folder = root.appendingPathComponent("Capture",isDirectory:true)
        try LocalStore.directory(folder)
        let session = try fixture(folder)
        let movie = root.appendingPathComponent("Recording.mkv")
        // FFmpeg can repeat or backtrack while interleaving streams.
        let testProgress = ReviewJob(), pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf:Data("out_time_us=N/A\nout_time_us=5043000\nout_time_us=3120000\n".utf8))
        try pipe.fileHandleForWriting.close()
        testProgress.readProgress(pipe.fileHandleForReading,stage:.copy,total:7_016,detail:"Picture & sound")
        let measured = testProgress.progress
        precondition(measured.pass == 2 && measured.done == 5043 && measured.lossless)
        precondition(measured.fill(1) == 1 && measured.fill(2) == 5043.0/7016 && measured.fill(3) == 0)
        let tools = try MediaTools.locate()
        print(try tools.text(tools.ffmpeg,["-version"]).split(separator:"\n").first!)
        func plan(_ markers: [ApprovedChapter]) throws -> MKVExport {
            try MKVExport(folder:folder,session:session,chapters:markers,destination:movie)
        }
        var original = chapters
        let export = try plan(original.reversed())
        var large = MKVExport.Space(chapters:2)
        for _ in 0..<100 { try large.add(500_000_000,name:"Test master") }
        precondition(large.movie == 50_000_000_000 && large.required == 50_532_809_600)
        reject("original") { try large.add(Int64.max,name:"Test overflow") }
        let measuredSpace = try export.space(for:session.segments,replacing:nil)
        let sizes = try session.segments.map { try SegmentPaths(folder,$0).master.resourceValues(forKeys:[.fileSizeKey]).fileSize! }
        precondition(measuredSpace.movie == Int64(sizes.reduce(0,+)))
        reject("space") { try ReviewJob().exportMKV(export,space:{ _ in measuredSpace.required }) }
        precondition(!fm.fileExists(atPath:movie.path))
        original[0].title = "Changed after export began"
        precondition(export.markers.map(\.startMS) == [0,2_040,5_016,6_520] && export.markers.map(\.title) == ["Chapter 1"]+names)
        let explicit = try plan([ApprovedChapter(atMS:0,title:"Start")])
        precondition(explicit.markers.count == 1)
        let shifted = try MKVMarker.snapshot([ApprovedChapter(atMS:2_040,title:"Recovered")],origin:2_016,end:7_016)
        precondition(shifted.map(\.startMS) == [0,24])
        reject("share") { _ = try plan(chapters+[ApprovedChapter(atMS:2040,title:"Another")]) }
        reject("inside") { _ = try plan([ApprovedChapter(atMS:7016,title:"End")]) }
        reject("gap") { try ReviewJob().exportMKV(plan([ApprovedChapter(atMS:4600,title:"Gap")])) }
        try ReviewJob().exportMKV(export)
        try MatroskaChapters.verify(movie,markers:export.markers)
        reject("structure") { try MatroskaChapters.verify(movie,markers:[]) }
        let text = try tools.text(tools.probe,["-v","error","-show_chapters","-show_format","-show_streams",movie.path])
        precondition(!text.contains("Private") && !text.contains(session.id.uuidString))
        precondition(names.allSatisfy(text.contains) && text.contains("start=5016000000") && text.contains("duration=7.016000"))
        for i in 1...4 {
            let name = String(format:"chapter-%05d.png",i)
            precondition(text.contains("TAG:THUMBNAIL="+name) && text.contains("TAG:filename="+name))
        }
        precondition(text.components(separatedBy:"DISPOSITION:attached_pic=1").count == 5)
        // No complete frame starts in the first 24 ms after this
        // sound-only boundary. An adjacent chapter must not lend its image.
        let adjacent = try MKVExport(folder:folder,session:session,chapters:[
            ApprovedChapter(atMS:2_016,title:"Sound"), ApprovedChapter(atMS:2_040,title:"Picture")
        ],destination:root.appendingPathComponent("Adjacent.mkv"))
        try ReviewJob().exportMKV(adjacent)
        let probe = try tools.text(tools.probe,["-v","error","-show_chapters",adjacent.destination.path])
        precondition(probe.contains("chapter-00001.png") && !probe.contains("chapter-00002.png") && probe.contains("chapter-00003.png"))
        let digest = try LocalStore.hash(movie)
        let prior = try export.existing()!
        let replaceSpace = try export.space(for:session.segments,replacing:prior)
        precondition(measuredSpace == replaceSpace)
        let plain = try plan([])
        reject("Replace") { try ReviewJob().exportMKV(plain) }
        reject("space") { try ReviewJob().exportMKV(plain,replacing:prior,space:{ _ in 100 }) }
        let cancelled = ReviewJob()
        reject("cancel") {
            try cancelled.exportMKV(plain,replacing:prior,status:{ label in if label.contains("Checking the MKV") { cancelled.cancel() } })
        }
        reject("space") {
            try ReviewJob().exportMKV(plain,replacing:prior,beforePublish:{ throw ArchiveError("No space left on device.") })
        }
        let files = try fm.contentsOfDirectory(atPath:root.path)
        precondition(!files.contains { $0.hasPrefix(".MKV-") })
        let child = Process()
        child.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
        child.arguments = ["--interrupt-mkv",folder.path]
        try child.run()
        child.waitUntilExit()
        let after = try LocalStore.hash(movie)
        precondition(child.terminationStatus == 23 && digest == after)
        try ReviewJob().exportMKV(plain,replacing:prior)
        try MatroskaChapters.verify(movie,markers:[],pictures:[])
        reject("Replace") { try ReviewJob().exportMKV(export,replacing:prior) }
        let incompatible = root.appendingPathComponent("Other")
        try LocalStore.directory(incompatible)
        let bad = try fixture(incompatible,audioOnly:true)
        let mismatched = try MKVExport(folder:incompatible,session:bad,chapters:[],destination:movie)
        let current = try mismatched.existing()
        reject("Part-00002") { try ReviewJob().exportMKV(mismatched,replacing:current) }
        let retained = try mismatched.existing()
        precondition(current == retained)
        for part in session.segments {
            let file = SegmentPaths(folder,part)
            let hash = try LocalStore.hash(file.master)
            precondition(hash == part.masterSHA256)
        }
        print("PASS 3 parts, 151 FFV1 frames, 288,768 stereo samples, overlapping part edges and a source gap.")
        print("PASS native MKV chapters at 0, 2040, 5016 and 6520 ms, UTF-8 punctuation, no private tags and no empty Chapters element.")
        print("PASS four chapter tags point to four verified 160 × 120 PNG attachments. No thumbnails on a movie without chapters.")
        print("PASS existing MKV survived cancellation, low space, interruption and an incompatible second part.")
    }
}
