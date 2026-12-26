// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

@MainActor extension Screen {
    var canHold: Bool { endRemaining != nil || (choice.smartLimit != nil && watch.possibleEnd && (watch.timerMS > 0 || choice.shortCountdown == nil)) }
    var watchTitle: String {
        if watch.checkInput { return "Check input" }
        if watch.longPause { return "Check playback" }
        return "Possible end"
    }
    var watchSummary: String {
        if watch.longPause {
            let subject = watch.quietKind == .dark ? "dark picture" : "still picture"
            return "Quiet \(subject) for \(ArchiveSession.time(watch.quietMS)). Still recording."
        }
        let gap = ArchiveSession.time(watch.idleMS)
        return "\(gap) of idle video and low sound. More scenes may follow."
    }
    func attention(_ show: Bool) {
        #if !PREVIEW_TEST
        guard let app = NSApp else { return }
        app.dockTile.badgeLabel = show ? "Check" : nil
        if show && !app.isActive { _ = app.requestUserAttention(.informationalRequest) }
        #endif
    }
    func acknowledgeFinish() {
        if automaticFinish { automaticFinish = false; attention(false) }
    }
    func resetEndWatch() {
        if watch.alert || endRemaining != nil { attention(false) }
        if endRemaining != nil { activeWriter?.control("endCountdownReset"); endRemaining = nil }
        watch.reset()
    }
    func updateWatch(_ value: MonitorSnapshot, current: CaptureWriter) -> EndWatch.Decision {
        let was = watch.alert
        let observation = CaptureReading(sample:value,hint:blankReading,at:0)
        let sample = TapeSample(observation,startMS:0,endMS:observation.intervalMS)
        let saving = capture?.phase == .writing
        // Fast test timers also require the original, stricter no-VCR reading.
        let eligible = saving && (choice.shortCountdown == nil || PlaybackEvidence(value) == .idle)
        if !eligible { watch.restartTimer() }
        let decision = watch.add(sample,second:value.elapsed,receivedMS:capture?.receivedMS ?? 0,
                                  limit:eligible ? choice.smartLimit : nil)
        if saving, was != watch.alert {
            current.control(watch.alert ? (watch.possibleEnd ? "possibleEnd" : "checkPlayback") : "inputCheckCleared")
            attention(watch.alert)
        }
        return decision
    }
    func selectEndPolicy(_ value: Int) {
        guard choice.countdown != value else { return }
        watch.restartTimer()
        if endRemaining != nil { activeWriter?.control("endCountdownCancelled"); endRemaining = nil; if !watch.alert { attention(false) } }
        choice.countdown = value
        activeWriter?.control(choice.smartLimit.map { "smartEndAfter\($0)s" } ?? "smartEndWatchOnly")
    }
}

struct EndPolicyPicker: View {
    @ObservedObject var screen: Screen
    @State private var proposed: Int?
    private func select(_ value: Int) {
        guard screen.choice.countdown != value else { return }
        if screen.watchingReplay && screen.hasCapture && value != 0 { proposed = value }
        else { screen.selectEndPolicy(value) }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Picker("After a gap",selection:Binding(get:{screen.choice.countdown},set:select)) {
                Text("Alert only · keep recording").tag(0)
                ForEach(EndWatch.limits,id:\.self) { s in Text("Finish after \(s/60) min idle").tag(s) }
                Divider()
                ForEach(EndWatch.shortLimits,id:\.self) { s in Text("Short test · \(s) s idle").tag(s-20) }
            }
            .alert("Change the recording’s idle limit?",isPresented:Binding(
                get:{ proposed != nil },set:{ if !$0 { proposed = nil } }),presenting:proposed) { value in
                Button("Keep Current Setting",role:.cancel) {}.keyboardShortcut(.defaultAction)
                Button("Set Idle Limit") {
                    if screen.capture?.phase == .writing { screen.selectEndPolicy(value) }
                }
            } message: { value in
                let time = value < 120 ? "\(20+value) seconds" : "\(value/60) minutes"
                Text("If the live input stays idle for \(time), Tape Shelf will finish recording even while you watch Replay.")
            }
            if let limit = screen.choice.smartLimit {
                let grace = screen.choice.shortCountdown ?? EndWatch.grace
                let unit = limit >= 120 ? "\(limit/60) min" : "\(limit) s"
                let extra = limit >= 120 ? "" : " Requires no VCR flag and very low sound."
                Text("After playback, Tape Shelf finishes recording after \(unit) of idle video and low sound.\(extra) Choose Keep Recording in the last \(grace) s if you expect more scenes. Stop the player separately.")
                    .foregroundStyle(Enamel.gold)
            } else {
                Text("Tape Shelf shows a Check badge in the Dock and keeps recording through gaps until it reaches a time or disk limit.")
                    .foregroundStyle(Enamel.muted)
            }
        }.fixedSize(horizontal:false,vertical:true)
    }
}

