// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import AppKit
import SwiftUI

// Half-open source ranges. A preview has its own short playback clock, but
// the timeline, stills and bookmarks always use the full recording clock.
struct AuditionPlan: Sendable {
    static let contextMS = 2_400
    let ranges: [Range<Int>]
    let joins: Set<Int>
    var duration: Int { ranges.reduce(0) { $0 + $1.count } }

    init?(length: Int, at: Int, resume: Int? = nil, origin: Int = 0) {
        let next = resume ?? at
        guard length > 0, ArchiveSession.times.contains(length),
              origin >= 0, at >= origin, next >= at, next <= length else { return nil }
        let start = max(origin,at-Self.contextMS), end = min(length,next+Self.contextMS)
        ranges = at == next ? [start..<end] : [start..<at,next..<end].filter { !$0.isEmpty }
        // A head cut has just one range. A held field can still refer to
        // excluded material even though this is the first requested range.
        joins = next > at ? [next] : []
        guard !ranges.isEmpty else { return nil }
    }

    init?(_ plan: AuditionPlan, keeping map: ReviewMap) {
        joins = map.joins.union(plan.joins)
        ranges = plan.ranges.flatMap { range in
            map.spans.map { $0.source.clamped(to:range) }.filter { !$0.isEmpty }
        }
        if ranges.isEmpty { return nil }
    }

    init?(chapterAt source: Int, on map: ReviewMap) {
        joins = map.joins
        let start = map.retainedPoint(source)
        guard let time = map.editedMS(at:start) else { return nil }
        let context = max(0,time-Self.contextMS)..<min(map.duration,time+Self.contextMS)
        ranges = map.spans.compactMap { span in
            let part = span.edited.clamped(to:context)
            guard !part.isEmpty else { return nil }
            let delta = span.source.lowerBound-span.edited.lowerBound
            return (part.lowerBound+delta)..<(part.upperBound+delta)
        }
    }

    func sourceMS(_ local: Int) -> Int {
        var remainder = max(0,local)
        for range in ranges {
            if remainder < range.count { return range.lowerBound + remainder }
            remainder -= range.count
        }
        return ranges[ranges.count-1].upperBound
    }
}

// Only the cursor, time readout and neighbouring actions need every clock
// tick. Publishing position through the whole player rebuilt the workstation,
// including the static filmstrip and notes, on each 100 ms observation.
@MainActor final class PlaybackPosition: ObservableObject {
    @Published fileprivate(set) var ms = 0
    // Share the actual display buffer. A sampled tile can be seconds away.
    @Published fileprivate(set) var frame: MasterSample?

    fileprivate func invalidateFrame() {
        if frame != nil { frame = nil }
    }
}

struct AtPlayhead<Content: View>: View {
    @ObservedObject var position: PlaybackPosition
    @ViewBuilder var content: (Int) -> Content
    var body: some View { content(position.ms) }
}

// Play the verified originals in Archive. A TV gets an on-demand stream
// of the same fields and PCM. Neither path opens a prior export.
@MainActor final class FamilyPlayer: ObservableObject {
    weak var live: Screen?
    private(set) var master: MasterPlayback?
    private(set) var folder: URL?
    @Published private(set) var link: UUID?
    @Published private(set) var length = 0
    @Published private(set) var edited: ReviewMap?
    var movieLength: Int { edited?.duration ?? length }
    private var end: Int { edited?.spans.last?.source.upperBound ?? length }
    var editPoint: Int { min(point,max(0,end-1)) }

    func movieTime(_ ms: Int) -> Int {
        guard let edited else { return ms }
        return edited.editedMS(at:ms) ?? (ms >= end ? edited.duration : 0)
    }

    // Only switch clocks on the Mac. The AirPlay stream uses the original
    // timeline and must never silently include material hidden here.
    func setEdited(_ map: ReviewMap?) {
        guard map != edited else { return }
        if let map {
            guard master?.origin.media == .elgatoPAL, length == map.sourceLength, !onTV,
                  live?.airPickerOpen != true else { return }
        }
        pause()
        if tv != nil { releaseTV() }
        master?.clearPicture()
        localSeek = false
        edited = map
        seek(point)
        if !available { showOriginal() }
    }

