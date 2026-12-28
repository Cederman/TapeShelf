// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

extension PreviewTests {
    // A logical 50 seconds of generated input through the real recorder and
    // warning UI. The test clock advances faster than wall time. Data and
    // observations are synthetic. No external device or library is opened.
    static func logChecks() throws {
        let root = URL(fileURLWithPath:".build",isDirectory:true)
            .appendingPathComponent("log-test-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let screen = Screen()
        screen.beginSession()
        screen.levels = PictureValues(contrast:112)
        screen.decoder = DecoderTiming(values:evc_timing(htl:0x802,pll:0x161f1000,alternative:1))
        screen.destination = root
        screen.captureTitle = "Synthetic private title"
        func sample(_ second: Int, blue: Bool) -> MonitorSnapshot {
            var c = IntervalCheck(), pic = PictureEvidence()
            for _ in 0..<4 { c.add(blue ? .absent : .stable(.pal),vertical:!blue,vcr:true,color:!blue) }
            for _ in 0..<25 { pic.add(minY:35,maxY:blue ? 35 : 212,chroma:84) }
            c.peakDB = blue ? -41.7 : -6.1
            c.meanChange = blue ? 0 : 7
            c.across = blue ? 0 : 9
            c.levels.count = 100
            c.levels.y[35] = blue ? 100 : 50
            c.levels.y[212] = blue ? 0 : 50
            return MonitorSnapshot(elapsed:second,interval:1,picture:pic,incomplete:0,longestGapMS:40,
                samples:48000,audio:.left,leftRMS:blue ? -53.4 : -20,rightRMS:-.infinity,
                rails:0,videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:c)
        }
        screen.state = .absent
        screen.picture = ImageRenderer(content:Color(red:0.02,green:0.07,blue:0.82).frame(width:400,height:300)).cgImage
        for n in 1...47 { screen.accept(sample(n,blue:true)) }
        precondition(screen.visibleHint?.phase == .noPicture && !screen.hasCapture)
        try render(MonitorView(screen:screen).frame(width:540,height:460),as:"no-picture")
        screen.resetBlankReading()
        screen.state = .stable(.pal)
        screen.accept(sample(0,blue:false))
        let untouched = try FileManager.default.contentsOfDirectory(atPath:root.path)
        precondition(untouched.isEmpty)
        screen.recordingSetup()
        wait { !screen.capacityPending }
        screen.choice.endPolicy = .shortTest(35)
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .writing || screen.capture?.done == true }
        guard let writer = screen.activeWriter, let folder = screen.capture?.folder else {
            throw ArchiveError(screen.capture?.warning ?? "Missing log test writer.")
        }
        let logURL = folder.appendingPathComponent(CaptureLogInfo.filename)
        func rows() throws -> [CaptureLogEntry] {
            let raw = try Data(contentsOf:logURL)
            guard raw.last == 10 else { throw ArchiveError("Missing complete log line.") }
            return try raw.split(separator:10).map { try JSONDecoder().decode(CaptureLogEntry.self,from:$0) }
        }
        let first = try rows()
        precondition(first.count == 1 && first[0].kind == "opened" && first[0].profile?.contrast == 112)
        precondition(first[0].profile?.htlHex == "00000802" && first[0].profile?.pllHex == "161F1000")
        precondition(first[0].endCountdownSeconds == 15)
        let vid = Data(repeating:128,count:PALTransport.videoSize), pcm = Data(repeating:0,count:384*4)
        let origin: UInt64 = 10_000_000_000
        for s in 1...50 {
            let blue = (3...48).contains(s)
            for n in 0..<25 {
                if !writer.canRender { wait { writer.canRender || !writer.recording } }
                precondition(writer.recording)
                let ns = origin + UInt64((s-1)*25+n)*40_000_000
                for j in 1...5 {
                    pcm.withUnsafeBytes { b in
                        screen.archive(video:false,time:ns+UInt64(j)*8_000_000,bytes:b.baseAddress!,length:b.count,intact:true)
                    }
                }
                vid.withUnsafeBytes { b in
                    screen.archive(video:true,time:ns+40_000_000,bytes:b.baseAddress!,length:b.count,intact:true)
                }
            }
            screen.state = blue ? .absent : .stable(.pal)
            let reading = sample(s,blue:blue)
            screen.accept(reading)
            let host = origin + UInt64(s)*1_000_000_000
            writer.observeInput(CaptureReading(sample:reading,hint:screen.blankReading,at:host))
            if s == 2 {
                writer.mark(host:host)
                wait { screen.capture?.moments == 1 }
                let live = try rows()
                precondition(live.filter { $0.reading != nil }.count == 2 && live.last?.kind == "mark")
                let manifest = try ArchiveSession.read(folder)
                precondition(manifest.captureLog?.sha256 == nil && manifest.closed == nil)
            }
            if s == 17 {
                precondition(screen.visibleHint?.phase == .likelyBlank)
                try render(MonitorView(screen:screen,expanded:true).frame(width:640,height:620),as:"blank-saving")
            }
            if s == 47 {
                precondition(screen.visibleHint?.phase == .possibleEnd && screen.watch.possibleEnd && screen.endRemaining == nil)
                screen.lastFrameAge = 3
                precondition(screen.visibleHint == nil)
                screen.lastFrameAge = nil
                try render(MonitorView(screen:screen,expanded:true).frame(width:540,height:460),as:"possible-end")
                try render(HistoryCard(history:DeliveryHistory(screen.recent),blank:screen.visibleHint,close:{}),as:"end-history")
            }
            if s >= 49 { precondition(screen.visibleHint == nil) }
            precondition(writer.recording && screen.endRemaining == nil)
            RunLoop.main.run(until:Date().addingTimeInterval(0.002))
        }
        screen.finishCapture()
        wait { screen.capture?.done == true }
        let saved = try ArchiveSession.read(folder)
        let log = try rows(), checksum = try LocalStore.hash(logURL)
        guard let info = saved.captureLog else { throw ArchiveError("Missing log metadata.") }
        precondition(saved.finished && saved.hasIssues && info.issue == nil && info.sha256 == checksum)
        precondition(info.entries == log.count && info.measurements == 50 && saved.evidence?.windows == 50)
        precondition(log.contains { $0.kind == "control" && $0.reason == "possibleEnd" })
        precondition(log.last?.kind == "closed" && log.last?.videoFrames == 1250 && log.last?.pcmFrames == 2400000)
        precondition(log.enumerated().allSatisfy { $0.element.seq == $0.offset+1 && $0.element.schemaVersion == 1 &&
            $0.element.sessionID == saved.id && $0.element.tapeID == saved.tapeID })
        precondition(log.filter { $0.kind == "blankHint" }.compactMap(\.reason) == ["likelyBlank","possibleEnd"])
        precondition(log.filter { $0.kind == "blankCleared" }.count == 1)
        precondition(log.first { $0.kind == "markFrame" }?.markID == saved.moments.first?.id && saved.moments.first?.frame == 50)
        for code in ["possibleEnd","idleVideo","unstableSync"] {
            let list = saved.events.filter { $0.code == code }
            precondition(list.count == 1 && list.first?.atMS == 2000 && list.first?.throughMS == 48000)
        }
        let content = try String(contentsOf:logURL,encoding:.utf8)
        precondition(!content.contains(saved.title) && !content.contains(root.path))
        let packets = try saved.segments.map { try PacketInfo.checkedRows(SegmentPaths(folder,$0).journal,part:$0).filter(\.video) }
        for r in log where r.reading != nil {
            guard let part = r.part, let f = r.frame, let m = r.reading else { fatalError("Missing frame reference") }
            let p = packets[part-1][f-1]
            precondition(r.frameHostNS == String(p.host) && r.frameMS == p.sessionMS)
            precondition(m.rightRMSDBFS == nil && m.lumaP01 == 35 && m.lumaP99 == (m.idleFrames == 0 ? 212 : 35))
            precondition(r.atMS + 1000 == r.throughMS && r.observationOverlapsStart == false)
        }
        try render(CaptureReport(item:saved,folder:folder),as:"log-report")
        let recovered = try ArchiveRecovery.recover(folder,to:root,tools:MediaTools.locate())
        let restored = try ArchiveSession.read(recovered)
        let restoredHash = try LocalStore.hash(recovered.appendingPathComponent(CaptureLogInfo.filename))
        precondition(restored.id != saved.id && restored.captureLog == info && restoredHash == checksum)
        // Keep only generated metadata (never a movie) for the reader tests.
        let fixtures = URL(fileURLWithPath:".build/test-log07",isDirectory:true)
        try FileManager.default.createDirectory(at:fixtures,withIntermediateDirectories:true)
        for name in [CaptureLogInfo.filename,ArchiveSession.indexName] + saved.segments.map({ $0.stem+".csv" }) {
            try LocalStore.save(Data(contentsOf:folder.appendingPathComponent(name)),to:fixtures.appendingPathComponent(name))
        }
        print("PASS 50 synthetic seconds, 1250 video frames, 2400000 PCM frames, \(log.count) log records. Live read, two hints, return, one merged range, 50 exact anchors, SHA-256, recovery, no title or paths.")
        let take = TakeLink(saved,at:folder)
        _ = try CatalogStore.relink(take,at:folder)
        try LocalStore.save(Data("replaced\n".utf8),to:logURL)
        do {
            _ = try CatalogStore.relink(take,at:folder)
            fatalError("Changed log unexpectedly matched.")
        } catch { precondition(error.localizedDescription.contains("recording log")) }
        // Check a retained reading that overlaps the start of the buffer.
        screen.returnToPreview()
        screen.recordingSetup()
        wait { !screen.capacityPending }
        screen.choice.wait = true
        screen.choice.includeLeadIn = true
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .armed }
        guard let armed = screen.activeWriter else { throw ArchiveError("Missing armed writer.") }
        armed.observeInput(CaptureReading(sample:sample(0,blue:true),hint:BlankReading(),at:origin-1))
        for n in 1...12 {
            let t = origin + UInt64(n)*40_000_000
            vid.withUnsafeBytes { b in screen.archive(video:true,time:t,bytes:b.baseAddress!,length:b.count,intact:true) }
        }
        armed.observeInput(CaptureReading(sample:sample(1,blue:false),hint:BlankReading(),at:origin+480_000_000))
        precondition(screen.capture?.folder == nil)
        armed.trigger(manual:true)
        wait { screen.capture?.phase == .writing }
        screen.finishCapture()
        wait { screen.capture?.done == true }
        let bufferedURL = screen.capture!.folder!.appendingPathComponent(CaptureLogInfo.filename)
        let buffered = try Data(contentsOf:bufferedURL).split(separator:10)
            .map { try JSONDecoder().decode(CaptureLogEntry.self,from:$0) }.filter { $0.kind == "sample" }
        precondition(buffered.count == 1 && buffered.first?.observationOverlapsStart == true && buffered.first?.atMS == 0)
        precondition(buffered.first?.reading?.endHostNS == String(origin+480_000_000))
        print("PASS saved-log recheck, changed log refused, armed history filtered to the buffered interval, overlapping first sample identified.")
    }
}
