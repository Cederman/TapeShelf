// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// These are file layouts the reader understands. A layout alone never
// grants a device permission to record. Version 1 archives imply elgatoPAL.
struct RecordingFormat: Codable, Equatable, Sendable {
    enum Fields: String, Codable { case topFirstAssumed, bottomFirst }
    enum Clock: String, Codable { case arrivalEnd, sessionPTS }

    let width, height: Int
    let frameRate, frameRateDenominator: Int
    let fields: Fields
    let aspectX, aspectY: Int
    let matrix: String
    let primaries, transfer: String?
    let clock: Clock
    let packing: String
    let range: String
    let sampleRate: Int
    let audio: String
    let channels: [String]

    static let elgatoPAL = Self(width:720,height:576,frameRate:25,frameRateDenominator:1,
        fields:.topFirstAssumed,aspectX:16,aspectY:15,matrix:"bt470bg",
        primaries:nil,transfer:nil,clock:.arrivalEnd,
        packing:"UYVY",range:"tv",sampleRate:48000,audio:"pcm_s16le",channels:["left","right"])
    static let interlaced480 = Self(width:720,height:480,frameRate:30000,frameRateDenominator:1001,
        fields:.bottomFirst,aspectX:8,aspectY:9,matrix:"smpte170m",
        primaries:"smpte170m",transfer:"bt709",clock:.sessionPTS,
        packing:"UYVY",range:"tv",sampleRate:48000,audio:"pcm_s16le",channels:["left","right"])

    var videoSize: Int { width*height*2 }
    var audioStride: Int { channels.count*2 }
    var fps: String { "\(frameRate)/\(frameRateDenominator)" }
    var aspect: String { "\(aspectX):\(aspectY)" }
    var fieldDescription: String { fields == .bottomFirst ? "bottom field first" : "top field first assumed" }
    var parity: String { fields == .bottomFirst ? "bff" : "tff" }
    var order: String { fields == .bottomFirst ? "bb" : "tt" }
    var frameTicks: Int64 { SourceTime.scale*Int64(frameRateDenominator)/Int64(frameRate) }
    var sampleTicks: Int64 { SourceTime.scale/Int64(sampleRate) }

    var playbackLimit: String? {
        self == .elgatoPAL ? nil : "MP4 and AirPlay require PAL. Choose Export MKV in Chapters to keep this recording’s frame rate."
    }

    var planningRate: Int64 {
        // Keep PAL's existing 23.1 MB/s reserve. Allow ten percent over
        // raw picture and sound, rounded up to the next 100 kB/s.
        let rate = (Int64(videoSize*frameRate)+Int64(frameRateDenominator)-1)/Int64(frameRateDenominator)
        return ((rate + Int64(sampleRate*audioStride))*11 + 999_999)/1_000_000*100_000
    }

    var header: Data {
        self == .elgatoPAL ? PALTransport.header : PALTransport.interlaced480Header
    }
}

// Source stamps are start times in the capture session's clock. Three
// billion ticks per second represent nanoseconds, 48 kHz and 30000/1001
// exactly. Keep the original value and scale even for other clock rates.
struct SourceTime: Equatable, Sendable {
    static let scale: Int64 = 3_000_000_000
    static let perMS: Int64 = scale/1000
    static func ms(_ ticks: Int64) -> Int { Int((ticks+perMS/2)/perMS) }

    let value: Int64
    let timescale: Int32
    let epoch: Int64
    let ticks: Int64

    init?(_ value: Int64, _ timescale: Int32, epoch: Int64 = 0) {
        guard timescale > 0 else { return nil }
        let divisor = Int64(timescale)
        let whole = value/divisor
        // Bound both the multiplication and differences between stamps.
        guard (-1_000_000_000...1_000_000_000).contains(whole) else { return nil }
        let part = (value%divisor)*Self.scale
        ticks = whole*Self.scale + (part + (part < 0 ? -divisor/2 : divisor/2))/divisor
        self.value = value
        self.timescale = timescale
        self.epoch = epoch
    }
}

