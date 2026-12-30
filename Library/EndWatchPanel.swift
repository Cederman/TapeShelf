// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

@MainActor extension Screen {
    var canHold: Bool { endRemaining != nil || (choice.endPolicy.limit != nil && watch.possibleEnd && (watch.timerMS > 0 || !choice.endPolicy.short)) }
    var watchTitle: String {
        if watch.checkInput { return "Check input" }
        if watch.longPause { return "Check playback" }
        return "Possible end"
    }
    var watchSummary: String {
        if watch.checkInput { return "Waiting for moving video with sound. Check the player and cable." }
        if watch.longPause {
            let subject = watch.quietKind == .dark ? "dark picture" : "still picture"
            return "Quiet \(subject) for \(ArchiveSession.time(watch.quietMS)). Still recording."
        }
        let gap = ArchiveSession.time(watch.gapMS)
        if choice.endPolicy.videoOnly { return "No video for \(gap). Sound won’t reset the timer." }
        if watch.darkMS > 0 { return "Dark picture and very low sound for \(gap). More scenes may follow." }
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
    func updateWatch(_ value: MonitorSnapshot, current: CaptureWriter, observedAt: UInt64?) -> EndWatch.Decision {
        let was = watch.alert
        let observation = CaptureReading(sample:value,hint:blankReading,at:0)
        let sample = TapeSample(observation,startMS:0,endMS:observation.intervalMS)
        let saving = capture?.phase == .writing
        // Fast test timers also require the original, stricter no-VCR reading.
        let eligible = saving && (!choice.endPolicy.short || PlaybackEvidence(value) == .idle)
        // Do not credit a reading that straddles the user's setting change.
        let fresh = observedAt.map { $0 >= endPolicyChangedAt && Double($0-endPolicyChangedAt) >= value.interval*1e9 } ?? true
        let decision = watch.add(sample,second:value.elapsed,receivedMS:capture?.receivedMS ?? 0,
                                  policy:eligible ? choice.endPolicy : .alertOnly,countTime:fresh)
        if saving, was != watch.alert {
            current.control(watch.alert ? (watch.possibleEnd ? "possibleEnd" : "checkPlayback") : "inputCheckCleared")
            attention(watch.alert)
        }
        return decision
    }
    func selectEndPolicy(_ value: EndWatch.Policy) {
        guard choice.endPolicy != value else { return }
        let was = watch.alert || endRemaining != nil
        if endRemaining != nil { activeWriter?.control("endCountdownCancelled"); endRemaining = nil }
        watch.select(value)
        endPolicyChangedAt = DispatchTime.now().uptimeNanoseconds
        if was != watch.alert { attention(watch.alert) }
        choice.endPolicy = value
        activeWriter?.control(value.logReason)
    }
}

struct EndPolicyPicker: View {
    @ObservedObject var screen: Screen
    @State private var proposed: EndWatch.Policy?
    private func select(_ value: EndWatch.Policy) {
        guard screen.choice.endPolicy != value else { return }
        if screen.watchingReplay && screen.hasCapture && value.limit != nil { proposed = value }
        else { screen.selectEndPolicy(value) }
    }
    var body: some View {
        let policy = screen.choice.endPolicy
        VStack(alignment:.leading,spacing:6) {
            Picker("After a gap",selection:Binding(get:{screen.choice.endPolicy},set:select)) {
                Text("Alert only · keep recording").tag(EndWatch.Policy.alertOnly)
                Divider()
                ForEach(EndWatch.limits,id:\.self) { s in
                    Text("Finish after \(s/60) min idle").tag(EndWatch.Policy.idle(s))
                }
                Divider()
                ForEach(EndWatch.limits,id:\.self) { s in
                    Text("No video for \(s/60) min · ignore sound").tag(EndWatch.Policy.videoLoss(s))
                }
                Divider()
                ForEach(EndWatch.shortLimits,id:\.self) { s in
                    Text("Short test · \(s) s idle").tag(EndWatch.Policy.shortTest(s))
                }
            }
            .alert("Change End watch during Replay?",isPresented:Binding(
                get:{ proposed != nil },set:{ if !$0 { proposed = nil } }),presenting:proposed) { value in
                Button("Keep Current Setting",role:.cancel) {}.keyboardShortcut(.defaultAction)
                Button("Set Timer") {
                    if screen.capture?.phase == .writing { screen.selectEndPolicy(value) }
                }
            } message: { value in
                let time = Spoken.time((value.limit ?? 0)*1000)
                Text(value.videoOnly
                     ? "Tape Shelf will finish after \(time) without live video, even if sound continues. You could miss audio or later scenes."
                     : "If the live input stays idle for \(time), Tape Shelf will finish recording even while you watch Replay.")
            }
            if let limit = policy.limit, let grace = policy.countdown {
                let unit = limit >= 120 ? "\(limit/60) min" : "\(limit) s"
                let condition = if policy.videoOnly {
                    "If the adapter shows its blue screen for \(unit) after playback, recording stops even if sound continues. You could miss audio or later scenes."
                } else if policy.includesDarkPAL {
                    "After playback, \(unit) of blue video with low sound can stop recording. A switch to near-black noise with very low sound also counts."
                } else {
                    "After playback, the timer needs \(unit) of blue video and steady low sound. Changes in sound can restart it."
                }
                let extra = policy.short ? " Requires no VCR flag and very low sound." : ""
                Text(condition + extra + " Choose Keep Recording in the last \(grace) s to cancel. Stop the player separately.")
                    .foregroundStyle(Enamel.gold)
            } else {
                Text("Tape Shelf shows Check in the Dock and keeps recording through gaps. Time and disk limits still apply.")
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
        .buttonStyle(PaperKey(emphasized:screen.choice.endPolicy.limit != nil))
        .accessibilityLabel("End watch")
        .accessibilityValue(screen.choice.endPolicy.limit.map {
            "Finish after " + Spoken.time($0*1000) + (screen.choice.endPolicy.videoOnly ? " without video, ignoring sound" : " idle")
        } ?? "Alert only")
        .help("Check the last scene and choose when to stop after a gap")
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
                line("No video signal",screen.watch.videoLossMS)
                if screen.watch.darkMS > 0 {
                    line("Dark picture and low sound",screen.watch.darkMS)
                } else if !screen.choice.endPolicy.videoOnly {
                    line("No video and low sound",screen.watch.idleMS)
                }
                if let limit = screen.choice.endPolicy.limit {
                    let remaining = max(0,limit-screen.watch.timerMS/1000)*1000
                    line("Timer remaining",screen.watch.dismissed || !screen.watch.witnessed ? nil : remaining,
                         empty:screen.watch.dismissed ? "On hold" : "Awaiting playback")
                }
            }.padding(12).background(Enamel.raised,in:RoundedRectangle(cornerRadius:10))
            if screen.watch.dismissed {
                Text("Tape Shelf will watch for the next gap once moving video and sound return.")
                    .foregroundStyle(Enamel.gold)
            }
            EndPolicyPicker(screen:screen)
            if screen.choice.endPolicy.limit != nil && !screen.watch.dismissed {
                Text("Changing this setting restarts the timer.").font(style.note)
            }
            Text("More scenes can follow a long gap. Choose Alert only if you’re unsure.")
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
