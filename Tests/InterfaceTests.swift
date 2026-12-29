// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// In-process AppKit harness. No activation, hardware, player, personal shelf,
// microphone or external accessibility permission. Synthetic inputs only.
@main @MainActor enum InterfaceTests {
    @discardableResult
    static func render<V: View>(_ view: V, as name: String, width: CGFloat, height: CGFloat,
                                enhanced: Bool = false) throws -> NSBitmapImageRep {
        let rect = NSRect(x:0,y:0,width:width,height:height)
        let win = NSWindow(contentRect:rect,styleMask:[.borderless],backing:.buffered,defer:false)
        win.isReleasedWhenClosed = false
        defer { win.contentView = nil; win.close() }
        win.appearance = NSAppearance(named:enhanced ? .accessibilityHighContrastDarkAqua : .darkAqua)
        let host = NSHostingView(rootView:view.tapeAppearance(ReadingStyle(large:enhanced,strong:enhanced)).frame(width:width,height:height)
            .dynamicTypeSize(enhanced ? .xxxLarge : .large)
            .environment(\.legibilityWeight,enhanced ? .bold : nil))
        host.frame = rect
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        win.layoutIfNeeded()
        win.displayIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { throw ArchiveError("Missing offscreen view") }
        host.cacheDisplay(in:host.bounds,to:image)
        try ScreenProof.check(image,named:"ui-"+name)
        return image
    }
    static func colors() {
        func luminance(_ color: Color) -> Double {
            let paint = NSColor(color).usingColorSpace(.sRGB)!
            func linear(_ u: CGFloat) -> Double { u <= 0.04045 ? u / 12.92 : pow((u+0.055)/1.055,2.4) }
            return linear(paint.redComponent)*0.2126 + linear(paint.greenComponent)*0.7152 + linear(paint.blueComponent)*0.0722
        }
        func ratio(_ a: Color,_ b: Color) -> Double {
            let x = luminance(a), y = luminance(b)
            return (max(x,y)+0.05)/(min(x,y)+0.05)
        }
        var values = [Double]()
        for ink in [Sleeve.ink,Sleeve.muted,Sleeve.red,Sleeve.teal] {
            for surface in [Paper.base,Paper.sheet,Paper.recess,Sleeve.paper] {
                values.append(ratio(ink,surface))
            }
        }
        for item in TapeInk.allCases { values.append(ratio(item.onPaint,item.paint)) }
        values += [ratio(Enamel.night,Sleeve.red),ratio(Enamel.night,Sleeve.teal),ratio(LabelStock.ink,Paper.honey),
                   ratio(LabelStock.pencil,LabelStock.face),ratio(Enamel.type,Enamel.raised)]
        for surface in [Enamel.night,Enamel.face,Enamel.light] {
            for color in [Enamel.type,Enamel.muted,Enamel.mint,Enamel.flame,Enamel.gold] {
                values.append(ratio(color,surface))
            }
        }
        for pair in values { precondition(pair >= 4.5,"Insufficient contrast \(pair)") }
        print("PASS \(values.count) sRGB text pairs, lowest",String(format:"%.2f to 1",values.min()!))
    }

    static func speech() {
        precondition(Spoken.time(0) == "0 seconds")
        precondition(Spoken.time(4_201_080,precise:true) == "1 hour, 10 minutes, 1 second, 80 milliseconds")
        precondition(Spoken.time(40,precise:true) == "40 milliseconds")
        precondition(Spoken.level(-2.2,hasSamples:true).contains("high level"))
        precondition(Spoken.level(-.infinity,hasSamples:true) == "Digital silence")
        precondition(Spoken.level(-.infinity,hasSamples:false) == "No samples")
        let s = Screen()
        var p = CaptureProgress(phase:.writing)
        s.capture = p
        let first = CaptureSpeech.current(s)
        precondition(first.change(from:CaptureSpeech(phase:.armed)) == "Recording started.")
        for i in 1...250 {
            p.video = i*25
            p.receivedMS = i*1000
            p.checked = i/15
            p.audio = i*48_000
            p.remainingSeconds = 3000-i
            s.capture = p
            let now = CaptureSpeech.current(s)
            precondition(now == first && now.change(from:first) == nil)
        }
        s.endRemaining = 15
        let counting = CaptureSpeech.current(s)
        precondition(counting.change(from:first)?.contains("Keep Recording") == true)
        s.endRemaining = 7
        precondition(CaptureSpeech.current(s).change(from:counting) == nil)
        precondition(CaptureSpeech(phase:.interrupted,offline:true).change(from:counting)?.contains("interrupted") == true)
        for phase in [CaptureProgress.Phase.verified,.review,.failed] {
            precondition(CaptureSpeech(phase:phase).change(from:first) != nil)
        }
        let playbackEnded = CaptureSpeech(offline:true,export:.mp4)
        precondition(playbackEnded.change(from:CaptureSpeech(export:.working)) == ExportFeedback.mp4.rawValue)
        precondition(playbackEnded.change(from:playbackEnded) == nil)
        print("PASS announcement transitions, 250 quiet recording updates and countdown ticks, spoken units and silence.")
    }

