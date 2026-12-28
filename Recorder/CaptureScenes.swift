// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// The writer offers a picture only after writing it. Keep the complete
// packet nearest the middle of each source second, even across part files.
// The writer owns pending. Only the utility queue touches the detector.
final class CaptureScenes: @unchecked Sendable {
    private let queue = DispatchQueue(label:"vhs.chapters",qos:.utility)
    private let slots = DispatchSemaphore(value:2)
    private var pending: TimestampedBlock?
    private var detector = TapeScenes.Detector()

    func observe(_ block: TimestampedBlock, available: Bool) {
        if let prior = pending, block.ms/1000 != prior.ms/1000 {
            pending = nil
            if available { submit(prior) }
        }
        guard available, block.source.video, block.source.intact,
              block.source.payload.count == PALTransport.videoSize else { return }
        if let prior = pending, abs(prior.ms%1000-500) <= abs(block.ms%1000-500) { return }
        pending = block
    }

    private func submit(_ block: TimestampedBlock) {
        // Never queue a tape's worth of frames or wait on the write path.
        // A missing second breaks the detector's comparison window.
        guard slots.wait(timeout:.now()) == .success else { return }
        queue.async { [self] in
            defer { slots.signal() }
            detector.observe(Self.sample(block))
        }
    }

    func pause() {
        pending = nil
        queue.async { [self] in detector.reset() }
    }

    func chapters(activity: TapeActivity) -> [TapeChapter] {
        // Called only at Stop, after the last part has passed verification.
        // Leave room for Chapter 1 at the start of a reviewed MP4.
        if let pending { submit(pending) }
        pending = nil
        return queue.sync { detector.results(activity:activity,limit:ApprovedChapter.maximumCount-1) }
    }

    // One 15 × 16 area average per pixel. Each UYVY pair shares chroma.
    // Convert the small image from studio-range BT.601 to RGB for the same
    // colour and layout comparisons used by Find Scenes.
    private static func sample(_ block: TimestampedBlock) -> SceneFrame {
        let rgb = block.source.payload.withUnsafeBytes { raw -> [UInt8] in
            let bytes = raw.bindMemory(to:UInt8.self)
            var pixels = [UInt8]()
            pixels.reserveCapacity(48*36*3)
            for top in stride(from:0,to:576,by:16) {
                for left in stride(from:0,to:720,by:15) {
                    var y = 0, u = 0, v = 0
                    for row in top..<top+16 {
                        var i = (row*720+left)*2
                        for _ in 0..<15 {
                            let pair = i & ~3
                            y += Int(bytes[i+1])
                            u += Int(bytes[pair])
                            v += Int(bytes[pair+2])
                            i += 2
                        }
                    }
                    let light = 298*(y-16*240)+128*240
                    let blue = u-128*240, red = v-128*240
                    pixels.append(UInt8(clamping:(light+409*red)/(256*240)))
                    pixels.append(UInt8(clamping:(light-100*blue-208*red)/(256*240)))
                    pixels.append(UInt8(clamping:(light+516*blue)/(256*240)))
                }
            }
            return pixels
        }
        return SceneFrame(atMS:block.ms,rgb:rgb)
    }
}
