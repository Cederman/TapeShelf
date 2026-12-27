// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin
import Synchronization

// The live stream is a disposable derivative. It shares the input clock,
// never the recorder's queue, raw files, working directory or child processes.
struct AirResource: Sendable {
    let type: String
    let bytes: Data
    static func playlist(_ body: String) -> Self {
        Self(type:"application/vnd.apple.mpegurl",bytes:Data((body+"\n").utf8))
    }
}

// Split the fragmented MP4 from our own encoder on complete ISO boxes.
// Each video IDR starts a new moof, with audio in the same fragment.
struct AirFragments {
    private var bytes = Data()
    private var header = Data()
    private var chunk = Data()
    private var ready = false
    mutating func receive(_ data: Data, append: (Bool,Data) throws -> Void) throws {
        bytes.append(data)
        let limit = 3*1024*1024
        while bytes.count >= 8 {
            let start = bytes.startIndex
            let length = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard length >= 8, length <= limit else { throw ArchiveError("Invalid live fragment size.") }
            guard length <= bytes.count else { return }
            let name = String(decoding:bytes[(start+4)..<(start+8)],as:UTF8.self)
            let box = bytes.prefix(length)
            switch name {
            case "ftyp","free":
                guard !ready, header.count+length < 262144 else { throw ArchiveError("Unexpected live header.") }
                header.append(box)
            case "moov":
                guard !ready, !header.isEmpty, header.count+length < 262144 else { throw ArchiveError("Invalid live header.") }
                header.append(box)
                try append(true,header)
                ready = true
                header = Data()
            case "moof":
                guard ready, chunk.isEmpty else { throw ArchiveError("Live fragment missing picture or sound.") }
                chunk = Data(box)
            case "mdat":
                guard ready, !chunk.isEmpty, chunk.count+length <= limit else { throw ArchiveError("Incomplete live fragment.") }
                chunk.append(box)
                try append(false,chunk)
                chunk = Data()
            default: throw ArchiveError("Unexpected live video structure.")
            }
            // Data.removeFirst can leave the consumed prefix in the growing
            // allocation. Retain only the unparsed tail, even when every
            // read straddles the next box. The selected bytes are now at 0.
            bytes = length == bytes.count ? Data() : bytes.subdata(in:(start+length)..<bytes.endIndex)
        }
    }
}

// The only resources available to the route are two playlists, initialization
// and a short ring of multiplexed segments. No projection onto the filesystem.
final class AirWindow: @unchecked Sendable {
    private let lock = NSLock()
    private var header: Data?
    private var codec = ""
    private var ring = [Data]()
    private var total = 0
    private var startDate: Date?
    // Access only while holding lock, like the segment window.
    private let formatter: ISO8601DateFormatter = {
        let value = ISO8601DateFormatter()
        value.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return value
    }()
    private var closed = false
    private var size = 0
    private var changed = ProcessInfo.processInfo.systemUptime
    static let advertised = 10
    static let retained = 22
    static let minimum = 3
    let width: Int
    init(wide: Bool) { width = wide ? 1024 : 768 }
    func setOrigin(_ date:Date) {
        lock.withLock {
            if !closed && startDate == nil { startDate = date }
        }
    }
    var status: (segments:Int,age:Double,bytes:Int) {
        lock.withLock { (total,ProcessInfo.processInfo.systemUptime-changed,size) }
    }
    func append(_ initialization: Bool, _ data: Data) throws {
        try lock.withLock {
            guard !closed else { return }
            if initialization {
                guard header == nil, let avc = data.range(of:Data("avcC".utf8)),
                      avc.upperBound+4 <= data.endIndex else { throw ArchiveError("No H.264 configuration.") }
                let index = avc.upperBound
                codec = String(format:"avc1.%02X%02X%02X",data[index+1],data[index+2],data[index+3])
                header = data
            } else {
                guard header != nil else { throw ArchiveError("Missing video header.") }
                if ring.count == Self.retained { size -= ring.removeFirst().count }
                guard size+data.count <= 26*1024*1024 else { throw ArchiveError("Live stream exceeded its memory budget.") }
                ring.append(data)
                size += data.count
                total += 1
                changed = ProcessInfo.processInfo.systemUptime
            }
        }
    }
    func clear() {
        lock.withLock { closed = true; header = nil; ring = []; size = 0; total = 0; startDate = nil }
    }
    func resource(_ name: String) -> AirResource? {
        lock.withLock {
            guard !closed, let header, total >= Self.minimum else { return nil }
            switch name {
            case "index.m3u8":
                return .playlist("""
                #EXTM3U
                #EXT-X-VERSION:7
                #EXT-X-INDEPENDENT-SEGMENTS
                #EXT-X-STREAM-INF:BANDWIDTH=6000000,RESOLUTION=\(width)x576,FRAME-RATE=50.000,CODECS="\(codec),mp4a.40.2"
                live.m3u8
                """)
            case "live.m3u8":
                let begin = max(0,total-Self.advertised)
                var out = """
                #EXTM3U
                #EXT-X-VERSION:7
                #EXT-X-TARGETDURATION:1
                #EXT-X-INDEPENDENT-SEGMENTS
                #EXT-X-MEDIA-SEQUENCE:\(begin)
                #EXT-X-MAP:URI="init.mp4"
                """
                if let startDate {
                    out += "\n#EXT-X-PROGRAM-DATE-TIME:"+formatter.string(from:startDate.addingTimeInterval(Double(begin)))
                }
                for sequence in begin..<total { out += "\n#EXTINF:1.000,\n\(sequence).m4s" }
                return .playlist(out)
            case "init.mp4":
                return AirResource(type:"video/mp4",bytes:header)
            default:
                guard name.hasSuffix(".m4s"), let n = Int(name.dropLast(4)), name == "\(n).m4s",
                      n >= total-ring.count && n < total else { return nil }
                return AirResource(type:"video/iso.segment",bytes:ring[n-(total-ring.count)])
            }
        }
    }
}

