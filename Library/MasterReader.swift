// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Sound and picture share one interval, including partial fields at the playhead.
struct MasterField {
    let timeMS: Int
    let endMS: Int
    let sourceMS: Int
    let location: FrameLocation?
    let pixels: Data
    let sound: Data
    var presentation: Range<Int64>?
}

// Field boundaries follow each delivered PTS. The presentation layer takes
// milliseconds for seeking, but receives the original fractional boundaries
// for playback. Map PCM by sample number, independently of field rounding.
private final class SourceReview {
    private struct Field {
        let start, end: Int64
        let image: Data
        let location: FrameLocation
    }
    private var fields = [Field]()
    private var pcm = [(start:Int,data:Data)]()
    private var next: Int
    private let range: Range<Int>
    private let offset: Int
    private let sound: Bool
    private let media: RecordingFormat
    private let black: Data
    private var lastTicks: Int64 = 0
    private var previousEnd: Int64?

    init(_ range: Range<Int>, offset: Int, sound: Bool, media: RecordingFormat) {
        self.range = range
        self.offset = offset
        self.sound = sound
        self.media = media
        next = range.lowerBound
        var image = Data(repeating:128,count:media.videoSize)
        image.withUnsafeMutableBytes { region in
            let bytes = region.bindMemory(to:UInt8.self)
            for i in stride(from:1,to:bytes.count,by:2) { bytes[i] = 16 }
        }
        black = image
    }

    func receive(_ row: PacketInfo, data: Data?, location: FrameLocation?,
                 check: () throws -> Void, emit: (MasterField) throws -> Void) throws {
        guard let ticks = row.sessionTicks, ticks >= lastTicks else {
            throw ArchiveError("The recording has inconsistent presentation times.")
        }
        lastTicks = ticks
        // Keep the millisecond containing this packet until we know the
        // precise boundary between a gap and the next picture.
        try flush(through:Int(ticks/SourceTime.perMS)-1,check:check,emit:emit)
        guard let data else { return }
        if row.video {
            guard let location, data.count == media.videoSize*2 else { throw ArchiveError("Missing video fields.") }
            for i in 0...1 {
                let start = ticks + Int64(i)*media.frameTicks/2
                let end = start + media.frameTicks/2
                let first = data.startIndex + i*media.videoSize
                if SourceTime.ms(end) > next && SourceTime.ms(start) < range.upperBound {
                    fields.append(Field(start:start,end:end,image:data[first..<(first+media.videoSize)],location:location))
                }
            }
        } else if sound {
            let at = Int((ticks+media.sampleTicks/2)/media.sampleTicks)
            if at + data.count/media.audioStride > next*(media.sampleRate/1000) { pcm.append((at,data)) }
        }
    }

    private func audio(until end: Int) -> Data {
        guard sound else { return Data() }
        let interval = next*(media.sampleRate/1000)..<end*(media.sampleRate/1000)
        let stride = media.audioStride
        var output = Data(repeating:0,count:interval.count*stride)
        for packet in pcm {
            let overlap = (packet.start..<(packet.start+packet.data.count/stride)).clamped(to:interval)
            guard !overlap.isEmpty else { continue }
            let src = packet.data.startIndex + (overlap.lowerBound-packet.start)*stride
            let dst = (overlap.lowerBound-interval.lowerBound)*stride
            let bytes = overlap.count*stride
            output.replaceSubrange(dst..<(dst+bytes),with:packet.data[src..<(src+bytes)])
        }
        pcm.removeAll { $0.start+$0.data.count/stride <= interval.upperBound }
        return output
    }

    func flush(through limit: Int, check: () throws -> Void, emit: (MasterField) throws -> Void) throws {
        let until = min(range.upperBound,limit)
        while next < until {
            try check()
            let local = offset + next-range.lowerBound
            let end: Int
            var field: Field?
            if let first = fields.first, SourceTime.ms(first.start) <= next {
                end = min(range.upperBound,SourceTime.ms(first.end))
                guard end > next else { throw ArchiveError("Overlapping video fields.") }
                if end > until { return }
                field = fields.removeFirst()
            } else {
                // Fill gaps only on playback. Wait for a whole field or
                // the next picture so small PCM packets cannot fill the
                // player's queue with millisecond-long black frames.
                let boundary = fields.first.map { SourceTime.ms($0.start) } ?? range.upperBound
                end = min(range.upperBound,next+SourceTime.ms(media.frameTicks/2),boundary)
                if end > until { return }
            }
            let delta = Int64(offset-range.lowerBound)*SourceTime.perMS
            var lower = previousEnd ?? Int64(local)*SourceTime.perMS
            var upper = Int64(local+end-next)*SourceTime.perMS
            if let field, next != range.lowerBound { lower = field.start+delta }
            if end != range.upperBound {
                if let field { upper = field.end+delta }
                else if let upcoming = fields.first, SourceTime.ms(upcoming.start) == end { upper = upcoming.start+delta }
            }
            guard lower < upper else { throw ArchiveError("Invalid field duration.") }
            try emit(MasterField(timeMS:local,endMS:local+end-next,sourceMS:next,location:field?.location,
                pixels:field?.image ?? black,sound:audio(until:end),presentation:lower..<upper))
            previousEnd = upper
            next = end
        }
    }
}

