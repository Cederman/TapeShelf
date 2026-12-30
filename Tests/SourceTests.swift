// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import AVFoundation

private final class SourceProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var current = CaptureProgress()
    var latest: CaptureProgress { lock.withLock { current } }
    func update(_ progress: CaptureProgress) { lock.withLock { current = progress } }

    @discardableResult
    func wait(_ phase: CaptureProgress.Phase? = nil) throws -> CaptureProgress {
        let until = Date().addingTimeInterval(180)
        while Date() < until {
            let p = latest
            if phase == p.phase || phase == nil && p.done { return p }
            if p.done { throw ArchiveError(p.warning ?? "Recorder stopped before the expected phase.") }
            usleep(2_000)
        }
        throw ArchiveError("Timed out waiting for the recorder.")
    }
}

// Generated test card only. The first field is on odd rows. The bar moves
// once per field. A flash and a stereo impulse coincide every 300 pictures.
@main enum SourceTests {
    static let mode = RecordingFormat.interlaced480
    static let source = RecordingSource(videoID:"local-test-video",audioID:"local-test-audio",format:mode)
    static let profile = CaptureProfile.sourceTimed(mode)

    static func check(_ condition: @autoclosure () throws -> Bool, _ why: String) throws {
        if try !condition() { throw ArchiveError(why) }
    }

    static func picture(_ n: Int) -> Data {
        var data = Data(repeating:128,count:mode.videoSize)
        data.withUnsafeMutableBytes { raw in
            let pixels = raw.bindMemory(to:UInt8.self)
            for y in 0..<mode.height {
                let field = 1 - y%2
                let x = (n*2 + field) % 40 * 16
                let start = y*mode.width*2
                for i in 0..<mode.width {
                    pixels[start+i*2+1] = n%300 == 0 ? 235 : (x..<x+16).contains(i) ? 210 : field == 0 ? 48 : 104
                }
            }
        }
        return data
    }

    static let bars = (1...20).map(picture)
    static let flash = picture(0)
    static func audioIndex(_ frame: Int) -> Int { frame*8008/5 }
    static func samples(_ frame: Int) -> Data {
        let count = audioIndex(frame+1) - audioIndex(frame)
        var data = Data(count:count*4)
        data.withUnsafeMutableBytes { raw in
            let pcm = raw.bindMemory(to:Int16.self)
            for i in 0..<count {
                let click = i == 0 && frame%300 == 0
                pcm[i*2] = click ? 26_000 : Int16(100 + (frame+i)%256)
                pcm[i*2+1] = click ? -18_000 : -Int16(500 + (frame+i)%512)
            }
        }
        return data
    }

    static func timing(_ n: Int, video: Bool, shift: Int = 0) -> SourceTiming {
        // Negative PTS, unrelated host arrivals, distinct source scales.
        let rate: Int32 = video ? 30_000 : 48_000
        let stamp = (video ? n*1001 : audioIndex(n)) + (shift-2000)*Int(rate)/1000
        let duration = video ? 1001 : audioIndex(n+1)-audioIndex(n)
        return SourceTiming(pts:SourceTime(Int64(stamp),rate,epoch:7)!,duration:SourceTime(Int64(duration),rate)!)
    }

    static func packet(_ n: Int, video: Bool, shift: Int = 0) -> IncomingBlock {
        let image = n%300 == 0 ? flash : bars[(n+19)%20]
        return IncomingBlock(video:video,hostNS:UInt64(1_000_000_000+n*40_000_000+(video ? 1_000_000 : 0)),
            payload:video ? image : samples(n),intact:true,presentation:timing(n,video:video,shift:shift))
    }

