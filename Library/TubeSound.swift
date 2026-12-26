// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

// Play the two short switch sounds through AppKit. Neither one enters
// the capture, monitoring, AirPlay or export audio paths.
@MainActor final class TubeSound {
    enum Cue: String, CaseIterable {
        case start = "crt_warmup_bloom"
        case stop = "crt_collapse_short"

        func load() -> NSSound? {
            guard let url = Bundle.main.url(forResource:rawValue,withExtension:"wav") else { return nil }
            return NSSound(contentsOf:url,byReference:false)
        }
    }

    private let key = "TapeShelfCRTSounds"
    private let defaults: UserDefaults
    private var playing: NSSound?
    private var lastStart: TimeInterval?
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    var enabled: Bool {
        get { defaults.bool(forKey:key) }
        set {
            defaults.set(newValue,forKey:key)
            if !newValue { silence() }
        }
    }

    func silence() {
        playing?.stop()
        playing = nil
    }

    static func allowed(enabled: Bool, system: Bool, visible: Bool, screen: Screen) -> Bool {
        enabled && system && visible && !screen.hasCapture && !screen.listening && !screen.startingSound &&
        !screen.reviewAudio && !screen.watchingReplay && !screen.airPreparing && !screen.airExternal
    }

    func play(_ cue: Cue, screen: Screen) {
        #if !PREVIEW_TEST
        guard enabled else { return }
        let key = "com.apple.sound.uiaudio.enabled"
        let system = defaults.object(forKey:key) == nil || defaults.bool(forKey:key)
        let visible = NSApp.isActive && NSApp.keyWindow?.occlusionState.contains(.visible) == true
        guard Self.allowed(enabled:enabled,system:system,visible:visible,screen:screen) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if cue == .start {
            if let lastStart, now-lastStart < 1 { return }
            lastStart = now
        }
        silence()
        playing = cue.load()
        playing?.volume = 0.22
        playing?.play()
        #endif
    }
}
