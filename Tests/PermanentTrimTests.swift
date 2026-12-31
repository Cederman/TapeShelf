// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation

// Each case gets its own generated project and shelf. No personal index,
// recording, USB client or system movie folder is used, even by the child.
@main enum PermanentTrimTests {
    private static let fm = FileManager.default
    private static let build = URL(fileURLWithPath:".build",isDirectory:true).resolvingSymlinksInPath()
    private static let fixture = "VHS Timeline rehearsal"

    private static func check(_ yes: Bool, _ why: String = "Unexpected result", line: Int = #line) throws {
        if !yes { throw ArchiveError("Permanent trim check \(line) · \(why)") }
    }
    private static func reject(_ message: String, _ operation: () throws -> Void) throws {
        do { try operation() }
        catch { try check(error.localizedDescription.localizedCaseInsensitiveContains(message),error.localizedDescription); return }
        throw ArchiveError("Expected refusal for \(message)")
    }

    private struct Trial {
        let directory: URL
        let store: CatalogStore
        var catalog: FamilyCatalog
        var clip: TakeLink { catalog.tapes[0].takes[0] }
        var plan: PermanentTrim { get throws { try PermanentTrim(clip:clip) } }
        init(_ template: URL, cuts: [Range<Int>], chapter: Int? = nil, notes: Bool = false, volume: URL? = nil) throws {
            directory = template.appendingPathComponent("Case-"+UUID().uuidString,isDirectory:true)
            try LocalStore.directory(directory)
            let media = volume?.appendingPathComponent(directory.lastPathComponent) ?? directory
            if volume != nil { try LocalStore.directory(media) }
            let root = media.appendingPathComponent(fixture)
            try fm.copyItem(at:template.appendingPathComponent(fixture),to:root)
            let source = root.appendingPathComponent("Capture")
            if volume != nil { withExtendedLifetime(try DiskLease(source)) {} }
            var session = try ArchiveSession.read(source)
            if notes {
                session.moments.append(ArchiveMark(atMS:60_000,name:"Captured"))
                session.manualJoinsMS = [20_000,30_000,43_000]
                try session.save(source)
            }
            store = CatalogStore(directory:directory.appendingPathComponent("Catalog"))
            var shelf = CatalogStore.refresh(FamilyCatalog(),specific:[source]).catalog
            shelf.tapes[0].label.name = "Tape A"
            shelf.selected = shelf.tapes[0].id
            shelf.focused = session.id
            try shelf.edit(session.id) {
                var edits = TapeEdits()
                for span in cuts {
                    edits.include(.init(cut:ReviewedCut(startMS:span.lowerBound,endMS:span.upperBound,reason:"Excluded")))
                }
                if let chapter { try edits.approve(ApprovedChapter(atMS:chapter,title:"Lakeside")) }
                if notes {
                    $0.project?.notes = "Local notes"
                    $0.moments.append(try SavedMoment(name:"On the porch",at:48_000,in:session,folder:source))
                    $0.trim = ClipRange(start:24_000,end:70_000)
                    edits.splits = [8_000,28_000,41_000,70_000]
                    edits.kept = [8_000,43_000]
                    edits.dismissed = [27_000,72_000]
                }
                $0.decisions = edits
            }
            catalog = try store.commit(shelf)
        }

        @discardableResult mutating func apply(expected: Int) throws -> ArchiveSession {
            let item = try plan, old = clip
            let receipt = try item.apply(to:catalog,store:store,job:ReviewJob())
            catalog = try store.load()
            let next = try ArchiveSession.read(clip.folder)
            try check(receipt.reduction > 0 && receipt.warning == nil && receipt.entry.state.canReview)
            try check(catalog.tapes.count == 1 && catalog.tapes[0].takes.count == 1 && catalog.tapes[0].label.name == "Tape A")
            try check(catalog.selected == catalog.tapes[0].id && catalog.focused == clip.id && catalog.positions(old.id) == nil)
            try check(clip.id == receipt.clip.id && clip.matches(next) && clip.path == old.path && clip.originalTape == old.originalTape)
            try check(clip.duration == expected && next.lengthMS == expected && clip.edits.cuts.isEmpty)
            try check(clip.edits.chapters.map(\.id) == old.edits.chapters.map(\.id))
            try check(clip.moments.map(\.id) == old.moments.map(\.id) && clip.project?.notes == old.project?.notes)
            try check(!store.hasPendingTrim)
            try check(try fm.contentsOfDirectory(atPath:clip.recordingFolder.path).allSatisfy { !$0.hasPrefix(".TapeShelf-") })
            return next
        }
    }

