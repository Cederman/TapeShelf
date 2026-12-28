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
    private var livePrints = 0
    var printsWhileRecording: Int { lock.withLock { livePrints } }
    private let start = Date()
    func notice(_ p: CaptureProgress) {
        lock.withLock {
            state = p
            high = max(high,p.backlogBytes)
            if let scan = p.sceneScan, p.phase == .writing, scan.featurePrints > livePrints,
               p.receivedMS > scan.throughMS {
                precondition(p.recorded?.sealed.contains { $0.verified && $0.endMS == scan.throughMS } == true)
                livePrints = scan.featurePrints
                print("Vision processed \(livePrints) pictures through \(scan.throughMS) ms while recording.")
            }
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
    static func image(_ index: Int) -> Data { image(index,noise:63) }

    private static func image(_ index: Int,noise: UInt64) -> Data {
        var result = Data(count:PALTransport.videoSize)
        // Spatial gradient, moving field edges and independent noise in each channel.
        result.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to:UInt8.self)
            var gen = (UInt64(index)+31) &* 0x2545f4914f6cdd1d
            for y in 0..<576 {
                let edge = (index*14+(y%2)*7)%720
                for x in stride(from:0,to:720,by:2) {
                    let i = (y*720+x)*2
                    gen ^= gen << 13; gen ^= gen >> 7; gen ^= gen << 17
                    let l = (x > edge ? 30 : 100) + (y/10)
                    bytes[i] = UInt8(90 + Int(gen & noise))
                    bytes[i+2] = UInt8(105 + Int((gen >> 8) & noise))
                    bytes[i+1] = UInt8(l + Int((gen >> 16) & noise))
                    bytes[i+3] = UInt8(l + Int((gen >> 24) & noise))
                }
            }
        }
        return result
    }
    static func main() throws {
        setbuf(stdout,nil)
        let chapters = CommandLine.arguments.contains("--compare-chapters")
        if chapters || CommandLine.arguments.contains("--compare-compression") {
            // Four 15 s parts from the same fields. Change the noise at
            // 30 and 45 s so the last part is the hardest to compress.
            let patterns = [3,15,63].map { mask in (0..<25).map { image($0,noise:UInt64(mask)) } }
            let frames = [patterns[0],patterns[0],patterns[1],patterns[2]]
            // Distinct ramps expose a channel swap or an accidental mono mix.
            let stereo = (0..<125).map { packet -> Data in
                var block = Data(count:384*4)
                block.withUnsafeMutableBytes { raw in
                    let samples = raw.bindMemory(to:Int16.self)
                    for i in 0..<384 {
                        let n = packet*384+i
                        samples[i*2] = Int16(n*97 % 6001-3000).littleEndian
                        samples[i*2+1] = Int16(n*41 % 9001-4500).littleEndian
                    }
                }
                return block
            }
            let normal = try record(60,timed:false,frames:frames,pcm:stereo,coder:.rice,scan:!chapters)
            let extra = try record(60,timed:false,frames:frames,pcm:stereo,coder:chapters ? .rice : .range)
            guard let a = normal.completedSession, let b = extra.completedSession else { throw ArchiveError("Missing test recordings.") }
            precondition(a.segments.map(\.pictureSHA256) == b.segments.map(\.pictureSHA256))
            precondition(a.segments.map(\.soundSHA256) == b.segments.map(\.soundSHA256))
            if chapters {
                precondition(a.ffv1Coder == b.ffv1Coder && normal.sceneScan == nil)
                precondition(extra.sceneScan?.phase == .complete && extra.sceneScan?.throughMS == 60_000)
                precondition(a.segments.map(\.videoFrames) == b.segments.map(\.videoFrames))
                precondition(a.segments.map(\.soundFrames) == b.segments.map(\.soundFrames))
                print("PASS Vision off and on. Both runs saved all 1,500 pictures and 2,880,000 stereo PCM frames with identical decoded hashes.")
                return
            }
            precondition(a.ffv1Coder == nil && b.ffv1Coder == .range)
            let change = Double(extra.checkedBytes-normal.checkedBytes)/Double(normal.checkedBytes)*100
            print(String(format:"PASS identical video and PCM. Checked bytes %lld standard, %lld extra (%+.2f%% on this input).",
                         normal.checkedBytes,extra.checkedBytes,change))
            return
        }
        let duration = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 120
        let timed = CommandLine.arguments.contains("--timed")
        guard (12...300).contains(duration) else { throw ArchiveError("Use 12 to 300 seconds") }
        let silence = Data(repeating:0,count:384*4)
        let coder: FFV1Coder = CommandLine.arguments.contains("--extra") ? .range : .rice
        _ = try record(duration,timed:timed,frames:[(0..<50).map(image)],pcm:[silence],coder:coder)
    }

    private static func record(_ duration: Int,timed: Bool,frames: [[Data]],pcm: [Data],coder: FFV1Coder,
                               scan: Bool = true) throws -> CaptureProgress {
        let root = URL(fileURLWithPath:".build",isDirectory:true).appendingPathComponent("endurance-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        guard try LocalStore.free(root) > 10_000_000_000 + Int64(duration)*30_000_000 else { throw ArchiveError("Skipping for space") }
        let progress = ProgressWatch()
        let options = WriteOptions(maximumMS:timed ? duration*1000 : nil,ffv1Coder:coder)
        let writer = CaptureWriter(destination:root,profile:CaptureProfile(),title:"Synthetic PAL",options:options,
                                   sceneScan:scan ? LiveChapterScan() : nil,update:{ progress.notice($0) })
        print("SIMULATED PAL · \(duration) seconds in real time · 720×576 UYVY and 48 kHz stereo PCM · FFV1 \(coder.rawValue) · Vision \(scan ? "on" : "off")")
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
            pcm[(tick-1)%pcm.count].withUnsafeBytes { a in
                writer.receive(video:false,time:at,bytes:a.baseAddress!,length:a.count,intact:true)
            }
            if tick%5 == 0 {
                let pattern = frames[(tick-1)/(125*15)%frames.count]
                pattern[tick/5%pattern.count].withUnsafeBytes { p in
                    writer.receive(video:true,time:at,bytes:p.baseAddress!,length:p.count,intact:true)
                }
            }
            if tick%2500==0 { writer.mark() }
            latency = max(latency,Double(now()-t)/1_000_000)
        }
        let finish = now()
        let livePrints = progress.printsWhileRecording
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
            if scan && duration >= 60 {
                guard livePrints > 0 else { throw ArchiveError("Vision did not run before Finish.") }
                guard let scan = p.sceneScan, scan.phase == .complete, scan.throughMS == duration*1000 else {
                    throw ArchiveError("Scene scan stopped early. Saved \(p.video) frames and \(p.audio) PCM frames. \(String(describing:p.sceneScan))")
                }
            }
            if duration > 60 { precondition(p.estimatedSeconds != nil) }
        }
        precondition(result.moments.count == duration/20 && result.segments.count == (duration+14)/15)
        precondition(p.checkedBytes == total+p.checkedIndexBytes && p.checkedAudioBytes == Int64(p.audio*4))
        print(String(format:"PASS %d frames, %d PCM sample frames, %d verified parts, %d bookmarks. Final verification took %.3f s after Finish.",p.video,p.audio,p.checked,p.moments,elapsed))
        print(String(format:"Input %lld bytes. FFV1/PCM %lld bytes. %.2f GB/hour for this fixture. Max scheduling slip %.3f ms. Max enqueue time %.3f ms.",mediaBytes,total,Double(total)*3600/Double(duration)/1e9,late,latency))
        return p
    }
}
