// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// In-process navigation rehearsal. The ordinary studio is mounted once in a
// hidden window and reused throughout. There are no system input events,
// personal files, media sessions or hardware. Time each synchronous transition
// through SwiftUI layout. This is not a measurement of the display or USB.
@MainActor enum InteractionTests {
    // Optional performance run on a quiet development Mac. Use the middle
    // of three independent windows so one busy pass cannot mask or create
    // a persistent regression. The ordinary functional tests stay untimed.
    private struct Budget {
        private let frame = 1000.0/60
        private var samples = [String:[Double]]()
        private var limits = [String:Double]()
        mutating func record(_ name: String,_ time: Double, frames: Double) {
            samples[name,default:[]].append(time)
            limits[name] = frame*frames
        }
        func check() throws {
            guard samples.count == 12 else { throw ArchiveError("Missing timing group.") }
            var misses = [String]()
            for name in samples.keys.sorted() {
                let values = samples[name]!.sorted()
                let limit = limits[name]!
                guard values.count == 3 else { throw ArchiveError("Missing run for \(name).") }
                print(String(format:"BUDGET %@ %.2f ms (limit %.2f ms)",name,values[1],limit))
                if values[1] > limit { misses.append(name) }
            }
            guard misses.isEmpty else { throw ArchiveError("Over layout budget for " + misses.joined(separator:", ")) }
            print("PASS three passes across three window and archive sizes plus all three review tools.")
        }
    }