    // Hash the decoded picture and both PCM channels independently of the
    // shortening code. The editor fixture has no timing offsets or gaps.
    private static func decoded(_ folder: URL, omitting: [Range<Int>]) throws -> [String] {
        let session = try ArchiveSession.read(folder)
        let tools = try MediaTools.locate(), job = ReviewJob()
        var video = SHA256(), audio = SHA256()
        for part in session.segments {
            let files = SegmentPaths(folder,part)
            let rows = try PacketInfo.checkedRows(files.journal,part:part)
            try job.decodeRows(rows,part:part,paths:files,tools:tools) { row,data in
                guard !omitting.contains(where:{ $0.contains(row.sessionMS) }) else { return }
                if row.video { video.update(data:data) }
                else { audio.update(data:data) }
            }
        }
        return [LocalStore.digest(video),LocalStore.digest(audio)]
    }

    private static func middle(_ root: URL) throws {
        let cuts = [22_000..<41_000]
        var trial = try Trial(root,cuts:cuts,chapter:64_000,notes:true)
        let item = try trial.plan, clip = trial.clip
        let previous = clip.recordingFolder.appendingPathComponent("Exports")
        if !RecordingFolder.directory(previous) { try LocalStore.directory(previous) }
        let other = previous.appendingPathComponent("Before.mp4")
        let older = Data("Earlier export".utf8)
        try LocalStore.save(older,to:other)
        let untouched = try decoded(clip.folder,omitting:cuts)
        try check(item.mixedParts == 2 && item.wholeParts == 0 && !item.timeline.ending && !item.timeline.beginning)
        let next = try trial.apply(expected:73_000)
        try check(try Data(contentsOf:other) == older)
        try check(try decoded(clip.folder,omitting:[]) == untouched,"Some retained picture or PCM bytes changed")
        try check(next.segments[3].masterSHA256 == item.session.segments[3].masterSHA256)
        try check(next.segments[3].indexSHA256 != item.session.segments[3].indexSHA256)
        try check(next.manualJoinsMS == [20_000,24_000] && next.moments.first?.atMS == 41_000)
        try check(next.moments.first?.frame != nil && next.moments.first?.id == item.session.moments.first?.id)
        let saved = trial.clip
        try check(saved.trim == ClipRange(start:22_000,end:51_000) && saved.moments.first?.atMS == 29_000)
        try check(saved.edits.chapters.first?.atMS == 45_000 && saved.edits.chapters.first?.title == "Lakeside")
        try check(saved.edits.splits == [8_000,22_000,51_000] && saved.edits.kept == [8_000,24_000] && saved.edits.dismissed == [53_000])
        try check(next.captureLog?.retained == [0..<22_000,41_000..<92_000])
        let samples = try RecordingSignals.read(folder:saved.folder,session:next,check:{})
        try check(samples.first?.startMS == 22_000 && samples.last?.endMS == 73_000)
        let request = try MKVExport(clip:saved,session:next)
        try check(request.markers.map(\.startMS) == [0,45_000])
        let mkv = try ReviewJob().exportMKV(request)
        try MatroskaChapters.verify(mkv,markers:request.markers)
        let digest = try LocalStore.hash(mkv)
        trial.catalog = try trial.store.load()
        try trial.catalog.edit(saved.id) { $0.project?.edits.include(.init(cut:ReviewedCut(startMS:0,endMS:4_000,reason:"Top"))) }
        trial.catalog = try trial.store.commit(trial.catalog)
        let again = try trial.apply(expected:69_000)
        try check(again.captureLog?.retained == [4_000..<22_000,41_000..<92_000])
        try check(trial.clip.edits.chapters.first?.atMS == 41_000 && trial.clip.lastExport == nil)
        try check(try LocalStore.hash(mkv) == digest)
        print("PASS middle cut, every decoded field and stereo sample, verified full MKV, repeat trim, original exports, notes, chapters, marks and log.")
    }

