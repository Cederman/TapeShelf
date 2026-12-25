// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin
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

struct TapeScan: Sendable {
    let frames: [SceneFrame]
    let thumbnails: [TapeThumbnail]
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

    // The requested result itself needs 17.8 MiB per recorded hour. Put a
    // ceiling on actual samples, rather than charging for gaps in the clock.
    private static let maxSamples = (256 << 20) / (48 * 36 * 3)

    static func scan(folder: URL, session: ArchiveSession, check: () throws -> Void,
                     progress: (Double) -> Void) throws -> TapeScan {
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
        var frames = [SceneFrame]()
        frames.reserveCapacity(ordered.count)
        var thumbnails = [TapeThumbnail]()
        for part in source.segments {
            try check()
            let samples = picks[part.id] ?? []
            let base = 0.05 + 0.94 * Double(part.id - 1) / count
            try autoreleasepool {
                try decode(tools, folder: folder, part: part, samples: samples, seek: false, check: check) { tile in
                    frames.append(SceneFrame(atMS: tile.atMS, rgb: reduced(tile.rgb)))
                    if tiles.contains(tile.atMS) { thumbnails.append(tile) }
                    let fraction = Double(tile.atMS - part.startMS) / Double(max(1, part.duration))
                    progress(base + 0.94 * fraction / count)
                }
            }
            progress(0.05 + 0.94 * Double(part.id) / count)
        }
        try check()
        guard !frames.isEmpty else { throw ArchiveError("This recording has no intact pictures to scan.") }
        progress(1)
        return TapeScan(frames: frames.sorted { $0.atMS < $1.atMS },
                        thumbnails: thumbnails.sorted { $0.atMS < $1.atMS })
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
                while j < requested.count && requested[j] < row.sessionMS + 40 {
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
        let changed = ArchiveError(part.stem + " has changed. Check the original recording.")
        // Verify and decode through the same regular file descriptor. Never
        // pass a user-controlled filename or URL to the decoder.
        let fd = open(path.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw changed }
        let source = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? source.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { throw changed }
        guard try LocalStore.hash(source, check: check) == part.masterSHA256 else { throw changed }
        try check()
        if let first = samples.first {
            try source.seek(toOffset: 0)
            var args = MediaTools.base + ["-copyts", "-filter_threads", "1", "-threads:v", "4",
                                          "-c:v", "ffv1", "-max_pixels", "414720"]
            if seek && first.pts > 120 {
                args += ["-seek_timestamp", "1", "-noaccurate_seek", "-ss", "\(first.pts - 120)ms"]
            }
            let filter = "select='\(selection(samples[...]))',scale=160:120:flags=area,format=rgb24"
            args += ["-protocol_whitelist", "fd", "-f", "matroska", "-i", "fd:",
                     "-map", "0:v:0", "-vf", filter, "-fps_mode:v", "passthrough",
                     "-frames:v", String(samples.count), "-threads:v", "1", "-c:v", "rawvideo",
                     "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"]
            try stream(tools.ffmpeg, args, source, samples, part.stem, check, receive)
        }
        var after = stat()
        guard lstat(path.path, &after) == 0, after.st_dev == info.st_dev, after.st_ino == info.st_ino,
              after.st_size == info.st_size, after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
              after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw changed }
    }

    private static func stream(_ binary: URL, _ arguments: [String], _ source: FileHandle,
                               _ samples: [Sample], _ stem: String, _ check: () throws -> Void,
                               _ receive: (TapeThumbnail) -> Void) throws {
        let child = Process(), pipe = Pipe()
        let output = pipe.fileHandleForReading
        child.executableURL = binary
        child.arguments = arguments
        child.standardInput = source
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? output.close()
            if child.isRunning {
                child.terminate()
                let deadline = ProcessInfo.processInfo.systemUptime + 0.4
                while child.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                    usleep(10_000)
                }
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            }
            child.waitUntilExit()
        }
        let failure = ArchiveError("Couldn’t read the original pictures from " + stem + ".")
        var poller = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var pixels = [UInt8](repeating: 0, count: 160 * 120 * 3)
        var filled = 0, received = 0
        var lastData = ProcessInfo.processInfo.systemUptime
        while true {
            try check()
            guard ProcessInfo.processInfo.systemUptime - lastData < 90 else { throw failure }
            let ready = poll(&poller, 1, 50)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw failure }
            let n = pixels.withUnsafeMutableBytes { raw in
                Darwin.read(poller.fd, raw.baseAddress!.advanced(by: filled), raw.count - filled)
            }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n >= 0 else { throw failure }
            if n == 0 { break }
            lastData = ProcessInfo.processInfo.systemUptime
            filled += n
            if filled == pixels.count {
                guard received < samples.count else { throw failure }
                receive(TapeThumbnail(atMS: samples[received].ms, rgb: pixels))
                received += 1
                filled = 0
            }
        }
        while child.isRunning {
            try check()
            guard ProcessInfo.processInfo.systemUptime - lastData < 90 else { throw failure }
            usleep(5_000)
        }
        guard child.terminationStatus == 0, filled == 0, received == samples.count else { throw failure }
    }
}
