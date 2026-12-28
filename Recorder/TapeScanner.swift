// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CoreGraphics

extension ArchiveSession {
    func resumes(at part: SegmentInfo) -> Bool {
        guard part.id > 1 else { return false }
        return manualJoinsMS?.contains(part.startMS) == true ||
            events.contains { $0.track == "Both" && $0.throughMS == part.startMS }
    }
}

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

/// Read only checked local originals. A verified log can corroborate a
/// picture change. Missing readings never imply silence or veto a scene.
enum TapeScanner {
    private struct Sample {
        let partID: Int
        let ms: Int
        let pts: Int

        init(_ packet: PacketInfo, in part: SegmentInfo) {
            partID = part.id
            ms = packet.sessionMS
            pts = packet.pts
        }
    }

    // Bound the worst case for out-of-order parts by actual picture count.
    static let maxSamples = (256 << 20) / (48 * 36 * 3)

    struct Result {
        let thumbnails: [TapeThumbnail]
        let chapters: [TapeChapter]
    }

    static func chapters(folder: URL, session: ArchiveSession, check: () throws -> Void,
                         progress: (Double) -> Void) throws -> Result {
        try check()
        // A missing log only removes corroborating evidence. Never
        // swallow a cancellation reported during the optional read.
        var interruption: Error?
        let readings = try? RecordingSignals.read(folder:folder,session:session) {
            do { try check() }
            catch { interruption = error; throw error }
        }
        if let interruption { throw interruption }
        try check()
        let review = ChapterScan(media:session.media)
        let film = try scan(folder:folder,session:session,check:check,review:review,receive:{ _ in },
                            progress:{ progress(0.95 * $0) })
        let found = try review.results(readings:readings ?? [],check:check)
        try check()
        progress(1)
        return Result(thumbnails:film,chapters:found)
    }