    private static func edges(_ root: URL) throws {
        var tail = try Trial(root,cuts:[22_040..<41_000,41_000..<64_000,64_000..<92_000],chapter:14_000)
        let plan = try tail.plan
        try check(plan.timeline.ending && plan.timeline.cuts.count == 3 && plan.mixedParts == 1 && plan.wholeParts == 5)
        let after = try tail.apply(expected:22_040)
        try check(after.segments.count == 2 && tail.clip.edits.chapters.first?.atMS == 14_000)
        try check(after.segments.last?.videoFrames == 176 && after.segments.last?.soundFrames == 7_040*48)
        var head = try Trial(root,cuts:[0..<15_000],chapter:64_000)
        try check(try head.plan.timeline.beginning)
        try head.apply(expected:77_000)
        try check(head.clip.edits.chapters.first?.atMS == 49_000)
        var several = try Trial(root,cuts:[0..<4_000,8_000..<10_000,22_000..<41_000,75_000..<92_000],chapter:64_000)
        let shortened = try several.apply(expected:50_000)
        try check(several.clip.edits.chapters.first?.atMS == 39_000)
        try check(shortened.segments.map(\.startMS) == [0,9_000,16_000,20_000,35_000])
        var tiny = try Trial(root,cuts:[6_000..<6_040])
        try tiny.apply(expected:91_960)
        var frame = try Trial(root,cuts:[0..<8_000,8_040..<92_000])
        let last = try frame.apply(expected:40)
        try check(last.segments.first?.videoFrames == 1 && last.segments.first?.soundFrames == 1920)
        print("PASS three adjacent tail exclusions, head on a file boundary, separated head/middle/end cuts, one frame removed and one frame retained.")
    }

    private static func savings(_ root: URL) throws {
        let trial = try Trial(root,cuts:[15_000..<30_000,41_000..<45_000,75_000..<92_000])
        let clip = trial.clip, plan = try trial.plan
        let entry = CatalogStore.inspect(clip)
        guard let measured = entry.footprint, let estimate = measured.trimEstimate(for:plan.timeline.map) else {
            throw ArchiveError("Missing timeline estimate.")
        }
        func bytes(_ id: Int) throws -> Int64 {
            let files = SegmentPaths(clip.folder,plan.session.segments[id-1])
            return try [files.master,files.journal,files.index].reduce(Int64(0)) {
                $0 + Int64(try $1.resourceValues(forKeys:[.fileSizeKey]).fileSize!)
            }
        }
        let partial = try bytes(3)
        let expected = try bytes(2) + (partial - partial*11/15) + bytes(6) + bytes(7)
        try check(estimate.saving == expected && estimate.saving == plan.estimatedSaving)
        try check(estimate.whole == 3 && estimate.mixed == 1)
        let restored = try ReviewMap([],duration:clip.duration)
        try check(measured.trimEstimate(for:restored) == nil)
        let shorter = try ReviewMap([ReviewedCut(startMS:15_000,endMS:30_000,reason:"Excluded")],duration:clip.duration)
        let one = try bytes(2)
        try check(measured.trimEstimate(for:shorter)?.saving == one)
        try check(RecordingFootprint.total([measured,nil]).trimEstimate(for:shorter) == nil)
        print("PASS the timeline and review agree on whole parts and a partial cut. Restore updates the estimate and clearing all exclusions hides it.")
    }

