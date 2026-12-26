// SPDX-License-Identifier: GPL-2.0-or-later
// Compare the local monitor and the AirPlay encoder in memory. Only
// --replay-local reads a saved capture. Neither path opens a speaker or TV.
import Foundation
import Darwin
import AVFoundation

@main enum AirSamples {
    struct Block {
        let video: Bool, offset: Int, bytes: Int, time: UInt64
        init(tick: Int, video: Bool) {
            self.video = video
            // Reuse a single grey picture. Each audio packet holds 8 ms of stereo PCM.
            bytes = video ? PALTransport.videoSize : 384 * 4
            offset = video ? 0 : (tick-1) * bytes
            time = 1_000_000_000 + UInt64(tick) * 8_000_000
        }
        init?(_ line: Substring) {
            let f = line.split(separator:",",omittingEmptySubsequences:false)
            guard f.count == 5, let at = Int(f[1]), let count = Int(f[2]), let ns = UInt64(f[3]) else { return nil }
            video = f[0] == "video"
            let step = video ? PALTransport.videoSize : 4
            offset = at * step
            bytes = count * step
            time = ns
        }
    }
    static func transform(_ exe:URL,_ args:[String],_ data:Data) throws -> Data {
        let job = Process(), src = Pipe(), dst = Pipe()
        job.executableURL = exe
        job.arguments = args
        job.standardInput = src
        job.standardOutput = dst
        guard fcntl(src.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else { throw ArchiveError("Pipe setup failed.") }
        try job.run()
        let sent = DispatchSemaphore(value:0)
        DispatchQueue.global(qos:.utility).async {
            defer { try? src.fileHandleForWriting.close(); sent.signal() }
            try? src.fileHandleForWriting.write(contentsOf:data)
        }
        let bytes = dst.fileHandleForReading.readDataToEndOfFile()
        job.waitUntilExit()
        guard sent.wait(timeout:.now()+5) == .success, job.terminationStatus == 0 else { throw ArchiveError("Decode failed.") }
        return bytes
    }
    static func stream(_ pic:Data, _ pcm:Data, _ rows:[Block], delay:Int) throws -> Data {
        let encoder = try AirEncoder(wide:false,stereo:false)
        encoder.setSoundDelay(delay)
        defer { encoder.stop() }
        let feed = AirFeed()
        feed.attach(encoder)
        let until = Date().addingTimeInterval(30)
        for row in rows {
            while encoder.queued > 4_000_000 {
                if let error = encoder.problem { throw ArchiveError(error) }
                guard Date()<until else { throw ArchiveError("Encoder stalled.") }
                usleep(2500)
            }
            let source = row.video ? pic : pcm
            precondition(row.offset >= 0 && row.offset+row.bytes <= source.count)
            source.withUnsafeBytes { p in
                feed.send(video:row.video,time:row.time,bytes:p.baseAddress!.advanced(by:row.offset),length:row.bytes,intact:true)
            }
        }
        feed.attach(nil)
        while encoder.window.status.segments < 10 {
            if let error = encoder.problem { throw ArchiveError(error) }
            guard Date()<until else { throw ArchiveError("Too few fragments.") }
            usleep(5000)
        }
        var result = encoder.window.resource("init.mp4")!.bytes
        for n in 0..<10 { result.append(encoder.window.resource("\(n).m4s")!.bytes) }
        return result
    }
    static func left(_ pcm:Data) -> [Double] {
        pcm.withUnsafeBytes { raw in
            let src = raw.bindMemory(to:Int16.self)
            return stride(from:0,to:src.count,by:2).map { Double(src[$0]) }
        }
    }
    // Normalized correlation across +/- 32 ms including one AAC priming
    // packet. A speed error moves the best match as elapsed time grows.
    static func match(_ raw:[Double], _ coded:[Double], _ at:Int, expected: Int, count n: Int = 4800) -> (Int,Double) {
        var best = -2.0, shift = 0, power = 0.0, xSum = 0.0
        for i in at..<at+n { let x = raw[i]; xSum += x; power += x*x }
        for lag in (expected-1536)...(expected+1536) {
            var xy = 0.0, yy = 0.0, ySum = 0.0
            for i in at..<at+n {
                let x = raw[i], y = coded[i+lag]
                xy += x*y; yy += y*y; ySum += y
            }
            let scale = sqrt(max(1,(power-xSum*xSum/Double(n))*(yy-ySum*ySum/Double(n))))
            let r = (xy-xSum*ySum/Double(n))/scale
            if r > best { best = r; shift = lag }
        }
        return (shift,best)
    }
    // Render the actual mono monitor graph into memory. Offline mode must
    // succeed before prepare() can start the engine. A hardware rate of 44.1
    // kHz also exercises the mixer's rate conversion from 48 kHz input.
    static func monitor(_ sound:Data, rate:Int) throws {
        let live = LiveAudio()
        let format = AVAudioFormat(standardFormatWithSampleRate:Double(rate),channels:1)!
        let quantum = AVAudioFrameCount(rate * 80 / 1000)
        try live.engine.enableManualRenderingMode(.offline,format:format,maximumFrameCount:quantum)
        guard live.engine.isInManualRenderingMode,live.engine.manualRenderingMode == .offline,
              let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:quantum),
              sound.count >= 480_000 * 4 else { throw ArchiveError("Offline monitor unavailable.") }
        try live.prepare()
        defer { live.finish() }
        var frames = [Double]()
        try sound.withUnsafeBytes { bytes in
            let source = bytes.bindMemory(to:Int16.self).baseAddress!
            var input = 0
            for block in 0..<125 {
                // Queue another 80 ms ahead to keep the graph fed through
                // each offline pull, including any sample rate conversion.
                while input < min((block+2)*3840,480_000) {
                    live.submit(source.advanced(by:2*input),384)
                    input += 384
                }
                live.work.sync {}
                let result = try live.engine.renderOffline(quantum,to:buffer)
                guard result == .success, buffer.frameLength == quantum,
                      let data = buffer.floatChannelData?[0] else { throw ArchiveError("Offline render failed.") }
                for i in 0..<Int(quantum) { frames.append(Double(data[i])*32768) }
            }
        }
        guard frames.count == rate*10, live.dropped == 0, live.queued == 480_000 else {
            throw ArchiveError("Missing monitor samples.")
        }
        // Compare both rates on the original 48 kHz time grid.
        let reference = left(sound)
        let output = (0..<480_000).map { i -> Double in
            let pos = Double(i*rate)/48000, j = Int(pos)
            let next = frames[min(j+1,frames.count-1)]
            return frames[j]+(next-frames[j])*(pos-Double(j))
        }
        let windows = (0..<10).map { match(reference,output,$0*48000+19200,expected:0) }
        let offsets = windows.map { $0.0 }, minimum = windows.map { $0.1 }.min()!
        print("Mac offline \(rate) Hz, white channel offsets on 48 kHz grid \(offsets), minimum r \(minimum)")
        guard minimum >= 0.98, offsets.max()!-offsets.min()! <= 1, abs(offsets[0]) <= 128 else {
            throw ArchiveError("Monitor changed the timing or sound.")
        }
        print("PASS offline local listening at \(rate) Hz. No hardware output.")
    }
    static func generated() -> (Data, Data, [Block]) {
        // A repeating tone can match at several offsets. Filter seeded noise to
        // give each window a distinct shape even after rate conversion and AAC.
        var seed: UInt32 = 12345
        var a = 0.0, b = 0.0, rows = [Block]()
        var pcm = [Int16](repeating:0,count:12 * 48000 * 2)
        for i in stride(from:0,to:pcm.count,by:2) {
            seed = seed &* 1664525 &+ 1013904223
            a += (Double(seed >> 16) - 32768 - a) * 0.25
            b += (a - b) * 0.25
            pcm[i] = Int16(b).littleEndian
        }
        for tick in 1...(12 * 125) {
            rows.append(Block(tick:tick,video:false))
            if tick % 5 == 0 { rows.append(Block(tick:tick,video:true)) }
        }
        return (Data(repeating:128,count:PALTransport.videoSize),pcm.withUnsafeBytes { Data($0) },rows)
    }
    static func recorded() throws -> (Data, Data, [Block]) {
        let root = URL(fileURLWithPath:"LocalMedia/Fuji-E180-01",isDirectory:true)
        let video = try Data(contentsOf:root.appendingPathComponent("frames.uyvy"),options:.mappedIfSafe)
        let sound = try Data(contentsOf:root.appendingPathComponent("sound.s16le"),options:.mappedIfSafe)
        let rows = try String(contentsOf:root.appendingPathComponent("arrivals.csv"),encoding:.utf8)
            .split(separator:"\n").dropFirst().compactMap(Block.init).sorted { $0.time < $1.time }
        guard rows.count == 1800 else { throw ArchiveError("Wrong arrival fixture.") }
        return (video,sound,rows)
    }
    static func main() throws {
        setbuf(stdout,nil)
        let local = CommandLine.arguments.contains("--replay-local")
        print(local ? "Checking a local sample." : "Checking generated audio on the white input.")
        let (video,sound,rows): (Data, Data, [Block])
        do {
            (video,sound,rows) = try local ? recorded() : generated()
        } catch {
            let message = "Cannot read the local sample. \(error.localizedDescription)\nUse make test-airplay-audio for generated input.\n"
            FileHandle.standardError.write(Data(message.utf8))
            exit(EXIT_FAILURE)
        }
        for rate in [48000,44100] { try monitor(sound,rate:rate) }
        for delay in [0,-300,300,-20,20] {
            try verify(video:video,sound:sound,rows:rows,delay:delay)
        }
        if !local { try verifyArchive(video:video,sound:sound) }
    }

