// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Ask AppKit to terminate only this headless test executable. No window is
// activated and no other process, device or personal shelf is contacted.
@MainActor final class QuitTests: NSObject, NSApplicationDelegate {
    private let quit = StudioQuit()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("QuitTest-\(UUID().uuidString)")
    private lazy var db = CatalogStore(directory:root.appendingPathComponent("Index"))
    private lazy var model = ShelfModel(screen:Screen(),store:db,movies:root.appendingPathComponent("Movies"))
    private let gate = DispatchSemaphore(value:0)
    private let mode = CommandLine.arguments.last!
    private var connectionTest: Bool { mode == "pending-open" || mode == "pending-stop" }
    private let backend = CaptureFixture()
    private lazy var input = CaptureCoordinator(screen:model.screen,backend:backend)
    private var recordingID: UUID?
    private var recordingTest: Bool { mode == "recording" || mode == "recording-retry" || mode == "index-retry" }
    private var keptRecording = false
    private var saveLock: DiskLease?
    private var failedWrites = 0
    private var released = false
    private var requests = 0
    private var restartDrained = false
    private var restartAttempts = 0
    private var testWindow: NSWindow?
    private lazy var updates = TapeUpdates(studio:StudioState(library:model),
        defaults:UserDefaults(suiteName:root.lastPathComponent)!)

    static func run(_ app: NSApplication) throws {
        let trial = QuitTests()
        precondition(trial.connectionTest || ["idle","input-first","shelf-first","restart","recording","recording-retry","index-retry","save-retry"].contains(trial.mode))
        app.setActivationPolicy(trial.mode == "restart" || trial.mode == "recording" ? .accessory : .prohibited)
        app.delegate = trial
        setbuf(stdout,nil)
        try LocalStore.directory(trial.root)
        DispatchQueue.global().asyncAfter(deadline:.now()+12) {
            print("FAIL AppKit did not finish the synthetic quit.")
            exit(2)
        }
        try LocalStore.directory(trial.model.movies)
        if trial.mode == "index-retry" {
            try LocalStore.directory(trial.db.directory)
            try Data("unreadable index".utf8).write(to:trial.db.index)
        }
        trial.model.boot()
        while trial.model.busy { RunLoop.main.run(until:Date().addingTimeInterval(0.002)) }
        ConnectionTests.showVideo(trial.model.screen)
        trial.model.screen.backgroundWork = "Fixture export"
        precondition(trial.quit.request(trial.model,inputActive:false) { preconditionFailure() } == .terminateCancel)
        trial.model.screen.backgroundWork = nil
        precondition(!trial.quit.closing && trial.model.screen.canQuickRecord)
        withExtendedLifetime(trial) { app.run() }
        preconditionFailure("AppKit returned without terminating.")
    }

