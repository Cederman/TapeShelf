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
        let bundle = root.appendingPathComponent("Tape Shelf.app",isDirectory:true)
        try LocalStore.directory(bundle)
        try LocalStore.directory(bundle.appendingPathComponent("Contents"))
        let info: [String:Any] = [
            "CFBundleIdentifier":SignedRelease.identifier,"CFBundleName":"Tape Shelf","CFBundleExecutable":"evc-preview",
            "CFBundleVersion":"27","CFBundleShortVersionString":"0.24",
            SignedRelease.keyName:Data(repeating:0,count:32).base64EncodedString(),
            "TapeShelfSource":["release":false,"modified":true,"commit":String(repeating:"a",count:40)] as [String:Any]]
        try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0)
            .write(to:bundle.appendingPathComponent("Contents/Info.plist"))
        let local = try UpdateInstall(app:bundle)
        let updates = TapeUpdates(studio:studio,defaults:defaults,distribution:local)
        precondition(updates.version == "Local 0.24  ·  Build 27")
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
        for phase in [CameraMovieStatus.Phase.preparing,.recording,.finishing] {
            screen.movie = CameraMovieStatus(phase:phase)
            precondition(!TapeUpdates.canUpdate(studio) && shelf.transferring)
        }
        screen.movie = nil
        precondition(TapeUpdates.canUpdate(studio) && !shelf.transferring)
        screen.setAirExternal(true)
        precondition(!TapeUpdates.canUpdate(studio))
        screen.setAirExternal(false)
        for property in [\Screen.archiveWindow,\.libraryExport,\.airPreparing,\.routing,\.switching,\.changingLevels] {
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
        try checkOnDemand(updates,defaults:defaults,screen:screen)
        updates.fixture(.current)
        let before = window.contentView!.frame
        let states: [(String,TapeUpdates.Phase)] = [
            ("install-guide",.installGuide),
            ("setup",.setup), ("current",.current),("sign-in",.signIn),("code",.authorizing("DEMO-CODE")),
            ("local-ahead",.local(.init(reason:.higherBuild,version:"0.23",build:26))),
            ("local-changes",.local(.init(reason:.changes,version:"0.24",build:27))),
            ("local-different",.local(.init(reason:.different,version:"0.24",build:27))),
            ("local-unknown",.local(.init(reason:.unknown,version:"0.24",build:27))),
            ("updates",.available("0.25",78_390_000)), ("downloading",.downloading(0.54)),
            ("ready",.ready("0.25")), ("update-help",.help(UpdateInstall.locationIssue.reason)),
            ("reconnect",.reconnect("Check your internet connection and try again. If your GitHub session expired, sign in again."))]
        for (name,phase) in states {
            updates.fixture(phase)
            if name == "ready" { updates.preference = .install }
            window.layoutIfNeeded()
            let visible = ["ready","updates","sign-in","local-ahead","local-changes"].contains(name)
            precondition(menu.items.first?.title == "Check for Updates…" && menu.items.first?.target === updates)
            precondition(window.titlebarAccessoryViewControllers.count == (visible ? 1 : 0))
            precondition(window.contentView!.frame == before && window.attachedSheet == nil)
            if let accessory = window.titlebarAccessoryViewControllers.first {
                let box = accessory.view.frame
                precondition(box.width > 100 && box.height > 15 && box.width < 230)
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
        try render(UpdateNotice(label:"Update available",version:"0.25",symbol:"arrow.down.circle.fill",show:{}).background(Enamel.night),
                   as:"notice",width:184,height:28)
        try render(UpdateNotice(label:"Local build ahead",version:"",symbol:"arrow.up.circle",show:{}).background(Enamel.night),
                   as:"local-notice",width:184,height:28)
        try render(UpdateNotice(label:"Local build ahead",version:"",symbol:"arrow.up.circle",show:{}).background(Enamel.night),
                   as:"local-notice-large",width:190,height:28,enhanced:true)
        // A window that has never been ordered on screen queues its sheets.
        // Verify the live sheet separately in the installed application.
        updates.fixture(.current)
        precondition(window.titlebarAccessoryViewControllers.isEmpty && menu.items.first?.title == "Check for Updates…")
        print("PASS on-demand checks, pending downloads, title bar, two text sizes, preferences and capture, export, AirPlay and review guards.")
    }

    private static func checkOnDemand(_ updates: TapeUpdates,defaults: UserDefaults,screen: Screen) throws {
        let item = SignedRelease(format:1,repository:SignedRelease.repository,bundle:SignedRelease.identifier,
            version:"0.25",build:28,minimum:"26.0",bytes:120,sha256:"test",commit:"")
        let latest = UpdateInstall.Offer(item:item,metadata:Data(),asset:.init(id:1,name:SignedRelease.archive,
            size:item.bytes,state:"uploaded"))
        let pending = UpdateInstall.Pending(id:UUID(),release:item)
        try LocalStore.directory(pending.root)
        defer { pending.discard(); updates.simulatedCheck = nil; updates.holdsLock = false }
        updates.holdsLock = true
        updates.fixture(.current)
        let comparison = UpdateInstall.Difference(reason:.changes,version:"0.24",build:27)
        updates.preference = .install
        defaults.set(Date(),forKey:TapeUpdates.checkedKey)
        updates.simulatedCheck = .success(.local(comparison))
        screen.capture = CaptureProgress(phase:.writing)
        updates.simulateTimer()
        precondition(updates.phase == .current)
        screen.capture = nil
        updates.simulateTimer()
        precondition(updates.phase == .local(comparison) && !updates.mayInstallOnQuit)
        updates.download()
        precondition(updates.phase == .local(comparison))
        updates.simulatedCheck = .failure(GitHubIssue.offline)
        updates.check()
        guard case .reconnect = updates.phase else { preconditionFailure("An offline check claimed a match.") }
        for preference in TapeUpdates.Preference.allCases {
            updates.preference = preference
            let recent = Date().addingTimeInterval(-2)
            defaults.set(recent,forKey:TapeUpdates.checkedKey)
            updates.simulatedCheck = .success(.current)
            updates.simulateTimer()
            precondition(defaults.object(forKey:TapeUpdates.checkedKey) as? Date == recent)
            updates.check()
            precondition(updates.phase == .current && updates.preference == preference)
            precondition((defaults.object(forKey:TapeUpdates.checkedKey) as! Date) > recent)
        }
        // Even in automatic mode, a check during capture can only show the offer.
        screen.capture = CaptureProgress(phase:.writing)
        updates.simulatedCheck = .success(.available(latest))
        updates.check()
        precondition(updates.phase == .available(item.version,item.bytes) && updates.blocked)
        try render(UpdateSheet(model:updates),as:"updates-busy-large",width:517,height:508,enhanced:true)
        updates.download()
        precondition(!updates.mayInstallOnQuit && updates.phase == .available(item.version,item.bytes))
        updates.simulatedCheck = .success(.current)
        updates.simulateTimer()
        precondition(updates.phase == .available(item.version,item.bytes))
        screen.capture = nil
        updates.simulateTimer()
        precondition(updates.phase == .current)
        updates.simulatedCheck = .success(.available(latest))
        updates.fixture(.ready(item.version),pending:pending)
        updates.check()
        precondition(updates.phase == .ready(item.version) && updates.mayInstallOnQuit)
        let lastSuccess = defaults.object(forKey:TapeUpdates.checkedKey) as! Date
        updates.simulatedCheck = .failure(GitHubIssue.offline)
        updates.check()
        precondition(updates.checkNote != nil && updates.phase == .ready(item.version) && updates.mayInstallOnQuit)
        precondition(defaults.object(forKey:TapeUpdates.checkedKey) as? Date == lastSuccess)
        precondition(FileManager.default.fileExists(atPath:pending.root.path))
        try render(UpdateSheet(model:updates),as:"ready-offline-large",width:517,height:508,enhanced:true)
        updates.simulatedCheck = .success(.local(comparison))
        updates.check()
        precondition(updates.phase == .local(comparison) && updates.checkNote == nil && !updates.mayInstallOnQuit)
        precondition(!FileManager.default.fileExists(atPath:pending.root.path))
        updates.preference = .notify
        updates.simulatedCheck = .success(.available(latest))
        updates.check()
        precondition(updates.phase == .available(item.version,item.bytes) && !updates.blocked)
        updates.simulatedCheck = .failure(GitHubIssue.signIn)
        updates.check()
        precondition(updates.phase == .signIn)
    }
}