    // Decode the actual VOD fragments across both a continuous boundary
    // and a cut. Counting AAC packets alone cannot detect a silent overlap.
    static func verifyArchive(video: Data, sound: Data) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AirSamples-\(UUID().uuidString)")
        try LocalStore.directory(folder)
        defer { try? FileManager.default.removeItem(at:folder) }
        let tools = try MediaTools.locate()
        let writer = try SegmentWriter(folder:folder,id:1,start:0)
        var session = ArchiveSession(profile:CaptureProfile())
        for ms in stride(from:0,to:6240,by:8) {
            if ms%40 == 0 {
                let frame = IncomingBlock(video:true,hostNS:UInt64(ms+40)*1_000_000,payload:video,intact:true)
                try writer.write(TimestampedBlock(source:frame,ms:ms))
            }
            let bytes = sound.subdata(in:ms*192..<(ms+8)*192)
            let pcm = IncomingBlock(video:false,hostNS:UInt64(ms+8)*1_000_000,payload:bytes,intact:true)
            try writer.write(TimestampedBlock(source:pcm,ms:ms))
        }
        session.segments = [try tools.finalize(writer.finish(),folder:folder)]
        session.closed = Date()
        try session.save(folder)
        let archive = ArchiveStream(origin:.archive(folder,session),ranges:[0..<3840,4320..<6240],
                                    start:3840,audio:.mono,wide:false)
        let raw = left(sound.prefix(3840*192)+sound[4320*192..<6240*192])
        try verifyJoins(archive,raw:raw,tools:tools,span:1920)

