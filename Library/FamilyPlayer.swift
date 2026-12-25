// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import AppKit
import SwiftUI

// Half-open source ranges. A preview has its own short playback clock, but
// the timeline, stills and bookmarks always use the full recording clock.
struct AuditionPlan: Sendable {
    let ranges: [Range<Int>]
    var duration: Int { ranges.reduce(0) { $0 + $1.count } }

    init?(length: Int, at: Int, resume: Int? = nil) {
        let next = resume ?? at
        guard length > 0, ArchiveSession.times.contains(length),
              at >= 0, next >= at, next <= length else { return nil }
        let start = max(0,at-2400), end = min(length,next+2400)
        ranges = at == next ? [start..<end] : [start..<at,next..<end].filter { !$0.isEmpty }
        guard !ranges.isEmpty else { return nil }
    }

    func sourceMS(_ local: Int) -> Int {
        var remainder = max(0,local)
        for range in ranges {
            if remainder < range.count { return range.lowerBound + remainder }
            remainder -= range.count
        }
        return ranges[ranges.count-1].upperBound
    }

    func compose(_ asset: AVAsset) async throws -> AVMutableComposition {
        let result = AVMutableComposition()
        let tracks = try await asset.load(.tracks)
        for type in [AVMediaType.video,.audio] {
            guard let source = tracks.first(where:{ $0.mediaType == type }),
                  let target = result.addMutableTrack(withMediaType:type,
                    preferredTrackID:kCMPersistentTrackID_Invalid) else {
                throw ArchiveError("Missing picture or sound track.")
            }
            let bounds = try await source.load(.timeRange)
            // Use identical destinations for both tracks, including AAC with
            // a slightly shorter final packet. Never push the next join back.
            var destination = CMTime.zero
            for range in ranges {
                try Task.checkCancellation()
                let clip = CMTimeRange(start:CMTime(value:Int64(range.lowerBound),timescale:1000),
                                       duration:CMTime(value:Int64(range.count),timescale:1000))
                let portion = CMTimeRangeGetIntersection(clip,otherRange:bounds)
                guard portion.isValid, !portion.isEmpty else { throw ArchiveError("Empty preview range.") }
                try target.insertTimeRange(portion,of:source,at:destination+(portion.start-clip.start))
                destination = destination + clip.duration
            }
        }
        return result
    }
}

// Only the cursor, time readout and neighbouring actions need every clock
// tick. Publishing position through the whole player rebuilt the workstation,
// including the static filmstrip and notes, on each 100 ms observation.
@MainActor final class PlaybackPosition: ObservableObject {
    @Published fileprivate(set) var ms = 0
}

struct AtPlayhead<Content: View>: View {
    @ObservedObject var position: PlaybackPosition
    @ViewBuilder var content: (Int) -> Content
    var body: some View { content(position.ms) }
}

// Only load a local, complete viewing copy matched to a manifest. Playback
// starts only by user action. The deck, master and system volume are separate.
@MainActor final class FamilyPlayer: ObservableObject {
    weak var live: Screen?
    let player = AVPlayer()
    @Published private(set) var link: UUID?
    @Published private(set) var url: URL?
    @Published private(set) var length = 0
    let position = PlaybackPosition()
    private(set) var point: Int {
        get { position.ms }
        set { if position.ms != newValue { position.ms = newValue } }
    }
    @Published private(set) var running = false
    @Published private(set) var auditioning = false
    @Published private(set) var auditionIssue: String?
    @Published private(set) var message: String?
    @Published private(set) var available = false
    @Published private(set) var waitingForTVPlay = false
    @Published private var tvPlayback: AirPlaybackProgress?
    var tvMessage: String? {
        guard let tvPlayback, !auditioning else { return nil }
        if waitingForTVPlay { return "Press Play to watch on your TV" }
        if !running { return AirPlaybackProgress.Status.paused.title }
        return tvPlayback.status.title ?? AirPlaybackProgress.Status.connecting.title
    }
    @Published var muted = false { didSet { player.isMuted = muted } }
    private(set) var holds = Set<Int>()
    private var observer: Any?
    private var completed: NSObjectProtocol?
    private var failure: NSObjectProtocol?
    private var status: NSKeyValueObservation?
    private var route: NSKeyValueObservation?
    private var playbackStatus: NSKeyValueObservation?
    private var titleCard: (movie: AVPlayerItem, card: AirPlayCard)?
    private var generation = UUID()
    // Every attachment gets a fresh token, even when restoring the same
    // player item. Queued notifications must never finish a later preview.
    private var binding = UUID()
    private var audition: (original: AVPlayerItem?, anchor: Int, plan: AuditionPlan)?
    private var temporaryPreview: PreviewFile?
    private var preparing: Task<Void,Never>?
    private var seeking = false
    #if PREVIEW_TEST
    private(set) var submittedSeeks = 0
    var pendingSeek: Bool { seeking }
    var rejectNextSeek = false
    #endif
    private var checking: Task<Void,Never>?
    @Published private(set) var checkingCopy = false

