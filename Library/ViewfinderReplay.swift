// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Viewfinder transport has no writer commands. The growing timeline is
// published by the recorder, and the playhead belongs only to the viewer.
@MainActor final class ViewfinderReplay: ObservableObject {
    private weak var screen: Screen?
    private(set) var source: ReplaySource?
    private(set) var player: MasterPlayback?
    @Published private(set) var point = 0
    @Published private(set) var playing = false
    @Published private(set) var dragging = false
    @Published private(set) var waiting = false
    @Published var muted = false { didSet { routeChanged() } }
    private var resumeAfterDrag = false
    private var seeking = false
    private var requested = 0
    private var lastDragEnd = 0
    var watching: Bool { source != nil }
    var end: Int { source?.snapshot.end ?? screen?.capture?.recorded?.end ?? 0 }
    var timelineEnd: Int { dragging ? lastDragEnd : end }
    private var latestField: Int {
        // Audio can run past the most recent picture. Pause Live on the
        // latest captured field, including the first field of a short take.
        guard let time = source?.snapshot.lastVideoMS else { return max(0,end-1) }
        if let media = source?.snapshot.media, media.clock == .sessionPTS {
            return max(0,min(end-1,time+SourceTime.ms(media.frameTicks/2)))
        }
        return max(0,min(end-1,(time+19)/40*40+20))
    }
    var visible: MasterSample? {
        guard !dragging, !waiting else { return nil }
        return player?.playingSample
    }
    var time: Int { dragging || waiting ? point : player?.playingPosition ?? point }

    init(_ screen: Screen) { self.screen = screen }

    func receive(_ progress: CaptureProgress) {
        guard let source else { return }
        guard let media = progress.recorded, media.id == source.id,
              progress.phase != .failed, media.priority.available else {
            leave(stopTV:true)
            screen?.notice = progress.phase == .failed ? "Replay closed. Check the recording report." :
                "Replay stopped to give recording priority."
            return
        }
        let previous = source.snapshot
        source.update(media)
        if previous.growing != media.growing || previous.final != media.final {
            screen?.air.recordingChanged(from:previous,to:media)
        }
    }

    private func enter() -> Bool {
        if watching { return true }
        guard let screen, let media = screen.capture?.recorded, media.end > 0 else { return false }
        guard media.priority.available else {
            screen.notice = "Recording needs time to catch up. Try Replay again in a moment."
            return false
        }
        let source = ReplaySource(media)
        self.source = source
        player = MasterPlayback(.recording(source))
        muted = screen.replayMuted
        screen.setReviewAudio(true)
        screen.watchingReplay = true
        return true
    }

    func routeChanged() {
        player?.muted = muted || screen?.airExternal == true
    }

    func leave(stopTV: Bool = false) {
        guard watching else { return }
        player?.stop()
        player = nil
        source = nil
        dragging = false
        seeking = false
        waiting = false
        playing = false
        point = 0
        guard let screen else { return }
        screen.watchingReplay = false
        screen.setReviewAudio(false)
        if stopTV || !screen.hasCapture { screen.air.stop() }
        else { screen.air.returnToLive() }
    }

    // Freeze the scale for the duration of a drag. A stationary pointer
    // should stay on its chosen picture as the tape keeps growing.
    func drag(to fraction: Double) {
        if !dragging {
            resumeAfterDrag = !watching || playing
            guard enter() else { return }
            lastDragEnd = end
            dragging = true
            pause()
            screen?.air.holdReplay()
        }
        let target = Int(Double(lastDragEnd)*min(1,max(0,fraction)))
        show(target)
    }

    func release() {
        guard dragging else { return }
        dragging = false
        if resumeAfterDrag { play() }
        else { sendToTV() }
    }

    func jump(to ms: Int) {
        let resume = !watching || playing
        guard enter() else { return }
        pause()
        show(ms)
        if resume { play() }
        else { sendToTV() }
    }

    @discardableResult
    func stepFrame(_ offset: Int) -> Bool {
        guard !dragging else { return false }
        let start: Int
        if watching {
            pause()
            start = point
        } else {
            guard offset < 0, screen?.canReplay == true, enter() else { return false }
            start = latestField
        }
        let before = point
        player?.step(from:start,by:offset,through:latestField) { [weak self,weak player] result in
            guard let self, let player, self.player === player, !self.playing, !self.dragging, self.point == before else { return }
            do { self.jump(to:try result.get()) }
            catch { self.failed(error) }
        }
        return true
    }

    func toggle() {
        if !watching {
            guard enter() else { return }
            show(latestField)
            sendToTV()
        } else if playing {
            pause()
            sendToTV()
        } else {
            if point >= end && source?.snapshot.growing == false { show(0) }
            play()
        }
    }

    func pause() {
        if playing {
            point = min(end,time)
            if !seeking { player?.stop() }
            playing = false
            waiting = seeking
        }
    }

    private func show(_ ms: Int) {
        let time = max(0,min(latestField,ms))
        let target = source?.snapshot.media.clock == .sessionPTS ? time : time/20*20
        point = target
        requested = target
        guard !seeking, let player else { return }
        if player.current?.stamp == target { waiting = false; return }
        seeking = true
        waiting = true
        player.show(target) { [weak self,weak player] event in
            guard let self, let player, self.player === player else { return }
            self.seeking = false
            if case .failed(let issue) = event { self.failed(issue); return }
            if self.requested != target { self.show(self.requested); return }
            self.waiting = false
            if self.playing { self.run() }
        }
    }

    private func play() {
        guard let source, !playing else { return }
        if source.snapshot.growing && point+100 >= end { leave(); return }
        playing = true
        if !seeking { run() }
        sendToTV()
    }

    private func run() {
        guard let player, let source, point < end else { playing = false; return }
        waiting = true
        let mode: ReviewOptions.Audio = screen?.air.stereo == true ? .stereo : .mono
        player.play([point..<end],audio:mode) { [weak self,weak player] event in
            guard let self, let player, self.player === player, self.playing else { return }
            switch event {
            case .ready: self.waiting = false
            case .position(let ms):
                self.point = min(self.end,ms)
                if source.snapshot.growing && ms+80 >= self.end { self.leave() }
            case .ended:
                self.playing = false
                self.waiting = false
                self.point = self.end
                // Let the receiver play its buffered tail to the end.
                if source.snapshot.growing { self.leave() }
            case .failed(let issue): self.failed(issue)
            }
        }
    }

    func sendToTV() {
        guard let source, !dragging else { return }
        screen?.air.followReplay(source,at:min(max(0,end-1),time),play:playing)
    }

    private func failed(_ issue: Error) {
        leave(stopTV:true)
        screen?.notice = "Replay stopped. " + issue.localizedDescription
    }
}

@MainActor extension Screen {
    var canReplay: Bool {
        guard let p = capture, let media = p.recorded else { return false }
        return p.phase != .failed && p.video > 0 && media.end > 0 && media.priority.available
    }
    var showReplayBar: Bool { watchingReplay || (hasCapture && canReplay) }
    var canOfferTV: Bool {
        watchingReplay ? canReplay && replay.source?.snapshot.media.playbackLimit == nil : canStreamLive
    }

    func markReplayFrame() {
        guard let source = replay.source, let location = replay.visible?.location else {
            notice = "Wait for a recorded picture to mark this moment."
            return
        }
        activeWriter?.mark(replay:(source.id,location))
    }
}
