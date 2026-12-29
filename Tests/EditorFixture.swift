// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// An opt-in, playable Interface Lab project. The display reads SS.FF (25 fps).
// Generate one part at a time so the 92-second exercise fits on a small disk.
enum EditorFixture {
    static func generate(in root: URL, withLog: Bool = false) throws {
        try LocalStore.directory(root)
        let capture = try RecordingFolder.create(at:root.appendingPathComponent("VHS Timeline rehearsal"))
        let tools = try MediaTools.locate()
        var session = ArchiveSession(profile:CaptureProfile())
        session.title = "Timeline rehearsal"
        session.projectLayout = 1
        let dark = CommandLine.arguments.contains("--dark")
        let colors = [(94,132,88),(96,70,181),(180,93,76),(160,132,172),(128,17,128),(128,21,128)]
        let cards = colors.map { u,y,v -> Data in
            var data = Data(count:PALTransport.videoSize)
            data.withUnsafeMutableBytes { region in
                let word = UInt32(u | y << 8 | v << 16 | y << 24).littleEndian
                region.initializeMemory(as:UInt32.self,repeating:word)
            }
            return data
        }
        for start in stride(from:0,to:92_000,by:15_000) {
            guard try LocalStore.free(root) > 500_000_000 else { throw ArchiveError("Free some space for the test card.") }
            let writer = try SegmentWriter(folder:capture,id:session.segments.count+1,start:start)
            for ms in stride(from:start,to:min(92_000,start+15_000),by:8) {
                if ms%40 == 0 {
                    let card = cards[ms < 22_000 ? 0 : ms < 41_000 ? 1 : ms < 64_000 ? 2 : 3]
                    let block = IncomingBlock(video:true,hostNS:UInt64(ms+40)*1_000_000,
                                              payload:dark && ms >= 22_000 ? cards[4+ms/40%2] : picture(card,ms:ms),intact:true)
                    try writer.write(TimestampedBlock(source:block,ms:ms))
                }
                // Distinct low-level stereo counters, no microphone or music.
                var sound = Data(count:384*4)
                if !dark || ms < 22_000 {
                    sound.withUnsafeMutableBytes { region in
                        let bytes = region.bindMemory(to:UInt8.self)
                        for i in stride(from:0,to:bytes.count,by:4) {
                            bytes[i] = UInt8(truncatingIfNeeded:ms/40)
                            bytes[i+2] = UInt8(truncatingIfNeeded:ms/8)
                        }
                    }
                }
                let block = IncomingBlock(video:false,hostNS:UInt64(ms+8)*1_000_000,payload:sound,intact:true)
                try writer.write(TimestampedBlock(source:block,ms:ms))
            }
            let part = try tools.finalize(writer.finish(),folder:capture)
            session.segments.append(part)
            try FileManager.default.removeItem(at:SegmentPaths(capture,part).staging)
        }
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = 92_000
        if dark || withLog { session.captureLog = try darkLog(in:capture,session:session) }
        try session.finishRecording(in:capture)
        if CommandLine.arguments.contains("--missing-tape") {
            var book = FamilyCatalog()
            var offline = session
            offline.id = UUID()
            offline.tapeID = UUID()
            offline.title = "Offline rehearsal"
            try book.include(offline,at:root.appendingPathComponent("Unavailable/Capture"))
            book.tapes[0].label.notes = "From the sleeve\nSecond line"
            _ = try CatalogStore(directory:root.appendingPathComponent("Shelf")).commit(book)
        }
        let ending = CommandLine.arguments.contains("--trim-ending")
        let multiple = CommandLine.arguments.contains("--trim-multiple")
        if CommandLine.arguments.contains("--edited") || ending || multiple {
            let file = capture.deletingLastPathComponent().appendingPathComponent(RecordingFolder.projectName)
            var project = try RecordingProject.load(file)
            let ranges = ending ? [22_040..<41_000,41_000..<64_000,64_000..<92_000] :
                multiple ? [0..<4_000,22_000..<41_000,75_000..<92_000] : [22_000..<41_000]
            for range in ranges {
                project.edits.include(.init(cut:ReviewedCut(startMS:range.lowerBound,endMS:range.upperBound,reason:"Test interval")))
            }
            try project.edits.approve(ApprovedChapter(atMS:ending ? 14_000 : 64_000,title:"Lakeside"))
            try LocalStore.save(try project.bytes(),to:file)
        }
    }

    // Synthetic one-second observations for a quiet but flickering ending.
    private static func darkLog(in capture: URL,session: ArchiveSession) throws -> CaptureLogInfo {
        let log = try CaptureLog(folder:capture,sessionID:session.id)
        func row(_ kind: String,_ ms: Int) -> CaptureLogEntry {
            CaptureLogEntry(seq:0,kind:kind,sessionID:session.id,tapeID:session.tapeID,loggedUTC:"",atMS:ms)
        }
        try log.append(row("opened",0),checkpoint:true)
        for ms in stride(from:22_000,to:92_000,by:1000) {
            var sample = row("sample",ms)
            sample.throughMS = ms+1_000
            sample.reading = CaptureReading(endHostNS:String((ms+1000)*1_000_000),intervalMS:1_000,
                classification:"quietSource",blankState:"watching",idleRunMS:0,playbackSeen:false,
                polls:4,stablePAL:4,failedReads:0,vcr:0,vcrPolls:4,colour:0,colourPolls:4,
                videoFrames:25,incompleteFrames:0,idleFrames:0,videoUSBErrors:0,audioUSBErrors:0,
                shortFields:0,longFields:0,longestFrameMS:40,meanLumaChange:4,spatialLumaDifference:2,
                slantedFrames:0,analysedFrames:25,chromaRowDifference:0,lumaSamples:1_000,lumaP01:17,
                lumaP99:21,lowLimitSamples:0,highLimitSamples:0,pcmFrames:48000,leftFullScale:0,
                rightFullScale:0,flags:[],tapeFlag:false,quietCamera:true,audioStatus:"digital silence")
            try log.append(sample,checkpoint:false)
        }
        try log.append(row("closed",session.incomingMS),checkpoint:true)
        try log.close()
        return log.info
    }

    private static func picture(_ card: Data, ms: Int) -> Data {
        var data = card
        data.withUnsafeMutableBytes { region in
            let pixels = region.bindMemory(to:UInt32.self)
            func fill(_ x: Int,_ y: Int,_ w: Int,_ h: Int) {
                for row in y..<(y+h) {
                    let index = row*360+x/2
                    pixels.baseAddress!.advanced(by:index).update(repeating:0xeb80eb80,count:w/2)
                }
            }
            let digits = [0x3f,0x06,0x5b,0x4f,0x66,0x6d,0x7d,0x07,0x7f,0x6f]
            let segments = [(0,0,80,12),(68,0,12,80),(68,80,12,80),(0,148,80,12),
                            (0,80,12,80),(0,0,12,80),(0,74,80,12)]
            for (i,n) in [ms/10000,ms/1000%10,ms%1000/400,ms%1000/40%10].enumerated() {
                for (j,box) in segments.enumerated() where digits[n] & (1<<j) != 0 {
                    fill(118+i*124+(i >= 2 ? 32 : 0)+box.0,208+box.1,box.2,box.3)
                }
            }
            fill(350,348,20,20)
            fill(80,460,ms*560/92_000,10)
        }
        return data
    }
}
