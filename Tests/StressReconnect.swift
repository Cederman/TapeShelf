// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

// Repeated loss uses the real callback, monitor, queue, writer, stop sheet
// model and persistent three-page window. No driver, user media or speakers.
extension PreviewStress {
    // Measure this test process only. Count compressed and dirty memory too.
    private static func footprintMiB() -> Double {
        var stats = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue:stats)/MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to:&stats) { p in
            p.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {
                task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Double(stats.phys_footprint)/1_048_576
    }

    static func reconnect(_ root: URL) throws {
        let extended = CommandLine.arguments.contains("--soak")
        let losses = extended ? 60 : 3
        if extended {
            guard try LocalStore.free(root) > 15_000_000_000 else { throw ArchiveError("Skipping for space.") }
            setbuf(stdout,nil)
        }
        let screen = SilentOutput.screen()
        let backend = CaptureFixture()
        let input = CaptureCoordinator(screen:screen,backend:backend)
        screen.destination = root
        let device = CaptureHardware(name:"Test A",compactName:"A",vendorID:0xeeee,productID:0x0038)
        let other = CaptureHardware(name:"Test B",compactName:"B",vendorID:0xeeee,productID:0x0039)
        let sample = MonitorSnapshot(elapsed:0,interval:1,picture:PictureEvidence(),incomplete:0,
            longestGapMS:40,samples:48000,audio:.silence,leftRMS:-80,rightRMS:-80,rails:0,videoErrors:0,
            audioErrors:0,shortRuns:0,longRuns:0)
        let images = (0..<50).map(Endurance.image)
        let pcm = Data(repeating:0,count:384*4)
        let nav = StressNavigation(screen:screen,root:root)
        defer { nav.close() }
        var interruptedChanges = 0
        var reactions = [Double]()
        var since = 0
        for run in 0...losses {
            input.connect()
            let connection = backend.latest
            connection.resolve()
            let output = connection.output
            output.connected(run == 0 ? device : other)
            try wait { screen.hardware != nil }
            screen.state = .stable(.pal)
            screen.levels = PictureValues(contrast:112)
            screen.accept(sample)
            precondition(screen.readyForInput && screen.listening)
            if run == 0 {
                screen.quickRecord()
            } else {
                // A different adapter with identical picture settings is not
                // enough evidence to resume the same take.
                precondition(!screen.canResume && screen.resumeMismatch?.detail.contains(device.name) == true)
                screen.resumeCapture()
                precondition(screen.notice?.contains(device.name) == true && screen.activeWriter?.recording == false)
                output.connected(device)
                try wait { screen.hardware == device }
                screen.accept(sample)
                screen.resumeCapture()
            }
            try wait { screen.activeWriter?.recording == true && screen.capture?.phase == .writing }
            let sent = DispatchSemaphore(value:0)
            let start = now()
            DispatchQueue.global(qos:.userInitiated).async {
                let feed = SyntheticBridge(output)
                for i in 1...250 {
                    let t = start+UInt64(i)*8_000_000, now = Self.now()
                    if now < t { usleep(UInt32((t-now)/1000)) }
                    feed.deliver(i%5 == 0 ? images[(i/5+run)%50] : nil,pcm:pcm,time:t,tick:i)
                }
                sent.signal()
            }
            var marked = false
            while sent.wait(timeout:.now()) != .success {
                try nav.tick(now())
                if !marked, let time = screen.pictureHostNS, time >= start+1_000_000_000 {
                    screen.markVisibleFrame()
                    screen.toggleSound()
                    precondition(!screen.listening && screen.activeWriter?.recording == true)
                    marked = true
                }
                RunLoop.main.run(until:Date().addingTimeInterval(0.002))
            }
            precondition(marked && screen.activity != nil)
            screen.toggleSound()
            precondition(screen.listening)
            if run == losses { break }

            // The loss notification precedes driver teardown. Hold the
            // latter open while the user changes pages and declines Stop.
            let lost = now()
            DispatchQueue.global(qos:.userInitiated).async { output.inputLost() }
            try wait { screen.releasingInput && connection.stops == 1 }
            reactions.append(Double(now()-lost)/1e6)
            precondition(screen.picture == nil && !screen.readyForInput && !screen.listening && screen.activeWriter?.recording == false)
            try wait { screen.capture?.phase == .interrupted }
            screen.resumeCapture()
            precondition(screen.activeWriter?.recording == false)
            screen.requestStop()
            precondition(screen.stopRequest != nil && screen.activity != nil)
            screen.stopRequest = nil
            let count = nav.latencies.count
            let until = now()+550_000_000
            while now() < until {
                try nav.tick(now(),recording:false)
                RunLoop.main.run(until:Date().addingTimeInterval(0.002))
            }
            interruptedChanges += nav.latencies.count-count
            precondition(input.working && backend.opens.count == run+1)
            connection.finish(.lost)
            precondition(!screen.releasingInput && !screen.readyForInput && !screen.canQuickRecord)
            if extended && (run+1)%10 == 0 {
                let block = nav.latencies[since...].sorted()
                print(String(format:"SOAK %d losses · %d switches · median %.2f ms · p95 %.2f ms · %.1f MiB process footprint",
                    run+1,block.count,block[block.count/2],block[block.count*95/100],footprintMiB()))
                since = nav.latencies.count
            }
        }
        screen.finishCapture()
        try wait { screen.capture?.done == true }
        input.shutdown {}
        backend.latest.finish()
        precondition(!input.working)
        guard let last = screen.capture, let saved = screen.archive, let folder = last.folder else {
            throw ArchiveError("Missing recovery result.")
        }
        precondition(last.phase == .review && saved.finished && screen.activity == nil)
        let parts = losses+1
        precondition(last.video == parts*50 && last.audio == parts*96_000 && last.checked == parts && last.pendingMS == 0)
        precondition(saved.segments.allSatisfy { $0.verified && $0.videoFrames == 50 && $0.soundFrames == 96_000 })
        precondition(saved.moments.count == parts && saved.moments.allSatisfy { $0.frame != nil && $0.uncertain != true })
        precondition(saved.events.filter { $0.reason == "USB connection interrupted" }.count == losses)
        let log = folder.appendingPathComponent(CaptureLogInfo.filename)
        let digest = try LocalStore.hash(log)
        precondition(digest == saved.captureLog?.sha256)
        let rows = try Data(contentsOf:log).split(separator:10).map { try JSONDecoder().decode(CaptureLogEntry.self,from:Data($0)) }
        let gaps = rows.filter { $0.kind == "usbGap" }
        precondition(gaps.count == losses && gaps.allSatisfy { ($0.throughMS ?? 0)-$0.atMS >= 500 })
        precondition(rows.filter { $0.kind == "resumeRequested" }.count == losses)
        precondition(interruptedChanges >= losses*3 && nav.latencies.count > losses*15)
        let ordered = nav.latencies.sorted()
        print(String(format:"TEST %d page changes (%d interrupted), median %.2f ms, p95 %.2f ms, latest observed loss %.2f ms.",
            ordered.count,interruptedChanges,ordered[ordered.count/2],ordered[ordered.count*95/100],reactions.max()!))
        print("PASS \(losses) losses, mismatched input refused, cancelled stops, \(gaps.count) flagged gaps, \(parts) checked parts, \(last.video) frames, \(last.audio) PCM and \(saved.moments.count) exact bookmarks.")
    }
}
