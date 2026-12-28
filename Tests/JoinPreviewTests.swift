// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import Foundation

extension PreviewTests {
    // Every 40 ms has a recognizable luma and a matching left-channel
    // sample. Include separate gaps and force a join across original parts.
    private static func masters(_ folder: URL) throws -> ArchiveSession {
        let tools = try MediaTools.locate()
        var session = ArchiveSession(profile:CaptureProfile())
        let frames = (0..<32).map { i in
            var image = Data(repeating:128,count:PALTransport.videoSize)
            image.withUnsafeMutableBytes { region in
                let pixels = region.bindMemory(to:UInt8.self)
                for x in stride(from:1,to:pixels.count,by:2) { pixels[x] = UInt8(20+6*i) }
            }
            return image
        }
        for start in [0,4000] {
            let writer = try SegmentWriter(folder:folder,id:session.segments.count+1,start:start)
            for ms in stride(from:start,to:start+4000,by:8) {
                let value = ms/40%32
                if ms%40 == 0 && ms != 2000 {
                    let picture = IncomingBlock(video:true,hostNS:UInt64(ms+40)*1_000_000,payload:frames[value],intact:true)
                    try writer.write(TimestampedBlock(source:picture,ms:ms))
                }
                if !(2480..<2520).contains(ms) {
                    var pcm = Data(repeating:0,count:384*4)
                    for i in stride(from:0,to:pcm.count,by:4) {
                        pcm[i] = UInt8(value)
                        pcm[i+2] = UInt8(value+64)
                    }
                    let audio = IncomingBlock(video:false,hostNS:UInt64(ms+8)*1_000_000,payload:pcm,intact:true)
                    try writer.write(TimestampedBlock(source:audio,ms:ms))
                }
            }
            let part = try tools.finalize(writer.finish(),folder:folder)
            session.segments.append(part)
            try FileManager.default.removeItem(at:SegmentPaths(folder,part).staging)
        }
        session.closed = Date()
        try session.save(folder)
        return session
    }