    static func fixture() -> Screen {
        let screen = SilentOutput.screen()
        screen.levels = PictureValues(contrast:112)
        screen.decoder = DecoderTiming(values:evc_timing(htl:0x802,pll:0x161f1000,alternative:1))
        screen.state = .stable(.pal)
        var picture = PictureEvidence()
        for _ in 0..<25 { picture.add(minY:18,maxY:220,chroma:80) }
        picture.finish(interval:1,standard:.pal)
        var check = IntervalCheck()
        for _ in 0..<4 { check.add(.stable(.pal),vertical:true,vcr:true,color:true) }
        check.levels.y[16] = 100
        check.levels.y[254] = 1
        check.levels.count = 101
        for second in 1...17 {
            screen.accept(MonitorSnapshot(elapsed:second,interval:1,picture:picture,incomplete:0,
                longestGapMS:41.5,samples:48000,audio:.left,leftRMS:-13.6,rightRMS:-.infinity,
                rails:0,videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:check))
        }
        let deadline = Date().addingTimeInterval(2)
        while screen.startingSound && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.002)) }
        precondition(screen.listening && !screen.startingSound)
        screen.picture = ImageRenderer(content:LinearGradient(colors:[.indigo,.orange],startPoint:.topLeading,
            endPoint:.bottomTrailing).frame(width:400,height:300)).cgImage
        return screen
    }

    // Keep a single native hierarchy mounted. Re-rendering a fresh snapshot
    // after each seek would miss a stale playhead subscription.
    // Keep the real pointer in place. SwiftUI asks the window where the
    // pointer is when it processes a move on its next update.
    private final class FlagWindow: NSWindow {
        var pointer = NSPoint(x:760,y:40)
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }

    static func flagHints() throws {
        let frame = NSRect(x:0,y:0,width:780,height:115)
        let window = FlagWindow(contentRect:frame,styleMask:.borderless,backing:.buffered,defer:false)
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let axis = TrackScale(span:0..<100_000,width:720)
        var jumps = [Int]()
        let flags = [0,24_000,41_000,41_080,74_000,99_800].enumerated().map { n,t -> ChapterFlag in
            if t == 74_000 {
                let item = TapeChapter(atMS:t,kind:.resume,strength:0.4,detail:"",possible:true,beforeMS:t-2_000)
                return .possible(TapeEdits.Possible(atMS:t,evidence:ChapterEvidence(item)))
            }
            return .start(ChapterChoice(approval:ApprovedChapter(atMS:t,title:"Sample"),number:n+1))
        }
        let content = ChapterFlags(flags:flags,scale:axis,choose:{ jumps.append($0.id) })
            .padding(.leading,30).padding(.top,6).frame(width:frame.width,height:frame.height,alignment:.topLeading)
            .background(Enamel.night).tapeAppearance(ReadingStyle(large:false,strong:false))
        let host = NSHostingView(rootView:content)
        host.frame = frame
        window.contentView = host
        window.setFrameOrigin(NSPoint(x:-30000,y:-30000))
        window.orderBack(nil)
        func settle() {
            RunLoop.main.run(until:Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            CATransaction.flush()
        }
        settle()
        func send(_ x: CGFloat,_ type: NSEvent.EventType = .mouseMoved) throws {
            let point = NSPoint(x:x,y:frame.height-18)
            window.pointer = point
            guard let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,
                eventNumber:1,clickCount:type == .mouseMoved ? 0 : 1,pressure:0) else { throw ArchiveError("Missing pointer event.") }
            if type == .mouseMoved { host.mouseMoved(with:event) }
            window.sendEvent(event)
            settle()
        }
        // Check for the hint below the lane, including on both edges.
        // A help string alone does not prove a visible hover affordance.
        for x: CGFloat in [32,202,325,563,738,763] {
            try send(x)
            guard let image = host.bitmapImageRepForCachingDisplay(in:frame) else { throw ArchiveError("No flag bitmap.") }
            host.cacheDisplay(in:frame,to:image)
            let sx = image.pixelsWide/780, sy = image.pixelsHigh/115
            let lit = (33..<57).contains { y in
                (0..<780).contains { column in
                    guard let c = image.colorAt(x:column*sx,y:y*sy)?.usingColorSpace(.sRGB) else { return false }
                    return min(c.redComponent,c.greenComponent,c.blueComponent) > 0.75
                }
            }
            guard lit == (x != 763), jumps.isEmpty else { throw ArchiveError("Check chapter hover at x \(x).") }
        }
        try send(202,.leftMouseDown)
        try send(202,.leftMouseUp)
        precondition(jumps == [24_000])
        print("PASS solid, hollow and grouped flag hints, both edges, no seek on hover and one jump on click.")
    }

    // Exercise the mounted view's real hit targets. Seeking on FamilyPlayer
    // directly cannot detect a dead thumb or an overlay intercepting a drag.
    static func scrubInput() throws {
        let player = FamilyPlayer(), desk = ReviewDesk()
        player.load(clip:UUID(),folder:nil,duration:92_000,session:nil)
        let bounds = NSRect(x:0,y:0,width:996,height:100)
        let win = FlagWindow(contentRect:bounds,styleMask:.borderless,backing:.buffered,defer:false)
        win.isReleasedWhenClosed = false
        defer { win.contentView = nil; win.close() }
        let track = ActivityTrack(desk:desk,player:player,notes:[],plan:TapeEdits(),trim:ClipRange(),compact:false,
                                  chooseFlag:{ _ in preconditionFailure("Drag selected a flag") })
            .frame(width:bounds.width,height:bounds.height)
            .tapeAppearance(ReadingStyle(large:false,strong:false))
        let host = NSHostingView(rootView:track)
        host.frame = bounds
        win.contentView = host
        win.setFrameOrigin(NSPoint(x:-30000,y:-30000))
        win.orderBack(nil)
        func layout() {
            RunLoop.main.run(until:Date().addingTimeInterval(0.03))
            host.layoutSubtreeIfNeeded()
            win.layoutIfNeeded()
        }
        layout()
        func send(_ x: CGFloat,_ y: CGFloat,_ type: NSEvent.EventType) throws {
            let at = NSPoint(x:68+x,y:bounds.height-y)
            win.pointer = at
            guard let event = NSEvent.mouseEvent(with:type,location:at,modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:win.windowNumber,context:nil,
                eventNumber:1,clickCount:1,pressure:1) else { throw ArchiveError("Missing scrub event.") }
            win.sendEvent(event)
        }
        for y: CGFloat in [25,38,43,48,53,99] {
            let x = CGFloat(player.point)/100
            try send(x,y,.leftMouseDown)
            try send(810,y,.leftMouseDragged)
            guard player.point == 81_000 else { throw ArchiveError("Scrub missed the pointer at height \(y), \(player.point) ms.") }
            try send(200,y,.leftMouseDragged)
            try send(230,y,.leftMouseUp)
            guard player.point == 23_000 && desk.page == .notes && !desk.scrubbing else {
                throw ArchiveError("Release did not settle on the requested frame.")
            }
        }
        for (start,grab,release) in [(0,-6,314),(92_000,926,326)] {
            player.seek(start)
            layout()
            try send(CGFloat(grab),43,.leftMouseDown)
            try send(CGFloat(release),43,.leftMouseDragged)
            try send(CGFloat(release),43,.leftMouseUp)
            guard player.point == 32_000 && !desk.scrubbing else {
                throw ArchiveError("Thumb edge at \(start) landed at \(player.point) instead of 32000.")
            }
        }
        player.seek(23_000)
        desk.zoom(to:10_000,anchor:23_000,length:player.length)
        layout()
        precondition(desk.viewport(player.length) == 20_500..<30_500)
        try send(230,40,.leftMouseDown)
        try send(920,40,.leftMouseDragged)
        try send(920,40,.leftMouseUp)
        layout()
        precondition(desk.viewport(player.length) == 20_500..<30_500 && player.point == 30_500)
        desk.pan(to:50_000,length:player.length)
        precondition(desk.viewport(player.length) == 50_000..<60_000 && player.point == 30_500)
        desk.zoom(to:1,anchor:56_000,length:player.length)
        precondition(desk.viewport(player.length) == 55_400..<56_400)
        desk.zoom(to:100_000,anchor:56_000,length:player.length)
        precondition(!desk.zoomed && desk.viewport(player.length) == 0..<92_000)
        print("PASS ruler, thumb, filmstrip, reverse drag, release at zoom boundary, pointer anchor, independent pan and fit.")

        var value = 0
        let slider = NSHostingView(rootView:PositionRail(name:"In",value:0,limits:0...92_000) { value = $0 }
            .frame(width:480,height:26).frame(width:bounds.width,height:bounds.height))
        slider.frame = bounds
        win.contentView = slider
        slider.layoutSubtreeIfNeeded()
        win.layoutIfNeeded()
        layout()
        // 480 pt track with a 10 pt inset at each end, centred at 498.
        try send(198,50,.leftMouseDown)
        try send(428,50,.leftMouseDragged)
        guard value == 46_000 else { throw ArchiveError("Missed the range handle, at \(value) ms.") }
        try send(700,50,.leftMouseUp)
        guard value == 92_000 else { throw ArchiveError("Range release missed the endpoint.") }
        print("PASS excerpt and chapter time slider follows the pointer through release.")
    }

    static func cursor() throws {
        let player = FamilyPlayer(), desk = ReviewDesk()
        let flags = [0,20_000,24_000,86_000,91_900].enumerated().map { index,t in
            ChapterFlag.start(ChapterChoice(approval:ApprovedChapter(atMS:t,title:"Sample"),number:index+1))
        }
        let scale = TrackScale(span:0..<92_000,width:640)
        let full = FlagGroup.visible(flags,scale:scale)
        precondition(full.map { $0.items.count } == [1,2,2])
        precondition(full.flatMap(\.items).map(\.id) == flags.map(\.id))
        precondition(full.first?.hint == "Chapter 1 · Sample · 00:00:00.000 · Jump to start")
        precondition(full[1].hint.contains("Choose a start"))
        let zoom = TrackScale(span:20_000..<80_000,width:640)
        precondition(FlagGroup.visible(flags,scale:zoom).map(\.id) == [20_000,24_000])
        for flag in flags { precondition(scale.time(scale.x(flag.id)) == flag.id) }
        precondition(zoom.time(-1) == 20_000 && zoom.time(641) == 80_000)
        player.load(clip:UUID(),folder:nil,duration:92_000,session:nil)
        precondition(!desk.showsSignals)
        desk.page = .gaps
        precondition(desk.showsSignals)
        desk.page = .chapters
        precondition(!desk.showsSignals)
        desk.page = .notes
        desk.toggleSignals()
        precondition(desk.showsSignals)
        let bounds = NSRect(x:0,y:0,width:976,height:135)
        let window = NSWindow(contentRect:bounds,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = ActivityTrack(desk:desk,player:player,notes:[],plan:TapeEdits(),trim:ClipRange(),compact:false)
            .frame(width:bounds.width,height:bounds.height)
            .background(Enamel.night).tapeAppearance(ReadingStyle(large:false,strong:false))
        let host = NSHostingView(rootView:content)
        host.frame = bounds
        window.contentView = host
        func check(_ position: Int, x: Int) throws {
            player.seek(position)
            RunLoop.main.run(until:Date().addingTimeInterval(0.02))
            host.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            CATransaction.flush()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in:bounds) else { throw ArchiveError("No cursor bitmap.") }
            host.cacheDisplay(in:bounds,to:bitmap)
            let sx = bitmap.pixelsWide/976, sy = bitmap.pixelsHigh/135
            func ink(_ col: Int) -> Int {
                (32..<98).filter { row in
                    guard let c = bitmap.colorAt(x:col*sx,y:row*sy)?.usingColorSpace(.sRGB) else { return false }
                    return min(c.redComponent,c.greenComponent,c.blueComponent) > 0.75
                }.count
            }
            let observed = max(ink(x-1),ink(x))
            guard observed >= 50, ink(x+6) < 14, player.point == position else {
                throw ArchiveError("Cursor mismatch at \(position) ms, x \(x), white \(observed), scale \(sx)x\(sy)")
            }
        }
        // A 68 pt label gutter and 8 pt thumb overhang leave 900 pt.
        try check(23_000,x:293)
        try check(69_000,x:743)
        try check(46_000,x:518)
        desk.zoomed = true
        desk.centerMS = 30_000
        RunLoop.main.run(until:Date().addingTimeInterval(0.02))
        player.seek(81_000)
        RunLoop.main.run(until:Date().addingTimeInterval(0.02))
        precondition(desk.centerMS == 81_000)
        var updates = 0, ticks = 0
        let redraws = player.objectWillChange.sink { updates += 1 }
        let clock = player.position.$ms.dropFirst().sink { _ in ticks += 1 }
        for i in 1...250 { player.seek(i*40); player.seek(i*40) }
        withExtendedLifetime((redraws,clock)) { precondition(updates == 0 && ticks == 250) }
        print("PASS mounted cursor at 23, 69 and 46 s, zoom follows 81 s, 250 distinct ticks without a full-player redraw.")
    }

    private static func until(_ ready: () -> Bool) throws {
        let end = Date().addingTimeInterval(5)
        while Date() < end {
            if ready() { return }
            RunLoop.main.run(until:Date().addingTimeInterval(0.002))
        }
        throw ArchiveError("Timeout waiting for the synthetic shelf.")
    }

    static func archiveResponsiveness() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SlowShelf-\(UUID().uuidString)")
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let db = CatalogStore(directory:root.appendingPathComponent("Index"))
        let model = ShelfModel(screen:fixture(),store:db,movies:root.appendingPathComponent("Movies"))
        try LocalStore.directory(model.movies)
        model.boot()
        try until { !model.busy }
        let start = DispatchSemaphore(value:0), resume = DispatchSemaphore(value:0)
        let one = root.appendingPathComponent("First")
        let two = root.appendingPathComponent("Second")
        model.remember(one) { store, proposed in
            start.signal()
            guard resume.wait(timeout:.now()+4) == .success else { throw ArchiveError("UI waited for disk.") }
            return try store.commit(proposed)
        }
        try until { start.wait(timeout:.now()) == .success }
        precondition(model.busy && model.index.roots.isEmpty)
        model.index.style = .list
        model.index.sort = .title
        let studio = StudioState(library:model)
        precondition(studio.select(.guide) && studio.select(.live))
        model.remember(one)
        model.remember(two)
        var completions = 0
        model.finishForQuit { completions += 1 }
        precondition(completions == 0 && model.busy)
        resume.signal()
        try until { completions == 1 }
        precondition(!model.busy)
        let stored = try db.load()
        precondition(stored.roots == [one.path,two.path] && model.index.roots == stored.roots)
        precondition(model.index.style == .list && model.index.sort == .title)
        print("PASS quit held for blocked shelf registration, one duplicate, two durable roots and one completion.")

        FixtureShelf.populate(model,root:root)
        precondition(model.summary.count == 125 && model.summary.marks == 2)
        let cached = model.results
        let navigation = cached.layout(columns:10)
        for i in 0..<500 {
            model.select(cached.cards[i%125],show:false)
            precondition(model.results === cached && model.results.layout(columns:10).ids == navigation.ids)
        }
        precondition(cached.layout(columns:4).rows[0].count == 4)
        func check(_ old: ShelfResults) -> ShelfResults {
            let current = model.results
            precondition(old !== current)
            precondition(current.cards == model.index.visible(search:model.search,filter:model.filter,states:model.entries))
            return current
        }
        model.index.groupEras = true
        var old = check(cached)
        precondition(old.sections.count > 1)
        model.index.sort = .filmed
        old = check(old)
        model.index.tapes[0].label.name = "Northern lights"
        old = check(old)
        model.search = "Northern lights"
        old = check(old)
        precondition(old.cards.count == 1)
        model.filter = .missing
        old = check(old)
        precondition(old.cards.isEmpty)
        model.entries[model.index.tapes[0].takes[0].id]?.state = .missing
        old = check(old)
        precondition(old.cards.count == 1)
        model.index.tapes.removeLast()
        precondition(model.summary.count == 124)
        model.finishForQuit { completions += 1 }
        let third = root.appendingPathComponent("Third")
        model.remember(third)
        try until { completions == 2 }
        let saved = try db.load()
        precondition(!model.busy && saved.tapes.count == 124 && saved == model.index)
        precondition(saved.roots == [one.path,two.path,third.path])
        precondition(saved.tapes.first?.label.name == "Northern lights" && saved.groupEras && saved.sort == .filmed)
        print("PASS idle quit committed the final shelf, selection and layout before completion.")
        print("PASS delayed folder write, duplicate and queued destinations, 500 selections, resize, sort, group, title, search, filter and file changes.")
    }

    private static func checkIssueDraft(_ commands: StudioMenu, in bar: NSMenu) {
        let previousMenu = NSApp.mainMenu, previousHelp = NSApp.helpMenu
        defer {
            NSApp.mainMenu = previousMenu
            NSApp.helpMenu = previousHelp
        }
        NSApp.mainMenu = bar
        commands.installHelp(in:bar,guideTarget:NSApp,guideAction:#selector(NSApplication.showHelp(_:)))
        let help = bar.item(withTitle:"Help")!.submenu!
        let issue = help.item(withTitle:"Report an Issue on GitHub")!
        precondition(NSApp.helpMenu === help && help.item(withTitle:"Tape Guide")?.keyEquivalent == "?")
        precondition(issue.target === commands && issue.action == #selector(StudioMenu.openNewIssue))
        precondition(issue.image != nil && commands.validateMenuItem(issue))

        let draft = URLComponents(url:StudioMenu.newIssueURL,resolvingAgainstBaseURL:false)!
        precondition(draft.scheme == "https" && draft.host == "github.com" && draft.path == "/Cederman/TapeShelf/issues/new")
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "Local build"
        let fields = draft.queryItems!
        precondition(fields.map(\.name) == ["title","body"] && fields[0].value == "Tape Shelf issue")
        // Check the whole draft so extra diagnostics can't slip into the URL.
        precondition(fields[1].value == """
            ### What happened?

            <!-- This report will be public. Leave out personal footage, file paths and credentials. -->
            <!-- What did you try, and what happened? -->

            ### Versions

            - Tape Shelf: \(version)
            - macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
            """)
        print("PASS Help menu and GitHub issue URL with only the Tape Shelf and macOS versions.")
    }

    // Invoke the retained actions in the same main-loop turn as the page
    // change, before a detached hosting view can unregister its shortcuts.
    static func rapidCommands() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Commands-\(UUID().uuidString)")
        let screen = Screen()
        let model = ShelfModel(screen:screen,store:CatalogStore(directory:root),movies:root)
        let state = StudioState(library:model)
        let bar = NSMenu(), app = NSMenu()
        let commands = StudioMenu(state)
        commands.install(in:bar,application:app,name:"Tape Shelf")
        checkIssueDraft(commands,in:bar)
        let suite = "TapeShelf-Sound-" + UUID().uuidString
        let settings = UserDefaults(suiteName:suite)!
        defer { settings.removePersistentDomain(forName:suite) }
        screen.tubeSound = TubeSound(defaults:settings)
        let sound = app.item(withTitle:"CRT Sound Effects")!
        precondition(commands.validateMenuItem(sound) && sound.state == .off)
        precondition(NSApp.sendAction(sound.action!,to:sound.target,from:sound))
        precondition(commands.validateMenuItem(sound) && sound.state == .on && TubeSound(defaults:settings).enabled)
        precondition(!screen.listening && !screen.reviewAudio)
        let hide = app.item(withTitle:"Hide Tape Shelf")
        precondition(hide?.target === NSApp && hide?.action == #selector(NSApplication.hide(_:)) &&
                     hide?.keyEquivalent == "h" && hide?.keyEquivalentModifierMask == .command)
        let window = NSWindow(contentRect:.zero,styleMask:[.titled,.miniaturizable],backing:.buffered,defer:false)
        let minimize = StudioMenu.windowMenu(in:bar,for:window).item(withTitle:"Minimize")
        precondition(minimize?.target === window && minimize?.action == #selector(NSWindow.performMiniaturize(_:)) &&
                     minimize?.keyEquivalent == "m" && minimize?.keyEquivalentModifierMask == .command)
        let undo = bar.item(withTitle:"Edit")?.submenu?.item(withTitle:"Undo")
        precondition(undo?.target === commands && undo?.keyEquivalent == "z" && undo?.keyEquivalentModifierMask == .command)
        let menu = bar.item(withTitle:"Archive")!.submenu!
        let tools = Array(menu.items.prefix(3))
        let back = menu.item(withTitle:"Back to Archive")!
        precondition(back.keyEquivalent == "[" && back.keyEquivalentModifierMask == .command)
        precondition(!commands.validateMenuItem(back))
        precondition(tools.map(\.keyEquivalent) == ["1","2","3"] &&
                     tools.allSatisfy { $0.keyEquivalentModifierMask == [.option,.command] })
        let live = StudioCommands(state,page:.live)
        let archive = StudioCommands(state,page:.archive)
        InterfaceLab.populate(model,root:root)
        commands.selectTool(tools[2])
        precondition(model.index.style == .shelf)
        precondition(state.select(.archive))
        commands.selectTool(tools[2])
        precondition(model.index.style == .list && tools[2].title == "Catalog")
        model.select(model.index.tapes[0])
        commands.selectTool(tools[2])
        precondition(model.reviewDraft.desk.page == .chapters && tools[2].title == "Chapters")
        let demo = ReviewJob()
        model.rehearseExport(demo)
        precondition(!archive.active && !commands.validateMenuItem(tools[0]) && !commands.validateMenuItem(undo!))
        precondition(commands.validateMenuItem(back) && back.title == "Review While Exporting")
        precondition(NSApp.sendAction(back.action!,to:back.target,from:back))
        precondition(archive.active && model.screen.exportJob === demo && !model.showingExport)
        model.showExport(demo)
        model.rehearseExport(demo,outcome:.cancelled)
        precondition(commands.validateMenuItem(back) && back.title == "Back to Review")
        precondition(NSApp.sendAction(back.action!,to:back.target,from:back))
        precondition(archive.active && model.inReview && model.exportPage == nil)
        model.reviewDraft.changing = true
        precondition(!commands.validateMenuItem(back))
        commands.selectTool(tools[0])
        precondition(model.reviewDraft.desk.page == .chapters)
        state.goBack()
        model.back()
        precondition(model.inReview && model.reviewDraft.changing)
        model.reviewDraft.changing = false
        commands.selectTool(tools[0])
        precondition(model.reviewDraft.desk.page == .notes)
        precondition(state.select(.live))
        print("PASS Hide, Undo and Archive menu shortcuts follow the current tool and protect an open range.")
        var records = 0, edits = 0
        let record = live { records += 1 }
        let edit = archive { edits += 1 }
        let stop = live(screen.requestStop)
        screen.capture = CaptureProgress(phase:.writing)
        for i in 1...100 {
            precondition(state.select(.archive))
            stop()
            record()
            edit()
            precondition(state.select(.guide))
            stop()
            edit()
            precondition(state.select(.live))
            edit()
            record()
            precondition(screen.stopRequest == nil && edits == i && records == i)
        }
        stop()
        precondition(screen.stopRequest != nil && !state.select(.guide) && state.page == .live)
        screen.stopRequest = nil
        precondition(state.select(.guide) && screen.capture?.phase == .writing)
        precondition(StudioCommands.defaultValue.active)
        print("PASS 300 immediate page changes, retained shortcuts scoped, and stop confirmation cannot be parked.")
    }

    static func missingRecordings() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Missing-\(UUID().uuidString)")
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let model = ShelfModel(screen:fixture(),store:CatalogStore(directory:root),movies:root)
        model.boot()
        try until { !model.busy }
        precondition(!model.results.allFoldersMissing)
        let names = ["Beach day","School play","Snow in April","New Year","Camping"]
        for (i,name) in names.enumerated() {
            var sample = ArchiveSession(profile:CaptureProfile())
            sample.title = name
            sample.created = Date(timeIntervalSince1970:1_611_000_000-Double(i)*7200)
            sample.tapeID = UUID(uuidString:"AB12C\(i)00-0000-4000-8000-000000000000")!
            let folder = URL(fileURLWithPath:"/Volumes/Family tapes/Movies/VHS 1998-06-12 Beach \(i+1)",isDirectory:true)
            var take = TakeLink(sample,at:folder)
            take.duration = (i+1)*92_000
            let label = TapeLabel(name:name,ink:TapeInk.allCases[i])
            model.index.tapes.append(TapeCard(id:sample.tapeID,label:label,takes:[take]))
            model.entries[take.id] = ShelfEntry(state:.missing)
        }
        model.index.selected = model.index.tapes[0].id
        let saved = model.index
        let first = saved.tapes[0]
        precondition(model.results.allFoldersMissing)
        precondition(NSImage(systemSymbolName:TapeBadge(state:.missing).symbol,accessibilityDescription:nil) != nil)
        model.index.style = .grid
        try render(ArchiveView(model:model),as:"folders",width:1230,height:752)
        for layout in ShelfStyle.allCases {
            model.index.style = layout
            try render(ArchiveView(model:model),as:"folders-"+layout.rawValue,width:706,height:522,enhanced:true)
        }
        model.select(first)
        precondition(model.canRemove(first))
        model.blocked = true
        precondition(!model.canRemove(first))
        model.blocked = false
        try render(RemoveTapeSheet(model:model,tape:first,removed:{}),as:"remove-offline",width:492,height:370,enhanced:true)
        try render(ArchiveView(model:model),as:"folder-detail",width:1060,height:784)
        try render(ArchiveView(model:model),as:"folder-detail-large",width:706,height:522,enhanced:true)
        model.back()
        precondition(model.index.tapes == saved.tapes && model.visible.count == 5 && model.player.master == nil)
        let link = first.takes[0]
        precondition(link.savedFolderPath == link.path)
        model.entries[link.id] = nil
        precondition(!model.results.allFoldersMissing)
        model.entries[link.id] = ShelfEntry(state:.ready)
        model.filter = .missing
        precondition(!model.results.allFoldersMissing && model.visible.count == 4)
        model.entries[link.id] = ShelfEntry(state:.missing)
        precondition(model.results.allFoldersMissing && model.visible.count == 5)
        model.entries[link.id]?.state = .busy
        precondition(!model.canRemove(first))
        model.entries[link.id]?.state = .missing
        precondition(model.removeFromArchive(first))
        precondition(model.visible.count == 4 && model.index.removed == [first])
        try render(RemovedTapesSheet(model:model,restored:{ _ in }),as:"removed-tapes",width:525,height:440,enhanced:true)
        model.index.tapes[0].takes = []
        precondition(model.results.allFoldersMissing)
        for i in model.index.tapes.indices { model.index.tapes[i].takes = [] }
        precondition(!model.results.allFoldersMissing)
        print("PASS five missing folders kept their labels and locations. A partial reconnect cleared the warning even with Locate folder selected.")
    }

    private static func checkSearch(_ model: ShelfModel) throws {
        let original = model.index
        let tape = original.tapes[0]
        let clip = tape.takes[0]
        let entry = model.entries[clip.id]!
        let mark = entry.session!.moments.first { $0.atMS == 14_160 }!
        model.search = "Båten kommer"
        precondition(model.visible.count == 1 && model.results.positions[tape.id]?.time == 14_160)
        try render(ArchiveView(model:model),as:"moment-search",width:906,height:702)
        try render(ArchiveView(model:model),as:"moment-large",width:706,height:522,enhanced:true)
        model.index.selected = model.index.tapes.last?.id
        try render(ArchiveView(model:model),as:"unique-match",width:706,height:522,enhanced:true)
        precondition(model.index.selected != tape.id)
        model.openResult(model.visible[0])
        precondition(model.inReview && model.take?.id == clip.id && !model.player.running)
        precondition(model.player.point == 14_160 && model.reviewDraft.selectedNote == mark.ribbonID)
        precondition(model.reviewNotes.first { $0.id == model.reviewDraft.selectedNote }?.kind == .moment)
        try render(ArchiveView(model:model),as:"moment-result",width:906,height:702)
        model.back()
        precondition(model.search == mark.name && model.index.selected == tape.id)
        model.search = "missing search"
        try render(ArchiveView(model:model),as:"empty-query",width:706,height:522,enhanced:true)

        // A later clip was previously focused. The search target wins only
        // for an explicit open from the shelf and only if it is unambiguous.
        let second = model.index.tapes.remove(at:1).takes[0]
        model.index.tapes[0].takes.append(second)
        model.index.focused = second.id
        model.search = "  båTEN  "
        model.openResult(model.visible[0])
        precondition(model.take?.id == clip.id && model.player.point == 14_160)
        model.back()
        model.select(model.visible[0],take:second.id)
        precondition(model.take?.id == second.id && model.player.point == 0)
        model.back()
        let chapter = ApprovedChapter(atMS:24_000,title:"Sista badet",suggestedMS:24_000)
        var edits = TapeEdits()
        try edits.approve(chapter)
        model.index.tapes[0].takes[1].decisions = edits
        model.index.focused = clip.id
        model.search = "sista badet"
        model.openResult(model.visible[0])
        precondition(model.take?.id == second.id && model.player.point == 24_000 && !model.player.running)
        precondition(model.reviewDraft.desk.page == .chapters && model.reviewDraft.desk.chapterID == "hint-24000")
        precondition(model.reviewDraft.desk.focus == nil && model.reviewDraft.desk.pendingName == nil)
        model.back()
        model.search = mark.name
        model.index.tapes[0].label.notes = mark.name
        precondition(model.results.positions[tape.id] == nil)
        model.index.tapes[0].label.notes = ""
        model.entries[clip.id]?.session?.moments.append(ArchiveMark(atMS:17_000,name:mark.name))
        precondition(model.results.positions[tape.id] == nil)
        model.openResult(model.visible[0])
        precondition(model.player.point == 0 && model.reviewDraft.selectedNote == nil)
        model.back()
        model.entries[clip.id] = entry
        model.entries[clip.id]?.state = .missing
        precondition(model.results.positions[tape.id] == nil)
        model.entries[clip.id] = entry
        model.search = ""
        model.select(model.index.tapes[0],take:clip.id)
        let range = ClipRange(start:14_160,end:48_800)
        model.reviewDraft.trim = range
        model.reviewDraft.changing = true
        model.select(model.index.tapes[0],take:second.id)
        model.back()
        precondition(model.inReview && model.take?.id == clip.id && model.canEditRange)
        model.saveRange()
        precondition(model.take?.trim == range && !model.reviewDraft.changing)
        model.reviewDraft.changing = true
        model.reviewDraft.trim = ClipRange()
        model.cancelRange()
        precondition(!model.reviewDraft.changing && model.take?.trim == range)
        model.back()
        model.index = original
        print("PASS exact named moment beside a simultaneous signal warning, chapter in another clip, explicit selection, ambiguous and missing matches.")
    }

    static func navigation() throws {
        try missingRecordings()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Navigation-\(UUID().uuidString)")
        let model = ShelfModel(screen:fixture(),store:CatalogStore(directory:root),movies:root)
        InterfaceLab.populate(model,root:root)
        try checkSearch(model)
        let encoded = try JSONEncoder().encode(model.index)
        let restored = try JSONDecoder().decode(FamilyCatalog.self,from:encoded)
        precondition(restored == model.index && Set(restored.tapes.map(\.label.format)) == Set(TapeSize.allCases))
        for group in [false,true] {
            model.index.groupEras = group
            let cards = model.visible
            for n in [1,3,11,16,130] {
                let plan = ShelfNavigation(cards,columns:n,grouped:group)
                precondition(plan.ids.count == 125 && plan.rows.flatMap { Array($0) } == Array(0..<125))
                for (line,row) in plan.rows.enumerated() {
                    precondition(row.count > 0 && row.count <= n)
                    if group { precondition(Set(row.map { cards[$0].label.era }).count == 1) }
                    for pos in row {
                        let id = cards[pos].id
                        precondition(plan.target(from:id,.first) == cards.first?.id)
                        precondition(plan.target(from:id,.last) == cards.last?.id)
                        precondition(plan.target(from:id,.left) == cards[max(0,pos-1)].id)
                        precondition(plan.target(from:id,.right) == cards[min(pos+1,124)].id)
                        for (action,offset) in [(ShelfNavigation.Direction.up,-1),(.down,1)] {
                            let next = line+offset
                            let target = plan.target(from:id,action)
                            if !plan.rows.indices.contains(next) { precondition(target == id); continue }
                            let indexes = plan.rows[next]
                            let expected = indexes.dropFirst(pos-row.lowerBound).first ?? indexes.last!
                            precondition(target == cards[expected].id)
                        }
                    }
                }
            }
        }
        model.select(model.index.tapes[0])
        let marks = RibbonNote.list(model.take!,model.ready?.session)
        precondition(marks.map(\.time) == [14_160,14_160,48_800,68_920])
        precondition(marks[0].kind == .moment && marks[1].kind == .flagged)
        precondition(marks[1].spoken.contains("through 15 seconds, 40 milliseconds"))
        precondition(RibbonNote.summary(marks) == "2 moments, 2 signal checks")
        precondition(RibbonNote.target(marks,at:0,id:nil,next:true) == 0)
        precondition(RibbonNote.target(marks,at:14_160,id:nil,next:false) == 1)
        precondition(RibbonNote.target(marks,at:14_161,id:nil,next:true) == 2)
        precondition(RibbonNote.target(marks,at:0,id:nil,next:false) == nil)
        for i in marks.indices {
            for next in [true,false] {
                let j = RibbonNote.target(marks,at:marks[i].time,id:marks[i].id,next:next)
                let index = i + (next ? 1 : -1)
                precondition(j == (marks.indices.contains(index) ? index : nil))
            }
        }
        let dense = (0..<2000).map { RibbonNote(id:"collision-\($0)",time:0,name:"Cue \($0)",kind:.moment) }
        precondition(RibbonNote.ordered(dense).map(\.id) == dense.map(\.id))
        let spread = dense.enumerated().map { i,n in var v = n; v.time = (i/7)*20; return v }
        for list in [[],marks,dense,spread] {
            for time in [-1,0,1,20,299,2_000,5_700,14_160,14_161,68_920,Int.max] {
                let pair = RibbonNote.neighbors(list,at:time,selected:nil)
                precondition(pair.previous == list.lastIndex { $0.time <= time })
                precondition(pair.next == list.firstIndex { $0.time >= time })
            }
        }
        try render(ArchiveView(model:model),as:"review-regular",width:1060,height:784)
        try render(ArchiveView(model:model),as:"review-large",width:706,height:522,enhanced:true)
        if let card = model.current, let i = model.index.tapes.firstIndex(where:{ $0.id == card.id }) {
            defer { model.index.tapes[i].label = card.label }
            model.index.tapes[i].label.about = "Summer by the sea"
            model.index.tapes[i].label.noteEntries = ["The first crossing\nTuesday evening", "Concert on the pier", "Last ferry"]
            let request = LabelRequest(model.current!,.note(1))
            for large in [false,true] {
                let suffix = large ? "-large" : ""
                try render(ArchiveView(model:model),as:"description"+suffix,width:large ? 706 : 1060,height:large ? 522 : 784,enhanced:large)
                try render(LabelSheet(model:model,request:request),as:"tape-label"+suffix,width:510,height:520,enhanced:large)
            }
        }
        if let clip = model.take, let previous = model.entries[clip.id], var timed = previous.session {
            let desk = model.reviewDraft.desk
            let page = desk.page, activity = desk.activity
            defer {
                desk.page = page
                desk.activity = activity
                model.entries[clip.id] = previous
            }
            // Only the Elgato fixture has decoder status and blank detection.
            desk.activity = nil
            timed.format = 2
            timed.profile = .sourceTimed(.interlaced480)
            timed.events[0].reason = "Gap in capture session timestamps"
            model.entries[clip.id]?.session = timed
            precondition(!model.canEditRange && model.ready?.session?.media.playbackLimit != nil)
            precondition(model.chapterPoint(1_752,in:clip) == 1_752)
            precondition(model.chapterPoint(clip.duration,in:clip) == clip.duration-1)
            let stream = ArchiveStream(origin:.archive(root,timed),ranges:[0..<clip.duration],start:0,audio:.stereo,wide:false)
            precondition(stream.resource("index.m3u8") == nil && stream.problem == timed.media.playbackLimit)
            try render(ArchiveView(model:model),as:"source-review",width:1060,height:784)
            try render(ArchiveView(model:model),as:"source-review-large",width:706,height:522,enhanced:true)
            desk.page = .gaps
            try render(ArchiveView(model:model),as:"source-trim",width:1060,height:784)
            try render(ArchiveView(model:model),as:"source-trim-large",width:706,height:522,enhanced:true)
            desk.page = .chapters
            let chapter = ApprovedChapter(atMS:64_000,title:"Kväll hemma",suggestedMS:64_000)
            let editor = ChapterEditor(desk:desk,model:model,clip:clip,chapter:chapter,playhead:0)
            try render(editor,as:"source-chapter-dialog",width:492,height:410)
            try render(editor,as:"source-chapter-dialog-large",width:492,height:472,enhanced:true)
            print("PASS source-timed review explains the MP4 and AirPlay limits. No TV playlist published.")
        }
        try ReviewDeskTests.run(model)
        let background = ReviewJob()
        background.update(.copy,50_600,92_000,"Picture & sound",lossless:true)
        model.rehearseExport(background)
        model.returnToReview(background)
        model.back()
        try render(ArchiveView(model:model),as:"export-on-shelf",width:706,height:522,enhanced:true)
        precondition(!model.inReview && model.exportPage?.minimized == true && model.screen.exportJob === background)
        model.showExport(background)
        precondition(model.showingExport && model.exportReturnTitle == "Browse While Exporting")
        try render(ArchiveView(model:model),as:"export-shelf-active",width:706,height:522,enhanced:true)
        model.returnToReview(background)
        try background.publish(lossless:true) {}
        let summary = ExportSummary(file:root.appendingPathComponent("Recording.mkv"),durationMS:92_000,chapters:3)
        model.rehearseExport(background,outcome:.saved(summary))
        precondition(model.exportPage?.outcome == .saved(summary) && model.exportPage?.rehearsal == true)
        try render(ArchiveView(model:model),as:"export-shelf-summary",width:706,height:522,enhanced:true)
        let state = StudioState(library:model)
        precondition(state.select(.archive) && !state.canGoBack)
        model.showExport(background)
        precondition(state.canGoBack && model.exportReturnTitle == "Back to Archive")
        try render(ArchiveView(model:model),as:"flow-shelf-result",width:706,height:522,enhanced:true)
        state.goBack()
        precondition(!model.inReview && !model.showingExport && model.exportPage == nil && !state.canGoBack)
        model.select(model.index.tapes[0])
        let next = ReviewJob()
        model.rehearseExport(next)
        model.returnToReview(next)
        model.back()
        model.rehearseExport(next,outcome:.cancelled)
        model.select(model.index.tapes[1])
        let other = model.take?.id
        model.showExport(background)
        precondition(model.inReview && !model.showingExport && model.exportPage?.job === next)
        model.showExport(next)
        precondition(model.showingExport && model.exportReturnTitle == "Back to Review")
        model.returnToReview(next)
        precondition(model.inReview && model.take?.id == other && model.exportPage == nil)
        model.back()
        print("PASS background export and summary follow the job to the shelf. Back closes the summary, with simulated file actions still disabled.")
        print("PASS stable order for 2,000 simultaneous events and both directions across a bookmark and a timed issue.")
        model.index.groupEras = false
        model.index.selected = model.index.tapes[3].id
        for layout in ShelfStyle.allCases {
            model.index.style = layout
            try render(ArchiveView(model:model),as:"large-"+layout.rawValue,width:706,height:522,enhanced:true)
        }
        model.index.style = .shelf
        model.blocked = false
        for (i,tape) in model.index.tapes.enumerated() {
            let state: TakeState = i%29 == 9 ? .missing : i%19 == 6 ? .review : .ready
            model.entries[tape.takes[0].id] = ShelfEntry(state:state)
        }
        try render(ArchiveView(model:model),as:"shelf",width:1030,height:752)
        try render(ArchiveView(model:model),as:"wide",width:1440,height:815)
        let empty = ShelfModel(screen:fixture(),store:CatalogStore(directory:root),movies:root)
        try render(ArchiveView(model:empty),as:"first",width:730,height:575)
        try render(ArchiveView(model:empty),as:"first-large",width:706,height:522,enhanced:true)
        let studio = StudioState(library:model)
        let selected = model.index.selected
        for destination in StudioPage.allCases {
            precondition(studio.select(destination) && studio.page == destination)
            try render(TapeStudio(state:studio),as:"studio-"+destination.rawValue,width:1140,height:805)
            try render(TapeStudio(state:studio),as:"top-"+destination.rawValue,width:706,height:580,enhanced:true)
        }
        studio.screen.archiveWindow = true
        precondition(!studio.select(.live) && studio.page == .guide)
        studio.screen.archiveWindow = false
        studio.fullScreen = true
        precondition(studio.select(.live) && studio.cinema)
        precondition(studio.select(.archive) && !studio.cinema && model.index.selected == selected)
        studio.screen.capture = CaptureProgress(phase:.writing,receivedMS:62100,verifiedMS:60000,video:1552,audio:2_980_800,checked:4,moments:1,pendingMS:2100)
        studio.screen.endRemaining = 12
        try render(TapeStudio(state:studio),as:"top-countdown",width:706,height:580,enhanced:true)
        precondition(studio.select(.guide) && studio.screen.capture?.receivedMS == 62100)
        try render(TapeStudio(state:studio),as:"studio-countdown",width:968,height:580,enhanced:true)
        studio.screen.capture = nil
        studio.screen.endRemaining = nil
        print("PASS one window, three pages, two sizes, full screen, setup protection and persistent transfer status.")
        model.search = "NO MATCH"
        precondition(ShelfNavigation(model.visible,columns:1,grouped:false).rows.isEmpty)
        print("PASS 125 tapes × 5 layout widths × grouped and ungrouped navigation, 3 large-text layouts and empty search.")
    }

    static func main() throws {

        let app = NSApplication.shared
        if CommandLine.arguments.contains("--test-timeline") {
            do { try scrubInput(); try cursor(); try flagHints() }
            catch { print("FAIL timeline: \(error)"); exit(EXIT_FAILURE) }
            return
        }
        if CommandLine.arguments.contains("--test-replay") {
            do { try ReplayTests.run() }
            catch { print("FAIL replay: \(error)"); exit(EXIT_FAILURE) }
            return
        }
        if CommandLine.arguments.contains("--test-quit") { try QuitTests.run(app); return }
        if CommandLine.arguments.contains("--test-camera") {
            do { try CameraTests.run() }
            catch { print("FAIL camera preview. \(error)"); exit(EXIT_FAILURE) }
            return
        }
        if CommandLine.arguments.contains("--navigation") || CommandLine.arguments.contains("--menu-fill") {
            // A missed timing threshold should fail the command without
            // triggering macOS crash reporting on a busy development Mac.
            do {
                if CommandLine.arguments.contains("--menu-fill") { try InteractionTests.firstMenuUpdate() }
                else { try InteractionTests.run() }
            }
            catch {
                FileHandle.standardError.write(Data("FAIL navigation: \(error)\n".utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        if CommandLine.arguments.contains("--motion-proof") { try MotionProof.run(); return }
        if Bundle.main.bundleIdentifier == "local.tapeshelf.InterfaceLab" {
            let lab = InterfaceLab()
            app.setActivationPolicy(.regular)
            app.delegate = lab
            withExtendedLifetime(lab) { app.run() }
            return
        }
        try EditorHandoffTests.run()
        try CaptureBackendTests.run()
        try CameraTests.run()
        try ConnectionTests.run()
        try scrubInput()
        try cursor()
        try flagHints()
        rapidCommands()
        try updateScreens()
        try InteractionTests.firstMenuUpdate()
        try archiveResponsiveness()
        speech()
        colors()
        try navigation()
        for page in TapeGuide.Page.allCases {
            try render(TapeGuide(page:page),as:"guide-"+page.rawValue,width:480,height:420,enhanced:true)
            if page.player {
                try render(TapeGuide(page:page,device:.canon),as:"canon-"+page.rawValue,width:535,height:640)
            }
        }
        try render(TapeGuide(page:.protect),as:"write-protect",width:540,height:700)
        try render(TapeGuide(page:.save),as:"guide-record-full",width:760,height:1180)
        try render(TapeGuide(page:.save),as:"guide-record-large",width:760,height:1320,enhanced:true)
        print("PASS guide chapters and both device instructions at minimum and regular sizes.")
        let screen = fixture()
        for tab in InstrumentPage.allCases {
            let panel = MonitorView(screen:screen,expanded:true,page:tab)
            try render(panel,as:tab.rawValue,width:540,height:535,enhanced:true)
            let metrics = tab.metrics(screen.snapshot!,screen:screen)
            precondition(Set(metrics.map(\.id)).count == metrics.count)
            precondition(metrics.allSatisfy { !$0.speech.isEmpty && $0.speech != "—" })
        }
        try render(MonitorView(screen:screen,expanded:true),as:"main",width:720,height:790)
        screen.capture = CaptureProgress(phase:.writing,receivedMS:7_010_560,verifiedMS:6_999_120,video:175_200,audio:336_000_000,checked:465,moments:35,remainingSeconds:182,pendingMS:11440)
        for n in 1...62 {
            let frame = TapeSample(startMS:0,endMS:1000,kind:n > 2 ? .idle : .program)
            _ = screen.watch.add(frame,second:n,receivedMS:7_010_560-1000*(62-n),policy:.alertOnly)
        }
        try render(MonitorView(screen:screen),as:"end-alert",width:540,height:460,enhanced:true)
        try render(EndPanel(screen:screen),as:"watch",width:370,height:356,enhanced:true)
        screen.selectEndPolicy(.idle(120))
        precondition(screen.choice.options.endPolicy.limit == 120 && screen.watch.timerMS == 0)
        try render(EndPanel(screen:screen),as:"watch-opt",width:370,height:390)
        try render(RecordingSetup(screen:screen),as:"watch-setup",width:508,height:690)
        var spike = ConnectionTests.sample(true)
        spike.check.peakDB = -14
        spike.check.rightPeakDB = -70
        let sound = TapeSample(CaptureReading(sample:spike,hint:screen.blankReading,at:0),startMS:0,endMS:1000)
        for n in 63...122 {
            let frame = n == 63 ? sound : TapeSample(startMS:0,endMS:1000,kind:.idle)
            _ = screen.watch.add(frame,second:n,receivedMS:7_010_560,policy:screen.choice.endPolicy)
        }
        precondition(screen.watch.videoLossMS == 120_000 && screen.watch.timerMS == 59_000)
        try render(EndPanel(screen:screen),as:"watch-sound",width:370,height:420)
        try render(EndPanel(screen:screen),as:"watch-sound-large",width:370,height:480,enhanced:true)
        screen.selectEndPolicy(.videoLoss(600))
        precondition(screen.choice.options.endPolicy == .videoLoss(600) && screen.watch.timerMS == 0)
        for n in 123...152 {
            _ = screen.watch.add(sound,second:n,receivedMS:7_010_560,policy:screen.choice.endPolicy)
        }
        precondition(screen.watch.timerMS == 30_000 && screen.canHold && screen.watch.videoLossMS == 150_000)
        try render(EndPanel(screen:screen),as:"watch-video",width:370,height:420)
        try render(EndPanel(screen:screen),as:"watch-video-large",width:370,height:470,enhanced:true)
        let starting = Screen()
        starting.selectEndPolicy(.videoLoss(600))
        for n in 1...60 {
            _ = starting.watch.add(sound,second:n,receivedMS:n*1000,policy:starting.choice.endPolicy)
        }
        precondition(starting.watch.checkInput && !starting.canHold && starting.watch.timerMS == 0)
        try render(EndPanel(screen:starting),as:"watch-start",width:370,height:460,enhanced:true)
        screen.selectEndPolicy(.idle(120))
        screen.endRemaining = 30
        try render(MonitorView(screen:screen,expanded:true),as:"writing",width:540,height:460,enhanced:true)
        screen.capture?.phase = .interrupted
        screen.handleDisconnect(2)
        try render(MonitorView(screen:screen,expanded:true),as:"offline-small",width:540,height:460,enhanced:true)
        screen.capture = nil
        screen.handleDisconnect(1)
        try render(MonitorView(screen:screen),as:"offline",width:760,height:670)
        screen.handleDisconnect(3)
        try render(MonitorView(screen:screen),as:"offline-unsafe",width:540,height:460,enhanced:true)
        print("PASS offscreen diagnostics, expanded and recording in small and regular windows.")
    }
}
