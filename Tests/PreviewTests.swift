// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// Offscreen UI exercise. Only synthetic measurements. No USB access.
@main @MainActor
enum PreviewTests {
    static func render<V: View>(_ view: V, as name: String) throws {
        let host = NSHostingView(rootView:view.tapeAppearance())
        host.appearance = NSAppearance(named:.darkAqua)
        host.frame = NSRect(origin:.zero,size:host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { fatalError("Missing offscreen view") }
        host.cacheDisplay(in:host.bounds,to:image)
        try ScreenProof.check(image,named:"preview-"+name)

    }

    static func wait(file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) {
        let limit = Date().addingTimeInterval(30)
        while !condition() && Date() < limit {
            RunLoop.main.run(until:Date().addingTimeInterval(0.01))
        }
        precondition(condition(),"Timed out after 30 seconds waiting for the test condition.",file:file,line:line)
    }

    // Drive the real signal bridge, main queue and writer with generated
    // PAL observations. Reuse the two measured rasters to accelerate time.
    static func darkCountdown(_ screen: Screen) throws {
        func check(playing: Bool) -> IntervalCheck {
            var input = IntervalCheck()
            for _ in 1...4 { input.add(.stable(.pal),vertical:true,vcr:playing,color:true) }
            input.meanChange = playing ? 8 : 3
            input.across = playing ? 7 : 4
            input.peakDB = playing ? -14 : -60
            input.rightPeakDB = -67
            var frame = [UInt8](repeating:128,count:720*576*2)
            for i in 0..<(720*576) {
                frame[i*2+1] = UInt8(playing ? 48 + i%144 : 13 + i%16)
            }
            for _ in 1...25 {
                input.levels.add(frame,width:720,height:576)
                input.raster.add(frame,width:720,height:576)
            }
            return input
        }
        let playback = check(playing:true), dark = check(playing:false)
        var index = 0
        func row(playing: Bool = false) -> MonitorSnapshot {
            index += 1
            var picture = PictureEvidence()
            for _ in 1...25 { picture.add(minY:playing ? 48 : 13,maxY:playing ? 191 : 28,chroma:0) }
            return MonitorSnapshot(elapsed:index,interval:1,picture:picture,incomplete:0,longestGapMS:41,
                samples:48_000,audio:playing ? .left : .quiet,leftRMS:playing ? -25 : -74,rightRMS:-76,
                rails:0,videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:playing ? playback : dark)
        }
        screen.accept(row(playing:true)); screen.accept(row(playing:true))
        screen.selectEndPolicy(.idle(600))
        screen.accept(row(),observedAt:screen.endPolicyChangedAt+999_000_000)
        precondition(screen.watch.timerMS == 0 && screen.watch.darkMS == 1_000)
        screen.endPolicyChangedAt = 0 // Simulate the elapsed time for the queued readings below.
        for _ in 1...570 { screen.accept(row()) }
        precondition(screen.endRemaining == 30 && screen.watch.videoLossMS == 0)
        precondition(screen.watchSummary.contains("Dark picture") && screen.canHold)
        try render(EndPanel(screen:screen),as:"watch-dark")
        try render(EndPanel(screen:screen).environment(\.readingStyle,ReadingStyle(large:true,strong:true)),as:"watch-dark-large")
        screen.cancelCountdown()
        for _ in 1...40 { screen.accept(row()) }
        precondition(screen.watch.dismissed && screen.endRemaining == nil && screen.activeWriter?.recording == true)
        screen.accept(row(playing:true)); screen.accept(row(playing:true))
        for _ in 1...599 { screen.accept(row()) }
        precondition(screen.endRemaining == 1)
        // The last quiet reading and a returning scene arrive before the UI
        // gets a turn. Closing on the older reading would lose that scene.
        screen.summary(row())
        screen.summary(row(playing:true))
        wait { screen.snapshot?.elapsed == index }
        precondition(screen.activeWriter?.recording == true && screen.endRemaining == nil && screen.watch.timerMS == 0)
        screen.accept(row(playing:true))
        for _ in 1...599 { screen.accept(row()) }
        precondition(screen.endRemaining == 1)
        screen.summary(row())
        wait { screen.capture?.done == true }
        precondition(screen.automaticFinish && screen.archive?.finishReason == CaptureProgress.darkReason)
        precondition(screen.finishReminder.contains("Dark picture") && screen.visibleSummary?.reason.contains("dark picture") == true)
        precondition(CaptureSpeech.current(screen).change(from:CaptureSpeech(phase:.writing))?.contains("dark picture") == true)
    }

    static func recordingChecks(_ screen: Screen, preferences: UserDefaults) throws {
        var retry = ReconnectPolicy()
        let first = retry.start()
        precondition(retry.start() != first)
        for expected in [2,4,8,15,30,30] {
            precondition(retry.delay(code:1,healthy:false)==expected)
        }
        precondition(retry.delay(code:2,healthy:true)==2 && retry.delay(code:3,healthy:true)==nil)
        let original = DecoderTiming(values: evc_timing(htl:0x2040,pll:0x161f0300,alternative:0))
        let adjusted = DecoderTiming(values: evc_timing(htl:0x802,pll:0x161f1000,alternative:1))
        let custom = PictureValues(contrast:112)
        let sample = screen.snapshot!
        screen.levels = custom
        screen.decoder = adjusted
        screen.handleDisconnect(2)
        precondition(!screen.readyForInput && screen.activeWriter == nil && screen.pendingRestore != nil)
        screen.beginSession()
        screen.decoder = original
        screen.levels = PictureValues()
        screen.accept(sample)
        precondition(!screen.readyForInput && screen.nextTimingChange()==true)
        screen.timingResult(adjusted)
        wait { !screen.switching }
        screen.accept(sample)
        precondition(screen.nextPictureChange() == custom && screen.changingLevels)
        screen.pictureResult(custom,error:nil)
        wait { !screen.changingLevels }
        screen.accept(sample)
        precondition(screen.readyForInput && screen.profile.picture.contains("Contrast 112") && screen.decoder.active)
        precondition(screen.activeWriter == nil && screen.capture == nil)
        print("PASS reconnect backoff, failed-stop guard, exact timing and picture restoration without recording.")

        let root = URL(fileURLWithPath:".build",isDirectory:true).appendingPathComponent("panel-fixture-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        do {
            let plan = Screen()
            let shelf = ShelfModel(screen:plan,store:CatalogStore(directory:root.appendingPathComponent("Index")),movies:root)
            plan.destination = root
            shelf.boot()
            plan.recordingSetup()
            plan.extraCompression = true
            plan.plannedReserveGB = 10
            precondition(plan.choice.estimate.archiveRate == nil)
            // Simulate the measured rates becoming available when the scan returns.
            plan.storageEstimate = { coder in StorageEstimate(archiveRate:coder == .range ? 395_000_000 : 420_000_000,coder:coder) }
            wait { !shelf.busy && !plan.capacityPending }
            precondition(plan.extraCompression && plan.plannedReserveGB == 10 && plan.choice.estimate.archiveRate == 395_000_000)
            shelf.refresh()
            plan.cancelSetup()
            wait { !shelf.busy }
            precondition(plan.choice.estimate.archiveRate == nil && !plan.extraCompression)
            print("PASS a late Archive scan updates the open plan with the selected compression and leaves a cancelled plan alone.")
        }
        screen.destination = root
        screen.recordingSetup()
        screen.captureTitle = "Testrulle · Sverige ’89"
        wait { !screen.capacityPending }
        precondition(screen.archiveWindow && screen.canStart && screen.activeWriter == nil)
        screen.picture = ImageRenderer(content:LinearGradient(colors:[.indigo,.orange],startPoint:.topLeading,endPoint:.bottomTrailing)
            .frame(width:400,height:300)).cgImage
        try render(RecordingSetup(screen:screen),as:"setup")
        screen.archiveWindow = false
        try render(MonitorView(screen:screen,expanded:true).frame(width:660,height:720),as:"regular")
        screen.startCapture()
        precondition(screen.settingsLocked && !screen.mayQuit() && !screen.canStart)
        screen.chooseInput(.separate)
        screen.beginScan()
        precondition(screen.scan == nil && !screen.changingRoute && screen.connector == .composite)
        screen.notice = nil
        screen.requestTiming()
        screen.requestLevels(PictureValues())
        precondition(screen.nextTimingChange() == nil && screen.nextPictureChange() == nil)
        wait { screen.capture?.phase == .writing || screen.capture?.done == true }
        precondition(screen.activeWriter?.recording == true, screen.capture?.warning ?? "Missing recording state")
        let video = Data(repeating:130,count:PALTransport.videoSize)
        let audio = Data(repeating:0,count:384*4)
        func send(_ range: Range<Int>) {
            for n in range {
                let ns = UInt64(1_000_000_000 + n*40_000_000)
                for j in 1...5 {
                    audio.withUnsafeBytes { b in
                        screen.archive(video:false,time:ns+UInt64(j*8_000_000),bytes:b.baseAddress!,length:b.count,intact:true)
                    }
                }
                video.withUnsafeBytes { b in
                    screen.archive(video:true,time:ns+40_000_000,bytes:b.baseAddress!,length:b.count,intact:true)
                }
            }
        }
        send(0..<15)
        screen.activeWriter?.mark()
        wait { screen.capture?.moments == 1 }
        try render(MonitorView(screen:screen,expanded:true).frame(width:540,height:460),as:"saving")
        screen.handleDisconnect(2)
        wait { screen.capture?.phase == .interrupted }
        precondition(screen.hasCapture && !screen.settingsLocked && !screen.readyForInput)
        precondition(screen.activeWriter?.finish(note:CaptureProgress.darkReason,endWatch:true) == false)
        try render(MonitorView(screen:screen).frame(width:540,height:460),as:"interrupted")
        screen.beginSession()
        screen.decoder = adjusted
        screen.levels = custom
        screen.accept(sample)
        precondition(screen.activeWriter?.recording == false)
        screen.levels = PictureValues()
        screen.resumeCapture()
        precondition(screen.notice?.contains("Restore") == true && screen.activeWriter?.recording == false)
        screen.levels = custom
        screen.resumeCapture()
        wait { screen.capture?.phase == .writing }
        send(28..<44)
        screen.finishCapture()
        wait { screen.capture?.done == true }
        precondition(screen.capture?.phase == .review && screen.mayQuit() && screen.activeWriter == nil && screen.activity == nil)
        let folder = screen.capture!.folder!
        let saved = try ArchiveSession.read(folder)
        precondition(saved.finished && saved.profile == screen.profile && saved.moments.count == 1)
        precondition(screen.visibleSummary?.id == saved.id && screen.pendingRecordingID == saved.id)
        precondition(screen.visibleSummary?.duration == saved.lengthMS && screen.visibleSummary?.bytes == screen.capture?.checkedBytes)
        do {
            let offline = Screen(monitorDefaults:preferences)
            let store = CatalogStore(directory:root.appendingPathComponent("OfflineIndex"))
            let shelf = ShelfModel(screen:offline,store:store,movies:root.appendingPathComponent("Offline"))
            shelf.boot()
            wait { !shelf.busy }
            precondition(offline.visibleSummary == nil && offline.pendingRecordingID == saved.id)
            shelf.refresh(specific:[folder])
            wait { !shelf.busy }
            precondition(offline.visibleSummary?.id == saved.id && shelf.player.link == nil)
        }
        do {
            // A new Viewfinder with no input should recover the result without
            // starting a writer, reading a picture or playing audio.
            let restored = Screen(monitorDefaults:preferences)
            let store = CatalogStore(directory:root.appendingPathComponent("ResultIndex"))
            let shelf = ShelfModel(screen:restored,store:store,movies:root)
            restored.handleDisconnect(1)
            shelf.boot()
            wait { !shelf.busy }
            precondition(restored.capture == nil && restored.visibleSummary?.id == saved.id)
            precondition(restored.visibleSummary?.bytes != nil && shelf.player.link == nil)
            restored.beginSession(rechecking:true)
            restored.handleDisconnect(2)
            precondition(restored.visibleSummary?.id == saved.id && restored.activeWriter == nil)
            let studio = StudioState(library:shelf)
            let card = shelf.index.tapes.first!
            let prior = card.takes.first!
            shelf.select(card,show:false)
            shelf.index.review = ReviewLocation(clip:prior.id,key:prior.key!,path:prior.document?.path ?? prior.path,
                time:400,page:ReviewPage.notes.rawValue,zoomed:false,center:0,chapter:nil,gap:nil,
                note:nil,notesExpanded:false,included:[],trimDraft:nil,muted:true,stereo:false)
            restored.showShelf = { folder in
                precondition(studio.select(.archive,resumeReview:folder == nil))
                if let folder { shelf.receive(folder,open:true) }
            }
            // Even the same name and folder are insufficient if the ID changed.
            let expected = restored.recordingSummary
            var other = saved
            other.id = UUID()
            restored.recordingSummary = RecordingSummary(other,folder:folder,bytes:nil)
            restored.reviewSummary(other.id)
            wait { !shelf.busy }
            precondition(!shelf.inReview && shelf.player.link == nil && restored.pendingRecordingID == other.id)
            precondition(shelf.notice?.contains("missing") == true && shelf.archiveSaved)
            precondition(studio.select(.live))
            shelf.refresh()
            restored.reviewSummary(other.id)
            restored.dismissSummary(other.id)
            wait { !shelf.busy }
            precondition(!shelf.inReview && shelf.player.link == nil && shelf.notice?.contains("missing") == true)
            precondition(studio.select(.live))
            restored.recordingSummary = expected
            shelf.search = "No matching title"
            restored.reviewSummary(saved.id)
            wait { !shelf.busy }
            precondition(shelf.inReview && shelf.player.link == saved.id && !shelf.player.running && shelf.search.isEmpty)
            precondition(restored.visibleSummary == nil && restored.pendingRecordingID == nil)
            restored.showShelf = nil
            shelf.back()
            restored.showRecordingSummary(screen.capture!)
            restored.dismissSummary(saved.id)
            precondition(Screen(monitorDefaults:preferences).pendingRecordingID == nil)
            print("PASS restored the finished take after a fresh launch and USB loss. Review opened it paused and cleared the reminder.")
        }
        func logRows(_ dir: URL) throws -> [CaptureLogEntry] {
            try Data(contentsOf:dir.appendingPathComponent(CaptureLogInfo.filename)).split(separator:10)
                .map { try JSONDecoder().decode(CaptureLogEntry.self,from:$0) }
        }
        let interruptedLog = try logRows(folder)
        precondition(interruptedLog.filter { ["disconnected","resumeRequested","usbGap"].contains($0.kind) }
            .map(\.kind) == ["disconnected","resumeRequested","usbGap"])
        precondition(saved.segments.reduce(0){$0+$1.videoFrames} == 31)
        precondition(saved.segments.reduce(0){$0+$1.soundFrames} == 31*1920)
        screen.returnToPreview()
        screen.openCapture(folder)
        precondition(screen.archive?.id == saved.id && screen.capture?.phase == .review && !screen.hasCapture)
        precondition(screen.visibleSummary == nil && screen.pendingRecordingID == nil)
        try render(MonitorView(screen:screen,expanded:false).frame(width:540,height:460),as:"review")
        try render(ReviewSetup(screen:screen,folder:folder,item:saved),as:"export")
        try ArchiveTests.exercise(screen,saved,folder,root)
        screen.returnToPreview()
        print("PASS manual recording state, unchanged controls, guarded close, explicit resume, interruption report and reopened capture.")
        screen.recordingSetup()
        wait { !screen.capacityPending }
        precondition(!screen.choice.wait && screen.choice.seconds == 0 && screen.choice.endPolicy == .alertOnly)
        screen.choice.wait = true
        screen.choice.seconds = 12
        screen.choice.includeLeadIn = true
        screen.choice.endPolicy = .shortTest(35)
        screen.state = .stable(.pal)
        var index = 0
        func reading(_ audio: Bool, blue: Bool = false, at tick: Int) -> MonitorSnapshot {
            var check = IntervalCheck(), pic = PictureEvidence()
            for _ in 0..<4 { check.add(blue ? .absent : .stable(.pal),vertical:!blue,vcr:audio,color:!audio) }
            for _ in 0..<25 { pic.add(minY:blue ? 35 : 21,maxY:blue ? 35 : 238,chroma:blue ? 84 : 40) }
            check.meanChange = audio ? 9.2 : 1.0
            check.peakDB = audio ? -16 : -63
            check.rightPeakDB = -67
            check.across = 7
            return MonitorSnapshot(elapsed:tick,interval:1,picture:pic,incomplete:0,longestGapMS:40.2,
                samples:48000,audio:audio ? .left : .quiet,leftRMS:audio ? -35 : -75,rightRMS:-76,rails:0,
                videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:check)
        }
        func observe(_ audio: Bool, blue: Bool = false) {
            index += 1
            screen.accept(reading(audio,blue:blue,at:index))
        }
        observe(false)
        try render(RecordingSetup(screen:screen),as:"timed")
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .armed }
        for _ in 0..<4 { observe(false) }
        try render(MonitorView(screen:screen,expanded:true).frame(width:540,height:460),as:"armed")
        send(0..<4)
        observe(true)
        precondition(screen.activeWriter?.armed == true && screen.capture?.folder == nil)
        screen.requestQuit()
        let stale = screen.stopRequest!
        precondition(stale.quitting && stale.disarm)
        // The writer accepts the trigger immediately. Its main-thread
        // notification has not arrived when this stale button fires.
        observe(true)
        screen.confirmStop(stale)
        precondition(!screen.quitAfterCapture && screen.activeWriter?.recording == true)
        wait { screen.capture?.phase == .writing }
        print("PASS a stale Disarm and Quit could not stop a newly triggered recording.")
        send(4..<15)
        for _ in 1...45 { observe(false) }
        precondition(screen.endRemaining == nil && screen.activeWriter?.recording == true)
        for _ in 1...20 { observe(false,blue:true) }
        precondition(screen.endRemaining == 15)
        try render(MonitorView(screen:screen,expanded:true).frame(width:540,height:460),as:"countdown")
        screen.cancelCountdown()
        for _ in 1...45 { observe(false,blue:true) }
        precondition(screen.activeWriter?.recording == true && screen.endRemaining == nil)
        observe(true); observe(true)
        for _ in 1...35 { observe(false,blue:true) }
        wait { screen.capture?.done == true }
        precondition(screen.archive?.segments.first?.videoFrames == 15 && screen.archive?.requestedLimitMS == 12000)
        precondition(screen.archive?.finishReason?.contains("sustained idle video") == true && screen.automaticFinish)
        let timerRows = try logRows(screen.capture!.folder!)
        precondition(timerRows.filter { $0.kind == "control" }.compactMap(\.reason) ==
            ["endCountdownStarted","endCountdownCancelled","endCountdownStarted","endCountdownFinished"])
        precondition(timerRows[0].endCountdownSeconds == 15 && timerRows[0].smartEndSeconds == 35 && timerRows[0].requestedLeadInMS == 3000)
        screen.returnToPreview()
        screen.recordingSetup()
        wait { !screen.capacityPending }
        precondition(!screen.choice.wait && !screen.choice.includeLeadIn && screen.choice.seconds == 0 && screen.choice.endPolicy == .alertOnly)
        // Advance the observation clock independently of the short file.
        // Sound continues on decoder blue. A real picture before the
        // deadline must cancel the countdown, even if it is quiet.
        screen.selectEndPolicy(.videoLoss(600))
        screen.extraCompression = true
        precondition(screen.choice.options.ffv1Coder == .range)
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .writing }
        screen.extraCompression = false
        precondition(screen.extraCompression)
        send(0..<10)
        observe(true); observe(true)
        for _ in 1...570 { observe(true,blue:true) }
        precondition(screen.endRemaining == 30 && screen.watch.idleMS == 0 && screen.watch.videoLossMS == 570_000)
        observe(false)
        precondition(screen.endRemaining == nil && screen.watch.timerMS == 0)
        for _ in 1...570 { observe(true,blue:true) }
        screen.requestStop()
        let stopping = screen.stopRequest!
        screen.declineStop(stale)
        precondition(screen.stopRequest == stopping && screen.endRemaining == 30)
        screen.declineStop(stopping)
        precondition(screen.stopRequest == nil && screen.endRemaining == nil && screen.watch.dismissed)
        for _ in 1...40 { observe(true,blue:true) }
        precondition(screen.activeWriter?.recording == true && screen.endRemaining == nil)
        observe(true); observe(true)
        for _ in 1...570 { observe(true,blue:true) }
        screen.selectEndPolicy(.idle(600))
        precondition(screen.endRemaining == nil && screen.watch.timerMS == 0 && !screen.watch.alert)
        for _ in 1...31 { observe(true,blue:true) }
        precondition(screen.watch.timerMS == 0 && screen.activeWriter?.recording == true)
        screen.selectEndPolicy(.videoLoss(600))
        for _ in 1...599 { observe(true,blue:true) }
        precondition(screen.endRemaining == 1 && screen.activeWriter?.recording == true)
        observe(true,blue:true)
        wait { screen.capture?.done == true }
        precondition(screen.automaticFinish && screen.archive?.finished == true &&
                     screen.archive?.finishReason?.contains("video loss") == true)
        precondition(screen.capture?.stoppedForVideoLoss == true && screen.finishReminder.contains("Video loss"))
        precondition(screen.visibleSummary?.reason.contains("Video loss") == true)
        precondition(CaptureSpeech.current(screen).change(from:CaptureSpeech(phase:.writing))?.contains("video loss") == true)
        let videoRows = try logRows(screen.capture!.folder!)
        let controls = videoRows.filter { $0.kind == "control" }.compactMap(\.reason)
        precondition(videoRows.first?.format?.ffv1Coder == .range && screen.archive?.ffv1Coder == .range)
        precondition(videoRows.first?.smartEndSeconds == 600 && videoRows.first?.endCountdownSeconds == 30)
        precondition(controls.filter { $0 == "videoLossAfter600s" }.count == 2 && controls.contains("smartEndAfter600s"))
        precondition(controls.contains("endCountdownReset") && controls.filter { $0 == "endCountdownCancelled" }.count == 2 &&
                     controls.filter { $0 == "endCountdownFinished" }.count == 1)
        screen.returnToPreview()
        screen.recordingSetup()
        wait { !screen.capacityPending }
        precondition(screen.choice.endPolicy == .alertOnly && !screen.extraCompression)
        print("PASS accelerated video loss with continuing sound, quiet picture return, policy change, verified finish and next-take reset.")
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .writing }
        send(0..<10)
        try darkCountdown(screen)
        let darkRows = try logRows(screen.capture!.folder!)
        precondition(darkRows.filter { $0.reason == "endCountdownFinished" }.count == 1)
        precondition(darkRows.contains { $0.reason == "endCountdownReset" })
        precondition(darkRows.contains { $0.kind == "finishing" && $0.reason == CaptureProgress.darkReason })
        precondition(darkRows.compactMap { $0.reading?.uniformDark } == [true,false,true])
        screen.returnToPreview()
        screen.recordingSetup()
        wait { !screen.capacityPending }
        precondition(screen.choice.endPolicy == .alertOnly && !screen.watch.witnessed && screen.watch.darkMS == 0)
        print("PASS dark PAL countdown, Keep Recording, queued scene return, single verified finish, log, summary and next take.")
        screen.choice.wait = true
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .armed }
        screen.handleDisconnect(2)
        wait { screen.activeWriter == nil }
        precondition(screen.capture == nil && screen.notice?.contains("No footage") == true && screen.mayQuit())
        screen.beginSession()
        print("PASS armed UI, lead-in, countdown, Keep Recording, clean finish, reset to manual and disarm on USB loss.")
        screen.decoder = adjusted
        screen.levels = custom
        observe(false)
        observe(false)
        screen.recordingSetup()
        wait { !screen.capacityPending }
        screen.startCapture()
        wait { screen.capture?.phase == .writing }
        precondition(screen.savingQuietView)
        for i in 0..<4 {
            send(i*4..<(i+1)*4)
            screen.summary(screen.snapshot!)
        }
        screen.finishCapture()
        wait { screen.capture?.done == true }
        precondition(screen.archive?.finished == true && screen.capture?.phase == .review)
        precondition(screen.archive?.evidence?.quietNoVCR == 4 && screen.notice?.contains("lens view") == true)
        precondition(screen.archive?.playbackOnlyWarning == true && screen.archive?.captureLog?.measurements == 4)
        try render(MonitorView(screen:screen,expanded:true).frame(width:540,height:460),as:"lens-only")
        screen.returnToPreview()
        print("PASS saved quiet-camera intervals have verified files and an explicit playback warning.")
        screen.recordingSetup()
        wait { !screen.capacityPending }
        precondition(!screen.choice.resumeOnPlayback)
        screen.choice.resumeOnPlayback = true
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .writing }
        send(0..<6)
        let originalSettings = screen.levels
        let originalTiming = screen.decoder
        screen.handleDisconnect(2)
        wait { screen.capture?.phase == .interrupted }
        screen.beginSession()
        screen.decoder = originalTiming
        screen.levels = originalSettings
        observe(false); observe(false)
        precondition(screen.readyForInput && screen.activeWriter?.recording == false)
        screen.levels = PictureValues(contrast:101)
        observe(true); observe(true)
        precondition(screen.activeWriter?.recording == false)
        screen.levels = originalSettings
        // Check a copy of the gate without resuming the writer. Neither a
        // confirmation nor a stalled picture can supply the first reading.
        screen.requestStop()
        precondition(screen.stopRequest != nil)
        observe(true)
        screen.stopRequest = nil
        var afterStop = screen.gate
        precondition(afterStop.add(reading(true,at:index+1),armed:true,endSeconds:nil) == .none,
                     "A sample during Stop counted toward automatic resume")
        observe(false)
        screen.lastFrameAge = 2
        observe(true)
        screen.lastFrameAge = nil
        var afterStall = screen.gate
        precondition(afterStall.add(reading(true,at:index+1),armed:true,endSeconds:nil) == .none,
                     "A stale picture counted toward automatic resume")
        observe(true)
        precondition(screen.activeWriter?.recording == false)
        var qualifying = screen.gate
        precondition(qualifying.add(reading(true,at:index+1),armed:true,endSeconds:nil) == .start)
        observe(true)
        wait { screen.capture?.phase == .writing }
        send(31..<37)
        screen.finishCapture()
        wait { screen.capture?.done == true }
        precondition(screen.archive?.finished == true && screen.capture?.video == 12 && screen.archive?.hasIssues == true)
        screen.returnToPreview()
        screen.recordingSetup()
        wait { !screen.capacityPending }
        precondition(!screen.choice.resumeOnPlayback)
        let other = root.appendingPathComponent("Second folder",isDirectory:true)
        try LocalStore.directory(other)
        screen.choice.folder = other
        screen.plannedReserveGB = 5
        screen.cancelSetup()
        precondition(screen.destination == root && screen.storageReserveGB == 2 && !screen.storageChanged)
        print("PASS opt-in resume ignores Stop and stale pictures, requires two fresh intervals with sound and matching settings, and clears on the next setup.")
        screen.captureTitle = "Old title"
        screen.choice.wait = true
        screen.choice.seconds = 60
        screen.choice.endPolicy = .videoLoss(600)
        let previous = UUID()
        screen.nextTape = previous
        screen.quickRecord()
        let initialWriter = screen.activeWriter
        screen.quickRecord()
        precondition(initialWriter != nil && screen.activeWriter === initialWriter && !screen.archiveWindow)
        precondition(!screen.choice.wait && screen.choice.seconds == 0 && screen.choice.endPolicy == .alertOnly)
        screen.requestStop()
        let cancelled = screen.stopRequest!
        send(0..<4)
        screen.stopRequest = nil
        screen.fullScreen = true
        screen.requestStop()
        screen.confirmStop(cancelled)
        precondition(screen.stopRequest != nil && initialWriter?.recording == true && screen.activity != nil)
        send(4..<9)
        screen.confirmStop(screen.stopRequest!)
        screen.fullScreen = false
        wait { screen.capture?.done == true }
        precondition(screen.archive?.title.hasPrefix("VHS ") == true && screen.archive?.tapeID != previous)
        precondition(screen.capture?.video == 9 && screen.capture?.audio == 17280)
        precondition(screen.capture?.folder?.deletingLastPathComponent().deletingLastPathComponent().path == root.path)
        try render(MonitorView(screen:screen,expanded:true).frame(width:540,height:460),as:"quick-record")
        screen.returnToPreview()
        print("PASS Record starts immediately, new automatic title, no stale timer or tape, no second writer.")
        print("PASS capture continues during Stop confirmation and cancel. Full-screen second prompt rejects old consent.")
        screen.quickRecord()
        wait { screen.capture?.phase == .writing }
        send(0..<12)
        screen.pauseCapture()
        wait { screen.capture?.phase == .paused }
        precondition(!screen.mayQuit() && screen.activity != nil && screen.activeWriter?.recording == false)
        screen.choice.resumeOnPlayback = true
        let held = screen.activeWriter
        screen.handleDisconnect(2)
        screen.beginSession(rechecking:true)
        screen.decoder = adjusted
        screen.levels = custom
        screen.accept(sample)
        precondition(screen.canResume && screen.capture?.phase == .paused && screen.activeWriter === held)
        // Lose the device during each step before finally completing both.
        // Every new connection starts again with its own decoder defaults.
        for attempt in 0...2 {
            screen.handleDisconnect(2)
            screen.beginSession(rechecking:true)
            screen.decoder = original
            screen.levels = PictureValues()
            screen.requestTiming()
            screen.requestLevels(custom)
            precondition(screen.nextTimingChange() == nil && screen.nextPictureChange() == nil)
            screen.accept(sample)
            precondition(screen.nextTimingChange() == true && !screen.canResume)
            screen.timingResult(adjusted)
            if attempt == 0 { continue }
            wait { !screen.switching }
            screen.accept(sample)
            precondition(screen.nextPictureChange() == custom && !screen.canResume)
            if attempt == 1 { screen.pictureResult(custom,error:nil) }
        }
        screen.pictureResult(custom,error:nil)
        wait { !screen.changingLevels }
        observe(true); observe(true)
        precondition(screen.canResume && screen.settingsLocked && screen.activeWriter === held)
        screen.resumeCapture(automatic:true)
        precondition(screen.capture?.phase == .paused && held?.recording == false)
        send(12..<14)
        screen.resumeCapture()
        wait { screen.capture?.phase == .writing }
        send(62..<75)
        screen.systemWillSleep()
        wait { screen.capture?.phase == .interrupted }
        precondition(!screen.choice.resumeOnPlayback && screen.activity != nil && !screen.mayQuit())
        screen.resumeCapture()
        wait { screen.capture?.phase == .writing }
        send(112..<122)
        screen.finishCapture()
        wait { screen.capture?.done == true }
        let paused = screen.archive!
        precondition(paused.finished && screen.activity == nil && screen.mayQuit())
        precondition(paused.manualJoinsMS == [480] && paused.events.contains { $0.reason == "Mac went to sleep" })
        precondition(!paused.events.contains { $0.reason == "USB connection interrupted" })
        precondition(paused.segments.map(\.videoFrames) == [12,13,10] && paused.incomingMS == 2880)
        let join = RibbonNote.list(TakeLink(paused,at:screen.capture!.folder!),paused).first { $0.kind == .join }
        precondition(join?.time == 480)
        screen.returnToPreview()
        print("PASS manual pause survives four USB losses, including during timing and level restoration. Only manual Resume starts the writer. Sleep remains a separate gap.")

        screen.recordingSetup()
        screen.choice.folder = other
        screen.plannedReserveGB = 5
        screen.choice.seconds = 1
        screen.refreshCapacity()
        wait { !screen.capacityPending }
        precondition(screen.canStart && screen.storageChanged)
        screen.startCapture(options:screen.choice.options)
        wait { screen.capture?.phase == .writing }
        send(0..<4)
        screen.requestStop()
        precondition(screen.stopRequest != nil)
        wait { screen.capture?.done == true }
        precondition(screen.archive?.finished == true && screen.capture?.stoppedForTime == true)
        precondition(screen.visibleSummary?.reason == "Time limit reached.")
        precondition(screen.stopRequest == nil && screen.automaticFinish && screen.finishReminder.contains("Time limit"))
        precondition(screen.capture?.folder?.deletingLastPathComponent().deletingLastPathComponent().path == other.path)
        precondition(screen.destination == other && screen.storageReserveGB == 5)
        screen.returnToPreview()
        precondition(!screen.automaticFinish)
        screen.destination = root
        screen.storageReserveGB = 2
        print("PASS cancelled storage stays out of Record. Plan applies the folder and reserve. Time limit closes the Stop prompt and asks to stop the player.")

        var quits = 0
        screen.quitWhenSaved = { quits += 1 }
        screen.startCapture(options:WriteOptions(waitForPlayback:true),immediate:true)
        wait { screen.capture?.phase == .armed }
        screen.requestQuit()
        screen.stopSheetVisible = true
        screen.confirmStop(screen.stopRequest!)
        wait { screen.capture == nil }
        precondition(quits == 0 && screen.quitAfterCapture && screen.activity == nil)
        screen.stopSheetVisible = false
        screen.completeQuit()
        screen.completeQuit()
        wait { quits == 1 }
        let noSpace = WriteOptions(space:{ _ in 0 })
        screen.startCapture(options:noSpace,immediate:true)
        screen.requestQuit()
        screen.confirmStop(screen.stopRequest!)
        wait { screen.capture?.done == true }
        precondition(screen.capture?.phase == .failed && !screen.quitAfterCapture && screen.notice?.contains("Quit cancelled") == true)
        precondition(quits == 1 && screen.activeWriter == nil && screen.activity == nil)
        screen.quitWhenSaved = nil
        print("PASS disarm waited for sheet dismissal. A failed recording cancelled the requested quit.")
    }

    static func inputChecks() {
        let screen = Screen()
        let regular = DecoderTiming(values:evc_timing(htl:0x2040,pll:0x161f0300,alternative:0))
        let tuned = DecoderTiming(values:evc_timing(htl:0x802,pll:0x161f1000,alternative:1))
        func receive(_ real: Bool, locked: Bool = true) {
            var picture = PictureEvidence(), check = IntervalCheck()
            for _ in 0..<4 { check.add(locked ? .stable(.pal) : .absent,vertical:locked,vcr:false) }
            for _ in 0..<25 { picture.add(minY:35,maxY:real ? 140 : 35,chroma:84) }
            screen.accept(MonitorSnapshot(elapsed:1,interval:1,picture:picture,incomplete:0,longestGapMS:40.1,
                samples:48000,audio:.left,leftRMS:-18,rightRMS:-74,rails:0,videoErrors:0,audioErrors:0,
                shortRuns:0,longRuns:0,check:check))
        }
        func simulateOpen() {
            precondition(screen.changingRoute && screen.routing && !screen.readyForInput)
            precondition(screen.readyToReopen(code:4))
            screen.beginSession()
            if screen.connector == .composite { screen.decoder = regular; screen.levels = PictureValues() }
        }
        func checkRestore() {
            receive(true)
            precondition(screen.nextTimingChange() == true && !screen.readyForInput)
            screen.timingResult(tuned)
            wait { !screen.switching }
            receive(true)
            precondition(screen.nextPictureChange() == PictureValues(contrast:112))
            screen.pictureResult(PictureValues(contrast:112),error:nil)
            wait { !screen.changingLevels }
            receive(true)
            precondition(screen.readyForInput && screen.connector == .composite)
        }
        screen.beginSession()
        screen.decoder = regular
        screen.levels = PictureValues()
        receive(true)
        screen.usePanasonic()
        precondition(screen.nextTimingChange() == true)
        screen.timingResult(tuned)
        wait { !screen.switching }
        receive(true)
        precondition(screen.nextPictureChange() == PictureValues(contrast:112))
        screen.pictureResult(PictureValues(contrast:112),error:nil)
        wait { !screen.changingLevels }
        receive(true)
        screen.beginScan()
        receive(true)
        precondition(!screen.readyForInput)
        receive(true)
        precondition(screen.readyForInput && !screen.changingRoute)
        screen.beginScan()
        receive(false); receive(true,locked:false); receive(true); receive(false)
        simulateOpen()
        precondition(screen.profile.input == "PAL S-Video")
        for _ in 0..<4 { receive(false) }
        simulateOpen()
        checkRestore()
        screen.beginScan()
        for _ in 0..<4 { receive(false) }
        simulateOpen()
        receive(true); receive(true)
        precondition(screen.readyForInput && screen.scan == nil && screen.connector == .separate)
        screen.chooseInput(.composite)
        simulateOpen()
        checkRestore()
        screen.chooseInput(.separate)
        precondition(!screen.readyToReopen(code:3))
        screen.handleDisconnect(3)
        precondition(screen.connector == .composite && screen.unsafeRetry && !screen.changingRoute)
        print("PASS simulated PAL socket scan, blue with audio rejected, weak signal rejected, original restored, stable S-Video selected, blocked during capture, failed stop stays closed.")
    }

    static func airPlaybackProgress() {
        var playback = AirPlaybackProgress()
        precondition(playback.status == .inactive && !playback.hasPlayed)
        playback.observe(.paused,buffering:false)
        precondition(playback.status == .connecting && !playback.hasPlayed)
        playback.observe(.waitingToPlayAtSpecifiedRate,buffering:true)
        precondition(playback.status == .buffering && !playback.hasPlayed)
        playback.observe(.playing,buffering:false)
        precondition(playback.status == .playing && playback.hasPlayed)
        playback.observe(.waitingToPlayAtSpecifiedRate,buffering:false)
        precondition(playback.status == .buffering && playback.hasPlayed)
        playback.observe(.paused,buffering:true)
        precondition(playback.status == .paused && playback.hasPlayed)
        playback.observe(.playing,buffering:false)
        precondition(playback.status == .playing && playback.hasPlayed)
        playback.end(routeLost:true)
        precondition(playback.status == .disconnected && !playback.hasPlayed)
        playback.observe(.paused,buffering:false)
        precondition(playback.status == .connecting && !playback.hasPlayed)
        playback.observe(.playing,buffering:false)
        precondition(playback.status == .playing && playback.hasPlayed)
        playback.end(routeLost:false)
        precondition(playback.status == .inactive && !playback.hasPlayed)
        print("PASS AirPlay status tracks external player playback, buffering, route loss and first confirmation per stream.")
    }

    // Inspect the actual HLS fragments after deinterlacing and compression.
    // The Mac keeps seeing the original black frame throughout this check.
    static func checkWaitingStream(_ screen: Screen, black: Data, picture: Data) throws {
        let air = screen.air
        air.sound = false
        defer { air.stop() }
        guard let player = air.chooseTV() else { throw ArchiveError("Missing TV player.") }
        wait { player.timeControlStatus == .playing || air.error != nil }
        guard let title = player.currentItem else { throw ArchiveError(air.error ?? "Missing waiting title.") }
        precondition(air.testEncoder == nil && !screen.airExternal && player.isMuted)
        air.simulatedRoute = true
        wait { air.testEncoder != nil || air.error != nil }
        guard let encoder = air.testEncoder else { throw ArchiveError(air.error ?? "Missing live encoder.") }
        precondition(player.currentItem === title && player.timeControlStatus == .playing)
        let folder = URL(fileURLWithPath:".build",isDirectory:true).appendingPathComponent(UUID().uuidString)
        try LocalStore.directory(folder)
        defer { try? FileManager.default.removeItem(at:folder) }
        screen.destination = folder
        screen.quickRecord()
        wait { screen.capture?.phase == .writing || screen.capture?.done == true }
        guard screen.activeWriter?.recording == true else { throw ArchiveError(screen.capture?.warning ?? "Missing recording.") }
        let silence = Data(repeating:0,count:384*4)
        let start = DispatchTime.now().uptimeNanoseconds
        for tick in 1...625 {
            if encoder.queued > 4_000_000 { wait { encoder.queued <= 4_000_000 || encoder.problem != nil } }
            if let error = air.error ?? encoder.problem { throw ArchiveError(error) }
            let t = start+UInt64(tick)*8_000_000
            silence.withUnsafeBytes { screen.archive(video:false,time:t,bytes:$0.baseAddress!,length:$0.count,intact:true) }
            if tick%5 == 0 {
                let frame = tick <= 250 ? black : picture
                frame.withUnsafeBytes { screen.archive(video:true,time:t,bytes:$0.baseAddress!,length:$0.count,intact:true) }
            }
        }
        wait { (encoder.window.status.segments >= 4 && air.phase == .sending) || air.error != nil }
        guard var movie = encoder.window.resource("init.mp4")?.bytes else {
            throw ArchiveError(air.error ?? "Missing waiting fragments.")
        }
        precondition(air.player === player && player.currentItem !== title && screen.displayedPAL == black)
        for i in 0..<4 { movie.append(encoder.window.resource("\(i).m4s")!.bytes) }
        air.stop()
        screen.finishCapture()
        wait { screen.capture?.done == true }
        guard let recording = screen.capture?.folder, let part = screen.archive?.segments.first, part.verified else {
            throw ArchiveError(screen.capture?.warning ?? "Missing verified master.")
        }
        precondition(screen.capture?.video == 125 && screen.capture?.audio == 240_000)
        let master = SegmentPaths(recording,part).master
        let path = folder.appendingPathComponent("live.mp4")
        try movie.write(to:path)
        let tools = try MediaTools.locate()
        for second in [1,3] {
            let frame = folder.appendingPathComponent("\(second).png")
            _ = try tools.text(tools.ffmpeg,MediaTools.base+["-protocol_whitelist","file","-i",path.path,
                "-ss",String(second),"-frames:v","1","-update","1",frame.path])
            let bitmap = NSBitmapImageRep(data:try Data(contentsOf:frame))!
            precondition(bitmap.pixelsWide == 768 && bitmap.pixelsHigh == 576)
            let edge = bitmap.colorAt(x:48,y:48)!.redComponent
            if second == 1 {
                let letters = (216..<552).filter { bitmap.colorAt(x:$0,y:370)!.redComponent > 0.8 }.count
                precondition(edge < 0.2 && letters > 20)
            } else {
                let blue = bitmap.colorAt(x:624,y:370)!
                precondition(edge > 0.8 && blue.blueComponent > 0.8 && blue.redComponent < 0.2)
            }
            try ScreenProof.check(bitmap,named:second == 1 ? "airplay-stream-waiting" : "airplay-stream-return")
            let raw = folder.appendingPathComponent("\(second).uyvy")
            _ = try tools.text(tools.ffmpeg,MediaTools.base+["-protocol_whitelist","file","-i",master.path,
                "-ss",String(second),"-frames:v","1","-pix_fmt","uyvy422","-f","rawvideo",raw.path])
            let original = try Data(contentsOf:raw)
            precondition(original == (second == 1 ? black : picture))
        }
        print("PASS decoded live HLS shows waiting text then colour bars. Both master frames match the input byte for byte.")
    }

    static func airWaitingScreen() throws {
        let screen = Screen()
        screen.beginSession()
        let display = try AirWaitingScreen(wide:false)
        let wide = try AirWaitingScreen(wide:true)
        func frame(_ bars: (UInt8,UInt8,UInt8)...) -> Data {
            var bytes = Data(count:PALTransport.videoSize)
            bytes.withUnsafeMutableBytes { raw in
                let p = raw.bindMemory(to:UInt8.self)
                for i in stride(from:0,to:p.count,by:4) {
                    let (u,y,v) = bars[(i%1440)*bars.count/1440]
                    p[i] = u; p[i+1] = y; p[i+2] = v; p[i+3] = y
                }
            }
            return bytes
        }
        let black = frame((128,16,128)), blue = frame((212,35,114))
        func report(_ elapsed: Int, idle: Bool = false, vcr: Bool = false, sound: Bool = false, high: Int = 18) {
            var picture = PictureEvidence(), check = IntervalCheck()
            for _ in 0..<4 { check.add(idle ? .absent : .stable(.pal),vertical:!idle,vcr:vcr) }
            for _ in 0..<25 { picture.add(minY:idle ? 35 : 15,maxY:idle ? 35 : high,chroma:idle ? 84 : 1) }
            check.levels.y[high] = 100
            check.levels.count = 100
            screen.state = idle ? .absent : .stable(.pal)
            screen.accept(MonitorSnapshot(elapsed:elapsed,interval:1,picture:picture,incomplete:0,
                longestGapMS:40,samples:48000,audio:sound ? .left : .quiet,leftRMS:sound ? -22 : -77,rightRMS:-79,
                rails:0,videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:check))
            display.observe(screen)
            wide.observe(screen)
        }
        black.withUnsafeBytes { screen.submit($0.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576) }
        wait { screen.displayedPAL == black }
        report(1)
        precondition(!screen.playbackLooksPaused && display.picture(black) == black)
        report(2)
        precondition(screen.playbackLooksPaused && screen.presentation == .locked)
        for large in [false,true] {
            try render(ViewfinderSurface(screen:screen,reconnect:{})
                .environment(\.illustrationTime,3.10)
                .environment(\.readingStyle,ReadingStyle(large:large,strong:large))
                .frame(width:900,height:425),as:large ? "paused-large" : "paused")
        }
        let normal = display.picture(black), stretched = wide.picture(black)
        precondition(normal != black && normal != stretched && stretched != black)
        for (frame,isWide) in [(normal,false),(stretched,true)] {
            precondition(frame.count == PALTransport.videoSize)
            let image = try StillFrame(source:frame,previous:nil,wide:isWide).image()
            let bitmap = NSBitmapImageRep(cgImage:image)
            try ScreenProof.check(bitmap,named:isWide ? "airplay-waiting-wide" : "airplay-waiting")
        }
        let bars = frame((128,235,128),(16,210,146),(166,170,16),(54,145,34),
                         (202,106,222),(90,81,240),(240,41,110),(128,16,128))
        try checkWaitingStream(screen,black:black,picture:bars)
        var detail = black
        detail[720*576+721] = 220
        precondition(display.picture(detail) == detail)
        detail.withUnsafeBytes { screen.submit($0.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576) }
        wait { screen.displayedPAL == detail }
        precondition(!screen.playbackLooksPaused)
        let darkColour = frame((175,16,128))
        precondition(display.picture(darkColour) == darkColour)
        black.withUnsafeBytes { screen.submit($0.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576) }
        wait { screen.displayedPAL == black }
        report(3,vcr:true)
        precondition(!screen.playbackLooksPaused && display.picture(black) == black)
        report(4)
        report(5,sound:true)
        precondition(!screen.playbackLooksPaused && display.picture(black) == black)
        report(6)
        report(7,high:32)
        precondition(!screen.playbackLooksPaused && display.picture(black) == black)
        report(8)
        report(10)
        precondition(!screen.playbackLooksPaused && display.picture(black) == black)
        for i in 1...3 {
            let stamp = UInt64(i)*40_000_000
            blue.withUnsafeBytes { screen.submit($0.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576,time:stamp) }
            wait { screen.pictureHostNS == stamp }
        }
        precondition(screen.raster == .decoderBlue)
        precondition(display.picture(blue) == blue)
        report(11,idle:true)
        let waiting = display.picture(blue)
        precondition(screen.presentation.waitingForVideo && !screen.playbackLooksPaused)
        precondition(waiting != normal && waiting != blue && screen.displayedPAL == blue)
        try ScreenProof.check(NSBitmapImageRep(cgImage:StillFrame(source:waiting,previous:nil,wide:false).image()),
                              named:"airplay-idle")
        detail = blue
        detail[detail.count-1] += 1
        precondition(display.picture(detail) == detail)
        report(12,vcr:true)
        precondition(display.picture(blue) == blue)
        print("PASS TV waiting screen at both widths, quiet black, blue idle, first picture, colour, sync, sound and tape guards.")
    }

    static func viewingTools() throws {
        let screen = Screen()
        screen.beginSession()
        precondition(!screen.canTakeStill)
        var image = Data(repeating:128,count:PALTransport.videoSize)
        for i in stride(from:1,to:image.count,by:2) {
            image[i] = i < 720*576 ? 235 : 16
        }
        func present(_ frame: Data, _ stamp: UInt64) {
            frame.withUnsafeBytes { bytes in
                screen.submit(bytes.baseAddress!.assumingMemoryBound(to:UInt8.self),width:720,height:576,time:stamp)
            }
            wait { screen.pictureHostNS == stamp }
        }
        present(image,40_000_000)
        present(image,80_000_000)
        precondition(screen.canTakeStill && screen.precedingPAL == image)
        let frozen = StillFrame(source:screen.displayedPAL!,previous:screen.precedingPAL,wide:false)
        present(Data(repeating:128,count:PALTransport.videoSize),120_000_000)
        let still = try frozen.image()
        let wide = try StillFrame(source:image,previous:nil,wide:true).image()
        precondition(still.width == 768 && still.height == 576 && wide.width == 1024 && wide.height == 576)
        let bytes = try StillSource.png(still)
        let bitmap = NSBitmapImageRep(data:bytes)!
        precondition(bitmap.pixelsWide == 768 && bitmap.pixelsHigh == 576)
        precondition(bitmap.colorAt(x:352,y:4)!.redComponent > 0.96 && bitmap.colorAt(x:352,y:545)!.redComponent < 0.05)
        let root = URL(fileURLWithPath:".build",isDirectory:true).appendingPathComponent(UUID().uuidString)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let f = StillSource.filename(title:"../Sommar:Ö/07",ms:10240)
        precondition(!f.contains("/") && f.hasSuffix("00-00-10.240.png"))
        let a = try StillSource.save(bytes,to:root.appendingPathComponent(f),automatic:true)
        let b = try StillSource.save(StillSource.png(wide),to:a,automatic:true)
        let data = try Data(contentsOf:a)
        precondition(a != b && data == bytes)
        screen.fullScreen = true
        screen.picture = still
        screen.capture = CaptureProgress(phase:.writing,receivedMS:30000,video:750,audio:1440000)
        try render(MonitorView(screen:screen).frame(width:900,height:545),as:"theater")
        screen.fullScreen = false
        screen.capture = nil
        screen.checkPreviewAge(now:screen.lastPicture.addingTimeInterval(2))
        precondition(!screen.canTakeStill)
        screen.beginSession()
        precondition(screen.displayedPAL == nil && screen.precedingPAL == nil)
        let passes = [MovieProgress(stage:.convert,done:28360,total:99440,detail:"Part 2/7"),
                      MovieProgress(stage:.decode,done:75700,total:99440,detail:"Picture & sound"),
                      MovieProgress(stage:.validate,done:7,total:8,detail:"Saving file & timing notes")]
        try render(VStack(spacing:18) {
            ForEach(passes.indices,id:\.self) { i in
                HStack { ExportMeter(value:passes[i]); Button("Cancel Export") {} }
            }
        }.frame(width:431).padding(16).background(Sleeve.paper),as:"export-progress")
        try render(AirPanel(screen:screen,air:screen.air),as:"airplay")
        let clock = Date()
        try render(AirControls(timing:AirTiming(date:clock.addingTimeInterval(-3.58),clock:clock,rate:1,waiting:false),
                                delay:-20,listening:0,failed:false,adjust:{ _ in },compare:{})
                    .frame(width:323).padding(18).background(Sleeve.paper).foregroundStyle(Sleeve.ink),as:"airplay-timing")
        screen.air.compareOnMac()
        screen.air.adjustSound(to:100)
        precondition(screen.air.soundDelay == 0 && !screen.listening && screen.air.localSeconds == 0)
        print("PASS live still freezes displayed frame, upright PNG 768×576 or 1024×576, no overwrite, stale and reconnect guards, full-screen capture controls and three export passes.")
    }

    static func tapeEstimates() throws {
        let suite = "TapeShelf.Length."+UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let screen = Screen(monitorDefaults:defaults)
        precondition(screen.tapeLength == nil && screen.choice.options.maximumMS == nil)
        for format in TapeLength.Format.allCases {
            for length in format.lengths {
                let sp = TapeLength(format:format,minutes:length)
                var lp = sp
                lp.lp = true
                precondition(sp.valid && lp.valid && sp.duration == length*60_000)
                precondition(lp.duration == (format == .dv ? sp.duration*3/2 : sp.duration*2))
                precondition(lp.remaining(after:lp.duration-1) == "<1 min left")
                precondition(lp.remaining(after:lp.duration+4000) == "Past estimate")
                screen.tapeLength = lp
                precondition(Screen(monitorDefaults:defaults).tapeLength == lp)
            }
        }
        let custom = TapeLength(format:.custom,minutes:73)
        precondition(custom.duration == 4380000 && TapeLength().duration == 10800000)
        precondition(!TapeLength(format:.custom,minutes:Int.max).valid && !TapeLength(format:.dv,minutes:61).valid)
        screen.tapeLength = custom
        precondition(screen.choice.options.maximumMS == nil && !screen.hasCapture)
        try render(TapeLengthMenu(screen:screen,selection:TapeLength()),as:"tape-length")
        try render(TapeLengthMenu(screen:screen,selection:custom),as:"tape-custom")
        screen.tapeLength = nil
        precondition(Screen(monitorDefaults:defaults).tapeLength == nil)
        print("PASS PAL and MiniDV SP/LP label times, custom lengths, remembered choice and no recording limit.")
    }

    static func main() throws {
        if CommandLine.arguments.contains("--test-editor") {
            try joinChecks()
            try ArchiveTests.editor()
            return
        }
        try tapeEstimates()
        var playback = ListeningClock()
        precondition(playback.add(host:100,sample:0) == nil)
        for i in 1...20 {
            let rate = playback.add(host:100+Double(i),sample:Double(i))
            precondition(i < 3 ? rate == nil : rate == 1)
        }
        precondition(playback.add(host:123,sample:2) == nil)
        for i in 1...4 {
            let rate = playback.add(host:123+Double(i),sample:2+0.9*Double(i))
            if i >= 3 { precondition(abs((rate ?? 0)-0.9) < 0.0001) }
        }
        precondition(playback.add(host:124,sample:0) == nil)
        print("PASS local audio clock, 1× and 0.9×, interrupted timeline and reset.")
        airPlaybackProgress()
        try airWaitingScreen()
        try viewingTools()
        for page in TapeGuide.Page.allCases {
            try render(TapeGuide(page:page).frame(width:530,height:624),as:"guide-"+page.rawValue)
        }
        inputChecks()
        let suite = "TapeShelf.RecordingSummary." + UUID().uuidString
        let preferences = UserDefaults(suiteName:suite)!
        defer { preferences.removePersistentDomain(forName:suite) }
        let screen = Screen(monitorDefaults:preferences)
        let history = DeliveryHistory((1...60).map { t in
            var pic = PictureEvidence(), check = IntervalCheck()
            for _ in 0..<25 { pic.add(minY:35,maxY:185,chroma:84) }
            for p in 0..<4 { check.add(.stable(.pal),vertical: t % 9 != 0 || p < 2) }
            return MonitorSnapshot(elapsed:t,interval:1,picture:pic,incomplete:0,longestGapMS:40.1,
                samples:48000,audio:.left,leftRMS: -36 + 15*sin(Double(t)/4),rightRMS:-76,
                rails:0,videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:check)
        })
        precondition(history.summary.complete == 1500 && history.lockedPolls == 228)
        try render(HistoryCard(history:history,close:{}),as:"signal-history")
        try render(HistoryCard(history:DeliveryHistory([]),close:{}),as:"signal-history-empty")
        screen.requestTiming()
        precondition(screen.nextTimingChange() == nil)
        screen.decoder = DecoderTiming(values: evc_timing(htl: 0x12376543, pll: 0x5678abcd, alternative: 0))
        screen.requestTiming()
        precondition(screen.switching && screen.nextTimingChange() == true && screen.nextTimingChange() == nil)
        screen.beginSession()
        screen.decoder = DecoderTiming(values: evc_timing(htl: 0x12300802, pll: 0x56781000, alternative: 0))
        screen.requestTiming()
        precondition(screen.decoder.identical && !screen.switching && screen.nextTimingChange() == nil)
        screen.beginSession()
        screen.levels = PictureValues()
        screen.requestLevels(PictureValues(contrast: 112))
        precondition(screen.changingLevels && screen.nextPictureChange()?.contrast == 112 && screen.nextPictureChange() == nil)
        screen.beginSession()
        for (expanded, idle) in [(false, false), (true, false), (true, true)] {
            screen.levels = PictureValues()
            screen.decoder = DecoderTiming(values: evc_timing(htl: 0x12300802, pll: 0x56781000, alternative: 1))
            let count = expanded && !idle ? 13 : 25
            var picture = PictureEvidence()
            for _ in 0..<count {
                if idle { picture.add(minY: 35, maxY: 35, chroma: 84) }
                else { picture.add(minY: 20, maxY: 201, chroma: 50) }
            }
            picture.finish(interval: 1, standard: .pal)
            screen.state = idle ? .absent : .stable(.pal)
            if idle { screen.picture = ImageRenderer(content: Color.blue.frame(width: 4, height: 3)).cgImage }
            var check = IntervalCheck()
            check.levels.y[16] = 100
            check.levels.y[254] = 32
            check.levels.count = 132
            for _ in 0..<4 { check.add(idle ? .absent : .stable(.pal), vertical: !idle, vcr: !idle) }
            for t in 78...81 {
                screen.accept(MonitorSnapshot(elapsed: t, interval: 1, picture: picture,
                    incomplete: 0, longestGapMS: count == 13 ? 84 : 41, samples: 48000, audio: idle ? .left : .both,
                    leftRMS: idle ? -53.6 : -18.3, rightRMS: idle ? -78.6 : -21.4, rails: 0, videoErrors: 0, audioErrors: 0,
                    shortRuns: 0, longRuns: count == 13 ? 5 : 0, check: check))
            }
            let width = expanded ? 540 : 640
            let height = expanded ? 460 : 640
            let content = MonitorView(screen: screen, expanded: expanded)
                .frame(width: CGFloat(width), height: CGFloat(height))
                .background(Enamel.night)
                .tapeAppearance()
            let renderer = ImageRenderer(content: content)
            guard let image = renderer.cgImage else { fatalError("Missing offscreen preview") }
            precondition(image.width == width && image.height == height)
            let name = idle ? "idle" : String(width)
            try ScreenProof.check(NSBitmapImageRep(cgImage:image),named:"preview-"+name)

            screen.beginSession()
        }
        print("PASS offscreen preview with synthetic steady, irregular and idle input.")
        for second in 1...3700 {
            screen.accept(MonitorSnapshot(elapsed: second, interval: 1, picture: PictureEvidence(),
                incomplete: 0, longestGapMS: nil, samples: 0, audio: .missing, leftRMS: -80,
                rightRMS: -80, rails: 0, videoErrors: 0, audioErrors: 0, shortRuns: 0, longRuns: 0))
        }
        precondition(screen.sessionTime == "01:01:40")
        precondition(screen.recent.count == 60 && screen.recent.first?.elapsed == 3641)
        try logChecks()
        try joinChecks()
        try recordingChecks(screen,preferences:preferences)
        let frame = [UInt8](repeating:128,count:PALTransport.videoSize)
        frame.withUnsafeBufferPointer { screen.submit($0.baseAddress!,width:720,height:576) }
        wait { screen.picture != nil }
        screen.checkPreviewAge(now:screen.lastPicture.addingTimeInterval(2.1))
        precondition(screen.lastFrameAge == 2 && screen.picture != nil)
        frame.withUnsafeBufferPointer { screen.submit($0.baseAddress!,width:720,height:576) }
        wait { screen.lastFrameAge == nil }
        print("PASS stale frame is labelled by age and cleared on fresh input.")
        screen.interruption = "USB stream interrupted. Stop the player."
        let interrupted = ImageRenderer(content: MonitorView(screen: screen).frame(width: 540, height: 460))
        precondition(interrupted.cgImage?.width == 540)
        screen.beginSession()
        precondition(screen.interruption == nil && screen.snapshot == nil && screen.picture == nil)
        precondition(screen.recent.isEmpty && screen.sessionTime == "00:00:00")
        print("PASS open-ended preview clock, bounded observations, interrupted view and reconnect reset.")
        let model = CheckModel()
        for (elapsed, label) in [(-1,"ready"), (1,"prepare"), (3,"play"), (15,"stop"), (19,"result"), (6,"reference")] {
            model.elapsed = elapsed
            model.running = elapsed >= 0 && elapsed < 19
            if elapsed >= 15 {
                model.summary = PlaybackSummary(windows: 12, locked: 0, audio: 4, changing: 9, steady: 0,
                                                complete: 292, incomplete: 1)
            }
            if elapsed == 19 { model.result = 0 }
            if label == "reference" {
                model.running = false
                model.menu = true
                model.result = 0
                model.summary = PlaybackSummary(windows: 6, locked: 0, audio: 6, changing: 6, steady: 0,
                                                complete: 149, incomplete: 1)
                precondition(model.instruction.contains("stopped check"))
            }
            if elapsed == 3 { precondition(model.heading.contains("Play once")) }
            if elapsed == 15 { precondition(model.heading.contains("Stop on")) }
            let content = CheckView(model: model, close: {})
                .background(Color(white: 0.13)).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            guard let image = renderer.cgImage else { fatalError("Missing offscreen check") }
            precondition(image.width == 498 && image.height == 420)
            try ScreenProof.check(NSBitmapImageRep(cgImage:image),named:"check-"+label)

        }
        print("PASS six simulated check screens, including Play, Stop and stopped audio activity.")
    }
}
