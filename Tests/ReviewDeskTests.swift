// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// Rehearse a 92 s tape with one idle interval and a dark ending. Illustrations
// are restricted to this opt-in test process. Production uses master pixels.
@MainActor enum ReviewDeskTests {
    private static func still(_ artwork: ArchivePainting,_ phase: Int) -> [UInt8] {
        let c = CGContext(data:nil,width:160,height:120,bitsPerComponent:8,bytesPerRow:160*4,
                          space:CGColorSpace(name:CGColorSpace.sRGB)!,
                          bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        let image = artwork.image!.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        let width = max(160,Int(120*CGFloat(image.width)/CGFloat(image.height)))
        c.draw(image,in:CGRect(x:-(width-160)*phase/4,y:0,width:width,height:120))
        let p = c.data!.assumingMemoryBound(to:UInt8.self)
        var rgb = [UInt8]()
        for i in stride(from:0,to:160*120*4,by:4) { rgb += [p[i],p[i+1],p[i+2]] }
        return rgb
    }

    private static let tiles: [TapeThumbnail] = {
        let idle = Array(repeating:[UInt8]([12,32,139]),count:160*120).flatMap { $0 }
        let dark = [UInt8](repeating:9,count:160*120*3)
        let shots = [ArchivePainting.lake,.desk,.room].map { art in (0...4).map { still(art,$0) } }
        return (0..<92).map { i in
            let bytes: [UInt8]
            switch i {
            case 0..<21: bytes = shots[0][i/5]
            case 21..<42: bytes = idle
            case 42..<64: bytes = shots[1][(i-42)/5]
            case 64..<80: bytes = shots[2][(i-64)/4]
            default: bytes = dark
            }
            return TapeThumbnail(atMS:i*1000+480,rgb:bytes)
        }
    }()

    static func seed(_ desk: ReviewDesk, _ clip: TakeLink) {
        guard clip.title == "Sommar i skärgården 1" else { return }
        desk.fixture = true
        var rows = [TapeSample]()
        for i in 0..<92 {
            let kind: TapeSample.Kind = (21..<42).contains(i) ? .idle : i >= 80 ? .dark : (69..<74).contains(i) ? .unknown : .program
            let active = kind == .program
            let dB = active ? -12-Double((i*17)%30) : -61
            rows.append(TapeSample(startMS:i*1000,endMS:(i+1)*1000,kind:kind,rmsDB:dB-6,peakDB:dB,
                                   motion:active ? 3+Double((i*7)%16) : 0))
        }
        let activity = TapeActivity(durationMS:clip.duration,samples:rows,bookmarks:[14_160,48_800])
        desk.activity = activity
        desk.film = tiles
        desk.suggestions = TapeScenes.identify(frames:[],activity:activity,durationMS:clip.duration)
        desk.suggestions.append(TapeChapter(atMS:64_000,kind:.scene,strength:0.84,
                                           detail:"A sustained change in colour and framing."))
    }

    static func exportScreen(_ model: ShelfModel) throws {
        let job = ReviewJob()
        var scene: ReviewBackdrop { ReviewBackdrop(progress:job.progress) }
        for stage in [MovieProgress.Stage.checkSource,.copy,.validate] {
            job.update(stage,3,4,"Checking",lossless:true)
            let pass = job.progress.pass
            let shot = try InterfaceTests.render(scene,as:"tv-\(pass)",width:539,height:422)
            // Sample the painted screen, with one point well inside each
            // fill and one past the active head. A glow leaking into the
            // next row used to erase the gold and mint bars.
            for (i,y) in [161,179,196].enumerated() {
                func lit(_ x: Int) -> Bool {
                    let color = shot.colorAt(x:x*shot.pixelsWide/539,y:y*shot.pixelsHigh/422)!.usingColorSpace(.sRGB)!
                    let r = color.redComponent, g = color.greenComponent, b = color.blueComponent
                    switch i {
                    case 0: return r > 0.7 && r > g+0.12
                    case 1: return r > 0.68 && g > 0.6 && r > b+0.12
                    default: return g > 0.64 && b > 0.57 && g > r+0.12
                    }
                }
                precondition(lit(360) == (i < pass) && lit(411) == (i+1 < pass),
                             "Unexpected TV stripe \(i+1) during export pass \(pass).")
            }
        }
        try InterfaceTests.render(scene,as:"tv-high",width:360,height:202,enhanced:true)
        try InterfaceTests.render(scene,as:"tv-tall",width:360,height:575)
        try InterfaceTests.render(scene,as:"tv-wide",width:800,height:210)
        let closeUp = scene.frame(width:1536,height:1024).offset(x:-244,y:80)
        try InterfaceTests.render(closeUp,as:"tv-detail",width:500,height:382)
        job.update(.checkSource,39,80,"Checking part 40 of 77",lossless:true)
        let narrow = ReviewRoom(model:model,clip:model.take!,message:nil,height:264,job:job)
        try InterfaceTests.render(ExportMeter(value:job.progress).padding().background(Paper.recess),
                                  as:"mkv-meter",width:590,height:85)
        try InterfaceTests.render(ExportMeter(value:job.progress).padding().background(Paper.recess),
                                  as:"mkv-meter-large",width:412,height:95,enhanced:true)
        try InterfaceTests.render(narrow,as:"tv-narrow",width:380,height:264,enhanced:true)
        job.update(.validate,56,80,"Checking sound",lossless:true)
        print("PASS separate red, gold and mint fills on the illustrated TV through all three export passes.")
        for (tag,w,h) in [("tall",360.0,575.0),("high",360,202),("standard",539,422)] {
            let room = ReviewRoom(model:model,clip:model.take!,message:nil,height:h,job:job)
            try InterfaceTests.render(room,as:"tv-caption-"+tag,width:w,height:h,enhanced:tag=="high")
        }
        job.update(.decode,61_200,87_400,"Picture & sound")
        try InterfaceTests.render(narrow,as:"tv-mp4",width:380,height:264,enhanced:true)
    }

    private static func chapterScreens(_ model: ShelfModel, _ desk: ReviewDesk) throws {
        let clip = model.take!, prior = model.index, entry = model.ready
        let position = model.player.point, chapter = desk.chapterID
        let activity = desk.activity, film = desk.film, previousPair = desk.pair
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false)
        defer {
            try? FileManager.default.removeItem(at:folder)
            desk.pair = previousPair
            model.index = prior
            model.entries[clip.id] = entry
            model.latest = nil
            desk.fixture = true
            desk.film = film
            desk.activity = activity
            desk.chapterID = chapter
            model.player.load(clip:clip.id,folder:nil,duration:clip.duration,session:nil)
            model.player.seek(position)
        }
        func pair(_ name: String) throws {
            try InterfaceTests.render(ArchiveView(model:model),as:"chapter-"+name,width:1060,height:784)
            try InterfaceTests.render(ArchiveView(model:model),as:"chapter-"+name+"-large",width:706,height:522,enhanced:true)
        }
        // No buttons are invoked on these offscreen synthetic cards.
        desk.fixture = false
        desk.pair = [62,66].map { TapeThumbnail(atMS:$0*1000,rgb:film[$0].rgb) }
        try model.index.edit(clip.id) { $0.path = folder.path }
        try pair("edited")
        try InterfaceTests.render(ArchiveView(model:model),as:"chapter-medium",width:816,height:690)
        let markers = try MKVMarker.snapshot(clip.edits.chapters,origin:0,end:clip.duration)
        try model.index.edit(clip.id) { $0.lastExport = .init(chapters:markers) }
        // Only file presence is read by this screen. MKVTests checks the contents.
        let movie = model.take!.mkv
        try Data().write(to:movie,options:.withoutOverwriting)
        model.latest = movie
        try pair("mkv")
        model.latest = nil
        var renamed = clip.edits
        renamed.chapters[0].title = "Vid bryggan i skärgården"
        try model.index.edit(clip.id) { $0.decisions = renamed }
        try pair("stale")
        try FileManager.default.removeItem(at:movie)
        desk.activity = nil
        desk.film = []
        model.entries[clip.id] = ShelfEntry(state:.missing)
        try pair("missing")
        model.entries[clip.id] = entry
        desk.fixture = true
        let duration = 10_800_000
        var many = TapeEdits()
        many.chapters = (1...539).map { ApprovedChapter(atMS:$0*20_000,title:"Chapter \($0)") }
        try model.index.edit(clip.id) {
            $0.duration = duration
            $0.decisions = many
            $0.lastExport = nil
        }
        desk.film = many.chapters.enumerated().map { i,c in TapeThumbnail(atMS:c.atMS+480,rgb:film[(i*18)%film.count].rgb) }
        model.player.load(clip:clip.id,folder:nil,duration:duration,session:nil)
        let rows = desk.chapters(model.take!.edits)
        precondition(rows.count == 539)
        desk.chapterID = rows.first!.id
        try pair("long")
        var detected = many
        detected.chapters = many.chapters.map { chapter in
            var value = chapter
            value.suggestedMS = chapter.atMS
            value.automatic = true
            return value
        }
        try model.index.edit(clip.id) { $0.decisions = detected }
        desk.chapterID = "hint-10780000"
        try pair("detected")
        try model.index.edit(clip.id) { $0.decisions = many }
        let step = { (delta: Int) in desk.step(delta,in:model) }
        desk.chapterID = rows.last!.id
        step(-1)
        precondition(desk.chapterID == rows[537].id && model.player.point == 10_760_000)
        step(-1)
        precondition(desk.chapterID == rows[536].id && model.player.point == 10_740_000)
        step(1)
        step(1)
        step(1)
        precondition(desk.selectedChapter(rows)?.atMS == 10_780_000 && desk.focus?.id == rows.last!.id)
        print("PASS MKV receipt, stale and missing projects, 539 chapters in a three-hour review at both text sizes.")
    }