    init() {
        #if PREVIEW_TEST
        player.allowsExternalPlayback = false
        #endif
    }

    func load(clip: UUID?, copy: URL?, duration: Int, session: ArchiveSession?) {
        clear()
        link = clip
        length = max(0,duration)
        guard let copy, let session, session.id == clip, copy.isFileURL,
              copy.pathExtension.lowercased() == "mp4", length > 0 else { return }
        let id = generation
        url = copy
        checkingCopy = true
        // A replaced MP4 can have exactly the right length and the wrong
        // picture. Validate the movie against the sidecar before opening it.
        // Old copies have session and timing checks only.
        checking = Task.detached(priority:.utility) { [weak self] in
            let result: Result<[Int],Error> = Result {
                guard let log = CatalogStore.playbackLog(copy,for:session) else {
                    throw ArchiveError("Missing or mismatched timing notes. Make a new viewing copy.")
                }
                let f = try FileHandle(forReadingFrom:copy)
                defer { try? f.close() }
                guard let data = try f.read(upToCount:12), data.count == 12, data[4..<8] == Data("ftyp".utf8) else {
                    throw ArchiveError("Unreadable viewing copy. Make a new MP4 from the masters.")
                }
                if let expected = log.mp4SHA256,
                   try LocalStore.hash(copy,check:{ try Task.checkCancellation() }) != expected {
                    throw ArchiveError("This MP4 changed after export. Make a new copy to keep bookmarks aligned.")
                }
                return log.heldPictureMS ?? []
            }
            if !Task.isCancelled {
                await self?.checked(result,for:id,copy:copy)
            }
        }
    }

