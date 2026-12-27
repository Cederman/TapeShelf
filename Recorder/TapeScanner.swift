// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CoreGraphics

struct TapeThumbnail: Sendable {
    let atMS: Int
    let rgb: [UInt8]   // 160 × 120 RGB24 in display proportions
}

extension TapeThumbnail {
    var image: CGImage? {
        guard rgb.count == 160*120*3, let data = CGDataProvider(data:Data(rgb) as CFData) else { return nil }
        return CGImage(width:160,height:120,bitsPerComponent:8,bitsPerPixel:24,bytesPerRow:160*3,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.none.rawValue),
            provider:data,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}

/// Read only checked local originals. No proxy, generated gap frames, sound, or
/// temporary media participate in scene detection.
enum TapeScanner {
    private struct Sample {
        let partID: Int
        let ms: Int
        let pts: Int
        var distance: Int { abs(ms % 1_000 - 500) }

        init(_ packet: PacketInfo, in part: SegmentInfo) {
            partID = part.id
            ms = packet.sessionMS
            pts = packet.pts
        }
    }

    // Bound the worst case for out-of-order parts by actual picture count.
    private static let maxSamples = (256 << 20) / (48 * 36 * 3)

    static func scan(folder: URL, session: ArchiveSession, check: () throws -> Void,
                     receive: (SceneFrame) -> Void,
                     progress: (Double) -> Void) throws -> [TapeThumbnail] {
        try check()
        progress(0)
        let source = try verifiedSource(folder,session,check:check)
        let tools = try MediaTools.locate()
        let count = Double(source.segments.count)
        var seconds = [Int:Sample]()
        for part in source.segments {
            try check()
            let rows = try autoreleasepool { try PacketInfo.checkedRows(SegmentPaths(folder, part).journal, part: part) }
            try check()
            for packet in rows where packet.video && packet.complete {
                let sample = Sample(packet, in: part)
                let second = sample.ms / 1_000
                // A second can straddle two parts. Keep the closest original
                // picture to its midpoint, regardless of how it was segmented.
                if let old = seconds[second], old.distance <= sample.distance { continue }
                seconds[second] = sample
                guard seconds.count <= maxSamples else {
                    throw ArchiveError("This recording is too long to scan in one pass.")
                }
            }
            progress(0.05 * Double(part.id) / count)
        }
        try check()
        let ordered = seconds.values.sorted { $0.ms < $1.ms }
        let picks = Dictionary(grouping: ordered, by: \.partID)
        let tiles = tileTimes(ordered, duration: source.lengthMS)
        // Feed the detector immediately. Only overlapping parts can leave
        // a picture waiting for an earlier second from the next part.
        var remaining = ordered[...]
        var pending = [Int:SceneFrame]()
        var thumbnails = [TapeThumbnail]()
        for part in source.segments {
            try check()
            let samples = picks[part.id] ?? []
            let base = 0.05 + 0.94 * Double(part.id - 1) / count
            try autoreleasepool {
                try decode(tools, folder: folder, part: part, samples: samples, seek: false, check: check) { tile in
                    pending[tile.atMS] = SceneFrame(atMS:tile.atMS,rgb:reduced(tile.rgb))
                    while let next = remaining.first, let frame = pending.removeValue(forKey:next.ms) {
                        receive(frame)
                        remaining.removeFirst()
                    }
                    if tiles.contains(tile.atMS) { thumbnails.append(tile) }
                    let fraction = Double(tile.atMS - part.startMS) / Double(max(1, part.duration))
                    progress(base + 0.94 * fraction / count)
                }
            }
            progress(0.05 + 0.94 * Double(part.id) / count)
        }
        try check()
        guard !ordered.isEmpty else { throw ArchiveError("This recording has no intact pictures to scan.") }
        guard remaining.isEmpty else { throw ArchiveError("The scan didn’t find all the expected pictures.") }
        progress(1)
        return thumbnails.sorted { $0.atMS < $1.atMS }
    }

    /// Return the original picture covering each requested instant. Missing,
    /// damaged and out-of-range pictures have no substitute. Results are
    /// unique, in source order, and carry actual packet times.
    static func preview(folder: URL, session: ArchiveSession, atMS: [Int],
                        check: () throws -> Void) throws -> [TapeThumbnail] {
        try check()
        guard atMS.count <= 64 else { throw ArchiveError("Choose fewer pictures to preview at once.") }
        let source = try verifiedSource(folder,session,check:check)
        let duration = source.lengthMS
        let times = Set(atMS.filter { (0..<duration).contains($0) }).sorted()
        if times.isEmpty { return [] }
        let tools = try MediaTools.locate()
        var choices = [Int:Sample]()
        for part in source.segments where part.videoFrames > 0 {
            try check()
            let requested = times.filter { (part.startMS..<part.endMS).contains($0) }
            guard !requested.isEmpty else { continue }
            let rows = try autoreleasepool { try PacketInfo.checkedRows(SegmentPaths(folder, part).journal, part: part) }
            try check()
            var i = 0
            for row in rows where row.video && row.complete {
                while i < requested.count && requested[i] < row.sessionMS { i += 1 }
                if i == requested.count { break }
                var j = i
                while j < requested.count && requested[j] < row.endMS {
                    let t = requested[j]
                    if (choices[t]?.ms ?? -1) < row.sessionMS { choices[t] = Sample(row, in: part) }
                    j += 1
                }
            }
        }
        let byTime = Dictionary(choices.values.map { ($0.ms, $0) }, uniquingKeysWith: { first, _ in first })
        let picks = Dictionary(grouping: byTime.values.sorted { $0.ms < $1.ms }, by: \.partID)
        var images = [TapeThumbnail]()
        for part in source.segments {
            guard let samples = picks[part.id] else { continue }
            try decode(tools, folder: folder, part: part, samples: samples, seek: true, check: check) {
                images.append($0)
            }
        }
        try check()
        return images.sorted { $0.atMS < $1.atMS }
    }

