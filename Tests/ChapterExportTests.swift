// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Synthetic PAL fields with silent packet padding. No capture hardware,
// user recordings or externally supplied media are involved.
enum ChapterExportTests {
    private static let cuts = [(120,240),(440,600),(960,1080)].map {
        ReviewedCut(startMS: $0.0, endMS: $0.1, reason: "Test")
    }
    private static let range = ClipRange(start: 43, end: 1_422)
    private static let approvals = [
        ApprovedChapter(atMS: 80, title: "  O\u{308}verva\u{30A}ning   2.0  ", suggestedMS: 40),
        ApprovedChapter(atMS: 240, title: "Åsa #1; O=K \\[CHAPTER]"),
        ApprovedChapter(atMS: 600, title: "海辺 🏖️", suggestedMS: 480),
        ApprovedChapter(atMS: 1_080, title: "Ute & hemma"),
        ApprovedChapter(atMS: 1_360, title: "Köket")
    ]
    private static let titles = ["Övervåning 2.0","Åsa #1; O=K \\[CHAPTER]","海辺 🏖️","Ute & hemma","Köket"]
    private static let targets = [40,80,280,640,920]

    private static func reject(_ action: () throws -> Void) {
        do { try action(); fatalError("Invalid chapter was accepted") }
        catch is ArchiveError { }
        catch { fatalError("Unexpected chapter error \(error)") }
    }

    private static func validation() throws {
        func map(_ records: [ApprovedChapter]) throws -> [MovieChapter] {
            try MovieChapter.mapped(records, duration: 1_432, range: range, cuts: cuts)
        }
        let mapped = try map(approvals.reversed())
        precondition(mapped.map(\.movieMS) == targets && mapped.map(\.source.title) == titles)
        precondition(mapped.map(\.source.id) == approvals.map(\.id))
        precondition(mapped.map(\.source.suggestedMS) == approvals.map(\.suggestedMS))
        for value in [Int.min,-1,0,40,81,120,160,440,1_000,1_422,1_432,1_440,Int.max] {
            reject { _ = try map([ApprovedChapter(atMS:value,title:"Bad time")]) }
        }
        for title in ["","  ","\u{200B}","\u{2066}Hidden","A\u{0000}B","A\n[CHAPTER]\nSTART=0",
                      "A\u{2028}B","A\rB","A\\ ","A\\\\",String(repeating:"å",count:128)] {
            reject { _ = try map([ApprovedChapter(atMS:80,title:title)]) }
        }
        var copy = approvals[0]
        copy.atMS = 280
        copy.suggestedMS = nil
        reject { _ = try map(approvals+[copy]) }
        reject { _ = try map(approvals+[ApprovedChapter(atMS:240,title:"Second title")]) }
        for value in [40,41,1_432,Int.max] {
            reject { _ = try map(approvals+[ApprovedChapter(atMS:280,title:"New",suggestedMS:value)]) }
        }
        let many = (0..<256).map { ApprovedChapter(atMS: $0*40, title: "Part \($0)") }
        reject { _ = try MovieChapter.mapped(many, duration: 20_000) }
        reject { _ = try MovieChapter.mapped(Array(many.dropFirst()), duration: 20_000) }
        let maxTrack = try MovieChapter.mapped(Array(many.dropLast()), duration: 20_000)
        precondition(maxTrack.count == 255)
        let rest = try MovieChapter.mapped([ApprovedChapter(atMS:240,title:"First")],duration:1_432,
            cuts:[ReviewedCut(startMS:0,endMS:240,reason:"Head"),ReviewedCut(startMS:320,endMS:1_432,reason:"Tail")])
        precondition(rest.first?.movieMS == 0)
    }

    private static func fixture(_ folder: URL, tools: MediaTools) throws -> ArchiveSession {
        var session = ArchiveSession(profile: CaptureProfile())
        let writer = try SegmentWriter(folder: folder, id: 1, start: 0)
        let quiet = Data(repeating: 0, count: 384*4)
        var field = Data(repeating: 128, count: PALTransport.videoSize)
        // The last tick is partial. Two missing pictures must stay on the
        // clock even though chapters start and end on either side of them.
        for ms in stride(from: 0, to: 1_432, by: 8) {
            for video in [false,true] {
                if video {
                    guard ms%40 == 0, ms+40 <= 1_432, ms != 720 && ms != 760 else { continue }
                    field.withUnsafeMutableBytes { raw in
                        let bytes = raw.bindMemory(to: UInt8.self)
                        for i in stride(from: 1, to: bytes.count, by: 2) { bytes[i] = UInt8(30+ms/10) }
                    }
                }
                let block = IncomingBlock(video: video, hostNS: UInt64(ms+(video ? 40 : 8))*1_000_000,
                                          payload: video ? field : quiet, intact: true)
                try writer.write(TimestampedBlock(source: block, ms: ms))
            }
        }
        session.segments.append(try tools.finalize(writer.finish(), folder: folder))
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = 1_432
        try session.save(folder)
        precondition(session.finished && session.lengthMS == 1_432)
        return session
    }

