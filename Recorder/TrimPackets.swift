// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import Darwin

// Each range refers to a packet's decoded UYVY or stereo PCM payload.
// An intact part only needs new journal times when a cut precedes it.
struct TrimPacket {
    let index: Int
    let time: Int
    let bytes: Range<Int>
}

struct TrimPiece {
    let part: SegmentInfo
    let rows: [PacketInfo]
    let packets: [TrimPacket]
    let start: Int
    let shift: Int?
    let hasBothTracks: Bool
}

// Use the same rounding and continuous audio clock as ReviewGrid. Keep
// every received picture on a retained tick, even if two share that tick.
struct TrimPacketClock {
    let timeline: PermanentTimeline
    private var prior: PacketInfo?
    private var lastPicture: (time:Int,complete:Bool)?
    private var nextSample: Int?
    private var lastAudio = -1
    private var outputSample: Int?
    private var holds = [Int]()
    private var outputHolds = [Int]()
    private var span = 0

    init(_ timeline: PermanentTimeline) { self.timeline = timeline }

    private var timingError: ArchiveError {
        ArchiveError("The cut crosses a gap or a picture timing adjustment. Move the cut by one frame and try again.")
    }

    mutating func finish() throws {
        guard holds == outputHolds else { throw timingError }
    }

    mutating func piece(_ part: SegmentInfo, rows: [PacketInfo]) throws -> TrimPiece? {
        var kept = [TrimPacket]()
        var picture = false, sound = false
        let map = timeline.map
        for (i,p) in rows.enumerated() {
            if p.video {
                let grid = (p.sessionMS+19)/40*40
                if let prior, ReviewGrid.holds(prior,until:p), let at = map.editedMS(at:grid-40) {
                    holds.append(at)
                }
                prior = p
                guard let at = map.editedMS(at:grid) else { continue }
                // A frame centred just outside a retained edge still belongs
                // to the first or last tick. Keep the whole pair of fields.
                let ms = max(0,min(at+(p.sessionMS-grid),timeline.length-40))
                guard (ms+19)/40*40 == at else { throw timingError }
                if let last = lastPicture {
                    guard last.time < ms else { throw timingError }
                    if last.complete && p.complete && ms-last.time == 41 && (last.time+19)/40 == at/40-2 {
                        outputHolds.append(at-40)
                    }
                }
                lastPicture = (ms,p.complete)
                kept.append(TrimPacket(index:i,time:ms,bytes:0..<p.length))
                picture = true
            } else {
                var start = p.sessionMS*48
                if let expected = nextSample {
                    if abs(expected-start) <= 48 { start = expected }
                    guard start >= expected else { throw timingError }
                }
                let end = start+p.length/4
                nextSample = end
                while span < map.spans.count && map.spans[span].source.upperBound*48 <= start { span += 1 }
                var j = span
                while j < map.spans.count && map.spans[j].source.lowerBound*48 < end {
                    let s = map.spans[j], shift = s.source.lowerBound-s.edited.lowerBound
                    let a = max(s.source.lowerBound*48,start)
                    // The native tail can end a fraction of a millisecond
                    // past its rounded length. Keep that last sample too.
                    let b = s.source.upperBound == map.sourceLength ? end : min(s.source.upperBound*48,end)
                    guard b > a else { throw timingError }
                    let desired = a-shift*48
                    var ms = a == start ? p.sessionMS-shift : desired/48
                    if ms < 0 || lastAudio >= ms { ms = max(0,lastAudio+1) }
                    if s.source.upperBound < map.sourceLength && b == s.source.upperBound*48 {
                        ms = s.edited.upperBound-(b-a+24)/48
                    }
                    var actual = ms*48
                    if let expected = outputSample, abs(expected-actual) <= 48 { actual = expected }
                    guard ms > lastAudio, actual == desired else { throw timingError }
                    lastAudio = ms
                    outputSample = actual+(b-a)
                    kept.append(TrimPacket(index:i,time:ms,bytes:(a-start)*4..<(b-start)*4))
                    sound = true
                    j += 1
                }
            }
        }
        guard let start = kept.map(\.time).min() else { return nil }
        let whole = kept.count == rows.count && kept.enumerated().allSatisfy { i,packet in
            packet.index == i && packet.time-start == rows[i].pts && packet.bytes == 0..<rows[i].length
        }
        return TrimPiece(part:part,rows:rows,packets:kept,start:start,
                         shift:whole ? part.startMS-start : nil,hasBothTracks:picture && sound)
    }
}

enum TrimFiles {
    static func clone(_ source: URL, to target: URL) throws {
        guard RecordingFolder.regular(source), clonefile(source.path,target.path,UInt32(CLONE_NOFOLLOW)) == 0 else {
            throw ArchiveError("This drive couldn’t share the kept files. Use a local APFS drive with enough free space for the cut.")
        }
    }

