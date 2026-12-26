// SPDX-License-Identifier: GPL-2.0-or-later
// No USB or media files required. Frame and PCM times are exact inputs.
// Scheduling jitter here measures the runner, not hardware clock drift.
import Foundation
import CryptoKit
import Darwin

final class ProgressWatch: @unchecked Sendable {
    private let ready = DispatchSemaphore(value:0)
    private let ended = DispatchSemaphore(value:0)
    private let lock = NSLock()
    private var state = CaptureProgress()
    private var high = 0
    private var waiting = true
    private var latest = 0
    private let start = Date()
    func notice(_ p: CaptureProgress) {
        lock.withLock {
            state = p
            high = max(high,p.backlogBytes)
            if waiting && (p.phase == .writing || p.done) {
                waiting = false
                ready.signal()
            }
            if p.done || p.checked != latest || p.receivedMS/15_000 > latest+1 && p.receivedMS%15_000 < 250 {
                print(String(format:"wall %.2f s · received %d ms · checked %d ms · parts %d · largest reported queue %d bytes",
                    Date().timeIntervalSince(start),p.receivedMS,p.verifiedMS,p.checked,high))
                if let recent = p.estimatedSeconds, let raw = p.remainingSeconds {
                    print("Space model · raw \(raw) s · recent \(recent) s · \(p.pendingMS) ms pending")
                }
                latest = p.checked
            }
            if p.done { ended.signal() }
        }
    }
    func wait(done: Bool) throws -> CaptureProgress {
        let signal = done ? ended : ready
        guard signal.wait(timeout:.now()+(done ? 360 : 20)) == .success else { throw ArchiveError("Writer timer expired") }
        let current = lock.withLock { state }
        if let message = current.warning { throw ArchiveError(message) }
        return current
    }
}

#if !PREVIEW_STRESS && !PREVIEW_TEST
@main
#endif
enum Endurance {
    static func image(_ index: Int) -> Data {
        var result = Data(count:PALTransport.videoSize)
        // Spatial gradient, moving field edges and ample independent noise
        // in each channel. Images repeat every 2 seconds, PCM is silence.
        result.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to:UInt8.self)
            var gen = (UInt64(index)+31) &* 0x2545f4914f6cdd1d
            for y in 0..<576 {
                let edge = (index*14+(y%2)*7)%720
                for x in stride(from:0,to:720,by:2) {
                    let i = (y*720+x)*2
                    gen ^= gen << 13; gen ^= gen >> 7; gen ^= gen << 17
                    let l = (x > edge ? 30 : 100) + (y/10)
                    bytes[i] = UInt8(90 + Int(gen & 63))
                    bytes[i+2] = UInt8(105 + Int((gen >> 8) & 63))
                    bytes[i+1] = UInt8(l + Int((gen >> 16) & 63))
                    bytes[i+3] = UInt8(l + Int((gen >> 24) & 63))
                }
            }
        }
        return result
    }
    static func main() throws {
        setbuf(stdout,nil)
        let duration = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 120
        let timed = CommandLine.arguments.contains("--timed")
        guard (12...300).contains(duration) else { throw ArchiveError("Use 12 to 300 seconds") }
        let root = URL(fileURLWithPath:".build",isDirectory:true).appendingPathComponent("endurance-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        guard try LocalStore.free(root) > 10_000_000_000 + Int64(duration)*30_000_000 else { throw ArchiveError("Skipping for space") }
        let frames = (0..<50).map(image)
        let silence = Data(repeating:0,count:384*4)
        let progress = ProgressWatch()
        let options = WriteOptions(maximumMS:timed ? duration*1000 : nil)
        let writer = CaptureWriter(destination:root,profile:CaptureProfile(),title:"Synthetic PAL",options:options,update:{ progress.notice($0) })
        print("SIMULATED PAL · \(duration) seconds in real time · 720×576 UYVY and 48 kHz stereo silence")
        writer.begin()
        _ = try progress.wait(done:false)
        var late = 0.0, latency = 0.0
        let now = { DispatchTime.now().uptimeNanoseconds }
        let start = now()
        for tick in 1...duration*125 {
            let at = start + UInt64(tick)*8_000_000
            var t = now()
            if t < at { usleep(UInt32((at-t)/1000)); t = now() }
            if t > at { late = max(late,Double(t-at)/1_000_000) }
            if timed && tick >= duration*125-5 && !writer.recording { break }
            guard writer.recording else { _ = try progress.wait(done:true); throw ArchiveError("Early writer exit") }
            silence.withUnsafeBytes { a in
                writer.receive(video:false,time:at,bytes:a.baseAddress!,length:a.count,intact:true)
            }
            if tick%5 == 0 {
                frames[tick/5%frames.count].withUnsafeBytes { p in
                    writer.receive(video:true,time:at,bytes:p.baseAddress!,length:p.count,intact:true)
                }
            }
            if tick%2500==0 { writer.mark() }
            latency = max(latency,Double(now()-t)/1_000_000)
        }
        let finish = now()
        if !timed { writer.finish() }
        let p = try progress.wait(done:true)
        let elapsed = Double(now()-finish)/1e9
        guard p.phase == .verified,let folder = p.folder else { throw ArchiveError("The simulation flagged an issue") }
        let result = try ArchiveSession.read(folder)
        let total = result.segments.reduce(Int64(0)) { sum, part in
            let a = try? SegmentPaths(folder,part).master.resourceValues(forKeys:[.fileSizeKey])
            return sum + Int64(a?.fileSize ?? 0)
        }
        let mediaBytes = Int64(duration)*(Int64(PALTransport.videoSize)*25 + 48000*4)
        if timed {
            precondition(result.finished && result.finishReason?.contains("limit") == true)
            precondition((duration*1000-40...duration*1000).contains(p.receivedMS))
            precondition((duration*25-1...duration*25).contains(p.video))
            let copy = try ReviewJob().export(folder:folder)
            let info: ReviewLog = try LocalStore.load(copy.deletingPathExtension().appendingPathExtension("json"))
            print("PASS timed stop at \(result.incomingMS) ms, MP4 \(info.frames) frames, \(info.blackFrames) black, \(info.silentSamples) padded samples.")
        } else {
            precondition(result.finished && result.verifiedMS == duration*1000 && p.receivedMS == duration*1000)
            precondition(p.video == duration*25 && p.audio == duration*48000)
            precondition(p.pendingMS == 0)
            if duration > 60 { precondition(p.estimatedSeconds != nil) }
        }
        precondition(result.moments.count == duration/20 && result.segments.count == (duration+14)/15)
        print(String(format:"PASS %d frames, %d PCM sample frames, %d verified parts, %d bookmarks. Final verification took %.3f s after Finish.",p.video,p.audio,p.checked,p.moments,elapsed))
        print(String(format:"Input %lld bytes. FFV1/PCM %lld bytes. %.2f GB/hour for this fixture. Max scheduling slip %.3f ms. Max enqueue time %.3f ms.",mediaBytes,total,Double(total)*3600/Double(duration)/1e9,late,latency))
    }
}
