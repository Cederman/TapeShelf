// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Use human units for clocks. A readout such as 01:10:02.080 can otherwise
// be read as a time of day. Do not speak hundredths as frame numbers.
enum Spoken {
    static func count(_ n: Int, _ noun: String, plural: String? = nil) -> String {
        "\(n) " + (n == 1 ? noun : (plural ?? noun+"s"))
    }

    static func time(_ milliseconds: Int, precise: Bool = false) -> String {
        let ms = max(0,milliseconds)
        let h = ms/3_600_000, m = ms/60_000%60, s = ms/1000%60
        var words = [String]()
        func append(_ value: Int, _ unit: String) {
            words.append("\(value) \(unit)" + (value == 1 ? "" : "s"))
        }
        if h > 0 { append(h,"hour") }
        if m > 0 { append(m,"minute") }
        if s > 0 || (words.isEmpty && (!precise || ms%1000 == 0)) { append(s,"second") }
        if precise && ms%1000 != 0 { append(ms%1000,"millisecond") }
        return words.joined(separator:", ")
    }

    static func level(_ value: Double, hasSamples: Bool) -> String {
        guard hasSamples else { return "No samples" }
        guard value.isFinite else { return "Digital silence" }
        let number = String(format:"%.1f",abs(value))
        return (value < 0 ? "Minus " : "") + number + " decibels relative to full scale" +
            (value > -3 ? ", high level" : "")
    }
}

enum ExportFeedback: String {
    case working = "Export started."
    case mp4 = "MP4 export complete."
    case mkv = "MKV export complete."
    case cancelled = "Export cancelled. No new movie was saved."
    case failed = "Export failed. Check the message before trying again."
}

// One coarse snapshot for VoiceOver. Omit frame counts, meters, countdown
// ticks, tape titles and file paths. They are available on demand in the UI.
struct CaptureSpeech: Equatable {
    var phase: CaptureProgress.Phase?
    var offline = false
    var offersSources = false
    var awaitingVideo = false
    var locked = false
    var restart = false
    var stale = false
    var blank: BlankReading.Phase?
    var watchAlert = false
    var countdown = false
    var lowSpace = false
    var soundFailed = false
    var marks = 0
    var uncertainMark = false
    var readyToResume = false
    var resumeMismatch: ResumeMismatch?
    var storageHold: String?
    var backgroundWork = false
    var export: ExportFeedback?
    var connectedModel: String?
    var stoppedForSpace = false
    var stoppedForTime = false
    var stoppedForVideoLoss = false
    var stoppedForDarkPicture = false
    var finishedRecording = false
    var reviewInput = false

    @MainActor static func current(_ screen: Screen) -> Self {
        let p = screen.capture
        let stage = screen.presentation
        return Self(phase:p?.phase, offline:stage.waitingForDevice,offersSources:screen.devices != nil,
                    awaitingVideo:stage.waitingForVideo,locked:stage == .locked,restart:stage == .restart,
                    stale:screen.lastFrameAge != nil, blank:screen.visibleHint?.phase,
                    watchAlert:p?.phase == .writing && screen.watch.alert, countdown:screen.endRemaining != nil,
                    lowSpace:p?.phase == .writing && (p?.remainingSeconds ?? 600) < 300,
                    soundFailed:screen.soundError, marks:p?.moments ?? 0,
                    uncertainMark:p?.uncertainMark == true,readyToResume:screen.readyToResume,resumeMismatch:screen.resumeMismatch,
                    storageHold:screen.storageHold,backgroundWork:screen.backgroundWork != nil,
                    export:screen.exportJob == nil ? screen.exportResult : .working,
                    connectedModel:screen.hardware?.name,
                    stoppedForSpace:p?.stoppedForSpace == true,stoppedForTime:p?.stoppedForTime == true,
                    stoppedForVideoLoss:p?.stoppedForVideoLoss == true,
                    stoppedForDarkPicture:p?.stopReason == CaptureProgress.darkReason,
                    finishedRecording:screen.visibleSummary != nil,reviewInput:screen.visibleSummary?.warning != nil)
    }

