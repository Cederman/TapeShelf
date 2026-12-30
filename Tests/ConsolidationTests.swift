// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation

// Each child can open only the disposable project made by its parent.
@main enum ConsolidationTests {
    static let build = URL(fileURLWithPath:".build",isDirectory:true).resolvingSymlinksInPath()
    static let fm = FileManager.default
    static let name = "Consolidation rehearsal"

    static func check(_ ok: Bool, _ why: String = "Unexpected result", line: Int = #line) throws {
        if !ok { throw ArchiveError("Consolidation check \(line) · \(why)") }
    }
    static func reject(_ text: String = "", _ work: () throws -> Void) throws {
        do { try work() }
        catch {
            try check(text.isEmpty || error.localizedDescription.localizedCaseInsensitiveContains(text),error.localizedDescription)
            return
        }
        throw ArchiveError("Unexpectedly accepted \(text)")
    }

    static func fixture(_ root: URL, origin: Int = 0) throws {
        let folder = try RecordingFolder.create(at:root.appendingPathComponent(name))
        let tools = try MediaTools.locate()
        var session = ArchiveSession(projectLayout:1,profile:CaptureProfile())
        session.title = name
        session.moments = [ArchiveMark(atMS:320+origin,name:"Captured")]
        // Audio in part two starts before the last field of part one
        // ends. A one-second gap then precedes the final part.
        for (i,offset) in [0,2_016,5_016].enumerated() {
            let start = origin+offset
            let writer = try SegmentWriter(folder:folder,id:i+1,start:start)
            for ms in stride(from:0,to:i == 0 ? 2_016 : 2_000,by:8) {
                for video in [false,true] {
                    if video && ms%40 != (i == 1 ? 24 : 0) { continue }
                    var data = Data(repeating:UInt8(118+i*12),count:video ? PALTransport.videoSize : 384*4)
                    data[1] = UInt8(truncatingIfNeeded:(start+ms)/8)
                    let block = IncomingBlock(video:video,hostNS:UInt64(start+ms)*1_000_000,payload:data,intact:true)
                    try writer.write(TimestampedBlock(source:block,ms:start+ms))
                }
            }
            let part = try tools.finalize(writer.finish(),folder:folder)
            session.segments.append(part)
            try fm.removeItem(at:SegmentPaths(folder,part).staging)
        }
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = 7_016+origin
        try session.finishRecording(in:folder)
    }

    struct Trial {
        let directory: URL
        let store: CatalogStore
        var catalog: FamilyCatalog
        var clip: TakeLink { catalog.tapes[0].takes[0] }
        var plan: Consolidation { get throws { try Consolidation(clip:clip) } }
        var session: ArchiveSession { get throws { try ArchiveSession.read(clip.folder) } }

        init(_ template: URL, chapters: Bool = true, long: Bool = false) throws {
            directory = template.appendingPathComponent("Case-"+UUID().uuidString,isDirectory:true)
            try LocalStore.directory(directory)
            let root = directory.appendingPathComponent(name,isDirectory:true)
            try fm.copyItem(at:template.appendingPathComponent(long ? "VHS Timeline rehearsal" : name),to:root)
            let source = root.appendingPathComponent("Capture")
            let session = try ArchiveSession.read(source)
            store = CatalogStore(directory:directory.appendingPathComponent("Catalog"))
            var shelf = CatalogStore.refresh(FamilyCatalog(),specific:[source]).catalog
            try check(shelf.tapes.count == 1)
            shelf.selected = shelf.tapes[0].id
            shelf.focused = session.id
            shelf.tapes[0].label.name = "A label"
            let origin = session.segments[0].startMS
            try shelf.edit(session.id) {
                var edits = TapeEdits()
                edits.include(.init(cut:ReviewedCut(startMS:origin+800,endMS:origin+1_240,reason:"Excluded")))
                if chapters {
                    try edits.approve(ApprovedChapter(atMS:origin+2_040,title:"Lakeside å"),origin:origin)
                }
                $0.decisions = edits
                $0.trim = ClipRange(start:origin+280,end:origin+6_400)
                $0.project?.notes = "Local notes"
                $0.moments.append(try SavedMoment(name:"On the porch",at:origin+3_040,in:session,folder:source))
            }
            catalog = try store.commit(shelf)
        }

