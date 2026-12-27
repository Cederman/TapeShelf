// SPDX-License-Identifier: GPL-2.0-or-later
import AVKit
import SwiftUI
import AppKit

// Anchor AVKit's own list to the toolbar. Mouse, keyboard and VoiceOver
// all press the same visible button, with the video player already bound.
private struct AirRoutePicker: NSViewRepresentable {
    @MainActor final class Anchor: NSObject, @MainActor AVRoutePickerViewDelegate {
        weak var host: NSView?
        private var closed: (() -> Void)?

        func present(_ player: AVPlayer, changed: @escaping (Bool) -> Void) -> Bool {
            if closed != nil { return true }
            guard let host, host.window != nil else { return false }
            let picker = AVRoutePickerView(frame:host.bounds)
            picker.player = player
            picker.delegate = self
            picker.isRoutePickerButtonBordered = false
            for state: AVRoutePickerView.ButtonState in [.normal,.active,.normalHighlighted,.activeHighlighted] {
                picker.setRoutePickerButtonColor(.clear,for:state)
            }
            host.addSubview(picker)
            guard picker.accessibilityPerformPress() else {
                picker.removeFromSuperview()
                return false
            }
            closed = { changed(false) }
            changed(true)
            return true
        }

        func routePickerViewDidEndPresentingRoutes(_ picker: AVRoutePickerView) {
            picker.removeFromSuperview()
            finish()
        }

        func finish() {
            guard let closed else { return }
            self.closed = nil
            // Let the picker consume Escape before re-enabling Back.
            DispatchQueue.main.async { closed() }
        }
    }

    let anchor: Anchor

    func makeCoordinator() -> Anchor { anchor }
    func makeNSView(context: Context) -> NSView {
        let host = NSView()
        anchor.host = host
        return host
    }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView,coordinator: Anchor) { coordinator.finish() }
}

struct AirDestination<Label: View>: View {
    @Environment(\.studioCommands) private var commands
    @State private var anchor = AirRoutePicker.Anchor()
    @Binding var options: Bool
    let active: Bool
    let prepare: () -> AVPlayer?
    let changed: (Bool) -> Void
    let stop: () -> Void
    @ViewBuilder var label: () -> Label

    var body: some View {
        Button(action:commands {
            guard let video = prepare() else { options = true; return }
            if !anchor.present(video,changed:changed) {
                if !active { stop() }
                options = true
            }
        }, label:label)
        .background {
            AirRoutePicker(anchor:anchor).allowsHitTesting(false)
        }
        .keyboardShortcut("a",modifiers:[.command,.shift])
        .contextMenu {
            Button("AirPlay Options…",action:commands { options = true })
            if active { Button("Stop AirPlay",action:commands(stop)) }
        }
        .accessibilityAction(named:"AirPlay Options",commands { options = true })
    }
}

private struct AirOptions<Content: View>: View {
    let close: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Image(systemName:"airplayvideo").font(.title2).foregroundStyle(Sleeve.teal)
                Text("AirPlay Options").font(Paper.title(20))
                Spacer()
                Button(action:close) { Image(systemName:"xmark.circle") }
                    .buttonStyle(InstrumentButton(compact:true)).accessibilityLabel("Close AirPlay options")
                    .keyboardShortcut(.cancelAction)
            }
            content()
        }.fixedSize(horizontal:false,vertical:true).frame(width:323).padding(18)
            .background(Sleeve.paper).foregroundStyle(Sleeve.ink).environment(\.colorScheme,.dark)
    }
}

private struct AirNetwork: View {
    @Binding var preferred: String
    @State private var networks = [AirAddress]()

    var body: some View {
        Group {
            if networks.count > 1 {
                Picker("Network IP",selection:$preferred) {
                    Text("Automatic").tag("")
                    ForEach(networks,id:\.description) { address in Text(address.description).tag(address.description) }
                }
            } else if networks.isEmpty {
                Text("Join a private Wi-Fi or Ethernet network.").foregroundStyle(Sleeve.red)
                Button("Refresh") { reload() }
            }
        }.onAppear { reload() }
    }

