// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import Darwin

struct IncomingBlock {
    var video: Bool
    var hostNS: UInt64
    var payload: Data
    var intact: Bool
    var durationNS: UInt64 {
        video ? PALTransport.frameNS : UInt64(payload.count / 4) * 1_000_000_000 / 48_000
    }
    var estimatedStart: UInt64 { hostNS > durationNS ? hostNS-durationNS : 0 }
}

struct TimestampedBlock {
    let source: IncomingBlock
    let ms: Int
    var end: Int { ms + Int((source.durationNS+500_000)/1_000_000) }
    var event: ArchiveEvent?
}

// A sampling oscillator may differ a little from the Mac's clock. Over a
// three-hour recording even 60 ppm would move a track 648 ms, far beyond our
// packet queue. Use PCM sample count as the session reference. Estimate its
// phase from one-second medians, independently of short USB delivery jitter.
// Steer timestamps, never the received pixels or samples.
struct ClockEvidence: Codable, Equatable {
    var audioOffsetMS = 0
    var largestOffsetMS = 0
    var videoOffsetMS = 0
    var videoSteps = 0
    var batchedAudio = 0
    var firstStepMS: Int?
    var description: String {
        "PCM clock relative to USB arrival · \(audioOffsetMS) ms at the last check, \(largestOffsetMS) ms largest absolute offset. Picture timing · \(videoSteps) adjustments of 1 ms, \(videoOffsetMS) ms net. Late sound packets consistent with batching · \(batchedAudio). These are clock estimates. Check lip sync separately."
    }
    var valid: Bool {
        let bound = 3_000_000
        return (-bound...bound).contains(audioOffsetMS) && (0...bound).contains(largestOffsetMS) &&
            abs(audioOffsetMS) <= largestOffsetMS && (0...bound).contains(videoSteps) &&
            (-videoSteps...videoSteps).contains(videoOffsetMS) && batchedAudio >= 0 &&
            (firstStepMS.map(ArchiveSession.times.contains) ?? true)
    }
}

private struct PhaseWindow {
    private var start: Int64?
    private var offsets = [Int64]()
    mutating func reset() { start = nil; offsets.removeAll(keepingCapacity:true) }
    mutating func step(_ error: Int64, host: Int64, deadband: Int64) -> Int64 {
        if start == nil { start = host }
        if offsets.count < 256 { offsets.append(error) }
        guard let start, host-start >= 1_000_000_000 else { return 0 }
        defer { reset() }
        guard host-start < 2_000_000_000, offsets.count >= 12 else { return 0 }
        let median = offsets.sorted()[offsets.count/2]
        guard abs(median) > deadband else { return 0 }
        return median > 0 ? 1_000_000 : -1_000_000
    }
}

struct InputClock {
    let origin: UInt64
    // Keep source host stamps unchanged in the journal. Only an explicit
    // Pause on the Mac rebases the output clock. USB loss still leaves a gap.
    private(set) var pausedNS: UInt64 = 0
    var timeOrigin: UInt64 { origin + pausedNS }
    private var videoNS: Int64?
    private var audioNS: Int64?
    private var lastVideo = -1
    private var lastAudio = -1
    private var audioRemainder: Int64 = 0
    private var audioPhase = PhaseWindow()
    private var videoPhase = PhaseWindow()
    private(set) var evidence = ClockEvidence()

    init(origin: UInt64) { self.origin = origin }

    mutating func join(at ms: Int, firstNS: UInt64) {
        let elapsed = UInt64(ms)*1_000_000
        if firstNS >= origin && firstNS-origin >= elapsed {
            pausedNS = max(pausedNS,firstNS-origin-elapsed)
        }
        videoNS = nil
        audioNS = nil
        audioRemainder = 0
        evidence.audioOffsetMS = 0
        videoPhase.reset()
        audioPhase.reset()
    }

