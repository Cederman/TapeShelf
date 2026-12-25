// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import Foundation

extension PreviewTests {
    // The test player decodes both items locally. Simulate only the video
    // route change, including Play before the card has finished encoding.
    @MainActor static func archiveAirPlay(_ deck: FamilyPlayer, _ movie: AVPlayerItem, _ anchor: Int) throws {
        let player = deck.player
        precondition(!player.allowsExternalPlayback && player.isMuted)
        func connectPaused() throws -> URL {
            deck.externalPlaybackChanged(true)
            precondition(deck.waitingForTVPlay && !deck.running && deck.tvMessage != nil)
            wait {
                player.currentItem !== movie && player.timeControlStatus == .playing &&
                (player.currentItem?.presentationSize.width ?? 0) > 0
            }
            guard let item = player.currentItem, let asset = item.asset as? AVURLAsset else {
                throw ArchiveError("Missing AirPlay card.")
            }
            precondition(item.tracks.map { $0.assetTrack?.mediaType } == [.video])
            precondition(item.presentationSize == CGSize(width:1920,height:1080))
            precondition(deck.point == anchor && deck.live?.reviewAudio == false)
            return asset.url
        }

        let first = try connectPaused()
        // Run through the end of the card without waiting for the full loop.
        let card = player.currentItem!
        player.seek(to:card.duration-CMTime(value:1,timescale:2),toleranceBefore:.zero,toleranceAfter:.zero)
        wait { card.currentTime().seconds > 2 }
        wait { card.currentTime().seconds < 2 && player.timeControlStatus == .playing }
        precondition(player.currentItem === card && deck.waitingForTVPlay && deck.point == anchor)
        deck.seek(2200)
        guard case let (.recording(asset,ms),stamp)? = deck.still() else {
            throw ArchiveError("Missing viewing copy while the TV waits for Play.")
        }
        precondition(asset === movie.asset && ms == 2200 && stamp == ms)
        deck.toggle()
        wait { deck.point >= 2300 && !deck.pendingSeek }
        precondition(player.currentItem === movie && deck.point < 3000 && deck.running)
        precondition(!deck.waitingForTVPlay && !FileManager.default.fileExists(atPath:first.path))
        precondition(deck.live?.reviewAudio == true && player.isMuted)
        deck.pause()
        deck.externalPlaybackChanged(true)
        precondition(player.currentItem === movie && !deck.waitingForTVPlay)
        // The local decoder can land on an earlier keyframe during handoff.
        let paused = deck.point
        player.seek(to:.zero)
        wait { movie.currentTime() == .zero }
        deck.externalPlaybackChanged(false)
        wait { !deck.pendingSeek }
        precondition(abs(movie.currentTime().seconds * 1000 - Double(paused)) < 1)

        deck.seek(anchor)
        wait { !deck.pendingSeek }
        let second = try connectPaused()
        deck.externalPlaybackChanged(false)
        wait { !deck.pendingSeek }
        precondition(!deck.running && deck.tvMessage == nil && player.currentItem === movie)
        precondition(!FileManager.default.fileExists(atPath:second.path))
        precondition(abs(movie.currentTime().seconds * 1000 - Double(anchor)) < 1)

        deck.play()
        deck.externalPlaybackChanged(true)
        wait { deck.point > anchor }
        precondition(!deck.waitingForTVPlay && player.currentItem === movie)
        deck.pause()
        deck.externalPlaybackChanged(false)
        deck.seek(anchor)
        wait { !deck.pendingSeek }
        deck.externalPlaybackChanged(true)
        deck.play()
        wait { deck.point > anchor + 500 }
        precondition(deck.running && !deck.waitingForTVPlay && player.currentItem === movie)
        deck.pause()
        deck.externalPlaybackChanged(false)
        deck.seek(anchor)
        wait { !deck.pendingSeek }
        // A failed card must leave the movie playable and the Mac cue visible.
        _ = try connectPaused()
        NotificationCenter.default.post(name:AVPlayerItem.failedToPlayToEndTimeNotification,object:player.currentItem)
        wait { player.currentItem === movie }
        precondition(deck.available && deck.waitingForTVPlay && deck.message == nil)
        deck.externalPlaybackChanged(false)
        wait { !deck.pendingSeek }
        print("PASS silent AirPlay card, movie position, still, Play during connection, playing first, pause and disconnect.")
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
        precondition(AuditionPlan(length:length,at:0,resume:length) == nil)
        precondition(AuditionPlan(length:length,at:-1) == nil)
        precondition(AuditionPlan(length:length,at:5,resume:4) == nil)
        precondition(AuditionPlan(length:length,at:Int.max) == nil)
        print("PASS preview clock, joins, leading and trailing edits, partial last frame, invalid ranges.")

        // Self-contained silent 50p copy. No display, device, route or archive.
        let root = URL(fileURLWithPath:".build",isDirectory:true)
            .appendingPathComponent("join-fixture-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let copy = root.appendingPathComponent("Silent.mp4")
        let tools = try MediaTools.locate()
        _ = try tools.text(tools.ffmpeg,MediaTools.base+[
            "-f","lavfi","-i","testsrc2=size=160x120:rate=50:duration=8",
            "-f","lavfi","-i","anullsrc=r=48000:cl=mono","-t","8",
            "-c:v","libx264","-preset","ultrafast","-pix_fmt","yuv420p","-c:a","aac",copy.path
        ])
        var session = ArchiveSession(profile:CaptureProfile())
        session.closed = Date()
        var part = SegmentInfo(id:1,startMS:0,endMS:length)
        part.verified = true
        part.masterSHA256 = String(repeating:"0",count:64)
        session.segments = [part]
        var log = ReviewLog(session:session.id,sourceTitle:session.title,masters:[part.masterSHA256!],
            audio:ReviewOptions.Audio.mono.rawValue,gaps:ReviewOptions.Gaps.maintain.rawValue,originMS:0)
        log.frames = length/20
        log.spans = [ReviewSpan(sourceStart:0,sourceEnd:length,movieStart:0,movieEnd:length,
                                black:false,missingSound:false,removed:false)]
        log.mp4SHA256 = try LocalStore.hash(copy)
        let sidecar = copy.deletingPathExtension().appendingPathExtension("json")
        try LocalStore.json(log,at:sidecar)
        precondition(CatalogStore.playbackLog(copy,for:session) != nil)
        let screen = Screen(), subject = FamilyPlayer()
        defer { subject.clear() }
        subject.live = screen
        subject.muted = true
        subject.player.allowsExternalPlayback = false
        subject.load(clip:session.id,copy:copy,duration:length,session:session)
        subject.preview(cut:cut,skip:true)
        precondition(subject.checkingCopy && !subject.auditioning)
        subject.seek(anchor)
        wait { subject.available || subject.message != nil }
        guard let original = subject.player.currentItem, subject.available else {
            throw ArchiveError(subject.message ?? "Missing verified item.")
        }
        let clock = {
            let time = original.currentTime().seconds
            return time.isFinite ? Int((time*1000).rounded()) : -1
        }
        wait { clock() == anchor }
        try archiveAirPlay(subject,original,anchor)
        subject.preview(cut:ReviewedCut(startMS:0,endMS:length,reason:"All"),skip:true)
        subject.preview(cut:ReviewedCut(startMS:1,endMS:length,reason:"Off grid"),skip:true)
        subject.previewChange(atMS:Int.min)
        precondition(subject.player.currentItem === original && !subject.auditioning)

        // Supersede a load before its asynchronous track reads can complete.
        subject.previewChange(atMS:0)
        precondition(subject.auditioning)
        subject.toggle()
        precondition(!subject.auditioning && !subject.running && !screen.reviewAudio)
        subject.preview(cut:cut,skip:false)
        wait { subject.running || !subject.auditioning }
        guard subject.running else { throw ArchiveError(subject.auditionIssue ?? "Original preview failed.") }
        precondition(subject.player.currentItem?.asset is AVComposition && subject.player.isMuted)
        precondition(subject.length == length && subject.available && screen.reviewAudio)
        wait { subject.point >= 1000 && subject.point < cut.startMS || !subject.auditioning }
        precondition(subject.auditioning)
        // Switch from playing A to B via a second request in flight.
        subject.previewChange(atMS:length)
        subject.preview(cut:cut,skip:true)
        wait { subject.running || !subject.auditioning }
        guard subject.running else { throw ArchiveError(subject.auditionIssue ?? "Cut preview failed.") }
        precondition(subject.player.currentItem !== original && subject.player.isMuted)
        // Check both tracks, including any codec priming. The join must be
        // contiguous and remove the same source interval for picture and sound.
        guard let composition = subject.player.currentItem?.asset as? AVComposition else {
            throw ArchiveError("Missing joined preview.")
        }
        precondition(composition.tracks.map(\.mediaType) == [.video,.audio])
        for track in composition.tracks {
            let parts = track.segments.filter { !$0.isEmpty }.map(\.timeMapping)
            precondition(parts.count == 2)
            precondition(parts[0].target.start == .zero && parts[0].target.end == parts[1].target.start)
            precondition(abs(parts[1].target.start.seconds-2.4) < 0.001)
            precondition(abs(parts[1].target.end.seconds-4.8) < 0.001)
            precondition(abs((parts[1].source.start-parts[0].source.end).seconds-2.4) < 0.001)
        }
        wait { subject.point >= 1500 && subject.point < cut.startMS || !subject.auditioning }
        precondition(subject.auditioning)
        wait { subject.point >= cut.startMS || !subject.auditioning }
        precondition(subject.auditioning && subject.point >= cut.endMS)
        guard case let (.recording(asset,ms),stamp)? = subject.still() else { fatalError("Missing original frame") }
        precondition(asset === original.asset && ms == stamp && ms >= cut.endMS && ms < length)
        wait { !subject.auditioning }
        precondition(subject.player.currentItem === original && !subject.running && !screen.reviewAudio)
        precondition(subject.point == anchor && subject.player.isMuted && subject.auditionIssue == nil)
        wait { clock() == anchor }

        subject.preview(cut:ReviewedCut(startMS:0,endMS:6400,reason:"Head"),skip:true)
        wait { subject.running || !subject.auditioning }
        precondition(subject.running && subject.point >= 6400 && screen.reviewAudio)
        subject.pause()
        precondition(subject.player.currentItem === original && !subject.running && subject.point == anchor)
        subject.preview(cut:ReviewedCut(startMS:440,endMS:length,reason:"Tail"),skip:true)
        wait { subject.running || !subject.auditioning }
        precondition(subject.running && subject.point < 440)
        subject.seek(2440)
        wait { clock() == 2440 }
        precondition(!subject.auditioning && !subject.running && subject.point == 2440 && !screen.reviewAudio)
        subject.previewChange(atMS:5000)
        wait { subject.running || !subject.auditioning }
        precondition(subject.running && subject.point >= 2600)
        subject.toggle()
        precondition(!subject.auditioning && subject.player.currentItem === original && subject.point == 2440)
        subject.play()
        precondition(subject.running && screen.reviewAudio)
        subject.preview(cut:cut,skip:true)
        subject.clear()
        precondition(subject.player.currentItem == nil && !subject.running && !subject.auditioning)
        precondition(!screen.reviewAudio && !subject.available && subject.point == 0)
        // A bad new sidecar must never start the old pending preview.
        log.mp4SHA256 = String(repeating:"0",count:64)
        try LocalStore.json(log,at:sidecar)
        subject.load(clip:session.id,copy:copy,duration:length,session:session)
        wait { !subject.checkingCopy }
        subject.previewChange(atMS:1000)
        precondition(!subject.available && subject.message != nil && subject.player.currentItem == nil)
        precondition(!subject.running && !subject.auditioning && !screen.reviewAudio)
        print("PASS silent A/B edits, source-clock stills, chapter preview, cancellation, restore, ownership and verification.")
    }
}