    func change(from prior: Self) -> String? {
        if stoppedForSpace && !prior.stoppedForSpace { return "Recording stopped to save disk space. Stop the player while the Mac checks the files." }
        if stoppedForTime && !prior.stoppedForTime { return "Time limit reached. Stop the player while the Mac checks the files." }
        if stoppedForVideoLoss && !prior.stoppedForVideoLoss { return "Recording stopped after video loss. Stop the player separately." }
        if stoppedForDarkPicture && !prior.stoppedForDarkPicture { return "Recording stopped after a dark picture and low sound. Stop the player separately." }
        if finishedRecording && !prior.finishedRecording {
            return reviewInput ? "Recording finished with a warning. Stop the player separately and review the recording in Archive." :
                "Recording finished. Stop the player separately. Choose Review in Archive to watch."
        }
        if prior.phase != phase {
            switch phase {
            case .armed: return "Armed. Waiting for tape playback with sound."
            case .writing: return prior.phase == .interrupted || prior.phase == .paused ? "Recording resumed." : "Recording started."
            case .paused: return "Recording paused. Pause the player separately. Resume to join the next section."
            case .interrupted: return "Recording interrupted. Stop the tape and check the input."
            case .finishing: return "Checking files. Keep the disk connected."
            case .verified: return "Files verified. Stop the tape separately."
            case .review: return "Recording saved with issues. Open the report."
            case .failed: return "Capture needs attention. Check the message before continuing."
            case .disarmed: return "Recording disarmed."
            case .preparing, nil: break
            }
        }
        if restart && !prior.restart { return "Stop the player. Finish any recording, then quit and reopen Tape Shelf." }
        if let storageHold, prior.storageHold == nil { return storageHold }
        if let resumeMismatch, resumeMismatch != prior.resumeMismatch { return resumeMismatch.detail }
        if let export, export != prior.export { return export.rawValue }
        if finishedRecording { return nil }
        if offline && !prior.offline && phase != .interrupted {
            if phase == .finishing { return "Still checking files. Keep the recording drive connected." }
            if phase == .paused { return "Recording paused. Stop the player and reconnect the adapter." }
            if offersSources { return "Choose a video source in Viewfinder or connect your Elgato." }
            return "Connect \(CaptureHardware.testedAdapterName) to this Mac."
        }
        if countdown && !prior.countdown { return "Recording will stop soon. Choose Keep Recording to continue." }
        if watchAlert && !prior.watchAlert { return "Check playback. More scenes may follow." }
        if lowSpace && !prior.lowSpace { return "Disk space is low. Recording will stop automatically to keep free space." }
        if soundFailed && !prior.soundFailed { return "The Mac could not play the monitor audio. Check the sound." }
        if stale && !prior.stale && !offline { return "The picture has stopped updating." }
        if readyToResume && !prior.readyToResume { return "Picture restored. Choose Resume to continue recording." }
        if awaitingVideo && !prior.awaitingVideo {
            if phase == .writing { return "No video signal. Your Mac is still recording." }
            if let connectedModel, prior.connectedModel != connectedModel { return connectedModel + " connected. Waiting for video." }
            return "Waiting for video."
        }
        if let connectedModel, prior.connectedModel != connectedModel { return connectedModel + " connected." }
        if blank != prior.blank && !offline {
            switch blank {
            case .possibleEnd: return "Possible end of recording. More scenes may follow."
            case .likelyBlank: return "Likely blank section. More scenes may follow."
            case .noPicture: return "No recorded picture detected here."
            default: break
            }
        }
        if phase == .writing && marks > prior.marks {
            return uncertainMark ? "Moment \(marks) marked. Check the time in review." : "Moment \(marks) marked."
        }
        if backgroundWork && !prior.backgroundWork { return "File processing started." }
        if !backgroundWork && prior.backgroundWork { return "File processing ended. Check the result." }
        return nil
    }
}

// A leaf outside the studio content. A live meter sample must never
// invalidate the whole window just to decide whether to speak.
struct CaptureAnnouncements: View {
    @ObservedObject var screen: Screen
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var waitingForLock = true
    @ViewBuilder var body: some View {
        if voiceOver {
            Color.clear.frame(width:0,height:0).allowsHitTesting(false)
                .accessibilityHidden(true).onChange(of:CaptureSpeech.current(screen)) { previous,current in
                    announce(previous,current)
                }
        }
    }
    private func announce(_ previous: CaptureSpeech,_ current: CaptureSpeech) {
        if current.offline || current.awaitingVideo { waitingForLock = true }
        let arrived = current.locked && !previous.locked && waitingForLock && current.phase != .interrupted && !current.finishedRecording
        if current.locked { waitingForLock = false }
        guard voiceOver, NSApp.isActive,
              let message = current.change(from:previous) ?? (arrived ? "PAL video connected." : nil) else { return }
        AccessibilityNotification.Announcement(message).post()
    }
}

