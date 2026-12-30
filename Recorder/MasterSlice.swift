// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation

// A stream copy keeps the payload of each FFV1 and PCM packet, but can
// change their interleaving, Matroska headers and time base offsets. Keep
// only the original framing and the location of each payload. The original
// master SHA-256 remains the authority for every independently seekable part.
enum MasterMap {
    private static let magic = Data("TSM1".utf8)
    private static let invalid = ArchiveError("The MKV or its packet index changed. Check the complete Capture folder.")
    private static let limit = 16 * 1024 * 1024

    static func digest(_ data: Data) -> String {
        var hash = SHA256()
        hash.update(data:data)
        return LocalStore.digest(hash)
    }

    static func open(_ url: URL) throws -> FileHandle {
        let fd = Darwin.open(url.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw invalid }
        let input = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        _ = try MediaStamp(url,handle:input)
        return input
    }

    // The part files are normally 15 seconds. Bound both the amount of
    // framing and the reconstructed length before reading any payload.
    private static func budget(_ part: SegmentInfo) -> Int {
        min(limit,65_536 + 96 * (part.videoFrames + part.audioPackets))
    }

    private static func walk(_ paths: SegmentPaths, part: SegmentInfo,
                             packet: (Data,Range<UInt64>) throws -> Void) throws -> Data {
        guard let slice = part.slice, (1...MasterSlice.maximumBytes).contains(slice.bytes) else { throw invalid }
        let map = try LocalStore.readIndex(paths.packetMap,limit:budget(part))
        guard map.starts(with:magic), digest(map) == slice.mapSHA256 else { throw invalid }
        var i = magic.count, total = 0, pictures = 0
        for _ in 0..<(part.videoFrames + part.audioPackets) {
            guard map.count-i >= 16 else { throw invalid }
            let (offset,length,prefix) = map.withUnsafeBytes { bytes in
                (UInt64(bigEndian:bytes.loadUnaligned(fromByteOffset:i,as:UInt64.self)),
                 Int(UInt32(bigEndian:bytes.loadUnaligned(fromByteOffset:i+8,as:UInt32.self))),
                 Int(UInt32(bigEndian:bytes.loadUnaligned(fromByteOffset:i+12,as:UInt32.self))))
            }
            i += 16
            total += prefix+length
            guard offset > 0, offset < 1<<44, (1...16_777_216).contains(length), total <= slice.bytes,
                  prefix >= 4, prefix <= map.count-i, map[i+prefix-4] == 0x81 || map[i+prefix-4] == 0x82,
                  map[i+prefix-1] & 6 == 0 else { throw invalid }
            if map[i+prefix-4] == 0x81 { pictures += 1 }
            try packet(map[i..<(i+prefix)],offset..<(offset+UInt64(length)))
            i += prefix
        }
        guard pictures == part.videoFrames, total + map.count-i == slice.bytes else { throw invalid }
        return map[i...]
    }

    // Hash-only verification and materialization use exactly the same bytes.
    // Reuse a modest buffer. A scrub or cancellation never reads the rest
    // of the movie, and the entire tape is never assembled in memory.
    static func extract(_ paths: SegmentPaths, part: SegmentInfo, movie: FileHandle,
                        to output: FileHandle? = nil, check: () throws -> Void) throws {
        var hash = SHA256()
        var buffer = Data()
        let capacity = 1 << 20
        buffer.reserveCapacity(capacity)
        func flush() throws {
            hash.update(data:buffer)
            try output?.write(contentsOf:buffer)
            buffer.removeAll(keepingCapacity:true)
        }
        let tail = try walk(paths,part:part) { prefix,span in
            try check()
            buffer.append(prefix)
            var cursor = span.lowerBound
            while cursor < span.upperBound {
                if buffer.count >= capacity { try flush() }
                let length = min(capacity-buffer.count,Int(span.upperBound-cursor))
                let start = buffer.count
                buffer.count += length
                let n = buffer.withUnsafeMutableBytes { region in
                    pread(movie.fileDescriptor,region.baseAddress!.advanced(by:start),length,off_t(cursor))
                }
                if n < 0 && errno == EINTR { buffer.count = start; continue }
                guard n > 0 else { throw invalid }
                buffer.count = start+n
                cursor += UInt64(n)
            }
        }
        buffer.append(tail)
        try flush()
        guard LocalStore.digest(hash) == part.masterSHA256 else { throw invalid }
    }

    // Two tracks can cross a part boundary in different orders. Split each
    // independently by the verified frame and packet counts, then match the
    // original container order. Only a small window of maps can be in flight.
    private struct Ranges {
        var video = [Range<UInt64>]()
        var audio = [Range<UInt64>]()
    }