    static func scan(folder: URL, session: ArchiveSession, check: () throws -> Void, review: ChapterScan? = nil,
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
                let second = TapeScenes.second(sample.ms)
                // A second can straddle two parts. Keep the closest original
                // picture to its midpoint, regardless of how it was segmented.
                guard TapeScenes.nearerMidpoint(sample.ms,than:seconds[second]?.ms) else { continue }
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
                func sample(_ tile: TapeThumbnail) {
                    pending[tile.atMS] = SceneFrame(atMS:tile.atMS,rgb:reduced(tile.rgb))
                    while let next = remaining.first, let frame = pending.removeValue(forKey:next.ms) {
                        receive(frame)
                        remaining.removeFirst()
                    }
                    if tiles.contains(tile.atMS) { thumbnails.append(tile) }
                    let fraction = Double(tile.atMS - part.startMS) / Double(max(1, part.duration))
                    progress(base + 0.94 * fraction / count)
                }
                if let review {
                    let selected = Set(samples.map(\.ms))
                    try inspect(tools,folder:folder,part:part,review:review,
                                afterPause:source.resumes(at:part),check:check) { tile in
                        if selected.contains(tile.atMS) { sample(tile) }
                    }
                } else {
                    try decode(tools,folder:folder,part:part,samples:samples,seek:false,check:check,receive:sample)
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
    /// unique and in source order. The comparison view uses the player's
    /// grid (including its single-tick clock correction) instead of raw PTS.
    static func preview(folder: URL, session: ArchiveSession, atMS: [Int],
                        playbackClock: Bool = false,
                        check: () throws -> Void) throws -> [TapeThumbnail] {
        try check()
        guard atMS.count <= 64 else { throw ArchiveError("Choose fewer pictures to preview at once.") }
        let source = try verifiedSource(folder,session,check:check)
        let duration = source.lengthMS
        let times = Set(atMS.filter { (0..<duration).contains($0) }).sorted()
        if times.isEmpty { return [] }
        let tools = try MediaTools.locate()
        var choices = [Int:Sample]()
        let grid = playbackClock && source.media.clock != .sessionPTS
        let ticks = Set(times.map { $0/40*40 })
        var previous: (row:PacketInfo,part:SegmentInfo)?
        for part in source.segments where part.videoFrames > 0 {
            try check()
            if grid {
                guard ticks.contains(where:{ (part.startMS-80..<part.endMS+80).contains($0) }) else { continue }
                let rows = try autoreleasepool { try PacketInfo.checkedRows(SegmentPaths(folder, part).journal, part: part) }
                for row in rows where row.video {
                    let t = TapeScenes.snap(row.sessionMS)
                    if ticks.contains(t-40), let prior = previous, ReviewGrid.holds(prior.row,until:row) {
                        choices[t-40] = Sample(prior.row,in:prior.part)
                    }
                    if ticks.contains(t) { choices[t] = row.complete ? Sample(row,in:part) : nil }
                    previous = (row,part)
                }
                continue
            }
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
        if playbackClock {
            let decoded = Dictionary(uniqueKeysWithValues:images.map { ($0.atMS,$0.rgb) })
            // Associate comparisons with the exact request. Two points
            // 33 ms apart can be different frames or a hole on a 480i tape.
            return times.compactMap { ms in
                guard let choice = choices[grid ? ms/40*40 : ms], let rgb = decoded[choice.ms] else { return nil }
                return TapeThumbnail(atMS:ms,rgb:rgb)
            }
        }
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
    static func reduced(_ pixels: [UInt8]) -> [UInt8] {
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

    enum ScanPhase { case recording, finishing, archive }

    private static func chapterDecoder(_ tools: MediaTools, _ input: MasterInput, _ part: SegmentInfo,
                                       phase: ScanPhase, skipping count: Int = 0) throws -> MasterDecoder {
        let media = part.media
        let skip = count == 0 ? "" : "trim=start_frame=\(count),"
        let filter = skip + "setpts=N*\(media.frameRateDenominator)/(\(media.frameRate)*TB),scale=160:120:flags=area:interl=1,format=rgb24"
        // Range coding needs a second low-priority thread to keep up
        // with noisy input. After Stop, use FFmpeg's normal thread count
        // for the last part while the user waits for the project.
        let threads: String
        switch phase {
        case .recording: threads = tools.ffv1Coder == .range ? "2" : "1"
        case .finishing: threads = "0"
        case .archive: threads = "4"
        }
        let args = MediaTools.base + ["-filter_threads","1","-threads:v",threads,"-c:v","ffv1",
            "-max_pixels",String(media.width*media.height),"-protocol_whitelist","fd","-f","matroska","-i","fd:",
            "-map","0:v:0","-vf",filter,"-fps_mode:v","passthrough","-threads:v","1","-c:v","rawvideo",
            "-pix_fmt","rgb24","-f","rawvideo","pipe:1"]
        let source = count == 0 ? input.source : try input.secondTrack()
        return try MasterDecoder(tools.ffmpeg,arguments:args,source:source,part:part,
                                 background:phase != .finishing)
    }

    // Scale even and odd lines separately. The second field can show an
    // entirely different scene. Only journal timestamps identify frames.
    // Reset the pipe clock so rounding never merges two adjacent packets.
    static func inspect(_ tools: MediaTools, folder: URL, part: SegmentInfo, review: ChapterScan,
                        afterPause: Bool, phase: () -> ScanPhase = { .archive }, check: () throws -> Void,
                        receive: (TapeThumbnail) -> Void = { _ in }) throws {
        try check()
        guard part.verified else { throw ArchiveError("Wait for this part to finish verification.") }
        if afterPause { review.breakContinuity(at:part.startMS) }
        let paths = SegmentPaths(folder,part)
        let input = try MasterInput(paths.master,part:part,check:check)
        if part.videoFrames > 0 {
            let rows = try PacketInfo.checkedRows(paths.journal,part:part)
            var mode = phase()
            var decoder = try chapterDecoder(tools,input,part,phase:mode)
            for (index,packet) in rows.lazy.filter(\.video).enumerated() {
                // FFmpeg fixes its thread count at launch. If Stop arrives
                // mid-part, switch to a faster reader on the same checked
                // master. Skip exactly the pictures already seen by Vision.
                // In the last quarter, finishing in place is faster.
                if mode == .recording && index > 0 && index*4 < part.videoFrames*3 && phase() == .finishing {
                    try check()
                    mode = .finishing
                    decoder = try chapterDecoder(tools,input,part,phase:mode,skipping:index)
                }
                let pixels = try decoder.read(160*120*3,check:check)
                let tile = TapeThumbnail(atMS:packet.sessionMS,rgb:Array(pixels))
                review.observe(tile,complete:packet.complete)
                receive(tile)
            }
            try decoder.finish(check:check)
        }
        try input.confirm()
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
