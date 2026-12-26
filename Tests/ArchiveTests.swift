// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor enum ArchiveTests {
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
        precondition(next.index.review == nil)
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
        let files = try inventory()
        model.select(tape)
        precondition(model.current?.id == saved.tapeID && model.take?.id == saved.id && model.player.folder?.standardizedFileURL.path == folder.standardizedFileURL.path)
        PreviewTests.wait { model.player.available || model.player.message != nil }
        precondition(model.player.available && !model.player.running && model.player.tv == nil,model.player.message ?? "No local player")
        precondition(model.ready?.copy == nil && model.latest == nil)
        let decoder = model.player.master
        let prior = screen.titleOnShelf?(saved.id)
        precondition(prior != nil && screen.nameOnShelf?(saved.id,"   ") != nil)
        precondition(screen.nameOnShelf?(saved.id,"Semester") == nil && screen.titleOnShelf?(saved.id) == "Semester")
        let original = try ArchiveSession.read(folder)
        precondition(original.title == saved.title && screen.nameOnShelf?(saved.id,prior!) == nil)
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
        precondition(model.change { book in try book.edit(saved.id) { $0.trim = ClipRange(start:80,end:400) } })
        precondition(model.options(for:[model.take!],useEdits:true)[0].range == ClipRange(start:80,end:400))
        try render(model,"watch")
        try render(model,"watch-minimum",706,522)
        try render(model,"watch-large",706,522,enhanced:true)
        PreviewTests.wait { !model.player.pendingSeek }
        model.player.previewChapter(atMS:480)
        PreviewTests.wait { !model.player.auditioning && !model.player.pendingSeek }
        precondition(model.player.point == 480 && model.player.master?.current?.stamp == 480)
        precondition(model.player.auditionIssue == nil && !screen.reviewAudio)
        model.player.prepareTV(on:.loopback)
        PreviewTests.wait { model.player.tvReady || model.player.tvIssue != nil }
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
        let single = model.options(for:tape.takes,useEdits:false)
        model.makeMovie(single,options:ReviewOptions(destination:root))
        precondition(!screen.mayQuit() && !screen.canStart)
        PreviewTests.wait { !model.busy }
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
        let persisted = try db.load()
        precondition(persisted.tapes[0].takes[0].edits == selected.edits)
        desk.page = .gaps
        try render(model,"watch-gaps-minimum",706,522,enhanced:true)
        desk.zoomed = true
        desk.page = .chapters
        try render(model,"watch-chapters",980,725,enhanced:true)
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
        try finished(lossless.destination,chapters:lossless.markers.count,cuts:0,length:lossless.duration)
        precondition(model.take?.lastExport?.chapters == lossless.markers)
        let digest = try LocalStore.hash(lossless.destination)
        // Refusing a replacement must leave the saved copy intact and
        // offer no file actions for the failed attempt.
        model.makeMKV(lossless,replacing:nil)
        PreviewTests.wait { !model.busy }
        guard let failed = model.exportPage, case .failed = failed.outcome else {
            throw ArchiveError("Missing explanation for an existing MKV.")
        }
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
        precondition(restored.take?.trim == ClipRange(start:80,end:400) && restored.picks == [saved.id])
        restored.back()
        precondition(restored.index.review == nil)
        print("PASS quit and reopen restores the paused original and unsaved range, leaving the approved edit intact.")
        model.search = ""
        model.filter = .all
        model.capture(again:true)
        precondition(screen.archiveWindow && screen.nextTape == saved.tapeID && !screen.hasCapture)
        screen.archiveWindow = false
        model.capture(again:false)
        precondition(screen.archiveWindow && screen.nextTape == nil && screen.captureTitle == "")
        screen.archiveWindow = false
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
        model.back()
        model.latest = nil
        print("PASS a damaged export has no effect on original playback.")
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