        mutating func export() throws {
            try ReviewJob().exportMKV(MKVExport(clip:clip,session:session))
            catalog = try store.load()
        }

        func assertSingle() throws {
            guard let master = try session.master else { throw ArchiveError("Expected consolidated recording") }
            let files = fm.enumerator(atPath:clip.recordingFolder.path)!.allObjects.compactMap { $0 as? String }
            try check(files.filter { $0.hasSuffix(".mkv") } == ["Capture/Recording.mkv"])
            try check(!files.contains { $0.contains(".TapeShelf-") || $0.contains(".MKV-") })
            try check(!store.hasPendingTrim)
            let entry = CatalogStore.inspect(clip)
            try check(entry.state.canReview && entry.footprint?.complete == true)
            let inventory = try TrimInventory(root:clip.recordingFolder)
            let sum = inventory.files.filter { ![".capture-lock",".DS_Store"].contains($0.key) }.values.reduce(Int64(0)) { $0+$1.size }
            try check(entry.footprint?.bytes == sum)
            try master.verify(in:clip.folder)
            for part in try session.segments {
                let paths = SegmentPaths(clip.folder,part)
                let input = try MasterInput(paths.master,part:part,check:{})
                let audio = try input.secondTrack()
                try check(try LocalStore.hash(input.source,check:{}) == part.masterSHA256)
                try check(try LocalStore.hash(audio,check:{}) == part.masterSHA256)
                try input.confirm()
            }
        }

        func playback() throws -> String {
            let reader = try MasterReader(folder:clip.folder,session:session,check:{})
            var hash = SHA256(), count = 0
            let sections = [1_960..<2_160,4_960..<5_160,6_880..<7_016,0..<80,720..<800,1_240..<1_320]
            try reader.fields(sections,sound:true,joins:[800],check:{}) { field in
                hash.update(data:field.pixels)
                hash.update(data:field.sound)
                count += 1
            }
            try check(count > 30)
            return LocalStore.digest(hash)
        }
    }

    static func roundTrip(_ root: URL) throws {
        var trial = try Trial(root)
        let plan = try trial.plan, clip = trial.clip, before = try trial.session
        let doc = try Data(contentsOf:clip.document!), shelf = trial.catalog
        let fields = try trial.playback()
        let after = try plan.apply(to:shelf,store:trial.store,job:ReviewJob())
        try trial.assertSingle()
        try check(try trial.playback() == fields)
        try check(after.session?.mediaKey == before.mediaKey && after.session?.master?.chapters == plan.request.markers)
        try check(try Data(contentsOf:clip.document!) == doc)
        try check(try trial.store.load() == shelf)
        try reject("already") { _ = try trial.plan }
        var empty = FamilyCatalog()
        let opened = try CatalogStore.openProject(clip.document!,in:&empty)
        try check(opened.location == .archive && opened.take.project == clip.project && opened.entry.state.canReview)
        try check(try CatalogStore.relink(clip,at:clip.folder).matches(before))
        print("PASS one MKV, all original hashes, full-duration gap, two independent tracks, cold open, exact project and re-link.")
        let openedSession = try trial.session
        try trial.catalog.edit(clip.id) {
            var edits = $0.edits
            try edits.approve(ApprovedChapter(atMS:5_120,title:"After the gap"))
            edits.removals.removeAll()
            edits.include(.init(cut:ReviewedCut(startMS:800,endMS:1_400,reason:"New cut")))
            $0.decisions = edits
            $0.project?.notes = "Changed after consolidation"
            $0.moments.append(try SavedMoment(name:"New bookmark",at:5_200,in:openedSession,folder:clip.folder))
        }
        trial.catalog = try trial.store.commit(trial.catalog)
        let renamed = try trial.plan
        try check(renamed.updating)
        try renamed.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        try trial.assertSingle()
        try check(try trial.playback() == fields)
        let current = try trial.session
        try check(current.master?.chapters == trial.clip.project?.snapshot && current.master?.chapters.count == 3)
        let selection = MovieSelection(clip.folder,session:current,cuts:trial.clip.edits.cuts,chapters:trial.clip.edits.chapters)
        let size = try MovieSize.estimate(selection,session:current,options:ReviewOptions(),job:ReviewJob())
        try check(size > 0)
        let mp4 = try ReviewJob().makeMP4(selections:[selection],options:ReviewOptions(),status:{ _ in })
        try check(mp4.chapters == 3 && mp4.durationMS == 6_440 && mp4.cuts == 1 && RecordingFolder.regular(mp4.file))
        let tiles = try TapeScanner.scan(folder:clip.folder,session:current,check:{},receive:{ _ in },progress:{ _ in })
        try check(!tiles.isEmpty)
        let copy = trial.directory.appendingPathComponent("Copy")
        try fm.copyItem(at:clip.recordingFolder,to:copy)
        var existing = trial.catalog
        let alternate = try CatalogStore.openProject(copy.appendingPathComponent(RecordingFolder.projectName),in:&existing)
        try check(alternate.location == .copy && alternate.take.project == trial.clip.project)
        try trial.export()
        try check(try trial.session.master == current.master)
        try check(RecordingFolder.regular(clip.mkv) && clip.mkv != plan.movie)
        try current.master?.verify(in:clip.folder)
        print("PASS new exclusions, notes, bookmarks, searchable chapters, update MKV, playing seeks, scan, MP4 and independent full export.")
    }

