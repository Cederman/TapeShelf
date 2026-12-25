// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

extension InterfaceTests {
    static func updateScreens() throws {
        let suite = "TapeShelf.UI." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try LocalStore.directory(root)
        defer { defaults.removePersistentDomain(forName:suite); try? FileManager.default.removeItem(at:root) }
        let screen = Screen()
        let shelf = ShelfModel(screen:screen,store:CatalogStore(directory:root.appendingPathComponent("Index")),
                               movies:root.appendingPathComponent("Movies"))
        let studio = StudioState(library:shelf)
        let updates = TapeUpdates(studio:studio,defaults:defaults)
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:900,height:600),styleMask:[.titled,.closable,.resizable],
                              backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named:.darkAqua)
        window.title = "Tape Shelf"
        defer { updates.closing(); window.close() }
        let menu = NSMenu()
        updates.attach(to:window,menu:menu)
        precondition(updates.preference == .manual && !TapeUpdates.canUpdate(studio))
        precondition(updates.needsSetup && TapeUpdates.releases.path == "/Cederman/TapeShelf/releases/latest")
        updates.fixture(.setup)
        updates.dismiss()
        precondition(updates.phase == .idle && !TapeUpdates(studio:studio,defaults:defaults).needsSetup)
        defaults.removeObject(forKey:TapeUpdates.preferenceKey)
        updates.fixture(.setup)
        updates.enableAutomaticUpdates()
        let nextLaunch = TapeUpdates(studio:studio,defaults:defaults)
        precondition(nextLaunch.automatic && !nextLaunch.needsSetup)
        updates.fixture(.idle)
        updates.preference = .manual
        try LocalStore.directory(shelf.movies)
        shelf.boot()
        let limit = Date().addingTimeInterval(6)
        while !shelf.archiveSaved && Date() < limit { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
        precondition(TapeUpdates.canUpdate(studio))
        for phase in [CaptureProgress.Phase.preparing,.armed,.writing,.paused,.interrupted,.finishing] {
            screen.capture = CaptureProgress(phase:phase)
            precondition(!TapeUpdates.canUpdate(studio))
        }
        screen.capture = nil
        for property in [\Screen.archiveWindow,\.libraryExport,\.airExternal,\.airPreparing,\.routing,\.switching,\.changingLevels] {
            screen[keyPath:property] = true
            precondition(!TapeUpdates.canUpdate(studio))
            screen[keyPath:property] = false
        }
        shelf.inReview = true
        precondition(!TapeUpdates.canUpdate(studio))
        shelf.inReview = false
        shelf.transferring = true
        precondition(!TapeUpdates.canUpdate(studio))
        shelf.transferring = false
        precondition(TapeUpdates.canUpdate(studio))
        updates.fixture(.current)
        updates.preference = .notify
        precondition(TapeUpdates(studio:studio,defaults:defaults).preference == .notify)
        updates.fixture(.signIn)
        precondition(window.titlebarAccessoryViewControllers.count == 1)
        updates.preference = .manual
        precondition(window.titlebarAccessoryViewControllers.isEmpty)
        updates.preference = .notify
        precondition(window.titlebarAccessoryViewControllers.count == 1)
        updates.fixture(.current)
        let before = window.contentView!.frame
        let states: [(String,TapeUpdates.Phase)] = [
            ("install-guide",.installGuide),
            ("setup",.setup), ("current",.current),("sign-in",.signIn),("code",.authorizing("DEMO-CODE")),
            ("updates",.available("0.23",78_390_000)), ("downloading",.downloading(0.54)),
            ("ready",.ready("0.23")), ("update-help",.help(UpdateInstall.locationIssue.reason)),
            ("reconnect",.reconnect("Check your internet connection and try again. If your GitHub session expired, sign in again."))]
        for (name,phase) in states {
            updates.fixture(phase)
            if name == "ready" { updates.preference = .install }
            window.layoutIfNeeded()
            let visible = ["ready","updates","sign-in"].contains(name)
            precondition(window.titlebarAccessoryViewControllers.count == (visible ? 1 : 0))
            precondition(window.contentView!.frame == before && window.attachedSheet == nil)
            if let accessory = window.titlebarAccessoryViewControllers.first {
                let box = accessory.view.frame
                precondition(box.width > 100 && box.height > 15 && box.width < 230)
                precondition(menu.items.first?.title == (name == "ready" ? "Update ready…" : name == "sign-in" ? "Connect GitHub…" : "Update available…"))
            }
            for large in [false,true] {
                let style = ReadingStyle(large:large,strong:large)
                let sheet = UpdateSheet(model:updates)
                let view = NSHostingView(rootView:sheet.tapeAppearance(style))
                let size = view.fittingSize
                precondition(size.width >= 460 && size.width < 620 && size.height < 548)
                try render(sheet,as:name + (large ? "-large" : ""),width:size.width,height:size.height,enhanced:large)
            }
        }
        try render(UpdateNotice(label:"Update available",version:"0.23",ready:false,show:{}).background(Enamel.night),
                   as:"notice",width:184,height:28)
        // A window that has never been ordered on screen queues its sheets.
        // Verify the live sheet separately in the installed application.
        updates.fixture(.current)
        precondition(window.titlebarAccessoryViewControllers.isEmpty && menu.items.first?.title == "Check for Updates…")
        print("PASS update title bar, two text sizes, user preferences and capture, export, AirPlay and review guards.")
    }
}