    static func index(_ parts: [SegmentInfo], from source: URL, to output: URL,
                      check: () throws -> Void, progress: (Int) -> Void) throws -> [SegmentInfo] {
        let url = output.appendingPathComponent(RecordingMaster.filename)
        let movie = try open(url)
        let stamp = try MediaStamp(url,handle:movie)
        var video = 0, audio = 0, next = 0
        var waiting = [Int:Ranges]()
        var result = parts
        try MatroskaChapters.packets(movie,checkSeeks:true,check:check) { picture,span in
            let i = picture ? video : audio
            guard parts.indices.contains(i), i >= next, i-next <= 2 else { throw invalid }
            let part = parts[i]
            if picture {
                waiting[i,default:Ranges()].video.append(span)
                if waiting[i]?.video.count == part.videoFrames { video += 1 }
            } else {
                waiting[i,default:Ranges()].audio.append(span)
                if waiting[i]?.audio.count == part.audioPackets { audio += 1 }
            }
            while next < min(video,audio) {
                guard let spans = waiting.removeValue(forKey:next) else { throw invalid }
                try autoreleasepool {
                    let part = parts[next]
                    let paths = SegmentPaths(output,part)
                    result[next].slice = try writeMap(part,source:source,target:paths.packetMap,spans:spans,check:check)
                    try extract(paths,part:result[next],movie:movie,check:check)
                }
                next += 1
                progress(next)
            }
        }
        guard next == parts.count, waiting.isEmpty, try MediaStamp(url) == stamp else { throw invalid }
        return result
    }

    private static func writeMap(_ part: SegmentInfo, source: URL, target: URL, spans: Ranges,
                                 check: () throws -> Void) throws -> MasterSlice {
        let paths = SegmentPaths(source,part)
        var map = magic, vi = 0, ai = 0
        let bound = budget(part)
        func record(_ prefix: Data, _ range: Range<UInt64>) throws {
            try check()
            guard prefix.count >= 4, map.count+16+prefix.count <= bound else { throw invalid }
            let span: Range<UInt64>
            if prefix[prefix.endIndex-4] == 0x81 {
                guard spans.video.indices.contains(vi) else { throw invalid }
                span = spans.video[vi]
                vi += 1
            } else {
                guard spans.audio.indices.contains(ai) else { throw invalid }
                span = spans.audio[ai]
                ai += 1
            }
            guard range.count == span.count, span.count <= 16_777_216 else { throw invalid }
            withUnsafeBytes(of:span.lowerBound.bigEndian) { map.append(contentsOf:$0) }
            withUnsafeBytes(of:UInt32(span.count).bigEndian) { map.append(contentsOf:$0) }
            withUnsafeBytes(of:UInt32(prefix.count).bigEndian) { map.append(contentsOf:$0) }
            map.append(prefix)
        }
        let size: Int64
        if let prior = part.slice {
            // Updating chapters moves every packet. Keep the original framing
            // and replace *all* references, including those after the last edit.
            size = prior.bytes
            map.append(try walk(paths,part:part,packet:record))
        } else {
            let input = try open(paths.master)
            size = try MediaStamp(paths.master,handle:input).bytes
            guard size <= MasterSlice.maximumBytes else { throw invalid }
            var last: UInt64 = 0
            func framing(to end: UInt64) throws -> Data {
                guard end >= last, end-last <= bound-map.count else { throw invalid }
                if end == last { return Data() }
                try input.seek(toOffset:last)
                guard let data = try input.read(upToCount:Int(end-last)), data.count == end-last else { throw invalid }
                return data
            }
            try MatroskaChapters.packets(input,checkSeeks:false,check:check) { _,payload in
                try record(framing(to:payload.lowerBound),payload)
                last = payload.upperBound
            }
            map.append(try framing(to:UInt64(size)))
        }
        guard vi == spans.video.count, ai == spans.audio.count, map.count <= bound else { throw invalid }
        try LocalStore.stage(map,at:target)
        return MasterSlice(bytes:size,mapSHA256:digest(map))
    }
}

extension RecordingMaster {
    func verify(in folder: URL, progress: (Int) -> Void = { _ in }, check: () throws -> Void = {}) throws {
        let path = folder.appendingPathComponent(Self.filename)
        let file = try MasterMap.open(path)
        let stamp = try MediaStamp(path,handle:file)
        guard stamp.bytes == bytes, try LocalStore.hash(file,reporting:bytes,progress:progress,check:check) == sha256,
              try MediaStamp(path) == stamp else {
            throw ArchiveError("The consolidated MKV changed. Check the original recording folder.")
        }
    }
}