    private func reload() {
        networks = AirAddress.networks()
        if !networks.contains(where:{ $0.description == preferred }) { preferred = "" }
    }
}

struct ArchiveAirPanel: View {
    @ObservedObject var player: FamilyPlayer
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AirOptions(close:{ dismiss() }) {
            if player.onTV {
                Text(player.tvMessage ?? "Connected to TV")
                Button("Stop AirPlay") { player.stopTV(); dismiss() }
                    .buttonStyle(ActionKey(ink:Sleeve.red))
            } else {
                if let issue = player.tvIssue { Text(issue).foregroundStyle(Enamel.gold) }
                Text("Choose a TV with AirPlay or ⇧⌘A. Press Play to watch a paused recording.")
                Text("Use a trusted home network. The TV can request picture and sound from this recording over a temporary, unencrypted stream.")
                    .foregroundStyle(Sleeve.muted).font(.callout)
                AirNetwork(preferred:$player.tvNetwork)
                    .onChange(of:player.tvNetwork) { _,_ in if !player.onTV { player.stopTV() } }
                Picker("Audio",selection:$player.audio) {
                    ForEach(ReviewOptions.Audio.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
            }
        }
    }
}

// Describe what AVPlayer reports after the external route becomes active.
// The receiver's own playback clock is unavailable here.
struct AirPlaybackProgress: Equatable {
    enum Status: Equatable {
        case inactive, connecting, playing, buffering, paused, disconnected

        var title: String? {
            switch self {
            case .inactive: return nil
            case .connecting: return "Connecting to TV…"
            case .playing: return "Playing on TV"
            case .buffering: return "AirPlay buffering…"
            case .paused: return "AirPlay paused"
            case .disconnected: return "AirPlay TV disconnected"
            }
        }
    }

    private(set) var status: Status = .inactive
    private(set) var hasPlayed = false

    mutating func observe(_ timeControlStatus: AVPlayer.TimeControlStatus, buffering: Bool, pausedByUser: Bool = false) {
        switch timeControlStatus {
        case .playing:
            hasPlayed = true
            status = .playing
        case .waitingToPlayAtSpecifiedRate:
            status = hasPlayed || buffering ? .buffering : .connecting
        case .paused:
            status = hasPlayed || pausedByUser ? .paused : .connecting
        @unknown default:
            status = hasPlayed ? .paused : .connecting
        }
    }

    mutating func end(routeLost: Bool) {
        status = routeLost ? .disconnected : .inactive
        hasPlayed = false
    }
}

@MainActor final class LiveAirPlay: ObservableObject {
    enum Phase { case off, choose, preparing, sending }
    @Published private(set) var phase: Phase = .off
    @Published private(set) var error: String?
    @Published private(set) var buffering = false
    @Published private(set) var playback = AirPlaybackProgress()
    @Published private(set) var timing: AirTiming?
    @Published private(set) var soundDelay = 0
    @Published private(set) var localSeconds = 0
    private var listenUntil = 0.0
    private var nextReading = 0.0
    @Published var sound = true { didSet {
        if phase == .sending { player?.isMuted = !sound }
    } }
    @Published var stereo = false
    @Published var network = ""
    private(set) var player: AVPlayer?
    private weak var screen: Screen?
    private var encoder: AirEncoder?
    private var address: AirAddress?
    private var service: AirServer?
    private var title: ArchiveTV?
    private var relay: ArchiveTV?
    private var liveAttached = false
    // A fixed playlist may predate the final packet if the Mac paused
    // while the recorder kept writing. nil denotes a growing event.
    private var fixedEnd: Int?
    private var waitingForSegment: Int?
    private var handoff = 0.0
    #if PREVIEW_TEST
    var simulatedRoute = false {
        didSet { if simulatedRoute && phase == .choose && title?.prepared == true { connect() } }
    }
    var testEncoder: AirEncoder? { encoder }
    var replayPending: Bool { waitingForSegment != nil || relay?.pending == true }
    #endif
    private var selectedTV: Bool {
        #if PREVIEW_TEST
        return simulatedRoute
        #else
        return player?.isExternalPlaybackActive == true
        #endif
    }
    private var link: URL?
    private var identity = UUID()
    private var monitor: Task<Void,Never>?
    private var started = 0.0
    private var stalled: Double?
    private var activity: NSObjectProtocol?
    init(_ screen: Screen) { self.screen = screen }

