// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

extension CaptureProfile {
    func sameSource(as other: Self) -> Bool {
        input == other.input && captureDevice == other.captureDevice &&
        usbID == other.usbID && usbRevision == other.usbRevision
    }
}

struct ResumeMismatch: Equatable {
    let heading: String
    let detail: String

    init(current: CaptureProfile, original: CaptureProfile?) {
        if let original, !current.sameSource(as:original) {
            if current.input != original.input {
                heading = "Different input"
                detail = "Reconnect the original adapter on \(original.input), or finish this recording before switching inputs."
            } else {
                heading = "Different adapter"
                let name = original.captureDevice ?? "capture adapter"
                let revision = original.usbRevision.map { " (revision \($0))" } ?? ""
                detail = "Reconnect the \(name)\(revision) used to start this recording."
            }
        } else {
            heading = "Restore settings"
            detail = "Restore the original picture settings before resuming." +
                (original.map { " \($0.timing). \($0.picture)." } ?? "")
        }
    }
}

// Share the actual state between the monitor, full screen and the small
// preview on the other pages. USB availability and PAL lock are independent.
@MainActor extension Screen {
    var storageHold: String? {
        guard let p = capture, p.phase == .paused || p.phase == .interrupted || p.phase == .armed else { return nil }
        guard let disk = p.storage else {
            return p.blockedForSpace ? "Check the recording drive. Tape Shelf will check free space again automatically." : nil
        }
        guard !disk.mayRecord else { return nil }
        let action = p.phase == .armed ? "disarm" : "finish this recording"
        return "Recording needs over \(StorageText.size(disk.threshold)) free. Free up space on the recording drive or \(action)."
    }

    var captureWarning: String? {
        guard let p = capture else { return nil }
        // The preflight suggestion to change folders doesn't apply mid-take.
        if storageHold != nil && p.warning == p.storage?.refusal { return nil }
        return p.warning
    }

    var resumeMismatch: ResumeMismatch? {
        guard capture?.phase == .interrupted || capture?.phase == .paused,
              storageHold == nil, readyForInput, profile != originalProfile else { return nil }
        return ResumeMismatch(current:profile,original:originalProfile)
    }

    // A weak or blank stretch is sometimes exactly what the user wants to
    // preserve. Promote Resume on PAL lock, but allow a deliberate manual join.
    var canResume: Bool {
        (capture?.phase == .paused || capture?.phase == .interrupted) &&
            readyForInput && !unsafeRetry && storageHold == nil && profile == originalProfile
    }

    var readyToResume: Bool {
        canResume && (capture?.phase == .paused || !choice.resumeOnPlayback) && presentation == .locked
    }

    func captureHeading(_ phase: CaptureProgress.Phase) -> String {
        if storageHold != nil { return phase == .interrupted ? "Recording paused" : phase.rawValue }
        if let mismatch = resumeMismatch { return mismatch.heading }
        guard phase == .interrupted else { return phase.rawValue }
        if !readyForInput { return "Recording paused" }
        if presentation.waitingForVideo { return "Waiting for video" }
        if choice.resumeOnPlayback { return "Waiting for playback" }
        return readyToResume ? "Ready to resume" : "Check picture"
    }
}

extension CaptureProgress.Phase {
    var tint: Color {
        switch self {
        case .preparing,.finishing: return Enamel.type
        case .armed,.paused,.interrupted,.review: return Enamel.gold
        case .writing,.failed: return Enamel.flame
        case .verified: return Enamel.mint
        case .disarmed: return Enamel.muted
        }
    }
    var symbol: String {
        switch self {
        case .preparing: return "folder.badge.plus"
        case .armed: return "timer"
        case .writing: return "record.circle.fill"
        case .paused,.interrupted: return "pause.circle.fill"
        case .finishing: return "doc.text.magnifyingglass"
        case .verified: return "checkmark.seal.fill"
        case .review: return "flag.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .disarmed: return "stop.circle"
        }
    }
}

struct PaperKey: ButtonStyle {
    var compact = false
    var emphasized = false
    @Environment(\.isEnabled) private var enabled
    @KeyFocus private var focused
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let over = hovering && enabled
        let box = RoundedRectangle(cornerRadius:compact ? 7 : 9,style:.continuous)
        let down = configuration.isPressed
        let rim = focused || over ? Sleeve.teal : style.strong ? Sleeve.ink : Enamel.rim
        configuration.label
            .font(style.label.weight(.semibold))
            .foregroundStyle(emphasized ? Sleeve.teal : Sleeve.ink)
            .lineLimit(1).padding(.horizontal,compact ? 9 : 12)
            .frame(minHeight:compact ? 29 : 34)
            .background(box.fill(down ? Paper.kraft : over ? Enamel.rim : Enamel.raised))
            .overlay(box.strokeBorder(rim,lineWidth:focused ? 2 : style.stroke))
            .shadow(color:Paper.shade.opacity(down || !enabled ? 0 : 0.1),radius:1.5,y:1)
            .scaleEffect(reduced ? 1 : down ? 0.969 : 1)
            .animation(reduced ? nil : TapeMotion.press,value:down)
            .animation(reduced ? nil : TapeMotion.hover,value:over)
            .opacity(enabled ? 1 : 0.58)
            .contentShape(Rectangle()).focusEffectDisabled().onHover { hovering = $0 }
    }
}

