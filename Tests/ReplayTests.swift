// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import AppKit
import SwiftUI

// Real writer, real local renderers and a muted loopback AVPlayer. Only
// the USB packet source and the receiver's route selection are simulated.
@MainActor enum ReplayTests {
    private static let frames = 650

    private static func wait(_ step: String, _ screen: Screen, timeout: Double = 10,
                             _ ready: () -> Bool) throws {
        let until = Date().addingTimeInterval(timeout)
        while !ready() && Date() < until {
            RunLoop.main.run(until:Date().addingTimeInterval(0.005))
        }
        guard ready() else {
            let tv = screen.air.player
            let observed = tv.map { " at \($0.currentTime().seconds) s, state \($0.timeControlStatus.rawValue)" } ?? ""
            throw ArchiveError("Timeout at \(step). Capture \(screen.capture?.receivedMS ?? 0), Replay \(screen.replay.point), TV \(screen.air.phase)\(observed). " +
                (screen.notice ?? screen.air.error ?? screen.capture?.warning ?? ""))
        }
    }

    private static func deliver(to screen: Screen, pictures: [Data], count: Int,
                                tail: DispatchSemaphore? = nil) -> DispatchGroup {
        let sent = DispatchGroup()
        let pcm = Data(repeating:0,count:384*4)
        sent.enter()
        DispatchQueue.global(qos:.userInitiated).async {
            defer { sent.leave() }
            let start = DispatchTime.now().uptimeNanoseconds
            var delay: UInt64 = 0
            for n in 1...(count*5) {
                // A slow TV handoff can use up the finite test input. Reserve
                // six seconds for the event playlist to grow after the seek.
                // Keep the synthetic source clock continuous across the wait.
                if let tail, n == (count-150)*5+1 {
                    let before = DispatchTime.now().uptimeNanoseconds
                    tail.wait()
                    delay = DispatchTime.now().uptimeNanoseconds-before
                }
                let stamp = start + UInt64(n)*8_000_000
                let now = DispatchTime.now().uptimeNanoseconds
                if stamp+delay > now { usleep(UInt32((stamp+delay-now)/1000)) }
                pcm.withUnsafeBytes {
                    screen.archive(video:false,time:stamp,bytes:$0.baseAddress!,length:$0.count,intact:true)
                }
                if n%5 == 0 {
                    pictures[(n/5-1)%pictures.count].withUnsafeBytes {
                        screen.archive(video:true,time:stamp,bytes:$0.baseAddress!,length:$0.count,intact:true)
                    }
                }
            }
        }
        return sent
    }

    private static func frameKeys(_ screen: Screen, in root: URL) throws {
        let model = ShelfModel(screen:screen,store:CatalogStore(directory:root.appendingPathComponent("Keys")),movies:root)
        let studio = StudioState(library:model)
        let window = StudioWindow(contentRect:NSRect(x:0,y:0,width:900,height:700),
                                  styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.studio = studio
        let host = NSHostingView(rootView:TapeStudio(state:studio,reconnect:{}))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.makeFirstResponder(host)
        let replay = screen.replay
        for (key,code,target) in [(NSEvent.SpecialKey.rightArrow,UInt16(124),480),(.leftArrow,123,440)] {
            let characters = String(UnicodeScalar(key.rawValue)!)
            let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[.function,.numericPad],
                                         timestamp:0,windowNumber:window.windowNumber,context:nil,characters:characters,
                                         charactersIgnoringModifiers:characters,isARepeat:false,keyCode:code)!
            window.sendEvent(event)
            try wait("step one Replay frame",screen,timeout:3) {
                replay.visible?.stamp == target && !replay.playing
            }
        }
        precondition(screen.activeWriter?.recording == true)
        print("PASS Left and Right step one Replay frame while capture continues.")
    }

