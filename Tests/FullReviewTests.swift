// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A bounded end-to-end transfer exercise for the UI example. All packets
// are synthetic, PCM is digital silence, log observations are a separate
// fixture, and temporary masters are deleted when the run finishes.
enum FullReviewTests {
    private static func field(_ shot: Int) -> Data {
        var bytes = Data(repeating:128,count:PALTransport.videoSize)
        bytes.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to:UInt8.self)
            for i in stride(from:0,to:p.count,by:4) {
                let x = (i/2)%720, y = (i/2)/720
                let t: (UInt8,UInt8,UInt8)
                switch shot {
                case 0: t = y < 360 ? (128,185,180) : (128,78,174)
                case 1: t = (212,35,111)
                case 2: t = y < 270 ? (156,158,82) : (171,93,85)
                case 3: t = x < 340 ? (85,75,156) : (93,157,185)
                default: t = (128,18,128)
                }
                p[i] = t.0; p[i+1] = t.1; p[i+2] = t.2; p[i+3] = t.1
            }
        }
        return bytes
    }

    static func run() throws {
        let start = Date()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewTape-"+UUID().uuidString)
        let folder = root.appendingPathComponent("Source")
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        try LocalStore.directory(folder)
        let tools = try MediaTools.locate()
        var session = ArchiveSession(profile:CaptureProfile())
        session.title = "Silent synthetic tape"
        session.moments = [ArchiveMark(atMS:14_160,name:"A"),ArchiveMark(atMS:48_800,name:"B")]
        let fields = (0..<5).map(field)
        let pcm = Data(repeating:0,count:384*4)
        for t in stride(from:0,to:92_000,by:15_000) {
            let writer = try SegmentWriter(folder:folder,id:session.segments.count+1,start:t)
            for ms in stride(from:t,to:min(t+15_000,92_000),by:8) {
                let sound = IncomingBlock(video:false,hostNS:UInt64(ms+8)*1_000_000,payload:pcm,intact:true)
                try writer.write(TimestampedBlock(source:sound,ms:ms))
                if ms%40 == 0 {
                    let i = ms < 21_000 ? 0 : ms < 42_000 ? 1 : ms < 64_000 ? 2 : ms < 80_000 ? 3 : 4
                    let picture = IncomingBlock(video:true,hostNS:UInt64(ms+40)*1_000_000,payload:fields[i],intact:true)
                    try writer.write(TimestampedBlock(source:picture,ms:ms))
                }
            }
            session.segments.append(try tools.finalize(writer.finish(),folder:folder))
        }
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = 92_000
        try session.save(folder)
        precondition(session.finished && session.lengthMS == 92_000)
        let hashes = session.segments.map(\.masterSHA256)
        var rows = [TapeSample]()
        for s in 0..<92 {
            let kind: TapeSample.Kind = (21..<42).contains(s) ? .idle : s >= 80 ? .dark : .program
            rows.append(TapeSample(startMS:s*1000,endMS:(s+1)*1000,kind:kind,rmsDB:kind == .program ? -17 : -61))
        }
        let report = TapeActivity(durationMS:session.lengthMS,samples:rows,bookmarks:session.moments.map(\.atMS))
        let scan = try TapeScanner.scan(folder:folder,session:session,check:{},progress:{_ in})
        let changes = TapeScenes.identify(frames:scan.frames,activity:report,durationMS:session.lengthMS)
        precondition(scan.frames.count == 92 && changes.contains { $0.atMS == 42_000 && $0.kind == .resume })
        guard let scene = changes.first(where:{ $0.kind == .scene && abs($0.atMS-64_000) <= 1000 }) else {
            throw ArchiveError("Missing visual scene change near 64 seconds. Found \(changes.map(\.atMS)).")
        }
        var plan = TapeEdits()
        plan.removals = plan.suggestions(report.runs,duration:session.lengthMS)
        precondition(plan.cuts.count == 1 && plan.cuts[0].startMS == 22_000 && plan.cuts[0].endMS == 41_000)
        try plan.approve(ApprovedChapter(atMS:64_000,title:"Kväll hemma",suggestedMS:scene.atMS))
        try plan.checked(duration:session.lengthMS,marks:session.moments.map(\.atMS))
        let request = MovieSelection(folder,session:session,cuts:plan.cuts,chapters:plan.chapters)
        let copy = try ReviewJob().export(selections:[request],options:ReviewOptions(destination:root))
        try ChapterExportTests.inspect(copy,tools:tools,starts:[0,45_000],names:["Opening","Kväll hemma"],length:73_000)
        let log: ReviewLog = try LocalStore.load(copy.deletingPathExtension().appendingPathExtension("json"))
        precondition(log.validMap && log.frames == 3650 && log.chapters?[0].movieMS == 45_000)
        precondition(log.sourceMS(at:45_000) == 64_000 && log.movieMS(at:30_000) == nil)
        let after = try ArchiveSession.read(folder)
        precondition(after.segments.map(\.masterSHA256) == hashes && after.moments.count == 2)
        print("PASS 92 s synthetic PAL, \(scan.frames.count) pictures sampled, return 42 s, scene \(scene.atMS) ms, adjusted to 64 s.")
        print("PASS FFprobe audio and video both 73 s, 3,650 pictures, Opening at 0 and Kväll hemma at 45 s, original references unchanged in \(Int(-start.timeIntervalSinceNow)) s.")
    }
}