    static func pictures(_ packets: [PacketInfo], in part: SegmentInfo, folder: URL,
                         tools: MediaTools, check: () throws -> Void) throws -> [TapeThumbnail] {
        let samples = packets.map { Sample($0,in:part) }
        var frames = [TapeThumbnail]()
        try decode(tools,folder:folder,part:part,samples:samples,seek:true,check:check) { frames.append($0) }
        return frames
    }

    static func verifiedSource(_ folder: URL, _ session: ArchiveSession, check: () throws -> Void) throws -> ArchiveSession {
        guard folder.isFileURL, session.finished else {
            throw ArchiveError("Finish or recover this recording before scanning it.")
        }
        let source = try RecordingFolder.readMedia(folder,check:check)
        guard source.finished, source.id == session.id, source.mediaKey == session.mediaKey else {
            throw ArchiveError("The chosen folder no longer matches this recording. Locate the original.")
        }
        return source
    }

    private static func tileTimes(_ samples: [Sample], duration: Int) -> Set<Int> {
        guard samples.count > 16 else { return Set(samples.map(\.ms)) }
        var times = Set<Int>()
        var j = 0
        for i in 0..<16 {
            let target = duration * (2 * i + 1) / 32
            // Reserve enough distinct pictures for later tiles even when a
            // large part of the recording has no video.
            while j < samples.count - (16 - i),
                  abs(samples[j+1].ms - target) < abs(samples[j].ms - target) { j += 1 }
            times.insert(samples[j].ms)
            j += 1
        }
        return times
    }

    // Exact 10:3 area reduction in both axes suppresses single-pixel noise.
    // Each destination pixel overlaps four source pixels on either axis.
    private static func reduced(_ pixels: [UInt8]) -> [UInt8] {
        let weights = [[3,3,3,1], [2,3,3,2], [1,3,3,3]]
        var result = [UInt8](repeating: 0, count: 48 * 36 * 3)
        for y in 0..<36 {
            let wy = weights[y % 3]
            for x in 0..<48 {
                let wx = weights[x % 3]
                let first = ((y * 10 / 3) * 160 + x * 10 / 3) * 3
                var r = 0, g = 0, b = 0
                for dy in 0..<4 {
                    for dx in 0..<4 {
                        let k = first + (dy * 160 + dx) * 3
                        let w = wx[dx] * wy[dy]
                        r += w * Int(pixels[k])
                        g += w * Int(pixels[k+1])
                        b += w * Int(pixels[k+2])
                    }
                }
                let i = (y * 48 + x) * 3
                result[i] = UInt8((r + 50) / 100)
                result[i+1] = UInt8((g + 50) / 100)
                result[i+2] = UInt8((b + 50) / 100)
            }
        }
        return result
    }

    // Keep the filter shallow even on a ten-minute part. pts is on the
    // verified 1/1000 Matroska clock, not the ordinal of a decoded frame.
    private static func selection(_ samples: ArraySlice<Sample>) -> String {
        if samples.count == 1 { return "eq(pts,\(samples[samples.startIndex].pts))" }
        let mid = samples.startIndex + samples.count / 2
        return "if(lt(pts,\(samples[mid].pts)),\(selection(samples[..<mid])),\(selection(samples[mid...])))"
    }

    private static func decode(_ tools: MediaTools, folder: URL, part: SegmentInfo, samples: [Sample],
                               seek: Bool, check: () throws -> Void,
                               receive: (TapeThumbnail) -> Void) throws {
        try check()
        let path = SegmentPaths(folder, part).master
        let input = try MasterInput(path,part:part,check:check)
        if let first = samples.first {
            var args = MediaTools.base + ["-copyts", "-filter_threads", "1", "-threads:v", "4",
                                          "-c:v", "ffv1", "-max_pixels", String(part.media.width*part.media.height)]
            if seek && first.pts > 120 {
                args += ["-seek_timestamp", "1", "-noaccurate_seek", "-ss", "\(first.pts - 120)ms"]
            }
            let filter = "select='\(selection(samples[...]))',scale=160:120:flags=area,format=rgb24"
            args += ["-protocol_whitelist", "fd", "-f", "matroska", "-i", "fd:",
                     "-map", "0:v:0", "-vf", filter, "-fps_mode:v", "passthrough",
                     "-frames:v", String(samples.count), "-threads:v", "1", "-c:v", "rawvideo",
                     "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"]
            let decoder = try MasterDecoder(tools.ffmpeg,arguments:args,source:input.source,part:part,background:!seek)
            for sample in samples {
                let pixels = try decoder.read(160*120*3,check:check)
                receive(TapeThumbnail(atMS:sample.ms,rgb:Array(pixels)))
            }
            try decoder.finish(check:check)
        }
        try input.confirm()
    }
}