    // Inspect the MP4 independently of the sidecar. Verify both streams
    // start at zero and every chapter has a real video random access point.
    static func inspect(_ url: URL, tools: MediaTools, starts: [Int], names: [String], length: Int) throws {
        let arguments = ["-v","error","-protocol_whitelist","file","-of","json"]
        let json = try tools.text(tools.probe, arguments+["-show_entries",
            "stream=codec_type,start_time,duration:chapter=start_time,end_time:chapter_tags=title",url.path])
        let content = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String:Any]
        let streams = content["streams"] as! [[String:Any]]
        for kind in ["video","audio"] {
            let matching = streams.filter { ($0["codec_type"] as? String) == kind }
            precondition(matching.count == 1)
            let first = Double(matching[0]["start_time"] as! String)!
            let duration = Double(matching[0]["duration"] as! String)!
            precondition(first == 0 && abs(duration-Double(length)/1_000) < 0.001)
        }
        let chapters = content["chapters"] as? [[String:Any]] ?? []
        precondition(chapters.count == starts.count)
        for (i,chapter) in chapters.enumerated() {
            let tags = chapter["tags"] as! [String:String]
            precondition(tags["title"] == names[i])
            let start = Double(chapter["start_time"] as! String)!
            let end = Double(chapter["end_time"] as! String)!
            precondition(start == Double(starts[i])/1_000)
            precondition(end == Double(i+1 < starts.count ? starts[i+1] : length)/1_000)
        }
        if starts.isEmpty { return }
        let keys = try tools.text(tools.probe,arguments+["-select_streams","v:0","-skip_frame","nokey",
            "-show_entries","frame=best_effort_timestamp_time",url.path])
        let keyList = try JSONSerialization.jsonObject(with: Data(keys.utf8)) as! [String:Any]
        let frames = keyList["frames"] as! [[String:Any]]
        let points = frames.map { Int((Double($0["best_effort_timestamp_time"] as! String)!*1_000).rounded()) }
        precondition(Set(starts).isSubset(of: Set(points)), "Missing keyframes for \(starts) in \(points)")
    }

    static func run() throws {
        try validation()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ChapterExport-"+UUID().uuidString)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Fixture")
        try LocalStore.directory(folder)
        let tools = try MediaTools.locate()
        let session = try fixture(folder,tools:tools)
        let options = ReviewOptions(destination:root)
        let selection = MovieSelection(folder,session:session,range:range,cuts:cuts,chapters:approvals)
        let plain = MovieSelection(folder,session:session)
        reject { _ = try ReviewJob().export(selections:[plain,selection],options:options) }
        reject { _ = try ReviewJob().export(selections:[selection],options:ReviewOptions(gaps:.remove,destination:root)) }
        var invalid = selection
        invalid.chapters.append(ApprovedChapter(atMS:200,title:"Excluded"))
        reject { _ = try ReviewJob().export(selections:[invalid],options:options) }
        let before = try FileManager.default.contentsOfDirectory(atPath:root.path)
        precondition(before == ["Fixture"])

        let movie = try ReviewJob().export(selections:[selection],options:options)
        try inspect(movie,tools:tools,starts:[0]+targets,names:["Chapter 1"]+titles,length:1_000)
        let log: ReviewLog = try LocalStore.load(movie.deletingPathExtension().appendingPathExtension("json"))
        precondition(log.validMap && log.openingChapterTitle == "Chapter 1" && log.chapters?.map(\.movieMS) == targets)
        precondition(log.chapters?.map(\.source.id) == approvals.map(\.id))
        precondition(log.chapters?.map(\.source.suggestedMS) == approvals.map(\.suggestedMS))
        precondition(log.blackFrames >= 4 && CatalogStore.playbackLog(movie,for:session) == nil)
        for chapter in log.chapters! {
            precondition(log.sourceMS(at:chapter.movieMS) == chapter.source.atMS)
            precondition(log.movieMS(at:chapter.source.atMS) == chapter.movieMS)
        }
        var damaged = log
        damaged.chapters?[0].movieMS += 40
        precondition(!damaged.validMap)
        damaged = log
        damaged.chapters?[0].source.title = "Broken\nTitle"
        precondition(!damaged.validMap)
        damaged = log
        damaged.openingChapterTitle = nil
        precondition(!damaged.validMap)

        let uncut = MovieSelection(folder,session:session,chapters:[
            ApprovedChapter(atMS:0,title:"Start"), ApprovedChapter(atMS:1_400,title:"Slut")])
        let full = try ReviewJob().export(selections:[uncut],options:options)
        try inspect(full,tools:tools,starts:[0,1_400],names:["Start","Slut"],length:1_440)
        let viewing = CatalogStore.playbackLog(full,for:session)
        precondition(viewing?.chapters?.count == 2 && viewing?.openingChapterTitle == nil)
        let original = try ReviewJob().export(selections:[plain],options:options)
        try inspect(original,tools:tools,starts:[],names:[],length:1_440)
        let legacy = CatalogStore.playbackLog(original,for:session)
        precondition(legacy?.validMap == true && legacy?.chapters == nil && legacy?.openingChapterTitle == nil)
        let files = try FileManager.default.contentsOfDirectory(atPath:root.path)
        precondition(files.count == 7 && !files.contains { $0.hasPrefix(".") })
        print("PASS MP4 chapter seeking, Unicode, source remapping, gap timing, whole-copy validation and legacy exports.")
    }
}
