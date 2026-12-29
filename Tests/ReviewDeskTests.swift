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
        var narrow: some View {
            RoomCaption(progress:job.progress,transition:nil) { ExportLegend(value:job.progress) }
        }
        try InterfaceTests.render(ExportMeter(value:job.progress).padding().background(Paper.recess),
                                  as:"mkv-meter",width:590,height:85)
        try InterfaceTests.render(ExportMeter(value:job.progress).padding().background(Paper.recess),
                                  as:"mkv-meter-large",width:412,height:95,enhanced:true)
        try InterfaceTests.render(narrow,as:"tv-narrow",width:380,height:264,enhanced:true)
        job.update(.validate,56,80,"Checking sound",lossless:true)
        print("PASS separate red, gold and mint fills on the illustrated TV through all three export passes.")
        for (tag,w,h) in [("tall",360.0,575.0),("high",360,202),("standard",539,422)] {
            try InterfaceTests.render(narrow,as:"tv-caption-"+tag,width:w,height:h,enhanced:tag=="high")
        }
        job.update(.decode,61_200,87_400,"Picture & sound")
        try InterfaceTests.render(narrow,as:"tv-mp4",width:380,height:264,enhanced:true)
    }

    private static func progressReadings() throws {
        let job = ReviewJob()
        job.update(.checkSource,1,20,"Checking capture",lossless:true)
        let initial = job.progress
        let status = job.readings(), television = job.readings()
        let cancelled = ReviewJob()
        let stopped = cancelled.readings()
        cancelled.update(.convert,12,100,"Picture")
        cancelled.cancel()
        var readings = [[MovieProgress]](repeating:[],count:3)
        for (index,stream) in [status,television,stopped].enumerated() {
            Task { @MainActor in
                for await next in stream {
                    readings[index].append(next)
                    if next.cancelling || next.stage == .published { break }
                }
            }
        }
        func until(_ done: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(3)
            while !done() {
                guard Date() < deadline else { throw ArchiveError("Missing export progress.") }
                RunLoop.main.run(until:Date().addingTimeInterval(0.005))
            }
        }
        try until { readings.allSatisfy { !$0.isEmpty } }
        precondition(readings == [[initial],[initial],[cancelled.progress]])
        for n in 1...400 { job.update(.copy,n,800,"Copying",lossless:true) }
        let latest = job.progress
        let changed = job.lastProgressTime
        job.update(.copy,400,800,"Copying",lossless:true)
        precondition(job.lastProgressTime == changed)
        try until { readings[0].last == latest && readings[1].last == latest }
        job.update(.validate,3,4,"Checking MKV",lossless:true)
        try job.publish(lossless:true) {}
        let published = job.progress
        try until { readings[0].last == published && readings[1].last == published }
        precondition(readings[0] == [initial,latest,published] && readings[1] == readings[0])
        let fast = ReviewJob()
        try fast.publish(lossless:false) {
            fast.cancel()
            precondition(!fast.progress.cancelling)
        }
        fast.cancel()
        precondition(fast.progress.stage == .published && !fast.progress.cancelling)
        var renamed = false
        do {
            try cancelled.publish(lossless:false) { renamed = true }
            preconditionFailure("Published a cancelled movie.")
        } catch { precondition(!renamed) }
        print("PASS both export meters agree after 400 updates. Cancellation and completion replace queued progress.")
    }

    static func progressGraphics() throws {
        // Check the whole track, including the two seams and the moving
        // edge. A white position marker or separate capsules fail this.
        let partial = MovieProgress(stage:.validate,done:1,total:2)
        let bar = try InterfaceTests.render(PassLine(value:partial).background(Enamel.night)
            .frame(width:450,height:24).background(Enamel.night),as:"pass-line",width:450,height:24)
        func rgb(_ x: Int,_ y: Int) -> SIMD3<Double> {
            let c = bar.colorAt(x:x*bar.pixelsWide/450,y:y*bar.pixelsHigh/24)!.usingColorSpace(.sRGB)!
            return SIMD3(c.redComponent,c.greenComponent,c.blueComponent)
        }
        let fills = [rgb(50,12),rgb(200,12),rgb(330,12),rgb(410,12)]
        precondition(fills[0].x > fills[0].y && fills[1].y > fills[0].y && fills[2].y > fills[2].x)
        for x in 6..<444 {
            let colour = fills[x < 150 ? 0 : x < 300 ? 1 : x < 375 ? 2 : 3]
            for y in 1..<23 {
                let target = (8..<16).contains(y) ? colour : rgb(0,0)
                let delta = rgb(x,y)-target
                guard (delta*delta).sum() < 0.001 else {
                    throw ArchiveError("Unexpected export bar colour at \(x), \(y).")
                }
            }
        }
        for step in 0...200 {
            let t = Double(step)/100
            let a = ExportReel(travel:t,left:true), b = ExportReel(travel:t,left:false)
            let area = ExportReel.hub*ExportReel.hub+ExportReel.full*ExportReel.full
            precondition(abs(a.radius*a.radius+b.radius*b.radius-area) < 0.00001)
            let mirror = ExportReel(travel:2-t,left:true)
            precondition(abs(mirror.degrees-a.degrees) < 0.00001)
        }
        precondition(ExportReel(travel:0.1,left:true).degrees < ExportReel(travel:0.1,left:false).degrees)
        for lossless in [false,true] {
            var last = MovieProgress()
            let phases: [MovieProgress.Stage] = lossless ? [.checkSource,.copy,.validate] : [.convert,.decode,.validate]
            for stage in phases {
                for n in 0..<(stage == .validate ? 20 : 21) {
                    let p = MovieProgress(stage:stage,done:n,total:20,lossless:lossless)
                    precondition(p.percent >= last.percent && p.percent < 100 && p.tapeTravel >= last.tapeTravel)
                    if stage == .copy || stage == .convert, n == 20 { precondition(p.tapeTravel == 1) }
                    last = p
                }
            }
            precondition(last.savingFiles && last.tapeTravel == 2 && last.overall < 1)
        }
        for (name,stage,n) in [("start",MovieProgress.Stage.convert,0),("half",.convert,10),
                               ("full",.convert,20),("return",.decode,15),("park",.validate,19)] {
            let p = MovieProgress(stage:stage,done:n,total:20)
            try InterfaceTests.render(DeckCartridge(progress:nil,export:p).background(Enamel.night),
                                      as:"reels-"+name,width:300,height:153)
        }
        print("PASS one continuous 8 pt progress bar, equal tape area and rewind before file publication for MP4 and MKV.")
    }

    static func tube() throws {
        let job = ReviewJob()
        job.update(.convert,15,100,"Picture")
        let first = job.progress
        let opening = TubeTransition(start:0,closing:nil)
        let closing = TubeTransition(start:0,closing:first)
        precondition(closing.closing == first && opening.closing == nil)
        precondition(opening.beam(at:0) == .off && opening.beam(at:1) == .on)
        precondition(closing.beam(at:0) == .on && closing.beam(at:1) == .off)
        let instant = opening.switchOff(first,at:0.12)
        for n in 0...20 { precondition(instant.beam(at:0.12+Double(n)*0.03).light == 0) }
        let reversal = opening.switchOff(first,at:0.47)
        precondition(reversal.beam(at:0.47) == opening.beam(at:0.47))
        precondition(BeamEnvelope.ignite(0.44).light == 0 && BeamEnvelope.ignite(0.44).bloom > 0.8)
        precondition(BeamEnvelope.ignite(0.8).light > 0.7)
        let warm = BeamEnvelope.ignite(0.25), spot = BeamEnvelope.collapse(0.55)
        precondition(warm.width > 0.8 && warm.height > 0.65 && warm.spark == 0 && spot.spark > 0.9 && spot.width == 0)
        precondition((1.02...1.03).contains(BeamEnvelope.ignite(0.55).width))
        precondition(BeamEnvelope.collapse(0.75).spark < spot.spark && BeamEnvelope.on.spark == 0)
        precondition(TubeChannel.meter(first).smooth(reduced:false) && !TubeChannel.meter(first).smooth(reduced:true))
        job.cancel()
        precondition(job.progress.cancelling && !TubeChannel.meter(job.progress).smooth(reduced:false))
        precondition(job.progress.overall == first.overall && closing.closing == first)
        let published = MovieProgress(stage:.published)
        precondition(!TubeChannel.meter(published).smooth(reduced:false) && published.overall == 1)
        let screen = Screen()
        precondition(TubeSound.allowed(enabled:true,system:true,visible:true,screen:screen))
        precondition(!TubeSound.allowed(enabled:false,system:true,visible:true,screen:screen))
        precondition(!TubeSound.allowed(enabled:true,system:false,visible:true,screen:screen))
        precondition(!TubeSound.allowed(enabled:true,system:true,visible:false,screen:screen))
        screen.setReviewAudio(true)
        precondition(!TubeSound.allowed(enabled:true,system:true,visible:true,screen:screen))
        screen.setReviewAudio(false)
        screen.capture = CaptureProgress(phase:.writing)
        precondition(!TubeSound.allowed(enabled:true,system:true,visible:true,screen:screen))

        // Draw at painting resolution. Even a partially filled first pass
        // must end in a luminous line across the middle of the glass.
        func image(_ name: String,_ value: MovieProgress?,_ power: TubeTransition? = nil,
                   _ phase: Double = 0, strong: Bool = false) throws -> NSBitmapImageRep {
            let time = phase*(power?.duration ?? 1)
            let view = ReviewBackdrop(progress:value,transition:power).environment(\.illustrationTime,time)
                .frame(width:1536,height:1024).offset(x:-244,y:80)
            return try InterfaceTests.render(view,as:"tube-"+name,width:500,height:382,enhanced:strong)
        }
        let base = try image("off",nil)
        let early = try image("first",first)
        let stalled = try image("stalled",first)
        let stopped = try image("cancel",job.progress)
        let full = try image("published",published)
        let contrast = try image("contrast",published,strong:true)
        let line = try image("line",nil,closing,0.24)
        let point = try image("spot",nil,closing,0.55)
        let tail = try image("tail",nil,closing,0.75)
        let end = try image("end",nil,closing,1)
        let ignition = try image("warm",first,opening,0.25)
        func rgb(_ image: NSBitmapImageRep,_ x: Int,_ y: Int) -> SIMD3<Double> {
            let c = image.colorAt(x:x*image.pixelsWide/500,y:y*image.pixelsHigh/382)!.usingColorSpace(.sRGB)!
            return SIMD3(c.redComponent,c.greenComponent,c.blueComponent)
        }
        func lift(_ image: NSBitmapImageRep,_ x: Int,_ y: Int) -> Double {
            (rgb(image,x,y)-rgb(base,x,y)).sum()/3
        }
        for y in stride(from:5,to:382,by:7) {
            for x in stride(from:5,to:500,by:7) {
                precondition(rgb(early,x,y) == rgb(stalled,x,y) && rgb(early,x,y) == rgb(stopped,x,y))
                precondition(lift(end,x,y) == 0)
                if x < 88 || x > 415 || y < 54 || y > 324 {
                    precondition(lift(line,x,y) == 0 && lift(full,x,y) == 0)
                }
                if x > 202 && (120...265).contains(y) {
                    precondition(abs(lift(early,x,y)) < 0.03)
                }
            }
        }
        precondition(lift(early,151,154) > 0.1 && lift(early,204,150) < 0.03)
        for shot in [full,contrast] {
            for (i,y) in [148,191,236].enumerated() {
                let colour = rgb(shot,326,y)
                precondition(lift(shot,326,y) > 0.16)
                if i == 0 { precondition(colour.x > colour.y+0.12) }
                if i == 1 { precondition(colour.x > colour.z+0.12) }
                if i == 2 { precondition(colour.y > colour.x+0.12) }
            }
        }
        precondition(lift(line,170,194) > 0.21 && lift(line,330,190) > 0.25)
        precondition(lift(line,250,197) > lift(line,204,198)+0.09)
        precondition(lift(line,250,201) > 0.06 && lift(line,250,120) < 0.01 && lift(line,250,260) < 0.01)
        precondition(lift(point,250,192) > 0.45 && lift(point,250,203) > 0.05 && lift(point,170,194) < 0.01)
        precondition(lift(tail,250,192) > 0.08 && lift(tail,250,192) < lift(point,250,192))
        precondition(lift(ignition,187,190) > lift(point,187,190) && lift(ignition,250,192) < lift(point,250,192))
        precondition(lift(ignition,202,193) > lift(ignition,202,186)+0.035)
        print("PASS CRT warm-up, interrupted power, shutdown line, spot and cooling. Static paint, contrast, cancellation and three published passes checked.")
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
        precondition(rows.count == 540 && rows.first?.derived == true)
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
        precondition(desk.chapterID == rows[538].id && model.player.point == 10_760_000)
        step(-1)
        precondition(desk.chapterID == rows[537].id && model.player.point == 10_740_000)
        step(1)
        step(1)
        step(1)
        precondition(desk.selectedChapter(rows)?.atMS == 10_780_000 && desk.focus?.id == rows.last!.id)
        print("PASS MKV receipt, stale and missing projects, 540 chapters in a three-hour review at both text sizes.")
    }

    // Reproduce clearing a title in the native field editor. Keep the
    // window offscreen so the test never takes keyboard focus from the Mac.
    private static func undoTyping(_ model: ShelfModel, _ desk: ReviewDesk) {
        let plan = model.take!.edits
        let undoCount = desk.changes.count
        var commits = 0
        let name = ChapterName(model:model,desk:desk,rows:desk.chapters(plan),index:2,enabled:true,onCommit:{ commits += 1 })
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
        editor.doCommand(by:#selector(NSResponder.insertNewline(_:)))
        precondition(commits == 1 && field.currentEditor() == nil)
        precondition(model.take!.edits == plan && desk.changes.count == undoCount && desk.pendingName == nil)
        print("PASS Return commits a chapter title once after text Undo and keeps every chapter and the previous trim.")
    }

    static func exportJourney(_ model: ShelfModel) throws {
        let desk = model.reviewDraft.desk, previous = desk.page
        desk.page = .chapters
        let point = model.player.point
        func shots(_ tag: String) throws {
            // Stable frames independent of how fast the host lays out.
            let page = model.exportPage!
            let clock = page.power.start+page.power.duration
            let view = ArchiveView(model:model).environment(\.illustrationTime,clock)
            try InterfaceTests.render(view,as:"flow-"+tag,width:1060,height:784)
            try InterfaceTests.render(view,as:"flow-"+tag+"-small",width:706,height:522,enhanced:true)
        }
        let movie = URL(fileURLWithPath:"/Movies/Recording.mkv")
        let work = ReviewJob()
        work.update(.copy,50_600,92_000,"Picture & sound",lossless:true)
        model.rehearseExport(work)
        precondition(model.showingExport && work.progress.percent == 51)
        let page = model.exportPage!
        precondition(page.transition(at:page.power.start,reduced:false) == page.power)
        precondition(page.transition(at:page.power.start,reduced:true) == nil)
        precondition(page.transition(at:page.power.start+1,reduced:false) == nil)
        try shots("writing")
        model.returnToReview(work)
        precondition(!model.showingExport && model.screen.exportJob === work)
        model.showExport(work)
        work.update(.validate,3,4,"Checking chapters",lossless:true)
        try shots("checking")
        work.cancel()
        try shots("cancel")
        model.rehearseExport(work,outcome:.cancelled)
        precondition(model.exportPage?.outcome == .cancelled && model.screen.exportJob == nil)
        try shots("cancelled")
        model.returnToReview(work)

        let fail = ReviewJob()
        fail.update(.decode,20,100,"Checking format")
        model.rehearseExport(fail,outcome:.failed("Check that the destination drive is still connected."))
        try shots("failed")
        model.returnToReview(fail)

        for file in [movie,URL(fileURLWithPath:"/Movies/VHS 2026-04-15T09-53-00Z FEC9F411-E25D-4548-863D-BFFEB9F69C99.mp4")] {
            let job = ReviewJob()
            let summary = ExportSummary(file:file,durationMS:92_000,chapters:3)
            try job.publish(lossless:summary.lossless) {}
            model.rehearseExport(job,outcome:.saved(summary))
            model.returnToReview(work)
            precondition(model.exportPage?.outcome == .saved(summary) && model.showingExport)
            precondition(model.exportPage?.power.closing?.stage == .published && job.progress.percent == 100)
            try shots(summary.lossless ? "ready" : "mp4")
            model.returnToReview(job)
            precondition(model.exportPage == nil && model.reviewDraft.desk === desk &&
                         desk.page == .chapters && model.player.point == point)
        }
        desk.page = previous
        print("PASS export in the foreground and background, cancellation, failure, two saved summaries and explicit return.")
    }

    static func sections() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Sections-"+UUID().uuidString)
        let model = ShelfModel(screen:SilentOutput.screen(),store:CatalogStore(directory:root),movies:root)
        model.blocked = true
        InterfaceLab.populate(model,root:root)
        model.select(model.index.tapes[0])
        let desk = model.reviewDraft.desk, player = model.player
        let before = model.take!.edits
        player.seek(12_000)
        for storage in [true,false] {
            desk.showStorage = storage
            desk.showTV = !storage
            precondition(!desk.canCut(model))
            desk.trimToPlayhead(.start,in:model)
            desk.trimToPlayhead(.end,in:model)
            desk.split(model)
            precondition(model.take!.edits == before && desk.changes.isEmpty)
        }
        desk.showTV = false
        precondition(desk.canCut(model))
        for t in [22_000,41_000] { player.seek(t); desk.split(model) }
        let split = model.take!.edits
        let middle = split.sections(duration:92_000)[1]
        precondition(split.splits == [22_000,41_000] && split.cuts.isEmpty && desk.sectionRange == middle.range)
        desk.toggleSection(middle,in:model)
        let removed = model.take!.edits
        precondition(removed.cuts.count == 1 && player.point == 41_000 && desk.changes.count == 3)
        player.seek(64_000)
        desk.addChapter(model)
        precondition(model.take!.edits.chapters.map(\.atMS) == [64_000])
        let preflight = try MoviePreflight(model.take!,captured:[])
        precondition(preflight.length == 73_000 && preflight.chapters.first?.movieMS == 45_000)
        try InterfaceTests.render(ArchiveView(model:model),as:"sections",width:1060,height:784)
        try InterfaceTests.render(ArchiveView(model:model),as:"sections-large",width:706,height:522,enhanced:true)
        desk.undo(model)
        desk.undo(model)
        precondition(model.take!.edits == split && desk.sectionRange == middle.range)
        desk.redo(model)
        precondition(model.take!.edits == removed)
        desk.toggleSection(removed.sections(duration:92_000)[1],in:model)
        precondition(model.take!.edits == split)
        desk.join(at:22_000,in:model)
        desk.join(at:41_000,in:model)
        precondition(model.take!.edits.splits == nil)
        let initial = player.point, count = desk.changes.count
        for commit in [false,true] {
            desk.beginTrim(.start,in:model,from:0)
            for ms in stride(from:0,through:6400,by:40) { desk.moveTrim(to:ms,in:model) }
            precondition(desk.changes.count == count && model.take!.edits.cuts.isEmpty)
            precondition(desk.finishTrim(model,commit:commit))
            if !commit { precondition(player.point == initial && desk.changes.count == count) }
        }
        precondition(model.take!.edits.cuts.first?.endMS == 6400 && desk.changes.count == count+1)
        desk.undo(model)
        precondition(model.take!.edits.cuts.isEmpty && desk.changes.count == count)
        player.seek(22_000)
        desk.trimToPlayhead(.start,in:model)
        precondition(model.take!.edits.cuts.isEmpty && desk.changes.count == count && desk.issue != nil)
        player.seek(91_919)
        desk.trimToPlayhead(.end,in:model)
        precondition(model.take!.edits.cuts.first?.startMS == 91_920)
        model.reviewDraft.changing = true
        player.seek(12_000)
        desk.split(model)
        precondition(model.take!.edits.splits == nil)
        print("PASS two splits, reversible exclusion, 64 s chapter, join, cancel and one Undo per drag, protected bookmark and excerpt lockout.")
    }

    static func run(_ model: ShelfModel) throws {
        try sections()
        try progressGraphics()
        try exportScreen(model)
        try exportJourney(model)
        try progressReadings()
        try tube()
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
        precondition(desk.canRedo(prior))
        desk.page = .notes
        let point = model.player.point
        model.player.seek(33_120)
        desk.redo(model)
        precondition(desk.currentSuggestions(for:model.take!).isEmpty && !desk.canRedo(prior))
        precondition(desk.savedEdit(for:prior)?.title == "Change redone" && model.player.point == 33_120)
        desk.undo(model)
        model.player.seek(point)
        desk.page = .gaps
        let proposed = desk.currentSuggestions(for:model.take!).first!
        precondition(proposed.cut.startMS == 22_000 && proposed.cut.endMS == 41_000)
        precondition(desk.edit(model) { $0.include(proposed) })
        precondition(!desk.canRedo(prior))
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
        let sampleReceipt = InterfaceLab.sampleMKV(model)
        precondition(sampleReceipt?.chapters == 3 && sampleReceipt?.durationMS == 92_000)
        precondition(found.map(\.title) == ["Chapter 2","Chapter 3"])
        let rows = desk.chapters(model.take!.edits)
        precondition(rows.map(\.atMS) == [0,42_000,64_000] && rows[0].derived && rows[0].title == "Chapter 1")
        precondition(rows.map { desk.chapterPreviewTitle(at:$0.atMS) } ==
                     ["Preview opening","Preview transition","Preview transition"])
        var head = prior
        var cuts = TapeEdits()
        cuts.include(.init(cut:ReviewedCut(startMS:0,endMS:4_000,reason:"Head")))
        cuts.addScenes([TapeChapter(atMS:4_000,kind:.scene,strength:1,detail:"")])
        head.decisions = cuts
        let trimmed = try MoviePreflight(head,captured:[])
        precondition(!trimmed.opening && trimmed.firstRetainedMS == 4_000 && trimmed.chapters.first?.movieMS == 0)
        precondition(trimmed.chapters.first?.source.title == "Chapter 1" && head.edits.chapters.first?.title == "Chapter 2")
        precondition(ChapterChoice.current(rows,at:41_999)?.number == 1)
        precondition(ChapterChoice.current(rows,at:42_000)?.number == 2)
        let check = TapeChapter(atMS:76_000,kind:.resume,strength:0.4,detail:"",possible:true,beforeMS:72_960)
        let original = model.take!.edits
        let starts = desk.suggestions
        desk.applyScenes(starts+[check],model:model)
        let afterScan = model.take!.edits
        let item = afterScan.pending.first!
        desk.check(item,in:model)
        precondition(desk.checkingStart == 76_000 && model.player.point == 76_000)
        precondition(afterScan.chapters == original.chapters && afterScan.cuts == original.cuts)
        try InterfaceTests.render(ArchiveView(model:model),as:"chapter-possible",width:1060,height:784)
        try InterfaceTests.render(ArchiveView(model:model),as:"chapter-possible-large",width:706,height:522,enhanced:true)
        desk.decide(item,at:nil,in:model)
        precondition(model.take!.edits.pending.isEmpty && model.take!.edits.cuts == original.cuts)
        desk.undo(model)
        precondition(model.take!.edits == afterScan)
        desk.decide(item,at:76_040,in:model)
        precondition(model.take!.edits.chapters.last?.atMS == 76_040 && model.take!.edits.pending.isEmpty)
        precondition(model.take!.edits.cuts == original.cuts)
        desk.undo(model)
        desk.undo(model)
        precondition(model.take!.edits == original)
        desk.suggestions = starts
        desk.chapterID = "hint-64000"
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
        precondition(sampleReceipt?.chapters == 3 && InterfaceLab.sampleMKV(model)?.chapters == 0)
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
        try InterfaceTests.render(ExportSheet(model:model,clip:model.take!,scope:.edited),as:"edited-export",width:548,height:492)
        var excerpt = model.take!
        excerpt.trim = ClipRange(start:12_000,end:70_000)
        let range = MovieChoices(sources:[excerpt])
        let combined = MovieChoices(sources:[excerpt,model.index.tapes[1].takes[0]])
        let edited = try ExportPlan(excerpt,scope:.edited,session:nil,range:excerpt.trim)
        let portion = try ExportPlan(excerpt,scope:.excerpt,session:nil,range:excerpt.trim)
        let full = try ExportPlan(excerpt,scope:.full,session:nil,range:excerpt.trim)
        precondition(edited.length == 73_000 && edited.count == 2 && edited.movie?.chapters.first?.movieMS == 45_000)
        precondition(portion.length == 58_000 && portion.count == 0 && portion.movie == nil)
        precondition(full.length == 92_000 && full.count == 2 && full.markers.map(\.startMS) == [0,64_000])
        precondition(edited.mp4Size(originalMS:92_000,previousBytes:nil).bytes == 73_000_000)
        precondition(edited.mp4Size(originalMS:92_000,previousBytes:46_000_000).bytes == 36_500_000)
        precondition(!ExportSpace(available:ReviewOptions.minimumFree).enough)
        precondition(ExportSpace(available:ReviewOptions.minimumFree+1).enough)
        try InterfaceTests.render(ExportSheet(model:model,clip:excerpt,scope:.excerpt),as:"range-export",width:548,height:492)
        try InterfaceTests.render(ExportSheet(model:model,clip:excerpt,scope:.full),as:"full-export",width:548,height:510,enhanced:true)
        try InterfaceTests.render(ExportSheet(model:model,clip:excerpt,scope:.edited),as:"edited-export-large",width:548,height:510,enhanced:true)
        print("PASS one export sheet, 73 s edit, 58 s original excerpt, 92 s full MKV, chapters and space estimates.")
        try InterfaceTests.render(MovieSheet(model:model,choice:combined),as:"combined-export",width:500,height:636,enhanced:true)
        try InterfaceTests.render(ArchiveView(model:model),as:"edits-mkv",width:706,height:522,enhanced:true)
        let highlight = MovieChoices(sources:[excerpt],highlight:.near(14_160,radius:15_000,length:excerpt.duration))
        precondition(range.omittedEdits?.contains("cuts and chapters") == true)
        precondition(highlight.omittedEdits == range.omittedEdits && combined.omittedEdits?.contains("separately") == true)
        precondition(MovieChoices(sources:[excerpt],scope:.edited).omittedEdits == nil)
        precondition(MovieChoices(sources:[model.index.tapes[1].takes[0]]).omittedEdits == nil)
        try InterfaceTests.render(MovieSheet(model:model,choice:highlight),as:"mark-export",width:500,height:544)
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
