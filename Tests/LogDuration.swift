// SPDX-License-Identifier: GPL-2.0-or-later
// Fast, metadata-only run. No hardware, media, encoder or family index.
// Exercise the same detector, conversion, append and sync as the live app.
import Foundation

@main
enum LogDuration {
    static func main() throws {
        let folder = URL(fileURLWithPath:".build",isDirectory:true)
            .appendingPathComponent("signal-duration-" + UUID().uuidString,isDirectory:true)
        try LocalStore.directory(folder)
        defer { try? FileManager.default.removeItem(at:folder) }
        let started = Date()
        var session = ArchiveSession(profile:CaptureProfile())
        let source = try CaptureLog(folder:folder,sessionID:session.id)
        let origin: UInt64 = 9_007_199_254_740_993 // an odd integer above the exact JS Number limit
        func row(_ kind: String, _ at: Int) -> CaptureLogEntry {
            CaptureLogEntry(seq:0,kind:kind,sessionID:session.id,tapeID:session.tapeID,
                            loggedUTC:"",atMS:at,originHostNS:String(origin))
        }
        var first = row("opened",0)
        first.profile = session.profile
        first.format = CaptureFormat()
        first.detectionRule = "palIdleV1"
        try source.append(first,checkpoint:true)
        var detector = BlankDetector()
        var counts = [String:Int]()
        let seconds = 3*3600
        for n in 0..<seconds {
            // Each simulated hour has a quiet lens view, an opening without
            // confirmed playback, an idle gap, and a return after that gap.
            let i = n % 3600
            let lens = i < 180
            let blue = (180..<240).contains(i) || (1200..<1290).contains(i)
            let quiet = (1500..<2100).contains(i)
            let badUSB = (2500..<2560).contains(i)
            let tone = (2800..<2890).contains(i)
            let flat = blue || badUSB || tone
            var c = IntervalCheck(), pic = PictureEvidence()
            for _ in 1...4 {
                c.add(flat ? .absent : .stable(.pal),vertical:!flat,vcr:!lens,color:!flat)
            }
            for _ in 1...25 { pic.add(minY:35,maxY:flat ? 35 : 218,chroma:84) }
            c.peakDB = lens || quiet ? -68 : (blue || badUSB ? -41.7 : -6.1)
            c.rightPeakDB = -66
            c.meanChange = flat || quiet ? 0 : 7
            c.across = flat ? 0 : 9
            c.levels.count = 100
            c.levels.y[35] = flat ? 100 : 50
            c.levels.y[218] = flat ? 0 : 50
            c.transport = ["field1Runs":25,"field2Runs":25,"videoPacketErrors":badUSB ? 1 : 0,
                           "videoBytes":20_736_000,"audioBytes":192000,"audioPackets":125]
            let rms = lens || quiet ? -76.0 : (blue || badUSB ? -53.4 : -20.0)
            let s = MonitorSnapshot(elapsed:n+1,interval:1,picture:pic,incomplete:0,longestGapMS:40,
                samples:48000,audio:rms < -62 ? .quiet : .left,leftRMS:rms,rightRMS:-79,
                rails:0,videoErrors:badUSB ? 1 : 0,audioErrors:0,shortRuns:0,longRuns:0,check:c)
            let hint = detector.add(s)
            switch i {
            case 194..<240: precondition(hint.phase == .noPicture)
            case 1214..<1244: precondition(hint.phase == .likelyBlank)
            case 1244..<1290: precondition(hint.phase == .possibleEnd)
            default: precondition(hint.headline == nil)
            }
            let host = origin + UInt64(n+1)*1_000_000_000
            var entry = row("sample",n*1000)
            entry.throughMS = (n+1)*1000
            entry.reading = CaptureReading(sample:s,hint:hint,at:host)
            precondition(entry.reading?.endHostNS == String(host))
            counts[hint.phase.rawValue,default:0] += 1
            try source.append(entry,checkpoint:false)
        }
        try source.append(row("closed",seconds*1000),checkpoint:true)
        try source.close()
        session.captureLog = source.info
        session.incomingMS = seconds*1000
        session.closed = Date()
        try session.save(folder)
        let hash = try CaptureLog.checkedHash(folder,expected:source.info.sha256)
        let stored = try ArchiveSession.read(folder)
        precondition(stored.captureLog?.sha256 == hash && source.info.measurements == seconds &&
                     source.info.entries == seconds+2)
        let file = folder.appendingPathComponent(CaptureLogInfo.filename)
        let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize!
        let elapsed = Date().timeIntervalSince(started)
        print(String(format:"PASS three hours of simulated signal only. %d readings, %d bytes in %.3f s including sync and integrity checks.",seconds,size,elapsed))
        print("PASS per-second state totals",counts.sorted { $0.key < $1.key })
        // Re-open with the independent streaming reader and verify the full
        // CSV, including one integer host clock beyond binary64 precision.
        let check = Process()
        check.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        check.arguments = ["python3","-B","-c","""
            import csv,sys,subprocess
            tool=[sys.executable,'-B','Tools/read_capture_log.py',sys.argv[1],'--verify','--csv']
            with subprocess.Popen(tool,stdout=subprocess.PIPE,text=True) as p:
                for n,line in enumerate(csv.DictReader(p.stdout),1):
                    assert int(line['throughMS']) == n*1000
                    assert line['reading.endHostNS'] == str(9007199254740993+n*1000000000)
                    assert int(line['reading.transport.videoPacketErrors']) == int(2500 <= (n-1)%3600 < 2560)
                assert p.wait() == 0 and n == 10800
            print('PASS 10,800 CSV rows checked against simulated timestamps and transport errors.')
            """,folder.path]
        try check.run()
        check.waitUntilExit()
        precondition(check.terminationStatus == 0)
    }
}
