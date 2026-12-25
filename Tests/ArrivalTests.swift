// SPDX-License-Identifier: GPL-2.0-or-later
// Optional offline check using only the already saved 12 s Fuji sample.
// No USB access. Only the newly generated scratch folder is retired.
import Foundation

private final class ResultQueue: @unchecked Sendable {
    let events = DispatchSemaphore(value:0)
    private let lock = NSLock()
    private var last = CaptureProgress()
    func notice(_ p: CaptureProgress) {
        lock.withLock { last = p }
        if p.phase == .writing || p.done { events.signal() }
    }
    func wait(done: Bool) throws -> CaptureProgress {
        while events.wait(timeout:.now()+60) == .success {
            let p = lock.withLock { last }
            if p.done || !done { return p }
        }
        throw ArchiveError("Writer did not finish.")
    }
}

@main enum ArrivalTests {
    struct Row {
        let video: Bool
        let offset: Int
        let bytes: Int
        let host: UInt64
        let intact: Bool
        init?(_ line: Substring) {
            let fields = line.split(separator:",",omittingEmptySubsequences:false)
            guard fields.count == 5, let at = Int(fields[1]),let n = Int(fields[2]),let t = UInt64(fields[3]) else { return nil }
            video = fields[0] == "video"
            offset = at * (video ? PALTransport.videoSize : 4)
            bytes = n * (video ? PALTransport.videoSize : 4)
            host = t
            intact = !video || fields[4] == "1"
        }
    }

    static func main() throws {
        let source = URL(fileURLWithPath:"LocalMedia/Fuji-E180-01",isDirectory:true)
        let video = source.appendingPathComponent("frames.uyvy")
        let sound = source.appendingPathComponent("sound.s16le")
        let csv = source.appendingPathComponent("arrivals.csv")
        let lines = try String(contentsOf:csv,encoding:.utf8).split(separator:"\n").dropFirst()
        let rows = lines.compactMap { Row($0) }.sorted { $0.host < $1.host }
        let v = try Data(contentsOf:video,options:.mappedIfSafe)
        let a = try Data(contentsOf:sound,options:.mappedIfSafe)
        let vh = try LocalStore.hash(video), ah = try LocalStore.hash(sound)
        precondition(rows.count == 1800 && rows.count == lines.count)
        precondition(v.count == 248_002_560 && a.count == 2_305_528)
        let root = URL(fileURLWithPath:".build",isDirectory:true).appendingPathComponent("verify-existing-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let results = ResultQueue()
        let writer = CaptureWriter(destination:root,profile:CaptureProfile(),title:"Local replay",update:{ results.notice($0) })
        writer.begin()
        let begun = try results.wait(done:false)
        guard begun.phase == .writing else { throw ArchiveError(begun.warning ?? "Writer unavailable.") }
        for row in rows {
            let buffer = row.video ? v : a
            precondition(row.offset >= 0 && row.offset + row.bytes <= buffer.count)
            buffer.withUnsafeBytes { p in
                writer.receive(video:row.video,time:row.host,bytes:p.baseAddress!.advanced(by:row.offset),length:row.bytes,intact:row.intact)
            }
            if row.video { usleep(4_000) }
        }
        writer.finish()
        let done = try results.wait(done:true)
        guard let folder = done.folder, done.warning == nil else { throw ArchiveError(done.warning ?? "Writer did not return a capture.") }
        let result = try ArchiveSession.read(folder)
        precondition(result.finished && result.segments.count==1 && result.hasIssues)
        let part = result.segments[0]
        precondition(part.videoFrames==299 && part.soundFrames==576382 && part.audioPackets==1501)
        precondition(part.pictureSHA256 == vh && part.soundSHA256 == ah)
        let journal = try String(contentsOf:SegmentPaths(folder,part).journal,encoding:.utf8)
        let accepted = journal.split(separator:"\n").dropFirst().compactMap { PacketInfo($0) }
        let times = accepted.filter(\.video).map(\.sessionMS)
        precondition(accepted.count == rows.count && times[0]==4 && times[150]==6004 && times[151]==6068)
        precondition(part.events.contains { $0.track == "Video" && $0.atMS == 6044 })
        print("PASS 299 frames and 576382 PCM frames checked against the saved tracks. First video \(times[0]) ms. Transition \(times[150]) to \(times[151]) ms. Last \(times.last!) ms.")
        print("Duration \(part.endMS) ms · \(part.events.count) timing notes")
        for event in part.events.prefix(4) { print(event.atMS,event.track,event.reason) }
        let vh2 = try LocalStore.hash(video), ah2 = try LocalStore.hash(sound)
        precondition(vh==vh2 && ah==ah2)
        print("PASS source tracks unchanged. No new capture retained.")
    }
}
