// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import SwiftUI

// At most half a second of decoded fields may be waiting for presentation.
// Cancellation wakes the producer even when playback stopped on a full queue.
private final class PlaybackRequest: @unchecked Sendable {
    private let lock = NSCondition()
    private var cancelled = false
    private var waiting = 0

    func cancel() {
        lock.withLock {
            cancelled = true
            lock.signal()
        }
    }
    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
    func reserve() throws {
        try lock.withLock {
            while waiting >= 25 && !cancelled { lock.wait() }
            if cancelled { throw CancellationError() }
            waiting += 1
        }
    }
    func consumed() {
        lock.withLock {
            waiting -= 1
            lock.signal()
        }
    }
}

// All file access, decoding and buffer preparation run on this one queue.
// A drag never creates concurrent readers for the same recording.
private final class MasterFeed: @unchecked Sendable {
    enum Output { case sample(MasterSample), end(Int) }
    let queue: DispatchQueue
    let origin: MasterSource
    private var reader: MasterReader?
    private var samples: MasterSamples?

    init(_ origin: MasterSource) {
        self.origin = origin
        queue = DispatchQueue(label:"TapeShelf.master.decode",qos:origin.replay == nil ? .userInitiated : .utility)
    }

    func step(from point: Int, by offset: Int, send: @escaping @MainActor @Sendable (Result<Int,Error>) -> Void) {
        queue.async { [self] in
            let result = Result {
                let source = try reader ?? origin.open(check:{})
                reader = source
                return try source.step(from:point,by:offset,check:{})
            }
            DispatchQueue.main.async { send(result) }
        }
    }

    func decode(_ ranges: [Range<Int>], audio: ReviewOptions.Audio?, joins: Set<Int>, request: PlaybackRequest,
                send: @escaping @MainActor @Sendable (Result<Output,Error>) -> Void) {
        queue.async { [self] in
            do {
                let replay = origin.replay
                func check() throws {
                    try request.check()
                    try replay?.check()
                }
                try check()
                let source = try reader ?? origin.open(check:check)
                let output = try samples ?? MasterSamples(media:source.media)
                reader = source
                samples = output
                func emit(_ field: MasterField) throws {
                    try request.reserve()
                    try check()
                    let sample = try output.make(field,audio:audio)
                    DispatchQueue.main.async { send(.success(.sample(sample))) }
                }
                if let replay, audio != nil, let first = ranges.first {
                    let end = try source.follow(replay,from:first.lowerBound,check:check,emit:emit)
                    DispatchQueue.main.async { send(.success(.end(end))) }
                } else {
                    try source.fields(ranges,sound:audio != nil,joins:joins,check:check,emit:emit)
                }
            } catch is CancellationError {
                return
            } catch {
                DispatchQueue.main.async { send(.failure(error)) }
            }
        }
    }
}

@MainActor final class MasterPlayback {
    static func frameStep(from point: Int, by offset: Int, through lastMS: Int) -> Int {
        let last = lastMS/40
        let current = min(point/40,last)
        return min(last,max(0,current+offset))*40
    }

    func step(from point: Int, by offset: Int, through last: Int,
              send: @escaping @MainActor @Sendable (Result<Int,Error>) -> Void) {
        if origin.media.clock == .sessionPTS { feed.step(from:point,by:offset,send:send) }
        else { send(.success(Self.frameStep(from:point,by:offset,through:last))) }
    }

    enum Event {
        case ready
        case position(Int)
        case ended
        case failed(Error)
    }
    private let feed: MasterFeed
    var origin: MasterSource { feed.origin }
    let layer = AVSampleBufferDisplayLayer()
    private var video: AVSampleBufferVideoRenderer { layer.sampleBufferRenderer }
    private let clock = AVSampleBufferRenderSynchronizer()
    private let audio = AVSampleBufferAudioRenderer()
    private var request: PlaybackRequest?
    private var observer: Any?
    private var pending = [MasterSample]()
    private var scheduled = 0
    private var duration = 0
    private var bufferingAt: Int?
    private var lastUpdate = -100
    private var notify: ((Event) -> Void)?
    private(set) var current: MasterSample?
    var muted: Bool {
        get { audio.isMuted }
        set { audio.isMuted = newValue }
    }

    init(_ source: MasterSource) {
        feed = MasterFeed(source)
        layer.videoGravity = .resize
        layer.preventsDisplaySleepDuringVideoPlayback = true
        clock.delaysRateChangeUntilHasSufficientMediaData = false
        clock.addRenderer(video)
        clock.addRenderer(audio)
    }

    deinit {
        request?.cancel()
        if let observer { clock.removeTimeObserver(observer) }
    }

    var playingPosition: Int? {
        guard observer != nil, let sample = playingSample else { return nil }
        return sample.sourceMS + max(0,min(sample.endMS,elapsedMS)-sample.timeMS)
    }

    var playingSample: MasterSample? {
        let now = elapsedMS
        return pending.prefix(scheduled).last(where:{ $0.timeMS <= now }) ?? current
    }

    // A still normally retains just the displayed field. A seek in flight
    // or a TV clock may name another field. Resolve it only on Save Still.
    func still(at ms: Int,wide: Bool,joins: Set<Int> = []) -> StillSource {
        if let field = playingSample, field.stamp == ms {
            return .recording { try field.image(wide:wide) }
        }
        return .recording { [origin] in
            let reader = try origin.open(check:Task.checkCancellation)
            let output = try MasterSamples(media:reader.media)
            let range = ms..<(ms+1)
            var found: MasterSample?
            try reader.fields([range],sound:false,joins:joins,check:Task.checkCancellation) { field in
                found = try output.make(field,audio:nil)
            }
            guard let found else { throw ArchiveError("Couldn’t locate this picture.") }
            return try found.image(wide:wide)
        }
    }