private enum InstrumentSurface: EnvironmentKey {
    static let defaultValue = false
}
extension EnvironmentValues {
    var deckSurface: Bool {
        get { self[InstrumentSurface.self] }
        set { self[InstrumentSurface.self] = newValue }
    }
}

// Make the full button surface clickable, even over transparent SF Symbols.
// Preserve the native button role and keyboard focus behavior.
struct InstrumentButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    @KeyFocus private var focused
    @State private var hovered = false

    @Environment(\.accessibilityReduceMotion) private var reduced
    var prominent = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        let over = hovered && enabled
        let fill = configuration.isPressed ? Enamel.rim : over ? Enamel.raised : prominent || !compact ? Enamel.light : Color.clear
        let edge = focused ? Enamel.gold : contrast == .increased ? Enamel.muted : over ? Enamel.muted.opacity(0.5) : prominent || !compact ? Enamel.rim : Color.clear
        configuration.label
            .frame(minWidth:compact ? 28 : 34,minHeight:compact ? 28 : 34)
            .contentShape(Rectangle())
            .background(fill,in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(edge,lineWidth:focused ? 2 : 1))
            .scaleEffect(reduced ? 1 : configuration.isPressed ? 0.93 : over ? 1.035 : 1)
            .animation(reduced ? nil : TapeMotion.press,value:configuration.isPressed)
            .animation(reduced ? nil : TapeMotion.hover,value:over)
            .opacity(enabled ? 1 : 0.53)
            .focusEffectDisabled().onHover { hovered = $0 }
    }
}
struct ActionKey: ButtonStyle {
    let ink: Color
    var secondary = false
    @Environment(\.isEnabled) private var enabled
    @KeyFocus private var focused
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.readingStyle) private var style
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let surface = RoundedRectangle(cornerRadius:10)
        configuration.label
            .font(style.body.weight(.semibold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal,15).frame(minHeight:34)
            .foregroundStyle(enabled ? (secondary ? Enamel.type : Enamel.night) : Sleeve.muted)
            .background((enabled ? (secondary ? Enamel.raised : ink) : Paper.recess),in:surface)
            .overlay(surface.strokeBorder(LinearGradient(colors:[.white.opacity(0.36),.clear],startPoint:.top,endPoint:.center),lineWidth:1))
            .shadow(color:ink.opacity(enabled && !secondary && !configuration.isPressed ? 0.17 : 0),radius:hovered ? 5 : 2,y:2)
            .overlay(surface.fill(.black.opacity(!enabled ? 0 : configuration.isPressed ? 0.23 : hovered ? 0.08 : 0)))
            .overlay(surface.strokeBorder(enabled ? Sleeve.ink.opacity(0.25) : Sleeve.muted,lineWidth:1))
            .overlay(surface.inset(by:-3).stroke(focused ? Enamel.gold : .clear,lineWidth:2))
            .scaleEffect(reduced ? 1 : configuration.isPressed ? 0.964 : hovered && enabled ? 1.012 : 1)
            .animation(reduced ? nil : TapeMotion.press,value:configuration.isPressed)
            .animation(reduced ? nil : TapeMotion.hover,value:hovered)
            .contentShape(Rectangle()).focusEffectDisabled().onHover { hovered = $0 }
    }
}
extension View {
    // A named group keeps the reading intact across static-text coalescing.
    // The label stays constant while each live value changes.
    func reading(_ name: String, _ detail: String, help: String? = nil, live: Bool = false) -> some View {
        accessibilityRepresentation {
            VStack { Text(verbatim:detail).accessibilityAddTraits(live ? .updatesFrequently : []) }
                .accessibilityElement(children:.contain)
                .accessibilityLabel(Text(verbatim:name))
                .accessibilityHint(Text(verbatim:help ?? ""))
        }
    }
    func tapeHeading() -> some View { self.accessibilityAddTraits(.isHeader) }
}