    // Treat USB delivery as an estimate of block end. Derive PAL and PCM
    // positions from the actual received counts between large discrepancies.
    // Preserve each arrival in the CSV so the estimate can be revised later.
    mutating func time(_ block: IncomingBlock, following: ArraySlice<IncomingBlock> = []) -> TimestampedBlock {
        let origin = timeOrigin
        let v = block.video
        var host = Int64(max(origin,block.estimatedStart) - origin)
        let phase = Int64(evidence.audioOffsetMS)*1_000_000
        // A late burst must not insert the same host stall as a permanent
        // audio gap. Only look back from subsequent PCM received within the
        // small input window. A sustained hole remains in the timestamps.
        if !v, let expected = audioNS, host+phase-expected > 16_000_000 {
            var elapsed = Int64(block.durationNS)
            let original = host
            for other in following where !other.video {
                let earliest = Int64(max(origin,other.estimatedStart)-origin) - elapsed
                host = min(host,max(0,earliest))
                elapsed += Int64(other.durationNS)
            }
            if original-host >= 4_000_000 { evidence.batchedAudio += 1 }
            else { host = original }
        }
        let arrival = max(0,host + phase)
        let expected = (v ? videoNS : audioNS) ?? arrival
        let error = arrival - expected
        var event: ArchiveEvent?
        var ns = expected
        if error > 16_000_000 {
            ns = arrival
            if v { videoPhase.reset() } else { audioPhase.reset() }
            event = ArchiveEvent(atMS: Int(expected/1_000_000),throughMS:Int(arrival/1_000_000),
                                 track:v ? "Video" : "Audio",reason:"Late delivery or gap of about " + String(error/1_000_000) + " ms")
        } else if v && error < -16_000_000 {
            ns = max(arrival, Int64(lastVideo+1)*1_000_000)
            videoPhase.reset()
            event = ArchiveEvent(atMS: Int(ns/1_000_000),track:"Video",reason:"Short frame interval or USB batching")
        } else if v {
            // Independent video and sound clocks can also diverge. Adjust
            // by at most 1 ms per second, keeping nearby fields together.
            let step = videoPhase.step(error,host:host,deadband:4_000_000)
            if step != 0 {
                ns += step
                evidence.videoOffsetMS += Int(step/1_000_000)
                evidence.videoSteps += 1
                if evidence.firstStepMS == nil { evidence.firstStepMS = Int(ns/1_000_000) }
            }
        } else {
            let step = audioPhase.step(-error,host:host,deadband:1_500_000)
            if step != 0 {
                evidence.audioOffsetMS += Int(step/1_000_000)
                evidence.largestOffsetMS = max(evidence.largestOffsetMS,abs(evidence.audioOffsetMS))
                if evidence.firstStepMS == nil { evidence.firstStepMS = Int(ns/1_000_000) }
            }
        }
        let raw = Int((ns+500_000)/1_000_000)
        let ms = max(raw,(v ? lastVideo : lastAudio)+1)
        if v {
            lastVideo = ms
            videoNS = ns + 40_000_000
        } else {
            lastAudio = ms
            let numerator = Int64(block.payload.count/4)*1_000_000_000 + audioRemainder
            audioNS = ns + numerator / 48_000
            audioRemainder = numerator % 48_000
        }
        return TimestampedBlock(source:block,ms:ms,event:event)
    }
}

// Both the recorder and accelerated clock tests use this bounded queue.
// The first window estimates the time origin and distinguishes a late
// burst from loss. The second interleaves tracks by presentation time.
struct PacketTimeline {
    private var waiting = [IncomingBlock]()
    private var ordered = [TimestampedBlock]()
    private(set) var clock: InputClock?
    private(set) var latestMS = 0
    private var resumeAtNextPacket = false
    mutating func joinAfterPause() {
        // The writer drains both track queues and seals the last part first.
        precondition(pendingCount == 0)
        resumeAtNextPacket = clock != nil
    }
    var pendingCount: Int { waiting.count + ordered.count }

    func containsFrame(host: UInt64) -> Bool {
        waiting.contains { $0.video && $0.hostNS == host } ||
            ordered.contains { $0.source.video && $0.source.hostNS == host }
    }

    mutating func append(_ packet: IncomingBlock) { waiting.append(packet) }

