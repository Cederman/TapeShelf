// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor enum ArchiveTests {
    // Exercise the real, muted local decoder. The layout rehearsal uses a
    // synthetic timeline and cannot catch excessive AVPlayer work on drag.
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
        let ms = source.player.currentTime().seconds * 1000
        precondition(abs(ms-480) < 1 && !source.running)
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
        precondition(abs(source.player.currentTime().seconds * 1000-240) < 1)
        source.rejectNextSeek = true
        source.seek(540)
        PreviewTests.wait { !source.pendingSeek }
        precondition(source.point == 240 && source.auditionIssue != nil && source.still()?.1 == 240)
        source.seek(740)
        source.seek(480)
        source.play()
        precondition(source.running && source.player.rate == 0)
        source.pause()
        PreviewTests.wait { !source.pendingSeek }
        precondition(!source.running && source.player.rate == 0 && source.point == 480)
        precondition(abs(source.player.currentTime().seconds * 1000-480) < 1)
        precondition(source.auditionIssue == nil)
        print("PASS immediate cursor, one queued target while decoding, failed seek rolled back, pending Play cancelled.")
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
        model.select(tape)
        precondition(model.current?.id == saved.tapeID && model.take?.id == saved.id && model.player.url == nil)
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
        let single = model.options(for:tape.takes,useEdits:false)
        model.makeMovie(single,options:ReviewOptions(destination:root))
        precondition(!screen.mayQuit() && !screen.canStart)
        PreviewTests.wait { !model.busy }
        precondition(model.latest != nil && model.ready?.copy == model.latest,model.notice ?? "Review copy unavailable")
        PreviewTests.wait { model.player.available || model.player.message != nil }
        precondition(model.player.available && !model.player.running,model.player.message ?? "No local player")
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
        print("PASS decoded an exact 480 ms PNG from a verified viewing copy.")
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
        model.player.externalPlaybackChanged(true)
        try render(model,"watch-airplay")
        try render(model,"watch-airplay-large",706,522,enhanced:true)
        model.player.externalPlaybackChanged(false)
        // A shorter export must never become the source player. This also
        // exercises the live shelf persistence, distinct from the inert lab.
        let viewing = model.latest!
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
        precondition(model.ready?.copy == viewing && model.player.url == viewing && model.player.available)
        precondition(CatalogStore.playbackLog(derivative,for:saved) == nil)
        desk.undo(model)
        desk.undo(model)
        precondition(model.take?.edits == base.edits)
        model.latest = viewing
        print("PASS edited MP4 remaps source chapter, rejects stale choices, protects marks and preserves full playback.")
        model.capture(again:true)
        precondition(screen.archiveWindow && screen.nextTape == saved.tapeID && !screen.hasCapture)
        screen.archiveWindow = false
        model.capture(again:false)
        precondition(screen.archiveWindow && screen.nextTape == nil && screen.captureTitle == "")
        screen.archiveWindow = false
        model.back()
        precondition(model.player.url == nil && !model.player.available && !model.inReview)
        model.persist()
        let reopened = try db.load()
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
        precondition(model.player.message?.contains("changed after export") == true && !model.player.available)
        model.back()
        model.latest = nil
        print("PASS wrong content with identical MP4 size rejected before playback.")
        print("PASS native archive, unplayed until Play, local silent fixture, AVPlayer seek, sound handoff, two marks, range and repeated capture setup without starting USB.")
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