    func adjustSound(to ms:Int) {
        guard phase == .sending else { return }
        let value = AirAlignment.clamp(ms)
        if soundDelay == value { return }
        soundDelay = value
        encoder?.setSoundDelay(value)
    }

    // Let listeners hear the original white channel before the HLS encoder
    // without losing the Apple TV route. This never changes system volume.
    func compareOnMac() {
        if localSeconds > 0 { stopComparison(); return }
        guard phase == .sending, let screen, !screen.reviewAudio, screen.airExternal,
              screen.interruption == nil, !screen.listening else { return }
        screen.setSound(true,comparison:true)
        if screen.listening {
            listenUntil = ProcessInfo.processInfo.systemUptime+10
            localSeconds = 10
        }
    }
    private func stopComparison() {
        if localSeconds > 0 { screen?.setSound(false) }
        listenUntil = 0
        localSeconds = 0
    }

    func chooseTV() -> AVPlayer? {
        if let player { return player }
        guard let address = AirAddress.preferred(network) else { return nil }
        start(on:address)
        return player
    }

    func start(on address: AirAddress) {
        guard phase == .off, let screen, screen.canOfferTV else { return }
        self.address = address
        error = nil
        let id = identity
        let receiver = ArchiveTV(address:address,muted:true) { [weak self] event in
            guard let self, self.identity == id else { return }
            switch event {
            case .ready:
                self.title?.showTitle()
                if self.selectedTV { self.connect() }
            case .route(true): self.connect()
            case .failed(let reason): self.stop(message:reason)
            default: break
            }
        }
        player = receiver.player
        title = receiver
        phase = .choose
        receiver.prepare(waitingForVideo:!screen.watchingReplay)
    }

    func pickerChanged(_ open: Bool) {
        screen?.airPickerOpen = open
        guard phase == .choose else { return }
        monitor?.cancel()
        if open { return }
        let id = identity
        // Dismissing the list can also mean pairing is in progress. Only a
        // silent card is available until the player reports an external route.
        monitor = Task { [weak self] in
            try? await Task.sleep(for:.seconds(90))
            guard !Task.isCancelled, self?.identity == id else { return }
            self?.stop()
        }
    }