    static func adoption(_ root: URL) throws {
        var trial = try Trial(root)
        try trial.export()
        let original = try LocalStore.hash(trial.clip.mkv)
        let plan = try trial.plan
        try check(plan.adopting != nil && !plan.updating)
        let doc = try Data(contentsOf:trial.clip.document!)
        try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        try trial.assertSingle()
        try check(try LocalStore.hash(plan.movie) == original)
        try check(try Data(contentsOf:trial.clip.document!) == doc)
        try trial.catalog.edit(trial.clip.id) { $0.project?.edits.chapters.removeAll() }
        trial.catalog = try trial.store.commit(trial.catalog)
        let refresh = try trial.plan
        try check(refresh.updating && refresh.request.markers.isEmpty && refresh.adopting == nil)
        let separate = Data("Another movie".utf8)
        try separate.write(to:trial.clip.mkv)
        let link = trial.directory.appendingPathComponent("Separate.mkv")
        try fm.linkItem(at:trial.clip.mkv,to:link)
        try trial.plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        try check(try Data(contentsOf:trial.clip.mkv) == separate)
        try fm.removeItem(at:trial.clip.mkv)
        try check(try Data(contentsOf:link) == separate)
        try trial.assertSingle()
        try MatroskaChapters.verify(plan.movie,markers:[],pictures:[])
        let old = try trial.session
        try check(old.master?.chapters == [])
        let item = try PermanentTrim(clip:trial.clip)
        let receipt = try item.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        try check(receipt.entry.state.canReview && receipt.clip.duration == old.lengthMS-440)
        trial.catalog = try trial.store.load()
        try check(try trial.session.segments.allSatisfy { $0.slice == nil })
        try trial.plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        try trial.assertSingle()
        try check(trial.clip.duration == 6_576 && trial.clip.edits.cuts.isEmpty)
        print("PASS verified reuse of an existing MKV, clearing all embedded chapters and a separate permanent cut followed by consolidation.")
    }