// One short glint for an accepted bookmark. A failed click or a preview of
// an old recording never increments the count and cannot trigger the effect.
struct MomentKey: View {
    let count: Int
    var uncertain = false
    var action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var receipt: Int?
    var body: some View {
        Button(action:action) {
            HStack(spacing:6) {
                Image(systemName:receipt == nil ? "star" : "star.fill")
                    .foregroundStyle(receipt == nil ? Sleeve.ink : Enamel.gold)
                    .symbolEffect(.bounce,value:reduced ? 0 : count)
                ViewThatFits(in:.horizontal) {
                    Text(receipt.map { uncertain ? "Time uncertain" : "Marked \($0)" } ?? "Mark Moment").fixedSize()
                    Text(receipt.map { uncertain ? "Check" : "\($0)" } ?? "Mark").fixedSize()
                    EmptyView()
                }
            }.monospacedDigit().contentTransition(.opacity)
        }
        .buttonStyle(PaperKey())
        .keyboardShortcut("m",modifiers:[.command,.shift])
        .accessibilityLabel("Mark moment")
        .accessibilityValue(Spoken.count(count,"moment") + " saved" + (uncertain ? ". Check the last mark’s timing." : ""))
        .help(receipt != nil && uncertain ? "Moment saved during unstable video. Check its time in review." :
              "Mark the picture in the viewfinder  ⇧⌘M")
        .onChange(of:count) { before,after in
            if after > before { receipt = after }
        }
        .task(id:receipt) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for:.milliseconds(1550)) } catch { return }
            receipt = nil
        }
        .animation(reduced ? nil : TapeMotion.hover,value:receipt)
    }
}

// Share the recording row and the receipt. More detail is available on
// hover or through VoiceOver without announcing every checked part.
struct SceneScanLabel: View {
    let scan: LiveChapterScan.Progress

    var title: String {
        switch scan.phase {
        case .scanning: return "Finding scenes"
        case .deferred: return "Scene scan on hold"
        case .limited: return "Partial scene scan"
        case .complete:
            if scan.chapters > 0 { return Spoken.count(scan.chapters,"chapter") }
            if scan.possible > 0 { return "\(scan.possible) to review" }
            return "No scene changes found"
        }
    }

    var detail: String {
        switch scan.phase {
        case .scanning:
            let checked = scan.throughMS == 0 ? "The scan starts after the first part is verified." :
                "Scanned through " + ArchiveSession.time(scan.throughMS) + "."
            return checked + " Review chapters in Archive after recording."
        case .deferred:
            return "Recording takes priority. The scene scan will resume when the Mac catches up."
        case .limited:
            return "Open Chapters in Archive and choose Find Scenes or Scan Again to check the whole recording."
        case .complete:
            if scan.possible > 0 {
                return Spoken.count(scan.possible,"possible start") + " to review in Archive → Chapters."
            }
            return "Open Chapters in Archive to review the recording or add a chapter."
        }
    }

    var body: some View {
        ViewThatFits(in:.horizontal) {
            Label(title,systemImage:"flag").fixedSize()
            Image(systemName:"flag")
        }
        .foregroundStyle(Enamel.muted)
        .accessibilityElement(children:.ignore).accessibilityLabel(title + ". " + detail)
        .accessibilityAddTraits(.isStaticText)
        .help(detail)
    }
}

// Only bytes corresponding to independently checked parts earn a solid
// segment. A completed bar still requires the final manifest to be saved.
struct FileCheckMeter: View {
    let progress: CaptureProgress
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.readingStyle) private var style
    static func fraction(_ p: CaptureProgress) -> Double {
        let checked = Double(max(0,p.verifiedMS))
        let total = checked + Double(max(0,p.pendingMS))
        return total > 0 ? checked/total : 0
    }
    var body: some View {
        let fraction = Self.fraction(progress)
        let note = progress.pendingMS > 0 ? "Keep the disk connected" :
            progress.sceneScan?.phase == .scanning ? "Finishing chapters" : "Finishing the report"
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:4) {
                ForEach(0..<16,id:\.self) { i in
                    let fill = min(1,max(0,fraction*16-Double(i)))
                    Capsule().fill(Enamel.rim).overlay(alignment:.leading) {
                        GeometryReader { geo in
                            Capsule().fill(Enamel.mint).frame(width:geo.size.width*fill)
                        }
                    }
                }
            }.frame(height:5)
             .animation(reduced ? nil : TapeMotion.settle,value:fraction)
            Text(note)
                .font(style.note).foregroundStyle(Enamel.muted).lineLimit(1).minimumScaleFactor(0.85)
        }.frame(minWidth:165,maxWidth:260)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("File verification. Keep the disk connected.")
        .accessibilityValue(Spoken.count(progress.checked,"part") + " checked. " +
            (progress.pendingMS > 0 ? Spoken.time(progress.pendingMS) + " pending." : note + "."))
    }
}

// A fixed-size confirmation carries the result. An imprint settles only
// after a transition into the verified state, never on a failed check.
struct VerificationSeal: View {
    let valid: Bool
    var needsReview = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var seated = false
    var body: some View {
        Image(systemName:valid ? "checkmark.seal.fill" : needsReview ? "flag.fill" : "exclamationmark.triangle.fill")
            .font(.system(size:20,weight:.medium))
            .foregroundStyle(valid ? Sleeve.teal : needsReview ? Enamel.gold : Sleeve.red)
            .scaleEffect(seated || reduced || !valid ? 1 : 1.43)
            .rotationEffect(.degrees(seated || reduced || !valid ? 0 : -14))
            .onAppear { withAnimation(reduced ? nil : TapeMotion.stamp) { seated = true } }
            .accessibilityHidden(true)
    }
}