    func clearPicture() {
        stop()
        current = nil
        video.flush(removingDisplayedImage:true,completionHandler:nil)
    }

    func show(_ ms: Int, joins: Set<Int> = [], update: @escaping (Event) -> Void) {
        start([ms..<(ms+1)],audio:nil,joins:joins,update:update)
    }

    func play(_ ranges: [Range<Int>], audio: ReviewOptions.Audio, joins: Set<Int> = [], update: @escaping (Event) -> Void) {
        start(ranges,audio:audio,joins:joins,update:update)
    }

    private func start(_ ranges: [Range<Int>], audio: ReviewOptions.Audio?, joins: Set<Int>, update: @escaping (Event) -> Void) {
        stop()
        let ticket = PlaybackRequest()
        request = ticket
        notify = update
        bufferingAt = audio == nil ? nil : 0
        duration = audio != nil && origin.replay != nil ? Int.max : ranges.reduce(0) { $0 + $1.count }
        feed.decode(ranges,audio:audio,joins:joins,request:ticket) { [weak self] result in
            guard let self, self.request === ticket else { return }
            switch result {
            case .failure(let issue):
                self.finish(.failed(issue))
            case .success(.end(let duration)):
                self.duration = duration
                if duration == 0 { self.finish(.ended) }
                else { self.resumeIfReady(ticket) }
            case .success(.sample(let sample)):
                if audio == nil {
                    sample.picture.sampleAttachments[0][.displayImmediately] = true
                    self.video.enqueue(sample.picture)
                    self.current = sample
                    self.finish(.ready)
                } else {
                    self.pending.append(sample)
                    self.resumeIfReady(ticket)
                }
            }
        }
    }

    private func resumeIfReady(_ ticket: PlaybackRequest) {
        guard let start = bufferingAt, let end = pending.last?.endMS,
              end-start >= 120 || end == duration else { return }
        bufferingAt = nil
        if observer == nil { begin() }
        else {
            pump()
            if request === ticket { clock.setRate(1,time:Self.time(start)) }
        }
    }

    private func begin() {
        let ticket = request
        let format = origin.media
        let interval = CMTime(value:Int64(format.frameRateDenominator),timescale:Int32(2*format.frameRate))
        observer = clock.addPeriodicTimeObserver(forInterval:interval,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self, self.request === ticket { self.pump() }
            }
        }
        pump()
        guard request === ticket else { return }
        clock.setRate(1,time:.zero)
        notify?(.ready)
    }

    // Only the timeline needs 10 Hz updates. AVFoundation presents the actual
    // fields from the same clock that drives the PCM renderer.
    private func pump() {
        if video.status == .failed || audio.status == .failed {
            finish(.failed(video.error ?? audio.error ?? ArchiveError("Couldn’t play the recording.")))
            return
        }
        // A slow drive can take longer than the read-ahead window to check
        // the next part. Freeze both clocks before running past the last field.
        guard bufferingAt == nil else { return }
        var elapsed = elapsedMS
        if let end = pending.last?.endMS, end < duration, elapsed + SourceTime.ms(origin.media.frameTicks) >= end {
            elapsed = min(elapsed,end-1)
            bufferingAt = elapsed
            clock.setRate(0,time:Self.time(elapsed))
        }
        // A busy main thread can miss a field before it reaches the renderer.
        // Release those slots too, or the full queue can block the decoder
        // while the paused clock waits for more fields.
        while let first = pending.first, first.endMS <= elapsed {
            if scheduled > 0 {
                current = first
                scheduled -= 1
            }
            pending.removeFirst()
            request?.consumed()
        }
        if elapsed >= duration {
            finish(.ended)
            return
        }
        while scheduled < pending.count, video.isReadyForMoreMediaData, audio.isReadyForMoreMediaData {
            let item = pending[scheduled]
            video.enqueue(item.picture)
            if let sound = item.sound { audio.enqueue(sound) }
            scheduled += 1
        }
        if scheduled > 0, let item = pending.first, item.timeMS <= elapsed {
            current = item
            if elapsed-lastUpdate >= 100 {
                lastUpdate = elapsed
                notify?(.position(item.sourceMS+elapsed-item.timeMS))
            }
        }
    }

    private static func time(_ ms: Int) -> CMTime { CMTime(value:Int64(ms),timescale:1000) }

    private var elapsedMS: Int {
        if let bufferingAt { return bufferingAt }
        guard clock.rate != 0 else { return 0 }
        let time = clock.currentTime().seconds
        guard time.isFinite else { return 0 }
        return max(0,Int(time*1000))
    }

    private func finish(_ event: Event) {
        let send = notify
        if case .ready = event {
            request = nil
            notify = nil
        } else {
            stop()
        }
        send?(event)
    }

    func stop() {
        guard let request else { return }
        self.request = nil
        request.cancel()
        notify = nil
        if let observer {
            clock.removeTimeObserver(observer)
            self.observer = nil
        }
        if let sample = playingSample { current = sample }
        clock.setRate(0,time:.zero)
        video.flush(removingDisplayedImage:false,completionHandler:nil)
        audio.flush()
        scheduled = 0
        bufferingAt = nil
        pending.removeAll(keepingCapacity:true)
        lastUpdate = -100
    }
}

struct MasterCanvas: NSViewRepresentable {
    let output: AVSampleBufferDisplayLayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.layer !== output { view.layer = output }
    }
}