    mutating func next(draining: Bool = false) -> TimestampedBlock? {
        while true {
            if let block = ordered.first, block.ms + 100 <= latestMS || ordered.count > 48 {
                return ordered.removeFirst()
            }
            guard let first = waiting.first, let last = waiting.last else {
                return draining && !ordered.isEmpty ? ordered.removeFirst() : nil
            }
            guard draining || waiting.count >= 40 || last.hostNS >= first.hostNS &+ 80_000_000 else { return nil }
            if clock == nil { clock = InputClock(origin:waiting.map(\.estimatedStart).min()!) }
            if resumeAtNextPacket {
                clock?.join(at:latestMS,firstNS:waiting.map(\.estimatedStart).min()!)
                resumeAtNextPacket = false
            }
            let block = clock!.time(first,following:waiting.dropFirst())
            waiting.removeFirst()
            latestMS = max(latestMS,block.end)
            let i = ordered.lastIndex { $0.ms <= block.ms }.map { $0+1 } ?? 0
            ordered.insert(block,at:i)
        }
    }
}

struct PacketInfo {
    static let header = "track,host_ns,session_ms,part_ms,bytes,complete,payload_offset\n"
    let video: Bool
    let host: UInt64
    let sessionMS: Int
    let pts: Int
    let length: Int
    let complete: Bool
    let offset: UInt64
    var end: UInt64 { offset + UInt64(length) }

    var row: String {
        [video ? "v" : "a",String(host),String(sessionMS),String(pts),String(length),
         complete ? "1" : "0",String(offset)].joined(separator:",") + "\n"
    }
    init(_ block: TimestampedBlock, start: Int, offset: UInt64) {
        video = block.source.video; host = block.source.hostNS
        sessionMS = block.ms; pts = block.ms-start; length = block.source.payload.count
        complete = block.source.intact; self.offset = offset
    }
    init?(_ line: Substring) {
        let c = line.split(separator:",",omittingEmptySubsequences:false)
        guard c.count == 7, c[0] == "a" || c[0] == "v", let h = UInt64(c[1]),
              let ms = Int(c[2]), let p = Int(c[3]), let size = Int(c[4]),
              c[5] == "1" || c[5] == "0", let at = UInt64(c[6]),
              ms >= p, p >= 0, p <= 600_000, ArchiveSession.times.contains(ms), size > 0, size <= PALTransport.videoSize,
              at <= UInt64(Int64.max), (c[0] == "v" ? size == PALTransport.videoSize : size % 4 == 0) else { return nil }
        video = c[0] == "v"; host = h; sessionMS = ms; pts = p
        length = size; complete = c[5] == "1"; offset = at
    }

    static func checkedRows(_ url: URL, part: SegmentInfo) throws -> [PacketInfo] {
        try checkedRows(LocalStore.readIndex(url,limit:8*1024*1024),part:part)
    }
    static func checkedRows(_ data: Data, part: SegmentInfo) throws -> [PacketInfo] {
        var digest = SHA256()
        digest.update(data:data)
        guard LocalStore.digest(digest) == part.indexSHA256,
              let text = String(data:data,encoding:.utf8), text.hasPrefix(header), text.last == "\n" else {
            throw ArchiveError("The packet index has changed.")
        }
        var rows = [PacketInfo]()
        var next = UInt64(PALTransport.header.count)
        var video = 0, pcm = 0, damaged = 0, lastVideo = -1, lastAudio = -1, endMS = part.startMS
        let failure = ArchiveError("The packet index and the recorded totals disagree for " + part.stem + ".")
        for line in text.split(separator:"\n").dropFirst() {
            guard let p = PacketInfo(line), p.sessionMS-p.pts == part.startMS,
                  p.sessionMS > (p.video ? lastVideo : lastAudio), p.sessionMS <= part.endMS else { throw failure }
            let prefix = PALTransport.prefix(video:p.video,ms:p.pts,bytes:p.length)
            guard next + UInt64(prefix.count) == p.offset else { throw failure }
            next = p.end
            if p.video {
                video += 1
                if !p.complete { damaged += 1 }
                lastVideo = p.sessionMS
                endMS = max(endMS,p.sessionMS+40)
            } else {
                pcm += p.length/4
                lastAudio = p.sessionMS
                endMS = max(endMS,p.sessionMS+(p.length/4+24)/48)
            }
            rows.append(p)
        }
        guard rows.count == part.videoFrames+part.audioPackets, video == part.videoFrames, pcm == part.soundFrames,
              next == part.bytes, endMS == part.endMS, damaged == part.damaged else { throw failure }
        return rows
    }
}

