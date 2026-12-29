// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Optional, explicitly launched keyboard and VoiceOver rehearsal. No USB
// session, input feed or personal shelf boot. Only --editor uses the
// player and media helpers, with a freshly generated temporary project.
@MainActor private struct AbsentElgato: CaptureBackend {
    func discover(_ completion: @escaping ([CaptureSource]) -> Void) { completion([]) }
    func open(_ request: CaptureRequest, output: CaptureOutput,
              completion: @escaping (Result<any CaptureConnection,CaptureEnd>) -> Void) {
        completion(.failure(.unavailable))
    }
}

@MainActor final class InterfaceLab: NSObject, NSApplicationDelegate {
    private let editor = CommandLine.arguments.contains("--editor")
    private let combined = CommandLine.arguments.contains("--inputs")
    private lazy var cameraLab = combined || CommandLine.arguments.contains("--camera") ? CameraFixture() : nil
    private lazy var screen: Screen = {
        guard let cameraLab else { return Screen(monitorAudio:MonitorAudio { SilentOutput() },allowsNewRecordings:false) }
        let camera = CameraPreview(backend:cameraLab)
        return Screen(allowsNewRecordings:false,inputs:combined ? .all(camera) : .preview(camera))
    }()
    private lazy var input = CaptureCoordinator(screen:screen,backend:AbsentElgato())
    private let root: URL = {
        // Use the physical build directory when available. Archive rejects
        // paths through symlinks (including the usual /var temporary path)
        // when measuring a recording's storage.
        let build = Bundle.main.bundleURL.deletingLastPathComponent()
        let base = build.lastPathComponent == ".build" ? build : FileManager.default.temporaryDirectory
        return base.resolvingSymlinksInPath().appendingPathComponent("TapeShelf-Lab-" + UUID().uuidString)
    }()
    private lazy var model = ShelfModel(screen:screen,store:CatalogStore(directory:root.appendingPathComponent("Shelf")),movies:root)
    private lazy var studio = StudioState(library:model)
    private var window: NSWindow!
    private var sampleExport: ExportSummary?
    private let readingMenu = ReadingMenu()
    private lazy var studioMenu = StudioMenu(studio)

    func applicationDidFinishLaunching(_ note: Notification) {
        if let cameraLab {
            cameraLab.rehearsing = true
            input.start()
        } else { screen.handleDisconnect(1) }
        screen.destination = root
        screen.showShelf = { [weak self] _ in self?.archive() }
        screen.showGuide = { [weak self] in self?.guide() }
        model.live = { [weak self] in self?.monitor() }
        model.blocked = true
        if editor {
            addWindows()
            archive()
            model.progress = "Preparing the 92-second test recording…"
            let directory = root
            DispatchQueue.global(qos:.userInitiated).async {
                let result = Result { try EditorFixture.generate(in:directory) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.model.progress = nil
                    if case let .failure(error) = result { self.model.notice = error.localizedDescription; return }
                    self.model.blocked = false
                    self.model.player.muted = true
                    self.model.boot()
                }
            }
            return
        }
        Self.populate(model,root:root,possibleChapter:true)
        if CommandLine.arguments.contains("--long") {
            let duration = 10_800_000
            var edits = TapeEdits()
            edits.chapters = (1...539).map { ApprovedChapter(atMS:$0*20_000,title:"Scene \($0+1)") }
            model.index.tapes[0].takes[0].duration = duration
            model.index.tapes[0].takes[0].decisions = edits
            model.rehearsalSeed = { desk,clip in
                ReviewDeskTests.seed(desk,clip)
                guard desk.fixture else { return }
                let tiles = desk.film
                desk.activity = nil
                desk.suggestions = []
                desk.film = clip.edits.chapters.enumerated().map { i,c in
                    TapeThumbnail(atMS:c.atMS+480,rgb:tiles[(i*18)%tiles.count].rgb)
                }
            }
        }
        addWindows()
    }

    static func populate(_ model: ShelfModel, root: URL, possibleChapter: Bool = false) {
        FixtureShelf.populate(model,root:root)
        model.rehearsalSeed = { desk,clip in
            ReviewDeskTests.seed(desk,clip)
            if possibleChapter && desk.fixture {
                desk.suggestions.append(TapeChapter(atMS:76_000,kind:.resume,strength:0.4,
                    detail:"Check the picture after a signal break.",possible:true,beforeMS:68_960))
            }
        }
    }