// A short admission path on the USB thread. If the optional encoder cannot
// keep up, end this stream instead of applying backpressure to capture.
final class AirFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var encoder: AirEncoder?
    func attach(_ value: AirEncoder?) { lock.withLock { encoder = value } }
    func send(video: Bool,time: UInt64,bytes: UnsafeRawPointer,length: Int,intact: Bool,
              admission: CaptureWriter.Admission = .idle) {
        // Never wait behind a TV attach or detach on the USB callback.
        guard lock.try() else { return }
        let output = encoder
        lock.unlock()
        guard let output else { return }
        if case .busy = admission { output.yieldToRecorder(); return }
        guard intact, length > 0, video ? length == PALTransport.videoSize : length%4 == 0 && length <= 65536 else { return }
        if case .accepted(let packet) = admission { output.offer(packet) }
        else { output.offer(IncomingBlock(video:video,hostNS:time,payload:Data(bytes:bytes,count:length),intact:true)) }
    }
}

final class AirEncoder: @unchecked Sendable {
    let window: AirWindow
    private let child = Process()
    private let mux = DispatchQueue(label:"vhs.air.clock",qos:.utility)
    private enum State: Int, AtomicRepresentable { case open, recording, overloaded, failed, stopped }
    private let state = Atomic<State>(.open)
    private let pending = Atomic<Int>(0)
    private let packets = Atomic<Int>(0)
    private let failure = Mutex<String?>(nil)
    private var timeline = PacketTimeline()
    private var alignment = AirAlignment()
    private var anchored = false
    private let delayMS = Atomic<Int>(0)
    private let tvPicture: @Sendable (Data) -> Data
    func setSoundDelay(_ ms:Int) { delayMS.store(AirAlignment.clamp(ms),ordering:.relaxed) }
    private let input = Pipe(), output = Pipe()
    private let finished = DispatchGroup()
    private var lastPacket: UInt64?
    var problem: String? {
        switch state.load(ordering:.relaxed) {
        case .recording: return "AirPlay stopped to keep the recording queue clear."
        case .overloaded: return "The Mac could not keep up with AirPlay. Local capture has priority."
        case .failed: return failure.withLock { $0 }
        case .open, .stopped: return nil
        }
    }
    var queued: Int { pending.load(ordering:.relaxed) }
    private var accepting: Bool { state.load(ordering:.relaxed) == .open }

    // The Archive reader already supplies progressive fields on the PAL
    // playback clock. Only the live input needs deinterlacing and drift repair.
    static func arguments(width: Int, stereo: Bool, archive: (lead: Int, span: Int, batch: Int)? = nil) -> [String] {
        let archived = archive != nil
        let leadSamples = (archive?.lead ?? 0)*48
        let scale = "scale=\(width):576:flags=bicubic,setsar=1,format=yuv420p"
        let filter = archived ? "setpts=PTS-STARTPTS,"+scale : "bwdif=mode=send_field:parity=tff:deint=all,"+scale+",fps=50:start_time=0"
        let sound = (stereo ? "" : "pan=stereo|c0=c0|c1=c0,") +
            (archived ? "asetpts=(N-\(leadSamples))/SR/TB" : "aresample=48000:async=1:min_hard_comp=0.010:first_pts=0")
        // The live encoder must handle bursts while the disk is busy.
        // Keep two threads, 50 fields/s and the same bitrate ceiling.
        let key = archive.map { String($0.span/20) } ?? "50"
        var args = MediaTools.base + [
            "-protocol_whitelist","pipe","-probesize","65536","-analyzeduration","100000",
            "-filter_threads","2","-f","matroska","-i","pipe:0","-map","0:v:0","-map","0:a:0",
            "-vf",filter,"-af",sound,"-c:v","libx264","-profile:v","main","-level:v","3.2",
            "-threads:v","2","-preset",archived ? "veryfast" : "superfast","-tune","zerolatency",
            "-crf",archived ? "20" : "19",
            "-maxrate","4300k","-bufsize","4300k","-color_range","tv","-colorspace","bt470bg",
            "-bf","0","-g",key,"-keyint_min",key,"-sc_threshold","0",
            "-c:a","aac","-b:a","160k","-ar","48000","-ac","2"]
        // Drop the priming packet and the overlap from both ends.
        // Each interior fragment spans a whole number of AAC packets.
        if let archive {
            let warm = leadSamples/1024
            let packets = archive.span*archive.batch*48/1024
            args += ["-r:v","50","-bsf:a","noise=drop=lt(n\\,\(1+warm))+gt(n\\,\(packets+warm))"]
        }
        args += ["-f","mp4","-movflags","+delay_moov+default_base_moof+frag_keyframe+skip_trailer",
            "-use_editlist",archived ? "0" : "1","-avoid_negative_ts","disabled",
            "-video_track_timescale","90000","-flush_packets","1","pipe:1"]
        return args
    }

