// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Exact counts from written 48 kHz stereo s16le data. Peak percentages from
// the live monitor are intentionally separate, since a one-second interval
// can overlap the start or end of the recording.
struct AudioLimits: Codable, Equatable {
    struct Channel: Codable, Equatable {
        var peak = 0
        var hits = 0
        var blocks = 0
        var firstMS: Int?
        mutating func add(_ sample: Int16, packetMS: Int, index: Int) {
            peak = max(peak,abs(Int(sample)))
            if sample == .min || sample == .max {
                hits += 1
                if firstMS == nil { firstMS = packetMS + index/48 }
            }
        }
        var level: String {
            if peak == 0 { return "digital silence" }
            if peak == 32768 { return "0.0 dBFS" }
            let db = 20*log10(Double(peak)/32768)
            return db > -0.05 ? ">−0.1 dBFS" : String(format:"%.1f dBFS",db)
        }
        func summary(_ name: String) -> String {
            var message = "\(name) peaked at \(level). \(hits) full-scale samples in \(blocks) audio blocks."
            if let firstMS {
                message += " First near " + ArchiveSession.time(firstMS) + String(format:".%03d.",firstMS%1000)
            }
            return message
        }
        func valid(_ part: SegmentInfo) -> Bool {
            (0...32768).contains(peak) && (0...part.soundFrames).contains(hits) &&
            (0...min(part.audioPackets,hits)).contains(blocks) && (blocks == 0) == (hits == 0) &&
            (firstMS == nil) == (hits == 0) && (hits == 0 || peak >= 32767) &&
            (firstMS.map { $0 >= part.startMS && $0 <= part.endMS } ?? true)
        }
        mutating func append(_ next: Channel) {
            peak = max(peak,next.peak)
            hits += next.hits
            blocks += next.blocks
            if firstMS == nil { firstMS = next.firstMS }
        }
    }

    var left = Channel()
    var right = Channel()
    mutating func add(_ data: Data, packetMS: Int) {
        let l = left.hits, r = right.hits
        data.withUnsafeBytes { bytes in
            for frame in 0..<(bytes.count/4) {
                let a = bytes.loadUnaligned(fromByteOffset:frame*4,as:Int16.self)
                let b = bytes.loadUnaligned(fromByteOffset:frame*4+2,as:Int16.self)
                left.add(Int16(littleEndian:a),packetMS:packetMS,index:frame)
                right.add(Int16(littleEndian:b),packetMS:packetMS,index:frame)
            }
        }
        if left.hits != l { left.blocks += 1 }
        if right.hits != r { right.blocks += 1 }
    }
}

extension ArchiveSession {
    var measuredAudio: AudioLimits? {
        var combined = AudioLimits(), hasAudio = false
        for part in segments where part.soundFrames > 0 {
            guard let limits = part.audioLimits else { return nil }
            hasAudio = true
            combined.left.append(limits.left)
            combined.right.append(limits.right)
        }
        return hasAudio ? combined : nil
    }
}