struct SourceTiming: Equatable, Sendable {
    let pts: SourceTime
    let duration: SourceTime
    func valid(_ format: RecordingFormat, video: Bool, length: Int) -> Bool {
        guard format == .interlaced480, duration.epoch == 0 else { return false }
        if video { return length == format.videoSize && duration.ticks == format.frameTicks }
        // Keep packet starts distinguishable on the Matroska millisecond
        // clock. The supported audio layout is packed stereo S16LE.
        return (format.sampleRate/1000...format.sampleRate).contains(length/format.audioStride) &&
            length%format.audioStride == 0 && duration.ticks == Int64(length/format.audioStride)*format.sampleTicks
    }
}

// Only the running recorder knows the endpoints. Neither the archive nor
// the capture log carries the user's local device identifiers.
struct RecordingSource: Equatable, Sendable {
    let videoID: String
    let audioID: String
    let format: RecordingFormat
}

// Check timestamps while holding the same lock as writer admission. The
// reorder window can hold 101 one-millisecond audio packets and four
// pictures. Anything earlier could already have reached the file.
struct PresentationAdmission {
    static let window = 100 * SourceTime.perMS
    private var epoch: Int64?
    private var earliest: Int64?
    private var latest: Int64?
    private var videoEnd: Int64?
    private var audioEnd: Int64?
    private var minimum: Int64?
    private var base: Int64 = 0

    mutating func resume(join: Bool, end: Int64) {
        if join {
            self = Self()
            base = end
        } else {
            // A new connection can continue the same clock. A reset would
            // erase the missing interval, so refuse it on the first packet.
            minimum = max(videoEnd ?? .min,audioEnd ?? .min)
        }
    }

    mutating func accept(_ timing: SourceTiming, video: Bool) -> Bool {
        let start = timing.pts.ticks
        let first = min(earliest ?? start,start)
        let end = start + timing.duration.ticks
        guard epoch == nil || timing.pts.epoch == epoch,
              start >= (minimum ?? start), start >= ((video ? videoEnd : audioEnd) ?? start),
              (latest ?? start) - start <= Self.window,
              base + end - first <= Int64(ArchiveSession.times.upperBound) * SourceTime.perMS else { return false }
        epoch = timing.pts.epoch
        earliest = first
        latest = max(latest ?? start,start)
        if video { videoEnd = end } else { audioEnd = end }
        return true
    }
}

// An open part has no sidecar yet. Use the same rule to reconstruct its
// gap notices from surviving rows during recovery.
struct SourceGaps {
    private var videoEnd: Int64?
    private var audioEnd: Int64?

    mutating func observe(video: Bool, start: Int64, end: Int64) -> ArchiveEvent? {
        let prior = video ? videoEnd : audioEnd
        if video { videoEnd = end } else { audioEnd = end }
        guard let prior, start - prior > SourceTime.perMS else { return nil }
        return ArchiveEvent(atMS:SourceTime.ms(prior),throughMS:SourceTime.ms(start),
                            track:video ? "Video" : "Audio",reason:"Gap in capture session timestamps")
    }
}

// Order the two tracks by presentation time. An intentional pause joins
// the next stamp to the precise end of the last packet.
struct PresentationTimeline {
    private var pending = [(packet: IncomingBlock,timing: SourceTiming)]()
    private var origin: Int64?
    private var gaps = SourceGaps()
    private(set) var endTicks: Int64 = 0
    var latestMS: Int { SourceTime.ms(endTicks) }

    mutating func resume(join: Bool) {
        precondition(pending.isEmpty)
        if join { origin = nil }
        gaps = SourceGaps()
    }

    mutating func append(_ packet: IncomingBlock, timing: SourceTiming) {
        let index = pending.lastIndex { $0.timing.pts.ticks <= timing.pts.ticks }.map { $0+1 } ?? 0
        pending.insert((packet,timing),at:index)
    }

    func containsFrame(host: UInt64) -> Bool {
        pending.contains { $0.packet.video && $0.packet.hostNS == host }
    }

    mutating func next(draining: Bool) -> TimestampedBlock? {
        guard let first = pending.first, let last = pending.last,
              draining || last.timing.pts.ticks - first.timing.pts.ticks > PresentationAdmission.window else { return nil }
        pending.removeFirst()
        let offset = origin ?? (first.timing.pts.ticks - endTicks)
        origin = offset
        let start = first.timing.pts.ticks - offset
        let end = start + first.timing.duration.ticks
        let event = gaps.observe(video:first.packet.video,start:start,end:end)
        endTicks = max(endTicks,end)
        return TimestampedBlock(source:first.packet,ms:SourceTime.ms(start),event:event,sessionTicks:start)
    }
}