    func skip(_ delta: Int) {
        guard let edited else { seek(point+delta); return }
        let ms = max(0,min(edited.spans.last!.edited.upperBound-1,movieTime(point)+delta))
        if let source = edited.sourceMS(at:ms) { seek(source) }
    }
    let position = PlaybackPosition()
    private(set) var point: Int {
        get { position.ms }
        set { if position.ms != newValue { position.ms = newValue } }
    }
    @Published private(set) var running = false
    var auditioning: Bool { audition != nil }
    var previewAnchor: Int? { audition?.anchor }
    @Published private(set) var auditionIssue: String?
    @Published private(set) var message: String?
    @Published private(set) var available = false
    @Published var muted = false {
        didSet { master?.muted = muted; tv?.player.isMuted = muted }
    }
    @Published var audio = ReviewOptions.Audio.mono {
        didSet {
            if audio != oldValue && running && !auditioning && !onTV {
                pause()
                play()
            }
        }
    }
    @Published var wide = false
    @Published var tvNetwork = ""
    @Published private(set) var tv: ArchiveTV?
    @Published private(set) var tvReady = false
    @Published private(set) var tvIssue: String?
    @Published private(set) var waitingForTVPlay = false
    @Published private var tvPlayback: AirPlaybackProgress?
    @Published private var audition: (anchor:Int,plan:AuditionPlan)?
    private var localSeek = false
    private var seekID = 0
    private var suspended = false
    private var tvTimeout: Task<Void,Never>?
    private var generation = UUID()
    var checkingTV: Bool { tv != nil && !tvReady }
    var onTV: Bool { tvPlayback != nil }
    var muteAction: String { (muted ? "Unmute" : "Mute") + (onTV ? " TV playback" : " Mac playback") }
    var tvMessage: String? {
        guard let tvPlayback else { return nil }
        if waitingForTVPlay { return "Press Play to watch on your TV" }
        if !running { return AirPlaybackProgress.Status.paused.title }
        return tvPlayback.status.title ?? AirPlaybackProgress.Status.connecting.title
    }
    #if PREVIEW_TEST
    private(set) var submittedSeeks = 0
    var pendingSeek: Bool { localSeek || tv?.pending == true }
    #endif

    func load(clip: UUID?, folder: URL?, duration: Int, session: ArchiveSession?) {
        clear()
        link = clip
        length = max(0,duration)
        guard let folder, folder.isFileURL, let session, session.finished, session.id == clip,
              length > 0, length == session.lengthMS else { return }
        self.folder = folder
        master = MasterPlayback(.archive(folder,session))
        master?.muted = muted
        suspended = live?.hasCapture == true
        showOriginal()
    }

    func clear() {
        position.invalidateFrame()
        releaseTV()
        master?.stop()
        master = nil
        localSeek = false
        suspended = false
        audition = nil
        auditionIssue = nil
        tvIssue = nil
        stopPlayback()
        folder = nil
        link = nil
        length = 0
        edited = nil
        point = 0
        available = false
        message = nil
    }

    // During capture the Viewfinder owns Live and Replay. Cancel Archive
    // seeks and close its listener, including when a TV is paused.
    func captureChanged(_ active: Bool) {
        guard active != suspended, let master else { return }
        suspended = active
        if active {
            pause()
            position.invalidateFrame()
            releaseTV()
            master.stop()
            localSeek = false
        } else if message == nil {
            showOriginal()
        }
    }

    func preview(cut: ReviewedCut, skip: Bool) {
        guard available, ArchiveSession.times.contains(length),
              (try? ReviewedCut.retainedMS([cut],duration:length)) != nil,
              let plan = AuditionPlan(length:length,at:cut.startMS,resume:skip ? cut.endMS : nil) else { return }
        let anchor = audition?.anchor ?? point
        if let edited, skip {
            if let filtered = AuditionPlan(plan,keeping:edited) { preview(filtered,anchor:anchor) }
        } else {
            if !skip { setEdited(nil) }
            preview(plan,anchor:anchor)
        }
    }

    func toggleChapterPreview(atMS: Int) {
        if previewAnchor == atMS { pause() }
        else { previewChapter(atMS:atMS) }
    }

    func previewChapter(atMS: Int, compareFrom: Int? = nil) {
        // The first surviving part of a recovered recording may start after zero.
        guard available, case .archive(_,let session) = master?.origin,
              let plan = AuditionPlan(length:length,at:compareFrom ?? atMS,resume:atMS,
                                      origin:session.segments.first?.startMS ?? 0) else { return }
        if let edited {
            let kept = compareFrom == nil ? AuditionPlan(chapterAt:atMS,on:edited) : AuditionPlan(plan,keeping:edited)
            if let kept { preview(kept,anchor:atMS) }
        } else { preview(plan,anchor:atMS) }
    }