    // Keep ownership of the destination descriptor throughout the copy.
    // The part and log readers check the new bytes against the original
    // checksums before either version can be selected for cleanup.
    static func keep(_ source: URL, to target: URL, copying: Bool, check: () throws -> Void) throws {
        guard copying else { return try clone(source,to:target) }
        try check()
        let stamp = try TrimStamp(source)
        let fd = open(source.path,O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw PermanentTrim.changed }
        let input = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, TrimIdentity(info) == stamp.id,
              info.st_size == stamp.size else { throw PermanentTrim.changed }
        guard try LocalStore.free(target.deletingLastPathComponent()) > stamp.size + 64_000_000 else {
            throw PermanentTrim.space
        }
        let file = try LocalStore.writer(target)
        defer { try? file.close() }
        var left = stamp.size
        while left > 0 {
            try check()
            guard let block = try input.read(upToCount:Int(min(left,1<<20))), !block.isEmpty else {
                throw PermanentTrim.changed
            }
            try file.write(contentsOf:block)
            left -= Int64(block.count)
        }
        try file.synchronize()
        try file.close()
        guard try TrimStamp(source) == stamp, try TrimStamp(target).size == stamp.size else { throw PermanentTrim.changed }
    }

    // The compressed packets use part-relative time. Reuse them without
    // touching their bytes, and translate only the session clock.
    static func reuse(_ piece: TrimPiece, shift: Int, id: Int, from folder: URL, to output: URL,
                      timeline: PermanentTimeline, copying: Bool, check: () throws -> Void = {}) throws -> SegmentInfo {
        var part = piece.part
        let original = SegmentPaths(folder,part)
        part.slice = nil
        part.id = id
        part.startMS -= shift
        part.endMS -= shift
        part.events = timeline.events(part.events)
        if let first = part.audioLimits?.left.firstMS { part.audioLimits?.left.firstMS = first-shift }
        if let first = part.audioLimits?.right.firstMS { part.audioLimits?.right.firstMS = first-shift }
        let paths = SegmentPaths(output,part)
        if piece.part.slice != nil {
            let file = try LocalStore.writer(paths.master)
            let movie = try MasterMap.open(original.master)
            try MasterMap.extract(original,part:piece.part,movie:movie,to:file,check:check)
            try file.synchronize()
            try file.close()
            guard chmod(paths.master.path,0o400) == 0 else { throw PermanentTrim.changed }
        } else {
            try keep(original.master,to:paths.master,copying:copying,check:check)
            if copying, chmod(paths.master.path,0o400) != 0 { throw PermanentTrim.changed }
        }
        if shift == 0 {
            try keep(original.journal,to:paths.journal,copying:copying,check:check)
        } else {
            var bytes = Data(PacketInfo.header.utf8)
            for row in piece.rows {
                let kind = row.video ? "v" : "a"
                bytes.append(contentsOf:"\(kind),\(row.host),\(row.sessionMS-shift),\(row.pts),\(row.length),\(row.complete ? 1 : 0),\(row.offset)\n".utf8)
            }
            var hash = SHA256()
            hash.update(data:bytes)
            part.indexSHA256 = LocalStore.digest(hash)
            try LocalStore.save(bytes,to:paths.journal)
        }
        try LocalStore.json(part,at:paths.index)
        return part
    }

    // Only decode the parts that contain both retained and removed bytes.
    // Hash the full decode against the recorder, then verify the shorter
    // file against the exact payloads submitted to the lossless writer.
    static func shorten(_ pieces: [TrimPiece], id: Int, from folder: URL, to output: URL,
                        timeline: PermanentTimeline, tools: MediaTools, job: ReviewJob) throws -> SegmentInfo {
        guard let start = pieces.map(\.start).min() else { throw ArchiveError("The cut would remove every packet.") }
        let writer = try SegmentWriter(folder:output,id:id,start:start)
        for piece in pieces {
            var video = SHA256(), audio = SHA256(), source = 0, target = 0
            let files = SegmentPaths(folder,piece.part)
            try job.decodeRows(piece.rows,part:piece.part,paths:files,tools:tools) { row,data in
                if row.video { video.update(data:data) } else { audio.update(data:data) }
                while target < piece.packets.count && piece.packets[target].index == source {
                    let keep = piece.packets[target]
                    let a = data.startIndex+keep.bytes.lowerBound
                    let payload = data.subdata(in:a..<(a+keep.bytes.count))
                    let block = IncomingBlock(video:row.video,hostNS:row.host,payload:payload,intact:row.complete)
                    try writer.write(TimestampedBlock(source:block,ms:keep.time))
                    target += 1
                }
                source += 1
            }
            guard target == piece.packets.count, LocalStore.digest(video) == piece.part.pictureSHA256,
                  LocalStore.digest(audio) == piece.part.soundSHA256 else {
                throw ArchiveError("The original picture or sound failed its check at \(piece.part.stem).")
            }
        }
        var part = try writer.finish()
        guard part.videoFrames > 0, part.soundFrames > 0, part.valid(id:id) else {
            throw ArchiveError("The cut would leave a part without picture or sound. Try a nearby frame.")
        }
        for piece in pieces {
            for event in timeline.events(piece.part.events) where !part.events.contains(event) { part.events.append(event) }
        }
        try job.check()
        let sealed = try tools.finalize(part,folder:output,keepingFree:32_000_000)
        try FileManager.default.removeItem(at:SegmentPaths(output,sealed).staging)
        return sealed
    }
}