    static func sample(_ block: IncomingBlock, bottom: Bool = true, rate: Double = 48000,
                       colour: Bool = true) throws -> CMSampleBuffer {
        let t = block.presentation!
        let stamp = CMTime(value:t.pts.value,timescale:t.pts.timescale,flags:.valid,epoch:t.pts.epoch)
        if block.video {
            var image: CVPixelBuffer?
            let options = [kCVPixelBufferBytesPerRowAlignmentKey:256] as CFDictionary
            guard CVPixelBufferCreate(nil,mode.width,mode.height,kCVPixelFormatType_422YpCbCr8,options,&image) == kCVReturnSuccess,
                  let image, CVPixelBufferLockBaseAddress(image,[]) == kCVReturnSuccess else {
                throw ArchiveError("Missing video fixture.")
            }
            let stride = CVPixelBufferGetBytesPerRow(image)
            let base = CVPixelBufferGetBaseAddress(image)!
            precondition(stride > mode.width*2)
            block.payload.withUnsafeBytes { bytes in
                for y in 0..<mode.height {
                    memset(base+y*stride,0xCC,stride)
                    memcpy(base+y*stride,bytes.baseAddress!+y*mode.width*2,mode.width*2)
                }
            }
            CVPixelBufferUnlockBaseAddress(image,[])
            CVBufferSetAttachment(image,kCVImageBufferFieldCountKey,2 as CFNumber,.shouldPropagate)
            CVBufferSetAttachment(image,kCVImageBufferFieldDetailKey,bottom ?
                kCVImageBufferFieldDetailTemporalBottomFirst : kCVImageBufferFieldDetailTemporalTopFirst,.shouldPropagate)
            if colour {
                CVBufferSetAttachment(image,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_SMPTE_C,.shouldPropagate)
                CVBufferSetAttachment(image,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_ITU_R_709_2,.shouldPropagate)
                CVBufferSetAttachment(image,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_601_4,.shouldPropagate)
            }
            CVBufferSetAttachment(image,kCVImageBufferPixelAspectRatioKey,
                [kCVImageBufferPixelAspectRatioHorizontalSpacingKey:8,kCVImageBufferPixelAspectRatioVerticalSpacingKey:9] as CFDictionary,.shouldPropagate)
            let description = try CMVideoFormatDescription(imageBuffer:image)
            let timing = CMSampleTimingInfo(duration:CMTime(value:t.duration.value,timescale:t.duration.timescale),
                                           presentationTimeStamp:stamp,decodeTimeStamp:.invalid)
            return try CMSampleBuffer(imageBuffer:image,formatDescription:description,sampleTiming:timing)
        }
        let count = block.payload.count/mode.audioStride
        let layout = AVAudioChannelLayout(layoutTag:kAudioChannelLayoutTag_Stereo)!
        let format = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:rate,interleaved:true,channelLayout:layout)
        let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(count))!
        pcm.frameLength = pcm.frameCapacity
        block.payload.copyBytes(to:UnsafeMutableRawBufferPointer(start:pcm.int16ChannelData![0],count:block.payload.count))
        let timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:Int32(rate)),presentationTimeStamp:stamp,decodeTimeStamp:.invalid)
        let sample = try CMSampleBuffer(dataBuffer:nil,formatDescription:format.formatDescription,
                                        numSamples:count,sampleTimings:[timing],sampleSizes:[])
        try sample.setDataBuffer(fromAudioBufferList:pcm.audioBufferList)
        return sample
    }

    static func native() throws {
        for video in [true,false] {
            let original = packet(1,video:video)
            let buffer = try sample(original)
            let copy = SourceSamples.copy(buffer,video:video,hostNS:123,format:mode)
            try check(copy?.payload == original.payload && copy?.hostNS == 123 && copy?.presentation == original.presentation,
                      video ? "Native video changed." : "Native PCM changed.")
            try check(SourceSamples.copy(buffer,video:!video,hostNS:0,format:mode) == nil,"Wrong track accepted.")
        }
        let picture = packet(1,video:true)
        try check(SourceSamples.copy(sample(picture,bottom:false),video:true,hostNS:0,format:mode) == nil,
                  "Changed field order accepted.")
        try check(SourceSamples.copy(sample(picture,colour:false),video:true,hostNS:0,format:mode) == nil,
                  "Missing colour accepted.")
        try check(SourceSamples.copy(sample(packet(1,video:false),rate:44100),video:false,hostNS:0,format:mode) == nil,
                  "Changed PCM rate accepted.")
        print("PASS native Core Media buffers, padded rows, alternate fields, stereo layout and source PTS. Changed formats refused.")
    }

    static func math() throws {
        var admission = PresentationAdmission()
        var reordered = PresentationAdmission()
        try check(reordered.accept(timing(0,video:true),video:true) &&
                  !reordered.accept(timing(0,video:true),video:true) &&
                  !reordered.accept(timing(0,video:false,shift:-101),video:false),
                  "Repeated or late packet entered the timeline.")
        let reset = SourceTiming(pts:SourceTime(0,30000,epoch:8)!,duration:timing(0,video:true).duration)
        try check(!reordered.accept(reset,video:true) && SourceTime(1,0) == nil && SourceTime(.max,1) == nil,
                  "Invalid clock accepted.")
        var clock = PresentationTimeline()
        var v = 0, a = 0, parts = 0, last = -15_000
        func count(_ b: TimestampedBlock) throws {
            let expected = b.source.video ? Int64(v)*100_100_000 : Int64(audioIndex(a))*62_500
            try check(b.sessionTicks == expected && b.ms == Int((expected+1_500_000)/3_000_000) && b.event == nil,
                      "Cumulative timestamp drift.")
            if b.ms-last >= 15_000 { parts += 1; last = b.ms }
            if b.source.video { v += 1 } else { a += 1 }
        }
        for i in 0..<324_000 {
            for video in [true,false] {
                let t = timing(i,video:video)
                try check(admission.accept(t,video:video),"Refused valid PTS.")
                clock.append(IncomingBlock(video:video,hostNS:0,payload:Data(),intact:true,presentation:t),timing:t)
                while let b = clock.next(draining:false) { try count(b) }
            }
        }
        while let b = clock.next(draining:true) { try count(b) }
        try check(v == 324_000 && a == v && parts == 720 && clock.latestMS == 10_810_800,"Unexpected clock totals.")
        try check(StorageBudget.planningRate == 23_100_000 && mode.planningRate == 23_000_000,
                  "Incorrect raw storage estimate.")
        print("PASS 3 h 10.8 s, \(v) frames, \(audioIndex(a)) stereo samples, \(parts) part boundaries and no drift.")
    }

    // Switch the decoder on a known picture. A repeated or skipped frame
    // would move the chapter even if the final packet count looked right.
    static func finishMidScan(_ folder: URL, part: SegmentInfo) throws {
        let tools = try MediaTools.locate()
        var switched = false
        func pictures(live: Bool) throws -> [TapeThumbnail] {
            var output = [TapeThumbnail]()
            try TapeScanner.inspect(tools,folder:folder,part:part,review:ChapterScan(media:part.media),
                afterPause:false,phase:{
                    if !live { return .archive }
                    if output.count < part.videoFrames/3 { return .recording }
                    switched = true
                    return .finishing
                },check:{}) { output.append($0) }
            return output
        }
        let reference = try pictures(live:false), result = try pictures(live:true)
        try check(switched && reference.count == part.videoFrames && result.elementsEqual(reference,by:{
            $0.atMS == $1.atMS && $0.rgb == $1.rgb
        }),"Finishing the scan changed a picture or its time.")
        print("PASS Stop during a scan preserves every picture and timestamp across a source gap.")
    }

    static func fixture(_ root: URL, long: Bool) throws {
        let frames = long ? 216_000 : 90
        let reports = SourceProgress()
        var options = WriteOptions()
        options.segmentMS = long ? 15_000 : 1000
        let writer = CaptureWriter(destination:root,profile:profile,options:options,source:source,generation:1) { reports.update($0) }
        writer.begin()
        let first = try reports.wait(.writing)
        guard let folder = first.folder else { throw ArchiveError("No recording folder.") }
        let manifest = try ArchiveSession.read(folder)
        let path = SegmentPaths(folder,SegmentInfo(id:1,startMS:0,endMS:0))
        try check(manifest.media == mode && manifest.activePart == 1 && manifest.format == 2 &&
                  manifest.originNS == nil && first.storage?.rate == mode.planningRate,"Missing durable profile.")
        try check(String(decoding:try LocalStore.readIndex(path.journal),as:UTF8.self) == PacketInfo.header(for:mode),
                  "Missing format or timing in the empty journal.")
        let start = Date()
        for i in 0..<frames {
            let deadline = Date().addingTimeInterval(120)
            while !writer.canRender || reports.latest.stagingBytes > 1_000_000_000 {
                if Date() > deadline || reports.latest.warning != nil || !writer.recording {
                    throw ArchiveError(reports.latest.warning ?? "Encoder failed to drain.")
                }
                usleep(5_000)
            }
            if let issue = reports.latest.warning { throw ArchiveError(issue) }
            let shift = !long && i >= 45 ? 250 : 0
            for video in [true,false] {
                let block = packet(i,video:video,shift:shift)
                let result = try autoreleasepool {
                    return try writer.admit(sample(block),video:video,hostNS:block.hostNS,from:source,generation:1)
                }
                if case .idle = result { throw ArchiveError("Valid packet rejected.") }
            }
            if long && (i+1)%4500 == 0 {
                print("\(i+1) of \(frames) pictures sent, \(reports.latest.checked) parts verified, \(Int(-start.timeIntervalSinceNow)) s elapsed.")
            }
        }
        writer.finish()
        let end = try reports.wait()
        guard let session = end.completedSession, session.finished, end.warning == nil else {
            throw ArchiveError(end.warning ?? "Incomplete recording.")
        }
        try check(session.clockEvidence == nil && session.captureLog == nil && session.originNS == nil &&
                  end.video == frames && end.audio == audioIndex(frames) && session.segments.count == (long ? 480 : 4),
                  "Wrong part, clock or A/V totals.")
        if !long {
            try check(end.sceneScan?.phase == .complete && end.sceneScan?.throughMS == session.segments.last?.endMS,
                      "The scene scan missed checked source-timed parts without a signal log.")
            try finishMidScan(folder,part:session.segments[1])
        }
        let gaps = session.segments.flatMap(\.events)
        try check(gaps.count == (long ? 0 : 2) && gaps.allSatisfy { $0.throughMS == $0.atMS+250 },
                  "Gap moved or was corrected.")
        var pictures = 0, audio = 0, clicks = 0
        for part in session.segments {
            let rows = try PacketInfo.checkedRows(SegmentPaths(folder,part).journal,part:part)
            var v = SHA256(), a = SHA256()
            for row in rows {
                let n = row.video ? pictures : audio
                let shift = !long && n >= 45 ? 250 : 0
                let reference = packet(n,video:row.video,shift:shift)
                let expected = (row.video ? Int64(n)*100_100_000 : Int64(audioIndex(n))*62_500) + Int64(shift)*3_000_000
                try check(row.sessionTicks == expected && row.presentation == reference.presentation &&
                          row.sessionMS == Int((expected+1_500_000)/3_000_000), "Packet position changed.")
                if row.video { v.update(data:reference.payload); pictures += 1 }
                else {
                    if n%300 == 0 {
                        try check(expected == Int64(n)*100_100_000 + Int64(shift)*3_000_000,"Flash and click drifted apart.")
                        clicks += 1
                    }
                    a.update(data:reference.payload)
                    audio += 1
                }
            }
            try check(part.verified && part.pictureSHA256 == LocalStore.digest(v) && part.soundSHA256 == LocalStore.digest(a),
                      "Decoded fields or stereo samples differ from the test card.")
        }
        try check(audio == frames && pictures == frames && clicks == (frames+299)/300,"Missing field or click.")
        print("PASS \(session.segments.count) verified FFV1 parts, \(frames) frames, \(end.audio) stereo samples, \(clicks) synchronized \(clicks == 1 ? "click" : "clicks"), \(session.lengthMS) ms.")
        if long {
            try markers(session,folder:folder,root:root)
        } else {
            let file = folder.deletingLastPathComponent().appendingPathComponent(RecordingFolder.projectName)
            let original = try RecordingProject.load(file)
            var edit = original
            let chapter = ApprovedChapter(atMS:1752,title:"After gap",suggestedMS:1752)
            try edit.edits.approve(chapter)
            _ = try edit.save(to:file,replacing:original)
            let saved = try RecordingProject.load(file)
            try check(saved.edits.chapters == [chapter],"The project moved the marker to a PAL frame.")
            try refused({ _ = try MovieChapter.mapped(saved.edits.chapters,duration:session.lengthMS) },contains:"40 ms")
            try export(session,folder:folder,root:root,chapters:saved.edits.chapters)
            try playback(session,folder:folder)
            let store = CatalogStore(directory:root.appendingPathComponent("Synthetic Shelf"))
            let shelf = try store.commit(CatalogStore.refresh(FamilyCatalog(),specific:[folder]).catalog)
            guard let clip = shelf.tapes.first?.takes.first else { throw ArchiveError("Missing portable test recording.") }
            let plan = try Consolidation(clip:clip)
            let result = try plan.apply(to:shelf,store:store,job:ReviewJob())
            guard let opened = result.session, let master = opened.master else { throw ArchiveError("Missing recording MKV.") }
            try check(master.chapters == saved.snapshot && opened.media == mode && opened.mediaKey == session.mediaKey,
                      "Consolidation changed the source timing, chapters or media key.")
            try check(try RecordingProject.load(file) == saved,"The project changed during consolidation.")
            try playback(opened,folder:folder)
            print("PASS consolidated 480i source, native chapter, original clock and playback after reopening.")
        }
    }

    static func markers(_ session: ArchiveSession, folder: URL, root: URL) throws {
        let reader = try MasterReader(folder:folder,session:session,check:{})
        var chapters = [ApprovedChapter]()
        // Every third flash starts a new part. Seek across those joins
        // and into the last part using the clock of the original card.
        for marker in [0,3,179,360,540,719] {
            let ms = marker*10_010
            let click = samples(marker*300).prefix(4)
            var matches = 0
            try reader.fields([max(0,ms-1)..<(ms+33)],sound:true,check:{}) { field in
                guard field.sourceMS == ms else { return }
                let i = field.pixels.startIndex+9*mode.width*2+1
                try check(field.location?.time == ms && field.pixels[i] == 235 && field.sound.prefix(4) == click,
                          "A flash and its stereo impulse no longer coincide at \(ms) ms.")
                matches += 1
            }
            try check(matches == 1,"Missing or repeated flash at \(ms) ms.")
            chapters.append(ApprovedChapter(atMS:ms,title:"Flash \(marker+1)"))
        }
        print("PASS six synchronized Archive seeks through the final part. Checking the full MKV…")
        try export(session,folder:folder,root:root,chapters:chapters)
    }

    static func playback(_ session: ArchiveSession, folder: URL) throws {
        let reader = try MasterReader(folder:folder,session:session,check:{})
        let buffers = try MasterSamples(media:reader.media)
        var fields = 0, dark = 0, cursor = 0
        var next = CMTime.zero
        var pcm = Data()
        try reader.fields([0..<session.lengthMS],sound:true,check:{}) { field in
            try check(field.timeMS == cursor && field.endMS > cursor && field.pixels.count == mode.videoSize,
                      "Wrong field dimensions or playback time.")
            cursor = field.endMS
            pcm.append(field.sound)
            let sample = try buffers.make(field,audio:.stereo)
            try check(sample.picture.presentationTimeStamp == next && sample.picture.duration > .zero,
                      "Presentation gap or overlap at a field boundary.")
            next = next + sample.picture.duration
            try check(sample.sound?.numSamples == field.sound.count/4,"PCM renderer changed the sample count.")
            if cursor == 17 {
                let still = try sample.image()
                try check(still.width == 640 && still.height == 480,"Still used PAL geometry.")
            }
            if let location = field.location {
                let frame = fields/2
                let t = Int64(fields)*mode.frameTicks/2 + Int64(frame < 45 ? 0 : 250)*SourceTime.perMS
                try check(field.sourceMS == SourceTime.ms(t) && location.time == SourceTime.ms(t-Int64(fields%2)*mode.frameTicks/2),
                          "Rounded each field instead of the session clock.")
                let stamp = CMTime(value:(t+1)/3,timescale:1_000_000_000)
                try check(sample.picture.presentationTimeStamp == stamp,"Display lost the fractional field offset.")
                let row = fields%2 == 0 ? 9 : 8
                let index = row*mode.width*2 + 680*2 + 1
                let luma = field.pixels[field.pixels.startIndex + index]
                try check(luma == (frame == 0 ? 235 : fields%2 == 0 ? 48 : 104),"Fields displayed in the wrong order.")
                fields += 1
            } else {
                dark += field.endMS-field.timeMS
                try check(field.pixels[field.pixels.startIndex+1] == 16,"Picture held through a gap.")
            }
        }
        var expected = Data()
        for i in 0..<90 {
            if i == 45 { expected.append(Data(repeating:0,count:12_000*4)) }
            expected.append(samples(i))
        }
        try check(fields == 180 && dark == 250 && cursor == session.lengthMS && pcm == expected,
                  "Playback moved a marker, filled a master gap or lost PCM.")
        var sought = [Int?]()
        try reader.fields([1004..<1005,1600..<1601,1752..<1753],sound:false,check:{}) { field in
            sought.append(field.location?.time)
        }
        try check(sought == [1001,nil,1752],"Seek crossed a frame or gap boundary.")
        try check(reader.step(from:1490,by:1,check:{}) == 1752 && reader.step(from:1753,by:-1,check:{}) == 1468,
                  "Frame step ignored the source gap.")
        let gap = try SavedMoment(name:"Gap",at:1600,in:session,folder:folder)
        let mark = try SavedMoment(name:"Field",at:1783,in:session,folder:folder)
        try check(gap.frame == nil && gap.uncertain && mark.frame == 16 && mark.part == 2,
                  "A bookmark moved to a different picture.")
        print("PASS 180 displayed fields, both stereo channels, 250 ms preview gap, seeks and bookmarks.")
    }

    static func export(_ session: ArchiveSession, folder: URL, root: URL, chapters: [ApprovedChapter]) throws {
        let movie = root.appendingPathComponent("Joined.mkv")
        let request = try MKVExport(folder:folder,session:session,chapters:chapters,destination:movie)
        try ReviewJob().exportMKV(request)
        let tools = try MediaTools.locate()
        let rate = try tools.text(tools.probe,["-v","error","-select_streams","v:0","-show_entries",
            "stream=avg_frame_rate,r_frame_rate","-of","csv=p=0",movie.path])
        try check(rate.trimmingCharacters(in:.whitespacesAndNewlines) == "\(mode.fps),\(mode.fps)",
                  "Unexpected frame rate in the export. \(rate)")
        // The export verifies every decoded packet. Inspect individual
        // interlace flags on up to 90 pictures as a separate check.
        let flags = try tools.text(tools.probe,["-v","error","-select_streams","v:0","-read_intervals","%+#90","-show_entries",
            "frame=interlaced_frame,top_field_first","-of","csv=p=0",movie.path])
        let frames = flags.split(separator:"\n")
        try check(frames.count == 90 && frames.allSatisfy { $0 == "1,0" },"Field order changed on decode.")
        do { _ = try ReviewJob().export(folder:folder); throw ArchiveError("PAL-only MP4 accepted.") }
        catch { try check(error.localizedDescription.contains("Export MKV"),"Missing MP4 explanation.") }
        print("PASS chaptered MKV with both fields, bottom field first, matching packet timestamps and stereo PCM. PAL-only MP4 refused.")
    }

    static func refused(_ operation: () throws -> Void, contains text: String) throws {
        do { try operation() }
        catch {
            if error.localizedDescription.localizedCaseInsensitiveContains(text) { return }
            throw error
        }
        throw ArchiveError("Expected refusal for \(text).")
    }

    static func admission(_ root: URL) throws {
        let reports = SourceProgress()
        let hold = DispatchSemaphore(value:0), waiting = DispatchSemaphore(value:0), proceed = DispatchSemaphore(value:0)
        var options = WriteOptions()
        options.space = { _ in
            if hold.wait(timeout:.now()) == .success {
                waiting.signal()
                guard proceed.wait(timeout:.now()+10) == .success else { throw ArchiveError("Storage check timed out.") }
            }
            return 5_000_000_000
        }
        let writer = CaptureWriter(destination:root,profile:profile,options:options,source:source,generation:1) { reports.update($0) }
        hold.signal()
        writer.begin()
        try check(waiting.wait(timeout:.now()+10) == .success,"Did not enter preflight.")
        let premature = writer.admit(packet(0,video:true),from:source,generation:1)
        proceed.signal()
        guard case .idle = premature else { throw ArchiveError("Admitted video before the journal was durable.") }
        try reports.wait(.writing)
        for i in 0..<5 {
            for video in [true,false] { writer.admit(packet(i,video:video),from:source,generation:1) }
        }
        let changed = try sample(packet(5,video:true),bottom:false)
        writer.admit(changed,video:true,hostNS:123,from:source,generation:1)
        try check(!writer.recording,"Field order changed without closing admission.")
        writer.admit(packet(5,video:false),from:source,generation:1)
        try reports.wait(.interrupted)
        hold.signal()
        writer.resume(profile:profile,source:source,generation:2)
        try check(waiting.wait(timeout:.now()+10) == .success,"Did not enter Resume.")
        writer.interrupt(generation:2,reason:"Disconnected during Resume")
        proceed.signal()
        // A later matching generation must still be able to resume.
        writer.resume(profile:profile,source:source,generation:3)
        try reports.wait(.writing)
        writer.admit(changed,video:true,hostNS:124,from:source,generation:2)
        try check(writer.recording,"An obsolete format callback stopped the new connection.")
        writer.finish()
        let done = try reports.wait()
        try check(done.completedSession?.finished == true && done.checked == 1 && done.video == 5 && done.audio == audioIndex(5),
                  "Changed or premature data reached the sealed part.")
        print("PASS preflight, field change, loss during Resume and stale format callback.")
    }

    static func lifecycle(_ root: URL) throws {
        let reports = SourceProgress()
        let alternate = RecordingSource(videoID:source.videoID,audioID:"wrong-audio",format:mode)
        let writer = CaptureWriter(destination:root,profile:profile,source:source,generation:1) { reports.update($0) }
        writer.begin()
        try reports.wait(.writing)
        func send(_ range: Range<Int>, shift: Int, generation: UInt64) throws {
            for i in range {
                for video in [false,true] {
                    let block = packet(i,video:video,shift:shift)
                    if case .idle = writer.admit(block,from:source,generation:generation) { throw ArchiveError("Valid source refused.") }
                }
            }
        }
        func resume(_ generation: UInt64) throws {
            writer.resume(profile:profile,source:source,generation:generation)
            try reports.wait(.writing)
        }
        // An arrival-end callback cannot bypass the source clock.
        samples(0).withUnsafeBytes { bytes in
            writer.receive(video:false,time:1,bytes:bytes.baseAddress!,length:bytes.count,intact:true)
        }
        try send(0..<16,shift:0,generation:1)
        writer.pause()
        let paused = try reports.wait(.paused)
        try check(paused.video == 16 && paused.audio == audioIndex(16),"A foreign clock entered the take.")
        writer.resume(profile:profile,source:alternate,generation:2)
        writer.resume(profile:profile,automatic:true,source:source,generation:2)
        writer.resume(profile:profile,source:source,generation:1)
        try check(!writer.recording,"Wrong source, automatic Resume or stale generation admitted.")
        try resume(2)
        writer.interrupt(generation:1,reason:"Stale loss")
        writer.admit(packet(0,video:true),from:alternate,generation:1)
        try send(0..<10,shift:5000,generation:2)
        var wrong = packet(10,video:true,shift:5000)
        wrong.payload.removeLast(2)
        writer.admit(wrong,from:source,generation:2)
        try check(!writer.recording,"Changed picture was admitted.")
        writer.admit(packet(10,video:true,shift:5000),from:source,generation:2)
        let stopped = try reports.wait(.interrupted)
        try check(stopped.video == 26 && stopped.audio == audioIndex(16)+audioIndex(10),"Mismatch crossed the admission lock.")
        try resume(3)
        try send(10..<20,shift:5300,generation:3)
        writer.admit(packet(20,video:false,shift:5300),from:alternate,generation:3)
        try reports.wait(.interrupted)
        try resume(4)
        writer.admit(packet(0,video:true),from:source,generation:4)
        try reports.wait(.interrupted)
        try check(!writer.recording,"Clock reset moved the source backwards.")
        writer.finish()
        let done = try reports.wait()
        guard let session = done.completedSession, let folder = done.folder, session.finished, session.segments.count == 3 else {
            throw ArchiveError(done.warning ?? "Expected three sealed parts.")
        }
        try check(session.manualJoinsMS == [534] && done.video == 36 && done.audio == audioIndex(16)+audioIndex(20),
                  "The manual join lost a packet.")
        try check(session.segments.map { session.resumes(at:$0) } == [false,true,true],
                  "A pause or reconnection failed to break scene comparisons.")
        var starts = [Int64]()
        for part in session.segments {
            let rows = try PacketInfo.checkedRows(SegmentPaths(folder,part).journal,part:part)
            starts.append(rows.first!.sessionTicks!)
        }
        try check(starts == [0,16*mode.frameTicks,26*mode.frameTicks+300*SourceTime.perMS],
                  "Pause or interruption rounded the timeline.")
        let manifest = try String(contentsOf:folder.appendingPathComponent(ArchiveSession.indexName),encoding:.utf8)
        try check(!manifest.contains(source.videoID) && !manifest.contains(source.audioID) && !manifest.contains("Stale loss"),
                  "A local identifier or stale event reached the archive.")
        print("PASS source identity, manual resume, generation, clock reset, exact join and 300 ms interruption.")
    }

    static func shortAudioPackets(_ root: URL) throws {
        // A picture gap can span hundreds of short PCM packets. The
        // player's 25-field queue must still cover its 120 ms pre-roll.
        let folder = try RecordingFolder.create(at:root.appendingPathComponent("VHS short audio"))
        let spool = try SegmentWriter(folder:folder,id:1,start:0,media:mode)
        var expected = Data()
        for ms in 0..<250 {
            let t = SourceTiming(pts:SourceTime(Int64(ms),1000)!,duration:SourceTime(1,1000)!)
            let bytes = Data(repeating:UInt8(ms),count:48*4)
            let block = IncomingBlock(video:false,hostNS:UInt64(ms)*1_000_000,payload:bytes,intact:true,presentation:t)
            try spool.write(TimestampedBlock(source:block,ms:ms,sessionTicks:Int64(ms)*SourceTime.perMS))
            expected.append(bytes)
        }
        guard let written = spool.written else { throw ArchiveError("Missing PCM packets.") }
        let live = RecordedMedia(id:UUID(),folder:folder,sealed:[],current:written,priority:RecordingPriority(),growing:true)
        let reader = try MasterReader(replay:ReplaySource(live))
        var sound = Data(), fields = 0
        try reader.fields([0..<250],sound:true,check:{}) { field in
            try check(field.location == nil && field.pixels[field.pixels.startIndex+1] == 16,"Expected black during a picture gap.")
            sound.append(field.sound)
            fields += 1
        }
        try check(sound == expected && fields <= 16,"Short PCM packets exhausted the playback queue with \(fields) black fields.")
        print("PASS 250 one-millisecond sound packets play across a picture gap in \(fields) fields.")
    }

    static func recovery(_ root: URL) throws {
        let folder = try RecordingFolder.create(at:root.appendingPathComponent("VHS interrupted"))
        var item = ArchiveSession(format:2,projectLayout:1,profile:profile)
        item.activePart = 1
        try item.save(folder)
        let paths = SegmentPaths(folder,SegmentInfo(id:1,startMS:0,endMS:0))
        do {
            let spool = try SegmentWriter(folder:folder,id:1,start:0,media:mode)
            var timeline = PresentationTimeline()
            for n in 0..<20 {
                for video in [true,false] {
                    let p = packet(n,video:video,shift:n < 10 ? 0 : 125)
                    timeline.append(p,timing:p.presentation!)
                }
            }
            while let b = timeline.next(draining:true) { try spool.write(b) }
            guard let written = spool.written else { throw ArchiveError("Missing open part.") }
            let live = RecordedMedia(id:item.id,folder:folder,sealed:[],current:written,priority:RecordingPriority(),growing:true)
            let reader = try MasterReader(replay:ReplaySource(live))
            var fields = 0, sound = Data()
            try reader.fields([0..<167],sound:true,check:{}) { field in
                try check(field.location?.frame == fields/2+1 && field.pixels.count == mode.videoSize,
                          "Replay read the wrong picture from the open part.")
                sound.append(field.sound)
                fields += 1
            }
            var expected = Data()
            for i in 0...5 { expected.append(samples(i)) }
            try check(fields == 10 && sound == expected.prefix(167*48*4),"Replay lost fields or PCM.")
            try check(reader.step(from:0,by:6,check:{}) == 200,"Replay stepped on a PAL grid.")
            // Simulate process exit without a closed part or sidecar.
        }
        let bytes = try LocalStore.readIndex(paths.journal)
        let truncated = bytes.dropLast(9)
        try LocalStore.save(Data(truncated),to:paths.journal)
        let tools = try MediaTools.locate()
        let fresh = try ArchiveRecovery.recover(folder,to:root,tools:tools)
        let copy = try ArchiveSession.read(fresh)
        guard copy.finished, copy.recoveredCopy, copy.format == 2, copy.media == mode, let part = copy.segments.first else {
            throw ArchiveError("Recovery lost the source format.")
        }
        let checked = SegmentPaths(fresh,part)
        try tools.verify(part,movie:checked.master,journal:checked.journal)
        try check(part.videoFrames == 19 && part.soundFrames == audioIndex(20),"Recovery trusted the incomplete row.")
        try check(part.events.filter { $0.throughMS == $0.atMS+125 }.count == 2,"Recovery lost the source gaps.")
        try check(LocalStore.readIndex(paths.journal) == truncated,"Recovery changed the original file.")
        let changed = String(decoding:bytes,as:UTF8.self).replacingOccurrences(of:"UYVY",with:"YUYV")
        try LocalStore.save(Data(changed.utf8),to:paths.journal)
        try refused({ _ = try ArchiveRecovery.recover(folder,to:root,tools:tools) },contains:"no complete media")
        let path = fresh.appendingPathComponent(ArchiveSession.indexName)
        let text = try String(contentsOf:path,encoding:.utf8)
        try LocalStore.save(Data(text.replacingOccurrences(of:"bottomFirst",with:"unknownOrder").utf8),to:path)
        try refused({ _ = try ArchiveSession.read(fresh) },contains:"unsupported")
        try LocalStore.save(Data(text.replacingOccurrences(of:"UYVY",with:"YUYV").utf8),to:path)
        try refused({ _ = try ArchiveSession.read(fresh) },contains:"unsupported")
        print("PASS Replay from an open part and recovery from a truncated journal. Unknown and mismatched formats refused.")
    }

    static func main() {
        setbuf(stdout,nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TapeShelf-source-"+UUID().uuidString)
        do {
            try LocalStore.directory(root)
            defer { try? FileManager.default.removeItem(at:root) }
            let long = CommandLine.arguments.contains("--soak")
            if long { try check(LocalStore.free(root) > 25_000_000_000,"Choose a test volume with 25 GB free.") }
            else {
                try native()
                try math()
                try admission(root)
                try lifecycle(root)
                try shortAudioPackets(root)
                try recovery(root)
            }
            // Consolidation refuses symlinks in a recording path. On
            // macOS the default temporary path often goes through /var.
            if long { try fixture(root,long:true) }
            else {
                let direct = URL(fileURLWithPath:".build",isDirectory:true).resolvingSymlinksInPath()
                    .appendingPathComponent("SourceFixture-"+UUID().uuidString,isDirectory:true)
                try LocalStore.directory(direct)
                defer { try? FileManager.default.removeItem(at:direct) }
                try fixture(direct,long:false)
            }
        } catch { print("FAIL \(error.localizedDescription)"); exit(1) }
    }
}