    init(wide: Bool, stereo: Bool, tvPicture: @escaping @Sendable (Data) -> Data = { $0 }) throws {
        self.tvPicture = tvPicture
        let tools = try MediaTools.locate()
        window = AirWindow(wide:wide)
        child.qualityOfService = .utility
        child.executableURL = tools.ffmpeg
        child.arguments = Self.arguments(width:window.width,stereo:stereo)
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else {
            throw ArchiveError("Could not prepare the live video channel.")
        }
        try child.run()
        finished.enter()
        DispatchQueue.global(qos:.utility).async { [self] in
            defer { finished.leave() }
            var stream = AirFragments()
            do {
                while true {
                    let more = try autoreleasepool {
                        let bytes = output.fileHandleForReading.availableData
                        guard !bytes.isEmpty else { return false }
                        try stream.receive(bytes,append:window.append)
                        return true
                    }
                    if !more { break }
                }
                if accepting { fail("AirPlay encoding stopped. Try preparing the stream again.") }
            } catch {
                fail("The Mac could not assemble the live video.")
                try? output.fileHandleForReading.close()
            }
            child.waitUntilExit()
        }
        mux.async { [self] in
            do { try input.fileHandleForWriting.write(contentsOf:PALTransport.header) }
            catch { fail("The live video encoder could not start.") }
        }
    }

    private func fail(_ message: String) {
        failure.withLock { issue in
            if state.compareExchange(expected:.open,desired:.failed,ordering:.relaxed).exchanged { issue = message }
        }
    }

    #if PREVIEW_TEST
    // Reproduce a blocked encoder without touching a process or device.
    func holdEncoding(until gate: DispatchSemaphore) {
        mux.async { _ = gate.wait(timeout:.now()+7) }
    }
    #endif

    func yieldToRecorder() {
        _ = state.compareExchange(expected:.open,desired:.recording,ordering:.relaxed)
    }

    // Only the USB producer adds work. Independent counters keep it from
    // waiting on the TV encoder or losing PCM while the encoder drains.
    func offer(_ block: IncomingBlock) {
        guard accepting else { return }
        let count = block.payload.count
        guard count <= 16*1024*1024-queued, packets.load(ordering:.relaxed) < 256 else {
            _ = state.compareExchange(expected:.open,desired:.overloaded,ordering:.relaxed)
            return
        }
        pending.add(count,ordering:.relaxed)
        packets.add(1,ordering:.relaxed)
        mux.async { [self] in
            defer {
                pending.subtract(count,ordering:.relaxed)
                packets.subtract(1,ordering:.relaxed)
            }
            guard accepting else { return }
            if let lastPacket, block.hostNS > lastPacket && block.hostNS-lastPacket > 2_000_000_000 {
                fail("The video source paused for too long. Prepare a fresh AirPlay stream.")
                return
            }
            lastPacket = block.hostNS
            timeline.append(block)
            do {
                let delay = delayMS.load(ordering:.relaxed)
                let handle = input.fileHandleForWriting
                while let packet = timeline.next() {
                    if !anchored, let clock = timeline.clock {
                        window.setOrigin(AirTiming.sourceDate(origin:clock.origin))
                        anchored = true
                    }
                    try alignment.receive(packet,delay:delay) { outgoing in
                        let src = outgoing.source
                        // Only the TV copy passes through the display filter.
                        // Leave the recorder's shared block and both clocks intact.
                        let bytes = src.video ? tvPicture(src.payload) : src.payload
                        let prefix = PALTransport.prefix(video:src.video,ms:outgoing.ms,bytes:bytes.count)
                        try handle.write(contentsOf:prefix)
                        try handle.write(contentsOf:bytes)
                    }
                }
            } catch let error as ArchiveError { fail(error.localizedDescription) }
              catch { fail("AirPlay stopped receiving picture and sound.") }
        }
    }

    func stop() {
        guard state.exchange(.stopped,ordering:.relaxed) != .stopped else { return }
        window.clear()
        if child.isRunning { child.terminate() }
        mux.async { [self] in try? input.fileHandleForWriting.close() }
    }

    func stoppedWithin(_ seconds: Double) -> Bool { finished.wait(timeout:.now()+seconds) == .success }
}
