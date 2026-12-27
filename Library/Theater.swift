// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// A seek can finish while capture is paused or complete. Update this
// button when the new field arrives independently of recorder progress.
private struct ReplayStillButton: View {
    let screen: Screen
    @ObservedObject var replay: ViewfinderReplay
    var body: some View {
        StillButton(saver:screen.stills,enabled:replay.visible?.location != nil,capture:screen.takeStill)
    }
}

struct PictureActions: View {
    @ObservedObject var screen: Screen
    var body: some View {
        HStack(spacing:5) {
            if screen.watchingReplay { ReplayStillButton(screen:screen,replay:screen.replay) }
            else { StillButton(saver:screen.stills,enabled:screen.canTakeStill,capture:screen.takeStill) }
            AirButton(screen:screen,air:screen.air)
            Button { screen.toggleFullScreen?() } label: {
                Image(systemName:screen.fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.title3).frame(width:24,height:22)
            }
            .buttonStyle(InstrumentButton())
            .accessibilityLabel(screen.fullScreen ? "Exit Full Screen" : "Enter Full Screen")
            .help(screen.fullScreen ? "Exit Full Screen  Esc" : "Full Screen  ⌃⌘F  ·  Double-click the picture")
        }.fixedSize()
    }
}

// If an idle card is visible the actual input is one click away. The very
// first different raster removes the card, independent of the sync clock.
struct ViewfinderSurface: View {
    @ObservedObject var screen: Screen
    var reconnect: () -> Void
    @State private var inspect = false
    var body: some View {
        let signal = screen.presentation
        let paused = screen.playbackLooksPaused
        let canInspect = signal.waitingForVideo || paused
        let looking = inspect && canInspect
        ZStack {
            Color.black
            if screen.watchingReplay, let player = screen.replay.player, let progress = screen.capture {
                MasterCanvas(output:player.layer)
                    .aspectRatio(screen.wide ? 16/9 : 4/3,contentMode:.fit)
                    .accessibilityLabel("Replay of the current recording")
                VStack {
                    HStack { ReplayBadge(replay:screen.replay,progress:progress); Spacer() }
                    Spacer()
                }
            } else if (signal.waiting || paused) && !looking {
                WaitingScene(screen:screen,stage:signal,paused:paused,reconnect:reconnect) { inspect = true }
            } else {
                LivePicture(frames:screen.frames,wide:screen.wide,stale:screen.lastFrameAge != nil)
                    .transaction { t in t.animation = nil }
            }
        }
        .onChange(of:canInspect) { _,available in if !available { inspect = false } }
        .contentShape(Rectangle())
        .onTapGesture(count:2) { if screen.watchingReplay || (!signal.waitingForDevice && signal != .restart) { screen.toggleFullScreen?() } }
        .overlay(alignment:.topLeading) {
            if looking && !screen.watchingReplay {
                Button(paused ? "Back to pause screen" : "Back to connection help") { inspect = false }
                    .buttonStyle(DeckButton(compact:true)).padding(10)
            }
        }
        .overlay(alignment:.topTrailing) { StillReceipt(saver:screen.stills) }
    }
}
struct TheaterView: View {
    @Environment(\.studioCommands) private var commands
    @ObservedObject var screen: Screen
    let heading: String
    var reconnect: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var hovering = false
    @State private var awake = true
    @State private var pinned = false
    @FocusState private var insideControls: Bool
    @State private var lastMove = ProcessInfo.processInfo.systemUptime
    private var essential: Bool {
        (screen.watchingReplay && screen.hasCapture) ||
        screen.interruption != nil || screen.lastFrameAge != nil || screen.endRemaining != nil ||
        screen.savingQuietView || screen.capture?.warning != nil || screen.capture?.phase == .interrupted ||
        screen.capture?.phase == .paused || screen.stopRequest != nil || screen.automaticFinish ||
        screen.watch.alert || screen.visibleHint != nil || screen.archiveWindow || screen.airPanel ||
        screen.airPickerOpen || screen.backgroundWork != nil ||
        (screen.capture?.remainingSeconds ?? 600) < 300
    }
    private func reveal() {
        lastMove = ProcessInfo.processInfo.systemUptime
        if !awake { awake = true }
    }
    var body: some View {
        let show = essential || hovering || awake || voiceOver || pinned || insideControls
        ZStack(alignment:.bottom) {
            ViewfinderSurface(screen:screen,reconnect:reconnect)
                .background(.black)
                .overlay { if !screen.watchingReplay { SignalArrival(signal:screen.presentation,radius:4,padding:0,wide:screen.wide) } }
                .onTapGesture { reveal() }
            VStack(spacing:9) {
                HStack(spacing:12) {
                    SignalMark(signal:screen.presentation)
                    Text(screen.visibleHint?.headline ?? heading)
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.82)
                        .foregroundStyle(screen.visibleHint == nil ? Sleeve.ink : Enamel.gold)
                    Spacer(minLength:0)
                    if let device = screen.hardware {
                        ViewThatFits(in:.horizontal) {
                            Text(device.name + "  ·  " + screen.connector.rawValue).fixedSize()
                            Text(device.compactName).lineLimit(1)
                        }.font(.callout.weight(.medium)).foregroundStyle(Enamel.muted)
                            .accessibilityLabel(device.name + ", " + screen.connector.rawValue)
                    }
                    Button(action:commands { pinned.toggle(); reveal() }) {
                        Image(systemName:pinned ? "pin.fill" : "pin").font(.title3)
                    }
                    .accessibilityLabel(pinned ? "Allow controls to hide" : "Keep controls visible")
                    .help("Pin or unpin full-screen controls  ⇧⌘P")
                    .buttonStyle(InstrumentButton()).keyboardShortcut("p",modifiers:[.command,.shift])
                    PictureActions(screen:screen)
                }
                if let hint = screen.visibleHint, !screen.watch.alert, screen.endRemaining == nil {
                    Text(hint.detail).font(.callout).frame(maxWidth:.infinity,alignment:.leading)
                }
                Divider()
                if screen.showReplayBar { ReplayBar(screen:screen,replay:screen.replay) }
                CapturePanel(screen:screen)
            }
            .padding(14).foregroundStyle(Sleeve.ink).environment(\.colorScheme,.dark)
            .frame(maxWidth:720).background {
                RoundedRectangle(cornerRadius:16).fill(Sleeve.paper).shadow(color:.black.opacity(0.24),radius:12,y:4)
            }.padding(.horizontal,16).padding(.bottom,24)
            .focused($insideControls)
            .onHover { value in hovering = value; reveal() }
            // Keep shortcuts alive even after the controls fade.
            .opacity(show ? 1 : 0).allowsHitTesting(show)
            .animation(reduced ? nil : .easeInOut(duration:0.18),value:show)
        }
        .frame(minWidth:540,minHeight:460).background(Color.black.ignoresSafeArea())
        .overlay(alignment:.topLeading) {
            if !show {
                HStack(spacing:8) {
                    if let p = screen.capture, !p.done {
                        HStack(spacing:7) {
                            Image(systemName:p.phase.symbol).foregroundStyle(p.phase.tint)
                            Text(screen.captureHeading(p.phase))
                            if p.phase == .writing { Text(ArchiveSession.time(p.receivedMS)).monospacedDigit() }
                        }
                        .font(.callout.weight(.medium)).accessibilityElement(children:.combine)
                        .padding(.horizontal,12).padding(.vertical,7)
                        .foregroundStyle(.white).background(.black.opacity(0.72),in:Capsule())
                        .allowsHitTesting(false)
                    }
                    if screen.airPreparing {
                        Button { screen.airPanel = true } label: {
                            TheaterRoute(air:screen.air)
                                .padding(.horizontal,12).padding(.vertical,7)
                                .foregroundStyle(.white).background(.black.opacity(0.72),in:Capsule())
                        }.buttonStyle(.plain)
                    }
                }.padding(14).padding(.top,screen.watchingReplay ? 40 : 0)
            }
        }
        .onContinuousHover { phase in if case .active = phase { reveal() } }
        .onExitCommand { if !screen.archiveWindow && !screen.airPickerOpen { screen.toggleFullScreen?() } }
        .onChange(of:screen.notice) { _,_ in reveal() }
        .onChange(of:screen.capture?.phase) { _,_ in reveal() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(300))
                guard !Task.isCancelled else { return }
                if awake && ProcessInfo.processInfo.systemUptime-lastMove > 2.5 { awake = false }
            }
        }
    }
}

private struct TheaterRoute: View {
    @ObservedObject var air: LiveAirPlay
    var body: some View {
        Label(air.playback.status.title ?? "AirPlay setup",systemImage:"airplayvideo")
            .accessibilityLabel("AirPlay, " + (air.playback.status.title ?? "setup"))
    }
}