    private static func fieldChecks(_ folder: URL, _ session: ArchiveSession, _ joined: AuditionPlan) throws {
        let reader = try MasterReader(folder:folder,session:session,check:{})
        let samples = try MasterSamples()
        for ranges in [[0..<8000],joined.ranges,[3987..<4051],[7999..<8000]] {
            var elapsed = 0
            try reader.fields(ranges,sound:true,check:{}) { field in
                let source = field.sourceMS, index = source/40
                if ranges == joined.ranges { precondition(source == joined.sourceMS(elapsed)) }
                precondition(elapsed == field.timeMS && field.endMS > elapsed)
                precondition(field.pixels.count == PALTransport.videoSize && field.sound.count == (field.endMS-elapsed)*192)
                let y = field.pixels[field.pixels.startIndex+1]
                precondition(y == UInt8(index == 50 ? 16 : 20+6*(index%32)))
                for mode in ReviewOptions.Audio.allCases {
                    let sample = try samples.make(field,audio:mode)
                    guard let audio = sample.sound, let block = audio.dataBuffer else { throw ArchiveError("Missing PCM.") }
                    precondition(sample.picture.presentationTimeStamp == audio.presentationTimeStamp)
                    precondition(audio.numSamples == (field.endMS-elapsed)*48)
                    var pair = [UInt8](repeating:0,count:4)
                    precondition(CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:4,destination:&pair) == noErr)
                    let left = index == 62 ? 0 : UInt8(index%32)
                    precondition(pair == [left,0,index == 62 || mode == .mono ? left : left+64,0])
                }
                elapsed = field.endMS
            }
            precondition(elapsed == ranges.reduce(0) { $0 + $1.count })
        }
        print("PASS 50p fields and matching mono/stereo PCM, black or silence only on the missing track, partial ticks, part and cut boundaries.")
    }

    // Only the route change is simulated. AVPlayer decodes the title and
    // the same HLS presentation the TV would request over the network.
    @MainActor static func archiveAirPlay(_ deck: FamilyPlayer, _ anchor: Int, _ cut: ReviewedCut) throws {
        func prepare() throws -> AVPlayer {
            let choice = deck.chooseTV()
            deck.pickerChanged(true)
            precondition(choice != nil && deck.live?.airPickerOpen == true && !deck.onTV)
            deck.pickerChanged(false)
            wait { deck.tvReady || deck.tvIssue != nil }
            guard let tv = deck.tv else { throw ArchiveError(deck.tvIssue ?? "No AirPlay player.") }
            precondition(choice === tv.player && deck.live?.airPickerOpen == false && !deck.onTV)
            precondition(!tv.player.allowsExternalPlayback && tv.player.isMuted && !tv.streaming)
            return tv.player
        }
        let player = try prepare()
        precondition(deck.muteAction == (deck.muted ? "Unmute Mac playback" : "Mute Mac playback"))
        deck.externalPlaybackChanged(true)
        precondition(deck.waitingForTVPlay && !deck.running && deck.tvMessage != nil)
        wait { player.timeControlStatus == .playing && (player.currentItem?.presentationSize.width ?? 0) > 0 }
        guard let card = player.currentItem, let title = card.asset as? AVURLAsset else { throw ArchiveError("Missing title.") }
        precondition(title.url.host == "127.0.0.1" && !title.url.isFileURL)
        precondition(card.tracks.map { $0.assetTrack?.mediaType } == [.video])
        precondition(card.presentationSize == CGSize(width:1920,height:1080))
        precondition(deck.point == anchor && deck.live?.reviewAudio == false)
        player.seek(to:card.duration-CMTime(value:1,timescale:2),toleranceBefore:.zero,toleranceAfter:.zero)
        wait { card.currentTime().seconds > 2 }
        wait { card.currentTime().seconds < 2 && player.timeControlStatus == .playing }
        precondition(player.currentItem === card && deck.waitingForTVPlay && deck.point == anchor)
        deck.seek(2200)
        precondition(deck.still()?.1 == 2200 && deck.tv?.streaming == false)
        deck.toggle()
        wait { deck.point >= 2300 && !deck.pendingSeek || deck.tvIssue != nil }
        guard let item = player.currentItem, let url = (item.asset as? AVURLAsset)?.url else {
            throw ArchiveError(deck.tvIssue ?? "Missing AirPlay stream.")
        }
        precondition(url.host == "127.0.0.1" && url.pathExtension == "m3u8")
        precondition(abs(item.duration.seconds-8) < 0.02 && deck.running && deck.onTV && deck.live?.reviewAudio == true)
        precondition(deck.muteAction == (deck.muted ? "Unmute TV playback" : "Mute TV playback"))
        precondition(!deck.waitingForTVPlay && title.url.path != url.path)
        deck.pause()
        deck.externalPlaybackChanged(true)
        precondition(player.currentItem === item && !deck.waitingForTVPlay)
        for t in [40,4780,3320,6120] { deck.seek(t) }
        wait { !deck.pendingSeek }
        precondition(abs(item.currentTime().seconds-6.12) < 0.002 && deck.still()?.1 == 6120)
        deck.preview(cut:cut,skip:true)
        wait { deck.point >= cut.endMS || !deck.auditioning }
        precondition(deck.onTV && deck.auditioning && deck.point < deck.length && deck.tvIssue == nil)
        deck.pause()
        wait { !deck.pendingSeek }
        precondition(deck.point == 6120 && deck.tv?.streaming == true)
        deck.externalPlaybackChanged(false)
        wait { !deck.pendingSeek }
        precondition(player.currentItem == nil && deck.tv == nil && deck.master?.current?.stamp == 6120)
        precondition(deck.muteAction.hasSuffix("Mac playback"))

        // Start on the Mac, then select the TV. No title should interrupt
        // playback. Disconnecting hands the clock back to the original.
        deck.seek(anchor)
        wait { !deck.pendingSeek }
        let next = try prepare()
        deck.play()
        deck.externalPlaybackChanged(true)
        wait { deck.point > anchor+200 || deck.tvIssue != nil }
        precondition(deck.onTV && !deck.waitingForTVPlay && next.timeControlStatus == .playing)
        let handoff = deck.point
        deck.externalPlaybackChanged(false)
        wait { deck.point > handoff+150 && !deck.pendingSeek }
        precondition(deck.running && !deck.onTV && next.currentItem == nil)
        deck.pause()
        deck.seek(anchor)
        wait { !deck.pendingSeek }
        _ = try prepare()
        deck.externalPlaybackChanged(true)
        deck.play()
        deck.captureChanged(true)
        precondition(deck.tv == nil && !deck.running && !deck.auditioning && deck.live?.reviewAudio == false)
        deck.captureChanged(false)
        wait { !deck.pendingSeek }
        print("PASS in-memory Archive AirPlay on loopback, title, seek, preview join, both playback orders, pause, disconnect and capture priority.")
    }

    @MainActor static func joinChecks() throws {
        let length = 8000, anchor = 4120
        let cut = ReviewedCut(startMS:3200,endMS:5600,reason:"Test gap")
        let joined = AuditionPlan(length:length,at:cut.startMS,resume:cut.endMS)!
        let unchanged = AuditionPlan(length:length,at:cut.startMS)!
        precondition(joined.ranges == [800..<3200,5600..<8000] && joined.duration == 4800)
        precondition(joined.sourceMS(-1) == 800 && joined.sourceMS(2399) == 3199)
        precondition(joined.sourceMS(2400) == 5600 && joined.sourceMS(4800) == length)
        precondition(unchanged.ranges == [800..<5600] && unchanged.sourceMS(2400) == cut.startMS)
        precondition(AuditionPlan(length:length,at:0,resume:1000)?.ranges == [1000..<3400])
        precondition(AuditionPlan(length:length,at:440,resume:length)?.ranges == [0..<440])
        precondition(AuditionPlan(length:length,at:length)?.ranges == [5600..<length])
        precondition(AuditionPlan(length:13,at:1)?.ranges == [0..<13])
        precondition(AuditionPlan(length:length,at:4000,origin:4000)?.ranges == [4000..<6400])
        precondition(AuditionPlan(length:length,at:4120,origin:4000)?.ranges == [4000..<6520])
        precondition(AuditionPlan(length:length,at:3999,origin:4000) == nil)
        precondition(AuditionPlan(length:length,at:0,resume:length) == nil)
        precondition(AuditionPlan(length:length,at:-1) == nil)
        precondition(AuditionPlan(length:length,at:5,resume:4) == nil)
        precondition(AuditionPlan(length:length,at:Int.max) == nil)
        print("PASS preview clock, joins, leading and trailing edits, partial last frame, invalid ranges.")

        let root = URL(fileURLWithPath:".build",isDirectory:true)
            .appendingPathComponent("join-fixture-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let session = try masters(root)
        let before = try FileManager.default.subpathsOfDirectory(atPath:root.path).sorted()
        try fieldChecks(root,session,joined)
        let screen = Screen(), subject = FamilyPlayer()
        defer { subject.clear() }
        subject.live = screen
        subject.muted = true
        subject.load(clip:session.id,folder:root,duration:length,session:session)
        subject.preview(cut:cut,skip:true)
        precondition(!subject.available && !subject.auditioning)
        subject.seek(anchor)
        wait { subject.available || subject.message != nil }
        guard subject.available else { throw ArchiveError(subject.message ?? "Original unavailable.") }
        precondition(subject.master?.current?.stamp == anchor && subject.tv == nil)
        subject.seek(3987)
        for (offset,expected) in [(1,4000),(-1,3960),(-1,3920)] {
            precondition(subject.stepFrame(offset))
            wait { !subject.pendingSeek }
            precondition(subject.point == expected && subject.master?.current?.stamp == expected && !subject.running)
        }
        subject.seek(0)
        precondition(subject.stepFrame(-1) && subject.point == 0)
        subject.seek(length-40)
        precondition(subject.stepFrame(1) && subject.point == length-40)
        subject.seek(anchor)
        wait { !subject.pendingSeek }
        subject.preview(cut:ReviewedCut(startMS:0,endMS:length,reason:"All"),skip:true)
        subject.preview(cut:ReviewedCut(startMS:1,endMS:length,reason:"Off grid"),skip:true)
        subject.previewChapter(atMS:Int.min)
        precondition(!subject.auditioning)
        subject.preview(cut:cut,skip:false)
        wait { subject.point >= 1000 && subject.point < cut.startMS || !subject.auditioning }
        precondition(subject.running && subject.auditioning && screen.reviewAudio && subject.master?.muted == true)
        subject.preview(cut:cut,skip:true)
        wait { subject.point >= cut.startMS || !subject.auditioning }
        precondition(subject.auditioning && subject.point >= cut.endMS && (subject.still()?.1 ?? 0) >= cut.endMS)
        wait { !subject.auditioning && !subject.pendingSeek }
        precondition(subject.point == anchor && !subject.running && !screen.reviewAudio)
        precondition(subject.master?.current?.stamp == anchor && subject.auditionIssue == nil)
        subject.preview(cut:ReviewedCut(startMS:0,endMS:6400,reason:"Head"),skip:true)
        precondition(subject.running && subject.point == 6400 && screen.reviewAudio)
        subject.pause()
        precondition(!subject.running && subject.point == anchor)
        subject.preview(cut:ReviewedCut(startMS:440,endMS:length,reason:"Tail"),skip:true)
        precondition(subject.running && subject.point < 440)
        subject.seek(2440)
        wait { !subject.pendingSeek }
        precondition(!subject.auditioning && !subject.running && subject.point == 2440 && !screen.reviewAudio)
        subject.previewChapter(atMS:anchor)
        wait { subject.point > anchor-2200 || !subject.auditioning }
        precondition(subject.auditioning && subject.running)
        subject.toggle()
        wait { !subject.pendingSeek }
        precondition(subject.point == anchor && subject.master?.current?.stamp == anchor)
        // A chapter at a part boundary must show both parts and return
        // to the first field of the second, even if the UI falls behind.
        let boundary = 4000
        subject.previewChapter(atMS:boundary)
        precondition(subject.point == boundary-2400)
        wait { subject.point >= boundary-1600 || !subject.auditioning }
        precondition(subject.auditioning && subject.master?.playingSample?.location?.part == 1)
        // Hold the main queue longer than the decoder's 25-field window.
        Thread.sleep(forTimeInterval:0.65)
        wait { subject.point >= boundary+400 || !subject.auditioning }
        precondition(subject.auditioning && subject.master?.playingSample?.location?.part == 2)
        wait { !subject.auditioning && !subject.pendingSeek }
        precondition(subject.point == boundary && subject.master?.current?.stamp == boundary)
        precondition(subject.auditionIssue == nil && !subject.running && !screen.reviewAudio)
        print("PASS chapter transition crosses original parts after a delayed render and returns to the chapter start.")
        subject.seek(anchor)
        wait { !subject.pendingSeek }
        try archiveAirPlay(subject,anchor,cut)
        subject.seek(length-101)
        subject.play()
        wait { !subject.running }
        precondition(subject.point == length && !screen.reviewAudio && subject.still()?.1 == length-20)
        subject.play()
        wait { subject.point > 100 && subject.point < 1000 }
        subject.preview(cut:cut,skip:true)
        subject.clear()
        precondition(subject.master == nil && subject.tv == nil && !subject.running && !subject.auditioning)
        precondition(!screen.reviewAudio && !subject.available && subject.point == 0)
        let after = try FileManager.default.subpathsOfDirectory(atPath:root.path).sorted()
        precondition(before == after && after.allSatisfy { !$0.hasSuffix(".mp4") })

        // A replaced part with the same length must invalidate the cached
        // check. An untouched part remains playable without scanning ahead.
        subject.load(clip:session.id,folder:root,duration:length,session:session)
        wait { subject.available }
        subject.seek(6200)
        wait { !subject.pendingSeek }
        let path = SegmentPaths(root,session.segments[1]).master
        var bytes = try Data(contentsOf:path)
        bytes[bytes.endIndex-1] ^= 1
        try LocalStore.save(bytes,to:path)
        subject.seek(400)
        wait { !subject.pendingSeek }
        precondition(subject.available && subject.master?.current?.stamp == 400)
        subject.seek(6200)
        wait { !subject.pendingSeek }
        precondition(!subject.available && subject.message != nil && !subject.running && !screen.reviewAudio)
        print("PASS original A/B edits, chapter restore, end/replay, cancellation, no extra files and changed-part rejection.")
    }
}