    private func preview(_ plan: AuditionPlan, anchor: Int) {
        guard !suspended, live?.hasCapture != true else { return }
        master?.stop()
        localSeek = false
        audition = (anchor,plan)
        point = plan.sourceMS(0)
        beginPlayback()
    }

    func play() {
        guard available, !running, !auditioning, !suspended, live?.hasCapture != true else { return }
        if point >= end { seek(0) }
        beginPlayback()
    }

    private func beginPlayback() {
        position.invalidateFrame()
        auditionIssue = nil
        if live?.watchingReplay == true { live?.replay.leave(stopTV:true) }
        live?.air.stop(restoreSound:false)
        if live?.reviewAudio != true { live?.setReviewAudio(true) }
        running = true
        if onTV {
            if tv?.streaming == true && !auditioning { tv?.play() }
            else { stream() }
        } else if !localSeek {
            playOriginal()
        }
    }

    func toggle() { if running || auditioning { pause() } else { play() } }

    @discardableResult
    func stepFrame(_ offset: Int) -> Bool {
        guard available, !suspended, live?.hasCapture != true else { return false }
        pause()
        if let edited {
            let time = MasterPlayback.frameStep(from:movieTime(point),by:offset,through:edited.duration-1)
            if let source = edited.sourceMS(at:time) { seek(source) }
            return true
        }
        let start = point
        master?.step(from:start,by:offset,through:length-1) { [weak self,weak master] result in
            guard let self, let master, self.master === master, self.point == start, !self.running, !self.suspended else { return }
            do { self.seek(try result.get()) }
            catch { self.originalFailed(error) }
        }
        return true
    }

    func pause() {
        guard running || auditioning else { return }
        if !auditioning { point = playbackTime }
        stopPlayback()
        if let audition { restore(audition.anchor) }
        else if !onTV && !localSeek && !suspended { position.frame = master?.current }
    }

    private func stopPlayback() {
        if onTV { tv?.pause() }
        if !localSeek { master?.stop() }
        if running { running = false }
        if live?.reviewAudio == true && live?.watchingReplay != true { live?.setReviewAudio(false) }
    }

    private func restore(_ target: Int) {
        audition = nil
        point = edited?.retainedPoint(target) ?? min(length,max(0,target))
        guard !suspended else { return }
        if onTV { stream() }
        else { showOriginal() }
    }

    private func ended() {
        guard running else { return }
        if auditioning { pause() }
        else {
            stopPlayback()
            point = end
            if !onTV { position.frame = master?.current }
        }
    }

    private func playOriginal() {
        guard let master, point < end else { ended(); return }
        let ranges = audition?.plan.ranges ?? edited?.playback(from:point) ?? [point..<length]
        let joins = audition?.plan.joins ?? edited?.joins ?? []
        master.play(ranges,audio:audio,joins:joins) { [weak self] event in
            guard let self, self.running, !self.onTV else { return }
            switch event {
            case .ready: break
            case .position(let ms): self.point = min(self.length,ms)
            case .ended: self.ended()
            case .failed(let issue): self.originalFailed(issue)
            }
        }
    }

    private func originalFailed(_ issue: Error) {
        position.invalidateFrame()
        localSeek = false
        if auditioning {
            pause()
            auditionIssue = issue.localizedDescription
        } else {
            stopPlayback()
            releaseTV()
            available = false
            message = issue.localizedDescription
        }
    }

    private var playbackTime: Int {
        if onTV {
            guard let ms = tv?.timeMS else { return point }
            if let plan = audition?.plan { return plan.sourceMS(min(ms,plan.duration-1)) }
            return min(length,ms)
        }
        return localSeek ? point : master?.playingPosition ?? point
    }

    func still() -> (StillSource,Int)? {
        guard available, !suspended, length > 0, let master else { return nil }
        let time = min(end-1,playbackTime)
        let ms = master.origin.media.clock == .sessionPTS ? time : time/20*20
        return (master.still(at:ms,wide:wide,joins:edited?.joins ?? []),ms)
    }

    func seek(_ ms: Int) {
        position.invalidateFrame()
        if auditioning {
            stopPlayback()
            restore(ms)
            return
        }
        point = edited?.retainedPoint(ms) ?? min(length,max(0,ms))
        guard available, !suspended else { return }
        if onTV {
            if running && point == length { stopPlayback() }
            tv?.seek(point)
        } else if !localSeek { showOriginal() }
    }

