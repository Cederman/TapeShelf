// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation

// The system route picker needs an AVPlayer. Create it only on request.
// Its initial item contains just the Tape Shelf logo. The recording becomes
// available to the route only when a TV is selected and playback is wanted.
@MainActor final class ArchiveTV {
    enum Event {
        case ready
        case route(Bool)
        case status(AVPlayer.TimeControlStatus)
        case position(Int)
        case ended
        case failed(String)
    }

    let player: AVPlayer
    private let address: AirAddress
    private let send: (Event) -> Void
    private var service: AirServer?
    private var stream: ArchiveStream?
    private var preparing: Task<Void,Never>?
    private var route: NSKeyValueObservation?
    private var control: NSKeyValueObservation?
    private var status: NSKeyValueObservation?
    private var observer: Any?
    private var completed: NSObjectProtocol?
    private var failure: NSObjectProtocol?
    private var binding = UUID()
    private var ready = false
    private var target: Int?
    private var seeking = false
    private var playing = false
    var pending: Bool { target != nil }
    var streaming: Bool { stream != nil }
    #if PREVIEW_TEST
    var prepared: Bool { route != nil }
    #endif

    init(address: AirAddress, muted: Bool, player: AVPlayer = AVPlayer(), send: @escaping (Event) -> Void) {
        self.player = player
        self.address = address
        self.send = send
        player.isMuted = muted
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = true
        #if PREVIEW_TEST
        player.allowsExternalPlayback = false
        #endif
    }

    func prepare(waitingForVideo: Bool = false) {
        preparing = Task { [weak self] in
            let logo = try? await AirPlayCard.make(waitingForVideo:waitingForVideo)
            guard let self, !Task.isCancelled else { return }
            self.preparing = nil
            self.control = self.player.observe(\.timeControlStatus,options:[.new]) { [weak self] _,_ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.streaming, self.playing else { return }
                    self.send(.status(self.player.timeControlStatus))
                }
            }
            if let logo { self.serve(logo) }
            else { self.titleReady() }
        }
    }

    // The picker opens immediately. A quick choice can precede both the
    // title and its listener. Read the initial route as well as future changes.
    private func titleReady() {
        guard route == nil else { return }
        route = player.observe(\.isExternalPlaybackActive,options:[.initial,.new]) { [weak self] _,_ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.route != nil else { return }
                self.send(.route(self.player.isExternalPlaybackActive))
            }
        }
        send(.ready)
    }

    func showTitle() {
        if !streaming && ready { player.play() }
    }

    func load(_ source: ArchiveStream, at ms: Int, play: Bool) {
        detach()
        target = ms
        playing = play
        stream = source
        serve(source)
    }

    private func serve(_ source: any AirResources) {
        let id = binding
        do {
            let server = try AirServer(address:address,window:source)
            service = server
            server.start { [weak self] url in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.binding == id else { return }
                    guard let url else {
                        self.send(.failed("Check your home network and allow Local Network access for Tape Shelf."))
                        return
                    }
                    guard self.status == nil else { return }
                    let item = AVPlayerItem(url:url)
                    item.preferredForwardBufferDuration = 3
                    self.attach(item)
                }
            }
        } catch { send(.failed(error.localizedDescription)) }
    }

    private func attach(_ item: AVPlayerItem) {
        let id = binding
        status = item.observe(\.status,options:[.initial,.new]) { [weak self] item,_ in
            let value = item.status
            DispatchQueue.main.async { [weak self] in
                guard let self, self.binding == id else { return }
                if value == .failed { self.failed() }
                if value == .readyToPlay && !self.ready {
                    self.ready = true
                    if self.streaming { self.submitSeek() }
                    else { self.titleReady() }
                }
            }
        }
        player.replaceCurrentItem(with:item)
        if streaming {
            observer = player.addPeriodicTimeObserver(forInterval:CMTime(value:1,timescale:10),queue:.main) { [weak self] time in
                MainActor.assumeIsolated {
                    guard let self, self.binding == id, self.playing, !self.pending,
                          let ms = Self.milliseconds(time) else { return }
                    self.send(.position(ms))
                }
            }
        }
        completed = NotificationCenter.default.addObserver(forName:AVPlayerItem.didPlayToEndTimeNotification,
            object:item,queue:.main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.binding == id else { return }
                if !self.streaming {
                    self.player.seek(to:.zero)
                    self.player.play()
                } else if self.playing && !self.pending { self.send(.ended) }
            }
        }
        failure = NotificationCenter.default.addObserver(forName:AVPlayerItem.failedToPlayToEndTimeNotification,
            object:item,queue:.main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.binding == id else { return }
                self.failed()
            }
        }
    }

    private func failed() {
        if !streaming {
            detach()
            titleReady()
        } else {
            send(.failed(stream?.problem ?? "The TV stopped playing. Check your network and try AirPlay again."))
        }
    }

    private static func milliseconds(_ time: CMTime) -> Int? {
        let seconds = time.seconds
        guard seconds.isFinite, seconds >= 0, seconds < 3_000_000 else { return nil }
        return Int(seconds*1000)
    }

    var timeMS: Int? {
        guard streaming, ready, !pending else { return nil }
        return Self.milliseconds(player.currentTime())
    }

    func seek(_ ms: Int) {
        guard streaming else { return }
        target = ms
        if playing { player.pause() }
        submitSeek()
    }

    private func submitSeek() {
        guard ready, !seeking, target != nil else { return }
        seeking = true
        let id = binding
        DispatchQueue.main.async { [weak self] in
            guard let self, self.binding == id, let time = self.target else { return }
            let at = CMTime(value:Int64(time),timescale:1000)
            self.player.seek(to:at,toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] finished in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.binding == id else { return }
                    self.seeking = false
                    if self.target != time { self.submitSeek(); return }
                    self.target = nil
                    if !finished { self.failed() }
                    else if self.playing { self.player.play() }
                }
            }
        }
    }

    func play() {
        playing = true
        if ready && !pending { player.play() }
    }

    func pause() {
        playing = false
        player.pause()
    }

    private func detach() {
        binding = UUID()
        pause()
        ready = false
        target = nil
        seeking = false
        status = nil
        player.currentItem?.cancelPendingSeeks()
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        if let completed { NotificationCenter.default.removeObserver(completed); self.completed = nil }
        if let failure { NotificationCenter.default.removeObserver(failure); self.failure = nil }
        service?.stop()
        service = nil
        stream = nil
    }

    func stop(keepRoute: Bool = false) {
        route = nil
        control = nil
        preparing?.cancel()
        preparing = nil
        detach()
        if keepRoute { return }
        player.replaceCurrentItem(with:nil)
        player.allowsExternalPlayback = false
    }
}
