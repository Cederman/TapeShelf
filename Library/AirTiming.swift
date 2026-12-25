// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A manual listening correction belongs to the TV derivative only. All
// sample positions refer to the unchanged 48 kHz stereo timeline. A positive
// delay reads back through recent PCM. A negative delay waits for future PCM
// before sending the corresponding pair of tracks. The default adds no lag.
struct AirAlignment {
    static let step = 20
    static let limit = 300
    static func clamp(_ ms:Int) -> Int { max(-limit,min(limit,ms)) }
    static func description(_ ms:Int) -> String {
        ms == 0 ? "Original timing" : "\(abs(ms)) ms \(ms < 0 ? "earlier" : "later")"
    }
    private struct Samples {
        let start: Int
        let data: Data
        var end: Int { start + data.count/4 }
    }
    private struct Pending {
        let block: TimestampedBlock
        let start: Int
    }
    private var recent = [Samples]()
    private var held = [Pending]()
    private var bytes = 0
    private var nextSample: Int?
    private var latest = 0
    var pending: Int { held.count }
    var historyCount: Int { recent.count }

    mutating func receive(_ packet:TimestampedBlock, delay:Int, send:(TimestampedBlock)throws->Void) throws {
        let ms = Self.clamp(delay)
        var start = packet.ms*48
        if !packet.source.video {
            // Millisecond packet rounding must not introduce tiny sample
            // repeats or gaps. Leave real holes unfilled in the history.
            if let nextSample, abs(nextSample-start) <= 48 { start = nextSample }
            let item = Samples(start:start,data:packet.source.payload)
            recent.append(item)
            nextSample = item.end
        }
        latest = max(latest,packet.end)
        let oldest = (latest-2*Self.limit-400)*48
        while let first = recent.first, first.end < oldest || recent.count > 384 {
            recent.removeFirst()
        }
        if ms == 0 && held.isEmpty { try send(packet); return }
        guard held.count < 192, packet.source.payload.count <= 12*1024*1024-bytes else {
            throw ArchiveError("AirPlay sound alignment exceeded its buffer.")
        }
        held.append(Pending(block:packet,start:start))
        bytes += packet.source.payload.count
        while let first = held.first {
            var block = first.block
            if !block.source.video && ms != 0 {
                let from = first.start - ms*48
                let to = from + block.source.payload.count/4
                // Don't let a lost audio input block all available video.
                if ms < 0 && (nextSample ?? 0) < to && latest*48 < to+4800 { break }
                var replacement = Data(count:block.source.payload.count)
                for piece in recent where piece.start < to && piece.end > from {
                    let lo = max(piece.start,from), hi = min(piece.end,to)
                    let a = piece.data.startIndex+(lo-piece.start)*4
                    let b = a+(hi-lo)*4
                    replacement.replaceSubrange((lo-from)*4..<(hi-from)*4,with:piece.data[a..<b])
                }
                var source = block.source
                source.payload = replacement
                block = TimestampedBlock(source:source,ms:block.ms,event:block.event)
            }
            bytes -= first.block.source.payload.count
            held.removeFirst()
            try send(block)
        }
    }
}

// Use AVPlayer's programme date, when reported, to estimate the distance
// between live input and playback position. This can't measure processing
// after the receiver, such as a TV's speakers or an attached soundbar.
struct AirTiming: Equatable {
    let delay: Double?
    let rate: Double?
    let waiting: Bool
    init(date:Date?, clock:Date = Date(), rate:Double?, waiting:Bool) {
        let delta = date.map { clock.timeIntervalSince($0) }
        self.delay = (delta.map { (0...60).contains($0) } == true && !waiting) ? delta : nil
        self.rate = rate?.isFinite == true && !waiting ? rate : nil
        self.waiting = waiting
    }
    var latencyLabel: String {
        if waiting { return "Buffering…" }
        if let delay { return String(format:"≈ %.1f s behind live",delay) }
        return "Delay unavailable"
    }
    var rateLabel: String {
        if let rate { return String(format:"%.2f×",rate) }
        return "—"
    }
    static func sourceDate(origin: UInt64, now: UInt64 = DispatchTime.now().uptimeNanoseconds,
                           date: Date = Date()) -> Date {
        date.addingTimeInterval((Double(origin)-Double(now))/1_000_000_000)
    }
}