    static func guards(_ root: URL) throws {
        let trial = try Trial(root)
        let plan = try trial.plan, clip = trial.clip, before = plan.source.inventory
        func run() throws { try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob()) }
        try reject("room") {
            try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),space:{ _ in plan.workspace })
        }
        try withExtendedLifetime(DiskLease(clip.folder,inspecting:true)) { try reject("writer",run) }
        let job = ReviewJob()
        try reject("cancel") {
            try plan.apply(to:trial.catalog,store:trial.store,job:job,checkpoint:{ if $0 == .copied { job.cancel() } })
        }
        try check(try TrimInventory(root:clip.recordingFolder) == before && !trial.store.hasPendingTrim)
        let stray = clip.folder.appendingPathComponent("Unknown.txt")
        try Data([1]).write(to:stray)
        try reject("extra files") { _ = try trial.plan }
        try reject("changed",run)
        try fm.removeItem(at:stray)
        try fm.createSymbolicLink(at:stray,withDestinationURL:clip.document!)
        try reject("links") { _ = try trial.plan }
        try fm.removeItem(at:stray)
        try fm.linkItem(at:clip.document!,to:stray)
        try reject("links") { _ = try trial.plan }
        try fm.removeItem(at:stray)
        let unknown = Data("Earlier independent movie".utf8)
        try unknown.write(to:clip.mkv)
        try reject("different Full MKV") { _ = try trial.plan }
        try reject("appeared",run)
        try check(try Data(contentsOf:clip.mkv) == unknown)
        try fm.removeItem(at:clip.mkv)
        let stale = try trial.plan
        var doc = clip.project!
        doc.notes = "Keep the new notes"
        _ = try doc.save(to:clip.document!,replacing:clip.project!)
        try reject("changed") { try stale.apply(to:trial.catalog,store:trial.store,job:ReviewJob()) }
        try check(try RecordingProject.load(clip.document!).notes == doc.notes)

        var altered = try Trial(root)
        try altered.export()
        let full = try Data(contentsOf:altered.clip.mkv)
        try full.prefix(100).write(to:altered.clip.mkv)
        let captive = try altered.plan
        try reject { try captive.apply(to:altered.catalog,store:altered.store,job:ReviewJob()) }
        try check(try Data(contentsOf:altered.clip.mkv) == full.prefix(100))
        try check(try altered.session.master == nil && !altered.store.hasPendingTrim)
        try full.write(to:altered.clip.mkv)
        let newer = try altered.plan
        try full.write(to:altered.clip.mkv,options:.atomic)
        try reject("changed") { try newer.apply(to:altered.catalog,store:altered.store,job:ReviewJob()) }
        let invalid = try Trial(root)
        let first = try invalid.session.segments[0]
        let index = SegmentPaths(invalid.clip.folder,first).index
        var wrong = first
        wrong.soundFrames += 1
        try LocalStore.json(wrong,at:index)
        try reject("different recording index") { try invalid.plan.apply(to:invalid.catalog,store:invalid.store,job:ReviewJob()) }
        try check(try invalid.session.master == nil && !invalid.store.hasPendingTrim)
        print("PASS low space, locks, cancelled remux, hard links and symlinks, extra files, competing edits, replaced and truncated exports, mismatched parts.")
    }

    static func badMap(_ root: URL) throws {
        let trial = try Trial(root,chapters:false)
        try trial.plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        var session = try trial.session
        let paths = SegmentPaths(trial.clip.folder,session.segments[0])
        let data = try Data(contentsOf:paths.packetMap)
        var broken = data
        broken.replaceSubrange(4..<12,with:Data(repeating:255,count:8))
        try broken.write(to:paths.packetMap)
        try reject("index") { _ = try trial.playback() }
        let bytes = session.segments[0].slice!.bytes
        session.segments[0].slice = MasterSlice(bytes:bytes,mapSHA256:MasterMap.digest(broken))
        try session.save(trial.clip.folder)
        try reject("index") { _ = try trial.playback() }
        try reject("match") { _ = try CatalogStore.relink(trial.clip,at:trial.clip.folder) }
        try fm.removeItem(at:paths.packetMap)
        try check(CatalogStore.inspect(trial.clip).state == .incomplete)
        try reject("backup") {
            _ = try ArchiveRecovery.recover(trial.clip.folder,to:trial.directory,tools:MediaTools.locate())
        }
        print("PASS changed map, self-consistent invalid offset, missing map and legacy recovery refusal.")
    }

    static func interrupt(_ args: [String]) throws {
        guard args.count == 5, let run = UUID(uuidString:args[2]), let id = UUID(uuidString:args[3]),
              let phase = Consolidation.Step(rawValue:args[4]) else { throw ArchiveError("Invalid trial") }
        let sandbox = build.appendingPathComponent("Consolidation-"+run.uuidString).appendingPathComponent("Case-"+id.uuidString)
        let store = CatalogStore(directory:sandbox.appendingPathComponent("Catalog"))
        let shelf = try store.load(), clip = shelf.tapes[0].takes[0]
        try check(clip.recordingFolder.path == sandbox.appendingPathComponent(name).path && clip.title == name)
        try Consolidation(clip:clip).apply(to:shelf,store:store,job:ReviewJob(),checkpoint:{ at in
            if at == phase { _exit(23) }
        })
        throw ArchiveError("Missed interruption")
    }

    static func crashes(_ root: URL) throws {
        let phases: [Consolidation.Step] = [.building,.copied,.mapped,.prepared,.exchanged,.synced,.exportChecked,.quarantined,.moved,.retiring,.retired]
        // A chapter update exchanges two directories with the same ID,
        // media key, file names and layout. Only the directory identity
        // distinguishes the verified winner across a restart.
        let updates: [Consolidation.Step] = [.copied,.mapped,.prepared,.exchanged,.retiring]
        for (number,step) in (phases+updates).enumerated() {
            var trial = try Trial(root)
            if [.exportChecked,.quarantined,.moved].contains(step) { try trial.export() }
            if number >= phases.count {
                try trial.plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
                try trial.catalog.edit(trial.clip.id) {
                    var edits = $0.edits
                    try edits.approve(ApprovedChapter(atMS:5_120,title:"Updated"))
                    $0.decisions = edits
                }
                trial.catalog = try trial.store.commit(trial.catalog)
                try check(try trial.plan.updating)
            }
            let prior = try trial.session.master
            let child = Process()
            child.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
            child.arguments = ["--interrupt",String(root.lastPathComponent.dropFirst("Consolidation-".count)),
                               String(trial.directory.lastPathComponent.dropFirst("Case-".count)),step.rawValue]
            let previous = try trial.plan.source.inventory
            try child.run()
            child.waitUntilExit()
            try check(child.terminationStatus == 23 && trial.store.hasPendingTrim,"Interruption at \(step)")
            var stale = try trial.store.load()
            try stale.edit(trial.clip.id) { $0.path = trial.directory.appendingPathComponent("Moved/Capture").path }
            try reject("refresh") { _ = try trial.store.commit(stale) }
            let committed = ![.building,.copied,.mapped,.prepared].contains(step)
            try trial.store.resumeTrim()
            try trial.store.resumeTrim()
            try check(try trial.store.load() == trial.catalog && !trial.store.hasPendingTrim)
            if committed {
                try trial.assertSingle()
                try check(try trial.session.master?.chapters == trial.clip.project?.snapshot)
            } else {
                if let prior {
                    try trial.assertSingle()
                    try check(try trial.session.master == prior)
                }
                try check(try TrimInventory(root:trial.clip.recordingFolder) == previous)
                try check(try fm.contentsOfDirectory(atPath:trial.clip.recordingFolder.path).allSatisfy { !$0.hasPrefix(".TapeShelf-") })
            }
        }
        print("PASS child process exits at eleven boundaries plus five repeated with a chapter update. Recovery is idempotent.")
    }

    static func changedWinner(_ root: URL) throws {
        let trial = try Trial(root)
        let plan = try trial.plan
        try reject("deliberate") {
            try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),checkpoint:{ at in
                if at == .exchanged { throw ArchiveError("deliberate sync failure") }
            })
        }
        let stage = try fm.contentsOfDirectory(at:trial.clip.recordingFolder,includingPropertiesForKeys:nil)
            .first { $0.lastPathComponent.hasPrefix(".TapeShelf-") }!
        let old = stage.appendingPathComponent("Capture/Part-00001.mkv")
        var saved = stat()
        try check(lstat(plan.movie.path,&saved) == 0 && chmod(plan.movie.path,0o600) == 0)
        let bytes = try Data(contentsOf:plan.movie)
        func replace(_ byte: UInt8) throws {
            let f = try FileHandle(forWritingTo:plan.movie)
            try f.write(contentsOf:Data([byte]))
            let times = [saved.st_atimespec,saved.st_mtimespec]
            try check(futimens(f.fileDescriptor,times) == 0)
            try f.close()
        }
        try replace(bytes[0] ^ 1)
        try reject("changed") { try trial.store.resumeTrim() }
        try check(trial.store.hasPendingTrim && RecordingFolder.regular(old))
        let issue = trial.store.pendingIssue(ArchiveError("Problem with the movie."),for:trial.clip)
        try check(issue.contains("Problem with the movie.") && issue.contains("hidden"))
        var offline = trial.clip
        offline.path = trial.directory.appendingPathComponent("Unavailable/Capture").path
        try check(trial.store.pendingIssue(ArchiveError("Offline"),for:offline) == CatalogStore.trimInProgress.description)
        try replace(bytes[0])
        try check(chmod(plan.movie.path,0o400) == 0)
        try trial.store.resumeTrim()
        try trial.assertSingle()

        var adopting = try Trial(root)
        try adopting.export()
        let move = try adopting.plan
        try reject("deliberate") {
            try move.apply(to:adopting.catalog,store:adopting.store,job:ReviewJob(),checkpoint:{ at in
                if at == .synced { throw ArchiveError("deliberate interruption") }
            })
        }
        let replacement = Data("Do not remove".utf8)
        try replacement.write(to:adopting.clip.mkv,options:.atomic)
        try adopting.store.resumeTrim()
        try check(try Data(contentsOf:adopting.clip.mkv) == replacement)
        try check(try adopting.session.master != nil)
        print("PASS a damaged winner with its mtime restored kept the old parts. Restart left a substituted root export untouched.")
    }

    static func exportRace(_ root: URL) throws {
        for replace in [true,false] {
            var trial = try Trial(root)
            try trial.export()
            let plan = try trial.plan
            let original = try LocalStore.hash(trial.clip.mkv)
            var changed: String?
            try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),checkpoint:{ at in
                guard at == .exportChecked else { return }
                let path = trial.clip.mkv
                if replace {
                    try Data("User replacement".utf8).write(to:path,options:.atomic)
                } else {
                    var stamp = stat()
                    try check(lstat(path.path,&stamp) == 0)
                    let f = try FileHandle(forWritingTo:path)
                    try f.write(contentsOf:Data([0]))
                    try check(futimens(f.fileDescriptor,[stamp.st_atimespec,stamp.st_mtimespec]) == 0)
                    try f.close()
                }
                changed = try LocalStore.hash(path)
            })
            try check(try LocalStore.hash(trial.clip.mkv) == changed && original != changed)
            try check(try LocalStore.hash(plan.movie) == original && !trial.store.hasPendingTrim)
        }
        // A part or the approved export may have been moved into scratch
        // under a plausible helper name just as verification completes.
        for name in ["chapter-99999.png","Chapters.ffmetadata","Capture/Capture.json","Capture/Part-00001.tsmap"] {
            var trial = try Trial(root)
            let movingExport = name == "Chapters.ffmetadata"
            if movingExport { try trial.export() }
            let plan = try trial.plan
            let source = movingExport ? trial.clip.mkv : trial.clip.folder.appendingPathComponent("Part-00001.mkv")
            let original = try LocalStore.hash(source)
            var displaced: URL?
            try reject {
                try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),checkpoint:{ at in
                    guard at == .copied else { return }
                    let file = try scratch(trial.clip).deletingLastPathComponent().appendingPathComponent(name)
                    if fm.fileExists(atPath:file.path) { try fm.removeItem(at:file) }
                    try fm.moveItem(at:source,to:file)
                    displaced = file
                })
            }
            guard let displaced else { throw ArchiveError("Missing displacement check") }
            try check(try LocalStore.hash(displaced) == original && trial.store.hasPendingTrim)
            try reject { try trial.store.resumeTrim() }
            try fm.moveItem(at:displaced,to:source)
            try trial.store.resumeTrim()
            try check(try LocalStore.hash(source) == original && !trial.store.hasPendingTrim)
        }
        print("PASS concurrent export replacement and edit stayed public. Displaced originals survived scratch cleanup and restart.")
    }

    static func scratch(_ clip: TakeLink) throws -> URL {
        let list = try fm.contentsOfDirectory(at:clip.recordingFolder,includingPropertiesForKeys:nil)
            .filter { $0.lastPathComponent.hasPrefix(".TapeShelf-") }
        guard list.count == 1, let stage = list.first else { throw ArchiveError("Missing staging folder") }
        return stage.appendingPathComponent("Capture")
    }

    static func mutations(_ root: URL) throws {
        for phase in ["chapter","manifest","report","map","journal","prepared","stray","moved"] {
            let trial = try Trial(root)
            let plan = try trial.plan
            let part = trial.clip.folder.appendingPathComponent("Part-00001.mkv")
            let oldHash = try LocalStore.hash(part)
            var hit = false
            try reject {
                try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),checkpoint:{ at in
                    switch (phase,at) {
                    case ("chapter",.copied):
                        let file = try scratch(trial.clip).appendingPathComponent(RecordingMaster.filename)
                        var bytes = try Data(contentsOf:file)
                        guard let region = bytes.range(of:Data("Lakeside".utf8)) else { throw ArchiveError("Missing chapter") }
                        bytes.replaceSubrange(region,with:Data("Changed!".utf8))
                        try bytes.write(to:file,options:.atomic)
                    case ("manifest",.mapped):
                        let folder = try scratch(trial.clip)
                        var session = try ArchiveSession.read(folder)
                        session.moments.removeAll()
                        try session.save(folder)
                    case ("report",.mapped):
                        try fm.removeItem(at:scratch(trial.clip).appendingPathComponent("Capture report.md"))
                    case ("map",.mapped), ("journal",.mapped), ("prepared",.prepared):
                        let name = phase == "journal" ? "Part-00001.csv" : "Part-00001.tsmap"
                        let path = try scratch(trial.clip).appendingPathComponent(name)
                        var stamp = stat()
                        try check(lstat(path.path,&stamp) == 0 && chmod(path.path,0o600) == 0)
                        let f = try FileHandle(forWritingTo:path)
                        try f.write(contentsOf:Data([0]))
                        try check(futimens(f.fileDescriptor,[stamp.st_atimespec,stamp.st_mtimespec]) == 0)
                        try f.close()
                    case ("stray",.building), ("moved",.building):
                        let target = try scratch(trial.clip).appendingPathComponent("Part-00001.mkv")
                        if phase == "moved" { try fm.moveItem(at:part,to:target) }
                        else { try Data([1]).write(to:target) }
                        hit = true
                        throw ArchiveError("Interrupted")
                    default: return
                    }
                    hit = true
                })
            }
            try check(hit)
            if phase == "prepared" {
                try check(trial.store.hasPendingTrim)
                try trial.store.resumeTrim()
            }
            if phase == "moved" || phase == "stray" {
                try check(trial.store.hasPendingTrim)
                try reject { try trial.store.resumeTrim() }
                let candidate = try scratch(trial.clip).appendingPathComponent("Part-00001.mkv")
                try check(RecordingFolder.regular(candidate))
                if phase == "moved" { try fm.moveItem(at:candidate,to:part) }
                else { try fm.removeItem(at:candidate) }
                try trial.store.resumeTrim()
            }
            try check(try LocalStore.hash(part) == oldHash && !trial.store.hasPendingTrim)
            try check(try trial.session.master == nil)
        }
        print("PASS altered verified title, erased capture marks, removed report, changed maps or journals, unknown scratch movie and a displaced original all blocked retirement.")
    }

    static func lateMutation(_ root: URL) throws {
        for step in [Consolidation.Step.quarantined,.moved,.retiring] {
            var trial = try Trial(root)
            try trial.export()
            let plan = try trial.plan
            var altered = false
            try reject {
                try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),checkpoint:{ at in
                    if at == step && !altered {
                        var stamp = stat()
                        try check(lstat(plan.movie.path,&stamp) == 0 && chmod(plan.movie.path,0o600) == 0)
                        let f = try FileHandle(forWritingTo:plan.movie)
                        try f.write(contentsOf:Data([0]))
                        try check(futimens(f.fileDescriptor,[stamp.st_atimespec,stamp.st_mtimespec]) == 0)
                        try f.close()
                        altered = true
                    }
                })
            }
            try check(altered && trial.store.hasPendingTrim)
            try reject { try trial.store.resumeTrim() }
            let folder = try scratch(trial.clip)
            let kept = try fm.contentsOfDirectory(atPath:folder.path).filter { $0.hasSuffix(".mkv") }
            try check(kept.count == 3)
            if step == .quarantined {
                let held = folder.deletingLastPathComponent().appendingPathComponent("VerifiedExport.mkv")
                try check(RecordingFolder.regular(held))
            }
        }
        print("PASS late changes to the winning MKV stopped cleanup at quarantine, after moving, and during partial retirement.")
    }

    static func readerChecks(_ root: URL) throws {
        let trial = try Trial(root)
        let plan = try trial.plan
        try plan.apply(to:trial.catalog,store:trial.store,job:ReviewJob(),checkpoint:{ at in
            if at == .exchanged {
                try Data([42]).write(to:trial.clip.folder.appendingPathComponent(".DS_Store"))
            }
        })
        let reader = try MasterReader(folder:trial.clip.folder,session:trial.session,check:{})
        func fields() throws -> String {
            var hash = SHA256()
            try reader.fields([1_320..<1_640],sound:true,check:{}) { field in
                hash.update(data:field.pixels)
                hash.update(data:field.sound)
            }
            return LocalStore.digest(hash)
        }
        try check(try fields() == fields())
        let paths = try SegmentPaths(trial.clip.folder,trial.session.segments[0])
        for url in [paths.index,paths.journal] {
            let contents = try Data(contentsOf:url)
            try fm.removeItem(at:url)
            let entry = CatalogStore.inspect(trial.clip)
            try check(entry.state == .incomplete && entry.footprint?.complete == false)
            try reject { _ = try CatalogStore.relink(trial.clip,at:trial.clip.folder) }
            try Data().write(to:url)
            try check(CatalogStore.inspect(trial.clip).state == .incomplete)
            try contents.write(to:url)
        }
        let index = try Data(contentsOf:paths.index)
        try LocalStore.json(trial.session.segments[1],at:paths.index)
        try reject { _ = try CatalogStore.relink(trial.clip,at:trial.clip.folder) }
        try index.write(to:paths.index)
        _ = try CatalogStore.relink(trial.clip,at:trial.clip.folder)
        let map = paths.packetMap
        let data = try Data(contentsOf:map)
        try Data().write(to:map)
        try check(CatalogStore.inspect(trial.clip).state == .incomplete)
        try reject { _ = try fields() }
        try data.write(to:map)
        try check(CatalogStore.inspect(trial.clip).state.canReview)
        _ = try fields()
        try check(chmod(plan.movie.path,0o600) == 0)
        let file = try FileHandle(forWritingTo:plan.movie)
        let bytes = try trial.session.master!.bytes
        try file.truncate(atOffset:UInt64(bytes-1))
        try file.close()
        try check(CatalogStore.inspect(trial.clip).state == .incomplete)
        try reject { _ = try fields() }
        print("PASS repeated same-part audio/video seek, cache invalidation, Finder metadata, empty map and truncated single master.")
    }

    static func recordingClocks(_ root: URL) throws {
        let start = root.appendingPathComponent("Offset")
        try LocalStore.directory(start)
        try fixture(start,origin:1_000)
        let delayed = try Trial(start)
        let plan = try delayed.plan
        try check(plan.request.origin == 1_000 && plan.request.duration == 7_016)
        try check(plan.request.markers.map(\.startMS) == [0,2_040])
        try plan.apply(to:delayed.catalog,store:delayed.store,job:ReviewJob())
        try delayed.assertSingle()
        try check(try delayed.session.moments.map(\.atMS) == [1_320])
        try check(delayed.clip.project?.originMS == 1_000 && delayed.clip.edits.chapters.map(\.atMS) == [3_040])

        let exercise = root.appendingPathComponent("Signals")
        try EditorFixture.generate(in:exercise,withLog:true)
        var trial = try Trial(exercise,long:true)
        // Keep the sealed log and its clock mapping after an earlier physical cut.
        let cut = try PermanentTrim(clip:trial.clip)
        _ = try cut.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        trial.catalog = try trial.store.load()
        let old = try trial.session
        let activity = try TapeActivity.read(folder:trial.clip.folder,session:old)
        let hash = try LocalStore.hash(trial.clip.document!)
        try check(old.lengthMS == 91_560 && old.captureLog?.sha256 != nil && activity.coveredMS > 60_000)
        let storage = try trial.plan
        try storage.apply(to:trial.catalog,store:trial.store,job:ReviewJob())
        try trial.assertSingle()
        let now = try trial.session
        try check(try TapeActivity.read(folder:trial.clip.folder,session:now) == activity)
        try check(try LocalStore.hash(trial.clip.document!) == hash)
        try check(old.captureLog == now.captureLog && now.mediaKey == old.mediaKey)
        let slides = try TapeScanner.preview(folder:trial.clip.folder,session:now,atMS:[0,14_960,22_000,91_400],check:{})
        try check(slides.count == 4)
        print("PASS offset clock, chapter times, prior physical cut, verified signal log, identical Smart Trim and filmstrip seeks.")
    }

    static func main() throws {
        if CommandLine.arguments.contains("--interrupt") { try interrupt(CommandLine.arguments); return }
        let run = build.appendingPathComponent("Consolidation-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(run)
        defer { try? fm.removeItem(at:run) }
        if CommandLine.arguments.contains("--long") { try threeHours(run); return }
        try fixture(run)
        try roundTrip(run)
        try adoption(run)
        try guards(run)
        try badMap(run)
        try crashes(run)
        try changedWinner(run)
        try exportRace(run)
        try mutations(run)
        try lateMutation(run)
        try readerChecks(run)
        try recordingClocks(run)
    }
}