    private static func guards(_ root: URL) throws {
        let blank = try Trial(root,cuts:[])
        try reject("Exclude") { _ = try blank.plan }
        let trial = try Trial(root,cuts:[15_000..<30_000],chapter:45_000)
        let plan = try trial.plan, clip = trial.clip, before = plan.inventory
        var doc = plan.original
        doc.moments.append(try SavedMoment(name:"Protected",at:16_000,in:plan.session,folder:clip.folder))
        try reject("moment") { _ = try PermanentTimeline(doc,session:plan.session) }
        doc = plan.original
        doc.trim = ClipRange(start:16_000,end:29_000)
        try reject("excerpt") { _ = try PermanentTimeline(doc,session:plan.session) }
        doc = plan.original
        doc.edits.chapters[0].atMS = 16_000
        try reject("chapter") { _ = try PermanentTimeline(doc,session:plan.session) }
        func run() throws { _ = try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob()) }
        let extra = clip.folder.appendingPathComponent("Unknown")
        try LocalStore.save(Data([23]),to:extra)
        try reject("extra files") { _ = try trial.plan }
        try reject("changed",run)
        try fm.removeItem(at:extra)
        let media = SegmentPaths(clip.folder,plan.session.segments[0]).master
        try fm.createSymbolicLink(at:extra,withDestinationURL:media)
        try reject("links") { _ = try trial.plan }
        try fm.removeItem(at:extra)
        try fm.linkItem(at:media,to:extra)
        try reject("links") { _ = try trial.plan }
        try fm.removeItem(at:extra)
        try withExtendedLifetime(DiskLease(clip.folder,inspecting:true)) { try reject("writer",run) }
        let job = ReviewJob()
        try reject("cancel") {
            _ = try plan.apply(to:trial.catalog,store:trial.store,job:job,status:{ if $0.part == 3 { job.cancel() } })
        }
        try check(try TrimInventory(root:clip.recordingFolder) == before)
        for step in [PermanentTrim.Step.prepared,.capture,.project] {
            try reject("deliberate") {
                _ = try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),checkpoint:{ current in
                    if current == step { throw ArchiveError("Deliberate interruption") }
                })
            }
            try check(try TrimInventory(root:clip.recordingFolder) == before)
            try check(try trial.store.load().positions(clip.id) != nil)
            try check(!trial.store.hasPendingTrim)
        }
        let changed = try Trial(root,cuts:[15_000..<30_000])
        let old = try changed.plan
        var next = changed.catalog
        try next.edit(changed.clip.id) { $0.project?.notes = "Concurrent update" }
        _ = try changed.store.commit(next)
        try reject("changed") { _ = try old.apply(to:changed.catalog,store:changed.store,job:ReviewJob()) }
        try check(try RecordingProject.load(changed.clip.document!).notes == "Concurrent update")
        let part = SegmentPaths(clip.folder,plan.session.segments[1])
        try LocalStore.save(Data("broken".utf8),to:part.master)
        let damaged = try trial.plan
        try reject("Part-00002") { _ = try damaged.apply(to:trial.catalog,store:trial.store,job:ReviewJob()) }
        try check(try TrimInventory(root:clip.recordingFolder) == damaged.inventory)
        print("PASS protected chapter, bookmark and excerpt, unknown files, links, competing writer, cancel, rollback, stale project and corrupt excluded file.")
    }

    // Both clips have the same title, original media and a saved exclusion.
    // Put the target second so even a mistaken use of the first clip fails.
    private static func onlyOpenClip(_ root: URL) throws {
        let trial = try Trial(root,cuts:[15_000..<30_000],chapter:45_000)
        let target = trial.clip
        let sibling = trial.directory.appendingPathComponent("VHS Another pass")
        try fm.copyItem(at:target.recordingFolder,to:sibling)
        let capture = sibling.appendingPathComponent("Capture")
        var session = try ArchiveSession.read(capture)
        session.id = UUID()
        try session.save(capture)
        var other = try RecordingProject(session)
        other.notes = "Do not shorten this pass"
        other.edits.include(.init(cut:ReviewedCut(startMS:60_000,endMS:92_000,reason:"Excluded")))
        try other.edits.approve(ApprovedChapter(atMS:24_000,title:"Second pass"))
        try LocalStore.save(other.bytes(),to:sibling.appendingPathComponent(RecordingFolder.projectName))
        var shelf = CatalogStore.refresh(trial.catalog,specific:[capture]).catalog
        shelf.reorder(target.id,by:1)
        shelf = try trial.store.commit(shelf)
        try check(shelf.tapes.count == 1 && shelf.tapes[0].takes.map(\.id) == [session.id,target.id])
        let before = try TrimInventory(root:sibling)
        let receipt = try trial.plan.apply(to:shelf,store:trial.store,job:ReviewJob())
        let loaded = try trial.store.load()
        try check(loaded.tapes.count == 1 && loaded.tapes[0].takes.map(\.id) == [session.id,receipt.clip.id])
        try check(loaded.focused == receipt.clip.id && receipt.clip.duration == 77_000)
        try check(loaded.tapes[0].takes[0] == shelf.tapes[0].takes[0])
        try check(loaded.tapes[0].takes[0].project == other)
        try check(try TrimInventory(root:sibling) == before)
        print("PASS only the open clip changed. A second clip with the same title kept its edits, chapter, notes and original files.")
    }

    private static func interrupt(_ args: [String]) throws {
        guard [5,6].contains(args.count), let run = UUID(uuidString:args[2]), let test = UUID(uuidString:args[3]) else { throw ArchiveError("Invalid trial") }
        let sandbox = build.appendingPathComponent("Trim-"+run.uuidString).appendingPathComponent("Case-"+test.uuidString)
        let db = CatalogStore(directory:sandbox.appendingPathComponent("Catalog"))
        let shelf = try db.load(), take = shelf.tapes[0].takes[0]
        var media = sandbox
        if args.count == 6 {
            let volume = URL(fileURLWithPath:args[5],isDirectory:true)
            try check(volume.lastPathComponent == "Trim-"+run.uuidString)
            media = volume.appendingPathComponent(sandbox.lastPathComponent)
        }
        try check(take.recordingFolder.path == media.appendingPathComponent(fixture).path && take.title == "Timeline rehearsal")
        let plan = try PermanentTrim(clip:take)
        _ = try plan.apply(to:shelf,store:db,job:ReviewJob(),status:{ status in
            if args[4] == "staging" && status.part == 5 { _exit(23) }
        },checkpoint:{ at in
            if String(describing:at) == args[4] { _exit(23) }
        })
        throw ArchiveError("Interruption missed")
    }

    private static func crash(_ root: URL, volume: URL? = nil) throws {
        for step in ["staging","prepared","parked","capture","project","catalog","cleanup"] {
            let trial = try Trial(root,cuts:[15_000..<30_000],chapter:45_000,volume:volume)
            let plan = try trial.plan, before = plan.inventory
            if step == "parked" && !plan.source.copiesFiles { continue }
            let original = try LocalStore.hash(trial.clip.document!)
            let child = Process()
            child.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
            child.arguments = ["--interrupt",String(root.lastPathComponent.dropFirst(5)),
                               String(trial.directory.lastPathComponent.dropFirst(5)),step == "cleanup" ? "catalog" : step]
            if let volume { child.arguments?.append(volume.path) }
            try child.run()
            child.waitUntilExit()
            try check(child.terminationStatus == 23 && trial.store.hasPendingTrim)
            if step == "cleanup" {
                // Simulate a restart after retiring one file from the old copy.
                let folders = try fm.contentsOfDirectory(at:trial.clip.recordingFolder,includingPropertiesForKeys:nil)
                    .filter { $0.lastPathComponent.hasPrefix(".TapeShelf-") }
                try check(folders.count == 1)
                let name = plan.source.copiesFiles ? CopyTrim.parked : "Capture"
                try check(try TrimInventory(root:folders[0],keeping:before.document,captureName:name) == before)
                try fm.removeItem(at:folders[0].appendingPathComponent(name+"/Part-00001.csv"))
            }
            if step == "parked" {
                // Recovery must not adopt a foreign directory in the empty slot.
                let surprise = trial.clip.folder.appendingPathComponent("Unrelated")
                try LocalStore.directory(trial.clip.folder)
                try LocalStore.stage(Data([1,2,3]),at:surprise)
                try reject("changed") { try trial.store.resumeTrim() }
                try check(trial.store.hasPendingTrim)
                try check(try Data(contentsOf:surprise) == Data([1,2,3]))
                try fm.removeItem(at:surprise)
                try check(rmdir(trial.clip.folder.path) == 0)
            }
            if step == "catalog" && plan.source.copiesFiles {
                try checkDamagedCopy(trial,plan:plan)
            }
            var stale = try trial.store.load()
            let pending = try trial.store.pendingClip(in:stale)
            try stale.edit(pending.id) { $0.path = trial.directory.appendingPathComponent("Moved/Capture").path }
            try reject("refresh") { _ = try trial.store.commit(stale) }
            var other = try trial.store.load()
            other.tapes[0].label.name = "Unrelated shelf change"
            _ = try trial.store.commit(other)
            try trial.store.resumeTrim()
            try trial.store.resumeTrim()
            let committed = step == "catalog" || step == "cleanup"
            let saved = try trial.store.load().tapes[0].takes[0]
            try check(try trial.store.load().tapes[0].label.name == "Unrelated shelf change")
            try check(saved.duration == (committed ? 77_000 : 92_000))
            try check(saved.edits.chapters.first?.atMS == (committed ? 30_000 : 45_000))
            try check(saved.edits.cuts.isEmpty == committed)
            try check(try saved.matches(ArchiveSession.read(saved.folder)))
            let snapshot = try TrimInventory(root:saved.recordingFolder)
            try check((snapshot.withDocument(before.document) == before) != committed)
            if !committed {
                try check(try LocalStore.hash(saved.document!) == original)
                if !plan.source.copiesFiles { try check(snapshot == before) }
            }
            try check(try fm.contentsOfDirectory(atPath:saved.recordingFolder.path).allSatisfy { !$0.hasPrefix(".TapeShelf-") })
            try check(!trial.store.hasPendingTrim)
        }
        print("PASS abrupt process exit while staging, after verification, during replacement and after updating the catalog. Resumed partial cleanup.")
    }

    // Even when the catalog selects the new version, do not release the
    // originals if its payload has changed without a change in size or mtime.
    private static func checkDamagedCopy(_ trial: Trial, plan: PermanentTrim) throws {
        let journal: TrimTransaction = try LocalStore.load(trial.store.pendingTrim)
        let stage = TrimTransaction.folder(trial.clip.recordingFolder,token:journal.token)
        let previous = stage.appendingPathComponent(CopyTrim.parked+"/Part-00001.mkv")
        let installed = trial.clip.folder.appendingPathComponent("Part-00001.mkv")
        let byte = try Data(contentsOf:installed)[0]
        var saved = stat()
        try check(lstat(installed.path,&saved) == 0 && chmod(installed.path,0o600) == 0)
        func overwrite(_ value: UInt8) throws {
            let file = try FileHandle(forWritingTo:installed)
            try file.write(contentsOf:Data([value]))
            try check(futimens(file.fileDescriptor,[saved.st_atimespec,saved.st_mtimespec]) == 0)
            try file.close()
        }
        try overwrite(byte ^ 1)
        try reject("Part-00001") { try trial.store.resumeTrim() }
        try check(trial.store.hasPendingTrim)
        try check(try LocalStore.hash(previous) == plan.session.segments[0].masterSHA256)
        try overwrite(byte)
        print("PASS changed copy with its timestamp restored blocked cleanup and kept the original.")
    }

    // Transport stamps are integer ms. Place the picture 4 ms before
    // its tick and a stereo packet across each edit, with the PCM clock
    // 16 samples ahead of the rounded stamp. Use unequal channel values.
    private static func offsetPAL(_ root: URL, volume: URL? = nil) throws {
        let template = root.appendingPathComponent("Offset")
        try LocalStore.directory(template)
        let capture = try RecordingFolder.create(at:template.appendingPathComponent(fixture))
        var tools = try MediaTools.locate()
        tools.ffv1Coder = .range
        var session = ArchiveSession(profile:CaptureProfile())
        session.projectLayout = 1
        session.ffv1Coder = .range
        let writer = try SegmentWriter(folder:capture,id:1,start:0)
        var samples = Data()
        let frames = 3_000*48+64
        for i in 0..<frames {
            var value = (UInt32(i) | UInt32(truncatingIfNeeded:i*37)<<16).littleEndian
            withUnsafeBytes(of:&value) { samples.append(contentsOf:$0) }
        }
        var frame = 0, start = 0
        while start < frames {
            let ms = start/48
            if frame < 75 && ms >= frame*40-4 {
                let at = max(0,frame*40-4)
                let card = IncomingBlock(video:true,hostNS:UInt64(at+40)*1_000_000,
                    payload:Data(repeating:UInt8(frame),count:PALTransport.videoSize),intact:true)
                try writer.write(TimestampedBlock(source:card,ms:at))
                frame += 1
            }
            let end = start+(start == 0 ? 64 : 384)
            let sound = IncomingBlock(video:false,hostNS:UInt64(ms+8)*1_000_000,
                payload:samples.subdata(in:start*4..<end*4),intact:true)
            try writer.write(TimestampedBlock(source:sound,ms:ms))
            start = end
        }
        let part = try tools.finalize(writer.finish(),folder:capture)
        try fm.removeItem(at:SegmentPaths(capture,part).staging)
        session.segments = [part]
        session.state = "Verified"
        session.closed = Date()
        session.incomingMS = 3_001
        try session.finishRecording(in:capture)
        try check(session.lengthMS == 3_001)
        for cut in [1_000..<3_001,0..<1_000,1_000..<2_000] {
            var item = try Trial(template,cuts:[cut],volume:volume)
            let result = try item.apply(expected:3_001-cut.count)
            let sealed = result.segments[0]
            var expected = samples
            let endByte = cut.upperBound == session.lengthMS ? samples.count : cut.upperBound*192
            expected.removeSubrange(cut.lowerBound*192..<endByte)
            let paths = SegmentPaths(item.clip.folder,sealed)
            let rows = try PacketInfo.checkedRows(paths.journal,part:sealed)
            var pcm = Data(), pictures = [Int]()
            try ReviewJob().decodeRows(rows,part:sealed,paths:paths,tools:tools) { row,data in
                if row.video { pictures.append(Int(data.first!)) }
                else { pcm.append(data) }
            }
            try check(pcm == expected,"Stereo data differs at \(cut), got \(pcm.count/4) frames, expected \(expected.count/4)")
            try check(pictures == (0..<75).filter { !cut.contains($0*40) })
            if cut.upperBound == 3_001 {
                try check(rows.last(where: { !$0.video })?.length == 320*4 && rows.last(where:\.video)?.sessionMS == 956)
            }
            if cut.upperBound == 2_000 && volume == nil {
                let request = try MKVExport(clip:item.clip,session:result)
                try ReviewJob().exportMKV(request)
            }
        }
        print("PASS off-grid range-coded PAL, partial final tick, leading, interior and trailing stereo packet slicing.")
    }

    // The local shelf stays on the Mac. Only a fresh copy of the generated
    // recording goes on the selected drive, just as in a real capture.
    private static func volumeTrim(_ root: URL, on volume: URL) throws {
        let cuts = [22_000..<41_000]
        var trial = try Trial(root,cuts:cuts,chapter:64_000,notes:true,volume:volume)
        let movie = trial.clip.exports.appendingPathComponent("Before.mp4")
        try fm.createDirectory(at:trial.clip.exports,withIntermediateDirectories:true)
        let older = Data("Earlier export".utf8)
        try LocalStore.save(older,to:movie)
        let original = try decoded(root.appendingPathComponent(fixture+"/Capture"),omitting:cuts)
        let plan = try trial.plan
        if plan.source.copiesFiles {
            let clone = plan.source.footprint.trimEstimate(for:plan.timeline.map)!
            try check(plan.workspace > clone.workspace)
            try reject("enough room") { _ = try PermanentTrim(clip:trial.clip,space:{ _ in plan.workspace }) }
            try reject("APFS") { _ = try RecordingOriginal(clip:trial.clip) }
            let job = ReviewJob()
            try reject("cancel") {
                _ = try plan.apply(to:trial.catalog,store:trial.store,job:job,status:{ if $0.part == 3 { job.cancel() } })
            }
            try check(!trial.store.hasPendingTrim)
            try check(try TrimInventory(root:trial.clip.recordingFolder) == plan.inventory)
        }
        let result = try trial.apply(expected:73_000)
        try check(try decoded(trial.clip.folder,omitting:[]) == original,"Retained picture or PCM differs")
        try check(try Data(contentsOf:movie) == older)
        try check(result.segments[3].masterSHA256 == plan.session.segments[3].masterSHA256)
        try check(result.captureLog?.retained == [0..<22_000,41_000..<92_000])
        try check(trial.clip.edits.chapters.first?.atMS == 45_000 && trial.clip.moments.first?.atMS == 29_000)
        print("PASS drive trim, decoded picture and stereo samples, chapters, bookmarks, notes, exports and log.")

        // Two separate exclusions leave a short stretch over a file boundary.
        // Keep the chapter there, and the final seconds after the second cut.
        let pair = [36_000..<43_960,47_000..<83_960]
        var short = try Trial(root,cuts:pair,chapter:44_000,volume:volume)
        let kept = try decoded(short.clip.folder,omitting:pair)
        let shortened = try short.apply(expected:47_080)
        try check(try decoded(short.clip.folder,omitting:[]) == kept,"Two cuts changed retained picture or PCM")
        try check(shortened.captureLog?.retained == [0..<36_000,43_960..<47_000,83_960..<92_000])
        try check(short.clip.edits.chapters.first?.atMS == 36_040)
        print("PASS two exclusions kept the short section, its chapter and the tail with matching picture and stereo samples.")
    }

    static func main() throws {
        if CommandLine.arguments.contains("--interrupt") { try interrupt(CommandLine.arguments); return }
        let root = build.appendingPathComponent("Trim-"+UUID().uuidString,isDirectory:true)
        if CommandLine.arguments.contains("--timing") {
            try LocalStore.directory(root)
            defer { try? fm.removeItem(at:root) }
            try offsetPAL(root)
            return
        }
        try EditorFixture.generate(in:root,withLog:true)
        defer { try? fm.removeItem(at:root) }
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--trim-volume" {
            let target = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true).resolvingSymlinksInPath()
            let volume = target.appendingPathComponent(root.lastPathComponent,isDirectory:true)
            try LocalStore.directory(volume)
            defer { try? fm.removeItem(at:volume) }
            do {
                try volumeTrim(root,on:volume)
                try offsetPAL(root,volume:volume)
                try crash(root,volume:volume)
            } catch { fputs("FAIL \(error.localizedDescription)\n",stderr); throw error }
            return
        }
        do {
            try offsetPAL(root)
            try savings(root)
            try guards(root)
            try onlyOpenClip(root)
            try crash(root)
            try edges(root)
            try middle(root)
        } catch { print(error); throw error }
    }
}