struct SegmentPaths {
    let folder: URL
    let stem: String
    let master: URL
    init(_ root: URL, _ part: SegmentInfo) {
        folder = root
        stem = part.stem
        master = root.appendingPathComponent(part.file)
    }
    var staging: URL { folder.appendingPathComponent(stem + ".incoming.mkv") }
    var journal: URL { folder.appendingPathComponent(stem + ".csv") }
    var index: URL { folder.appendingPathComponent(stem + ".json") }
}

final class SegmentWriter {
    private let raw: FileHandle
    private let index: FileHandle
    private let paths: SegmentPaths
    private var video = SHA256(), audio = SHA256(), journal = SHA256()
    private var limits = AudioLimits()
    private var lastSync: Int
    private(set) var part: SegmentInfo

    init(folder: URL, id: Int, start: Int) throws {
        part = SegmentInfo(id:id,startMS:start,endMS:start)
        lastSync = start
        paths = SegmentPaths(folder,part)
        raw = try LocalStore.writer(paths.staging)
        index = try LocalStore.writer(paths.journal)
        try raw.write(contentsOf:PALTransport.header)
        part.bytes = UInt64(PALTransport.header.count)
        let header = Data(PacketInfo.header.utf8)
        try index.write(contentsOf:header)
        journal.update(data:header)
        part.spool = SpoolIdentity(raw,journalBytes:header.count)
    }

    // Snapshot the running digest. No flush, disk read or new media.
    var written: SegmentInfo? {
        guard part.videoFrames + part.audioPackets > 0 else { return nil }
        var copy = part
        copy.indexSHA256 = LocalStore.digest(journal)
        return copy
    }

    func write(_ block: TimestampedBlock) throws {
        let b = block.source
        guard block.ms >= part.startMS, !b.payload.isEmpty,
              b.video ? b.payload.count == PALTransport.videoSize :
              (b.payload.count % 4 == 0 && b.payload.count <= PALTransport.videoSize) else {
            throw ArchiveError("Unexpected packet size or timestamp. Pending data was retained.")
        }
        let header = PALTransport.prefix(video:b.video,ms:block.ms-part.startMS,bytes:b.payload.count)
        let entry = PacketInfo(block,start:part.startMS,offset:part.bytes+UInt64(header.count))
        let line = Data(entry.row.utf8)
        try raw.write(contentsOf:header)
        try raw.write(contentsOf:b.payload)
        try index.write(contentsOf:line)
        journal.update(data:line)
        part.spool?.journalBytes += line.count
        part.endMS = max(part.endMS,block.end)
        part.bytes = entry.end
        if b.video {
            video.update(data:b.payload)
            part.videoFrames += 1
            if !b.intact {
                part.damaged += 1
                if part.events.last?.reason == "Incomplete frame",
                   let t = part.events.last?.throughMS, t == block.ms {
                    let i = part.events.count-1
                    part.events[i].throughMS = block.end
                } else {
                    part.events.append(ArchiveEvent(atMS:block.ms,throughMS:block.end,track:"Video",reason:"Incomplete frame",uncertain:false))
                }
            }
        } else {
            audio.update(data:b.payload)
            limits.add(b.payload,packetMS:block.ms)
            part.soundFrames += b.payload.count/4
            part.audioPackets += 1
        }
        if let event = block.event { part.events.append(event) }
        if block.ms - lastSync >= 2000 {
            try raw.synchronize()
            try index.synchronize()
            lastSync = block.ms
        }
    }

    func finish() throws -> SegmentInfo {
        try raw.synchronize(); try index.synchronize()
        try raw.close(); try index.close()
        part.pictureSHA256 = LocalStore.digest(video)
        part.soundSHA256 = LocalStore.digest(audio)
        if part.soundFrames > 0 { part.audioLimits = limits }
        part.indexSHA256 = LocalStore.digest(journal)
        if part.videoFrames == 0 || part.soundFrames == 0 {
            part.events.append(ArchiveEvent(atMS:part.startMS,throughMS:part.endMS,
                track:part.videoFrames == 0 ? "Video" : "Audio",reason:"No packets in this part",uncertain:false))
        }
        try LocalStore.json(part, at:paths.index)
        return part
    }
}