    private func connect() {
        guard phase == .choose, let screen else { return }
        guard screen.canOfferTV else { stop(); return }
        screen.airPreparing = true
        screen.setAirExternal(true)
        activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled],
            reason:"Watching Tape Shelf on an AirPlay TV")
        if screen.watchingReplay {
            prepareReplay()
            screen.replay.sendToTV()
        } else { prepareLive() }
    }

    // Reuse the routed AVPlayer across Live and Replay. Release one
    // producer before starting another. Neither owns the USB input.
    private func resetSource(keepTitle: Bool = false) {
        identity = UUID()
        monitor?.cancel()
        monitor = nil
        screen?.airFeed.attach(nil)
        player?.isMuted = true
        if !keepTitle {
            title?.stop(keepRoute:true)
            title = nil
            player?.pause()
        }
        service?.stop()
        service = nil
        encoder?.stop()
        encoder = nil
        relay?.stop(keepRoute:true)
        relay = nil
        stopComparison()
        link = nil
        liveAttached = false
        waitingForSegment = nil
        fixedEnd = nil
        playback = AirPlaybackProgress()
        timing = nil
        nextReading = 0
        stalled = nil
        buffering = false
        phase = .preparing
        started = ProcessInfo.processInfo.systemUptime
        handoff = started
    }

    private func prepareLive() {
        guard let screen, let address else { return }
        resetSource(keepTitle:true)
        let id = identity
        let wide = screen.wide, both = stereo
        monitor = Task { [weak self] in
            do {
                let waiting = try? AirWaitingScreen(wide:wide)
                let built = try await Task.detached(priority:.userInitiated) {
                    try AirEncoder(wide:wide,stereo:both) { waiting?.picture($0) ?? $0 }
                }.value
                guard let self, self.identity == id, !Task.isCancelled else { built.stop(); return }
                self.encoder = built
                built.setSoundDelay(self.soundDelay)
                let listener = try AirServer(address:address,window:built.window)
                self.service = listener
                listener.start { [weak self] url in
                    Task { @MainActor in
                        guard let self, self.identity == id else { return }
                        guard let url else {
                            self.stop(message:"AirPlay can’t reach this network. Check Wi-Fi and allow Local Network access for Tape Shelf.")
                            return
                        }
                        self.link = url
                    }
                }
                waiting?.observe(screen)
                screen.airFeed.attach(built)
                while !Task.isCancelled && self.identity == id {
                    self.poll()
                    try await Task.sleep(for:.milliseconds(180))
                    waiting?.observe(screen)
                }
            } catch {
                if let self, self.identity == id {
                    self.stop(message:"Couldn’t start AirPlay. Check your home network and try again.")
                }
            }
        }
    }

    private func poll() {
        guard let screen, let encoder else { stop(); return }
        if let message = encoder.problem { stop(message:message); return }
        if title != nil && !selectedTV {
            stop(message:"The AirPlay TV disconnected.",routeLost:true)
            return
        }
        if screen.hasCapture && screen.capture?.recorded?.priority.available == false {
            stop(message:"AirPlay stopped to give recording priority.")
            return
        }
        let status = encoder.window.status
        let now = ProcessInfo.processInfo.systemUptime
        // The archive may deliberately skip local preview frames to catch
        // up. The stream has its own encoder and clock. Real input loss
        // still stops it immediately in handleDisconnect.
        if status.age > 6 || screen.awaitingTransport || screen.interruption != nil {
            stop(message:"The live stream stopped updating. Check the capture device, then start AirPlay again.")
            return
        }
        if let video = player, !liveAttached, let link, status.segments >= AirWindow.minimum {
            title?.stop(keepRoute:true)
            title = nil
            liveAttached = true
            handoff = now
            let item = AVPlayerItem(url:link)
            item.preferredForwardBufferDuration = 2
            item.automaticallyPreservesTimeOffsetFromLive = true
            video.replaceCurrentItem(with:item)
            video.play()
        }
        if player?.status == .failed || (liveAttached && player?.currentItem?.status == .failed) {
            stop(message:"Couldn’t play the stream. Connect the TV and Mac to the same home network.")
            return
        }
        if phase == .preparing {
            if now-started > 22 { stop(message:"AirPlay timed out. Check network access and try again."); return }
            guard liveAttached && player?.currentItem?.status == .readyToPlay else { return }
        }
        guard let player else { return }
        if selectedTV {
            if phase != .sending {
                player.isMuted = !sound
                phase = .sending
                player.play()
            }
            if localSeconds > 0 {
                let left = Int(ceil(listenUntil-now))
                if left <= 0 { stopComparison() }
                else if left != localSeconds { localSeconds = left }
            }
            let timeControlStatus = player.timeControlStatus
            if now >= nextReading {
                nextReading = now+1
                timing = AirTiming(date:player.currentItem?.currentDate(),rate:Double(player.rate),
                                   waiting:timeControlStatus != .playing)
            }
            // The first drag from Live deliberately holds the TV until
            // release. Never mistake a long scrub for a stalled route.
            let scrubbing = screen.watchingReplay && screen.replay.dragging
            if timeControlStatus != .playing && !scrubbing {
                if stalled == nil { stalled = now }
                let delay = now-(stalled ?? now)
                if delay > 1 && !buffering { buffering = true }
                if delay > 20 {
                    stop(message:"The TV stopped playing. The Mac viewfinder is still available.")
                    return
                }
            } else if stalled != nil { buffering = false; stalled = nil }
            var progress = playback
            progress.observe(timeControlStatus,buffering:buffering,pausedByUser:scrubbing)
            if progress != playback { playback = progress }
        } else if phase == .sending || (screen.airExternal && now-handoff > 4) {
            // End the private stream on route loss. Never push a live camera
            // to a second receiver or leave a delayed echo playing locally.
            stop(message:"The AirPlay TV disconnected.",routeLost:true)
        }
    }

    // Losing the input ends a live stream. A routed Replay reads only
    // recorded packets, including after the user unplugs a finished deck.
    func liveInputEnded(_ message: String) {
        if relay == nil && screen?.watchingReplay != true {
            stop(message:phase == .choose ? nil : message,restoreSound:false)
        }
    }

    func returnToLive() {
        guard phase != .off, phase != .choose else { return }
        guard screen?.canStreamLive == true else { stop(); return }
        if relay != nil || !liveAttached { prepareLive() }
        else { player?.play() }
    }

    func holdReplay() {
        guard phase != .off, phase != .choose else { return }
        waitingForSegment = nil
        if let relay { relay.pause() }
        else { player?.pause() }
    }

    private func prepareReplay() {
        guard let address, let player else { return }
        resetSource()
        let id = identity
        relay = ArchiveTV(address:address,muted:true,player:player) { [weak self] event in
            guard let self, self.identity == id else { return }
            if case .failed(let reason) = event { self.stop(message:reason) }
        }
        phase = .sending
        monitor = Task { [weak self] in
            while !Task.isCancelled, self?.identity == id {
                self?.pollReplay()
                try? await Task.sleep(for:.milliseconds(180))
            }
        }
    }

    // Seek the receiver once on release, never for every pointer sample.
    // If the picture is newer than the event’s seekable range, show
    // the requested frame immediately from a fixed playlist. Switch to
    // continuous playback once enough of the tape has arrived.
    func followReplay(_ source: ReplaySource, at ms: Int, play: Bool) {
        guard phase != .off, phase != .choose, let screen, screen.watchingReplay else { return }
        if let reason = source.snapshot.media.playbackLimit { stop(message:reason); return }
        if relay == nil { prepareReplay() }
        guard let relay, phase == .sending else { return }
        let media = source.snapshot
        let waiting = play && !ArchiveStream.canSeek(ms,in:media)
        waitingForSegment = waiting ? ms : nil
        let follow = media.growing && play && !waiting
        let until = follow ? nil : media.end
        if !relay.streaming || fixedEnd != until {
            handoff = ProcessInfo.processInfo.systemUptime
            let program = ArchiveStream(origin:.recording(source),ranges:follow ? [] : [0..<media.end],
                start:ms,audio:stereo ? .stereo : .mono,wide:screen.wide)
            fixedEnd = until
            relay.load(program,at:ms,play:play && !waiting)
        } else {
            relay.pause()
            relay.seek(ms)
            if play && !waiting { relay.play() }
        }
        player?.isMuted = !sound || !selectedTV
    }

    func recordingChanged(from previous: RecordedMedia, to media: RecordedMedia) {
        // A manual capture pause can last indefinitely. An event playlist
        // would otherwise time out waiting for footage that isn't arriving.
        guard relay != nil, !media.final, previous.growing != media.growing else { return }
        screen?.replay.sendToTV()
    }

    private func pollReplay() {
        guard let screen, let player, let source = screen.replay.source else { stop(); return }
        guard source.priority.available else {
            stop(message:"AirPlay stopped to give recording priority.")
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if selectedTV {
            if let target = waitingForSegment {
                let media = source.snapshot
                if ArchiveStream.canSeek(target,in:media) {
                    followReplay(source,at:target,play:true)
                }
            }
            if player.isMuted == sound { player.isMuted = !sound }
            var progress = playback
            let status = waitingForSegment == nil ? player.timeControlStatus : .waitingToPlayAtSpecifiedRate
            progress.observe(status,buffering:waitingForSegment != nil,pausedByUser:!screen.replay.playing && relay?.pending == false)
            if playback != progress { playback = progress }
        } else {
            player.isMuted = true
            if now-handoff > 4 { stop(message:"The AirPlay TV disconnected.",routeLost:true) }
        }
    }

    func stop(message: String? = nil, restoreSound: Bool = true, routeLost: Bool = false) {
        guard phase != .off else { return }
        resetSource()
        address = nil
        player?.replaceCurrentItem(with:nil)
        player?.allowsExternalPlayback = false
        player = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        if screen?.airExternal == true { screen?.setAirExternal(false,restoreSound:restoreSound) }
        if screen?.airPreparing == true { screen?.airPreparing = false }
        timing = nil
        nextReading = 0
        soundDelay = 0
        error = message
        playback.end(routeLost:routeLost)
        phase = .off
        stalled = nil
        buffering = false
    }
}

