// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

// A seekable HLS presentation of the original recording or the two sides
// of a proposed edit. No media path is exposed to the TV. Decode only the
// requested fragments, retaining a few for range requests and retries.
final class ArchiveStream: AirResources, @unchecked Sendable {
    // 48 PAL fields and 45 AAC packets both last exactly 960 ms.
    // Halve the time the receiver buffers near Live. For a fixed
    // timeline, combine two groups to do fewer reads and encodes.
    private static let growingSpan = 960
    private let span: Int
    private var targetSeconds: Int { (span+999)/1000 }
    static func published(_ media: RecordedMedia) -> Int {
        media.final ? media.end : max(0,media.end-120)/growingSpan*growingSpan
    }
    static func canSeek(_ ms: Int, in media: RecordedMedia) -> Bool {
        // AVPlayer reserves the last three target durations of an event
        // playlist for buffering. A fixed playlist can still show that frame.
        !media.growing || published(media)-ms > 3*1000
    }

    private let origin: MasterSource
    private let followsRecording: Bool
    private var ranges: [Range<Int>]
    private let joins: Set<Int>
    private let audio: ReviewOptions.Audio
    private let width: Int
    private var length: Int
    private var available: Int
    private var final: Bool
    private let initial: Int
    private let preferredStart: Int?
    private let lock = NSLock()
    private var closed = false
    private var failure: String?
    // Confined to AirServer's serial resource queue.
    private var reader: MasterReader?
    private var header: Data?
    private var cache = [(index:Int,bytes:Data)]()
    private var singles = IndexSet()

    init(origin: MasterSource, ranges: [Range<Int>], start: Int, audio: ReviewOptions.Audio, wide: Bool,
         joins: Set<Int> = []) {
        self.joins = joins
        self.origin = origin
        followsRecording = origin.replay != nil && ranges.isEmpty
        span = followsRecording ? Self.growingSpan : 2*Self.growingSpan
        self.ranges = ranges
        self.audio = audio
        width = wide ? 1024 : 768
        length = ranges.reduce(0) { $0 + $1.count }
        available = length
        final = !followsRecording
        initial = max(0,start)/span
        // A live item can accept a first seek to zero while staying near
        // the live edge. Tell the receiver where to start *before* it loads.
        // Leave the last three target durations to the normal player seek.
        if followsRecording, let source = origin.replay,
           start >= 0, Self.canSeek(start,in:source.snapshot) {
            preferredStart = start
        } else { preferredStart = nil }
    }

    // An event playlist can grow without moving the zero point. Publish
    // complete fragments only, with enough following PCM for AAC overlap.
    // The final partial fragment appears when capture actually finishes.
    private func refresh() throws {
        guard followsRecording, let source = origin.replay else { return }
        try source.check()
        let media = source.snapshot
        available = media.end
        final = media.final
        length = Self.published(media)
        ranges = [0..<available]
    }

    var problem: String? { lock.withLock { failure } }
    func clear() { lock.withLock { closed = true } }
    private func check() throws {
        try origin.replay?.check()
        if lock.withLock({ closed }) { throw CancellationError() }
    }

    private var count: Int { (length+span-1)/span }
    private func playlist() -> AirResource {
        var list = """
        #EXTM3U
        #EXT-X-VERSION:7
        #EXT-X-PLAYLIST-TYPE:\(followsRecording ? "EVENT" : "VOD")
        #EXT-X-TARGETDURATION:\(targetSeconds)
        #EXT-X-INDEPENDENT-SEGMENTS
        #EXT-X-MEDIA-SEQUENCE:0
        #EXT-X-MAP:URI="init.mp4"
        """
        if let offset = preferredStart {
            list += String(format:"\n#EXT-X-START:TIME-OFFSET=%d.%03d,PRECISE=YES",offset/1000,offset%1000)
        }
        // A long event can contain tens of thousands of equal durations.
        // Format that duration once per refresh, plus the final short tail.
        let full = length/span
        let prefix = String(format:"\n#EXTINF:%d.%03d,\n",span/1000,span%1000)
        list.reserveCapacity(256+count*26)
        for i in 0..<full {
            list += prefix
            list += "\(i).m4s"
        }
        let tail = length%span
        if tail != 0 {
            list += String(format:"\n#EXTINF:%d.%03d,\n%d.m4s",tail/1000,tail%1000,full)
        }
        return .playlist(final ? list+"\n#EXT-X-ENDLIST" : list)
    }

    func resource(_ name: String) -> AirResource? {
        do {
            try check()
            if let reason = origin.media.playbackLimit { throw ArchiveError(reason) }
            try refresh()
            guard length > 0 else { return nil }
            if name == "index.m3u8" { return playlist() }
            if name == "init.mp4" {
                if header == nil { _ = try segment(min(initial,count-1)) }
                return header.map { AirResource(type:"video/mp4",bytes:$0) }
            }
            guard name.hasSuffix(".m4s"), let i = Int(name.dropLast(4)), name == "\(i).m4s",
                  (0..<count).contains(i) else { return nil }
            return AirResource(type:"video/iso.segment",bytes:try segment(i))
        } catch is CancellationError {
            return nil
        } catch {
            lock.withLock { failure = error.localizedDescription; closed = true }
            return nil
        }
    }

