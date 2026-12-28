// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit
import AVFoundation

// Realtime, entirely synthetic input through the preview AND writer. No
// hardware, no GUI windows, no sound output and no access to Movies.
@main @MainActor enum PreviewStress {
    nonisolated static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    static let duration = 40
    static func wait(_ condition: () -> Bool) throws {
        let until = Date().addingTimeInterval(60)
        while Date() < until && !condition() { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
        guard condition() else { throw ArchiveError("UI load test timed out.") }
    }
    // Sample the real, thread-safe measurements used by the reel display.
    // Export directly, avoiding the app's post-export Finder action.
    static func checkExport(_ folder: URL) throws {
        let job = ReviewJob()
        var result: Result<URL,Error>?
        Task { @MainActor in
            result = await Task.detached(priority:.utility) {
                Result { try job.export(folder:folder) }
            }.value
        }
        var observed = [MovieProgress]()
        let until = Date().addingTimeInterval(180)
        repeat {
            let p = job.progress
            if let last = observed.last {
                precondition(p.stage.rawValue >= last.stage.rawValue)
                if last.stage == p.stage { precondition(p.fraction >= last.fraction) }
            }
            if p != observed.last { observed.append(p) }
            if result != nil { break }
            guard Date() < until else { job.cancel(); throw ArchiveError("Export timed out.") }
            RunLoop.main.run(until:Date().addingTimeInterval(0.003))
        } while true
        let file = try result!.get()
        let report: ReviewLog = try LocalStore.load(file.deletingPathExtension().appendingPathExtension("json"))
        let digest = try LocalStore.hash(file)
        precondition(report.frames == duration*50 && report.mp4SHA256 == digest)
        for stage in [MovieProgress.Stage.convert,.decode,.validate] {
            let step = observed.filter { $0.stage == stage }
            precondition(!step.isEmpty && step.allSatisfy { $0.total == (stage == .validate ? 4 : duration*1000) })
            precondition(step.contains { $0.done > 0 })
            print("TEST \(stage) · \(step.count) distinct readings · last \(step.last!.done) of \(step.last!.total)")
        }
        precondition(job.progress.stage == .published && job.progress.fraction == 1)
        print("PASS measured export conversion, playback check, verification and matching 50p MP4 checksum.")
    }
    // Send a burst to a deliberately slow writer. The TV must yield long
    // before the capture queue fills. Continue delivering after it stops.
    static func priority(_ root: URL, frames: [Data], pcm: Data) throws {
        let screen = Screen()
        let encoder = try AirEncoder(wide:false,stereo:false)
        screen.airFeed.attach(encoder)
        defer { screen.airFeed.attach(nil); encoder.stop() }
        let watch = ProgressWatch()
        let options = WriteOptions(memoryLimit:12*1024*1024,simulatedDelayUS:5_000)
        let writer = CaptureWriter(destination:root,profile:CaptureProfile(),title:"Admission test",options:options,
                                   update:{ watch.notice($0) })
        writer.begin()
        _ = try watch.wait(done:false)
        screen.writerLock.withLock { screen.writer = writer }
        for i in 1...60 {
            let time = UInt64(1_000_000_000+i*8_000_000)
            pcm.withUnsafeBytes { screen.archive(video:false,time:time,bytes:$0.baseAddress!,length:$0.count,intact:true) }
            if i%5 == 0 {
                frames[i/5].withUnsafeBytes {
                    screen.archive(video:true,time:time,bytes:$0.baseAddress!,length:$0.count,intact:true)
                }
            }
            if i == 40 {
                precondition(encoder.problem?.contains("recording queue") == true && writer.recording)
                screen.airFeed.attach(nil)
                encoder.stop()
            }
        }
        writer.finish()
        let result = try watch.wait(done:true)
        precondition(result.video == 12 && result.audio == 23040 && result.verifiedMS == 480 && result.pendingMS == 0)
        print("PASS forced backlog stopped AirPlay first. All 12 video frames and 23,040 PCM frames verified.")
    }

    static func main() throws {
        setbuf(stdout,nil)
        let together = CommandLine.arguments.contains("--loopback")
        let navigating = CommandLine.arguments.contains("--navigate")
        let root = URL(fileURLWithPath:".build",isDirectory:true)
            .appendingPathComponent("ui-load-"+UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        guard try LocalStore.free(root) > 10_000_000_000 else { throw ArchiveError("Skipping for space.") }
        if CommandLine.arguments.contains("--reconnect") {
            try reconnect(root)
            return
        }
        let frames = (0..<50).map(Endurance.image)
        let zeros = Data(repeating:0,count:384*4)
        if together { try priority(root,frames:frames,pcm:zeros) }
        let screen = Screen()
        let backend = CaptureFixture()
        let input = CaptureCoordinator(screen:screen,backend:backend)
        input.connect()
        backend.latest.resolve()
        let output = backend.latest.output
        output.connected(.evcDevice(revision:0x4002))
        try wait { screen.hardware != nil }
        defer { input.shutdown {}; backend.latest.finish() }
        if together {
            precondition(!screen.canStreamLive)
            frames[0].withUnsafeBytes {
                screen.submit($0.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576)
            }
            try wait { screen.picture != nil }
            precondition(screen.canStreamLive && !screen.readyForInput)
            let air = screen.air
            air.sound = false
            guard let choice = air.chooseTV() else { throw ArchiveError("Missing TV player.") }
            air.pickerChanged(true)
            precondition(air.phase == .choose && air.testEncoder == nil && choice.isMuted && screen.airPickerOpen)
            air.pickerChanged(false)
            precondition(air.chooseTV() === choice && !screen.airPickerOpen && !screen.airPreparing && !screen.airExternal)
            try wait { choice.timeControlStatus == .playing || air.error != nil }
            guard let title = choice.currentItem, let url = (title.asset as? AVURLAsset)?.url else {
                throw ArchiveError(air.error ?? "Missing AirPlay title.")
            }
            precondition(url.host == "127.0.0.1" && url.pathExtension == "mp4")
            precondition(title.tracks.map { $0.assetTrack?.mediaType } == [.video])
            precondition(air.testEncoder == nil && choice.isMuted && !choice.allowsExternalPlayback)
            air.stop()
            precondition(air.phase == .off && choice.currentItem == nil && air.error == nil)
            guard let lost = air.chooseTV() else { throw ArchiveError("Missing TV player on reconnect.") }
            air.simulatedRoute = true
            try wait { air.testEncoder != nil || air.error != nil }
            precondition(air.phase == .preparing && lost.currentItem != nil)
            air.simulatedRoute = false
            try wait { air.phase == .off }
            precondition(air.playback.status == .disconnected && lost.currentItem == nil && !screen.airExternal)
            guard let next = air.chooseTV() else { throw ArchiveError("Couldn’t reopen the route list.") }
            precondition(next !== choice && air.testEncoder == nil)
            air.pickerChanged(true)
            air.simulatedRoute = true
            air.pickerChanged(false)
            try wait { air.testEncoder != nil || air.error != nil }
            precondition(air.phase == .preparing && air.player === next && screen.airExternal)
            print("PASS first-picture AirPlay, silent title, cancel, route loss before Live, reopen and immediate selection.")
        }
        screen.state = .stable(.pal)
        screen.levels = PictureValues(contrast:112)
        screen.decoder = DecoderTiming(values:evc_timing(htl:0x802,pll:0x161f1000,alternative:1))
        screen.accept(MonitorSnapshot(elapsed:0,interval:1,picture:PictureEvidence(),incomplete:0,
            longestGapMS:40,samples:48000,audio:.silence,leftRMS:-80,rightRMS:-80,rails:0,videoErrors:0,
            audioErrors:0,shortRuns:0,longRuns:0))
        screen.destination = root
        let navigation = navigating ? StressNavigation(screen:screen,root:root) : nil
        defer { navigation?.close() }
        if !together && !navigating {
            screen.recordingSetup()
            try wait { !screen.capacityPending }
        }
        defer { screen.air.stop() }
        let requested = now()
        if together || navigating { screen.quickRecord() }
        else {
            screen.startCapture()
            try wait { screen.capture?.phase == .writing || screen.capture?.done == true }
        }
        guard screen.activeWriter?.recording == true else { throw ArchiveError(screen.capture?.warning ?? "Could not start test.") }
        let admission = Double(now()-requested)/1e6
        let sent = DispatchSemaphore(value:0)
        let stills = DispatchGroup()
        let start = now()
        let seconds = duration
        DispatchQueue.global(qos:.userInitiated).async {
            let bridge = SyntheticBridge(output)
            for i in 1...seconds*125 {
                let t = start+UInt64(i)*8_000_000, now = Self.now()
                if now < t { usleep(UInt32((t-now)/1000)) }
                bridge.deliver(i%5 == 0 ? frames[i/5%50] : nil,pcm:zeros,time:t,tick:i)
            }
            sent.signal()
        }
        var latencies = [Double](), draw = [Double](), markDelays = [Double]()
        var lastPicture: UInt64 = 0, nextDraw: UInt64 = 0
        var nextMark = start+2_000_000_000
        var highQueue = 0, livePrints = 0
        var pictures = 0
        var playback = 0.0
        var disconnected = false
        var asked = false, cancelled = false
        while sent.wait(timeout:.now()) != .success {
            let now = now()
            let p = screen.capture
            if !asked && now >= start+3_000_000_000 {
                screen.requestStop()
                precondition(screen.stopRequest != nil && screen.activity != nil)
                asked = true
            }
            if asked && !cancelled && now >= start+6_000_000_000 {
                precondition(screen.activeWriter?.recording == true && screen.stopRequest != nil)
                screen.stopRequest = nil
                cancelled = true
            }
            guard p?.done == false else { throw ArchiveError(p?.warning ?? "Early finish") }
            highQueue = max(highQueue,p?.backlogBytes ?? 0)
            livePrints = max(livePrints,p?.sceneScan?.featurePrints ?? 0)
            if let time = screen.pictureHostNS, time != lastPicture, time <= now {
                lastPicture = time
                latencies.append(Double(now-time)/1e6)
            }
            if now >= nextMark && now < start+UInt64(seconds)*1_000_000_000 {
                screen.markVisibleFrame()
                markDelays.append(Double(Self.now()-now)/1e6)
                nextMark += 5_000_000_000
                if together, let still = screen.freezeStill() {
                    let path = root.appendingPathComponent("Still-\(pictures).png")
                    pictures += 1
                    DispatchQueue.global(qos:.utility).async(group:stills) {
                        do {
                            let data = try StillSource.png(still.image())
                            let file = try StillSource.save(data,to:path,automatic:true)
                            precondition(try! Data(contentsOf:file) == data)
                        } catch { fatalError("PNG stress save failed: \(error)") }
                    }
                }
            }
            if together && !disconnected {
                if let error = screen.air.error { throw ArchiveError(error) }
                // Simulate deprioritized local drawing for longer than an
                // AirPlay poll. The independently fed encoder must continue.
                if now > start+15_000_000_000 && now < start+16_000_000_000 {
                    screen.lastFrameAge = 4
                }
                if let player = screen.air.player {
                    precondition(player.isMuted && !player.allowsExternalPlayback)
                    let t = player.currentTime().seconds
                    if t.isFinite { playback = max(t,playback) }
                }
                if now >= start+31_000_000_000 {
                    precondition(screen.air.phase == .sending && playback > 12)
                    precondition((screen.air.player?.currentItem?.asset as? AVURLAsset)?.url.pathExtension == "m3u8")
                    screen.air.stop()
                    precondition(screen.air.phase == .off && !screen.airPreparing && !screen.airExternal)
                    precondition(screen.air.player == nil && screen.activeWriter?.recording == true)
                    disconnected = true
                }
            }
            if let navigation {
                if !asked || cancelled { try navigation.tick(now) }
            } else if now >= nextDraw {
                nextDraw = now+250_000_000
                let n = draw.count
                if together { screen.fullScreen = n%12 >= 6 }
                autoreleasepool {
                    let preview = MonitorView(screen:screen,expanded:n%3 != 1)
                        .frame(width:n%4 == 1 ? 540 : 720,height:n%4 == 1 ? 460 : 780)
                    let rendered = ImageRenderer(content:preview).cgImage
                    precondition(rendered?.width == (n%4 == 1 ? 540 : 720))
                }
                draw.append(Double(Self.now()-now)/1e6)
            }
            RunLoop.main.run(until:Date().addingTimeInterval(0.002))
        }
        let finish = now()
        screen.finishCapture()
        try wait { screen.capture?.done == true }
        precondition(cancelled && screen.stopRequest == nil && screen.activity == nil)
        if together {
            precondition(disconnected && pictures == 8 && stills.wait(timeout:.now()+10) == .success)
            print(String(format:"PASS shared source, muted AVPlayer loopback clock %.3f s, 8 PNGs, full screen and live route stop during quick recording.",playback))
        }
        let after = Double(now()-finish)/1e9
        guard let last = screen.capture, let saved = screen.archive, saved.finished else {
            throw ArchiveError(screen.capture?.warning ?? "Not finalized.")
        }
        func stats(_ samples: [Double]) -> String {
            let ordered = samples.sorted()
            guard let highest = ordered.last else { return "No samples" }
            return String(format:"n=%d, median %.2f ms, p95 %.2f ms, max %.2f ms",
                ordered.count,ordered[ordered.count/2],ordered[ordered.count*95/100],highest)
        }
        print("TEST stress · preview host timestamp to main poll · "+stats(latencies))
        if let navigation {
            print("TEST navigation · 125 tapes while recording · "+stats(navigation.latencies))
            for page in StudioPage.allCases {
                print("TEST navigation · "+page.rawValue+" · "+stats(navigation.times[page] ?? []))
                if let times = navigation.times[page], let first = times.first {
                    print(String(format:"TEST %@ · first %.2f ms · subsequent ",page.rawValue,first)+stats(Array(times.dropFirst())))
                }
            }
            precondition(navigation.latencies.count >= 180)
            print("PASS page changes during capture, stop confirmation cancelled and recording activity held.")
        } else {
            print("TEST stress · offscreen view rendered at 4 Hz · "+stats(draw))
        }
        print("TEST stress · Mark Moment main call · "+stats(markDelays))
        print(String(format:"TEST %.1f ms to admission, %.2f s finish, %d rendered, %d incoming, %d bytes largest observed queue.",
                     admission,after,screen.rendered,last.video,highQueue))
        precondition(last.video == duration*25 && last.audio == duration*48000)
        guard livePrints > 0 else { throw ArchiveError("Vision did not run during capture under UI load.") }
        print("PASS \(livePrints) Vision feature prints before Finish. Saved all \(last.video) pictures and \(last.audio) PCM frames.")
        precondition(last.pendingMS == 0 && last.verifiedMS == duration*1000 && last.checked == 3)
        precondition(markDelays.count == 8 && saved.moments.count == markDelays.count)
        precondition(saved.moments.allSatisfy { $0.frame != nil && $0.part != nil && $0.uncertain != true })
        precondition(saved.segments.allSatisfy { $0.verified && $0.damaged == 0 })
        let checksum = try LocalStore.hash(last.folder!.appendingPathComponent(CaptureLogInfo.filename))
        precondition(saved.captureLog?.measurements == duration && saved.captureLog?.sha256 == checksum)
        print("PASS one signal sample per second and verified recording log under UI load.")
        print("PASS UI stress, all \(last.video) frames, \(last.audio) PCM frames, \(last.checked) parts, 8 exact visible-frame bookmarks, \(saved.events.count) report events.")
        if together { try checkExport(last.folder!) }
    }
}