    private final class Commit {
        var rendered: StudioPage?
    }
    private struct Marker: NSViewRepresentable {
        let page: StudioPage
        let record: Commit
        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ view: NSView, context: Context) { record.rendered = page }
    }
    private struct Root: View {
        @ObservedObject var state: StudioState
        let record: Commit
        var body: some View {
            TapeStudio(state:state).background(Marker(page:state.page,record:record))
        }
    }
    private static func layout(_ view: NSView,_ window: NSWindow) {
        view.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    // Connect after the window opens, then check the Tab order on each page.
    private static func checkFocus(_ state: StudioState, host: NSView, window: NSWindow, top: Bool) throws {
        let cues = FocusCues.shared
        cues.note(.leftMouseDown)
        defer { cues.note(.leftMouseDown) }
        cues.note(.keyDown)
        precondition(!cues.keyboard && FocusCues.visible(true) == NSWorkspace.shared.isVoiceOverEnabled)
        ConnectionTests.showVideo(state.screen)
        let menu = NSHostingMenu(rootView:InputMenu(screen:state.screen,compact:top))
        menu.update()
        let choices = menu.items.first?.submenu?.items.map(\.title) ?? []
        guard menu.items.count == 1, choices.contains("Composite"), choices.contains("S-Video"),
              choices.contains("Find PAL Input") else { throw ArchiveError("Missing video input choices.") }
        for page in [StudioPage.live,.archive,.guide,.live] {
            guard state.select(page) else { throw ArchiveError("Page selection blocked.") }
            layout(host,window)
            for key in [NSEvent.SpecialKey.tab,.backTab] {
                cues.note(.keyDown,key:key,window:window)
                precondition(FocusCues.visible(true) && !FocusCues.visible(false))
                var cursor = host, visited = Set<ObjectIdentifier>()
                var reachedPage = false
                while let next = key == .tab ? cursor.nextValidKeyView : cursor.previousValidKeyView,
                      visited.insert(ObjectIdentifier(next)).inserted {
                    let rect = next.convert(next.bounds,to:host)
                    if top ? rect.minY >= 58 : rect.minX >= 204 { reachedPage = true; break }
                    cursor = next
                }
                guard reachedPage else { throw ArchiveError("Tab skipped \(page.rawValue).") }
                cues.note(.leftMouseDown)
                precondition(!cues.keyboard)
            }
        }
        cues.note(.keyDown,key:.downArrow)
        precondition(cues.keyboard)
    }

    // Exercise the same mounted list throughout. Fresh windows can't catch
    // an arrow key handled by a button from the previous layout.
    private static func changeLayoutAtEnd() throws {
        let bounds = NSRect(x:0,y:0,width:1110,height:760)
        let window = StudioWindow(contentRect:bounds,styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named:.darkAqua)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Switch-\(UUID().uuidString)")
        let model = ShelfModel(screen:SilentOutput.screen(),store:CatalogStore(directory:root),movies:root)
        model.screen.handleDisconnect(1)
        model.screen.backgroundWork = "Fixture"
        model.blocked = true
        InterfaceLab.populate(model,root:root)
        let state = StudioState(library:model)
        window.studio = state
        let cards = model.visible
        state.priorTape = cards[0].id
        precondition(state.select(.archive))
        let host = NSHostingView(rootView:TapeStudio(state:state).tapeAppearance(ReadingStyle(large:false,strong:false))
            .frame(width:bounds.width,height:bounds.height))
        host.frame = bounds
        window.contentView = host
        func settle() {
            for _ in 0..<4 {
                layout(host,window)
                RunLoop.main.run(until:Date().addingTimeInterval(0.024))
            }
        }
        func press(_ key: NSEvent.SpecialKey, _ code: UInt16) {
            let text = String(UnicodeScalar(key.rawValue)!)
            let input = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[.function],
                        timestamp:0,windowNumber:window.windowNumber,context:nil,characters:text,
                        charactersIgnoringModifiers:text,isARepeat:false,keyCode:code)!
            window.sendEvent(input)
            settle()
        }
        settle()
        for style in [ShelfStyle.grid,.shelf] {
            press(.end,119)
            guard model.index.selected == cards.last?.id else { throw ArchiveError("End missed the last tape.") }
            model.index.style = style
            settle()
            press(.leftArrow,123)
            guard model.index.selected == cards[123].id else { throw ArchiveError("Left missed tape 124 in \(style.rawValue).") }
            model.index.style = .list
            settle()
            guard let image = host.bitmapImageRepForCachingDisplay(in:bounds) else { throw ArchiveError("Missing Catalog image.") }
            host.cacheDisplay(in:bounds,to:image)
            try ScreenProof.check(image,named:"ui-end-Catalog")
            press(.upArrow,126)
            guard model.index.selected == cards[122].id else {
                throw ArchiveError("Up in Catalog should move from tape 124 to 123 after \(style.rawValue).")
            }
        }
        print("PASS End, Left and Up keep focus on the right tape across Sleeves, Shelf and Catalog.")
    }

    // Measure the actual tab fill after the first synchronous layout. Reading
    // the model alone wouldn't catch a delayed animation or a second highlight
    // left behind on the previous tab. No sleep or run-loop turn between taps.
    static func firstMenuUpdate() throws {
        try changeLayoutAtEnd()
        for top in [false,true] {
            let bounds = NSRect(origin:.zero,size:top ? StudioState.minimum : NSSize(width:1110,height:760))
            let window = NSWindow(contentRect:bounds,styleMask:.borderless,backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            // Match the sampling thresholds even when the display has a wide colour gamut.
            window.colorSpace = .sRGB
            defer { window.close() }
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("MenuFill-\(UUID().uuidString)")
            let screen = Screen()
            screen.destination = root
            screen.handleDisconnect(1)
            let model = ShelfModel(screen:screen,store:CatalogStore(directory:root),movies:root)
            InterfaceLab.populate(model,root:root)
            let state = StudioState(library:model)
            let host = NSHostingView(rootView:TapeStudio(state:state)
                .tapeAppearance(ReadingStyle(large:top,strong:top))
                .frame(width:bounds.width,height:bounds.height))
            host.frame = bounds
            window.contentView = host
            var centers = [StudioPage:Double]()
            for page in [StudioPage.live,.archive,.guide,.archive,.live,.guide,.live] {
                try autoreleasepool {
                    guard state.select(page) else { throw ArchiveError("Page selection blocked.") }
                    layout(host,window)
                    guard let image = host.bitmapImageRepForCachingDisplay(in:bounds) else { throw ArchiveError("Missing tab image.") }
                    host.cacheDisplay(in:bounds,to:image)
                    let sx = CGFloat(image.pixelsWide)/bounds.width, sy = CGFloat(image.pixelsHigh)/bounds.height
                    var positions = [Int]()
                    for y in stride(from:top ? 4 : 81,to:top ? 55 : 270,by:3) {
                        for x in stride(from:top ? 144 : 10,to:top ? 500 : 194,by:3) {
                            // Count the dark teal fill, excluding text and unselected tabs.
                            guard let c = image.colorAt(x:Int(CGFloat(x)*sx),y:Int(CGFloat(y)*sy))?.usingColorSpace(.sRGB),
                                  (0.18...0.43).contains(c.greenComponent), c.greenComponent > c.redComponent*1.7,
                                  abs(c.greenComponent-c.blueComponent) < 0.05 else { continue }
                            positions.append(top ? x : y)
                        }
                    }
                    guard positions.count > 90, let first = positions.min(), let last = positions.max(),
                          last-first <= (top ? 140 : 45) else {
                        throw ArchiveError("Missing or repeated \(page.rawValue) fill in \(top ? "top" : "side") menu (\(positions.count) samples).")
                    }
                    let center = Double(first+last)/2
                    if let prior = centers[page], abs(prior-center) > 3 { throw ArchiveError("Tab fill moved on return.") }
                    centers[page] = center
                }
            }
            let ordered = StudioPage.allCases.compactMap { centers[$0] }
            guard ordered.count == 3,ordered[1]-ordered[0] > 35,ordered[2]-ordered[1] > 35 else {
                throw ArchiveError("Tab fill did not follow selection \(ordered).")
            }
            try checkFocus(state,host:host,window:window,top:top)
        }
        print("PASS one visible tab selection on 14 visits. Tab and Shift-Tab reach every page in both layouts.")
    }

    private static func benchmark(width: CGFloat, height: CGFloat, count: Int, budget: inout Budget) throws {
        let label = "\(count) tapes \(Int(width))"
        let bounds = NSRect(x:0,y:0,width:width,height:height)
        let win = NSWindow(contentRect:bounds,styleMask:.borderless,backing:.buffered,defer:false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        win.appearance = NSAppearance(named:.darkAqua)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Menu-\(UUID().uuidString)")
        let screen = Screen()
        screen.destination = root
        screen.handleDisconnect(1)
        let model = ShelfModel(screen:screen,store:CatalogStore(directory:root),movies:root)
        InterfaceLab.populate(model,root:root)
        if count < model.index.tapes.count { model.index.tapes = Array(model.index.tapes.prefix(count)) }
        let state = StudioState(library:model)
        let commit = Commit()
        let host = NSHostingView(rootView:Root(state:state,record:commit)
            .tapeAppearance(ReadingStyle(large:width < 800,strong:width < 800)).frame(width:width,height:height))
        host.frame = bounds
        win.contentView = host
        layout(host,win)
        if CommandLine.arguments.contains("--prepare") {
            for page in [StudioPage.archive,.guide] {
                let start = DispatchTime.now().uptimeNanoseconds
                state.prepareWhenIdle(page)
                precondition(state.page == .live && commit.rendered == .live)
                print(String(format:"Prepare %@ %.2f ms",page.rawValue,Double(DispatchTime.now().uptimeNanoseconds-start)/1e6))
            }
        }
        let order: [StudioPage] = [.archive,.guide,.live,.guide,.archive,.live]
        var observed = [String:[Double]]()
        var switches = 0
        for pass in 0..<10 {
            model.index.style = ShelfStyle.allCases[pass % 3]
            for (index,destination) in order.enumerated() {
                try autoreleasepool {
                    let style = model.index.style
                    switch (index+pass) % 4 {
                    case 0: screen.handleDisconnect(1)
                    case 1: ConnectionTests.waitForVideo(screen)
                    default: ConnectionTests.showVideo(screen)
                    }
                    guard state.page != destination else { throw ArchiveError("Missing navigation change.") }
                    let start = DispatchTime.now().uptimeNanoseconds
                    guard state.select(destination) else { throw ArchiveError("Navigation was blocked.") }
                    layout(host,win)
                    guard commit.rendered == destination else { throw ArchiveError("Destination did not render.") }
                    let ms = Double(DispatchTime.now().uptimeNanoseconds-start)/1_000_000
                    let key = destination == .archive ? style.rawValue : destination.rawValue
                    if switches == 0 { budget.record(label+" first Archive",ms,frames:2) }
                    if pass > 0 { observed[key,default:[]].append(ms) }
                    else if index < 3 { print("\(count) tapes \(Int(width)) first \(key) "+String(format:"%.2f ms",ms)) }
                    switches += 1
                }
                RunLoop.main.run(until:Date().addingTimeInterval(0.004))
            }
        }
        let totals = observed.values.flatMap { $0 }
        observed["All"] = totals
        for key in observed.keys.sorted() {
            let v = observed[key]!.sorted()
            if key == "All" {
                precondition(v.count == 54)
                budget.record(label+" median",v[v.count/2],frames:1)
                budget.record(label+" p95",v[Int(ceil(Double(v.count)*0.95))-1],frames:2)
            }
            let line = String(format:"median %.2f ms, p95 %.2f ms, max %.2f ms",v[v.count/2],v[Int(ceil(Double(v.count)*0.95))-1],v.last!)
            print("\(count) tapes \(Int(width)) \(key) x\(v.count) \(line)")
        }
        print("PASS \(switches) navigation changes with simulated USB loss, missing video and PAL return.")
        if width == 1110, count == 125 {
            guard state.select(.archive), let tape = model.index.tapes.first else { throw ArchiveError("Missing shelf.") }
            model.select(tape)
            let desk = model.reviewDraft.desk
            precondition(model.inReview && desk.fixture && model.player.length == 92_000)
            for mode in ReviewPage.allCases {
                desk.page = mode
                layout(host,win)
                RunLoop.main.run(until:Date().addingTimeInterval(0.02))
                var elapsed = [Double]()
                for step in 0..<124 {
                    autoreleasepool {
                        let start = DispatchTime.now().uptimeNanoseconds
                        let position = step * 720
                        model.player.seek(position)
                        layout(host,win)
                        precondition(model.player.point == position)
                        if step >= 4 { elapsed.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1e6) }
                    }
                    RunLoop.main.run(until:Date().addingTimeInterval(0.001))
                }
                elapsed.sort()
                budget.record("Review \(mode.rawValue) p95",elapsed[113],frames:0.5)
                let timings = String(format:"median %.2f ms, p95 %.2f ms, max %.2f ms",elapsed[60],elapsed[113],elapsed[119])
                print("Review \(mode.rawValue) x120 \(timings)")
            }
            model.back()
        }
    }
    // Three hours of evidence without creating a three-hour media file.
    // Dense signal warnings exercise a different cost from the 125-tape
    // shelf. The timed path begins once the survey is available.
    private static func longReview() throws {
        let duration = 10_800_000
        let count = 720
        let bounds = NSRect(x:0,y:0,width:1110,height:760)
        let win = NSWindow(contentRect:bounds,styleMask:.borderless,backing:.buffered,defer:false)
        win.isReleasedWhenClosed = false
        defer { win.close() }
        win.appearance = NSAppearance(named:.darkAqua)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LongReview-\(UUID().uuidString)")
        let screen = Screen()
        screen.handleDisconnect(1)
        let model = ShelfModel(screen:screen,store:CatalogStore(directory:root),movies:root)
        FixtureShelf.populate(model,root:root)
        model.index.tapes[0].takes[0].duration = duration
        let card = model.index.tapes[0], take = card.takes[0]
        var session = model.entries[take.id]!.session!
        session.moments = []
        session.events = (0..<count).map { i in
            let t = i*15_000+7_500
            return ArchiveEvent(atMS:t,throughMS:t+120,track:"video",reason:"Check playback \(i+1)")
        }
        model.entries[take.id] = ShelfEntry(state:.review,session:session)
        let rows = (0..<10_800).map { i in
            TapeSample(startMS:i*1000,endMS:(i+1)*1000,kind:.program,
                       rmsDB:-25,peakDB:-19,motion:Double(1+i%17))
        }
        let data = TapeActivity(durationMS:duration,samples:rows)
        model.rehearsalSeed = { desk,_ in
            desk.fixture = true
            desk.activity = data
            desk.analyzed = true
        }
        let notes = RibbonNote.list(take,session)
        precondition(notes.count == count)
        let studio = StudioState(library:model)
        studio.select(.archive)
        let host = NSHostingView(rootView:TapeStudio(state:studio)
            .tapeAppearance(ReadingStyle(large:false,strong:false)).frame(width:bounds.width,height:bounds.height))
        host.frame = bounds
        win.contentView = host
        layout(host,win)
        func measure(_ action: () -> Void) -> Double {
            autoreleasepool {
                let start = DispatchTime.now().uptimeNanoseconds
                action()
                layout(host,win)
                return Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
            }
        }
        let open = measure { model.select(card) }
        precondition(model.inReview && model.player.length == duration && model.reviewDraft.desk.fixture)
        precondition(model.reviewNotes == notes)
        print(String(format:"LONG 10800 samples, %d checks, open %.2f ms",notes.count,open))
        var jumps = [Double](), near = [Double](), far = [Double]()
        var prior = -1
        for i in [0,1,359,718,719,4,5,360,219,220,710,0] {
            RunLoop.main.run(until:Date().addingTimeInterval(0.06))
            let note = notes[i]
            jumps.append(measure {
                if abs(i-prior) == 1 {
                    model.reviewDraft.jump(in:model,studio:studio,next:i>prior)
                } else {
                    model.player.seek(note.time)
                    model.reviewDraft.selectedNote = note.id
                }
            })
            precondition(model.player.point == note.time && model.reviewDraft.selectedNote == note.id)
            if abs(i-prior) == 1 { near.append(jumps.last!) } else { far.append(jumps.last!) }
            prior = i
        }
        jumps.sort()
        print(String(format:"LONG %d jumps, median %.2f ms, max %.2f ms",jumps.count,jumps[6],jumps.last!))
        print("LONG nearby",near.map { Int($0.rounded()) },"distant",far.map { Int($0.rounded()) })
        for i in [719,359,0] {
            let note = notes[i]
            model.player.seek(note.time)
            model.reviewDraft.selectedNote = note.id
            layout(host,win)
            RunLoop.main.run(until:Date().addingTimeInterval(0.18))
            layout(host,win)
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in:bounds) else { throw ArchiveError("Missing review image.") }
            host.cacheDisplay(in:bounds,to:bitmap)
            try ScreenProof.check(bitmap,named:"ui-long-check-\(i+1)")
            // A selected warning has a mint frame spanning the inspector.
            // Exclude the title, controls and chart from the pixel sample.
            let sx = bitmap.pixelsWide/1110, sy = bitmap.pixelsHigh/760
            var best = 0
            for y in 120*sy..<485*sy {
                var hits = 0
                for x in stride(from:845,to:1065,by:10) {
                    if let c = bitmap.colorAt(x:x*sx,y:y)?.usingColorSpace(.sRGB),
                       c.greenComponent > 0.69, c.greenComponent-c.redComponent > 0.25, c.blueComponent > 0.53 {
                        hits += 1
                    }
                }
                best = max(best,hits)
            }
            print("LONG visible selection \(i+1) · \(best) mint samples")
            guard best >= 18, model.reviewDraft.selectedNote == note.id else {
                throw ArchiveError("Check \(i+1) was not visibly selected after jumping.")
            }
        }
        let draft = model.reviewDraft
        let first = notes[0]
        precondition(studio.select(.guide))
        draft.jump(in:model,studio:studio,next:true)
        precondition(model.player.point == first.time && draft.selectedNote == first.id)
        precondition(studio.select(.archive))
        draft.desk.page = .chapters
        draft.jump(in:model,studio:studio,next:true)
        precondition(model.player.point == first.time && draft.desk.page == .chapters)
        model.back()
        model.select(card)
        draft.jump(in:model,studio:studio,next:true)
        precondition(model.player.point == 0 && model.reviewDraft.selectedNote == nil)
        session.events[0].atMS = 5_000
        model.entries[take.id] = ShelfEntry(state:.review,session:session)
        model.reviewDraft.jump(in:model,studio:studio,next:true)
        precondition(model.player.point == 5_000 && model.reviewDraft.selectedNote == first.id)
        print("PASS three hours of readings, visible checks, current shortcuts, stale actions ignored and updated positions.")
    }

    static func run() throws {
        setbuf(stdout,nil)
        if CommandLine.arguments.contains("--long-review") { try longReview(); return }
        let check = CommandLine.arguments.contains("--budget")
        var budget = Budget()
        for _ in 0..<(check ? 3 : 1) {
            try benchmark(width:1110,height:760,count:5,budget:&budget)
            try benchmark(width:1110,height:760,count:125,budget:&budget)
            try benchmark(width:706,height:580,count:125,budget:&budget)
        }
        if check { try budget.check() }
    }
}