enum MasterSource: Sendable {
    case archive(URL,ArchiveSession)
    case recording(ReplaySource)

    var replay: ReplaySource? {
        if case .recording(let value) = self { return value }
        return nil
    }
    var media: RecordingFormat {
        switch self {
        case .archive(_,let session): return session.media
        case .recording(let source): return source.snapshot.media
        }
    }

    func open(check: () throws -> Void) throws -> MasterReader {
        switch self {
        case .archive(let folder,let session): return try MasterReader(folder:folder,session:session,check:check)
        case .recording(let source): return try MasterReader(replay:source)
        }
    }
}

// Used on one decoder queue per open recording. Keep the two packet indexes
// around a join and a small file identity for each part already checked.
final class MasterReader {
    private let folder: URL
    private let segments: [SegmentInfo]
    private let replay: ReplaySource?
    private let tools: MediaTools
    var media: RecordingFormat { replay?.snapshot.media ?? segments.first?.media ?? .elgatoPAL }
    private var verified = [Int:MediaStamp]()
    private var lastSlice: (part:SegmentInfo,input:MasterInput)?
    private var indexes = [(id:Int, stamp:MediaStamp, rows:[PacketInfo])]()

    init(folder: URL, session: ArchiveSession, check: () throws -> Void) throws {
        self.folder = folder
        segments = try TapeScanner.verifiedSource(folder,session,check:check).segments
        replay = nil
        tools = try MediaTools.locate()
    }

    init(replay: ReplaySource) throws {
        self.replay = replay
        folder = replay.folder
        segments = []
        tools = try MediaTools.locate()
    }

    private func packets(_ url: URL, part: SegmentInfo) throws -> [PacketInfo] {
        let stamp = try MediaStamp(url)
        if let hit = indexes.first(where:{ $0.id == part.id && $0.stamp == stamp }) { return hit.rows }
        let rows = try PacketInfo.checkedRows(url,part:part)
        guard try MediaStamp(url) == stamp else { throw ArchiveError("The packet index has changed.") }
        if indexes.count == 2 { indexes.removeFirst() }
        indexes.append((part.id,stamp,rows))
        return rows
    }

    // A next-frame action follows the journal across pauses and gaps.
    // Read only the indexes that the step touches, on the decode queue.
    func step(from point: Int, by offset: Int, check: () throws -> Void) throws -> Int {
        let snapshot = replay?.snapshot
        let parts = (snapshot?.sealed ?? segments) + [snapshot?.current].compactMap { $0 }
        var result = point
        var left = offset.magnitude
        guard left > 0 else { return result }
        for i in parts.indices {
            let item = parts[offset > 0 ? i : parts.count-1-i]
            guard item.videoFrames > 0, offset > 0 ? item.endMS > point : item.startMS < point else { continue }
            try check()
            try replay?.check()
            let (part,raw) = try replay?.open(item,check:check) ?? (item,nil)
            let rows = try raw?.packets() ?? packets(SegmentPaths(folder,part).journal,part:part)
            for j in rows.indices {
                let row = rows[offset > 0 ? j : rows.count-1-j]
                guard row.video, offset > 0 ? row.sessionMS > point : row.endMS <= point else { continue }
                result = row.sessionMS
                left -= 1
                if left == 0 { return result }
            }
        }
        return result
    }

