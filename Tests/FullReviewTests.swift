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

    private static func record(_ root: URL, scan: LiveChapterScan) throws -> (URL,CaptureProgress) {
        let fields = (0..<5).map(field)
        let pcm = Data(repeating:0,count:384*4)
        let notices = Reports()
        // Feed faster than real time without triggering the recorder's
        // protection for an overloaded disk or a long verification queue.
        var options = WriteOptions()
        options.memoryLimit = 160*1024*1024
        options.segmentMS = 50_000
        let writer = CaptureWriter(destination:root,profile:CaptureProfile(),options:options,sceneScan:scan,
                                   update:{ notices.add($0) })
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
        precondition(done.video == 2_300 && done.audio == 4_416_000 && done.pendingMS == 0)
        return (folder,done)
    }

    private static func pressure(_ part: SegmentInfo, folder: URL, tools: MediaTools) {
        let priority = RecordingPriority()
        let worker = DispatchQueue(label:"test.busy.chapters")
        func offer(_ scan: LiveChapterScan, _ part: SegmentInfo) {
            scan.offer(part,afterPause:false,folder:folder,tools:tools,priority:priority)
        }

        let held = LiveChapterScan(worker:worker)
        priority.protect()
        offer(held,part)
        precondition(held.progress(priority).phase == .deferred)
        held.endInput()
        worker.sync {}
        precondition(held.progress(priority).throughMS == part.endMS)

        let unverified = LiveChapterScan(worker:worker)
        var pending = part
        pending.verified = false
        offer(unverified,pending)
        precondition(unverified.progress(priority).phase == .limited)
        let failed = LiveChapterScan(worker:worker)
        pending = part
        pending.masterSHA256 = String(repeating:"0",count:64)
        failed.endInput()
        offer(failed,pending)
        worker.sync {}
        precondition(failed.progress(priority).phase == .limited && failed.progress(priority).throughMS == 0)

        let busy = LiveChapterScan(worker:worker)
        worker.suspend()
        for _ in 0..<4 { offer(busy,part) }
        precondition(busy.progress(priority).phase != .limited)
        offer(busy,part)
        worker.resume()
        worker.sync {}
        precondition(busy.progress(priority).phase == .limited && busy.progress(priority).throughMS == 0)
        print("PASS the scene scan yields to capture, rejects unverified and changed parts, and stops when its queue fills.")
    }

    private static func stalled(_ root: URL, original: ArchiveSession, expected: [Int]) throws {
        // Withhold the worker until after the writer hands back the project.
        // A late result must never rewrite a recording that can now be edited.
        let worker = DispatchQueue(label:"test.held.chapters")
        worker.suspend()
        let (folder,done) = try {
            defer { worker.resume() }
            return try record(root,scan:LiveChapterScan(worker:worker))
        }()
        guard let session = done.completedSession, done.sceneScan?.phase == .limited,
              done.sceneScan?.throughMS == 0, session.finished, session.failure == nil else {
            throw ArchiveError("A stalled scene scan prevented the quick chapter check.")
        }
        let file = folder.deletingLastPathComponent().appendingPathComponent(RecordingFolder.projectName)
        let project = try RecordingProject.load(file)
        precondition(project.edits.chapters.map(\.atMS) == expected)
        worker.sync {}
        let after = try RecordingProject.load(file)
        precondition(after == project)
        precondition(session.segments.map(\.pictureSHA256) == original.segments.map(\.pictureSHA256))
        precondition(session.segments.map(\.soundSHA256) == original.segments.map(\.soundSHA256))
        print("PASS stalled scene scan. Finish saved the quick chapters and identical picture and sound. Late work left the project unchanged.")
    }

    static func run() throws {
        let start = Date()
        let root = URL(fileURLWithPath:".build",isDirectory:true).resolvingSymlinksInPath()
            .appendingPathComponent("ReviewTape-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let tools = try MediaTools.locate()
        let (folder,done) = try record(root,scan:LiveChapterScan())
        let session = try ArchiveSession.read(folder)
        precondition(session.finished && session.lengthMS == 92_000)
        precondition(session.failure == nil && session.events.allSatisfy { $0.code == "idleVideo" || $0.code == "unstableSync" })
        precondition(session.segments.allSatisfy { $0.verified && $0.damaged == 0 && $0.events.isEmpty })
        pressure(session.segments[0],folder:folder,tools:tools)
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
        print("Full scan took \(Int(-scanStart.timeIntervalSinceNow*1000)) ms. Capture \(automatic.map(\.atMS)) ms, Find Scenes \(starts) ms.")
        guard automatic.map(\.atMS) == starts, automatic.allSatisfy(\.isAutomatic),
              done.sceneScan?.phase == .complete, done.sceneScan?.chapters == 3,
              done.sceneScan?.throughMS == 92_000, let prints = done.sceneScan?.featurePrints, prints > 0 else {
            throw ArchiveError("Capture found \(automatic.map(\.atMS)) ms. Find Scenes found \(starts) ms. Scan \(String(describing:done.sceneScan)).")
        }
        precondition(scanned == project.edits)
        print("PASS \(prints) Vision feature prints. Automatic chapters match Find Scenes, including the first whole frame at 64 s.")
        precondition(project.edits.suggestions(report.runs,duration:session.lengthMS).count == 1)
        let store = CatalogStore(directory:root.appendingPathComponent("Test library",isDirectory:true))
        var catalog = CatalogStore.refresh(FamilyCatalog(),specific:[folder.deletingLastPathComponent()]).catalog
        guard let take = catalog.tapes.first?.takes.first, take.id == session.id,
              take.edits == project.edits, var named = automatic.first(where:{ $0.atMS == 64_000 }) else {
            throw ArchiveError("Archive didn’t pick up the detected chapters.")
        }
        var plan = take.edits
        named.title = "Kväll hemma"
        named.atMS = 64_040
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
        saved.addScenes(detailed.chapters,replacing:true)
        precondition(saved == plan && saved.dismissed == [42_000])
        saved.restoreScenes(origin:project.originMS)
        precondition(saved.chapters.count == 2 && saved.chapters[0].isAutomatic && saved.chapters[1] == plan.chapters[0])
        print("PASS Archive reopened the renamed and moved chapter. A rescan respected removal. Restore brought back the other chapter.")
        named = plan.chapters[0]
        named.atMS = 64_000
        try plan.approve(named)
        precondition(plan.chapters[0].title == "Kväll hemma")
        let request = MovieSelection(folder,session:session,cuts:plan.cuts,chapters:plan.chapters)
        let copy = try ReviewJob().export(selections:[request],options:ReviewOptions(destination:root))
        try ChapterExportTests.inspect(copy,tools:tools,starts:[0,45_000],names:["Chapter 1","Kväll hemma"],length:73_000)
        let log: ReviewLog = try LocalStore.load(copy.deletingPathExtension().appendingPathExtension("json"))
        precondition(log.validMap && log.frames == 3650 && log.chapters?[0].movieMS == 45_000)
        precondition(log.sourceMS(at:45_000) == 64_000 && log.movieMS(at:30_000) == nil)
        let after = try ArchiveSession.read(folder)
        precondition(after.segments.map(\.masterSHA256) == hashes && after.moments.count == 2)
        try stalled(root,original:session,expected:changes.map(\.atMS))
        // Use the writer's actual packet journals, marks, signal log and
        // live scan results. A fresh reader must see the same evidence and
        // suggest the same cuts when the only media file is the new MKV.
        let original = reopened.tapes[0].takes[0]
        let document = try LocalStore.hash(file)
        let storage = try Consolidation(clip:original)
        let entry = try storage.apply(to:reopened,store:store,job:ReviewJob())
        guard let one = entry.session, one.master?.chapters == original.project?.snapshot,
              one.segments.map(\.masterSHA256) == hashes,
              try LocalStore.jsonBytes(one.moments) == LocalStore.jsonBytes(session.moments),
              try LocalStore.hash(file) == document, try TapeActivity.read(folder:folder,session:one) == report else {
            throw ArchiveError("The consolidated take lost the original decisions or capture evidence.")
        }
        let again = try TapeScanner.chapters(folder:folder,session:one,check:{},progress:{ _ in })
        precondition(again.chapters.filter { !$0.possible }.map(\.atMS) == starts)
        precondition(again.thumbnails.map(\.rgb) == detailed.thumbnails.map(\.rgb))
        print("PASS one MKV from the capture writer. Same signal log, marks, project, chapter starts and sampled pictures.")
        print("PASS 92 s synthetic PAL, \(sampled) pictures sampled, return 42 s, quick estimate \(scene.atMS) ms, live and full scans at 64 s.")
        print("PASS FFprobe audio and video both 73 s, 3,650 pictures, Chapter 1 at 0 and Kväll hemma at 45 s, original references unchanged in \(Int(-start.timeIntervalSinceNow)) s.")
    }
}
