// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

private func replayTime(_ ms: Int) -> String {
    if ms >= 3_600_000 { return ArchiveSession.time(ms) }
    return String(format:"%d:%02d",max(0,ms)/60_000,max(0,ms)/1000%60)
}

struct ReplayBadge: View {
    @ObservedObject var replay: ViewfinderReplay
    let progress: CaptureProgress

    var body: some View {
        let behind = max(0,progress.receivedMS-replay.point)
        return HStack(spacing:8) {
            Image(systemName:replay.playing ? "play.fill" : "pause.fill")
            Text("Replay").bold()
            if progress.phase == .writing { Text(replayTime(behind)+" behind live") }
            else if progress.done { Text(replayTime(replay.point)+" of "+replayTime(replay.end)) }
            else if progress.phase == .finishing { Text("Checking files") }
            else if progress.phase == .interrupted { Text("Input interrupted") }
            else { Text("Recording paused") }
        }
        .font(.callout.weight(.medium)).monospacedDigit()
        .foregroundStyle(.white).padding(.horizontal,11).padding(.vertical,6)
        .background(.black.opacity(0.82),in:Capsule()).padding(10)
        .accessibilityElement(children:.combine).allowsHitTesting(false)
    }
}

struct ReplaySound: View {
    @ObservedObject var replay: ViewfinderReplay
    var body: some View {
        Button { replay.muted.toggle() } label: {
            Image(systemName:replay.muted ? "speaker.slash" : "speaker.wave.2")
        }.buttonStyle(PaperKey(emphasized:!replay.muted))
            .accessibilityLabel(replay.muted ? "Unmute replay" : "Mute replay")
            .help("Replay sound on this Mac. The recording keeps both channels.")
            .keyboardShortcut("l",modifiers:[.command,.shift])
    }
}

struct ReplayBar: View {
    @ObservedObject var screen: Screen
    let replay: ViewfinderReplay
    @Environment(\.readingStyle) private var style

    private var hint: String {
        guard let progress = screen.capture else { return "" }
        switch progress.phase {
        case .paused: return "Recording paused. Replay what you’ve saved."
        case .interrupted: return "Input interrupted. Replay what you’ve saved."
        case .finishing: return "Checking files. Replay can continue."
        case .review, .verified: return "Recording finished. Keep watching here."
        default: return replay.watching ? "Watch here or on AirPlay. Recording continues." :
            "Drag back to watch or AirPlay. Recording continues."
        }
    }

    var body: some View {
        VStack(spacing:3) {
            // Live is pinned to the right edge. Its label changes once per
            // second. Replay uses the full scale as the recording grows.
            ReplayTransport(replay:replay,recording:screen.hasCapture,hint:hint,
                            end:replay.watching ? replay.end : replay.end/1000*1000)
            HStack(spacing:10) {
                Text(hint).font(style.label).foregroundStyle(Enamel.muted)
                    .fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                if let p = screen.capture, !p.done && p.phase != .finishing {
                    TapeLengthButton(screen:screen,elapsed:p.receivedMS)
                }
            }
        }
        .environment(\.deckSurface,true)
    }
}

private struct ReplayTransport: View {
    @ObservedObject var replay: ViewfinderReplay
    let recording: Bool
    let hint: String
    let end: Int
    @Environment(\.studioCommands) private var commands
    @Environment(\.readingStyle) private var style
    @FocusState private var focused: Bool
    @State private var hover: Double?

    private var reading: Int { replay.watching ? replay.point : replay.end }
    private func timeline(_ width: CGFloat) -> some View {
        let extent = max(1,width-14)
        let fraction = CGFloat(min(reading,replay.timelineEnd))/CGFloat(max(1,replay.timelineEnd))
        let color = replay.watching ? Enamel.gold : Enamel.mint
        func progress(_ x: CGFloat) -> Double { Double(max(0,min(1,(x-7)/extent))) }
        return ZStack(alignment:.leading) {
            Capsule().fill(Enamel.muted.opacity(0.32)).frame(height:5)
            Capsule().fill(color).frame(width:max(1,fraction*extent+7),height:5)
            Circle().fill(color).frame(width:14,height:14).offset(x:fraction*extent)
            if let hover, !replay.dragging {
                let x = min(width-36,max(36,7+extent*hover))
                Text(replayTime(Int(hover*Double(replay.end)))).font(style.note.monospacedDigit())
                    .padding(.horizontal,7).padding(.vertical,3).foregroundStyle(.white)
                    .background(.black.opacity(0.93),in:Capsule())
                    .position(x:x,y:-4).allowsHitTesting(false)
            }
        }
        .frame(width:width,height:30).contentShape(Rectangle())
        .overlay(RoundedRectangle(cornerRadius:5).stroke(focused ? Enamel.gold : Color.clear,lineWidth:2))
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(keys:[.leftArrow,.rightArrow]) { key in
            guard key.modifiers.isEmpty else { return .ignored }
            return replay.stepFrame(key.key == .rightArrow ? 1 : -1) ? .handled : .ignored
        }
        .onContinuousHover { phase in
            if case .active(let p) = phase { hover = progress(p.x) } else { hover = nil }
        }
        .gesture(DragGesture(minimumDistance:0)
            .onChanged { update in
                focused = true
                replay.drag(to:progress(update.location.x))
            }
            .onEnded { _ in replay.release() })
        .accessibilityElement(children:.ignore).accessibilityLabel("Replay timeline")
        .accessibilityValue(Spoken.time(reading,precise:replay.watching)+" of "+Spoken.time(replay.end))
        .accessibilityHint("Move one frame. " + hint)
        .accessibilityAdjustableAction { direction in
            replay.stepFrame(direction == .increment ? 1 : -1)
        }
        .help("Drag to replay. Use Left and Right to step one frame during Replay.")
    }

    var body: some View {
        let live = !replay.watching
        let pause = live || replay.playing
        return HStack(spacing:10) {
            Button(action:commands(replay.toggle)) {
                Image(systemName:pause ? "pause.fill" : "play.fill").frame(width:18,height:16)
            }.buttonStyle(DeckButton(finish:.primary,compact:true))
                .accessibilityLabel(pause ? "Pause playback" : "Play replay")
                .help(pause ? "Pause playback only  Space" : "Play from here  Space")
                .keyboardShortcut(.space,modifiers:[])
            // Keep both ends of the scale fixed when a drag switches
            // Live to Replay or crosses a minute or hour boundary.
            Text(replayTime(replay.dragging ? replay.timelineEnd : end)).hidden()
                .overlay(alignment:.trailing) { Text(replayTime(reading)) }
                .font(style.label.monospacedDigit().weight(.medium))
                .foregroundStyle(Enamel.type).fixedSize()
            GeometryReader { geo in timeline(geo.size.width) }.frame(minWidth:80).frame(height:30)
            ZStack(alignment:.trailing) {
                Button(action:commands { replay.leave() }) {
                    Label(recording ? "Go Live" : "Back to Live",systemImage:"forward.end.fill")
                }.buttonStyle(DeckButton(finish:.primary,compact:true))
                    .help(recording ? "Watch the live input again" : "Return to the live input and stop Replay on TV")
                    .opacity(live ? 0 : 1).disabled(live).accessibilityHidden(live)
                if live {
                    Label("Live",systemImage:"dot.radiowaves.left.and.right")
                        .font(style.label.bold()).foregroundStyle(Enamel.mint)
                }
            }.fixedSize()
        }
        .onDisappear { if replay.dragging { replay.release() } }
    }
}