    private static func capturePause(_ screen: Screen,_ pictures: [Data],_ library: ShelfModel,_ db: CatalogStore) throws {
        let replay = screen.replay, air = screen.air
        library.resumeReview()
        let other = library.take?.id
        precondition(library.inReview && other != nil)
        screen.quickRecord()
        try wait("start another recording",screen) { screen.capture?.phase == .writing }
        let first = deliver(to:screen,pictures:pictures,count:60)
        try wait("second tape",screen) { screen.canReplay && replay.end > 800 }
        replay.toggle()
        replay.jump(to:400)
        air.start(on:.loopback)
        try wait("TV paused before capture pause",screen) {
            first.wait(timeout:.now()) == .success && air.phase == .sending &&
            !air.replayPending && abs((air.player?.currentTime().seconds ?? 0)-0.4) < 0.02
        }
        let routed = air.player
        screen.pauseCapture()
        precondition(screen.stopRequest?.change == .pause && screen.activeWriter?.recording == true)
        screen.confirmStop(screen.stopRequest!)
        try wait("confirmed capture pause",screen) { screen.capture?.phase == .paused && !air.replayPending }
        precondition(screen.capture?.video == 60 && !replay.playing && replay.visible?.stamp == 400)
        screen.activeWriter?.mark(host:0)
        screen.markVisibleFrame()
        try wait("mark while capture is paused",screen) { screen.capture?.moments == 1 }
        precondition(screen.capture?.phase == .paused && screen.activeWriter?.recording == false)
        screen.resumeCapture()
        precondition(screen.stopRequest?.change == .resume && screen.activeWriter?.recording == false)
        screen.confirmStop(screen.stopRequest!)
        try wait("confirmed resume",screen) { screen.capture?.phase == .writing && !air.replayPending }
        let second = deliver(to:screen,pictures:pictures,count:65)
        try wait("more recorded behind paused frame",screen) { second.wait(timeout:.now()) == .success }
        screen.finishCapture()
        try wait("save while watching paused TV",screen) { screen.capture?.done == true }
        precondition(!replay.playing && replay.visible?.stamp == 400 && replay.end >= 4900)
        precondition(air.phase == .sending && air.player === routed && screen.capture?.video == 125)
        precondition(screen.capture?.audio == 125*1920 && screen.capture?.pendingMS == 0)
        let marks = screen.capture?.completedSession?.moments
        precondition(marks?.count == 1 && marks?.first?.atMS == 400 && marks?.first?.frame == 11)
        screen.handleDisconnect(2)
        precondition(replay.watching && air.phase == .sending && air.player === routed && !screen.canStreamLive)
        replay.jump(to:4240)
        try wait("TV seek past original pause",screen) {
            !air.replayPending && replay.visible?.stamp == 4240 && abs((routed?.currentTime().seconds ?? 0)-4.24) < 0.02
        }
        let secondID = replay.source!.id
        library.receive(screen.capture!.folder!)
        var committed = false
        library.finishForQuit { committed = true }
        try wait("save Replay beside Archive",screen) { committed }
        let catalog = try db.load()
        precondition(catalog.review?.clip == other && catalog.replay?.clip == secondID && catalog.replay?.time == 4240)
        replay.leave()
        library.back()
        guard let (i,_) = library.index.positions(secondID) else { throw ArchiveError("Missing new tape.") }
        library.select(library.index.tapes[i],take:secondID)
        precondition(library.player.point == 4240 && library.index.replay == nil)
        library.back()
        print("PASS confirmed capture pause, earlier mark, resume, paused TV seek after the deck disconnected and both saved positions.")
    }

    // Stall the TV side while the writer is healthy. This is the reverse
    // of the slow-disk test. No public receiver or audio device is used.
    private static func stalledTV(_ screen: Screen,_ pictures: [Data]) throws {
        let air = screen.air
        let gate = DispatchSemaphore(value:0)
        defer { gate.signal(); air.stop() }
        precondition(screen.canOfferTV && screen.activeWriter == nil && !screen.hasCapture)
        air.start(on:.loopback)
        let before = deliver(to:screen,pictures:pictures,count:180)
        try wait("Live before Record",screen,timeout:12) {
            before.wait(timeout:.now()) == .success && air.phase == .sending &&
                air.player?.timeControlStatus == .playing
        }
        let first = air.player!, initial = first.currentItem!
        let start = first.currentTime().seconds
        precondition(first.isMuted && !first.allowsExternalPlayback && !screen.hasCapture)
        screen.quickRecord()
        let sent = deliver(to:screen,pictures:pictures,count:300)
        try wait("Live during Record",screen) {
            screen.activeWriter?.recording == true && screen.capture?.phase == .writing &&
                screen.capture!.receivedMS > 1200 && first.currentTime().seconds > start+0.9
        }
        precondition(air.player === first && initial === first.currentItem)
        let encoder = air.testEncoder!
        encoder.holdEncoding(until:gate)
        try wait("release stalled encoder",screen,timeout:4) { air.phase == .off }
        precondition(air.error?.contains("keep up") == true && screen.activeWriter?.recording == true)
        precondition(air.player == nil && !screen.airExternal && !screen.airPreparing)
        precondition(encoder.queued <= 16*1024*1024 && encoder.queued >= 15*1024*1024)
        gate.signal()
        try wait("drain stopped encoder",screen) { encoder.queued == 0 }
        air.start(on:.loopback)
        try wait("restart AirPlay during recording",screen) {
            air.phase == .sending && air.player?.timeControlStatus == .playing &&
                (air.player?.currentTime().seconds ?? 0) > 0.3
        }
        let second = air.player!, resumed = second.currentItem!
        precondition(second !== first && second.isMuted && !second.allowsExternalPlayback)
        let restarted = second.currentTime().seconds
        try wait("all samples while Live",screen) { sent.wait(timeout:.now()) == .success }
        precondition(screen.activeWriter?.recording == true && second.currentTime().seconds > restarted+0.3)
        screen.finishCapture()
        let after = deliver(to:screen,pictures:pictures,count:115)
        let finish = second.currentTime().seconds
        try wait("Live after Finish",screen,timeout:12) {
            screen.capture?.done == true && after.wait(timeout:.now()) == .success &&
                second.currentTime().seconds > finish+2
        }
        let saved = screen.capture!
        precondition(air.phase == .sending && air.player === second && second.currentItem === resumed)
        precondition(saved.video == 300 && saved.audio == 576000 && saved.verifiedMS == 12000 && saved.pendingMS == 0)
        precondition(saved.completedSession?.finished == true && saved.completedSession?.events.isEmpty == true)
        print("PASS Live across Record and Finish, stalled encoder and TV restart, all 300 frames and 576000 PCM verified.")
    }