    func fields(_ ranges: [Range<Int>], sound: Bool, startingAt: Int = 0, joins: Set<Int> = [], check: () throws -> Void,
                emit: (MasterField) throws -> Void) throws {
        var offset = 0
        for range in ranges {
            if media.clock == .sessionPTS {
                let grid = SourceReview(range,offset:startingAt+offset,sound:sound,media:media)
                let snapshot = replay?.snapshot
                let parts = (snapshot?.sealed ?? segments) + [snapshot?.current].compactMap { $0 }
                for part in parts where part.endMS > range.lowerBound && part.startMS < range.upperBound {
                    try check()
                    try replay?.check()
                    try autoreleasepool {
                        try decode(part,range:range,sound:sound,check:check) { row,data,location in
                            try grid.receive(row,data:data,location:location,check:check,emit:emit)
                        }
                    }
                }
                try grid.flush(through:range.upperBound,check:check,emit:emit)
                offset += range.count
                continue
            }
            try read(range,sound:sound,check:check) { index,tick in
                try autoreleasepool {
                    let frame = index*40
                    // A join must never borrow a picture from the exclusion.
                    // A seek can start on either field of the first frame
                    // after a cut, with no preceding range in this request.
                    let skip = tick.hold && (joins.contains(frame) || (offset > 0 && frame == range.lowerBound))
                    let picture = skip ? nil : tick.pixels
                    for field in 0...1 {
                        let start = frame + field*20
                        let span = (start..<(start+20)).clamped(to:range)
                        guard !span.isEmpty else { continue }
                        try check()
                        let local = startingAt + offset + span.lowerBound-range.lowerBound
                        let byte = field*PALTransport.videoSize
                        let pixels = picture?[byte..<(byte+PALTransport.videoSize)] ?? ReviewTick.black
                        let audio = (span.lowerBound-frame)*192..<(span.upperBound-frame)*192
                        try emit(MasterField(timeMS:local,endMS:local+span.count,sourceMS:span.lowerBound,
                            location:skip ? nil : tick.location,pixels:pixels,sound:sound ? tick.sound[audio] : Data()))
                    }
                }
            }
            offset += range.count
        }
    }

    // Keep a small margin for packets still arriving from the other track.
    // Once a reader reaches the end of a snapshot it can take another one,
    // with no discontinuity in the presentation clock. Closing the recorder
    // publishes the last partial tick and allows the player to drain.
    func follow(_ source: ReplaySource, from start: Int, check: () throws -> Void,
                emit: (MasterField) throws -> Void) throws -> Int {
        var cursor = start
        while true {
            try check()
            let media = source.snapshot
            let safe = media.media.clock == .sessionPTS ? media.end-100 : (media.end-80)/40*40
            let end = media.growing ? safe : media.end
            if media.growing && end-cursor < 200 {
                usleep(20_000)
                continue
            }
            guard cursor < end else { return cursor-start }
            // Limit how long a retiring spool can be held by its own reader.
            // Checked parts already have permanent file descriptors.
            var through = end
            if let rawStart = media.sealed.first(where:{ !$0.verified && $0.endMS > cursor })?.startMS ?? media.current?.startMS {
                let bound = max(cursor,rawStart)+1920
                through = min(end,media.media.clock == .sessionPTS ? bound : bound/40*40)
            }
            try fields([cursor..<through],sound:true,startingAt:cursor-start,check:check,emit:emit)
            cursor = through
        }
    }

    // Only the parts touching this range can contribute packets. Include a
    // neighbour at each edge for the recorder's occasional 41 ms interval.
    func read(_ range: Range<Int>, sound: Bool, check: () throws -> Void,
              emit: (Int,ReviewTick) throws -> Void) throws {
        guard media == .elgatoPAL else { throw ArchiveError("This playback mode requires a PAL recording.") }
        let grid = ReviewGrid(from:range.lowerBound/40,until:(range.upperBound+39)/40)
        try replay?.check()
        let media = replay?.snapshot
        let sealed = media?.sealed ?? segments
        func visit(_ part: SegmentInfo) throws {
            if part.endMS <= grid.from*40-40 || part.startMS >= grid.until*40+40 { return }
            try check()
            try grid.flush(before:(part.startMS-120)/40,emit:emit)
            try autoreleasepool {
                try decode(part,range:grid.from*40..<grid.until*40,sound:sound,check:check) { packet,data,location in
                    try grid.receive(packet,data:data,location:location,emit:emit)
                }
            }
        }
        for part in sealed {
            if part.startMS >= grid.until*40+40 { break }
            try visit(part)
        }
        if let current = media?.current { try visit(current) }
        try grid.flush(before:grid.until,emit:emit)
    }