struct AirSound: View {
    @ObservedObject var air: LiveAirPlay
    var body: some View {
        Button { air.sound.toggle() } label: {
            Label(air.sound ? "Mute TV" : "TV sound",systemImage:air.sound ? "speaker.wave.2" : "speaker.slash")
        }.help("Toggle the sound sent with the AirPlay picture")
    }
}

struct AirButton: View {
    @Environment(\.deckSurface) private var dark
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ObservedObject var screen: Screen
    @ObservedObject var air: LiveAirPlay
    @State private var confirmation = 0

    private var statusTitle: String {
        if let title = air.playback.status.title { return title }
        switch air.phase {
        case .off: return ""
        case .preparing: return "Preparing AirPlay"
        case .choose: return screen.airPickerOpen ? "Choose an AirPlay TV" : ""
        case .sending: return "Connecting to TV"
        }
    }

    var body: some View {
        let playing = air.playback.status == .playing
        let disconnected = air.playback.status == .disconnected
        let problem = air.error != nil && !disconnected
        let ready = dark ? Enamel.mint : Sleeve.teal
        let waiting = dark ? Enamel.gold : Sleeve.amber
        AirDestination(options:$screen.airPanel,active:screen.airExternal,prepare:air.chooseTV,
                       changed:air.pickerChanged,stop:{ air.stop() }) {
            Image(systemName:problem ? "exclamationmark.triangle" : "airplayvideo")
                .font(.title3)
                .symbolEffect(.bounce,value:confirmation)
                .frame(width:24,height:22)
                .foregroundStyle(problem ? (dark ? Enamel.flame : Sleeve.red) : playing ? ready : (dark ? Enamel.type : Sleeve.ink))
                .overlay(alignment:.topTrailing) {
                    if playing || disconnected {
                        Image(systemName:playing ? "checkmark.circle.fill" : "minus.circle.fill")
                            .font(.system(size:10,weight:.semibold)).foregroundStyle(playing ? ready : waiting)
                            .offset(x:3,y:-2).accessibilityHidden(true)
                    } else if air.phase == .preparing || air.phase == .sending {
                        Circle().fill(waiting).frame(width:7,height:7)
                            .offset(x:2,y:-1).accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(InstrumentButton())
        .accessibilityLabel("AirPlay")
        .accessibilityValue(problem ? (air.error ?? "") : statusTitle)
        .help(air.error ?? (screen.airExternal ? "Choose another TV  ⇧⌘A. Control-click to stop AirPlay or change the sound." :
            "Choose an AirPlay TV  ⇧⌘A. Control-click for options."))
        .onChange(of:air.playback.hasPlayed) { _, played in
            guard played else { return }
            if !reduced { confirmation += 1 }
            if voiceOver, NSApp.isActive { AccessibilityNotification.Announcement("AirPlay playback started.").post() }
        }
        .popover(isPresented:$screen.airPanel) { AirPanel(screen:screen,air:air) }
    }
}

struct AirPanel: View {
    @ObservedObject var screen: Screen
    @ObservedObject var air: LiveAirPlay
    var body: some View {
        AirOptions(close:{ screen.airPanel = false }) {
            if let error = air.error {
                if air.playback.status == .disconnected {
                    Label(error,systemImage:"minus.circle").foregroundStyle(Sleeve.muted)
                } else {
                    Text(error).foregroundStyle(Sleeve.red)
                }
            }
            switch air.phase {
            case .off,.choose:
                Text(screen.watchingReplay ? "Watch Replay on TV. Use the Mac to play, pause or scrub." :
                    "Watch live before or during recording. The TV plays a few seconds behind the Mac.")
                Text("Use a trusted network. This temporary, unencrypted stream can carry recorded footage and the camera’s live picture and sound.")
                    .foregroundStyle(Sleeve.muted).font(.callout)
                AirNetwork(preferred:$air.network)
                    .onChange(of:air.network) { _,_ in if air.phase == .choose { air.stop() } }
                Picker("Audio",selection:$air.stereo) {
                    Text(ReviewOptions.Audio.mono.rawValue).tag(false)
                    Text(ReviewOptions.Audio.stereo.rawValue).tag(true)
                }
                if screen.reviewAudio && !screen.watchingReplay {
                    Text("Pause the Archive player first.").foregroundStyle(Sleeve.red)
                } else if !screen.canOfferTV {
                    Text(screen.hasCapture && screen.capture?.recorded?.priority.available == false ?
                        "Waiting for recording to catch up." : "Waiting for live input.").foregroundStyle(Sleeve.muted)
                }
                Toggle("Sound on TV",isOn:$air.sound)
            case .preparing,.sending:
                Text(air.playback.status.title ?? "Connecting to TV…")
                    .font(.headline)
                if air.phase == .sending && screen.watchingReplay {
                    Text(screen.hasCapture ? "The TV follows Replay. Go Live returns both screens to the camera." :
                        "Recording finished. Keep watching here or choose Back to Live to end TV playback.")
                } else if air.phase == .sending {
                    AirControls(timing:air.timing,delay:air.soundDelay,listening:air.localSeconds,
                                failed:screen.soundError,adjust:air.adjustSound,compare:air.compareOnMac)
                } else {
                    Text("The TV plays a few seconds behind the Mac. You can record while it connects.")
                }
                Text("Stop AirPlay before switching back to the camera lens.")
                    .font(.callout).foregroundStyle(Sleeve.muted)
                Toggle("Sound on TV",isOn:$air.sound)
                HStack {
                    Button("Stop AirPlay") { air.stop() }.buttonStyle(ActionKey(ink:Sleeve.red))
                    Spacer()
                    Button("Done") { screen.airPanel = false }
                }
            }
        }
    }
}

struct AirControls: View {
    let timing: AirTiming?
    let delay: Int
    let listening: Int
    let failed: Bool
    let adjust: (Int) -> Void
    let compare: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label(timing?.waiting == true ? "Delay unavailable" : timing?.latencyLabel ?? "Measuring delay…",systemImage:"clock")
                Spacer()
                Text(timing?.rateLabel ?? "—").accessibilityLabel("Player speed \(timing?.rateLabel ?? "unknown")")
            }.font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(Sleeve.teal)
                .help("Tape Shelf estimates the delay from the AirPlay player’s position. The TV may add more delay.")
            Divider()
            HStack {
                Text("TV sound").font(.headline)
                Spacer()
                Text(AirAlignment.description(delay)).monospacedDigit().font(.callout)
            }
            HStack {
                Button("Earlier") { adjust(delay-AirAlignment.step) }
                    .disabled(delay <= -AirAlignment.limit)
                    .help("If sound is late, move it 20 ms earlier.")
                Button("Later") { adjust(delay+AirAlignment.step) }
                    .disabled(delay >= AirAlignment.limit)
                    .help("If sound comes first, move it 20 ms later.")
                Spacer()
                Button("Reset") { adjust(0) }.disabled(delay == 0)
            }
            Text("Each step moves the TV sound by 20 ms. Wait for the change to reach the TV before adjusting again.")
                .fixedSize(horizontal:false,vertical:true)
                .font(.callout).foregroundStyle(Sleeve.muted)
            Button(action:compare) {
                Label(listening > 0 ? "Stop Mac sound · \(listening) s" : "Compare on Mac for 10 s",
                      systemImage:listening > 0 ? "speaker.slash" : "hifispeaker")
                    .monospacedDigit()
            }.help("Listen to the live white input on the Mac while the TV keeps playing.")
            if failed {
                Text("Couldn’t play sound on the Mac. Check the selected sound output.").font(.callout).foregroundStyle(Sleeve.red)
            }
        }
        .padding(12)
        .background(Paper.sheet,in:RoundedRectangle(cornerRadius:10))
    }
}