        // The growing playlist uses shorter fragments. Check both joins
        // inside and between encoder runs and the last published segment.
        let source = ReplaySource(RecordedMedia(id:session.id,folder:folder,sealed:session.segments,
            current:nil,priority:RecordingPriority(),growing:true,lastVideoMS:6200))
        let event = ArchiveStream(origin:.recording(source),ranges:[],start:0,audio:.mono,wide:false)
        let list = String(decoding:event.resource("index.m3u8")?.bytes ?? Data(),as:UTF8.self)
        guard list.contains("#EXT-X-START:TIME-OFFSET=0.000"), list.contains("#EXT-X-TARGETDURATION:1"),
              list.contains("5.m4s"), !list.contains("6.m4s"), !list.contains("ENDLIST") else {
            throw ArchiveError("Unexpected Replay timeline.")
        }
        try verifyJoins(event,raw:left(sound.prefix(5760*192)),tools:tools,span:960)
        print("PASS original sound over Archive edits and growing Replay joins. No movie file or hardware output.")
    }

    private static func verifyJoins(_ deck: ArchiveStream, raw: [Double], tools: MediaTools, span: Int) throws {
        defer { deck.clear() }
        var media = Data()
        let count = raw.count / (48*span)
        for name in ["init.mp4"] + (0..<count).map({ "\($0).m4s" }) {
            guard let resource = deck.resource(name) else { throw ArchiveError(deck.problem ?? "Missing TV fragment.") }
            media.append(resource.bytes)
        }
        let args = MediaTools.base + ["-protocol_whitelist","pipe","-i","pipe:0","-map","0:a:0","-f","s16le","pipe:1"]
        let coded = left(try transform(tools.ffmpeg,args,media))
        guard coded.count == raw.count else { throw ArchiveError("Extra or missing sound at an AirPlay boundary.") }
        for index in 1..<count {
            let ms = index*span
            // Include the first complete AAC packet after the join.
            let (delta,score) = match(raw,coded,ms*48-512,expected:0,count:1536)
            print(String(format:"AirPlay %d ms   lag %+5d samples   r %.5f",ms,delta,score))
            guard abs(delta) <= 3, score > 0.985 else { throw ArchiveError("Sound changed at an AirPlay boundary.") }
        }
    }

    static func verify(video:Data,sound:Data,rows:[Block],delay:Int) throws {
        print("Comparing the white input with the TV encode. Sound delay \(delay) ms.")
        let media = try stream(video,sound,rows,delay:delay)
        let tools = try MediaTools.locate()
        let info = String(decoding:try transform(tools.probe,["-v","error","-protocol_whitelist","pipe","-select_streams","a:0","-show_entries","stream=sample_rate,channels,codec_name,start_time","-of","compact","pipe:0"],media),as:UTF8.self)
        print(info.trimmingCharacters(in:.whitespacesAndNewlines))
        guard info.contains("sample_rate=48000"),info.contains("channels=2") else { throw ArchiveError("Wrong audio format.") }
        let bytes = try transform(tools.ffmpeg,MediaTools.base+["-protocol_whitelist","pipe","-i","pipe:0","-map","0:a:0","-f","s16le","pipe:1"],media)
        let raw = left(sound), coded = left(bytes)
        guard raw.count >= 480000 && coded.count >= 475000 else { throw ArchiveError("Too little audio.") }
        var offsets = [Int](), minimum = 1.0
        for i in 0..<10 {
            let t = i * 48000 + 19200
            let (delta,score) = match(raw,coded,t,expected:delay*48)
            print(String(format:"%.1f s   lag %+5d samples   r %.5f",Double(t)/48000,delta,score))
            offsets.append(delta)
            minimum = min(minimum,score)
        }
        guard minimum >= 0.9 && offsets.allSatisfy({abs($0-delay*48) <= 3}) else { throw ArchiveError("Audio timing or correlation mismatch.") }
        print("PASS 10 matched windows over 9 s. No measurable time stretch in encoded sound. No external output.")
    }
}
