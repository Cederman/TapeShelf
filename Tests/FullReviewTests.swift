// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A bounded end-to-end transfer exercise for the UI example. All packets
// are synthetic, PCM is digital silence, log observations are a separate
// fixture, and temporary masters are deleted when the run finishes.
enum FullReviewTests {
    private static func field(_ shot: Int) -> Data {
        var bytes = Data(repeating:128,count:PALTransport.videoSize)
        bytes.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to:UInt8.self)
            for i in stride(from:0,to:p.count,by:4) {
                let x = (i/2)%720, y = (i/2)/720
                let t: (UInt8,UInt8,UInt8)
                switch shot {
                case 0: t = y < 360 ? (128,185,180) : (128,78,174)
                case 1: t = (212,35,111)
                case 2: t = y < 270 ? (156,158,82) : (171,93,85)
                case 3: t = x < 340 ? (85,75,156) : (93,157,185)
                default: t = (128,18,128)
                }
                p[i] = t.0; p[i+1] = t.1; p[i+2] = t.2; p[i+3] = t.1
            }
        }
        return bytes
    }

    static func run() throws {
        let start = Date()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewTape-"+UUID().uuidString)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let tools = try MediaTools.locate()
        let fields = (0..<5).map(field)
        let pcm = Data(repeating:0,count:384*4)
        let notices = Reports()
        // Feed faster than real time without triggering the recorder's
        // protection for an overloaded disk or a long verification queue.
        var options = WriteOptions()
        options.memoryLimit = 160*1024*1024
        options.segmentMS = 50_000
        let writer = CaptureWriter(destination:root,profile:CaptureProfile(),options:options,update:{ notices.add($0) })
        writer.begin()
        var progress = notices.wait(.writing)
        guard let folder = progress.folder else { throw ArchiveError(progress.warning ?? "Missing recording folder") }
        func stamp(_ ms: Int) -> UInt64 { UInt64(ms+1000)*1_000_000 }
        for ms in stride(from:0,to:92_000,by:8) {
            pcm.withUnsafeBytes { bytes in
                writer.receive(video:false,time:stamp(ms+8),bytes:bytes.baseAddress!,length:bytes.count,intact:true)
            }
            if ms%40 == 32 {
                let t = ms-32
                let i = t < 21_000 ? 0 : t < 42_000 ? 1 : t < 64_000 ? 2 : t < 80_000 ? 3 : 4
                fields[i].withUnsafeBytes { bytes in
                    writer.receive(video:true,time:stamp(ms+8),bytes:bytes.baseAddress!,length:bytes.count,intact:true)
                }
                if t == 14_160 || t == 48_800 { writer.mark(host:stamp(ms+8)) }
            }
            if (ms+8)%1000 == 0 {
                var reading = TapeActivityTests.reading(idle:(21_000..<42_000).contains(ms))
                reading.endHostNS = String(stamp(ms+8))
                if ms >= 80_000 {
                    reading.lumaP01 = 15
                    reading.lumaP99 = 21
                    reading.leftRMSDBFS = -67
                    reading.leftPeakDBFS = -52
                    reading.meanLumaChange = 1
                }
                writer.observeInput(reading)
                while progress.receivedMS < ms-500 {
                    progress = notices.wait(.writing)
                    guard !progress.done else { throw ArchiveError(progress.warning ?? "Recording stopped early") }
                }
            }
        }
        writer.finish()
        let done = notices.wait()
        // The simulated blue interval is deliberately flagged for review.
        guard done.phase == .review else { throw ArchiveError(done.warning ?? done.phase.rawValue) }
        let session = try ArchiveSession.read(folder)
        precondition(session.finished && session.lengthMS == 92_000)
        precondition(session.failure == nil && session.events.allSatisfy { $0.code == "idleVideo" || $0.code == "unstableSync" })
        precondition(session.segments.allSatisfy { $0.verified && $0.damaged == 0 && $0.events.isEmpty })
        let hashes = session.segments.map(\.masterSHA256)
        let report = try TapeActivity.read(folder:folder,session:session)
        let file = folder.deletingLastPathComponent().appendingPathComponent(RecordingFolder.projectName)
        let project = try RecordingProject.load(file)
        let automatic = project.edits.chapters
        let scanStart = Date()
        var detector = TapeScenes.Detector(), sampled = 0
        let thumbnails = try TapeScanner.scan(folder:folder,session:session,check:{},receive:{
            detector.observe($0)
            sampled += 1
        },progress:{_ in})
        let changes = detector.results(activity:report)
        precondition(sampled == 92 && thumbnails.count == 16 && changes.contains { $0.atMS == 42_000 && $0.kind == .resume })
        guard let scene = changes.first(where:{ $0.kind == .scene && abs($0.atMS-64_000) <= 1000 }) else {
            throw ArchiveError("Missing visual scene change near 64 seconds. Found \(changes.map(\.atMS)).")
        }
        let detailed = try TapeScanner.chapters(folder:folder,session:session,check:{},progress:{ _ in })
        let starts = detailed.chapters.filter { !$0.possible }.map(\.atMS)
        guard starts == [42_000,64_000] else {
            throw ArchiveError("Expected the two exact chapter frames. Found \(detailed.chapters.map(\.atMS)), confirmed \(starts).")
        }
        var scanned = project.edits
        scanned.addScenes(detailed.chapters,replacing:true)
        precondition(scanned.chapterList(origin:0).map(\.atMS) == [0,42_000,64_000])
        precondition(scanned.cuts.isEmpty && scanned.suggestions(report.runs,duration:session.lengthMS).map(\.cut) ==
                     project.edits.suggestions(report.runs,duration:session.lengthMS).map(\.cut))
        print("Full scan took \(Int(-scanStart.timeIntervalSinceNow*1000)) ms. Capture \(automatic.map(\.atMS)) ms, refined \(starts) ms.")
        guard automatic.map(\.atMS) == changes.map(\.atMS), automatic.allSatisfy(\.isAutomatic) else {
            throw ArchiveError("Capture found \(automatic.map(\.atMS)) ms. Find Scenes found \(changes.map(\.atMS)) ms.")
        }
        precondition(project.edits.suggestions(report.runs,duration:session.lengthMS).count == 1)
        let store = CatalogStore(directory:root.appendingPathComponent("Test library",isDirectory:true))
        var catalog = CatalogStore.refresh(FamilyCatalog(),specific:[folder.deletingLastPathComponent()]).catalog
        guard let take = catalog.tapes.first?.takes.first, take.id == session.id,
              take.edits == project.edits, var named = automatic.first(where:{ $0.atMS == scene.atMS }) else {
            throw ArchiveError("Archive didn’t pick up the detected chapters.")
        }
        var plan = take.edits
        named.title = "Kväll hemma"
        named.atMS = 64_000
        try plan.approve(named)
        plan.removeAutomaticChapters()
        plan.removals = plan.suggestions(report.runs,duration:session.lengthMS)
        precondition(plan.cuts.count == 1 && plan.cuts[0].startMS == 22_000 && plan.cuts[0].endMS == 41_000)
        try plan.checked(duration:session.lengthMS,marks:session.moments.map(\.atMS))
        try catalog.edit(session.id) { $0.decisions = plan }
        _ = try store.commit(catalog)
        let reopened = try store.load()
        var saved = reopened.tapes[0].takes[0].edits
        precondition(saved == plan && saved.chapters.count == 1 && !saved.chapters[0].isAutomatic)
        saved.addScenes(changes)
        precondition(saved == plan && saved.dismissed == [42_000])
        saved.restoreScenes(origin:project.originMS)
        precondition(saved.chapters.count == 2 && saved.chapters[0].isAutomatic && saved.chapters[1] == plan.chapters[0])
        print("PASS Archive reopened the renamed and moved chapter. A rescan respected removal. Restore brought back the other chapter.")
        let request = MovieSelection(folder,session:session,cuts:plan.cuts,chapters:plan.chapters)
        let copy = try ReviewJob().export(selections:[request],options:ReviewOptions(destination:root))
        try ChapterExportTests.inspect(copy,tools:tools,starts:[0,45_000],names:["Chapter 1","Kväll hemma"],length:73_000)
        let log: ReviewLog = try LocalStore.load(copy.deletingPathExtension().appendingPathExtension("json"))
        precondition(log.validMap && log.frames == 3650 && log.chapters?[0].movieMS == 45_000)
        precondition(log.sourceMS(at:45_000) == 64_000 && log.movieMS(at:30_000) == nil)
        let after = try ArchiveSession.read(folder)
        precondition(after.segments.map(\.masterSHA256) == hashes && after.moments.count == 2)
        print("PASS 92 s synthetic PAL, \(sampled) pictures sampled, return 42 s, scene \(scene.atMS) ms, adjusted to 64 s.")
        print("PASS FFprobe audio and video both 73 s, 3,650 pictures, Chapter 1 at 0 and Kväll hemma at 45 s, original references unchanged in \(Int(-start.timeIntervalSinceNow)) s.")
    }
}
