// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

// Ask AppKit to terminate only this headless test executable. No window is
// activated and no other process, device or personal shelf is contacted.
@MainActor final class QuitTests: NSObject, NSApplicationDelegate {
    private let quit = StudioQuit()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("QuitTest-\(UUID().uuidString)")
    private lazy var db = CatalogStore(directory:root.appendingPathComponent("Index"))
    private lazy var model = ShelfModel(screen:Screen(),store:db,movies:root.appendingPathComponent("Movies"))
    private let gate = DispatchSemaphore(value:0)
    private let mode = CommandLine.arguments.last!
    private var released = false
    private var requests = 0
    private var restartDrained = false
    private var testWindow: NSWindow?
    private lazy var updates = TapeUpdates(studio:StudioState(library:model),
        defaults:UserDefaults(suiteName:root.lastPathComponent)!)

    static func run(_ app: NSApplication) throws {
        let trial = QuitTests()
        precondition(["idle","input-first","shelf-first","restart"].contains(trial.mode))
        app.setActivationPolicy(trial.mode == "restart" ? .accessory : .prohibited)
        app.delegate = trial
        setbuf(stdout,nil)
        try LocalStore.directory(trial.root)
        DispatchQueue.global().asyncAfter(deadline:.now()+12) {
            print("FAIL AppKit did not finish the synthetic quit.")
            exit(2)
        }
        try LocalStore.directory(trial.model.movies)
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
        let panel = NSWindow(contentRect:NSRect(x:0,y:0,width:800,height:600),styleMask:[.titled],backing:.buffered,defer:false)
        panel.alphaValue = 0
        panel.orderBack(nil)
        testWindow = panel
        updates.attach(to:panel,menu:NSMenu())
        updates.holdsLock = true
        let item = SignedRelease(format:1,repository:SignedRelease.repository,bundle:SignedRelease.identifier,
            version:"1.0",build:101,minimum:"26.0",bytes:1,sha256:"",commit:"")
        updates.fixture(.ready(item.version),pending:.init(id:UUID(),release:item))
        quit.afterDrain = { [self] in
            precondition(model.archiveSaved && requests == 1)
            restartDrained = true
        }
        updates.show()
        DispatchQueue.main.async { [self] in
            precondition(panel.attachedSheet != nil && !updates.mayInstallOnQuit)
            model.screen.backgroundWork = "Fixture export"
            updates.installAndReopen()
            precondition(updates.blocked && panel.attachedSheet != nil)
            model.screen.backgroundWork = nil
            updates.installAndReopen()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if mode == "restart" { testRestart(); return }
        if mode != "idle" {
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

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if mode == "restart" {
            precondition(testWindow?.attachedSheet == nil && updates.mayInstallOnQuit)
            updates.closing()
        }
        let answer = quit.request(model,inputActive:mode == "input-first" || mode == "shelf-first") { requests += 1 }
        precondition(answer == .terminateLater && quit.closing && !model.screen.canQuickRecord)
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
        if mode == "restart" {
            let saved = try! db.load()
            precondition(restartDrained && saved == model.index && saved.tapes.count == 125)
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