    private func decode(_ item: SegmentInfo, range: Range<Int>, sound: Bool,
                        check: () throws -> Void, receive: (PacketInfo,Data?,FrameLocation?) throws -> Void) throws {
        let (part,raw) = try replay?.open(item,check:check) ?? (item,nil)
        let files = SegmentPaths(folder,part)
        let rows = try raw?.packets() ?? packets(files.journal,part:part)
        let pictures = rows.filter(\.video)
        // The only earlier picture that can carry into this interval
        // is exactly 20 ms before its first tick (a 41 ms cadence hold).
        let timed = part.media.clock == .sessionPTS
        let first = pictures.firstIndex {
            timed ? $0.endMS > range.lowerBound : $0.sessionMS >= range.lowerBound-20
        } ?? pictures.count
        let end = pictures[first...].firstIndex {
            timed ? $0.sessionMS >= range.upperBound : ($0.sessionMS+19)/40 >= range.upperBound/40
        } ?? pictures.count
        let needsAudio = sound && part.soundFrames > 0
        if first == end && !needsAudio {
            if first < pictures.count && !timed { try receive(pictures[first],nil,nil) }
            return
        }
        let input: MasterInput?
        let video: MasterDecoder?
        var pcm: MasterDecoder?
        if let raw {
            input = nil
            video = first < end ? try raw.video(tools,pictures:pictures,frames:first..<end) : nil
        } else {
            let file: MasterInput
            if let prior = lastSlice, prior.part == part {
                lastSlice = nil
                try check()
                try prior.input.rewindSlice()
                file = prior.input
            } else {
                lastSlice = nil
                file = try MasterInput(files.master,part:part,verified:verified[part.id],check:check)
            }
            if part.slice != nil { lastSlice = (part,file) }
            input = file
            verified[part.id] = file.stamp
            video = first < end ? try videoDecoder(file,part:part,pictures:pictures,frames:first..<end) : nil
            if needsAudio {
                let args = MediaTools.base + ["-protocol_whitelist","fd","-f","matroska","-i","fd:",
                    "-map","0:a:0","-c:a","copy","-f","s16le","pipe:1"]
                pcm = try MasterDecoder(tools.ffmpeg,arguments:args,source:file.secondTrack(),part:part,background:replay != nil)
            }
        }
        var frame = 0, samples = 0
        for row in rows {
            if row.sessionMS >= range.upperBound+120 { break }
            if row.video {
                defer { frame += 1 }
                guard frame >= first && frame <= end else { continue }
                // The next timestamp alone can confirm a cadence hold.
                let pixels = frame < end ? try video?.read(part.media.videoSize*2,check:check) : nil
                let location = FrameLocation(host:row.host,part:part.id,frame:frame+1,time:row.sessionMS,damaged:!row.complete)
                try receive(row,pixels,location)
            } else if needsAudio, let raw {
                // Older timestamps still establish the PCM clock. Read the
                // payload only if the packet can reach the requested range.
                let reaches = row.endMS+2 >= range.lowerBound
                try receive(row,reaches ? raw.read(row) : nil,nil)
            } else if let pcm {
                let bytes = try pcm.read(row.length,check:check)
                try receive(row,bytes,nil)
                samples += row.length/part.media.audioStride
            }
        }
        try video?.finish(check:check)
        if samples == part.soundFrames { try pcm?.finish(check:check) }
        try input?.confirm()
    }

    private func videoDecoder(_ input: MasterInput, part: SegmentInfo, pictures: [PacketInfo],
                              frames: Range<Int>) throws -> MasterDecoder {
        // Seek to a keyframe, then select by the original millisecond PTS.
        // Give bwdif the preceding frame so a seek agrees with playing through.
        let start = max(0,frames.lowerBound-1)
        let pts = pictures[start].pts
        var args = MediaTools.base + ["-copyts","-filter_threads","2","-c:v","ffv1","-max_pixels",String(part.media.width*part.media.height)]
        // The recorder writes eight independently coded FFV1 slices.
        // On a seek, decode those in parallel without starting extra frames.
        if frames.count <= 2 {
            args += ["-threads:v",replay == nil ? "8" : "4","-thread_type:v","slice"]
        } else { args += ["-threads:v","4"] }
        if pts > 0 { args += ["-seek_timestamp","1","-noaccurate_seek","-ss","\(pts)ms"] }
        let skip = 2*(frames.lowerBound-start)
        let filter = "trim=start_pts=\(pts),bwdif=mode=send_field:parity=\(part.media.parity):deint=all,trim=start_frame=\(skip)"
        args += ["-protocol_whitelist","fd","-f","matroska","-i","fd:","-map","0:v:0",
                 "-vf",filter,"-fps_mode:v","passthrough","-enc_time_base:v","1/1000",
                 "-frames:v",String(frames.count*2),"-threads:v","1","-c:v","rawvideo",
                 "-pix_fmt","uyvy422","-f","rawvideo","pipe:1"]
        return try MasterDecoder(tools.ffmpeg,arguments:args,source:input.source,part:part,background:replay != nil)
    }
}
