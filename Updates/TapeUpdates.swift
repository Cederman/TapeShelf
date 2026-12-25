// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor final class TapeUpdates: NSObject, ObservableObject {
    enum Phase: Equatable {
        case idle, checking, signIn, authorizing(String?), available(String,Int), downloading(Double), current, ready(String), help(String), reconnect(String)
    }
    enum Preference: String, CaseIterable {
        case manual = "Check manually"
        case notify = "Notify me"
        case install = "Update when I quit"
    }
    static let preferenceKey = "TapeShelf.updatePreference"
    static let checkedKey = "TapeShelf.lastReleaseCheck"
    static let releases = URL(string:"https://github.com/Cederman/TapeShelf/releases/latest")!
    static let authorize = URL(string:"https://github.com/login/device")!
    private let studio: StudioState
    private let distribution: UpdateInstall?
    private weak var panel: NSWindow?
    private weak var menuItem: NSMenuItem?
    private var sheet: NSWindow?
    private var notice: NSTitlebarAccessoryViewController?
    private var offer: UpdateInstall.Offer?
    private var client: PrivateGitHub?
    private var timer: Timer?
    private var pending: UpdateInstall.Pending?
    private var requestedRestart = false
    private var quitting = false
    var holdsLock = false
    @Published private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { reflectStatus() } }
    }
    @Published private(set) var blocked = false
    @Published var preference: Preference {
        didSet {
            guard preference != oldValue else { return }
            defaults.set(preference.rawValue,forKey:Self.preferenceKey)
            if preference == .install, case .available = phase { download() }
            else if preference != .manual, phase == .idle { check() }
        }
    }
    var automatic: Bool { preference == .install }
    var checked: String {
        guard let date = defaults.object(forKey:Self.checkedKey) as? Date else { return "Checked just now" }
        return "Last checked " + date.formatted(date:.abbreviated,time:.shortened)
    }
    private let defaults: UserDefaults
    #if PREVIEW_TEST
    func fixture(_ state: Phase) { phase = state }
    #endif
    var version: String {
        if let distribution { return "Version \(distribution.version)  ·  Build \(distribution.installed)" }
        #if PREVIEW_TEST
        return "Version 0.21  ·  Build 22"
        #else
        return "Local build"
        #endif
    }
    init(studio: StudioState, defaults: UserDefaults = .standard) {
        self.studio = studio
        self.defaults = defaults
        preference = Preference(rawValue:defaults.string(forKey:Self.preferenceKey) ?? "") ?? .manual
        distribution = try? UpdateInstall(app:Bundle.main.bundleURL)
    }

    static func canUpdate(_ studio: StudioState) -> Bool {
        let s = studio.screen, lib = studio.library, draft = lib.reviewDraft, player = lib.player
        return s.activeWriter == nil && !s.hasCapture && s.stopRequest == nil &&
            !s.archiveWindow && s.backgroundWork == nil && !s.stills.busy &&
            !s.libraryExport && s.exportJob == nil && !s.airExternal && !s.airPreparing && !s.airPanel &&
            !s.routing && !s.switching && s.scan == nil && !s.changingLevels &&
            !lib.fileBusy && lib.archiveSaved && !lib.inReview && !draft.changing && draft.movie == nil &&
            draft.desk.scanProgress == nil && !draft.desk.readingLog && !draft.desk.loadingFilm &&
            !draft.desk.findingScenes && !player.running && !player.auditioning && !player.checkingCopy
    }
    var mayInstallOnQuit: Bool {
        holdsLock && pending != nil && (automatic || requestedRestart) &&
            (panel?.attachedSheet == nil || panel?.attachedSheet === sheet) &&
            Self.canUpdate(studio)
    }

    func attach(to window: NSWindow,menu: NSMenu) {
        panel = window
        let item = menu.addItem(withTitle:"Check for Updates…",action:#selector(show),keyEquivalent:"")
        item.target = self
        menuItem = item
        if let reason = defaults.string(forKey:UpdateInstall.problem) {
            phase = .help(reason)
            item.title = "Check Update Status…"
        }
        let event = Timer(timeInterval:900,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.backgroundCheck() }
        }
        event.fireDate = Date(timeIntervalSinceNow:20)
        event.tolerance = 8
        RunLoop.main.add(event,forMode:.default)
        timer = event
    }
    // A titlebar accessory leaves the preview, navigation and record controls
    // in the same place. It never replaces the recording status or takes focus.
    private func reflectStatus() {
        let version: String, ready: Bool
        switch phase {
        case .available(let v,_): version = v; ready = false
        case .ready(let v): version = v; ready = true
        default:
            if let notice { notice.removeFromParent(); self.notice = nil }
            menuItem?.title = "Check for Updates…"
            return
        }
        let label = ready ? "Update ready" : "Update available"
        menuItem?.title = label + "…"
        guard let panel else { return }
        let view = NSHostingView(rootView:UpdateNotice(label:label,version:version,ready:ready) { [weak self] in
            self?.show()
        }.tapeAppearance())
        view.setFrameSize(view.fittingSize)
        let badge = NSTitlebarAccessoryViewController()
        badge.layoutAttribute = .right
        badge.view = view
        notice?.removeFromParent()
        panel.addTitlebarAccessoryViewController(badge)
        notice = badge
    }

    private func backgroundCheck() {
        let last = defaults.object(forKey:Self.checkedKey) as? Date ?? .distantPast
        guard preference != .manual, holdsLock, sheet == nil, !quitting, client == nil, pending == nil,
              last.timeIntervalSinceNow < -43200 || last > Date(),
              panel?.attachedSheet == nil, Self.canUpdate(studio) else { return }
        if automatic, offer != nil { download() }
        else { check() }
    }
    @objc func show() {
        guard let panel, !quitting, panel.attachedSheet == nil else { return }
        blocked = !Self.canUpdate(studio)
        let controller = NSHostingController(rootView:UpdateSheet(model:self).tapeAppearance())
        let window = NSWindow(contentViewController:controller)
        window.title = "Tape Shelf Updates"
        window.appearance = NSAppearance(named:.darkAqua)
        window.styleMask = [.titled,.fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(controller.view.fittingSize)
        controller.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
        self.sheet = window
        panel.beginSheet(window) { [weak self] _ in self?.sheet = nil }
        switch phase {
        case .idle, .current: check()
        case .help:
            if defaults.string(forKey:UpdateInstall.problem) != nil {
                defaults.removeObject(forKey:UpdateInstall.problem)
                menuItem?.title = "Check for Updates…"
            }
        default: break
        }
    }
    func dismiss() {
        if case .authorizing = phase { client?.cancel(); client = nil; phase = .signIn }
        if let sheet { panel?.endSheet(sheet) }
    }
    func openReleases() { NSWorkspace.shared.open(Self.releases) }
    func check(signIn: Bool = false) {
        start(signIn:signIn,download:nil)
    }
    func download() {
        guard let offer else { return }
        start(signIn:false,download:offer)
    }
    private enum Response {
        case checked(UpdateInstall.Offer?)
        case ready(UpdateInstall.Pending)
    }
    private func start(signIn: Bool, download: UpdateInstall.Offer?) {
        guard !quitting, client == nil, pending == nil else { return }
        guard holdsLock, let distribution else {
            phase = .help("This copy can’t update itself. Download Tape Shelf from GitHub and open it from your Applications folder.")
            return
        }
        blocked = !Self.canUpdate(studio)
        guard !blocked else {
            if offer == nil { phase = .help("Finish recording or exporting and close any open review before you check again.") }
            return
        }
        let job = PrivateGitHub(tool:distribution.helper)
        client = job
        phase = download != nil ? .downloading(0) : signIn ? .authorizing(nil) : .checking
        DispatchQueue.global(qos:.utility).async { [self] in
            let result = Result<Response,Error> {
                if signIn {
                    try job.signIn { code in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.client === job, self.sheet != nil, !self.quitting else { return }
                            self.phase = .authorizing(code)
                            NSWorkspace.shared.open(TapeUpdates.authorize)
                        }
                    }
                    DispatchQueue.main.async { [weak self] in
                        if self?.client === job { self?.phase = .checking }
                    }
                }
                guard let download else { return .checked(try distribution.offer(job)) }
                let pending = try distribution.download(download,job) { fraction in
                    DispatchQueue.main.async { [weak self] in
                        if self?.client === job { self?.phase = .downloading(fraction) }
                    }
                }
                return .ready(pending)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.client === job, !self.quitting else {
                    if case let .success(.ready(ready)) = result { ready.discard() }
                    return
                }
                self.client = nil
                switch result {
                case .success(.checked(let offer)):
                    self.offer = offer
                    self.defaults.set(Date(),forKey:Self.checkedKey)
                    self.blocked = !Self.canUpdate(self.studio)
                    if let offer, self.automatic, !self.blocked {
                        self.start(signIn:false,download:offer)
                    } else {
                        self.phase = offer.map { .available($0.item.version,$0.item.bytes) } ?? .current
                    }
                case .success(.ready(let ready)):
                    self.pending = ready
                    self.offer = nil
                    self.blocked = !Self.canUpdate(self.studio)
                    self.phase = .ready(ready.release.version)
                case .failure(GitHubIssue.signIn): self.phase = .signIn
                case .failure(GitHubIssue.access):
                    self.phase = .reconnect("This account can’t open TapeShelf. Accept the invitation on GitHub or sign in with the account that received it.")
                case .failure(GitHubIssue.offline):
                    self.phase = .reconnect("Check your internet connection and try again. If your GitHub session expired, sign in again.")
                case .failure(GitHubIssue.login), .failure(GitHubIssue.cancelled): self.phase = .signIn
                case .failure(let issue as UpdateIssue): self.phase = .help(issue.reason)
                case .failure: self.phase = .help("Tape Shelf couldn’t finish the download. Check your connection and available space, then try again.")
                }
            }
        }
    }
    func installAndReopen() {
        guard pending != nil, holdsLock, !quitting else { return }
        guard Self.canUpdate(studio), let panel, panel.attachedSheet === sheet else {
            blocked = true
            return
        }
        requestedRestart = true
        dismiss()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.requestedRestart else { return }
            if self.mayInstallOnQuit { NSApp.terminate(self) }
            else { self.requestedRestart = false }
        }
    }
    func closing() {
        quitting = true
        timer?.invalidate()
        client?.cancel()
        client = nil
    }
    func finishQuit(eligible: Bool) {
        guard let pending else {
            if offer != nil { defaults.removeObject(forKey:Self.checkedKey) }
            return
        }
        guard eligible, studio.library.archiveSaved, !studio.screen.hasCapture,
              studio.screen.activeWriter == nil, !studio.screen.stills.busy,
              let distribution else {
            pending.discard()
            if automatic { defaults.removeObject(forKey:Self.checkedKey) }
            return
        }
        do { try distribution.handOff(pending,reopen:requestedRestart) }
        catch {
            pending.discard()
            defaults.set("The update couldn’t start. Check for updates again when you reopen Tape Shelf.",forKey:UpdateInstall.problem)
            defaults.removeObject(forKey:Self.checkedKey)
        }
    }
}