    // Exercise the real sheet completion. A timer that calls terminate
    // directly in this test would miss a deadlock in the restart button.
    private func testRestart() {
        FixtureShelf.populate(model,root:root)
        try! LocalStore.directory(db.directory)
        let panel = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled],backing:.buffered,defer:false)
        panel.alphaValue = 0
        panel.orderBack(nil)
        testWindow = panel
        let menu = NSMenu()
        updates.attach(to:panel,menu:menu)
        updates.holdsLock = true
        let item = SignedRelease(format:1,repository:SignedRelease.repository,bundle:SignedRelease.identifier,
            version:"1.0",build:101,minimum:"26.0",bytes:1,sha256:"",commit:"")
        updates.fixture(.ready(item.version),pending:.init(id:UUID(),release:item))
        quit.saveFailed = { [self] _ in
            failedWrites += 1
            precondition(failedWrites == 1 && requests == 0 && !quit.closing)
            updates.cancelQuit()
            precondition(menu.items.first?.isEnabled == true && updates.phase == .ready(item.version))
            precondition(!updates.mayInstallOnQuit)
            saveLock = nil
            precondition(model.persist())
            StudioQuit.nextTurn { [self] in
                updates.show()
                DispatchQueue.main.async { [self] in
                    precondition(panel.attachedSheet != nil)
                    updates.installAndReopen()
                }
            }
        }
        updates.show()
        DispatchQueue.main.async { [self] in
            precondition(panel.attachedSheet != nil && !updates.mayInstallOnQuit)
            model.screen.backgroundWork = "Fixture export"
            updates.installAndReopen()
            precondition(updates.blocked && panel.attachedSheet != nil)
            model.screen.backgroundWork = nil
            updates.installAndReopen()
            let badge = panel.titlebarAccessoryViewControllers[0].view
            let size = badge.frame.size
            badge.setFrameSize(NSSize(width:226,height:28))
            let image = badge.bitmapImageRepForCachingDisplay(in:badge.bounds)!
            badge.cacheDisplay(in:badge.bounds,to:image)
            badge.setFrameSize(size)
            try! ScreenProof.check(image,named:"ui-update-restart")
            guard menu.items.first?.isEnabled == false else {
                print("FAIL Check for Updates is still enabled after Update & Reopen.")
                exit(2)
            }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if mode == "restart" { testRestart(); return }
        if recordingTest {
            if mode != "recording" {
                if mode == "recording-retry" {
                    try! LocalStore.directory(db.directory)
                    saveLock = try! DiskLease(db.directory)
                }
                quit.saveFailed = { [self] reason in
                    failedWrites += 1
                    precondition(failedWrites == 1 && requests == 0 && !quit.closing && !reason.isEmpty)
                    precondition(!model.archiveSaved && recordingID != nil)
                    if mode == "index-retry" {
                        let bytes = try! Data(contentsOf:db.index)
                        precondition(bytes == Data("unreadable index".utf8) && model.index.tapes.isEmpty)
                        try! LocalStore.json(FamilyCatalog(),at:db.index)
                    } else {
                        precondition(model.index.tapes.first?.takes.first?.id == recordingID)
                        saveLock = nil
                    }
                    StudioQuit.nextTurn { NSApp.terminate(nil) }
                }
            }
            let screen = model.screen
            screen.destination = model.movies
            screen.shelfUpdate = { [weak self] folder,copy in self?.model.receive(folder,copy:copy) }
            screen.quitWhenSaved = { [self] in
                precondition(keptRecording && !screen.hasCapture && screen.activeWriter == nil && screen.activity == nil)
                precondition(screen.archive?.finished == true && screen.capture?.video == 20)
                precondition(!screen.stopSheetVisible && testWindow?.attachedSheet == nil)
                precondition(screen.recordingSummary?.id == screen.archive?.id)
                recordingID = screen.archive!.id
                NSApp.terminate(nil)
            }
            if mode == "recording" {
                let studio = StudioState(library:model)
                precondition(studio.select(.archive))
                let panel = NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:660),styleMask:[.titled],backing:.buffered,defer:false)
                panel.alphaValue = 0
                panel.contentView = NSHostingView(rootView:TapeStudio(state:studio))
                panel.orderBack(nil)
                testWindow = panel
                model.live = { precondition(studio.select(.live)) }
            }
            screen.quickRecord()
            quitDuringRecording()
            return
        }
        if connectionTest {
            input.connect()
            if mode == "pending-stop" {
                backend.latest.resolve()
                backend.latest.output.inputLost()
            }
        } else if mode == "save-retry" {
            InterfaceLab.populate(model,root:root)
            model.select(model.index.tapes[0])
            let desk = model.reviewDraft.desk
            let chapter = ApprovedChapter(atMS:4000,title:"Original")
            precondition(desk.edit(model) { try $0.approve(chapter) })
            desk.pendingName = (chapter.id,"Last edit before Quit")
            model.index.style = .list
            try! LocalStore.directory(db.directory)
            saveLock = try! DiskLease(db.directory)
            quit.saveFailed = { [self] message in
                failedWrites += 1
                precondition(!message.isEmpty && failedWrites == 1 && requests == 0 && !quit.closing)
                precondition(!model.archiveSaved && model.screen.canQuickRecord && model.index.tapes.count == 125)
                saveLock = nil
                StudioQuit.nextTurn { NSApp.terminate(nil) }
            }
        } else if mode != "idle" {
            FixtureShelf.populate(model,root:root)
            model.remember(root.appendingPathComponent("First")) { [gate] db,snapshot in
                guard gate.wait(timeout:.now()+7) == .success else { throw ArchiveError("Catalog gate timed out.") }
                return try db.commit(snapshot)
            }
            model.remember(root.appendingPathComponent("Second"))
            model.index.style = .list
        }
        // Deliver an ordinary main-run-loop action, never an Apple event.
        Timer.scheduledTimer(withTimeInterval:0.02,repeats:false) { _ in
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }

    private func quitDuringRecording() {
        let screen = model.screen
        guard screen.capture?.phase == .writing else {
            precondition(screen.hasCapture,screen.capture?.warning ?? "Recorder stopped")
            DispatchQueue.main.asyncAfter(deadline:.now()+0.01) { [self] in quitDuringRecording() }
            return
        }
        let picture = Data(repeating:100,count:PALTransport.videoSize)
        let sound = Data(repeating:0,count:384*4)
        func record(_ frames: Range<Int>) {
            for i in frames {
                let t = UInt64(1_000_000_000+i*40_000_000)
                for j in 1...5 {
                    sound.withUnsafeBytes { b in
                        screen.archive(video:false,time:t+UInt64(j*8_000_000),bytes:b.baseAddress!,length:b.count,intact:true)
                    }
                }
                picture.withUnsafeBytes { b in
                    screen.archive(video:true,time:t+40_000_000,bytes:b.baseAddress!,length:b.count,intact:true)
                }
            }
        }
        record(0..<5)
        NSApp.terminate(nil)
        let first = screen.stopRequest!
        if mode == "recording" {
            // Let SwiftUI actually mount the sheet after navigating from
            // Archive. Send Return directly to this test window only.
            whenSheet(true) { [self] in
                record(5..<10)
                let sheet = testWindow!.attachedSheet!
                let enter = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
                    windowNumber:sheet.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",
                    isARepeat:false,keyCode:36)!
                sheet.sendEvent(enter)
                whenSheet(false) { [self] in
                    precondition(screen.stopRequest == nil && screen.activeWriter?.recording == true)
                    print("PASS Quit from Archive opened the recording sheet. Return kept the writer active.")
                    keptRecording = true
                    record(10..<15)
                    withPausedReplay {
                        NSApp.terminate(nil)
                        self.whenSheet(true) {
                            let second = screen.stopRequest!
                            precondition(first != second && second.quitting)
                            record(15..<20)
                            screen.confirmStop(second)
                        }
                    }
                }
            }
            return
        }
        record(5..<10)
        NSApp.terminate(nil)
        precondition(screen.stopRequest == first && first.quitting && !first.disarm)
        screen.stopRequest = nil
        keptRecording = true
        record(10..<15)
        NSApp.terminate(nil)
        let second = screen.stopRequest!
        screen.confirmStop(first)
        precondition(first != second && screen.stopRequest == second && screen.activeWriter?.recording == true)
        record(15..<20)
        screen.confirmStop(second)
        precondition(screen.hasCapture && screen.stopRequest == nil && requests == 0)
    }

    // The final recording can arrive on the shelf as Quit is saving it.
    // Ask to quit again on an earlier frame while capture is still active.
    private func withPausedReplay(_ perform: @escaping @MainActor () -> Void) {
        let screen = model.screen
        if !screen.watchingReplay, screen.canReplay, screen.replay.end > 200 {
            screen.replay.toggle()
            screen.replay.jump(to:160)
        }
        guard screen.replay.visible?.stamp == 160 else {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.02) { [self] in withPausedReplay(perform) }
            return
        }
        precondition(!screen.replay.playing && screen.activeWriter?.recording == true)
        perform()
    }

    private func whenSheet(_ visible: Bool, perform: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.05) { [self] in
            if model.screen.stopSheetVisible == visible && (testWindow?.attachedSheet != nil) == visible { perform() }
            else { whenSheet(visible,perform:perform) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if connectionTest {
            let connection = backend.latest
            precondition(input.working && connection.stops == (mode == "pending-stop" ? 1 : 0))
            return quit.request(model,input:input) { [self] in
                requests += 1
                DispatchQueue.main.asyncAfter(deadline:.now()+0.05) { [self] in
                    if mode == "pending-open" {
                        connection.resolve()
                        connection.output.connected(.evc)
                    }
                    precondition(quit.closing && input.working && connection.stops == 1)
                    input.connect(arrival:true)
                    released = true
                    connection.finish()
                }
            }
        }
        if mode == "restart" {
            precondition(testWindow?.attachedSheet == nil && updates.mayInstallOnQuit)
            restartAttempts += 1
            if restartAttempts == 1 { saveLock = try! DiskLease(db.directory) }
            quit.afterDrain = { [self] in
                precondition(model.archiveSaved && requests == 1 && restartAttempts == 2)
                restartDrained = true
            }
        }
        let answer = quit.request(model,inputActive:mode == "input-first" || mode == "shelf-first") { self.requests += 1 }
        if model.screen.hasCapture {
            precondition(recordingTest && answer == .terminateCancel && !quit.closing && requests == 0)
            precondition(model.screen.activeWriter?.recording == true && model.screen.activity != nil)
            return answer
        }
        precondition(answer == .terminateLater && quit.closing && !model.screen.canQuickRecord)
        if mode == "restart" { updates.closing() }
        precondition(quit.request(model,inputActive:true) { preconditionFailure() } == .terminateLater)
        if mode == "input-first" {
            precondition(model.busy)
            released = true
            quit.inputClosed()
            DispatchQueue.global().asyncAfter(deadline:.now()+0.12) { [gate] in gate.signal() }
        } else if mode == "shelf-first" {
            gate.signal()
            afterShelf()
        }
        return answer
    }
    private func afterShelf() {
        if model.busy {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.02) { [self] in afterShelf() }
        } else {
            // A final folder can arrive after the initial save and before
            // the USB worker has actually released its handle.
            model.remember(root.appendingPathComponent("Third"))
            precondition(model.busy)
            released = true
            quit.inputClosed()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        precondition(requests == 1 && !model.busy && model.notice == nil)
        if connectionTest {
            precondition(released && !input.working && backend.opens.count == 1 && model.screen.hardware == nil)
        } else if recordingTest {
            precondition(failedWrites == (mode == "recording" ? 0 : 1))
            let saved = try! db.load()
            precondition(recordingID != nil && saved.tapes.first?.takes.first?.id == recordingID && model.archiveSaved)
            if mode == "recording" {
                precondition(saved.review?.clip == recordingID && saved.review?.time == 160)
                print("PASS Finish and Quit kept the paused Replay position on the newly registered tape.")
            }
        } else if mode == "save-retry" {
            let saved = try! db.load()
            precondition(failedWrites == 1 && model.archiveSaved && saved == model.index && saved.style == .list)
            precondition(saved.tapes.first?.takes.first?.edits.chapters.first?.title == "Last edit before Quit")
        } else if mode == "restart" {
            let saved = try! db.load()
            precondition(restartDrained && failedWrites == 1 && saved == model.index && saved.tapes.count == 125)
        } else if mode != "idle" {
            precondition(released)
            let saved = try! db.load()
            let names = saved.roots.map { URL(fileURLWithPath:$0).lastPathComponent }
            precondition(names == (mode == "input-first" ? ["First","Second"] : ["First","Second","Third"]))
            precondition(saved == model.index && saved.style == .list && saved.tapes.count == 125)
        }
        try! FileManager.default.removeItem(at:root)
        print("PASS AppKit quit \(mode), one shutdown, recorder gated, shelf durable before exit.")
    }
}