    private func addWindows() {
        add(TapeStudio(state:studio,reconnect:{ [weak self] in
            if self?.combined == true { self?.screen.devices?.refresh(retry:true) }
            else { self?.attach() }
        }),editor ? "Editor" : combined ? "Video Sources" : cameraLab == nil ? "Studio" : "Camera Preview",1110,760)
        let menu = NSMenu()
        let main = NSMenu()
        let item = NSMenuItem()
        item.submenu = main
        menu.addItem(item)
        main.addItem(withTitle:"Synthetic input",action:#selector(monitor),keyEquivalent:"1").target = self
        main.addItem(withTitle:"Sample shelf",action:#selector(archive),keyEquivalent:"2").target = self
        main.addItem(withTitle:"Tape guide",action:#selector(guide),keyEquivalent:"3").target = self
        if cameraLab != nil {
            for (i,title) in ["Deny camera access","Unplug video source","Wait for frames","Show test card","Send unsupported format"].enumerated() {
                let item = main.addItem(withTitle:title,action:#selector(rehearseCamera(_:)),keyEquivalent:String(i+4))
                item.tag = i+4
                item.target = self
            }
        } else if !editor {
            main.addItem(withTitle:"Simulate status change",action:#selector(status),keyEquivalent:"4").target = self
            main.addItem(withTitle:"Simulate missing USB",action:#selector(unplug),keyEquivalent:"5").target = self
            main.addItem(withTitle:"Simulate device without signal",action:#selector(attach),keyEquivalent:"6").target = self
            main.addItem(withTitle:"Simulate PAL lock",action:#selector(lock),keyEquivalent:"7").target = self
            main.addItem(withTitle:"Simulate interrupted input",action:#selector(interrupt),keyEquivalent:"8").target = self
        }
        if !editor {
            main.addItem(withTitle:"Advance sample export",action:#selector(advanceExport),keyEquivalent:"9").target = self
        }
        main.addItem(withTitle:"Toggle minimum window",action:#selector(resizeLab),keyEquivalent:"0").target = self
        readingMenu.add(to:main)
        studioMenu.install(in:menu,application:main,name:"Interface Lab")
        _ = StudioMenu.windowMenu(in:menu,for:window)
        main.addItem(withTitle:"Quit Interface Lab",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        NSApp.mainMenu = menu
        studioMenu.installHelp(in:menu,guideTarget:self,guideAction:#selector(guide))
        monitor()
        NSApp.activate(ignoringOtherApps:true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard editor else { return .terminateNow }
        return model.transferring || screen.exportJob != nil || model.busy || model.progress != nil ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ note: Notification) {
        if editor {
            model.player.clear()
            try? FileManager.default.removeItem(at:root)
        }
    }

    private func add<V: View>(_ rootView: V, _ title: String, _ width: CGFloat, _ height: CGFloat) {
        let w = StudioWindow(contentRect:NSRect(x:0,y:0,width:width,height:height),
                           styleMask:[.titled,.resizable,.closable,.miniaturizable],backing:.buffered,defer:false)
        w.studio = studio
        w.title = "Interface Lab · " + title
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.appearance = NSAppearance(named:.darkAqua)
        w.contentView = NSHostingView(rootView:rootView.tapeAppearance())
        w.setContentSize(NSSize(width:width,height:height))
        w.center()
        w.contentMinSize = StudioState.minimum
        window = w
    }

    private func show(_ destination: StudioPage) {
        guard window.attachedSheet == nil else { return }
        studio.select(destination)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func resizeLab() {
        window.setContentSize(window.contentLayoutRect.width > StudioState.minimum.width
                              ? StudioState.minimum : NSSize(width:1110,height:760))
        window.center()
    }

    @objc private func monitor() { show(.live) }
    @objc private func archive() { show(.archive) }
    @objc private func guide() { show(.guide) }
    @objc private func rehearseCamera(_ item: NSMenuItem) {
        if let camera = screen.devices { cameraLab?.simulate(item.tag,on:camera) }
    }
    @objc private func unplug() { screen.handleDisconnect(1) }
    @objc private func attach() { ConnectionTests.waitForVideo(screen) }
    @objc private func lock() { ConnectionTests.showVideo(screen) }
    @objc private func interrupt() {
        if screen.capture?.phase == .writing { screen.capture?.phase = .interrupted }
        screen.handleDisconnect(2)
    }
    static func sampleMKV(_ model: ShelfModel) -> ExportSummary? {
        guard let clip = model.take, model.ready?.state.canReview == true, clip.duration > 0 else { return nil }
        let origin = model.ready?.session?.segments.first?.startMS ?? clip.project?.originMS ?? 0
        let markers = try? MKVMarker.snapshot(clip.edits.chapters,origin:origin,end:clip.duration)
        return ExportSummary(file:model.movies.appendingPathComponent("Recording.mkv"),
                             durationMS:clip.duration,chapters:markers?.count ?? clip.edits.chapters.count)
    }

    @objc private func advanceExport() {
        guard studio.page == .archive, window.attachedSheet == nil else { return }
        if let job = screen.exportJob, let sample = sampleExport {
            let value = job.progress
            if value.cancelling {
                model.rehearseExport(job,outcome:.cancelled)
                sampleExport = nil
            } else if value.pass == 1 {
                job.update(.copy,sample.durationMS*55/100,sample.durationMS,"Picture & sound",lossless:true)
            } else if value.pass == 2 {
                job.update(.validate,3,4,"Checking chapters",lossless:true)
            } else {
                job.update(.published,1,1,"MKV ready",lossless:true)
                model.rehearseExport(job,outcome:.saved(sample))
                sampleExport = nil
            }
        } else if model.inReview && !model.reviewDraft.changing && model.exportPage == nil {
            guard model.reviewDraft.desk.saveName(model), let summary = Self.sampleMKV(model) else { return }
            sampleExport = summary
            let job = ReviewJob()
            job.update(.checkSource,3,20,"Checking capture",lossless:true)
            model.rehearseExport(job)
        }
    }
    @objc private func status() {
        switch screen.capture?.phase {
        case nil:
            screen.originalProfile = screen.profile
            screen.capture = CaptureProgress(phase:.writing,receivedMS:62100,verifiedMS:60000,video:1552,audio:2_980_800,checked:4,moments:1,pendingMS:2100,
                                            sceneScan:.init(throughMS:45_000))
        case .writing: screen.capture?.phase = .interrupted
        case .interrupted: screen.capture?.phase = .verified
        default: screen.capture = nil
        }
    }
}