    private func segment(_ index: Int) throws -> Data {
        if let hit = cache.first(where:{ $0.index == index }) { return hit.bytes }
        // When the next segment is available, decode and encode two in
        // one pass. Bound that work to the same 1.92 s as Archive. A lone
        // segment served near Live keeps its own encoder on later retries.
        var first = index
        var batch = 1
        if followsRecording {
            let pair = index/2
            if (pair+1)*2*span > length { singles.insert(pair) }
            if !singles.contains(pair) {
                first = 2*pair
                batch = 2
            }
        }
        let start = first*span
        // AAC overlaps adjacent packets. Warm the encoder with three
        // packets (64 ms) and supply the next frame of sound for the
        // final transform. Both handles follow the approved cuts.
        let lead = min(64,start)
        let request = start-lead..<min(available,start+span*batch+40)
        var at = 0
        let portions = ranges.compactMap { range -> Range<Int>? in
            defer { at += range.count }
            let overlap = request.clamped(to:at..<(at+range.count))
            guard !overlap.isEmpty else { return nil }
            return (range.lowerBound+overlap.lowerBound-at)..<(range.lowerBound+overlap.upperBound-at)
        }
        let source = try reader ?? origin.open(check:check)
        reader = source
        var fragment = try encode(source,portions,lead:lead,batch:batch)
        try check()
        guard header == nil || header == fragment.header else {
            throw ArchiveError("The AirPlay video format changed.")
        }
        header = fragment.header
        for i in fragment.media.indices {
            try timestamp(&fragment.media[i],index:first+i)
            cache.removeAll { $0.index == first+i }
            if cache.count == 4 { cache.removeFirst() }
            cache.append((first+i,fragment.media[i]))
        }
        return fragment.media[index-first]
    }

    // Each encoder starts at zero. Put its two decode times on one continuous
    // clock, never editing the compressed media. Only accept the known moof
    // layout emitted by our own encoder, with 64-bit decode times.
    private func timestamp(_ bytes: inout Data, index: Int) throws {
        let invalid = ArchiveError("Couldn’t time the AirPlay stream.")
        func number(_ offset: Int) -> Int {
            bytes[offset..<(offset+4)].reduce(0) { ($0 << 8) | Int($1) }
        }
        func boxes(_ bounds: Range<Int>) throws -> [(String,Range<Int>)] {
            var at = bounds.lowerBound, parts = [(String,Range<Int>)]()
            while at < bounds.upperBound {
                guard at+8 <= bounds.upperBound else { throw invalid }
                let end = at + number(at)
                guard end >= at+8, end <= bounds.upperBound else { throw invalid }
                let type = String(decoding:bytes[(at+4)..<(at+8)],as:UTF8.self)
                parts.append((type,(at+8)..<end))
                at = end
            }
            return parts
        }
        guard bytes.count >= 8, (8...bytes.count).contains(number(0)) else { throw invalid }
        var written = Set<Int>()
        for (type,body) in try boxes(8..<number(0)) {
            if type == "mfhd", body.count == 8 {
                withUnsafeBytes(of:UInt32(index+1).bigEndian) { bytes.replaceSubrange(body.suffix(4),with:$0) }
            } else if type == "traf" {
                let children = try boxes(body)
                guard let track = children.first(where:{ $0.0 == "tfhd" })?.1, track.count >= 8,
                      let time = children.first(where:{ $0.0 == "tfdt" })?.1, time.count == 12,
                      bytes[time.lowerBound] == 1 else { throw invalid }
                let id = number(track.lowerBound+4)
                let offset = index*span*(id == 1 ? 90 : 48)
                withUnsafeBytes(of:UInt64(offset).bigEndian) { bytes.replaceSubrange(time.suffix(8),with:$0) }
                written.insert(id)
            }
        }
        guard written == [1,2] else { throw invalid }
    }

    // Drain stdout concurrently with stdin. A fragment is bounded by the
    // same box and payload limits as live AirPlay.
    private func encode(_ source: MasterReader, _ portions: [Range<Int>], lead: Int,
                        batch: Int) throws -> (header:Data,media:[Data]) {
        let failed = ArchiveError("Couldn’t prepare this section for AirPlay.")
        let input = Pipe(), output = Pipe(), child = Process()
        let pipe = input.fileHandleForWriting
        guard fcntl(pipe.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else { throw failed }
        child.executableURL = try MediaTools.locate().ffmpeg
        child.arguments = AirEncoder.arguments(width:width,stereo:audio == .stereo,archive:(lead,span,batch))
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.qualityOfService = .utility
        try child.run()
        let limit = DispatchWorkItem { if child.isRunning { child.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+6,execute:limit)
        var initData: Data?, media = [Data]()
        let drain = DispatchWorkItem {
            let stream = output.fileHandleForReading
            defer { try? stream.close() }
            var result = AirFragments()
            do {
                while let data = try stream.read(upToCount:65536), !data.isEmpty {
                    try result.receive(data) { isHeader,data in
                        if isHeader { initData = data }
                        else if media.count < batch { media.append(data) }
                        else { throw failed }
                    }
                }
            } catch { media = [] }
        }
        DispatchQueue.global(qos:.utility).async(execute:drain)
        defer {
            limit.cancel()
            try? pipe.close()
            if child.isRunning { child.terminate() }
        }
        try pipe.write(contentsOf:PALTransport.progressiveHeader)
        try source.fields(portions,sound:true,joins:joins,check:check) { field in
            if (lead..<(span*batch+lead)).contains(field.timeMS) {
                try pipe.write(contentsOf:PALTransport.prefix(video:true,ms:field.timeMS,bytes:field.pixels.count))
                try pipe.write(contentsOf:field.pixels)
            }
            try pipe.write(contentsOf:PALTransport.prefix(video:false,ms:field.timeMS,bytes:field.sound.count))
            try pipe.write(contentsOf:field.sound)
        }
        try pipe.close()
        guard drain.wait(timeout:.now()+6) == .success else { throw failed }
        while child.isRunning { try check(); usleep(1_000) }
        guard child.terminationStatus == 0, let initData, media.count == batch else { throw failed }
        return (initData,media)
    }
}
