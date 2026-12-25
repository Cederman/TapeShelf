// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// No frame retention, live picture, playback of audio or media file. All
// observed properties are mutated on main. The USB worker sends values only.
final class CheckModel: ObservableObject, MonitorDisplay, @unchecked Sendable {
    @Published var summary = PlaybackSummary()
    @Published var elapsed = 0
    @Published var running = false
    @Published var menu = false
    @Published var result: Int32?
    @Published var cancelling = false
    var closeWhenDone = false

    func submit(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, time: UInt64?) {}
    func signal(_ state: SignalState) {}
    func summary(_ snapshot: MonitorSnapshot) {
        DispatchQueue.main.async { [self] in
            elapsed = snapshot.elapsed
            summary.add(snapshot, menu: menu)
        }
    }

    @MainActor func start(menuOnly: Bool) {
        guard !running && result == nil else { return }
        menu = menuOnly
        running = true
        let length = menuOnly ? 6 : PlaybackSummary.duration
        print(menuOnly ? "Stopped reference check" : "Timed comparison · Play window (3,15] s")
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let code = run(input: EVC_INPUT_COMPOSITE, mode: "pal", duration: length,
                           display: self, probeBlueOff: true)
            DispatchQueue.main.async { [self] in
                running = false
                result = code
                print("Check ended · code=\(code) cancelled=\(cancelling) intervals=\(summary.windows) steadyChanges=\(summary.steady) heldPAL=\(summary.locked) audioActive=\(summary.audio) audioWithPAL=\(summary.audioWithLock)")
                fflush(stdout)
                if closeWhenDone { exit(code) }
            }
        }
    }

    @MainActor func cancel() {
        guard running && !cancelling else { return }
        cancelling = true
        stopRequest.signal()
    }

    var heading: String {
        if running {
            if cancelling { return "Stopping the check…" }
            if menu { return "Checking the stopped input" }
            if elapsed < PlaybackSummary.prep { return "Get ready. Leave the tape stopped." }
            if elapsed < PlaybackSummary.prep + 3 { return "Press ▶ Play once" }
            if elapsed < PlaybackSummary.stopAt { return "Stop in \(PlaybackSummary.stopAt - elapsed) seconds" }
            return "Press ■ Stop on the Hitachi"
        }
        guard let result else { return "Check the Hitachi signal" }
        if result != 0 { return "Check interrupted" }
        if cancelling { return "Check cancelled" }
        return menu ? "Stopped input results" : "Playback results"
    }

    var instruction: String {
        if running {
            if cancelling { return "Make sure the tape is stopped." }
            if menu { return "Keep the Hitachi stopped for this six-second check." }
            if elapsed < PlaybackSummary.prep { return "Wait for the Play prompt. Keep the remote handy." }
            if elapsed < PlaybackSummary.stopAt {
                return "Let the tape play for up to 12 seconds. If it’s already playing, leave it running. Stop immediately if you hear an unusual noise."
            }
            return "Keep the cassette stopped while the test finishes."
        }
        if let result {
            if result == 1 { return "Leave the tape stopped. Check that the capture device is connected and that the preview is closed." }
            if result == 3 { return "Stop the tape. The check couldn’t confirm that the original decoder settings were restored. Reopen the regular monitor before another test." }
            if result != 0 || cancelling { return "Stop the tape. Any measurements shown are partial." }
            if menu {
                if summary.audio > 0 {
                    return "The meters picked up sound during the stopped check. Play the tape and listen for its soundtrack."
                }
                return "Use this as a reference. Play the tape to check its picture."
            }
            if summary.windows < 12 { return "Leave the tape stopped. There were too few readings for a full comparison." }
            if summary.locked == 0 { return "Leave the tape stopped. No one-second reading showed stable PAL at every check. The picture or sound may contain noise." }
            if summary.audio > 0 && summary.audioWithLock == 0 {
                return "Leave the tape stopped. The meters picked up sound only in intervals without steady PAL sync."
            }
            return "Leave the tape stopped. These results cover the 12-second Play window. Watch the picture to check playback quality."
        }
        return "Use the original SCART socket and close the Hitachi menu. Keep the tape stopped until the Mac tells you to press Play. Have the remote ready for Stop."
    }
}

struct CheckView: View {
    @ObservedObject var model: CheckModel
    let close: () -> Void

    private func metric(_ key: String, _ detail: String) -> some View {
        HStack {
            Text(key).foregroundStyle(.secondary)
            Spacer()
            Text(detail).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("PAL composite", systemImage: "waveform.path.ecg")
                Spacer()
                Label("No recording", systemImage: "eye.slash")
            }.foregroundStyle(.secondary)
            Text(model.heading).font(.title2.bold())
            Text(model.instruction).fixedSize(horizontal: false, vertical: true)
            if !model.running && model.result == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Label("3 seconds to get ready", systemImage: "timer")
                    Label("12 seconds for playback", systemImage: "play.fill")
                    Label("Stop immediately for any strain", systemImage: "stop.fill")
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding()
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                Text("Tape Shelf turns off the decoder’s blue screen during this check. Use the remote to operate the player.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                let s = model.summary
                if model.running {
                    let fraction = min(1.0, Double(model.elapsed) / (model.menu ? 6 : Double(PlaybackSummary.duration)))
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.quaternary)
                            Capsule().fill(Color.accentColor).frame(width: geo.size.width * fraction)
                        }
                    }
                        .frame(height: 5)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Check progress")
                        .accessibilityValue(Text(fraction, format: .percent))
                }
                VStack(spacing: 7) {
                    metric("PAL sync held", "\(s.locked) of \(s.windows) intervals")
                    metric("Picture changes with steady timing", "\(s.steady) of \(s.windows)")
                    metric("Audio activity", "\(s.audio) of \(s.windows)")
                    metric("Audio activity with stable PAL", "\(s.audioWithLock) of \(s.windows)")
                    metric("Complete frames", "\(s.complete)")
                    metric("Incomplete frames", "\(s.incomplete)")
                    metric("USB errors / failed status reads", "\(s.usbErrors) / \(s.failedReads)")
                }.font(.callout)
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                if model.running {
                    Text("Stop the tape on the player.").foregroundStyle(.secondary)
                    Spacer()
                    Button("End check") { model.cancel() }.disabled(model.cancelling)
                } else if model.result != nil {
                    Text("The results stay here until you close this window.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Close", action: close).keyboardShortcut(.cancelAction)
                } else {
                    Button("Check stopped input") { model.start(menuOnly: true) }
                    Spacer()
                    Button("Start playback check") { model.start(menuOnly: false) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }.padding(24).frame(width: 498, height: 420)
    }
}

#if !PREVIEW_TEST
@main @MainActor
final class CheckApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = CheckModel()
    var panel: NSWindow?
    static func main() {
        let app = NSApplication.shared
        let owner = CheckApp()
        app.setActivationPolicy(.regular)
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 498, height: 420),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel = window
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.title = "VHS · Playback Check"
        window.contentView = NSHostingView(rootView: CheckView(model: model) { [weak window] in
            window?.performClose(nil)
        })
        let bar = NSMenu(), appMenu = NSMenu(), item = NSMenuItem()
        appMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.submenu = appMenu
        bar.addItem(item)
        NSApp.mainMenu = bar
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !model.running { return true }
        model.closeWhenDone = true
        model.cancel()
        return false
    }
    func windowWillClose(_ notification: Notification) { exit(model.result ?? 0) }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !model.running { return .terminateNow }
        model.closeWhenDone = true
        model.cancel()
        return .terminateCancel
    }
}
#endif
