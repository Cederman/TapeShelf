// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

@MainActor enum CaptureBackendTests {
    private static let device = CaptureHardware.evcDevice(revision:0x4002)

    static func wait(_ condition: () -> Bool, line: UInt = #line) {
        let until = Date().addingTimeInterval(10)
        while !condition() && Date() < until { RunLoop.main.run(until:Date().addingTimeInterval(0.002)) }
        precondition(condition(),"Timed out waiting for a synthetic input at line \(line).")
    }

    private static func open(_ backend: CaptureFixture, _ screen: Screen) -> CaptureOutput {
        let output = backend.latest.output
        backend.latest.resolve()
        output.connected(device)
        output.signal(.stable(.pal))
        output.summary(ConnectionTests.sample(false,locked:true,samples:0))
        wait { screen.hardware == device && screen.readyForInput }
        return output
    }

    static func run() throws {
        for (code,reason) in [CaptureEnd.stopped,.unavailable,.lost,.unsafe,.switched].enumerated() {
            precondition(CaptureEnd.elgato(Int32(code),switching:false) == reason)
        }
        precondition(CaptureEnd.elgato(0,switching:true) == .switched)
        precondition(CaptureEnd.elgato(3,switching:true) == .unsafe)
        let format = DeliveredFormat.elgatoPAL
        precondition(format.video?.cadence == .init(25,1) && format.video?.fields == .topFirstAssumed)
        precondition(format.audio?.rate == 48_000 && format.audio?.channels == 2 && format.clock == .monotonicArrivalEnd)
        try switchingAndResume()
        closeDuringOpen()
        failedRelease()
    }

    private static func closeDuringOpen() {
        for fail in [false,true] {
            let backend = CaptureFixture(), screen = Screen()
            let input = CaptureCoordinator(screen:screen,backend:backend)
            input.connect()
            let opening = backend.latest
            var replies = 0
            input.shutdown { replies += 1 }
            precondition(input.working && replies == 0 && opening.stops == 0)
            opening.output.connected(device)
            opening.resolve(fail ? .unavailable : nil)
            if !fail {
                precondition(opening.stops == 1 && replies == 0 && input.working)
                input.shutdown { replies += 1 }
                opening.output.summary(ConnectionTests.sample(false))
                opening.finish()
                opening.stop { precondition($0 == .stopped) }
            }
            input.connect(manual:true)
            RunLoop.main.run(until:Date().addingTimeInterval(0.02))
            precondition(!input.working && replies == (fail ? 1 : 2) && backend.opens.count == 1)
            precondition(screen.hardware == nil && screen.snapshot == nil && !screen.monitorReady)
        }
        print("PASS Quit waits for a pending open, a late connection and every stop reply. A failed open also drains.")
    }

    private static func failedRelease() {
        let backend = CaptureFixture(), screen = Screen()
        let input = CaptureCoordinator(screen:screen,backend:backend)
        input.connect()
        let output = open(backend,screen)
        output.inputLost()
        wait { screen.releasingInput && backend.latest.stops == 1 }
        input.connect(manual:true)
        input.connect(arrival:true)
        precondition(backend.opens.count == 1 && input.working)
        backend.latest.finish(.unsafe)
        input.connect(manual:true)
        precondition(!input.working && screen.unsafeRetry && backend.opens.count == 1 && !screen.canChangeInput)
        print("PASS a failed USB drain blocks queued, manual and arrival retries.")
    }

    private static func switchingAndResume() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try LocalStore.directory(root)
        defer { try? FileManager.default.removeItem(at:root) }
        let backend = CaptureFixture(), screen = SilentOutput.screen()
        let input = CaptureCoordinator(screen:screen,backend:backend)
        input.connect()
        let first = open(backend,screen)
        for phase: CaptureProgress.Phase in [.preparing,.armed,.writing,.paused,.interrupted,.finishing] {
            screen.capture = CaptureProgress(phase:phase)
            precondition(!input.select(.elgato(.separate)) && !screen.canChangeInput)
        }
        screen.capture = nil
        for work in ["Checking files","Recovery","Export"] {
            screen.backgroundWork = work
            precondition(!input.select(.elgato(.separate)))
        }
        screen.backgroundWork = nil
        screen.exportJob = ReviewJob()
        precondition(!input.select(.elgato(.separate)))
        screen.exportJob = nil