    // Reproduce clearing a title in the native field editor. Keep the
    // window offscreen so the test never takes keyboard focus from the Mac.
    private static func undoTyping(_ model: ShelfModel, _ desk: ReviewDesk) {
        let plan = model.take!.edits
        let undoCount = desk.changes.count
        let name = ChapterName(model:model,desk:desk,rows:desk.chapters(plan),index:1,enabled:true)
        let host = NSHostingView(rootView:name.frame(width:240,height:28))
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:240,height:28),
                              styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func title(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField { return field }
            return view.subviews.lazy.compactMap { title(in:$0) }.first
        }
        guard let field = title(in:host), window.makeFirstResponder(field),
              let editor = field.currentEditor() as? NSTextView else { fatalError("Missing chapter editor") }
        editor.selectAll(nil)
        editor.deleteBackward(nil)
        precondition(editor.string.isEmpty && desk.pendingName?.text == "")
        precondition(editor.undoManager?.canUndo == true)
        editor.undoManager?.undo()
        precondition(editor.string == plan.chapters[1].title)
        window.makeFirstResponder(nil)
        precondition(model.take!.edits == plan && desk.changes.count == undoCount && desk.pendingName == nil)
        print("PASS clearing and undoing a title in the field editor keeps every chapter and the previous trim.")
    }

    static func run(_ model: ShelfModel) throws {
        try exportScreen(model)
        let draft = model.reviewDraft
        let desk = draft.desk
        let prior = model.take!
        precondition(desk.fixture && desk.gaps(prior.edits).count == 2 && desk.suggestions.count == 2)
        precondition(desk.sceneSearchResult == nil)
        let scan = ReviewDesk()
        precondition(scan.sceneSearchResult == nil)
        scan.analyzed = true
        precondition(scan.sceneSearchResult == "No scene suggestions found")
        precondition(desk.currentSuggestions(for:prior).count == 1)
        precondition(!desk.trace(for:0..<92_000).bins.isEmpty)
        let first = desk.gaps(prior.edits)[0].candidate!
        model.player.seek(19_000)
        desk.page = .gaps
        try InterfaceTests.render(ArchiveView(model:model),as:"gaps",width:1060,height:784)
        try InterfaceTests.render(ArchiveView(model:model),as:"gaps-large",width:706,height:522,enhanced:true)
        precondition(desk.edit(model) { $0.keep(first) })
        precondition(desk.savedEdit(for:prior)?.title == "Section kept")
        precondition(desk.currentSuggestions(for:model.take!).isEmpty)
        desk.undo(model)
        precondition(desk.savedEdit(for:prior)?.title == "Change undone" && !desk.canUndo(prior))
        let proposed = desk.currentSuggestions(for:model.take!).first!
        precondition(proposed.cut.startMS == 22_000 && proposed.cut.endMS == 41_000)
        precondition(desk.edit(model) { $0.include(proposed) })
        let receipt = desk.savedEdit(for:prior)
        precondition(receipt?.page == .gaps && desk.canUndo(prior))
        precondition(SavedReviewEdit.omitted(by:model.take!.edits,duration:prior.duration) == 19_000)
        precondition(desk.edit(model) { $0.include(proposed) })
        precondition(desk.savedEdit(for:prior) == receipt && desk.changes.count == 1)
        let bad = TapeEdits.Omission(cut:ReviewedCut(startMS:48_000,endMS:49_000,reason:"manual"))
        precondition(!desk.edit(model) { $0.include(bad) })
        precondition(desk.savedEdit(for:prior) == receipt)
        precondition(desk.issue != nil && model.take?.edits.cuts.count == 1)
        desk.issue = nil
        try InterfaceTests.render(ArchiveView(model:model),as:"cut",width:1060,height:784)
        desk.page = .chapters
        desk.analyzed = false
        try InterfaceTests.render(ArchiveView(model:model),as:"chapter-empty",width:1060,height:784)
        try InterfaceTests.render(ArchiveView(model:model),as:"chapter-empty-large",width:706,height:522,enhanced:true)
        desk.applyScenes(desk.suggestions,model:model)
        precondition(desk.sceneSearchResult == "2 scene suggestions found")
        precondition(desk.changes.count == 1, "The trim should be the only Undo entry.")
        desk.chapterID = "hint-64000"
        model.player.seek(64_000)
        try InterfaceTests.render(ArchiveView(model:model),as:"chapters",width:1060,height:784)
        try InterfaceTests.render(ArchiveView(model:model),as:"chapters-large",width:706,height:522,enhanced:true)
        let found = model.take!.edits.chapters
        precondition(found.map(\.title) == ["Chapter 1","Chapter 2"])
        precondition(found.allSatisfy(\.isAutomatic))
        undoTyping(model,desk)
        desk.pendingName = (found[1].id,"Kväll hemma")
        precondition(desk.saveName(model))
        // A slow rescan can finish while a saved title is being edited.
        desk.pendingName = (found[1].id,"")
        desk.applyScenes(desk.suggestions,model:model)
        precondition(desk.pendingName?.text == "" && model.take!.edits.chapters[1].title == "Kväll hemma")
        desk.pendingName = nil
        try autoreleasepool { try chapterScreens(model,desk) }
        desk.removeDetected(model)
        desk.applyScenes(desk.suggestions,model:model)
        precondition(model.take!.edits.chapters.map(\.title) == ["Kväll hemma"])
        desk.undo(model)
        precondition(desk.focus?.id == "hint-64000" && model.take!.edits.chapters.count == 2)
        desk.undo(model)
        precondition(model.take!.edits.chapters == found && desk.changes.count == 1)
        desk.removeChapter(ChapterChoice(approval:found[1]),model:model)
        precondition(model.take!.edits.chapters == [found[0]])
        desk.undo(model)
        precondition(model.take!.edits.chapters == found)
        desk.removeDetected(model)
        precondition(model.take!.edits.chapters.isEmpty && model.take!.edits.dismissed == [42_000,64_000])
        let chapter = ApprovedChapter(atMS:64_000,title:"Kväll hemma",suggestedMS:64_000)
        precondition(Paper.clock(64_000) == "1:04" && Paper.clock(92_000) == "1:32")
        precondition(Paper.clock(7_231_560,precise:true) == "2:00:31.560")
        precondition(PositionRail.rounded(82.1,in:0...3_600_000,increment:40) == 80)
        precondition(PositionRail.rounded(60,in:0...3_600_000,increment:40) == 80)
        precondition(PositionRail.rounded(-20,in:0...200,increment:40) == 0)
        precondition(PositionRail.rounded(330,in:0...200,increment:40) == 200)
        precondition(PositionRail.rounded(-12.4,in:-128...127,increment:1) == -12)
        try InterfaceTests.render(ChapterEditor(desk:desk,model:model,clip:prior,chapter:chapter,playhead:0),
                                  as:"chapter-dialog",width:492,height:410)
        precondition(desk.edit(model) { try $0.approve(chapter) })
        precondition(desk.savedEdit(for:prior)?.page == .chapters)
        let plan = try MoviePreflight(model.take!,captured:[14_160,48_800])
        precondition(plan.length == 73_000 && plan.chapters.first?.movieMS == 45_000 && plan.opening)
        precondition((try? MoviePreflight(model.take!,captured:[30_000])) == nil)
        try InterfaceTests.render(ReviewedMovieSheet(model:model,clip:model.take!),as:"edited-export",width:530,height:530)
        desk.zoomed = true
        desk.centerMS = model.player.point
        try InterfaceTests.render(ArchiveView(model:model),as:"chapter-zoom",width:706,height:522,enhanced:true)
        desk.undo(model)
        precondition(model.take!.edits.chapters.isEmpty && model.take!.edits.cuts.count == 1)
        desk.undo(model)
        precondition(model.take!.edits.chapters == found)
        desk.undo(model)
        desk.undo(model)
        precondition(model.take!.edits.cuts.isEmpty && model.take!.edits.chapters == found && desk.changes.isEmpty)
        try model.index.edit(prior.id) { $0.decisions = prior.decisions }
        desk.page = .notes
        desk.zoomed = false
        draft.changing = true
        try InterfaceTests.render(ArchiveView(model:model),as:"range-large",width:706,height:522,enhanced:true)
        draft.changing = false
        print("PASS Find Scenes survives Undo. Rename, remove, restore and undo a 19 s trim independently.")
    }
}
