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

    static func wait(_ condition: () -> Bool) {
        let limit = Date().addingTimeInterval(30)
        while !condition() && Date() < limit {
            RunLoop.main.run(until:Date().addingTimeInterval(0.01))
        }
        precondition(condition(),"Timeout waiting for the test recorder.")
    }

    static func recordingChecks(_ screen: Screen) throws {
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
        screen.destination = root
        screen.captureTitle = "Testrulle · Sverige ’89"
        screen.recordingSetup()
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
        try render(MonitorView(screen:screen,expanded:false).frame(width:540,height:460),as:"review")
        try render(ReviewSetup(screen:screen,folder:folder,item:saved),as:"export")
        try ArchiveTests.exercise(screen,saved,folder,root)
        screen.returnToPreview()
        print("PASS manual recording state, unchanged controls, guarded close, explicit resume, interruption report and reopened capture.")
        screen.recordingSetup()
        wait { !screen.capacityPending }
        precondition(!screen.choice.wait && screen.choice.seconds == 0 && screen.choice.countdown == 0)
        screen.choice.wait = true
        screen.choice.seconds = 12
        screen.choice.includeLeadIn = true
        screen.choice.countdown = 15
        screen.state = .stable(.pal)
        var index = 0
        func observe(_ audio: Bool, blue: Bool = false) {
            index += 1
            var check = IntervalCheck(), pic = PictureEvidence()
            for _ in 0..<4 { check.add(blue ? .absent : .stable(.pal),vertical:!blue,vcr:audio,color:!audio) }
            for _ in 0..<25 { pic.add(minY:blue ? 35 : 21,maxY:blue ? 35 : 238,chroma:blue ? 84 : 40) }
            check.meanChange = audio ? 9.2 : 1.0
            check.peakDB = audio ? -16 : -63
            check.rightPeakDB = -67
            check.across = 7
            screen.accept(MonitorSnapshot(elapsed:index,interval:1,picture:pic,incomplete:0,longestGapMS:40.2,
                samples:48000,audio:audio ? .left : .quiet,leftRMS:audio ? -35 : -75,rightRMS:-76,rails:0,
                videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:check))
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
        precondition(!screen.choice.wait && !screen.choice.includeLeadIn && screen.choice.seconds == 0 && screen.choice.countdown == 0)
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
        observe(true)
        precondition(screen.activeWriter?.recording == false)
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
        screen.cancelSetup()
        print("PASS opt-in resume requires two moving intervals with sound, original settings, open writer and fresh input. Cleared on the next setup.")
        screen.captureTitle = "Old title"
        screen.choice.wait = true
        screen.choice.seconds = 60
        screen.choice.countdown = 30
        let previous = UUID()
        screen.nextTape = previous
        screen.quickRecord()
        let initialWriter = screen.activeWriter
        screen.quickRecord()
        precondition(initialWriter != nil && screen.activeWriter === initialWriter && !screen.archiveWindow)
        precondition(!screen.choice.wait && screen.choice.seconds == 0 && screen.choice.countdown == 0)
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
        screen.resumeCapture(automatic:true)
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
        precondition(paused.segments.map(\.videoFrames) == [12,13,10] && paused.incomingMS == 2880)
        let join = RibbonNote.list(TakeLink(paused,at:screen.capture!.folder!),paused).first { $0.kind == .join }
        precondition(join?.time == 480)
        screen.returnToPreview()
        print("PASS manual pause prevents automatic resume. Simulated system sleep preserves a separately flagged gap, prevents quit until the recording verifies, and releases activity after close.")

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
        try viewingTools()
        for page in TapeGuide.Page.allCases {
            try render(TapeGuide(page:page).frame(width:530,height:624),as:"guide-"+page.rawValue)
        }
        inputChecks()
        let screen = Screen()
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
        try recordingChecks(screen)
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
