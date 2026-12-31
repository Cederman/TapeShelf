// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor enum ArchiveTests {
    // Use the playable lab's recording, without needing a capture device,
    // a personal catalog or space for a full capture spool.
    static func editor() throws {
        let root = URL(fileURLWithPath:".build",isDirectory:true).resolvingSymlinksInPath()
            .appendingPathComponent("editor-fixture-"+UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        try EditorFixture.generate(in:root)
        let model = ShelfModel(screen:Screen(allowsNewRecordings:false),
                               store:CatalogStore(directory:root.appendingPathComponent("Shelf")),movies:root)
        let player = model.player
        defer { player.clear() }
        player.muted = true
        model.boot()
        PreviewTests.wait { !model.busy }
        func open() throws -> TakeLink {
            guard let tape = model.visible.first else { throw ArchiveError(model.notice ?? "No editor project.") }
            model.select(tape)
            PreviewTests.wait { player.available || player.message != nil }
            guard player.available, let clip = model.take else { throw ArchiveError(player.message ?? "No player.") }
            return clip
        }
        let original = try open()
        let files = FileManager.default
        func inventory() throws -> [String] {
            try files.subpathsOfDirectory(atPath:original.recordingFolder.path).sorted()
        }
        func hashes() throws -> [String:String] {
            let paths = try files.contentsOfDirectory(at:original.folder,includingPropertiesForKeys:nil)
            return try Dictionary(uniqueKeysWithValues:paths.map { ($0.lastPathComponent,try LocalStore.hash($0)) })
        }
        let before = try inventory(), digests = try hashes()
        scrub(player)
        let desk = model.reviewDraft.desk
        for position in [22_000,41_000] {
            player.seek(position)
            desk.split(model)
        }
        let pieces = model.take!.edits.sections(duration:original.duration)
        precondition(pieces.count == 3 && desk.sectionRange == 22_000..<41_000)
        precondition(!model.canFreeSpace)
        desk.toggleSection(pieces[1],in:model)
        precondition(model.canFreeSpace)
        desk.undo(model)
        precondition(!model.canFreeSpace)
        desk.redo(model)
        precondition(model.canFreeSpace)
        player.seek(64_000)
        desk.addChapter(model)
        guard let marker = model.take?.edits.chapters.first else { throw ArchiveError(desk.issue ?? "Missing chapter.") }
        desk.pendingName = (marker.id,"Lakeside")
        precondition(desk.saveName(model))
        model.back()
        let saved = try open()
        let document = try RecordingProject.load(saved.document!)
        precondition(document.edits == saved.edits && document.edits.splits == [22_000,41_000])
        let session = model.ready!.session!
        let request = try MoviePreflight.request(saved,current:model.take,session:session)
        let map = try ReviewMap(request.cuts,duration:saved.duration)
        precondition(map.duration == 73_000 && map.editedMS(at:64_000) == 45_000)
        player.setEdited(map)
        player.seek(21_960)
        precondition(player.stepFrame(1))
        PreviewTests.wait { !player.pendingSeek }
        precondition(player.point == 41_000 && player.master?.current?.stamp == 41_000)
        // Offscreen views don't run the window's .task. Exercise the same
        // thumbnail load explicitly so the timeline uses the actual parts.
        let reopened = model.reviewDraft.desk
        let source = DeskSource(clip:saved.id,path:saved.path,key:saved.key,
                                marks:saved.moments.map(\.atMS),ready:true)
        Task { await reopened.load(source,clip:saved,session:session) }
        PreviewTests.wait { !reopened.tiles.isEmpty || reopened.scanIssue != nil }
        precondition(reopened.tiles.count == 14,reopened.scanIssue ?? "Incomplete timeline previews.")
        try render(model,"editor-kept",1060,784)
        try render(model,"editor-kept-large",706,522,enhanced:true)
        guard let saving = model.ready?.footprint?.trimEstimate(for:map)?.saving, saving > 0 else {
            throw ArchiveError("Missing space estimate above the timeline.")
        }
        model.reviewExclusions()
        guard let review = model.trimReview else { throw ArchiveError("Could not review the exclusions.") }
        PreviewTests.wait { if case .checking = review.phase { return false }; return true }
        guard case let .ready(plan) = review.phase else { throw ArchiveError("Could not verify the cut.") }
        precondition(plan.estimatedSaving == saving && plan.timeline.length == 73_000)
        for large in [false,true] {
            try sheet(TrimReviewSheet(model:model,review:review),"trim",large:large)
        }
        if let path = ProcessInfo.processInfo.environment["TAPESHELF_TEST_TRIM_VOLUME"], !path.isEmpty {
            // Exercise the same confirmation on a copy of the playable lab.
            // Never select, modify or delete an existing recording.
            let folder = URL(fileURLWithPath:path,isDirectory:true).resolvingSymlinksInPath()
                .appendingPathComponent("TrimReview-"+UUID().uuidString,isDirectory:true)
            try LocalStore.directory(folder)
            defer { try? files.removeItem(at:folder) }
            let copy = folder.appendingPathComponent(saved.recordingFolder.lastPathComponent)
            try files.copyItem(at:saved.recordingFolder,to:copy)
            let clip = try CatalogStore.relink(saved,at:copy)
            let prompt = TrimReview(title:review.title,clip:clip,multipleClips:false)
            do { prompt.phase = .ready(try PermanentTrim(clip:clip)) }
            catch { prompt.phase = .failed(error.localizedDescription) }
            for large in [false,true] {
                try sheet(TrimReviewSheet(model:model,review:prompt),"trim-volume",large:large)
            }
            if case let .failed(reason) = prompt.phase { throw ArchiveError(reason) }
            guard case let .ready(other) = prompt.phase, other.timeline.length == plan.timeline.length,
                  other.estimatedSaving == plan.estimatedSaving else { throw ArchiveError("Drive trim review differs.") }
        }
        model.trimReview = nil
        model.trimDismissed()
        precondition(model.take == saved && model.canFreeSpace && player.point == 41_000)
        print("PASS Delete Excluded Parts follows Undo and Redo. Reopening kept the estimate and cancelling the review kept the saved cut.")
        let samples = MovieSize.samples(in:map,parts:session.segments)
        precondition(samples.count == 3 && samples.allSatisfy {
            $0.range.count <= 3_000 && !$0.range.overlaps(22_000..<41_000)
        })
        let options = ReviewOptions(destination:saved.exports)
        let estimate = try MovieSize.estimate(request,session:session,options:options,job:ReviewJob())
        let cancelled = ReviewJob()
        cancelled.cancel()
        precondition((try? MovieSize.estimate(request,session:session,options:options,job:cancelled)) == nil)
        let after = try inventory(), checked = try hashes()
        precondition(estimate > 0 && before == after && digests == checked)
        print("PASS real editor, split twice, exclude, name and reopen. Frame 21.960 to 41.000. Sampled \(estimate) bytes projected. No new files. \(checked.count) original files unchanged.")
        model.makeMovie([request],options:options)
        precondition(!model.canManageTapes)
        PreviewTests.wait { !model.busy }
        guard let movie = model.latest else { throw ArchiveError(model.notice ?? "No MP4.") }
        try ChapterExportTests.inspect(movie,tools:MediaTools.locate(),starts:[0,45_000],
                                       names:["Chapter 1","Lakeside"],length:73_000)
        let final = try hashes()
        precondition(final == digests)
        let bytes = try movie.resourceValues(forKeys:[.fileSizeKey]).fileSize!
        print("PASS verified \(bytes)-byte edited MP4. 73 seconds of audio and video, chapter at 45, source unchanged.")
        if let page = model.exportPage { model.returnToReview(page.job) }
        let projectHash = try LocalStore.hash(saved.document!)
        let movieHash = try LocalStore.hash(movie)
        guard let card = model.current else { throw ArchiveError("Missing selected test tape.") }
        // Add Note, Back and Quit all finish the inline title first.
        model.beginRename(card.id)
        guard let draft = model.renaming else { throw ArchiveError("Missing title field.") }
        draft.text = "  "
        precondition(!model.reviewDraft.desk.saveName(model) && model.current == card)
        model.cancelRename(draft)
        precondition(model.renaming == nil && model.notice == nil)
        model.beginRename(card.id)
        model.renaming?.text = "  Harbour rehearsal  "
        precondition(model.reviewDraft.desk.saveName(model) && model.renaming == nil)
        let requestLabel = LabelRequest(model.current!,.add)
        precondition(requestLabel.label.name == "Harbour rehearsal")
        var label = requestLabel.label
        label.noteEntries = ["Top label\nBlue sleeve","Lighthouse"]
        precondition(model.saveLabel(label,for:card.id,replacing:requestLabel.label))
        precondition(!model.removeFromArchive(card)) // stale before the rename
        guard let renamed = model.current, model.removeFromArchive(renamed) else {
            throw ArchiveError(model.notice ?? "Could not remove the test tape.")
        }
        precondition(!model.inReview && model.current == nil && player.link == nil && model.entries[saved.id] == nil)
        model.refresh(fromDisk:true)
        PreviewTests.wait { !model.busy }
        precondition(model.index.tapes.isEmpty && model.index.removed.first?.label == label)
        precondition(model.restoreToArchive(card.id))
        PreviewTests.wait { !model.busy }
        let restored = try open()
        precondition(model.current?.label == label && restored.id == saved.id && restored.edits == saved.edits)
        let restoredProject = try LocalStore.hash(saved.document!), restoredMovie = try LocalStore.hash(movie)
        let restoredParts = try hashes()
        precondition(restoredProject == projectHash && restoredMovie == movieHash && restoredParts == digests)
        print("PASS rename, two notes, stale removal blocked, remove, reload and restore. Project, chapters, recording and MP4 unchanged.")
        try consolidate(model)
    }

    static func sheet<V: View>(_ view: V, _ name: String, large: Bool) throws {
        let host = NSHostingView(rootView:view.tapeAppearance(ReadingStyle(large:large,strong:large))
            .dynamicTypeSize(large ? .xxxLarge : .large).environment(\.legibilityWeight,large ? .bold : nil))
        host.appearance = NSAppearance(named:large ? .accessibilityHighContrastDarkAqua : .darkAqua)
        let size = host.fittingSize
        host.frame = NSRect(origin:.zero,size:size)
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in:host.bounds) else {
            throw ArchiveError("Missing offscreen display.")
        }
        host.cacheDisplay(in:host.bounds,to:image)
        try ScreenProof.check(image,named:"archive-"+name+(large ? "-large" : ""))
    }

    static func exportSheet(_ model: ShelfModel, _ name: String) throws {
        for large in [false,true] {
            try sheet(ExportSheet(model:model,clip:model.take!,scope:.full),name,large:large)
        }
    }

    static func consolidate(_ model: ShelfModel) throws {
        let player = model.player, draft = model.reviewDraft, desk = draft.desk
        guard let clip = model.take, let session = model.ready?.session, let doc = clip.document else {
            throw ArchiveError("Missing portable project")
        }
        if desk.loadingFilm || desk.readingLog { precondition(!model.canConsolidate()) }
        PreviewTests.wait { !desk.loadingFilm && !desk.readingLog }
        try exportSheet(model,"full-mkv")
        // A separate confirmation must be reached before any file changes.
        let original = try LocalStore.hash(doc)
        draft.movie = MovieChoices(sources:[clip],scope:.full)
        precondition(model.canConsolidate(fromExport:true) && !model.canConsolidate())
        draft.consolidationID = clip.id
        draft.movie = nil
        model.exportSheetClosed(draft)
        func ready() throws -> TrimReview {
            guard let review = model.trimReview else { throw ArchiveError("Missing consolidation review") }
            PreviewTests.wait { if case .checking = review.phase { return false }; return true }
            if case let .failed(reason) = review.phase { throw ArchiveError(reason) }
            guard case .storage = review.phase else { throw ArchiveError("Wrong review") }
            return review
        }
        let cancel = try ready()
        for large in [false,true] {
            try sheet(TrimReviewSheet(model:model,review:cancel),"consolidate",large:large)
        }
        model.trimReview = nil
        model.trimDismissed()
        let untouched = try LocalStore.hash(doc)
        precondition(untouched == original && model.canConsolidate() && model.recordingMKV == nil)
        model.consolidate(cancel)
        precondition(!cancel.working && !model.screen.libraryExport)
        desk.page = .chapters
        let chapter = ApprovedChapter(atMS:48_000,title:"Pier")
        precondition(desk.edit(model) { try $0.approve(chapter) })
        // A minimized Full MKV receipt points to the movie beside the
        // project. Once that movie moves into Capture the receipt must go.
        model.makeMKV(try MKVExport(clip:model.take!,session:session),replacing:nil)
        guard let page = model.exportPage else { throw ArchiveError("Missing export receipt") }
        model.returnToReview(page.job)
        PreviewTests.wait { !model.busy }
        guard case let .saved(summary) = model.exportPage?.outcome, let edited = model.take else {
            throw ArchiveError(model.notice ?? "Missing verified export")
        }
        precondition(summary.file == edited.mkv && model.latest == edited.mkv && !model.showingExport)
        let hash = try LocalStore.hash(doc)
        let map = try ReviewMap(edited.edits.cuts,duration:clip.duration)
        player.setEdited(map)
        player.seek(63_960)
        model.reviewConsolidation()
        let review = try ready()
        guard case let .storage(plan) = review.phase, plan.adopting != nil else { throw ArchiveError("Missing MKV move") }
        try sheet(TrimReviewSheet(model:model,review:review),"consolidate-move",large:true)
        player.seek(64_000)
        model.consolidate(review)
        precondition(review.working && !model.canFreeSpace && !model.canConsolidate())
        precondition(model.screen.libraryExport && model.screen.backgroundWork != nil && !player.pendingSeek)
        PreviewTests.wait { !review.working }
        if case .failed(let reason) = review.phase { throw ArchiveError(reason) }
        guard case let .stored(movie) = review.phase else { throw ArchiveError("No recording MKV.") }
        precondition(model.recordingMKV == movie && !model.needsChapterUpdate)
        precondition(model.exportPage == nil && model.latest == nil && !RecordingFolder.regular(edited.mkv))
        precondition(!model.screen.libraryExport && model.screen.backgroundWork == nil)
        let saved = try LocalStore.hash(doc)
        precondition(hash == saved && model.take == edited && model.reviewDraft === draft)
        precondition(desk.page == .chapters && player.edited == map && player.point == 64_000)
        PreviewTests.wait { !player.pendingSeek && (player.available || player.message != nil) }
        precondition(player.master?.current?.stamp == 64_000 && player.message == nil)
        try sheet(TrimReviewSheet(model:model,review:review),"consolidated",large:false)
        model.trimReview = nil
        model.trimDismissed()
        precondition(model.ready?.session?.mediaKey == session.mediaKey && desk.canUndo(edited))
        try exportSheet(model,"full-mkv-stored")
        desk.undo(model)
        precondition(model.needsChapterUpdate && model.canConsolidate() && model.canFreeSpace)
        try exportSheet(model,"full-mkv-changed")
        model.reviewConsolidation()
        let update = try ready()
        precondition(update.operation == .update)
        try sheet(TrimReviewSheet(model:model,review:update),"update-mkv",large:true)
        model.consolidate(update)
        update.cancel()
        PreviewTests.wait { !update.working }
        guard case .cancelled = update.phase else { throw ArchiveError("Update did not cancel.") }
        model.trimReview = nil
        model.trimDismissed()
        precondition(model.needsChapterUpdate && model.take?.edits == clip.edits)
        precondition(trySavedLayout(model))
        print("PASS consolidate from Export and More, cancel, busy guards, seek in flight, same playhead, Edited mode, Undo and safe chapter update cancellation.")
    }

    private static func trySavedLayout(_ model: ShelfModel) -> Bool {
        guard let clip = model.take, let saved = try? ArchiveSession.read(clip.folder),
              let master = saved.master else { return false }
        return (try? master.verify(in:clip.folder)) != nil
    }

    // Exercise the real, muted local decoder. The layout rehearsal uses a
    // synthetic timeline and cannot catch excessive work on drag.
    static func scrub(_ source: FamilyPlayer) {
        source.muted = true
        PreviewTests.wait { !source.pendingSeek }
        let start = DispatchTime.now().uptimeNanoseconds
        let before = source.submittedSeeks
        for i in 0..<240 {
            let ms = (i * 13 % 31) * 20
            source.seek(ms)
            precondition(source.point == ms)
        }
        source.seek(480)
        let entered = DispatchTime.now().uptimeNanoseconds
        precondition(source.point == 480 && source.still()?.1 == 480)
        PreviewTests.wait { !source.pendingSeek }
        precondition(source.master?.current?.sourceMS == 480 && !source.running)
        precondition(source.submittedSeeks-before == 1)
        print(String(format:"TEST 241 positions, decoder requests %d, %.2f ms on main, %.2f ms to observed target.",
                     source.submittedSeeks-before, Double(entered-start)/1e6,
                     Double(DispatchTime.now().uptimeNanoseconds-start)/1e6))
        // A pending completion cannot start sound after a quick Play / Pause.
        let inFlight = source.submittedSeeks
        source.seek(600)
        // This runs after the first request was submitted but before its
        // completion can be processed on the same queue.
        var chased = false
        DispatchQueue.main.async {
            precondition(source.pendingSeek)
            for i in 0..<90 { source.seek((i % 7) * 40) }
            source.seek(240)
            chased = true
        }
        PreviewTests.wait { chased && !source.pendingSeek }
        precondition(source.submittedSeeks-inFlight == 2 && source.point == 240)
        precondition(source.master?.current?.sourceMS == 240)
        source.seek(740)
        source.seek(480)
        source.play()
        precondition(source.running && source.master?.playingPosition == nil)
        source.pause()
        PreviewTests.wait { !source.pendingSeek }
        precondition(!source.running && source.master?.playingPosition == nil && source.point == 480)
        precondition(source.master?.current?.sourceMS == 480)
        precondition(source.auditionIssue == nil)
        print("PASS immediate cursor, one queued target while decoding, pending Play cancelled.")
    }

    static func render(_ model: ShelfModel, _ name: String, _ width: CGFloat = 1020, _ height: CGFloat = 734, enhanced: Bool = false) throws {
        // Test an offscreen hosting hierarchy without touching the actual windows,
        // personal catalog, device or user's Movies folder.
        let body = ArchiveView(model:model).tapeAppearance(ReadingStyle(large:enhanced,strong:enhanced))
            .frame(width:width,height:height)
        let view = NSHostingView(rootView:body)
        view.frame = NSRect(x:0,y:0,width:width,height:height)
        view.appearance = NSAppearance(named:enhanced ? .accessibilityHighContrastDarkAqua : .darkAqua)
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else {
            throw ArchiveError("Missing offscreen display.")
        }
        view.cacheDisplay(in:view.bounds,to:bitmap)
        try ScreenProof.check(bitmap,named:"archive-"+name)

    }

    private static func chapterPlayback(_ model: ShelfModel) {
        let desk = model.reviewDraft.desk
        let player = model.player
        let row = ChapterChoice(approval:ApprovedChapter(atMS:480,title:"Start"))
        let clip = model.take!
        precondition(desk.canPlayChapter(clip,in:model))
        precondition(model.chapterPoint(519,in:clip) == 480)
        precondition(model.chapterPoint(clip.duration,in:clip) == (clip.duration-1)/40*40)
        for action in [ReviewDesk.ChapterAction.seek, .play] {
            player.seek(0)
            desk.select(row,in:model,action:action)
            precondition(player.point == 480 && desk.focus == nil)
            precondition(player.running == (action == .play))
            if action == .seek { player.toggle() }
            precondition(player.running && !player.auditioning)
            PreviewTests.wait { player.point > 620 }
            player.pause()
        }
        desk.focusChapter(row.id)
        desk.select(row,in:model,action:.preview)
        precondition(player.previewAnchor == 480 && player.point == 0 && desk.focus == nil)
        desk.select(row,in:model,action:.seek)
        precondition(player.previewAnchor == nil && player.point == 480 && desk.focus == nil)
        player.toggle()
        PreviewTests.wait { player.point > 620 }
        precondition(player.running && !player.auditioning)
        desk.select(row,in:model,action:.preview)
        PreviewTests.wait { !player.auditioning && !player.pendingSeek }
        precondition(desk.focus == nil && player.previewAnchor == nil)
        precondition(player.point == 480 && player.master?.current?.stamp == 480)
        precondition(player.auditionIssue == nil && !model.screen.reviewAudio)

        // Start in the inspector and stop from the matching card.
        player.toggleChapterPreview(atMS:480)
        precondition(player.previewAnchor == 480)
        desk.select(row,in:model,action:.preview)
        PreviewTests.wait { !player.pendingSeek }
        precondition(!player.running && player.previewAnchor == nil && player.point == 480)
    }

    private static func scanCovers(_ model: ShelfModel, _ clip: TakeLink) throws {
        let desk = model.reviewDraft.desk
        let film = desk.film
        // A white filmstrip sample covers only the second chapter.
        desk.film = [TapeThumbnail(atMS:480,rgb:[UInt8](repeating:255,count:160*120*3))]
        desk.findingScenes = true
        defer { desk.findingScenes = false; desk.film = film }
        precondition(desk.canPlayChapter(clip,in:model))
        let cards = ChapterReview(desk:desk,model:model,player:model.player,clip:clip,compact:false,narrow:false)
            .tapeAppearance(ReadingStyle(large:false,strong:false))
            .frame(width:640,height:300,alignment:.top)
        let host = NSHostingView(rootView:cards)
        let frame = NSRect(x:0,y:0,width:640,height:300)
        let window = NSWindow(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = host
        window.setFrameOrigin(NSPoint(x:-30000,y:-30000))
        window.orderBack(nil)
        // Sample away from the loading text and controls. The original is grey.
        func waitForCovers(second: ClosedRange<CGFloat>) {
            PreviewTests.wait {
                host.layoutSubtreeIfNeeded()
                guard let image = host.bitmapImageRepForCachingDisplay(in:frame) else { return false }
                host.cacheDisplay(in:frame,to:image)
                let scale = image.pixelsWide / 640
                func red(_ x: Int) -> CGFloat {
                    image.colorAt(x:x*scale,y:42*scale)?.usingColorSpace(.sRGB)?.redComponent ?? 0
                }
                return (0.3...0.7).contains(red(120)) && second.contains(red(445))
            }
        }
        waitForCovers(second:0.9...1.1)
        // Replacing the filmstrip leaves both chapters without a sample.
        desk.film = []
        waitForCovers(second:0.3...0.7)
        print("PASS chapter covers load from the original during a scan and when a filmstrip sample disappears.")
        if let image = host.bitmapImageRepForCachingDisplay(in:frame) {
            host.cacheDisplay(in:frame,to:image)
            try ScreenProof.check(image,named:"archive-scan-covers")
        }
    }

    // Two copies have the same ID and master hashes. A draft belongs
    // to the document we edited and must never leak to its sibling.
    static func resumeCopy(_ take: TakeLink, root: URL) throws {
        let folder = root.appendingPathComponent("Finder duplicate",isDirectory:true)
        try LocalStore.directory(folder)
        let project = folder.appendingPathComponent(take.document!.lastPathComponent)
        try FileManager.default.copyItem(at:take.document!,to:project)
        try FileManager.default.copyItem(at:take.folder,to:folder.appendingPathComponent("Capture"))
        let db = CatalogStore(directory:root.appendingPathComponent("Copy review index"))
        func launch() -> ShelfModel {
            let model = ShelfModel(screen:Screen(),store:db,movies:root)
            model.boot()
            PreviewTests.wait { !model.busy }
            model.resumeReview()
            return model
        }
        let first = launch()
        first.openProject(project)
        PreviewTests.wait { !first.busy && !first.player.pendingSeek }
        precondition(first.alternate?.location == .copy)
        first.reviewDraft.trim = ClipRange(start:40,end:280)
        first.reviewDraft.changing = true
        first.reviewDraft.showNotes = true
        first.player.seek(680)
        let note = first.reviewNotes.first { $0.time == 680 }!.id
        first.reviewDraft.selectedNote = note
        var drained = false
        first.finishForQuit { drained = true }
        PreviewTests.wait { drained }
        precondition(first.archiveSaved)
        first.player.clear()
        let next = launch()
        precondition(!next.inReview && next.player.master == nil && !next.reviewDraft.changing)
        next.openProject(project)
        PreviewTests.wait { !next.busy && !next.player.pendingSeek }
        precondition(next.alternate?.location == .copy && next.player.point == 680)
        precondition(next.reviewDraft.changing && next.reviewDraft.trim == first.reviewDraft.trim)
        precondition(next.reviewDraft.selectedNote == note && next.reviewDraft.showNotes)
        precondition(next.take?.trim == take.trim)
        next.back()
        precondition(next.inReview && next.reviewDraft.changing && next.reviewDraft.trim == first.reviewDraft.trim)
        next.reviewDraft.changing = false
        next.back()
        precondition(next.index.review == nil)
        next.receive(folder.appendingPathComponent("Capture",isDirectory:true),open:true)
        PreviewTests.wait { !next.busy && !next.player.pendingSeek }
        precondition(next.alternate?.location == .copy && next.take?.document?.path == project.path)
        precondition(next.index.tapes.first?.takes.first?.path == take.path)
        let duplicate = next.take!.folder
        let originalName = next.screen.titleOnShelf?(take.id,take.folder)
        precondition(originalName != nil && next.screen.titleOnShelf?(take.id,duplicate) == nil)
        precondition(next.screen.nameOnShelf?(take.id,duplicate,"Copy label")?.contains("another copy") == true)
        precondition(next.screen.titleOnShelf?(take.id,take.folder) == originalName)
        let job = ReviewJob()
        next.rehearsalSeed = { _,_ in }
        next.rehearseExport(job,outcome:.cancelled)
        next.receive(take.folder)
        PreviewTests.wait { !next.busy }
        precondition(next.showingExport && next.alternate?.location == .copy)
        next.receive(take.folder,open:true)
        PreviewTests.wait { !next.busy && !next.player.pendingSeek }
        precondition(next.inReview && next.take?.path == take.path && next.alternate == nil)
        precondition(!next.showingExport && next.exportPage?.outcome == .cancelled)
        next.returnToReview(job)
        next.back()
        print("PASS Finder copy restored its own trim, note and playhead without changing the registered recording.")
    }

    static func exercise(_ screen: Screen,_ saved: ArchiveSession,_ folder: URL,_ root: URL) throws {
        let db = CatalogStore(directory:root.appendingPathComponent("Test library",isDirectory:true))
        let model = ShelfModel(screen:screen,store:db,movies:root)
        try render(model,"empty",780,580)
        model.boot()
        PreviewTests.wait { !model.busy }
        precondition(model.index.tapes.count == 1 && model.entries[saved.id]?.state == .review,model.notice ?? "Shelf not found")
        let tape = model.index.tapes[0]
        // Simulate unplugging and reconnecting a volume with the generated take.
        // Refresh in the open review must rebind the same player without creating a second card.
        let link = tape.takes[0]
        let originalFolder = link.recordingFolder
        let offline = root.appendingPathComponent("Away-"+UUID().uuidString,isDirectory:true)
        precondition(originalFolder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path)
        precondition(link.savedFolderPath == (originalFolder.path as NSString).abbreviatingWithTildeInPath)
        model.select(tape)
        PreviewTests.wait { model.player.available || model.player.message != nil }
        precondition(model.canEditRange)
        model.reviewDraft.trim = ClipRange(start:80,end:400)
        model.reviewDraft.changing = true
        try FileManager.default.moveItem(at:originalFolder,to:offline)
        model.refresh()
        PreviewTests.wait { !model.busy }
        precondition(model.results.allFoldersMissing && model.visible.count == 1)
        precondition(model.visible[0].takes[0].path == link.path && model.visible[0].label == tape.label)
        precondition(!model.canEditRange)
        model.saveRange()
        model.back()
        precondition(model.inReview && model.reviewDraft.changing && model.take?.trim == link.trim)
        try render(model,"offline-range",706,522,enhanced:true)
        model.cancelRange()
        model.back()
        precondition(!model.inReview && model.take?.trim == link.trim)
        print("PASS offline range remains editable on return or cancellable without changing the saved range.")
        model.select(model.visible[0])
        precondition(model.inReview && model.take?.id == saved.id && model.player.master == nil && !model.player.available)
        try FileManager.default.moveItem(at:offline,to:originalFolder)
        model.refresh()
        PreviewTests.wait { !model.busy }
        precondition(!model.results.allFoldersMissing && model.index.tapes.count == 1 && model.ready?.state == .review)
        PreviewTests.wait { model.player.available || model.player.message != nil }
        precondition(model.inReview && model.player.available && !model.player.running && model.take?.id == saved.id)
        model.back()
        print("PASS Refresh restores playback on the same tape after its recording folder returns.")
        var flagged = saved
        flagged.segments[0].damaged = 1
        flagged.segments[0].events.append(ArchiveEvent(atMS:542116,throughMS:542156,track:"Video",reason:"Incomplete frame",uncertain:false))
        let cue = ReviewCue(flagged)
        precondition(cue?.atMS == 542116 && cue?.leadIn == 540116)
        flagged.failure = "Storage issue"
        precondition(ReviewCue(flagged) == nil)
        precondition(ReviewCue(saved)?.leadIn == 0)
        print("PASS review prioritizes the incomplete picture and keeps file warnings distinct.")
        func inventory() throws -> [String] {
            try FileManager.default.subpathsOfDirectory(atPath:root.path).sorted()
        }
        model.search = "Another recording"
        model.filter = .missing
        precondition(model.visible.isEmpty)
        screen.showShelf = { [weak model] url in
            guard let url else { preconditionFailure("Expected a specific recording.") }
            model?.receive(url,open:true)
        }
        screen.reviewSavedRecording()
        PreviewTests.wait { !model.busy }
        screen.showShelf = nil
        precondition(model.inReview && model.index.tapes.count == 1 && model.search.isEmpty && model.filter == .all)
        let files = try inventory()
        precondition(model.current?.id == saved.tapeID && model.take?.id == saved.id && model.player.folder?.standardizedFileURL.path == folder.standardizedFileURL.path)
        PreviewTests.wait { model.player.available || model.player.message != nil }
        precondition(model.player.available && !model.player.running && model.player.tv == nil,model.player.message ?? "No local player")
        precondition(model.ready?.copy == nil && model.latest == nil)
        print("PASS Review in Archive cleared unrelated filters and opened the exact saved recording paused.")
        let decoder = model.player.master
        let prior = screen.titleOnShelf?(saved.id,folder)
        precondition(prior != nil && screen.nameOnShelf?(saved.id,folder,"   ") != nil)
        precondition(screen.nameOnShelf?(saved.id,folder,"Semester") == nil && screen.titleOnShelf?(saved.id,folder) == "Semester")
        let original = try ArchiveSession.read(folder)
        precondition(original.title == saved.title && screen.nameOnShelf?(saved.id,folder,prior!) == nil)
        print("PASS name after recording updates the shelf without touching the original manifest.")
        model.mark(name:"At the gap",at:680)
        precondition(model.take?.moments.first?.uncertain == true)
        try render(model,"review",972,715)
        try render(model,"minimum",706,522,enhanced:true)
        scrub(model.player)
        precondition(model.player.point == 480)
        guard let (shot,stamp) = model.player.still(), stamp == 480 else { throw ArchiveError("Missing selected frame.") }
        var checked = false
        Task {
            let source = try await shot.image()
            let result = try StillSource.png(source)
            let bitmap = NSBitmapImageRep(data:result)!
            precondition(bitmap.pixelsWide == 768 && bitmap.pixelsHigh == 576)
            checked = true
        }
        PreviewTests.wait { checked }
        print("PASS decoded an exact 480 ms PNG directly from the original.")
        model.player.muted = true
        model.player.play()
        PreviewTests.wait { model.player.point > 620 }
        precondition(screen.reviewAudio)
        model.player.pause()
        precondition(!screen.reviewAudio)
        model.player.seek(0)
        model.mark(name:"Öppning",at:0)
        let marks = RibbonNote.list(model.take!,saved)
        precondition(marks.contains { $0.time == 0 && $0.name == "Öppning" })
        model.reviewDraft.changing = true
        model.reviewDraft.trim = ClipRange(start:80,end:400)
        model.saveRange()
        precondition(!model.reviewDraft.changing)
        precondition(model.options(for:[model.take!],useEdits:true)[0].range == ClipRange(start:80,end:400))
        try render(model,"watch")
        try render(model,"watch-minimum",706,522)
        try render(model,"watch-large",706,522,enhanced:true)
        PreviewTests.wait { !model.player.pendingSeek }
        chapterPlayback(model)
        model.player.prepareTV(on:.loopback)
        PreviewTests.waitForInitialTVRoute(model.player)
        precondition(model.player.tvReady)
        model.player.externalPlaybackChanged(true)
        precondition(model.player.waitingForTVPlay)
        try render(model,"watch-airplay")
        try render(model,"watch-airplay-large",706,522,enhanced:true)
        model.player.externalPlaybackChanged(false)
        PreviewTests.wait { !model.player.pendingSeek }
        try PreviewTests.render(ArchiveAirPanel(player:model.player),as:"archive-airplay")
        let after = try inventory()
        let media = ["mkv","mp4","m4s","mov","wav","aac","ts","m3u8","pcm","yuv"]
        precondition(after.filter { media.contains(($0 as NSString).pathExtension) } ==
                     files.filter { media.contains(($0 as NSString).pathExtension) })
        for part in saved.segments {
            let paths = SegmentPaths(folder,part)
            let master = try LocalStore.hash(paths.master), packets = try LocalStore.hash(paths.journal)
            precondition(master == part.masterSHA256 && packets == part.indexSHA256)
        }
        print("PASS open, scrub, still, play, chapter preview and TV setup before any export. Original digests and media inventory unchanged.")
        let opened = model.take!
        let quote = try ExportSpace.check(opened,session:saved,folder:root,lossless:true,free:{ _ in 50_000_000_000 })
        precondition(quote.enough && quote.existing == nil && (quote.mkv?.movie ?? 0) > 0)
        let short = try ExportSpace.check(opened,session:saved,folder:root,lossless:true,free:{ _ in quote.minimum })
        let mp4 = try ExportSpace.check(opened,session:saved,folder:root,lossless:false,free:{ _ in ReviewOptions.minimumFree })
        precondition(!short.enough && !mp4.enough)
        let inspected = try inventory()
        precondition(inspected == after)
        let single = model.options(for:tape.takes,useEdits:false)
        model.makeMovie(single,options:ReviewOptions(destination:root))
        precondition(!screen.mayQuit() && !screen.canStart)
        let exporting = CaptureSpeech.current(screen)
        precondition(exporting.export == .working && !screen.canChangeInput)
        PreviewTests.wait { !model.busy }
        let spoken = CaptureSpeech.current(screen)
        precondition(spoken.change(from:exporting) == "MP4 export complete." && spoken.change(from:spoken) == nil)
        precondition(model.latest != nil && model.ready?.copy == model.latest,model.notice ?? "MP4 export unavailable")
        precondition(model.player.master === decoder && model.player.point == 480)
        // No export may replace the original player or reset its position.
        let viewing = model.latest!
        func finished(_ movie: URL, chapters: Int, cuts: Int, length: Int) throws {
            guard let page = model.exportPage, case .saved(let summary) = page.outcome else {
                throw ArchiveError(model.notice ?? "No export summary.")
            }
            precondition(model.showingExport && screen.exportJob == nil && !screen.libraryExport)
            precondition(page.power.closing?.stage == .published && page.power.closing?.percent == 100)
            precondition(summary.file == movie && summary.chapters == chapters && summary.cuts == cuts)
            let size = try movie.resourceValues(forKeys:[.fileSizeKey]).fileSize!
            precondition(summary.bytes == Int64(size) && size > 0 && summary.durationMS == length)
            if summary.lossless { try render(model,"exported-mkv",1060,784) }
            else if cuts == 0 { try render(model,"exported-real",1060,784) }
            else { try render(model,"exported-real-small",706,522,enhanced:true) }
            model.returnToReview(page.job)
            precondition(model.exportPage == nil && model.latest == nil && model.player.master === decoder)
            precondition(model.player.point == 480 && !model.player.running)
        }
        let timing: ReviewLog = try LocalStore.load(viewing.deletingPathExtension().appendingPathExtension("json"))
        try finished(viewing,chapters:0,cuts:0,length:timing.frames*20)
        let desk = model.reviewDraft.desk
        let base = model.take!
        let protected = TapeEdits.Omission(cut:ReviewedCut(startMS:0,endMS:120,reason:"manual"))
        precondition(!desk.edit(model) { $0.include(protected) })
        let cut = TapeEdits.Omission(cut:ReviewedCut(startMS:120,endMS:320,reason:"manual"))
        precondition(desk.edit(model) { $0.include(cut) })
        let chapter = ApprovedChapter(atMS:480,title:"Hemma igen")
        precondition(desk.edit(model) { try $0.approve(chapter) })
        let selected = model.take!
        precondition((try? MoviePreflight.request(base,current:selected,session:saved)) == nil)
        let request = try MoviePreflight.request(selected,current:model.take,session:saved)
        precondition(!request.range.trimmed && request.cuts == [cut.cut] && request.chapters == [chapter])
        let selection = try MoviePreflight.request(selected,current:model.take,session:saved,excerpt:selected.trim)
        precondition(selection.range == selected.trim && selection.cuts.isEmpty && selection.chapters.isEmpty)
        let invalid = ClipRange(start:selected.duration)
        precondition((try? MoviePreflight.request(selected,current:model.take,session:saved,excerpt:invalid)) == nil)
        let excerpt = model.options(for:[selected],useEdits:true)
        precondition(excerpt.count == 1 && excerpt[0].range == selected.trim && excerpt[0].range.trimmed)
        precondition(excerpt[0].cuts.isEmpty && excerpt[0].chapters.isEmpty)
        let persisted = try db.load()
        precondition(persisted.tapes[0].takes[0].edits == selected.edits)
        desk.page = .gaps
        try render(model,"watch-gaps-minimum",706,522,enhanced:true)
        desk.zoomed = true
        desk.page = .chapters
        try render(model,"watch-chapters",980,725,enhanced:true)
        try scanCovers(model,selected)
        model.makeMovie([request],options:ReviewOptions(destination:root))
        PreviewTests.wait { !model.busy }
        guard let derivative = model.latest, derivative != viewing else {
            throw ArchiveError(model.notice ?? "No edited export.")
        }
        let proof: ReviewLog = try LocalStore.load(derivative.deletingPathExtension().appendingPathExtension("json"))
        precondition(proof.reviewedCuts == [cut.cut] && proof.chapters?.first?.movieMS == 280)
        precondition(model.ready?.copy == viewing && model.player.master === decoder && model.player.available)
        precondition(CatalogStore.playbackLog(derivative,for:saved) == nil)
        try finished(derivative,chapters:2,cuts:1,length:proof.frames*20)
        precondition(desk.page == .chapters && desk.zoomed)
        let lossless = try MKVExport(clip:model.take!,session:saved)
        model.makeMKV(lossless,replacing:nil)
        PreviewTests.wait { !model.busy }
        precondition(CaptureSpeech.current(screen).change(from:exporting) == "MKV export complete.")
        try finished(lossless.destination,chapters:lossless.markers.count,cuts:0,length:lossless.duration)
        precondition(model.take?.lastExport?.chapters == lossless.markers)
        let replace = try ExportSpace.check(model.take!,session:saved,folder:root,lossless:true)
        let identity = try lossless.existing()
        precondition(identity != nil && replace.existing == identity && replace.mkv?.movie == quote.mkv?.movie)
        let digest = try LocalStore.hash(lossless.destination)
        // Refusing a replacement must leave the saved copy intact and
        // offer no file actions for the failed attempt.
        model.makeMKV(lossless,replacing:nil)
        PreviewTests.wait { !model.busy }
        guard let failed = model.exportPage, case .failed = failed.outcome else {
            throw ArchiveError("Missing explanation for an existing MKV.")
        }
        precondition(CaptureSpeech.current(screen).change(from:exporting)?.hasPrefix("Export failed.") == true)
        let unchanged = try LocalStore.hash(lossless.destination)
        precondition(digest == unchanged && model.latest == nil && failed.power.closing?.stage != .published)
        model.returnToReview(failed.job)
        let copies = try inventory().filter { $0.hasSuffix(".mp4") }
        model.makeMovie(single,options:ReviewOptions(destination:root))
        let cancelled = screen.exportJob!
        cancelled.cancel()
        PreviewTests.wait { !model.busy }
        let remaining = try inventory().filter { $0.hasSuffix(".mp4") }
        precondition(model.exportPage?.outcome == .cancelled && model.latest == nil && Set(copies) == Set(remaining))
        precondition(CaptureSpeech.current(screen).change(from:exporting)?.hasPrefix("Export cancelled.") == true)
        model.returnToReview(cancelled)
        precondition(model.exportPage == nil && model.player.master === decoder && model.player.point == 480)
        print("PASS refused replacement and cancelled MP4 showed distinct results. The existing movies stayed intact.")
        print("PASS saved MP4 and MKV summaries include verified size, duration and chapter count. Same paused playhead on return.")
        desk.undo(model)
        desk.undo(model)
        precondition(model.take?.edits == base.edits)
        model.latest = viewing
        print("PASS edited MP4 remaps source chapter, rejects stale choices, protects marks and preserves full playback.")
        // Preserve the draft without approving a new range or resuming audio.
        model.reviewDraft.changing = true
        let draft = ClipRange(start:120,end:400)
        model.reviewDraft.trim = draft
        model.player.seek(480)
        model.player.audio = .stereo
        model.picks = [saved.id]
        model.search = "Hemma"
        model.filter = .stars
        var drained = false
        model.finishForQuit { drained = true }
        PreviewTests.wait { drained }
        precondition(model.archiveSaved && model.index.review?.time == 480)
        let suite = "TapeShelf.Layout."+UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let setup = StudioState(library:model)
        setup.instrument = .audio
        setup.expanded = true
        setup.chapter = .watch
        setup.camera = .canon
        let previous = (screen.wide,screen.air.stereo,screen.air.sound)
        screen.wide = true
        screen.air.stereo = true
        screen.air.sound = false
        setup.saveLayout(to:defaults)
        (screen.wide,screen.air.stereo,screen.air.sound) = previous
        let restored = ShelfModel(screen:Screen(),store:db,movies:root)
        let studio = StudioState(library:restored)
        studio.restoreLayout(from:defaults)
        precondition(studio.page == .live && studio.instrument == .audio && studio.expanded)
        precondition(studio.chapter == .watch && studio.camera == .canon && restored.player.wide)
        precondition(studio.screen.air.stereo && !studio.screen.air.sound && studio.screen.air.phase == .off)
        precondition(!studio.screen.hasCapture && !studio.screen.listening && !studio.screen.airPreparing)
        restored.boot()
        PreviewTests.wait { !restored.busy }
        precondition(!restored.inReview && restored.player.master == nil)
        precondition(restored.search == "Hemma" && restored.filter == .stars)
        print("PASS restored search, filter, Guide and display settings without starting recording, monitoring or AirPlay.")
        precondition(studio.select(.archive))
        PreviewTests.wait { !restored.player.pendingSeek }
        precondition(restored.inReview && restored.player.master?.current?.sourceMS == 480)
        precondition(!restored.player.running && restored.player.tv == nil && restored.player.audio == .stereo)
        precondition(restored.reviewDraft.changing && restored.reviewDraft.trim == draft && restored.reviewDraft.desk.zoomed)
        precondition(!restored.canPlanRecording)
        restored.capture(again:true)
        precondition(!restored.screen.archiveWindow && restored.reviewDraft.trim == draft)
        precondition(restored.take?.trim == ClipRange(start:80,end:400) && restored.picks == [saved.id])
        restored.back()
        precondition(restored.inReview && restored.reviewDraft.changing && restored.reviewDraft.trim == draft)
        restored.receive(folder,open:true)
        precondition(!restored.busy && restored.reviewDraft.trim == draft && restored.notice?.contains("range") == true)
        restored.reviewDraft.changing = false
        restored.back()
        precondition(restored.index.review == nil)
        print("PASS quit and reopen restores the paused original and unsaved range, leaving the approved edit intact.")
        model.search = ""
        model.filter = .all
        model.reviewDraft.changing = false
        model.capture(again:true)
        precondition(!model.canPlanRecording && screen.archiveWindow && screen.nextTape == saved.tapeID && !screen.hasCapture)
        screen.captureTitle = "Another clip"
        precondition(screen.choice.tapeName == tape.label.name && screen.nextTape == saved.tapeID)
        screen.cancelSetup()
        model.capture(again:false)
        precondition(screen.archiveWindow && screen.nextTape == nil && screen.captureTitle == "")
        screen.cancelSetup()
        model.back()
        precondition(model.player.folder == nil && model.player.master == nil && !model.player.available && !model.inReview)
        precondition(model.persist())
        let reopened = try db.load()
        precondition(reopened.review == nil)
        try resumeCopy(reopened.tapes[0].takes[0],root:root)
        precondition(reopened.selected == saved.tapeID && reopened.tapes[0].takes[0].moments.count == 2)
        precondition(reopened.tapes[0].takes[0].trim == ClipRange(start:80,end:400))
        let check = try ArchiveSession.read(folder)
        precondition(check.mediaKey == saved.mediaKey && check.moments.count == saved.moments.count)
        let movie = model.latest!
        var damaged = try Data(contentsOf:movie)
        damaged[damaged.endIndex-1] ^= 1
        try LocalStore.save(damaged,to:movie)
        model.select(tape)
        PreviewTests.wait { model.player.message != nil || model.player.available }
        precondition(model.player.message == nil && model.player.available && model.player.tv == nil)
        model.player.seek(480)
        PreviewTests.wait { !model.player.pendingSeek }
        precondition(model.player.master?.current?.sourceMS == 480)
        let excerpts = root.appendingPathComponent("Excerpts",isDirectory:true)
        try FileManager.default.createDirectory(at:excerpts,withIntermediateDirectories:true)
        model.makeMovie(model.options(for:[model.take!],useEdits:true),options:ReviewOptions(destination:excerpts))
        let job = screen.exportJob!
        model.returnToReview(job)
        model.back()
        precondition(!model.inReview && model.player.master == nil && model.exportPage?.job === job)
        PreviewTests.wait { !model.busy }
        guard let page = model.exportPage, page.minimized, case let .saved(result) = page.outcome else {
            throw ArchiveError(model.notice ?? "Missing result on the shelf.")
        }
        precondition(result.durationMS == 320 && result.file == model.latest && screen.exportJob == nil)
        precondition(FileManager.default.fileExists(atPath:result.file.path) && !page.rehearsal)
        try render(model,"finished-on-shelf",706,522,enhanced:true)
        model.showExport(job)
        precondition(model.showingExport && model.exportReturnTitle == "Back to Archive")
        model.returnToReview(job)
        precondition(!model.inReview && model.exportPage == nil && model.latest == nil)
        print("PASS 320 ms range MP4 completed from the originals after leaving Review. Shelf summary reopened and closed.")
        print("PASS a damaged export has no effect on original playback.")
        // The saved moment is beyond the exported range and touches a signal
        // gap. Search must open the original, keeping the uncertainty visible.
        model.search = "At the gap"
        precondition(model.visible.count == 1)
        model.openResult(model.visible[0])
        PreviewTests.wait { !model.player.pendingSeek }
        guard let mark = model.take?.moments.first(where:{ $0.name == "At the gap" }) else {
            throw ArchiveError("Missing saved search result.")
        }
        precondition(model.inReview && model.take?.id == saved.id && model.player.available && !model.player.running)
        precondition(model.player.folder?.standardizedFileURL.path == folder.standardizedFileURL.path)
        precondition(model.player.point == 680 && mark.uncertain && model.reviewDraft.selectedNote == mark.id.uuidString)
        let detail = model.reviewNotes.first { $0.savedID == mark.id }?.detail ?? ""
        precondition(detail.contains("uncertain") || detail.contains("check picture"))
        model.back()
        precondition(model.search == "At the gap")
        model.search = ""
        print("PASS search found the uncertain moment at 680 ms on the paused original beyond the exported range.")
        print("PASS native archive, unplayed until Play, local silent fixture, direct seeking, sound handoff, two marks, range and repeated capture setup without starting USB.")
        let titles = ["Sommar i skärgården","Första skoldagen","Midsommar","Året vi flyttade","Vinterlov","Klassresan till Malmö", "Nyår hos mormor", "An unusually long handwritten title with many people and places", "家族で過ごす夏", "Зимние каникулы", "Bröllopet","E-180"]
        for n in 0..<124 {
            var next = saved
            next.tapeID = UUID()
            next.id = UUID()
            next.title = titles[n % titles.count]
            next.created = saved.created.addingTimeInterval(-Double(n+1)*3600)
            let idx = model.index.tapes.count
            try model.index.include(next,at:folder)
            if n%4 == 2 { model.index.tapes[idx].label.format = .compact }
            if n%3 != 1 { model.index.tapes[idx].label.filmed = String(1985+n%18) }
            let state: TakeState = n%7 == 0 ? .missing : n%11 == 0 ? .review : .ready
            model.entries[next.id] = ShelfEntry(state:state,session:next)
        }
        for style in ShelfStyle.allCases {
            model.index.style = style
            precondition(model.index.selected == tape.id && model.visible.count == 125)
            try render(model,style.rawValue)
            try render(model,style.rawValue+"-narrow",706,522,enhanced:true)
        }
        model.index.groupEras = true
        model.filter = .needs
        try render(model,"issues")
        model.search = "不存在"
        try render(model,"zero",728,540)
        print("PASS offscreen archive empty, single, 125 multilingual tapes, three layouts at two widths, search and issue filters.")
    }
}
