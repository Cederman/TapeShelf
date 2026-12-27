// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor final class TapeUpdates: NSObject, ObservableObject, NSMenuItemValidation {
    enum Phase: Equatable {
        case idle, setup, installGuide, checking, signIn, authorizing(String?), available(String,Int), downloading(Double)
        case current, local(UpdateInstall.Difference), ready(String), help(String), reconnect(String)
    }
    enum Preference: String, CaseIterable {
        case manual = "Check manually"
        case notify = "Notify me"
        case install = "Update when I quit"
    }
    static let preferenceKey = "TapeShelf.updatePreference"
    static let checkedKey = "TapeShelf.lastReleaseCheck"
    static let releaseKey = "TapeShelf.lastSignedRelease"
    private var needsComparison = false
    static let releases = URL(string:"https://github.com/" + SignedRelease.repository + "/releases/latest")!
    static let authorize = URL(string:"https://github.com/login/device")!
    private let studio: StudioState
    private let distribution: UpdateInstall?
    private weak var panel: NSWindow?
    private var sheet: NSWindow?
    private var notice: NSTitlebarAccessoryViewController?
    private weak var menuItem: NSMenuItem?
    private var offer: UpdateInstall.Offer?
    private var client: PrivateGitHub?
    private var timer: Timer?
    private var codeClipboard: Int?
    private var pending: UpdateInstall.Pending?
    private var requestedRestart = false
    private var quitting = false
    private var isClosing: Bool { quitting || requestedRestart }
    var holdsLock = false
    @Published private(set) var phase: Phase = .idle {
        didSet {
            if phase != oldValue {
                if case .authorizing = oldValue { forgetCode() }
                reflectStatus()
            }
        }
    }
    @Published private(set) var blocked = false
    @Published private(set) var checkNote: String?
    @Published var preference: Preference {
        didSet {
            guard preference != oldValue else { return }
            defaults.set(preference.rawValue,forKey:Self.preferenceKey)
            if phase == .signIn || phase == .idle { reflectStatus() }
            if preference == .install, case .available = phase { download() }
            else if preference != .manual, phase == .idle { check() }
        }
    }
    var automatic: Bool { preference == .install }
    var emphasizeCheck: Bool {
        switch phase {
        case .local, .current: return true
        default: return false
        }
    }
    var checked: String {
        guard let date = defaults.object(forKey:Self.checkedKey) as? Date else { return "Checked just now" }
        return "Last checked " + date.formatted(date:.abbreviated,time:.standard)
    }
    private let defaults: UserDefaults
    #if PREVIEW_TEST
    var simulatedCheck: Result<UpdateInstall.Selection,Error>?
    func simulateTimer() { backgroundCheck() }
    func fixture(_ state: Phase, pending: UpdateInstall.Pending? = nil) {
        self.pending = pending
        checkNote = nil
        phase = state
    }
    #endif
    var version: String {
        guard let distribution else { return "Local build" }
        let label = distribution.isLocal ? "Local" : "Version"
        return "\(label) \(distribution.version)  ·  Build \(distribution.installed)"
    }
    init(studio: StudioState, defaults: UserDefaults = .standard,
         distribution: UpdateInstall? = try? UpdateInstall(app:Bundle.main.bundleURL)) {
        self.studio = studio
        self.defaults = defaults
        preference = Preference(rawValue:defaults.string(forKey:Self.preferenceKey) ?? "") ?? .manual
        self.distribution = distribution
    }

    static func canUpdate(_ studio: StudioState) -> Bool {
        let s = studio.screen, lib = studio.library, draft = lib.reviewDraft, player = lib.player
        return s.activeWriter == nil && !s.hasCapture && !s.savingMovie && s.stopRequest == nil &&
            !s.archiveWindow && s.backgroundWork == nil && !s.stills.busy &&
            !s.libraryExport && s.exportJob == nil && !s.airExternal && !s.airPreparing && !s.airPanel &&
            !s.routing && !s.switching && s.scan == nil && !s.changingLevels &&
            !lib.fileBusy && lib.archiveSaved && !lib.inReview && !draft.changing && draft.movie == nil &&
            draft.desk.scanProgress == nil && !draft.desk.readingLog && !draft.desk.loadingFilm &&
            !draft.desk.findingScenes && !player.running && !player.auditioning && !player.checkingTV
    }
    var mayInstallOnQuit: Bool {
        holdsLock && pending != nil && (automatic || requestedRestart) &&
            (panel?.attachedSheet == nil || panel?.attachedSheet === sheet) &&
            Self.canUpdate(studio)
    }

    func attach(to window: NSWindow,menu: NSMenu) {
        panel = window
        let item = menu.addItem(withTitle:"Check for Updates…",action:#selector(checkFromMenu),keyEquivalent:"")
        item.target = self
        menuItem = item
        if let reason = defaults.string(forKey:UpdateInstall.problem) {
            phase = .help(reason)
        } else if let distribution, distribution.isLocal {
            let latest = distribution.cachedRelease(defaults.data(forKey:Self.releaseKey),
                checked:defaults.object(forKey:Self.checkedKey) as? Date)
            needsComparison = latest == nil
            if let latest, let difference = distribution.difference(from:latest) {
                phase = .local(difference)
            }
        }
        let event = Timer(timeInterval:900,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.backgroundCheck() }
        }
        event.fireDate = Date(timeIntervalSinceNow:20)
        event.tolerance = 8
        RunLoop.main.add(event,forMode:.default)
        timer = event
        // Give the shelf and USB startup a moment. Never present a late
        // welcome sheet over a transfer, recording or other work.
        if distribution != nil, needsSetup {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.85) { [weak self] in
                self?.welcome()
            }
        }
    }

    var needsSetup: Bool {
        phase == .idle && defaults.object(forKey:Self.preferenceKey) == nil &&
        defaults.object(forKey:Self.checkedKey) == nil
    }
    private func welcome() {
        guard !isClosing, needsSetup, holdsLock, let panel else { return }
        guard panel.isKeyWindow, panel.attachedSheet == nil, sheet == nil, Self.canUpdate(studio) else {
            reflectStatus()
            return
        }
        show()
    }
    func enableAutomaticUpdates() {
        guard phase == .setup else { return }
        preference = .install
        check()
    }
    func requestSignIn() {
        guard client == nil, pending == nil else { return }
        phase = .signIn
    }
    func openAuthorization() {
        guard case .authorizing(let code?) = phase else { return }
        let board = NSPasteboard.general
        board.prepareForNewContents(with:.currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(code,forType:.string)
        item.setData(Data(),forType:.init("org.nspasteboard.ConcealedType"))
        item.setData(Data(),forType:.init("org.nspasteboard.TransientType"))
        if board.writeObjects([item]) {
            let change = board.changeCount
            codeClipboard = change
            DispatchQueue.main.asyncAfter(deadline:.now()+90) { [weak self] in
                if self?.codeClipboard == change { self?.forgetCode() }
            }
        }
        NSWorkspace.shared.open(Self.authorize)
    }
    private func forgetCode() {
        guard let change = codeClipboard else { return }
        codeClipboard = nil
        if NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
    }
    // A titlebar accessory leaves the preview, navigation and record controls
    // in the same place. It never replaces the recording status or takes focus.
    private func reflectStatus() {
        let version: String, symbol: String, label: String
        menuItem?.isEnabled = !isClosing
        switch (isClosing, phase) {
        case (true, _) where requestedRestart:
            version = ""; symbol = "arrow.triangle.2.circlepath"; label = "Preparing to restart…"
        case (false, .available(let v,_)): version = v; symbol = "arrow.down.circle.fill"; label = "Update available"
        case (false, .ready(let v)): version = v; symbol = "checkmark.circle.fill"; label = "Update ready"
        case (false, .local(let difference)) where difference.ahead:
            version = ""; symbol = "arrow.up.circle"; label = "Local build ahead"
        case (false, .signIn) where preference != .manual:
            version = ""; symbol = "person.crop.circle"; label = "Connect GitHub"
        case (false, .idle) where needsSetup && distribution != nil:
            version = ""; symbol = "person.crop.circle"; label = "Set up updates"
        default:
            if let notice { notice.removeFromParent(); self.notice = nil }
            return
        }
        guard let panel else { return }
        let show: (() -> Void)? = isClosing ? nil : { [weak self] in self?.show() }
        let view = NSHostingView(rootView:UpdateNotice(label:label,version:version,symbol:symbol,show:show).tapeAppearance())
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
        guard preference != .manual, holdsLock, sheet == nil, !isClosing, client == nil, pending == nil,
              last.timeIntervalSinceNow <= -UpdateInstall.checkInterval || last > Date() || needsComparison || (automatic && offer != nil),
              panel?.attachedSheet == nil, Self.canUpdate(studio) else { return }
        check()
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool { !isClosing }

    // The title bar opens an existing result. The app menu asks GitHub again.
    @objc private func checkFromMenu() { show(checkImmediately:true) }
    func show(checkImmediately: Bool = false) {
        guard let panel, !isClosing, sheet == nil, panel.attachedSheet == nil else { return }
        blocked = !Self.canUpdate(studio)
        if !checkImmediately, needsSetup, let distribution {
            do { try distribution.checkLocation(); phase = .setup }
            catch { phase = .installGuide }
        }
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
        panel.beginSheet(window) { [weak self] _ in
            self?.sheet = nil
            self?.restartAfterSheet()
        }
        switch phase {
        case .idle, .current: check()
        case .local, .available, .ready, .signIn, .reconnect:
            if checkImmediately { check() }
        case .help:
            if defaults.string(forKey:UpdateInstall.problem) != nil {
                defaults.removeObject(forKey:UpdateInstall.problem)
            } else if checkImmediately { check() }
        default: break
        }
    }
    func dismiss() {
        if phase == .setup {
            defaults.set(Preference.manual.rawValue,forKey:Self.preferenceKey)
            phase = .idle
        }
        if case .authorizing = phase { client?.cancel(); client = nil; phase = .signIn }
        if let sheet { panel?.endSheet(sheet) }
    }
    func openReleases() { NSWorkspace.shared.open(Self.releases) }
    func showInFinder() {
        guard phase == .installGuide, let distribution else { return }
        NSWorkspace.shared.activateFileViewerSelecting([distribution.app])
    }
    func check(signIn: Bool = false) {
        start(signIn:signIn,download:nil)
    }
    func download() {
        guard let offer else { return }
        start(signIn:false,download:offer)
    }
    private enum Response {
        case checked(UpdateInstall.Selection,Data?)
        case ready(UpdateInstall.Pending)
    }
    private func start(signIn: Bool, download: UpdateInstall.Offer?) {
        guard !isClosing, client == nil,
              pending == nil || (!signIn && download == nil) else { return }
        blocked = !Self.canUpdate(studio)
        guard download == nil || !blocked else { return }
        checkNote = nil
        #if PREVIEW_TEST
        if let simulatedCheck, download == nil {
            phase = .checking
            complete(simulatedCheck.map { .checked($0,nil) },signIn:signIn)
            return
        }
        #endif
        guard holdsLock, let distribution else {
            phase = .help("This copy can’t update itself. Download Tape Shelf from GitHub and open it from your Applications folder.")
            return
        }
        do { try distribution.checkLocation() }
        catch { phase = .installGuide; return }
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
                        }
                    }
                    DispatchQueue.main.async { [weak self] in
                        if self?.client === job { self?.phase = .checking }
                    }
                }
                guard let download else {
                    let (selection,metadata) = try distribution.check(job)
                    return .checked(selection,metadata)
                }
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
                self.complete(result,signIn:signIn)
            }
        }
    }
    private func complete(_ result: Result<Response,Error>, signIn: Bool) {
        blocked = !Self.canUpdate(studio)
        offer = nil
        if case .failure = result, let pending {
            checkNote = "Couldn’t check for a newer version. Your download is still ready."
            phase = .ready(pending.release.version)
            return
        }
        switch result {
        case .success(.checked(let selection,let metadata)):
            needsComparison = false
            if let metadata { defaults.set(metadata,forKey:Self.releaseKey) }
            defaults.set(Date(),forKey:Self.checkedKey)
            if let pending {
                if case .available(let latest) = selection,
                   latest.item.build == pending.release.build && latest.item.sha256 == pending.release.sha256 {
                    phase = .ready(pending.release.version)
                    return
                }
                // A verified response superseded or withdrew this download.
                pending.discard()
                self.pending = nil
            }
            switch selection {
            case .available(let latest):
                offer = latest
                if automatic, !blocked { start(signIn:false,download:latest) }
                else { phase = .available(latest.item.version,latest.item.bytes) }
            case .current: phase = .current
            case .local(let difference): phase = .local(difference)
            }
        case .success(.ready(let ready)):
            pending = ready
            phase = .ready(ready.release.version)
        case .failure(GitHubIssue.signIn), .failure(GitHubIssue.login), .failure(GitHubIssue.cancelled):
            phase = .signIn
        case .failure(GitHubIssue.access):
            phase = .reconnect("Accept the invitation to TapeShelf on GitHub, then try again. Sign in with the account that received it.")
        case .failure(GitHubIssue.offline):
            phase = .reconnect("Check your internet connection and try again. If your GitHub session expired, sign in again.")
        case .failure(GitHubIssue.timeout) where signIn:
            phase = .reconnect("The code expired. Sign in again to get a new code.")
        case .failure(let issue as UpdateIssue): phase = .help(issue.reason)
        case .failure: phase = .help("Tape Shelf couldn’t finish the download. Check your connection and available space, then try again.")
        }
    }
    func installAndReopen() {
        guard pending != nil, holdsLock, !isClosing else { return }
        guard Self.canUpdate(studio), let panel, let sheet, panel.attachedSheet === sheet else {
            blocked = true
            return
        }
        requestedRestart = true
        reflectStatus()
        dismiss()
    }
    private func restartAfterSheet() {
        guard requestedRestart, !quitting else { return }
        StudioQuit.nextTurn { [weak self] in
            guard let self, self.requestedRestart, !self.quitting else { return }
            if self.panel != nil, self.mayInstallOnQuit { NSApp.terminate(self) }
            else { self.cancelQuit() }
        }
    }
    func closing() {
        guard !quitting else { return }
        quitting = true
        forgetCode()
        if let client {
            client.cancel()
            self.client = nil
            if let pending { phase = .ready(pending.release.version) }
            else if let offer { phase = .available(offer.item.version,offer.item.bytes) }
            else { phase = .idle }
        }
        reflectStatus()
    }
    func cancelQuit() {
        guard isClosing else { return }
        requestedRestart = false
        quitting = false
        reflectStatus()
    }
    func finishQuit(eligible: Bool) {
        timer?.invalidate()
        guard let pending else {
            if offer != nil { defaults.removeObject(forKey:Self.checkedKey) }
            return
        }
        guard eligible, studio.library.archiveSaved, !studio.screen.hasCapture, !studio.screen.savingMovie,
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