        let image = Endurance.image(0)
        let pcm = Data(repeating:0,count:1920*4)
        func preview(_ output: CaptureOutput, _ time: UInt64) {
            image.withUnsafeBytes { output.submit($0.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576,time:time) }
            screen.finishPreviewConversion()
        }
        preview(first,1)
        screen.chooseInput(.separate)
        precondition(screen.routing && screen.awaitingTransport && backend.latest.stops == 1)
        precondition(!input.select(.elgato(.composite)) && backend.opens.count == 1)
        backend.latest.finish(.switched)
        let second = open(backend,screen)
        precondition(screen.connector == .separate && screen.picture == nil && screen.interruption == nil)
        screen.chooseInput(.composite)
        backend.latest.finish()
        let third = open(backend,screen)
        precondition(first.id != third.id && first.request == third.request && input.selected == third.request)
        preview(third,3)
        wait { screen.pictureHostNS == 3 }
        for old in [first,second] {
            old.connected(.evc)
            old.signal(.absent)
            old.pictureResult(PictureValues(contrast:116),error:nil)
            old.timingResult(DecoderTiming(error:"Old input"))
            old.summary(ConnectionTests.sample(true,second:12))
            pcm.withUnsafeBytes { old.listen($0.bindMemory(to:Int16.self).baseAddress!,frames:1920,first:true) }
            preview(old,7)
            old.inputLost()
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.02))
        precondition(screen.pictureHostNS == 3 && screen.hardware == device && screen.state == .stable(.pal))
        precondition(screen.levels == nil && screen.decoder.error == nil && !screen.listening)
        precondition(!screen.awaitingTransport && screen.snapshot?.elapsed == 1 && screen.connector == .composite)
        print("PASS Composite to S-Video and back. Late sound, frames, settings, signal and loss cannot reach the new session.")

        // Hold Resume inside the real writer's volume probe, then lose USB.
        let entered = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
        var block = false
        let lock = NSLock()
        screen.destination = root
        screen.capacity = 20_000_000_000
        screen.choice.resumeOnPlayback = true
        var options = screen.choice.options
        options.space = { _ in
            if lock.withLock({ let held = block; block = false; return held }) {
                entered.signal()
                precondition(release.wait(timeout:.now()+6) == .success)
            }
            return 20_000_000_000
        }
        screen.startCapture(options:options)
        wait { screen.capture?.phase == .writing }
        let start = DispatchTime.now().uptimeNanoseconds
        func send(_ output: CaptureOutput, at tick: Int) {
            let time = start + UInt64(tick)*40_000_000
            for (video,block) in [(true,image),(false,pcm)] {
                block.withUnsafeBytes {
                    output.archive(video:video,time:time,bytes:$0.baseAddress!,length:$0.count,intact:true)
                }
            }
        }
        for i in 1...5 { send(third,at:i) }
        send(first,at:6)
        third.inputLost()
        precondition(screen.awaitingTransport && screen.activeWriter?.recording == false)
        wait { screen.capture?.phase == .interrupted && backend.latest.stops == 1 }
        input.connect(arrival:true)
        backend.latest.finish(.lost)
        let fourth = open(backend,screen)
        lock.withLock { block = true }
        screen.resumeCapture()
        precondition(entered.wait(timeout:.now()+5) == .success)
        fourth.inputLost()
        screen.resumeCapture()
        release.signal()
        wait { backend.latest.stops == 1 }
        backend.latest.finish(.lost)
        input.connect(manual:true)
        let last = open(backend,screen)
        precondition(screen.activeWriter?.recording == false)
        func playback(_ second: Int) {
            var reading = ConnectionTests.sample(false,second:second,locked:true)
            reading.check.meanChange = 8
            reading.check.across = 5
            precondition(PlaybackEvidence(reading) == .movingWithAudio)
            last.summary(reading)
            wait { screen.snapshot?.elapsed == second }
        }
        playback(2)
        precondition(screen.activeWriter?.recording == false)
        playback(3)
        wait { screen.activeWriter?.recording == true && screen.capture?.phase == .writing }
        send(fourth,at:28)
        third.inputLost()
        for i in 30...34 { send(last,at:i) }
        screen.finishCapture()
        wait { screen.capture?.done == true }
        guard let session = screen.archive, let folder = screen.capture?.folder else {
            throw ArchiveError(screen.capture?.warning ?? "Missing recording from the connection fixture.")
        }
        precondition(session.finished && session.profile.usbRevision == "4002" && session.segments.count == 2)
        precondition(session.segments.allSatisfy { $0.verified && $0.videoFrames == 5 && $0.soundFrames == 9_600 })
        let rows = try Data(contentsOf:folder.appendingPathComponent(CaptureLogInfo.filename)).split(separator:10)
            .map { try JSONDecoder().decode(CaptureLogEntry.self,from:Data($0)) }
        precondition(rows.filter { $0.kind == "resumeRequested" }.compactMap(\.reason) == ["playbackDetected"])
        precondition(rows.contains { $0.reason == "transportChanged" } && rows.filter { $0.kind == "usbGap" }.count == 1)
        screen.returnToPreview()
        screen.openCapture(folder)
        precondition(screen.archive?.id == session.id && screen.archive?.finished == true)
        print("PASS loss during Resume, two fresh playback readings and one opt-in resume. Reopened 10 frames and 19,200 PCM frames in two verified parts.")
        last.inputLost()
        wait { backend.latest.stops == 1 }
        var drained = false
        input.shutdown { drained = true }
        precondition(!drained && input.working && backend.latest.stops == 1)
        backend.latest.finish(.lost)
        precondition(drained && !input.working)
    }
}