    private func checked(_ result: Result<[Int],Error>,for id: UUID,copy: URL) {
        guard generation == id else { return }
        checkingCopy = false
        checking = nil
        if case let .failure(error) = result { fail(error.localizedDescription); return }
        if case let .success(times) = result { holds = Set(times) }
        player.preventsDisplaySleepDuringVideoPlayback = true
        player.actionAtItemEnd = .pause
        attach(AVPlayerItem(url:copy))
        route = player.observe(\.isExternalPlaybackActive,options:[.new]) { [weak self] _,_ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id else { return }
                self.externalPlaybackChanged(self.player.isExternalPlaybackActive)
            }
        }
    }

    // Only a new video route can request a card. Opening the picker or
    // pausing a movie already on the TV must leave the movie in place.
    func externalPlaybackChanged(_ active: Bool) {
        if !active {
            guard tvPlayback != nil else { return }
            playbackStatus = nil
            tvPlayback = nil
            // A route change can move the decoder to the previous keyframe.
            if waitingForTVPlay { dismissCard() }
            else if !auditioning, !seeking { seek(point) }
            return
        }
        guard tvPlayback == nil, available, !auditioning, live?.hasCapture != true else { return }
        tvPlayback = AirPlaybackProgress()
        playbackStatus = player.observe(\.timeControlStatus,options:[.initial,.new]) { [weak self] _,_ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.running, var progress = self.tvPlayback else { return }
                progress.observe(self.player.timeControlStatus,buffering:false)
                if self.tvPlayback != progress { self.tvPlayback = progress }
            }
        }
        guard !running else { return }
        waitingForTVPlay = true
        guard live?.airPreparing != true else { return }
        preparing = Task { [weak self] in
            let card = try? await AirPlayCard.make()
            guard let self, !Task.isCancelled, self.waitingForTVPlay else { return }
            self.preparing = nil
            guard let card, let movie = self.player.currentItem, self.live?.hasCapture != true else { return }
            self.detach()
            self.titleCard = (movie,card)
            self.attach(AVPlayerItem(url:card.url))
            self.player.play()
        }
    }

    private func dismissCard() {
        guard waitingForTVPlay else { return }
        waitingForTVPlay = false
        preparing?.cancel()
        preparing = nil
        restoreMovie()
        seek(point)
    }

    private func restoreMovie() {
        guard let titleCard else { return }
        player.pause()
        detach()
        self.titleCard = nil
        attach(titleCard.movie)
    }

    private func attach(_ item: AVPlayerItem) {
        let id = binding
        status = item.observe(\.status,options:[.initial,.new]) { [weak self] observed,_ in
            let ready = observed.status
            let ms = observed.duration.seconds * 1000
            let code = (observed.error as NSError?)?.code
            DispatchQueue.main.async { [weak self] in
                guard let self, self.binding == id else { return }
                if self.titleCard != nil {
                    if ready == .failed { self.restoreMovie() }
                    return
                }
                if ready == .failed {
                    self.fail(code.map { "The Mac could not decode this copy (error \($0)). Try opening it in QuickTime or making a fresh viewing copy." })
                } else if ready == .readyToPlay {
                    if let audition = self.audition {
                        guard self.live?.hasCapture != true else { self.pause(); return }
                        guard ms.isFinite, abs(ms-Double(audition.plan.duration)) < 100 else { self.fail(); return }
                        if !self.running { self.beginPlayback() }
                        return
                    }
                    guard ms.isFinite, abs(ms-Double(self.length)) < 100 else { self.fail(); return }
                    guard !self.available else { return }
                    self.available = true
                    if self.point > 0 { self.seek(self.point) }
                }
            }
        }
        if player.currentItem !== item { player.replaceCurrentItem(with:item) }
        observer = player.addPeriodicTimeObserver(forInterval:CMTime(value:1,timescale:10),queue:.main) { [weak self] time in
            let seconds = time.seconds
            // The observer already runs on the main queue. A second hop can
            // deliver an old clock sample after a drag has finished.
            MainActor.assumeIsolated {
                guard let self, id == self.binding, self.running, !self.seeking,
                      seconds.isFinite, seconds >= 0, seconds < 3_000_000 else { return }
                let ms = Int((seconds*1000).rounded())
                self.point = min(self.length,self.audition?.plan.sourceMS(ms) ?? ms)
            }
        }
        completed = NotificationCenter.default.addObserver(forName:AVPlayerItem.didPlayToEndTimeNotification,
            object:item,queue:.main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.binding == id else { return }
                if self.titleCard != nil {
                    self.player.seek(to:.zero)
                    self.player.play()
                    return
                }
                guard self.running, !self.seeking else { return }
                let preview = self.auditioning
                self.pause()
                if !preview { self.point = self.length }
            }
        }
        failure = NotificationCenter.default.addObserver(forName:AVPlayerItem.failedToPlayToEndTimeNotification,
            object:item,queue:.main) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.binding == id else { return }
                if self.titleCard != nil { self.restoreMovie(); return }
                self.fail()
            }
        }
    }

    func preview(cut: ReviewedCut, skip: Bool) {
        guard available, ArchiveSession.times.contains(length),
              (try? ReviewedCut.retainedMS([cut],duration:length)) != nil,
              let plan = AuditionPlan(length:length,at:cut.startMS,resume:skip ? cut.endMS : nil) else { return }
        audition(plan)
    }

    func previewChange(atMS: Int) {
        guard let plan = AuditionPlan(length:length,at:atMS) else { return }
        audition(plan)
    }

    // A project can be reviewed before a full viewing copy exists. Use
    // the same checked, bounded range exporter and discard its MP4 on exit.
    private final class PreviewFile: @unchecked Sendable {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TapePreview-" + UUID().uuidString)
        let movie: URL
        init(_ job: ReviewJob, selection: MovieSelection) throws {
            try LocalStore.directory(directory)
            do {
                var options = ReviewOptions()
                options.destination = directory
                movie = try job.export(selections:[selection],options:options)
            } catch {
                try? FileManager.default.removeItem(at:directory)
                throw error
            }
        }
        deinit { try? FileManager.default.removeItem(at:directory) }
    }

    func previewChapter(atMS: Int, clip: TakeLink, session: ArchiveSession) {
        guard link == clip.id, clip.matches(session), !checkingCopy, live?.hasCapture != true,
              let plan = AuditionPlan(length:length,at:atMS), let range = plan.ranges.first else { return }
        pause()
        seek(atMS)
        if available { audition(plan); return }
        detach()
        let id = binding, job = ReviewJob()
        let selection = MovieSelection(clip.folder,session:session,range:ClipRange(start:range.lowerBound,end:range.upperBound))
        audition = (nil,atMS,plan)
        auditioning = true
        auditionIssue = nil
        preparing = Task { [weak self] in
            do {
                let file = try await withTaskCancellationHandler {
                    try await Task.detached(priority:.userInitiated) { try PreviewFile(job,selection:selection) }.value
                } onCancel: { job.cancel() }
                guard let self, self.binding == id, !Task.isCancelled else { return }
                self.preparing = nil
                self.temporaryPreview = file
                self.point = plan.sourceMS(0)
                self.attach(AVPlayerItem(url:file.movie))
            } catch {
                guard let self, self.binding == id, !Task.isCancelled else { return }
                self.pause()
                self.auditionIssue = error.localizedDescription
            }
        }
    }

    private func audition(_ plan: AuditionPlan) {
        guard available, live?.hasCapture != true else { return }
        dismissCard()
        guard let original = audition?.original ?? player.currentItem else { return }
        player.pause()
        running = false
        detach()
        let id = binding
        audition = (original,audition?.anchor ?? point,plan)
        auditioning = true
        auditionIssue = nil
        let asset = original.asset
        preparing = Task { [weak self] in
            do {
                let joined = try await plan.compose(asset)
                guard let self, self.binding == id, !Task.isCancelled else { return }
                self.preparing = nil
                guard self.live?.hasCapture != true else { self.pause(); return }
                self.point = plan.sourceMS(0)
                self.attach(AVPlayerItem(asset:joined))
            } catch {
                guard let self, self.binding == id, !Task.isCancelled else { return }
                self.fail()
            }
        }
    }

    private func fail(_ reason: String? = nil) {
        if auditioning {
            pause()
            auditionIssue = "Couldn’t preview this change. Check the recording or make a new viewing copy."
            return
        }
        pause()
        available = false
        message = reason ?? "The viewing copy wouldn’t play or has changed length. Export a new viewing copy."
    }
    private func detach() {
        binding = UUID()
        preparing?.cancel()
        preparing = nil
        seeking = false
        player.currentItem?.cancelPendingSeeks()
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        if let completed { NotificationCenter.default.removeObserver(completed); self.completed = nil }
        if let failure { NotificationCenter.default.removeObserver(failure); self.failure = nil }
        status?.invalidate()
        status = nil
    }
    func clear() {
        route = nil
        playbackStatus = nil
        tvPlayback = nil
        if titleCard != nil { player.pause() }
        titleCard = nil
        waitingForTVPlay = false
        stopPlayback()
        generation = UUID()
        checking?.cancel()
        checking = nil
        checkingCopy = false
        detach()
        audition = nil
        auditioning = false
        auditionIssue = nil
        player.replaceCurrentItem(with:nil)
        temporaryPreview = nil
        holds = []
        url = nil
        link = nil
        length = 0
        point = 0
        available = false
        message = nil
    }
    func pause() {
        dismissCard()
        stopPlayback()
        if let audition { restore(audition.anchor) }
    }
    private func restore(_ target: Int) {
        guard let audition else { return }
        detach()
        self.audition = nil
        auditioning = false
        if let original = audition.original { attach(original) }
        else { player.replaceCurrentItem(with:nil); temporaryPreview = nil }
        seek(target)
    }
    private func stopPlayback() {
        if running || auditioning { player.pause() }
        if running { running = false }
        if live?.reviewAudio == true { live?.setReviewAudio(false) }
    }
    func play() {
        guard available, !running, !auditioning, live?.hasCapture != true else { return }
        dismissCard()
        if point >= length { seek(0) }
        beginPlayback()
    }
    private func beginPlayback() {
        auditionIssue = nil
        live?.air.stop(restoreSound:false)
        if live?.reviewAudio != true { live?.setReviewAudio(true) }
        player.isMuted = muted
        running = true
        if !seeking { player.play() }
    }
    func toggle() { if running || auditioning { pause() } else { play() } }
    // Sample the player clock, not the 10 Hz label. The viewing copy is
    // 50p and the end position lies just beyond its last image.
    func still() -> (StillSource,Int)? {
        guard available, length > 0, let item = player.currentItem else { return nil }
        let current = item.currentTime().seconds * 1000
        let ms = current.isFinite ? Int(max(0,current).rounded(.down)) : 0
        let requested: Int
        if seeking || !current.isFinite || preparing != nil || waitingForTVPlay {
            requested = point
        } else if let plan = audition?.plan {
            // At the last instant of a tail edit, the next source frame
            // already belongs to the exclusion.
            requested = plan.sourceMS(min(ms,plan.duration-1))
        } else {
            requested = ms
        }
        let frameMS = max(0,min(max(0,length-1),requested))/20*20
        return (.recording((audition?.original ?? titleCard?.movie ?? item).asset,frameMS),frameMS)
    }
    func seek(_ ms: Int) {
        if auditioning {
            stopPlayback()
            restore(ms)
            return
        }
        point = min(length,max(0,ms))
        guard available, !seeking, titleCard == nil else { return }
        if running { player.pause() }
        if auditionIssue != nil { auditionIssue = nil }
        seeking = true
        let id = binding
        // A drag can deliver several positions in one event. Issue the
        // newest one at the next main-queue opportunity, without a timer.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.binding == id, self.seeking else { return }
            if self.available { self.seekToPosition() }
            else { self.seeking = false }
        }
    }

    // Keep the cursor immediate, with one decoder request in flight. On
    // completion jump straight to the user's newest target. Never play the
    // intermediate sound, or restart after Pause, a new preview or a rebind.
    private func seekToPosition() {
        let target = point
        let id = binding
        seeking = true
        #if PREVIEW_TEST
        submittedSeeks += 1
        if rejectNextSeek {
            rejectNextSeek = false
            seekFailed()
            return
        }
        #endif
        player.seek(to:CMTime(value:Int64(target),timescale:1000),toleranceBefore:.zero,toleranceAfter:.zero) { [weak self] finished in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.binding == id, self.seeking else { return }
                self.seeking = false
                guard self.available else { return }
                if self.point != target {
                    self.seekToPosition()
                } else if !finished {
                    self.seekFailed()
                } else if self.running {
                    if target == self.length { self.stopPlayback() }
                    else { self.player.play() }
                }
            }
        }
    }
    private func seekFailed() {
        seeking = false
        stopPlayback()
        let ms = player.currentTime().seconds * 1000
        guard ms.isFinite else {
            point = 0
            fail("The viewing copy lost its position. Reopen it before choosing a frame.")
            return
        }
        point = Int(min(Double(length),max(0,ms)).rounded())
        auditionIssue = "Couldn’t reach this frame. Try moving the playhead again."
    }
}

struct MovieCanvas: NSViewRepresentable {
    let source: AVPlayer
    final class Surface: NSView {
        override func makeBackingLayer() -> CALayer {
            let video = AVPlayerLayer()
            video.videoGravity = .resizeAspect
            video.backgroundColor = NSColor.black.cgColor
            return video
        }
    }
    func makeNSView(context: Context) -> Surface {
        let v = Surface()
        v.wantsLayer = true
        return v
    }
    func updateNSView(_ view: Surface,context: Context) {
        guard let layer = view.layer as? AVPlayerLayer else { return }
        if layer.player !== source { layer.player = source }
    }
    static func dismantleNSView(_ view: Surface,coordinator: ()) { (view.layer as? AVPlayerLayer)?.player = nil }
}
