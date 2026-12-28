// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Synchronization

// One scan per recording. The encoder reports verified parts in order.
// Only the worker touches ChapterScan. The writer never waits for a slot,
// decoding, or Vision, and keeps its quick samples as a fallback.
final class LiveChapterScan: @unchecked Sendable {
    struct Progress: Equatable, Sendable {
        enum Phase: Sendable { case scanning, deferred, limited, complete }
        var phase: Phase = .scanning
        var throughMS = 0
        var featurePrints = 0
        var chapters = 0
        var possible = 0
    }

    private let worker: DispatchQueue
    private let slots = DispatchSemaphore(value:4)
    private let cancelled = Atomic<Bool>(false)
    private let draining = Atomic<Bool>(false)
    private let latest = Mutex(Progress())
    private var review: ChapterScan?
    private var completion: (@Sendable ([TapeChapter]?) -> Void)?

    // Tests can supply a suspended serial queue to simulate stalled work.
    init(worker: DispatchQueue = DispatchQueue(label:"vhs.chapters.verified",qos:.utility)) {
        self.worker = worker
    }

    func progress(_ priority: RecordingPriority) -> Progress {
        var value = latest.withLock { $0 }
        if cancelled.load(ordering:.relaxed) { value.phase = .limited }
        else if !priority.available && !draining.load(ordering:.relaxed) { value.phase = .deferred }
        return value
    }

    func cancel() {
        if !cancelled.exchange(true,ordering:.relaxed) {
            worker.async { [self] in review = nil }
        }
    }

    // Only switch to the normal Find Scenes decoder once the recorder has
    // stopped accepting input. The final part can be very noisy.
    func endInput() {
        draining.store(true,ordering:.relaxed)
    }

    // Check between hash blocks and decoder reads. Backpressure on the
    // output pipe also stops the helper from decoding the rest of the part.
    private func check(_ priority: RecordingPriority) throws {
        while !cancelled.load(ordering:.relaxed) {
            if priority.available || draining.load(ordering:.relaxed) { return }
            Thread.sleep(forTimeInterval:0.05)
        }
        throw CancellationError()
    }

    func offer(_ part: SegmentInfo, afterPause: Bool, folder: URL, tools: MediaTools,
               priority: RecordingPriority) {
        guard !cancelled.load(ordering:.relaxed) else { return }
        // At most a minute of normal part descriptors. Never use a partial
        // scan as if it covered the tape, or queue the original pictures.
        guard part.verified, slots.wait(timeout:.now()) == .success else { cancel(); return }
        worker.async { [self] in
            defer { slots.signal() }
            do {
                try check(priority)
                let scan = review ?? ChapterScan(media:part.media)
                review = scan
                try autoreleasepool {
                    try TapeScanner.inspect(tools,folder:folder,part:part,review:scan,afterPause:afterPause,
                                            recording:!draining.load(ordering:.relaxed),check:{ try self.check(priority) })
                }
                guard scan.sampleCount <= TapeScanner.maxSamples else { cancel(); return }
                latest.withLock {
                    $0.throughMS = part.endMS
                    $0.featurePrints = scan.featurePrints
                }
            } catch { cancel() }
        }
    }

    // Only the writer queue installs and consumes the completion. A slow
    // system request can return after the deadline without touching a project.
    func finish(readings: [TapeSample], on writer: DispatchQueue,
                completion: @escaping @Sendable ([TapeChapter]?) -> Void) {
        guard !cancelled.load(ordering:.relaxed) else { completion(nil); return }
        self.completion = completion
        writer.asyncAfter(deadline:.now()+3) { [weak self] in self?.deliver(nil) }
        worker.async { [self] in
            let chapters = try? review?.results(readings:readings) {
                if self.cancelled.load(ordering:.relaxed) { throw CancellationError() }
            }
            if let review { latest.withLock { $0.featurePrints = review.featurePrints } }
            review = nil
            writer.async { [self] in deliver(chapters) }
        }
    }

    private func deliver(_ chapters: [TapeChapter]?) {
        guard let completion else { return }
        self.completion = nil
        if chapters == nil { cancel() }
        completion(chapters)
    }
}