struct EndWarning: View {
    @ObservedObject var screen: Screen
    @Environment(\.readingStyle) private var style
    var body: some View {
        HStack(spacing:10) {
            Image(systemName:"exclamationmark.triangle").foregroundStyle(Enamel.gold).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2) {
                Text(screen.watchTitle + (screen.canHold ? " · timer active" : " · still recording")).font(style.label.bold()).foregroundStyle(Enamel.gold)
                Text(screen.watchSummary).font(style.note).monospacedDigit().fixedSize(horizontal:false,vertical:true)
            }.accessibilityElement(children:.combine)
            Spacer(minLength:0)
            Button(screen.canHold ? "Keep Recording" : "Dismiss Gap") { screen.cancelCountdown() }
                .buttonStyle(DeckButton(finish:screen.canHold ? .warm : .glass,compact:true))
                .keyboardShortcut("k",modifiers:[.command,.shift])
                .help("Dismiss until picture and sound return. Disk and time limits still apply.  ⇧⌘K")
        }
    }
}

struct EndWatchButton: View {
    @ObservedObject var screen: Screen
    @State private var shown = false
    var body: some View {
        Button { shown.toggle() } label: {
            ViewThatFits(in:.horizontal) {
                Label("End watch",systemImage:"timer").fixedSize()
                Image(systemName:"timer")
            }
        }
        .buttonStyle(PaperKey(emphasized:screen.choice.smartLimit != nil))
        .accessibilityLabel("End watch")
        .accessibilityValue(screen.choice.smartLimit.map { "Finish after \(Spoken.time($0*1000)) idle" } ?? "Alert only")
        .help("Check the last scene and set an optional finish time for idle video")
        .popover(isPresented:$shown,arrowEdge:.top) { EndPanel(screen:screen) }
    }
}

struct EndPanel: View {
    @ObservedObject var screen: Screen
    @Environment(\.readingStyle) private var style
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Label(screen.watch.alert ? screen.watchTitle : "End watch",systemImage:"timer")
                .font(style.title).tapeHeading()
            VStack(spacing:9) {
                line("Last motion with sound",screen.watch.lastSceneMS)
                line("Idle video and low sound",screen.watch.idleMS)
                if let limit = screen.choice.smartLimit {
                    line("Idle time left",screen.watch.dismissed || !screen.watch.witnessed ? nil :
                         max(0,limit*1000-screen.watch.timerMS),empty:screen.watch.dismissed ? "On hold" : "Awaiting playback")
                }
            }.padding(12).background(Enamel.raised,in:RoundedRectangle(cornerRadius:10))
            if screen.watch.dismissed {
                Text("Tape Shelf will watch for the next gap once moving video and sound return.")
                    .foregroundStyle(Enamel.gold)
            }
            EndPolicyPicker(screen:screen)
            if screen.choice.smartLimit != nil && !screen.watch.dismissed {
                Text("Changing this setting restarts the idle timer.").font(style.note)
            }
            Text("Dark scenes and quiet shots stay in. A long pause, a loose video cable or a blank section can look alike.")
                .font(style.note).foregroundStyle(Enamel.muted)
            if screen.endRemaining != nil || screen.watch.alert {
                Button(screen.canHold ? "Keep Recording" : "Dismiss Gap") { screen.cancelCountdown() }.buttonStyle(DeckButton(finish:screen.canHold ? .warm : .glass))
            }
        }.font(style.label).fixedSize(horizontal:false,vertical:true)
            .foregroundStyle(Enamel.type).padding(18).frame(width:370)
            .background(Enamel.face).environment(\.colorScheme,.dark)
    }
    private func line(_ label: String,_ milliseconds: Int?,empty: String = "No scene yet") -> some View {
        HStack {
            Text(label).foregroundStyle(Enamel.muted)
            Spacer()
            Text(milliseconds.map(ArchiveSession.time) ?? empty).monospacedDigit().fixedSize()
                .accessibilityLabel(milliseconds.map { Spoken.time($0) } ?? empty)
        }.accessibilityElement(children:.combine)
    }
}