    // Keep at most one decoder request in flight. Paint a completed frame
    // during a drag, then jump straight to the latest requested position.
    private func showOriginal() {
        guard let master, !suspended, !localSeek else { return }
        master.stop()
        localSeek = true
        seekID &+= 1
        let request = seekID
        if auditionIssue != nil { auditionIssue = nil }
        DispatchQueue.main.async { [weak self,weak master] in
            guard let self, let master, self.master === master, self.seekID == request, self.localSeek, !self.onTV else { return }
            let target = self.point
            #if PREVIEW_TEST
            self.submittedSeeks += 1
            #endif
            master.show(min(self.end-1,target),joins:self.edited?.joins ?? []) { [weak self,weak master] event in
                guard let self, let master, self.master === master, !self.onTV, !self.suspended else { return }
                self.localSeek = false
                if self.point != target { self.showOriginal(); return }
                if case .failed(let issue) = event { self.originalFailed(issue); return }
                if !self.available { self.available = true }
                if self.running { self.playOriginal() }
                else { self.position.frame = master.current }
            }
        }
    }

    func chooseTV() -> AVPlayer? {
        guard edited == nil else { return nil }
        if let reason = master?.origin.media.playbackLimit { tvIssue = reason; return nil }
        if let tv { return tv.player }
        guard let address = AirAddress.preferred(tvNetwork) else { return nil }
        prepareTV(on:address)
        return tv?.player
    }

    func prepareTV(on address: AirAddress) {
        guard edited == nil, available, !suspended, !auditioning, live?.hasCapture != true, tv == nil else { return }
        if let reason = master?.origin.media.playbackLimit { tvIssue = reason; return }
        guard live?.airPreparing != true else {
            tvIssue = "Stop live AirPlay in the Viewfinder first."
            return
        }
        tvIssue = nil
        let id = generation
        let receiver = ArchiveTV(address:address,muted:muted) { [weak self] event in
            guard let self, self.generation == id else { return }
            switch event {
            case .ready: self.tvReady = true
            case .route(let active): self.externalPlaybackChanged(active)
            case .status(let status):
                guard self.running, var progress = self.tvPlayback else { return }
                progress.observe(status,buffering:false)
                if self.tvPlayback != progress { self.tvPlayback = progress }
            case .position(let ms): self.point = min(self.length,self.audition?.plan.sourceMS(ms) ?? ms)
            case .ended: self.ended()
            case .failed(let message):
                self.stopTV()
                self.tvIssue = message
            }
        }
        tv = receiver
        receiver.prepare()
    }

    func pickerChanged(_ open: Bool) {
        live?.airPickerOpen = open
        tvTimeout?.cancel()
        guard !open, tv != nil, !onTV else { return }
        let id = generation
        tvTimeout = Task { [weak self] in
            try? await Task.sleep(for:.seconds(90))
            guard !Task.isCancelled, let self, self.generation == id, !self.onTV else { return }
            self.releaseTV()
        }
    }

    // Connecting while paused shows only the silent logo until Play. An
    // already playing tape continues on the TV at the same source position.
    func externalPlaybackChanged(_ active: Bool) {
        if !active {
            if onTV { stopTV() }
            return
        }
        guard let tv, !onTV, available, !suspended, !auditioning, live?.hasCapture != true else { return }
        tvTimeout?.cancel()
        if running { point = playbackTime }
        position.invalidateFrame()
        master?.stop()
        localSeek = false
        tvPlayback = AirPlaybackProgress()
        if running { stream() }
        else {
            waitingForTVPlay = true
            tv.showTitle()
        }
    }

    private func stream() {
        guard let master, let tv, !suspended else { return }
        waitingForTVPlay = false
        let ranges = audition?.plan.ranges ?? [0..<length]
        let start = auditioning ? 0 : point
        let source = ArchiveStream(origin:master.origin,ranges:ranges,start:start,audio:audio,wide:wide,
                                   joins:audition?.plan.joins ?? [])
        tv.load(source,at:start,play:running)
    }

    private func releaseTV() {
        generation = UUID()
        tvTimeout?.cancel()
        tvTimeout = nil
        tv?.stop()
        tv = nil
        tvPlayback = nil
        waitingForTVPlay = false
        tvReady = false
    }

    func stopTV() {
        guard tv != nil else { return }
        let active = onTV
        if active {
            point = audition?.anchor ?? playbackTime
            if auditioning {
                stopPlayback()
                audition = nil
            }
        }
        releaseTV()
        if active { showOriginal() }
    }
}
