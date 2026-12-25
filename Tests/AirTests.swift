// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import Foundation
import Network
import AppKit

// Silent moving PAL, no device access. AIR_TEST additionally restricts
// AirServer itself to loopback and AVPlayer to local decoding.
@main @MainActor enum AirTests {
    static func residentMB() -> Double {
        var stats = mach_task_basic_info()
        var n = mach_msg_type_number_t(MemoryLayout.size(ofValue:stats)/MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to:&stats) { p in
            p.withMemoryRebound(to:integer_t.self,capacity:Int(n)) {
                task_info(mach_task_self_,task_flavor_t(MACH_TASK_BASIC_INFO),$0,&n)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Double(stats.resident_size)/1048576
    }
    static func delay(_ seconds: Double) {
        RunLoop.main.run(until:Date().addingTimeInterval(seconds))
    }
    static func checkAlignment() throws {
        let day = Date(timeIntervalSince1970:1_800_000_000)
        let date = AirTiming.sourceDate(origin:1_500_000_000,now:5_000_000_000,date:day)
        let timing = AirTiming(date:date,clock:day,rate:1,waiting:false)
        precondition(timing.delay == 3.5 && timing.rate == 1)
        precondition(AirTiming(date:date,clock:day,rate:0,waiting:true).delay == nil)
        precondition(AirTiming(date:nil,clock:day,rate:1,waiting:false).delay == nil)
        precondition(AirTiming(date:day,clock:date,rate:1,waiting:false).delay == nil)
        precondition(AirTiming(date:date,clock:day.addingTimeInterval(400),rate:.nan,waiting:false).delay == nil)
        // Check the shifting byte queue by following packet tags. No media
        // is played or encoded during this unit test.
        var adjuster = AirAlignment()
        var audio = 0, pictures = 0, last = -1
        for n in 0..<900 {
            let shift = n < 100 ? 0 : n < 250 ? 80 : n < 400 ? -80 : n < 600 ? -600 : n < 750 ? 600 : 0
            let src = IncomingBlock(video:false,hostNS:UInt64(n)*8_000_000,
                                    payload:Data(repeating:UInt8(1+n%250),count:1536),intact:true)
            func emitted(_ p:TimestampedBlock) {
                precondition(p.ms >= last)
                last = p.ms
                if p.source.video {
                    precondition(p.source.payload == Data([17,120]))
                    pictures += 1
                } else {
                    let start = audio*384-AirAlignment.clamp(shift)*48
                    precondition(p.ms == audio*8 && p.source.payload.count == 1536)
                    for j in [0,191,192,383] {
                        precondition(p.source.payload[4*j] == UInt8(1+((start+j)/384)%250))
                    }
                    audio += 1
                }
            }
            try adjuster.receive(.init(source:src,ms:n*8),delay:shift,send:emitted)
            if n%5 == 0 {
                let picture = IncomingBlock(video:true,hostNS:src.hostNS,payload:Data([17,120]),intact:true)
                try adjuster.receive(.init(source:picture,ms:n*8),delay:shift,send:emitted)
            }
            precondition(adjuster.pending < 64 && adjuster.historyCount < 140)
        }
        precondition(adjuster.pending == 0 && audio == 900 && pictures == 180)
        print("PASS live sound adjustments in both directions, sample boundaries, bounds, reset and player date guards.")
    }
    static func requestChecks(_ window: AirWindow) throws {
        let api = AirHTTP(window:window)
        let base = String(api.path.dropLast(10))
        let second = AirHTTP(window:window)
        func reply(_ name: String, verb: String = "GET", suffix: String = "") -> String {
            String(decoding:api.reply(Data("\(verb) \(name) HTTP/1.1\r\nHost: test\r\n\(suffix)\r\n".utf8)),as:UTF8.self)
        }
        let media = reply(base+"live.m3u8")
        precondition(reply(api.path).contains("CODECS=\"avc1.") && media.contains("#EXT-X-MAP"))
        precondition(!media.contains("ENDLIST") && !media.contains("file:") && !media.contains("../"))
        precondition(media.contains("#EXT-X-PROGRAM-DATE-TIME:"))
        let head = reply(base+"init.mp4",verb:"HEAD")
        precondition(head.contains("200 OK") && head.hasSuffix("\r\n\r\n") && !head.contains("ftyp"))
        let range = reply(base+"init.mp4",suffix:"Range: bytes=4-7\r\n")
        precondition(range.contains("206 Partial Content") && range.hasSuffix("ftyp"))
        precondition(reply(base+"init.mp4",suffix:"Range: bytes=99-30\r\n").contains("416 Range"))
        precondition(reply(base+"init.mp4",suffix:"Range: bytes=0-9223372036854775807\r\n").contains("206 Partial"))
        precondition(reply(second.path).contains("404 Not Found"))
        precondition(reply(api.path,verb:"POST").contains("404 Not Found"))
        for bad in ["../Capture.json","init.mp4?q=1","0.m4s/../../","-1.m4s","preview.mp4",""] {
            precondition(reply(base+bad).contains("404 Not Found"))
        }
        let address = AirAddress(interface:"en0",ip:IPv4Address("192.168.9.4")!,mask:0xFFFFFF00)
        precondition(address.permits(IPv4Address("192.168.9.200")!) && !address.permits(IPv4Address("192.168.10.1")!))
        precondition(!address.permits(IPv4Address("8.8.8.8")!) && !address.permits(IPv4Address("127.0.0.1")!))
        print("PASS exact session path, private subnet, GET/HEAD, single range, bounds, no file access.")
    }
    static func inspect(_ window: AirWindow) throws {
        try requestChecks(window)
        let status = window.status
        let last = status.segments
        guard last >= 6, status.bytes < 26*1024*1024 else { throw ArchiveError("Too few segments: \(last)") }
        let first = max(0,last-AirWindow.retained)
        if first > 0 { precondition(window.resource("\(first-1).m4s") == nil) }
        let playlist = String(decoding:window.resource("live.m3u8")!.bytes,as:UTF8.self)
        precondition(playlist.components(separatedBy:"#EXTINF").count == min(last,AirWindow.advertised)+1)
        var file = window.resource("init.mp4")!.bytes
        for n in first..<last { file.append(window.resource("\(n).m4s")!.bytes) }
        let root = URL(fileURLWithPath:".build",isDirectory:true)
        let path = root.appendingPathComponent("silent-test-"+UUID().uuidString+".mp4")
        try file.write(to:path,options:.withoutOverwriting)
        defer { try? FileManager.default.removeItem(at:path) }
        let tools = try MediaTools.locate()
        let streams = try tools.text(tools.probe,["-v","error","-show_entries",
            "stream=codec_name,width,height,sample_rate,channels,avg_frame_rate","-of","compact",path.path])
        print(streams.trimmingCharacters(in:.whitespacesAndNewlines))
        guard streams.contains("codec_name=h264"),streams.contains("codec_name=aac"),streams.contains("sample_rate=48000"),
              streams.contains("height=576"),streams.contains("width=\(window.width)"),streams.contains("channels=2") else { throw ArchiveError("Wrong live tracks.") }
        let rows = try tools.text(tools.probe,["-v","error","-show_entries","packet=stream_index,pts_time,duration_time,flags",
            "-of","csv=p=0",path.path]).split(separator:"\n")
        var times = [[Double](),[Double]()], keys = [Double]()
        for row in rows {
            let fields = row.split(separator:",")
            guard fields.count >= 4, let n = Int(fields[0]), let t = Double(fields[1]) else { continue }
            if let last = times[n].last { precondition(last < t) }
            times[n].append(t)
            if n==0 && fields[3].contains("K") { keys.append(t) }
        }
        let start = times[0].first!-times[1].first!
        let end = times[0].last!+0.02-times[1].last!-1024/48000.0
        print("Fragments \(last), retained \(last-first), \(status.bytes) bytes. \(times[0].count) pictures. \(keys.count) keyframes. A/V Δ head \(start), tail \(end).")
        precondition(keys.count==last-first && times[0].count==keys.count*50)
        print("First keyframes",Array(keys.prefix(3)))
        for (a,b) in zip(keys,keys.dropFirst()) { precondition(abs((b-a)-1)<0.001) }
        precondition(abs(start)<0.045 && abs(end)<0.045 && abs(end-start)<0.041)
        print("PASS locked media timelines, bounded buffer, independent 1 s segments and no accumulated frame of drift.")
    }
    final class Response: @unchecked Sendable {
        private let lock = NSLock()
        private var value: URL?
        private var failed = false
        func set(_ url: URL?) { lock.withLock { value = url; failed = url == nil } }
        var state: (URL?,Bool) { lock.withLock { (value,failed) } }
    }
    static func main() throws {
        setbuf(stdout,nil)
        try checkAlignment()
        let loopback = CommandLine.arguments.contains("--loopback")
        let wide = CommandLine.arguments.contains("--wide")
        let stress = CommandLine.arguments.contains("--jitter")
        let soak = CommandLine.arguments.contains("--soak")
        let long = soak || CommandLine.arguments.contains("--sustained")
        let clock = ProcessInfo.processInfo
        let encoder = try AirEncoder(wide:wide,stereo:wide)
        let pipe = AirFeed()
        pipe.attach(encoder)
        let player = AVPlayer()
        player.isMuted = true
        player.allowsExternalPlayback = false
        var item: AVPlayerItem?
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes:nil)
        let server = loopback ? try AirServer(address:.loopback,window:encoder.window) : nil
        defer {
            player.pause()
            player.replaceCurrentItem(with:nil)
            server?.stop()
            pipe.attach(nil)
            encoder.stop()
        }
        let response = Response()
        server?.start { response.set($0) }
        let patterns = (0..<25).map(Endurance.image)
        let pcm = Data(repeating:0,count:384*4)
        let start = clock.systemUptime
        var video = 0, progress = 0.0
        var delays = [Double]()
        let seconds = soak ? 600 : long ? 180 : loopback ? 21 : 29
        var memory = [Double]()
        for i in 1...seconds*125 {
            let t = start+Double(i)*0.008/(loopback ? 1:3)
            while clock.systemUptime < t || encoder.queued > 4_000_000 {
                if let failure = encoder.problem { throw ArchiveError(failure) }
                if clock.systemUptime-start > Double(seconds)+45 { throw ArchiveError("Slow encoder.") }
                delay(0.002)
            }
            if let error = encoder.problem { throw ArchiveError(error) }
            let ns = UInt64(start*1e9) + UInt64(i*8_000_000)
            let jitter = stress && i%611 == 0 ? 21_000_000 : 0
            let time = ns + UInt64(jitter)
            if !stress || i != 930 {
                pcm.withUnsafeBytes { pipe.send(video:false,time:time,bytes:$0.baseAddress!,length:$0.count,intact:true) }
            }
            if i%5 == 0 {
                patterns[i/5%patterns.count].withUnsafeBytes {
                    pipe.send(video:true,time:time,bytes:$0.baseAddress!,length:$0.count,intact:!(stress && i == 1155))
                }
            }
            if long && i%1875 == 0 {
                let mb = residentMB()
                memory.append(mb)
                print(String(format:"Stream %d s, %.1f MiB resident, %.1f MiB ring",i/125,mb,Double(encoder.window.status.bytes)/1048576))
            }
            guard loopback else { continue }
            let (url,failed) = response.state
            if failed { throw ArchiveError("Local listener unavailable.") }
            if item == nil, let url, encoder.window.status.segments >= AirWindow.minimum {
                let fresh = AVPlayerItem(url:url)
                fresh.preferredForwardBufferDuration = 2
                fresh.automaticallyPreservesTimeOffsetFromLive = true
                fresh.add(output)
                item = fresh
                player.replaceCurrentItem(with:fresh)
                player.play()
            }
            if let item {
                if item.status == .failed {
                    let err = item.error as NSError?
                    print("Decode failed",err?.domain ?? "unknown",err?.code ?? 0,item.errorLog()?.events.last?.errorComment ?? "")
                    throw ArchiveError("The test player rejected the fixture.")
                }
                let time = item.currentTime()
                if time.isNumeric { progress = max(progress,time.seconds) }
                if i%125 == 0, i >= 1250, player.timeControlStatus == .playing {
                    let reading = AirTiming(date:item.currentDate(),rate:Double(player.rate),waiting:false)
                    if let s = reading.delay { delays.append(s) }
                }
                if output.hasNewPixelBuffer(forItemTime:time), output.copyPixelBuffer(forItemTime:time,itemTimeForDisplay:nil) != nil { video += 1 }
            }
        }
        pipe.attach(nil)
        delay(0.45)
        if let message = encoder.problem { throw ArchiveError(message) }
        try inspect(encoder.window)
        if loopback {
            guard delays.count >= 6, delays.allSatisfy({ (1...10).contains($0) }) else {
                print("Unusable date samples",delays)
                throw ArchiveError("Missing or implausible programme clock.")
            }
            print(String(format:"Programme date vs input, %d checks · min %.3f, median %.3f, max %.3f s",
                  delays.count,delays.min()!,delays.sorted()[delays.count/2],delays.max()!))
            print("Local AVPlayer",item?.status.rawValue ?? -1, "decoded",video,"pictures, clock",progress)
            guard progress > 4, video > 75, player.isMuted, !player.isExternalPlaybackActive else {
                throw ArchiveError("Player did not advance through the local presentation.")
            }
            print("PASS AVPlayer loopback only, muted, external routes disallowed.")
        }
        player.pause()
        player.replaceCurrentItem(with:nil)
        server?.stop()
        encoder.stop()
        precondition(encoder.stoppedWithin(5) && encoder.window.resource("index.m3u8") == nil)
        print("PASS shutdown, empty ring and expired playlists.")
        if long {
            print(String(format:"RSS increase from 45 s to \(seconds) s %.2f MiB",memory.last!-memory[2]))
            precondition(memory.last!-memory[2] < 32)
        }
    }
}