    private static func yieldToWriter(_ screen: Screen,_ pictures: [Data]) throws {
        let replay = screen.replay, air = screen.air
        screen.quickRecord()
        try wait("recording for pressure check",screen) { screen.capture?.phase == .writing }
        let sent = deliver(to:screen,pictures:pictures,count:90)
        try wait("recording in progress",screen) { screen.canReplay && replay.end > 600 }
        replay.toggle()
        air.start(on:.loopback)
        try wait("pressure setup",screen) { replay.visible != nil && air.phase == .sending }
        let media = replay.source!.snapshot
        media.priority.protect()
        try wait("yield to recorder",screen) { !replay.watching && air.phase == .off }
        precondition(screen.activeWriter?.recording == true && !screen.canOfferTV && !screen.canReplay)
        try wait("capture unaffected",screen) { sent.wait(timeout:.now()) == .success }
        screen.finishCapture()
        try wait("protected checks",screen) { screen.capture?.done == true }
        precondition(screen.capture?.video == 90 && screen.capture?.audio == 90*1920)
        precondition(screen.capture?.verifiedMS == 3600 && screen.capture?.completedSession?.events.isEmpty == true)
        print("PASS Replay and TV yielded to the writer, all 90 pictures and 172800 PCM frames verified.")
    }

    static func run() throws {
        setbuf(stdout,nil)
        let root = URL(fileURLWithPath:".build",isDirectory:true).appendingPathComponent("replay-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        let pictures = (0..<50).map(Endurance.image)
        let screen = InterfaceTests.fixture()
        let replay = screen.replay, air = screen.air
        defer {
            if replay.watching { replay.leave(stopTV:true) }
            air.stop()
            if !screen.hasCapture { try? FileManager.default.removeItem(at:root) }
        }
        screen.destination = root
        screen.toggleSound()
        air.sound = false
        air.simulatedRoute = true
        try stalledTV(screen,pictures)
        try yieldToWriter(screen,pictures)
        screen.tapeLength = TapeLength(format:.dv,minutes:60,lp:true)
        var options = WriteOptions()
        options.segmentMS = 4000
        screen.startCapture(options:options,immediate:true)
        try wait("start",screen) { screen.capture?.phase == .writing }
        let tail = DispatchSemaphore(value:0)
        defer { tail.signal() }
        let sent = deliver(to:screen,pictures:pictures,count:frames,tail:tail)
        air.start(on:.loopback)
        try wait("open packets",screen) { screen.canReplay && replay.end > 900 }
        precondition(screen.capture?.checked == 0 && screen.activeWriter?.recording == true)
        replay.toggle()
        try wait("pause on newest picture",screen) { replay.visible != nil }
        precondition(replay.watching && !replay.playing && replay.muted && replay.visible?.location != nil)
        replay.jump(to:440)
        try wait("seek while paused",screen) { replay.visible?.stamp == 440 && !air.replayPending }
        try frameKeys(screen,in:root)
        guard let location = replay.visible?.location else { throw ArchiveError("Expected replay location.") }
        precondition(location.frame == 12 && location.part == 1 && screen.canTakeStill)
        let still = try replay.visible!.image(wide:false)
        precondition(still.width == 768 && still.height == 576)
        screen.markVisibleFrame()
        try wait("mark earlier picture",screen) { screen.capture?.moments == 1 }
        screen.pauseCapture()
        precondition(screen.stopRequest?.change == .pause && screen.activeWriter?.recording == true)
        try InterfaceTests.render(StopConfirmation(screen:screen,request:screen.stopRequest!),as:"replay-pause",width:475,height:270)
        screen.stopRequest = nil
        screen.requestStop()
        precondition(screen.stopRequest != nil && screen.activeWriter?.recording == true)
        screen.stopRequest = nil
        let duration = replay.end
        replay.drag(to:0.2)
        replay.drag(to:0.5)
        replay.release()
        try wait("paused drag",screen) { !replay.waiting }
        precondition(replay.point == duration/2/20*20 && !replay.playing)
        replay.leave()
        try wait("live AirPlay",screen,timeout:12) { air.phase == .sending && air.player?.timeControlStatus == .playing }
        let receiver = air.player!
        precondition(!receiver.allowsExternalPlayback && receiver.isMuted && !screen.watchingReplay)
        print("PASS open spool, paused drag, prior frame still and mark, capture confirmation and live TV.")
        try InterfaceTests.render(MonitorView(screen:screen),as:"capture-live",width:860,height:730)
        replay.drag(to:0.04)
        for i in 0...200 { replay.drag(to:Double(i%37)/53) }
        replay.drag(to:0.10)
        replay.release()
        let target = replay.point
        try wait("follow on TV",screen) {
            replay.playing && replay.point > target+300 && air.phase == .sending && !air.replayPending &&
                receiver.timeControlStatus == .playing && receiver.currentTime().seconds > Double(target)/1000+0.12
        }
        precondition(screen.activeWriter?.recording == true && air.player === receiver && screen.airExternal)
        replay.toggle()
        let pause = replay.point
        try wait("Pause on TV",screen) {
            !air.replayPending && receiver.timeControlStatus == .paused && abs(receiver.currentTime().seconds*1000-Double(pause)) < 22
        }
        try InterfaceTests.render(MonitorView(screen:screen),as:"replay",width:860,height:730)
        try InterfaceTests.render(MonitorView(screen:screen),as:"replay-small",width:540,height:460,enhanced:true)
        replay.jump(to:880)
        try wait("replay on both screens",screen) {
            replay.visible?.stamp == 880 && !replay.playing && !air.replayPending && abs(receiver.currentTime().seconds-0.88) < 0.02
        }
        replay.leave()
        try wait("Go Live",screen,timeout:12) { air.phase == .sending && receiver.timeControlStatus == .playing }
        precondition(air.player === receiver && screen.airExternal && !screen.watchingReplay && !screen.reviewAudio)
        print("PASS 203 positions, TV follows release, pause, seek and Go Live on the same player.")
        air.stop()
        // An event player can report a successful seek to zero while
        // continuing near Live. Observe the actual position after Play.
        try wait("longer than three target durations",screen) { replay.end > 8200 }
        replay.toggle()
        replay.jump(to:0)
        air.start(on:.loopback)
        try wait("start AirPlay in Replay",screen) {
            replay.visible?.stamp == 0 && air.phase == .sending && !air.replayPending &&
                air.player?.timeControlStatus == .paused
        }
        precondition(air.player?.isMuted == true && !screen.listening)
        replay.toggle()
        try wait("first second on TV",screen) {
            guard let tv = air.player, tv.timeControlStatus == .playing, !air.replayPending else { return false }
            return (0.05...0.9).contains(tv.currentTime().seconds)
        }
        let routed = air.player!
        let near = replay.end-440
        replay.jump(to:near)
        tail.signal()
        try wait("newest frame while TV buffers",screen) {
            routed.timeControlStatus == .paused && abs(routed.currentTime().seconds*1000-Double(near)) < 22
        }
        let held = Date()
        try wait("newest seconds on TV",screen,timeout:14) {
            guard let tv = air.player, tv.timeControlStatus == .playing, !air.replayPending else { return false }
            return (50...900).contains(tv.currentTime().seconds*1000-Double(near))
        }
        print("TV followed \(near) ms near Live in \(Int(-held.timeIntervalSinceNow*1000)) ms after the paused frame.")
        precondition(air.player === routed)
        let event = routed.currentItem!
        replay.jump(to:3480)
        try wait("play through a file boundary",screen) {
            replay.point > 4540 && air.phase == .sending && !air.replayPending &&
                air.player?.timeControlStatus == .playing && event.currentTime().seconds > 4
        }
        replay.jump(to:1000)
        try wait("event play",screen) { !air.replayPending && replay.point > 1250 && event.currentTime().seconds < 2 }
        print("PASS TV starts in the first second, follows a seek near Live and returns across a file boundary.")
        try wait("last packet",screen,timeout:30) { sent.wait(timeout:.now()) == .success }
        precondition(screen.activeWriter?.recording == true && replay.playing && air.phase == .sending)
        let before = replay.point
        screen.finishCapture()
        try wait("checks",screen,timeout:24) { screen.capture?.done == true && replay.point > before }
        let progress = screen.capture!
        precondition(progress.video == frames && progress.audio == frames*1920 && progress.pendingMS == 0)
        precondition(progress.recorded?.final == true && progress.verifiedMS == frames*40)
        let saved = try ArchiveSession.read(progress.folder!)
        precondition(saved.finished && saved.moments.count == 1 && saved.moments.first?.frame == location.frame)
        precondition(saved.moments.first?.part == 1 && saved.moments.first?.atMS == 440 && saved.moments.first?.estimated == false)
        precondition(saved.segments.allSatisfy(\.verified) && saved.events.isEmpty)
        let names = try FileManager.default.subpathsOfDirectory(atPath:root.path)
        precondition(!names.contains { ["mp4","m4s","m3u8","mov","ts"].contains(($0 as NSString).pathExtension) })
        precondition(replay.watching && air.phase == .sending && air.player != nil)
        try InterfaceTests.render(MonitorView(screen:screen),as:"replay-saved",width:860,height:730)
        try wait("final replay frame",screen,timeout:32) { !replay.playing && replay.point == frames*40 }
        precondition(air.phase == .sending && replay.watching && air.player?.currentItem === event)
        try wait("last picture on TV",screen) { (air.player?.currentTime().seconds ?? 0) >= Double(frames)*0.04-0.04 }
        precondition(event.status == .readyToPlay && event.error == nil)
        print("TV reached \(event.currentTime().seconds) s on one event playlist. Receiver errors \(event.errorLog()?.events.count ?? 0).")
        replay.jump(to:440)
        try wait("seek after recording finishes",screen) {
            replay.visible?.stamp == 440 && !air.replayPending && abs((air.player?.currentTime().seconds ?? 0)-0.44) < 0.02
        }
        let checked = try replay.visible!.image(wide:false)
        precondition(checked.dataProvider?.data as Data? == still.dataProvider?.data as Data?)
        let db = CatalogStore(directory:root.appendingPathComponent("Index"))
        let library = ShelfModel(screen:screen,store:db,movies:root)
        library.receive(progress.folder!)
        var committed = false
        library.finishForQuit { committed = true }
        try wait("save Replay",screen) { committed }
        let resume = try db.load().review
        precondition(library.archiveSaved && resume?.clip == saved.id && resume?.time == 440)
        replay.leave()
        precondition(!screen.watchingReplay && !screen.reviewAudio && air.phase == .off)
        let restored = ShelfModel(screen:Screen(),store:db,movies:root)
        restored.boot()
        restored.resumeReview()
        try wait("restore in Archive",screen) { restored.inReview && restored.player.available }
        precondition(restored.player.point == 440 && !restored.player.running)
        restored.player.clear()
        let preview = Screen(inputs:.preview(CameraPreview(backend:CameraFixture())))
        let playback = ShelfModel(screen:preview,store:db,movies:root)
        playback.boot()
        playback.resumeReview()
        try wait("Archive in the capture prototype",preview) {
            playback.inReview && playback.player.available && !playback.player.pendingSeek
        }
        guard case let (.recording(read),time)? = playback.player.still(), time == 440,
              !playback.canPlanRecording, !preview.canTakeStill, !preview.canStreamLive else {
            throw ArchiveError("Missing Archive still or unexpected live capture in preview.")
        }
        let savedImage = try read()
        precondition(savedImage.width == checked.width && savedImage.height == checked.height)
        playback.player.clear()
        print("PASS the preview app can reopen the generated archive and read a still at 440 ms. Live stills and TV stay off.")
        print("PASS replay through Finish, all \(frames) pictures, \(frames*1920) PCM frames, exact mark, no media copies.")
        try capturePause(screen,pictures,library,db)
    }
}
