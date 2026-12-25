// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import AVFoundation
import SwiftUI

private let display = Screen()
private let sound = LiveAudio()
private final class Stage: ObservableObject, @unchecked Sendable {
    @Published var value = -2
    var label: String {
        switch value {
        case -2: return "Opening capture device…"
        case -1: return "Ready · Press PLAY on the Panasonic"
        case 0: return "Press STOP on the Panasonic"
        case -3: return "No sample captured · Stop the Panasonic"
        default: return "Recording · \(value) s left"
        }
    }
}
private let status = Stage()
@_cdecl("live_audio") func liveAudio(_ p: UnsafePointer<Int16>, _ count: Int32) {
    sound.submit(p, Int(count))
}
@_cdecl("live_video") func liveVideo(_ p: UnsafePointer<UInt8>) {
    display.submit(p,width:720,height:576)
}
@_cdecl("live_progress") func liveProgress(_ n: Int32) {
    DispatchQueue.main.async { status.value = Int(n) }
}
private struct LiveView: View {
    @ObservedObject var stage: Stage
    @ObservedObject var screen: Screen
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label(stage.label, systemImage: stage.value > 0 ? "record.circle" : stage.value == 0 ? "stop.fill" : "play.tv")
                    .font(.title2.bold()).monospacedDigit()
                    .foregroundStyle(stage.value >= 0 ? Color.orange : Color.primary)
                Spacer()
                Text("PAL  ·  4∶3").foregroundStyle(.secondary)
            }
            ZStack {
                Color.black
                LivePicture(frames:screen.frames)
            }.clipShape(RoundedRectangle(cornerRadius:8))
            HStack {
                Label("Live sound · Mono", systemImage:"speaker.wave.2")
                Spacer()
                Text("Fuji E-180  ·  12-second sample").foregroundStyle(.secondary)
            }
        }.padding(16).preferredColorScheme(.dark).frame(minWidth:550,minHeight:420)
    }
}

@main @MainActor private final class LiveApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var panel: NSWindow!
    static func main() {
        guard CommandLine.arguments.count == 2 else { exit(64) }
        let app = NSApplication.shared
        let delegate = LiveApp()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
    func applicationDidFinishLaunching(_ note: Notification) {
        setbuf(stdout, nil)
        do { try sound.prepare() } catch { print(error); exit(7) }
        let w = NSWindow(contentRect:NSRect(x:0,y:0,width:780,height:658),
                         styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        w.title = "VHS · Live sample"
        w.isRestorable = false
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named:.darkAqua)
        w.contentView = NSHostingView(rootView: LiveView(stage:status,screen:display))
        w.setContentSize(NSSize(width:780,height:658))
        w.center()
        w.delegate = self
        panel = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
        let path = CommandLine.arguments[1]
        DispatchQueue.global(qos:.userInitiated).async {
            let rc = sample_live(path)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4) {
                sound.finish()
                print("Live frames rendered=\(display.rendered)")
                DispatchQueue.main.asyncAfter(deadline:.now()+3) { exit(rc) }
            }
        }
    }
    func windowWillClose(_ notification: Notification) { sample_cancel() }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        sample_cancel()
        return .terminateCancel
    }
}
