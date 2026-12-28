// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Simulate the independent frame, poll and summary clocks. No session is
// opened. All rendered video here is synthetic.
@MainActor enum ConnectionTests {
    static let device = CaptureHardware(name:"Studio Capture Test",compactName:"Studio USB",vendorID:0xeeee,productID:0x0038)
    static func sample(_ idle: Bool, second: Int = 1, locked: Bool = false, samples: Int = 48000) -> MonitorSnapshot {
        var picture = PictureEvidence(), check = IntervalCheck()
        for _ in 0..<4 {
            check.add(locked ? .stable(.pal) : .absent,vertical:locked,vcr:locked,color:locked)
        }
        for _ in 0..<25 { picture.add(minY:35,maxY:idle ? 35 : 200,chroma:84) }
        picture.finish(interval:1,standard:.pal)
        return MonitorSnapshot(elapsed:second,interval:1,picture:picture,incomplete:0,
              longestGapMS:40.1,samples:samples,audio:idle ? .quiet : .left,leftRMS:idle ? -74 : -15,
              rightRMS:-78,rails:0,videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:check)
    }
    static let flat = ImageRenderer(content:Color(red:0.036,green:0.114,blue:0.71)
          .frame(width:400,height:300)).cgImage!
    static let card = ImageRenderer(content:
        VStack(spacing:0) {
            HStack(spacing:0) {
                ForEach([Color.white,.yellow,.cyan,.green,.pink,.red,.blue,.black],id:\.self) { $0 }
            }.frame(height:204)
            HStack(spacing:0) { ForEach(0..<8,id:\.self) { i in Color(white:Double(7-i)/7) } }.frame(height:36)
            HStack { Inlay(height:18); Text("PAL    4∶3     •     TEST").font(.system(size:16,weight:.bold,design:.monospaced)) }
                .foregroundStyle(.white).frame(maxWidth:.infinity,maxHeight:.infinity).background(Enamel.night)
        }.frame(width:400,height:300)).cgImage!

    static func waitForVideo(_ screen: Screen) {
        if screen.interruption != nil { screen.beginSession(rechecking:true) }
        screen.setHardware(device)
        screen.state = .absent
        for _ in 0..<3 { screen.rehearseFrame(flat,kind:.decoderBlue) }
        screen.accept(sample(true))
    }
    static func showVideo(_ screen: Screen) {
        if screen.interruption != nil { screen.beginSession(rechecking:true) }
        screen.setHardware(device)
        screen.rehearseFrame(card,kind:.picture)
        screen.state = .stable(.pal)
        screen.accept(sample(false,second:2,locked:true))
    }

    // No audio device is opened. Hold an engine in start and stop to
    // reproduce route negotiation, then remove the source between callbacks.
    private final class SlowOutput: MonitorOutput, @unchecked Sendable {
        let start = DispatchSemaphore(value:0)
        let drain = DispatchSemaphore(value:0)
        private let gate = NSLock()
        private var counts = [0,0,0,0]
        var status: [Int] { gate.withLock { counts } }
        func prepare() throws {
            precondition(!Thread.isMainThread)
            let n = gate.withLock { counts[0] += 1; return counts[0] }
            if n == 1 {
                precondition(start.wait(timeout:.now()+4) == .success)
                throw ArchiveError("Obsolete startup failure.")
            }
            if n == 3 { throw ArchiveError("Current startup failure.") }
        }
        func submit(_ pcm: UnsafePointer<Int16>, _ count: Int) { gate.withLock { counts[1] += count } }
        func finish() {
            precondition(!Thread.isMainThread)
            let n = gate.withLock { counts[2] += 1; return counts[2] }
            if n == 2 { precondition(drain.wait(timeout:.now()+4) == .success) }
            gate.withLock { counts[3] += 1 }
        }
        @MainActor func renderRate() -> Double? { nil }
    }
    private static func checkAudio() {
        let fixture = SlowOutput()
        let screen = Screen(monitorAudio:MonitorAudio { fixture })
        func until(_ test: () -> Bool) {
            let end = Date().addingTimeInterval(4)
            while !test() && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.002)) }
            precondition(test(),"Timeout waiting for the monitoring fixture.")
        }
        screen.beginSession()
        screen.setHardware(device)
        screen.accept(sample(true,samples:0))
        precondition(!screen.monitorReady && !screen.listening && !screen.canToggleSound)
        [Int16(0),0].withUnsafeBufferPointer { screen.listen($0.baseAddress!,frames:1,first:true) }
        until { fixture.status[0] == 1 }
        precondition(screen.startingSound && screen.listening && screen.canToggleSound)
        screen.handleDisconnect(2)
        precondition(!screen.listening && !screen.startingSound && !screen.monitorReady)
        showVideo(screen)
        precondition(screen.listening && screen.startingSound)
        // These requests must coalesce while the first engine is starting.
        for _ in 0..<32 { screen.setSound(false); screen.setSound(true) }
        fixture.start.signal()
        until { !screen.startingSound }
        precondition(!screen.soundError && screen.listening && fixture.status == [2,0,1,1])
        [Int16(0),0].withUnsafeBufferPointer { screen.listen($0.baseAddress!,frames:1) }
        screen.setSound(false)
        until { fixture.status[2] == 2 }
        [Int16(0),0].withUnsafeBufferPointer { screen.listen($0.baseAddress!,frames:1) }
        precondition(!screen.listening && fixture.status == [2,1,2,1])
        screen.toggleSound()
        fixture.drain.signal()
        until { screen.soundError }
        showVideo(screen)
        precondition(screen.soundError && fixture.status[0] == 3)
        precondition(!screen.startingSound && !screen.listening)
        screen.toggleSound()
        until { !screen.startingSound }
        precondition(screen.listening && !screen.soundError)
        screen.setSound(false)
        until { fixture.status == [4,1,4,4] }
        print("PASS blocked sound start and stop off main, USB return, 64 competing requests, stale failure, current failure and retry. No audio device.")
    }

    private static func checkMonitorPreference() {
        let suite = "TapeShelf-Monitor-" + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let first = SilentOutput.screen(defaults)
        showVideo(first)
        precondition(first.listening && first.canToggleSound)
        first.setAirExternal(true)
        first.toggleSound()
        showVideo(first)
        precondition(!first.listening && !first.canToggleSound)
        first.setAirExternal(false)
        precondition(first.listening)
        first.setReviewAudio(true)
        first.handleDisconnect(2)
        showVideo(first)
        first.toggleSound()
        precondition(!first.listening && !first.canToggleSound)
        first.setReviewAudio(false)
        precondition(first.listening)
        first.toggleSound()
        first.handleDisconnect(2)
        showVideo(first)
        precondition(!first.listening && first.canToggleSound)

        let next = SilentOutput.screen(defaults)
        showVideo(next)
        precondition(!next.listening)
        next.setAirExternal(true)
        next.setSound(true,comparison:true)
        precondition(next.listening)
        next.setSound(false)
        next.setAirExternal(false)
        next.setReviewAudio(true)
        next.setSound(true,comparison:true)
        precondition(!next.listening)
        next.setReviewAudio(false)
        precondition(!next.listening)
        next.toggleSound()
        next.chooseInput(.separate)
        precondition(!next.listening && next.readyToReopen(code:4))
        next.beginSession()
        showVideo(next)
        precondition(next.listening)
        next.setAirExternal(true)

        let fresh = SilentOutput.screen(defaults)
        [Int16(0),0].withUnsafeBufferPointer { fresh.listen($0.baseAddress!,frames:1,first:true) }
        fresh.beginSession()
        RunLoop.main.run(until:Date().addingTimeInterval(0.02))
        precondition(!fresh.monitorReady && !fresh.listening)
        waitForVideo(fresh)
        precondition(fresh.listening && fresh.activeWriter == nil)
        fresh.handleDisconnect(2)
        print("PASS first audio, mute across reconnects and launches, input change, AirPlay comparison, review and a stale callback.")
    }

    private static func checkReleaseAndDisk() {
        let s = Screen()
        showVideo(s)
        s.accept(sample(false,second:12,locked:true))
        s.summary(sample(false,second:24,locked:true))
        s.inputLost()
        precondition(s.awaitingTransport && !s.readyForInput && s.snapshot?.elapsed == 12)
        s.summary(sample(false,second:25,locked:true))
        RunLoop.main.run(until:Date().addingTimeInterval(0.01))
        precondition(s.releasingInput && s.hardware == nil && s.picture == nil && !s.readyForInput)
        precondition(!s.recent.contains { $0.elapsed >= 24 })
        precondition(s.presentation == .deviceLeft && s.inputClosed(2) && !s.releasingInput)
        showVideo(s)
        precondition(!s.awaitingTransport)
        s.inputLost()
        RunLoop.main.run(until:Date().addingTimeInterval(0.01))
        _ = s.inputClosed(3)
        precondition(s.unsafeRetry && !s.releasingInput && s.presentation == .restart)
        var policy = ReconnectPolicy()
        for i in 0..<32 { policy.queueCheck(manual:i == 1) }
        precondition(policy.takeCheck(code:2,healthy:false) == true && policy.takeCheck(code:2,healthy:false) == nil)
        policy.queueCheck(manual:true)
        precondition(policy.takeCheck(code:3,healthy:false) == nil && policy.takeCheck(code:2,healthy:false) == nil)
        let plan = Screen()
        let delayed = DispatchSemaphore(value:0)
        let entered = DispatchSemaphore(value:0)
        plan.archiveWindow = true
        plan.destination = URL(fileURLWithPath:"/old")
        plan.refreshCapacity { _ in
            precondition(!Thread.isMainThread)
            entered.signal()
            precondition(delayed.wait(timeout:.now()+4) == .success)
            return 888
        }
        let deadline = Date().addingTimeInterval(3)
        while entered.wait(timeout:.now()) != .success {
            precondition(Date() < deadline)
            RunLoop.main.run(until:Date().addingTimeInterval(0.004))
        }
        precondition(plan.capacityPending && !plan.canStart)
        plan.destination = URL(fileURLWithPath:"/replacement")
        plan.refreshCapacity { _ in 55_000_000_000 }
        while plan.capacityPending && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
        precondition(plan.capacity == 55_000_000_000)
        delayed.signal()
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        precondition(plan.capacity == 55_000_000_000)
        print("PASS early USB loss, unsafe release, 32 queued checks coalesced, stale capacity reply and nonblocking replacement volume.")
    }

    private static func checkPreviewBackpressure() {
        let screen = Screen()
        screen.beginSession()
        screen.state = .stable(.pal)
        func submit(_ number: Int) {
            let frame = Data(repeating:UInt8(number),count:720*576*2)
            frame.withUnsafeBytes {
                screen.submit($0.baseAddress!.assumingMemoryBound(to:UInt8.self),width:720,height:576,
                              time:UInt64(number)*40_000_000)
            }
            screen.finishPreviewConversion()
        }
        func drain(_ count: Int) {
            let until = Date().addingTimeInterval(3)
            while screen.rendered < count && Date() < until {
                RunLoop.main.run(until:Date().addingTimeInterval(0.002))
            }
            precondition(screen.rendered == count)
        }
        submit(1)
        drain(1)
        for n in 2...33 { submit(n) }
        precondition(screen.rendered == 1)
        drain(2)
        precondition(screen.pictureHostNS == 33*40_000_000 && screen.displayedPAL?.first == 33)
        precondition(screen.precedingPAL == nil)
        submit(34)
        drain(3)
        precondition(screen.precedingPAL?.first == 33 && screen.displayedPAL?.first == 34)
        submit(35)
        screen.beginSession()
        RunLoop.main.run(until:Date().addingTimeInterval(0.02))
        precondition(screen.picture == nil && screen.pictureHostNS == nil && screen.displayedPAL == nil)

        showVideo(screen)
        screen.state = .absent
        screen.accept(sample(true))
        for _ in 0..<125 {
            screen.rehearseFrame(flat,kind:.decoderBlue)
            screen.rehearseFrame(flat,kind:.decoderBlue)
            precondition(!screen.presentation.waiting && screen.picture === flat)
            screen.rehearseFrame(card,kind:.picture)
            precondition(!screen.presentation.waiting && screen.picture === card)
        }
        waitForVideo(screen)
        precondition(screen.presentation == .videoLeft)
        screen.rehearseFrame(card,kind:.picture)
        precondition(!screen.presentation.waiting && screen.picture === card)
        print("PASS newest of 32 pending pictures, still adjacency, stale epoch, 125 blue bursts and immediate picture return.")
        let bars = Screen()
        bars.beginSession()
        let stride = 720*2
        var signal = Data(repeating:0,count:stride*576)
        let stripe: [UInt8] = [128,16,128,235,90,81,240,81,240,41,110,41]
        for row in Swift.stride(from:0,to:576,by:2) {
            let at = row*stride
            signal.replaceSubrange(at..<(at+stripe.count),with:stripe)
        }
        signal.withUnsafeBytes { bars.submit($0.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576) }
        bars.finishPreviewConversion()
        let until = Date().addingTimeInterval(2)
        while bars.picture == nil && Date() < until { RunLoop.main.run(until:Date().addingTimeInterval(0.002)) }
        let picture = bars.picture!
        precondition(picture.width == 720 && picture.height == 288 && bars.displayedPAL == signal)
        let rgb = picture.dataProvider!.data! as Data
        for row in 0..<288 {
            let i = row*picture.bytesPerRow
            precondition(rgb[i..<(i+3)].allSatisfy { $0 == 0 } && rgb[(i+4)..<(i+7)].allSatisfy { $0 >= 254 })
            precondition(rgb[i+8] >= 253 && rgb[i+9] < 3 && rgb[i+10] < 3)
            precondition(rgb[i+16] < 3 && rgb[i+17] < 3 && rgb[i+18] >= 253)
        }
        print("PASS BT.601 black, white, red and blue in each preview row, original interlaced bytes unchanged.")
    }

    static func run() throws {
        checkPreviewBackpressure()
        checkReleaseAndDisk()
        checkAudio()
        checkMonitorPreference()
        var cue = ArrivalGate()
        cue.observe(.needsDevice,now:0,motion:true)
        cue.observe(.showing,now:0.3,motion:true)
        precondition(cue.began == nil)
        cue.observe(.locked,now:1,motion:true)
        precondition(cue.began == 1)
        cue.observe(.videoLeft,now:2,motion:true)
        cue.observe(.locked,now:3,motion:true)
        precondition(cue.began == nil)
        cue.observe(.showing,now:7,motion:true)
        cue.observe(.locked,now:8,motion:true)
        precondition(cue.began == nil)
        cue.observe(.needsVideo,now:9,motion:false)
        cue.observe(.locked,now:10,motion:false)
        precondition(cue.began == nil)
        cue.observe(.deviceLeft,now:12,motion:true)
        cue.observe(.locked,now:13,motion:true)
        cue.finish(1)
        precondition(cue.began == 13)
        cue.finish(13)
        precondition(cue.began == nil)
        let hd = CGSize(width:1920,height:1080)
        precondition(ArrivalLayout.picture(hd,wide:true,padding:0) == CGRect(origin:.zero,size:hd))
        precondition(ArrivalLayout.picture(hd,wide:false,padding:0) == CGRect(x:240,y:0,width:1440,height:1080))
        precondition(ArrivalLayout.picture(CGSize(width:704,height:640),wide:false,padding:4) ==
                     CGRect(x:4,y:59,width:696,height:522))
        try lighting()
        let match = CaptureDeviceArrival.match()
        precondition((match?["idVendor"] as? NSNumber)?.intValue == 0x0fd9 &&
                     (match?["idProduct"] as? NSNumber)?.intValue == 0x0037)
        let other = CaptureDeviceArrival.match(device)
        precondition((other?["idVendor"] as? NSNumber)?.intValue == 0xeeee &&
                     (other?["idProduct"] as? NSNumber)?.intValue == 0x0038)
        let input = Screen()
        input.timingResult(DecoderTiming(values:evc_timing(htl:0x802,pll:0x161f1000,alternative:1)))
        input.pictureResult(PictureValues(contrast:112),error:"obsolete")
        let initial = CaptureSpeech.current(input)
        precondition(initial.connectedModel == nil && input.profile.usbID == nil)
        input.connected(.evc)
        input.beginSession(rechecking:true)
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        precondition(input.hardware == nil)
        precondition(input.levels == nil && input.levelsError == nil && input.decoder.values == nil && !input.settling)
        input.connected(.evc)
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        precondition(input.hardware == .evc && input.presentation == .acquiring)
        precondition(input.profile.usbID == "0fd9:0037" && input.profile.captureDevice == CaptureHardware.evc.name)
        let attached = CaptureSpeech.current(input)
        precondition(attached.change(from:initial)?.contains(CaptureHardware.evc.name) == true)
        precondition(CaptureSpeech.current(input).change(from:attached) == nil)
        input.setHardware(.evcDevice(revision:0x4002))
        precondition(input.hardware?.name == "Elgato Video Capture V2" && input.profile.usbRevision == "4002")
        precondition(input.profile.usbID == "0fd9:0037" && input.profile.usbRevision != CaptureHardware.evc.revisionLabel)
        input.setHardware(.evcDevice(revision:0x4001))
        precondition(input.hardware?.name == CaptureHardware.evc.name && input.profile.usbRevision == "4001")
        input.handleDisconnect(2)
        input.setHardware(.evc)
        precondition(input.hardware == nil && input.profile.usbID == nil && input.presentation == .deviceLeft)
        input.beginSession(rechecking:true)
        waitForVideo(input)
        precondition(input.hardware == device && input.profile.usbID == "eeee:0038" && input.presentation == .needsVideo)
        print("PASS model from active driver only. Late callback, disconnected, rechecking, registered and synthetic device, USB without video, one announcement.")
        var blue = Data(count:720*576*2)
        blue.withUnsafeMutableBytes { data in
            let bytes = data.bindMemory(to:UInt8.self)
            for i in stride(from:0,to:bytes.count,by:4) {
                bytes[i] = 212; bytes[i+1] = 35; bytes[i+2] = 114; bytes[i+3] = 35
            }
        }
        precondition(ViewfinderRaster.classify(blue,width:720,height:576) == .decoderBlue)
        precondition(ViewfinderRaster.classify(blue,width:720,height:480) == .picture)
        precondition(ViewfinderRaster.classify(Data(),width:720,height:576) == .picture)
        for i in [0,1,2,3,200_010,blue.count-1] {
            blue[i] &+= 1
            precondition(ViewfinderRaster.classify(blue,width:720,height:576) == .picture)
            blue[i] &-= 1
        }
        let s = Screen()
        s.showGuide = {}
        precondition(s.presentation == .starting)
        s.handleDisconnect(1)
        precondition(s.presentation == .needsDevice)
        try InterfaceTests.render(MonitorView(screen:s).environment(\.illustrationTime,3.10),
                                  as:"plug",width:890,height:702)
        let lost = CaptureSpeech.current(s)
        s.probe = .checking
        s.beginSession(rechecking:true)
        precondition(CaptureSpeech.current(s).change(from:lost) == nil)
        s.handleDisconnect(1)
        precondition(s.probe == .waiting && CaptureSpeech.current(s).change(from:lost) == nil)
        s.beginSession(rechecking:true)
        precondition(s.presentation == .needsDevice)
        s.state = .absent
        s.rehearseFrame(flat,kind:.decoderBlue)
        precondition(s.presentation == .acquiring && s.probe == .idle)
        s.state = .unavailable
        precondition(s.presentation == .showing)
        s.state = .absent
        s.picture = nil
        s.accept(sample(true))
        precondition(s.presentation == .acquiring)
        waitForVideo(s)
        precondition(s.presentation == .needsVideo)
        try InterfaceTests.render(MonitorView(screen:s).environment(\.illustrationTime,1.30),
                                  as:"wait",width:890,height:702)
        try InterfaceTests.render(MonitorView(screen:s).environment(\.illustrationTime,1.30),
                                  as:"wait-small",width:540,height:460,enhanced:true)
        // Vary every input independently. A real blue frame with lock, any
        // varying pixel, or unreliable reads must immediately restore video.
        s.state = .stable(.pal)
        precondition(s.presentation == .locked)
        s.state = .absent
        s.accept(sample(true,locked:true))
        precondition(!s.presentation.waiting)
        s.state = .unlocked
        precondition(!s.presentation.waiting)
        waitForVideo(s)
        precondition(s.presentation == .videoLeft)
        s.rehearseFrame(card,kind:.picture)
        precondition(s.presentation == .showing && s.state == .absent && s.snapshot!.picture.flat == 25)
        s.state = .acquiring(.pal)
        precondition(s.presentation == .showing)
        showVideo(s)
        precondition(s.presentation == .locked)
        try InterfaceTests.render(MonitorView(screen:s).environment(\.illustrationTime,0.61),
                                  as:"lock",width:890,height:702)
        s.lastFrameAge = 4
        precondition(s.presentation == .stalled)
        s.lastFrameAge = nil
        waitForVideo(s)
        precondition(s.presentation == .videoLeft)
        s.capture = CaptureProgress(phase:.writing,receivedMS:92_000,verifiedMS:75_000,video:2300,
                                    audio:4_416_000,checked:5,pendingMS:17_000)
        precondition(CaptureSpeech.current(s).change(from:CaptureSpeech(phase:.writing,locked:true))?.contains("still recording") == true)
        try InterfaceTests.render(MonitorView(screen:s),as:"quiet-recording",width:706,height:522)
        try InterfaceTests.render(MonitorView(screen:s),as:"quiet-small",width:540,height:460,enhanced:true)
        precondition(s.capture?.phase == .writing)
        s.capture = nil
        s.handleDisconnect(2)
        precondition(s.presentation == .deviceLeft && s.raster == .empty)
        s.beginSession(rechecking:true)
        precondition(s.presentation == .deviceLeft)
        showVideo(s)
        precondition(s.presentation == .locked)
        s.handleDisconnect(3)
        precondition(s.presentation == .restart)
        print("PASS USB identity, waiting and reconnect, idle field, one-pixel return, locked blue, stale, recording and unsafe stop.")
        try recordingStates()
    }

    static func lighting() throws {
        for enabled in [false,true] {
            for visible in [false,true] {
                for reduced in [false,true] {
                    let clock = MotionClock(running:enabled,visible:visible,reduced:reduced,sample:nil)
                    precondition(clock.active == (enabled && visible && !reduced))
                    let proof = MotionClock(running:enabled,visible:visible,reduced:reduced,sample:0.3)
                    precondition(!proof.active && (proof.sample != nil) == (enabled && !reduced))
                }
            }
        }
        let sizes: [(CGFloat,CGFloat,Bool,CGFloat)] = [
            (512,270,false,0),(480,270,true,0),(409,365,true,0),(509,276,true,4),(420,358,false,7)
        ]
        var tested = 0
        for (i,(width,height,wide,padding)) in sizes.enumerated() {
            let picture = ArrivalLayout.picture(CGSize(width:width,height:height),wide:wide,padding:padding)
            for time in [0.07,0.61,1.21] {
                let overlay = SignalArrival(signal:.locked,radius:8,padding:padding,wide:wide)
                    .environment(\.illustrationTime,time).background(Color.black)
                let image = try InterfaceTests.render(overlay,as:"perimeter-\(i)-\(time)",width:width,height:height)
                var lit = 0
                for y in stride(from:0,to:image.pixelsHigh,by:3) {
                    for x in stride(from:0,to:image.pixelsWide,by:3) {
                        let point = CGPoint(x:(CGFloat(x)+0.5)*width/CGFloat(image.pixelsWide),
                                            y:(CGFloat(y)+0.5)*height/CGFloat(image.pixelsHigh))
                        guard let color = image.colorAt(x:x,y:y)?.usingColorSpace(.sRGB) else {
                            throw ArchiveError("Missing perimeter proof pixels.")
                        }
                        if max(color.redComponent,color.greenComponent,color.blueComponent) > 0.02 {
                            precondition(!picture.contains(point),"Light entered the picture at \(point)")
                            lit += 1
                        }
                        tested += 1
                    }
                }
                if time == 0.61 { precondition((lit > 0) == (i != 1),"Incorrect light mask for size \(i)") }
            }
        }
        print("PASS \(tested) perimeter pixel checks in five layouts, 4:3 and wide, plus motion disabled, hidden and visible.")
    }

    private static func checkSelectionLocks() {
        let screen = Screen(allowsNewRecordings:false)
        showVideo(screen)
        screen.destination = FileManager.default.temporaryDirectory
        screen.capacity = 108_000_000_000
        precondition(screen.canChangeInput && !screen.canPlan && !screen.canStart && !screen.canQuickRecord)
        precondition(screen.recordingBlocker?.contains("preview only") == true)
        screen.recordingSetup()
        screen.quickRecord()
        screen.startCapture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let preview = ShelfModel(screen:screen,store:CatalogStore(directory:root),movies:root)
        preview.live = { preconditionFailure("An unavailable recording action left Archive") }
        precondition(!preview.fileBusy && !preview.canPlanRecording)
        preview.capture(again:false)
        precondition(!screen.archiveWindow && screen.activeWriter == nil && !screen.hasCapture)
        let recorder = Screen()
        let shelf = ShelfModel(screen:recorder,store:CatalogStore(directory:root),movies:root)
        shelf.live = preview.live
        precondition(shelf.canPlanRecording)
        recorder.scan = PALScan(origin:.composite)
        precondition(!shelf.canPlanRecording)
        shelf.capture(again:false)
        recorder.routing = true
        recorder.scan = nil
        shelf.capture(again:false)
        recorder.routing = false
        recorder.exportJob = ReviewJob()
        shelf.capture(again:false)
        recorder.exportJob = nil
        precondition(!recorder.archiveWindow && shelf.canPlanRecording)
        print("PASS preview-only, scanning, switching and exporting keep unavailable recording actions in Archive.")
        screen.beginScan()
        precondition(screen.scan != nil)
        screen.backgroundWork = "Checking files"
        screen.observeInputScan(sample(true))
        precondition(screen.scan == nil)
        for work in ["Checking files","Recovery","Export"] {
            screen.backgroundWork = work
            screen.chooseInput(.separate)
            screen.beginScan()
            precondition(!screen.canChangeInput && screen.scan == nil && !screen.routing)
        }
        screen.backgroundWork = nil
        screen.exportJob = ReviewJob()
        precondition(!screen.canChangeInput && !screen.canStart && !screen.canQuickRecord)
        screen.exportJob = nil
        screen.chooseInput(.separate)
        precondition(screen.routing)
        screen.backgroundWork = "Recovery"
        precondition(screen.readyToReopen(code:4) && !screen.routing && screen.connector == .composite)
        screen.beginSession()
        showVideo(screen)
        precondition(screen.readyForInput && !screen.canChangeInput && screen.connector == .composite)
        screen.backgroundWork = nil
        screen.beginScan()
        for _ in 0..<4 { screen.observeInputScan(sample(true)) }
        precondition(screen.readyToReopen(code:4) && screen.connector == .separate)
        screen.beginSession()
        screen.backgroundWork = "Recovery"
        waitForVideo(screen)
        precondition(screen.scan?.cancelled == true && !screen.routing && !screen.readyForInput)
        screen.backgroundWork = nil
        showVideo(screen)
        precondition(screen.routing)
        screen.backgroundWork = "Export"
        precondition(screen.readyToReopen(code:4) && screen.connector == .separate)
        screen.beginSession()
        showVideo(screen)
        precondition(!screen.routing && screen.scan?.cancelled == true)
        screen.backgroundWork = nil
        showVideo(screen)
        precondition(screen.readyToReopen(code:4) && screen.connector == .composite)
        screen.beginSession()
        showVideo(screen)
        precondition(screen.readyForInput && screen.canChangeInput && screen.scan == nil)
        print("PASS preview without a writer, file work blocks both legs of a PAL scan and restores the original socket.")
    }

    private static func checkStorageAndTimer(_ progress: CaptureProgress) throws {
        let screen = Screen()
        screen.handleDisconnect(1)
        screen.showGuide = {}
        try InterfaceTests.render(MonitorView(screen:screen),as:"plug-large",width:706,height:522,enhanced:true)
        let root = URL(fileURLWithPath:"/Volumes/Tapes")
        let other = URL(fileURLWithPath:"/Volumes/Weekend")
        screen.destination = root
        for save in [false,true] {
            screen.archiveWindow = true
            screen.choice.folder = other
            screen.plannedReserveGB = 10
            screen.capacity = 108_000_000_000
            precondition(screen.storageChanged && screen.recordingBudget?.reserve == 10_000_000_000)
            precondition(!screen.canStart && screen.destination == root && screen.storageReserveGB == 2)
            precondition(screen.startBlocker?.contains("Elgato Video Capture V2") == true && screen.hardware == nil)
            if save {
                screen.captureTitle = "Another cassette"
                screen.choice.seconds = 300
                screen.choice.wait = true
                screen.saveStorage()
                precondition(screen.destination == other && screen.storageReserveGB == 10)
            } else {
                try InterfaceTests.render(RecordingSetup(screen:screen),as:"plan-storage",width:508,height:792)
                screen.captureTitle = "Another cassette"
                screen.cancelSetup()
                precondition(screen.destination == root && screen.storageReserveGB == 2)
            }
            precondition(!screen.archiveWindow && screen.canPlan && !screen.storageChanged)
            precondition(screen.captureTitle.isEmpty, "A discarded title carried over to a different cassette")
            precondition(screen.choice.seconds == 0 && !screen.choice.wait && !screen.hasCapture)
        }
        screen.archiveWindow = true
        screen.capacity = 108_000_000_000
        screen.handleDisconnect(3)
        precondition(screen.startBlocker?.contains("reopen") == true)
        try InterfaceTests.render(RecordingSetup(screen:screen),as:"plan-unsafe",width:508,height:792)
        screen.cancelSetup()
        let checking = Screen()
        checking.destination = root
        checking.capacity = 108_000_000_000
        precondition(checking.startBlocker?.contains("Checking") == true)
        try InterfaceTests.render(RecordingSetup(screen:checking),as:"plan-checking",width:508,height:792)
        waitForVideo(checking)
        precondition(checking.startBlocker == nil && checking.canStart)
        checking.capacity = nil
        checking.capacityPending = true
        precondition(checking.startBlocker == "Checking free space…")
        try InterfaceTests.render(RecordingSetup(screen:checking),as:"plan-pending",width:508,height:792)
        checking.capacityPending = false
        checking.capacity = 1_000_000_000
        precondition(checking.startBlocker?.contains("another recording folder") == true)
        try InterfaceTests.render(RecordingSetup(screen:checking),as:"plan-too-small",width:508,height:792)
        screen.unsafeRetry = false
        waitForVideo(screen)
        screen.capture = progress
        screen.capture?.phase = .writing
        screen.choice.seconds = 300
        try InterfaceTests.render(MonitorView(screen:screen),as:"wait-record",width:706,height:522,enhanced:true)
        screen.requestStop()
        try InterfaceTests.render(StopConfirmation(screen:screen,request:screen.stopRequest!),as:"stop-timed",width:446,height:256,enhanced:true)
        screen.capture?.phase = .interrupted
        screen.choice.resumeOnPlayback = true
        try InterfaceTests.render(StopConfirmation(screen:screen,request:screen.stopRequest!),as:"stop-usb",width:446,height:324,enhanced:true)
        screen.choice.resumeOnPlayback = false
        screen.capture?.phase = .writing
        let recording = CaptureSpeech.current(screen)
        screen.stopRequest = nil
        screen.capture?.phase = .finishing
        screen.capture?.stopReason = CaptureProgress.timeLimitReason
        screen.automaticFinish = true
        precondition(CaptureSpeech.current(screen).change(from:recording)?.contains("Stop the player") == true)
        precondition(!screen.canChangeInput && screen.finishReminder.contains("Time limit"))
        try InterfaceTests.render(MonitorView(screen:screen),as:"time-limit",width:706,height:522,enhanced:true)
        screen.handleDisconnect(2)
        precondition(CaptureSpeech.current(screen).change(from:CaptureSpeech(phase:.finishing,stoppedForTime:true))?.contains("drive") == true)
        screen.automaticFinish = false
        screen.capture?.stopReason = nil
        try InterfaceTests.render(MonitorView(screen:screen),as:"checks-no-usb",width:706,height:522,enhanced:true)
        print("PASS no-device planning, Cancel and Save Storage, recording without video, time limit and verification after USB loss.")
    }

    private static func checkReceipts(_ screen: Screen,_ progress: CaptureProgress) throws {
        let location = URL(fileURLWithPath:"/Volumes/Tapes/Weekend/Capture")
        var saved = ArchiveSession(profile:screen.profile)
        saved.title = "Weekend"
        saved.closed = Date()
        saved.incomingMS = 90_000
        var piece = SegmentInfo(id:1,startMS:0,endMS:90_000)
        piece.verified = true
        saved.segments = [piece]
        var opened: URL?
        screen.showShelf = { opened = $0 }
        screen.archive = saved
        screen.capture = progress
        screen.capture?.folder = location
        screen.capture?.phase = .finishing
        screen.reviewSavedRecording()
        precondition(opened == nil)
        screen.capture?.phase = .verified
        screen.reviewSavedRecording()
        precondition(opened == location)
        try InterfaceTests.render(MonitorView(screen:screen),as:"plain-receipt",width:880,height:670)
        try InterfaceTests.render(MonitorView(screen:screen),as:"plain-receipt-small",width:540,height:460,enhanced:true)

        // Previously recovered recordings must keep the original ID in the
        // report without presenting the source ID as a timed signal warning.
        let reason = "Recovered copy of 22222222-1111-4444-9999-000000000000. Check the ending."
        saved.events.append(ArchiveEvent(atMS:0,track:"Session",reason:reason))
        saved.state = "Recovered copy · check ending"
        saved.title += " (recovered)"
        screen.archive = saved
        screen.capture?.phase = .review
        screen.capture?.checkedBytes = 0
        let clip = TakeLink(saved,at:location)
        precondition(saved.hasIssues && saved.recoveredCopy && ReviewCue(saved) == nil)
        precondition(RibbonNote.list(clip,saved).isEmpty)
        try InterfaceTests.render(MonitorView(screen:screen),as:"recovered-receipt",width:880,height:670)
        try InterfaceTests.render(MonitorView(screen:screen),as:"recovered-receipt-small",width:540,height:460,enhanced:true)
        saved.events.append(ArchiveEvent(atMS:30_000,track:"Input",reason:"Video signal lost"))
        precondition(ReviewCue(saved)?.atMS == 30_000 && saved.events.first?.reason == reason)
        precondition(RibbonNote.list(clip,saved).map(\.time) == [30_000])
        print("PASS review after checks, recovered source preserved in report and first signal warning at 30 s.")
    }

    private static func checkFinishedView() throws {
        let s = Screen()
        s.showGuide = {}
        var opened: URL?
        s.showShelf = { opened = $0 }
        let folder = URL(fileURLWithPath:"/Volumes/Tapes/Weekend/Capture",isDirectory:true)
        var item = ArchiveSession(profile:s.profile)
        item.title = "Weekend on the lake"
        item.closed = Date(timeIntervalSince1970:1_730_551_200)
        item.incomingMS = 90_000
        item.finishReason = CaptureProgress.manualReason
        for n in 0..<6 {
            var part = SegmentInfo(id:n+1,startMS:n*15_000,endMS:(n+1)*15_000)
            part.verified = true
            item.segments.append(part)
        }
        var p = CaptureProgress(phase:.verified,folder:folder,receivedMS:90_000,verifiedMS:90_000,
                                checked:6,checkedBytes:638_000_000,sceneScan:.init(phase:.complete,chapters:3))
        func finish() {
            p.completedSession = item
            s.capture = p
            s.archive = item
            s.showRecordingSummary(p)
        }
        showVideo(s)
        finish()
        let checking = CaptureSpeech(phase:.finishing)
        precondition(CaptureSpeech.current(s).change(from:checking)?.contains("Recording finished") == true)
        try InterfaceTests.render(MonitorView(screen:s),as:"finished-manual",width:880,height:670)
        precondition(s.visibleSummary?.sceneScan?.chapters == 3)
        p.sceneScan = .init(phase:.limited)
        finish()
        try InterfaceTests.render(MonitorView(screen:s),as:"finished-quick",width:540,height:460,enhanced:true)
        p.sceneScan = .init(phase:.complete,possible:1)
        finish()
        try InterfaceTests.render(MonitorView(screen:s),as:"finished-possible",width:540,height:460,enhanced:true)
        p.sceneScan = .init(phase:.complete,chapters:3,possible:1)
        item.segments[2].damaged = 3
        p.phase = .review
        finish()
        let speech = CaptureSpeech.current(s)
        precondition(speech.change(from:checking)?.contains("warning") == true)
        s.handleDisconnect(2)
        precondition(CaptureSpeech.current(s).change(from:speech) == nil)
        try InterfaceTests.render(MonitorView(screen:s),as:"finished-disconnected",width:880,height:670)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shelf = ShelfModel(screen:s,store:CatalogStore(directory:root),movies:root)
        let studio = StudioState(library:shelf)
        precondition(studio.select(.guide))
        try InterfaceTests.render(TapeStudio(state:studio),as:"finished-guide",width:706,height:580,enhanced:true)
        try InterfaceTests.render(TapeStudio(state:studio),as:"finished-sidebar",width:1140,height:805)
        precondition(studio.select(.live))
        shelf.live = { [weak studio] in precondition(studio?.select(.live) == true) }
        precondition(studio.select(.archive))
        s.destination = FileManager.default.temporaryDirectory
        shelf.capture(again:false)
        precondition(studio.page == .live && s.archiveWindow && s.visibleSummary == nil)
        s.cancelSetup()
        precondition(s.visibleSummary?.id == item.id)
        s.stopSheetVisible = true
        precondition(s.visibleSummary == nil)
        s.stopSheetVisible = false
        precondition(s.visibleSummary?.id == item.id)
        item.finishReason = CaptureProgress.videoLossReason
        item.title = "The summer we rented a boat and spent a week in the islands"
        p.stopReason = item.finishReason
        s.automaticFinish = true
        finish()
        try InterfaceTests.render(MonitorView(screen:s),as:"finished-small",width:540,height:460,enhanced:true)
        s.fullScreen = true
        try InterfaceTests.render(MonitorView(screen:s),as:"finished-full",width:1160,height:740)
        precondition(s.visibleSummary?.id == item.id && s.visibleSummary?.parts == 6)
        precondition(s.visibleSummary?.warning?.contains("3 incomplete pictures") == true)
        precondition(s.visibleSummary?.reason.contains("Video loss") == true)
        s.reviewSummary(UUID())
        precondition(opened == nil)
        s.reviewSummary(item.id)
        precondition(opened == folder)
        s.dismissSummary(UUID())
        precondition(s.visibleSummary != nil && s.automaticFinish)
        s.watchingReplay = true
        precondition(s.visibleSummary == nil)
        s.watchingReplay = false
        s.dismissSummary(item.id)
        precondition(s.visibleSummary == nil && !s.automaticFinish && s.capture?.done == true)
        for phase in [CaptureProgress.Phase.finishing,.failed,.disarmed,.paused,.interrupted,.writing] {
            p.phase = phase
            finish()
            precondition(s.recordingSummary == nil)
        }
        p.phase = .review
        item.segments[2].verified = false
        finish()
        precondition(s.recordingSummary == nil)
        item.segments[2].verified = true
        item.failure = "Could not save the project."
        finish()
        precondition(s.recordingSummary == nil)
        print("PASS recording summary after USB loss, spoken warnings, Plan and Stop sheets, Replay, stale actions and incomplete files.")
    }

    static func recordingStates() throws {
        try checkFinishedView()
        checkSelectionLocks()
        let s = Screen()
        s.capacity = 108_000_000_000
        s.destination = URL(fileURLWithPath:"/Volumes/Tapes")
        precondition(s.canPlan && !s.canStart && s.plannedSeconds == 3600)
        precondition(s.choice.estimate.archiveRate == nil && s.choice.estimate.bytes(seconds:3600) == 27_000_000_000)
        precondition(s.plannedBudget.requirement(seconds:3600) == 86_160_000_000)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan",width:508,height:792)
        try InterfaceTests.render(StoragePlanner(screen:s).details,as:"plan-details",width:366,height:410)
        s.choice.planMinutes = 180
        s.storageReserveGB = 10
        precondition(s.recordingBudget?.reserve == 10_000_000_000 && s.plannedSeconds == 10800)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-short",width:508,height:792,enhanced:true)
        s.choice.seconds = 30
        precondition(s.plannedSeconds == 30)
        s.choice = RecordingChoice()
        showVideo(s)
        precondition(s.canStart && s.canQuickRecord)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-connected",width:508,height:792)
        s.storageEstimate = { _ in StorageEstimate(archiveRate:420_000_000) }
        s.choice.estimate = s.storageEstimate(.rice)
        s.capacity = 45_000_000_000
        let budget = s.recordingBudget!
        precondition(s.canStart && s.choice.estimate.bytes(seconds:s.plannedSeconds) == 25_200_000_000)
        precondition(budget.requirement(seconds:s.plannedSeconds) > budget.free && !s.storageChanged)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-history",width:508,height:792)
        try InterfaceTests.render(StoragePlanner(screen:s).details,as:"plan-details-large",width:366,height:430,enhanced:true)
        s.selectEndPolicy(.videoLoss(600))
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-video-normal",width:508,height:826)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-video",width:508,height:826,enhanced:true)
        s.selectEndPolicy(.alertOnly)
        s.extraCompression = true
        precondition(s.choice.options.ffv1Coder == .range && s.choice.estimate.coder == .rice)
        precondition(s.recordingBudget == budget && !s.storageChanged)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-extra",width:508,height:792)
        try InterfaceTests.render(StoragePlanner(screen:s).details,as:"plan-other-compression",width:366,height:460,enhanced:true)
        s.storageEstimate = { coder in StorageEstimate(archiveRate:coder == .rice ? 420_000_000 : 395_000_000,coder:coder) }
        s.extraCompression = false
        s.extraCompression = true
        precondition(s.choice.estimate.bytes(seconds:3600) == 23_700_000_000 && s.recordingBudget == budget)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-extra-large",width:508,height:792,enhanced:true)
        s.extraCompression = false
        s.choice.seconds = 30
        precondition(s.choice.estimate.bytes(seconds:s.plannedSeconds) == 210_000_000)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-limit",width:508,height:792,enhanced:true)
        s.cancelSetup()
        precondition(s.choice.estimate.archiveRate == nil && s.canQuickRecord && !s.extraCompression)
        s.capacity = 10_300_000_000
        precondition(!s.canStart)
        precondition(Screen.recordingActivity.contains(.idleSystemSleepDisabled))
        precondition(Screen.recordingActivity.contains(.automaticTerminationDisabled))
        precondition(!Screen.recordingActivity.contains(.idleDisplaySleepDisabled))
        try InterfaceTests.render(MonitorView(screen:s),as:"record-key",width:540,height:460,enhanced:true)
        var p = CaptureProgress()
        s.capture = p
        s.originalProfile = s.profile
        precondition(FileCheckMeter.fraction(p) == 0)
        precondition(p.phase.symbol != CaptureProgress.Phase.verified.symbol)
        try InterfaceTests.render(MonitorView(screen:s),as:"prepare",width:540,height:460,enhanced:true)
        p.phase = .armed
        s.capture = p
        try InterfaceTests.render(MonitorView(screen:s),as:"arm",width:540,height:460,enhanced:true)
        p = CaptureProgress(phase:.writing,receivedMS:90_000,verifiedMS:75_000,video:2250,
                            audio:4_320_000,checked:5,moments:1,pendingMS:15_000)
        p.storage = StorageBudget(free:108_000_000_000)
        p.remainingSeconds = p.storage?.seconds
        p.estimatedSeconds = 7280
        p.checkedBytes = 983_000_000
        p.checkedAudioBytes = 14_400_000
        p.checkedIndexBytes = 510_000
        p.checkedBytesPerMinute = 786_400_000
        try InterfaceTests.render(SpaceReadout(progress:p).breakdown,as:"disk-details",width:366,height:420)
        try InterfaceTests.render(SpaceReadout(progress:p).breakdown,as:"disk-details-large",width:366,height:460,enhanced:true)
        p.folder = s.destination
        p.logEntries = 100
        p.sceneScan = .init(throughMS:60_000)
        try checkStorageAndTimer(p)
        s.capture = p
        s.requestStop()
        let ask = s.stopRequest!
        s.requestStop()
        precondition(ask == s.stopRequest && !ask.disarm && ask.applies(to:p))
        precondition(!ask.applies(to:CaptureProgress(phase:.verified)))
        precondition(!StopRequest(CaptureProgress(phase:.armed))!.applies(to:p))
        try InterfaceTests.render(StopConfirmation(screen:s,request:ask),as:"stop",width:446,height:206,enhanced:true)
        s.stopRequest = nil
        s.requestStop()
        s.confirmStop(ask)
        precondition(s.stopRequest != nil && s.stopRequest != ask)
        s.selectEndPolicy(.videoLoss(600))
        s.endRemaining = 17
        try InterfaceTests.render(StopConfirmation(screen:s,request:s.stopRequest!),as:"stop-video",width:446,height:256,enhanced:true)
        s.declineStop(s.stopRequest!)
        precondition(s.stopRequest == nil && s.endRemaining == nil && s.watch.dismissed)
        s.resetEndWatch()
        s.selectEndPolicy(.alertOnly)
        for (stage,name) in [(CaptureProgress.Phase.writing,"recording"),(.paused,"paused"),(.armed,"armed")] {
            s.capture?.phase = stage
            s.requestQuit()
            let request = s.stopRequest!
            precondition(request.quitting && request.disarm == (stage == .armed))
            s.requestQuit()
            precondition(s.stopRequest == request)
            try InterfaceTests.render(StopConfirmation(screen:s,request:request),as:"quit-"+name,width:446,height:225,enhanced:true)
            s.stopRequest = nil
            s.confirmStop(request)
            precondition(!s.quitAfterCapture)
        }
        s.capture = p
        try InterfaceTests.render(MonitorView(screen:s),as:"live",width:880,height:670)
        try InterfaceTests.render(MonitorView(screen:s),as:"live-small",width:540,height:460,enhanced:true)
        let status = SceneScanLabel(scan:p.sceneScan!)
        precondition(status.title == "Finding scenes" && status.detail.contains("00:01:00"))
        s.capture?.sceneScan?.phase = .deferred
        try InterfaceTests.render(MonitorView(screen:s),as:"scene-wait",width:540,height:460,enhanced:true)
        s.capture?.sceneScan?.phase = .limited
        try InterfaceTests.render(MonitorView(screen:s),as:"scene-fallback",width:540,height:460,enhanced:true)
        s.capture = p
        s.capture?.remainingSeconds = 48
        try InterfaceTests.render(MonitorView(screen:s),as:"protect",width:540,height:460,enhanced:true)
        s.capture?.phase = .paused
        precondition(s.readyToResume)
        try InterfaceTests.render(MonitorView(screen:s),as:"paused",width:540,height:460,enhanced:true)
        let pause = CaptureSpeech.current(s)
        s.capture?.storage = StorageBudget(free:1_000_000_000)
        s.capture?.remainingSeconds = 0
        s.capture?.blockedForSpace = true
        let refusal = s.capture?.storage?.refusal
        s.capture?.warning = refusal
        precondition(s.captureWarning == nil && !s.canResume && s.captureHeading(.paused) == "Paused")
        let held = CaptureSpeech.current(s)
        precondition(held.change(from:pause)?.contains("recording drive") == true)
        try InterfaceTests.render(MonitorView(screen:s),as:"low-space-pause",width:540,height:460,enhanced:true)
        s.capture?.phase = .armed
        precondition(s.storageHold?.contains("disarm") == true)
        try InterfaceTests.render(MonitorView(screen:s),as:"low-space-armed",width:706,height:522,enhanced:true)
        s.capture?.phase = .interrupted
        s.choice.resumeOnPlayback = true
        waitForVideo(s)
        precondition(!s.canResume && !s.readyToResume)
        try InterfaceTests.render(MonitorView(screen:s),as:"low-space-reconnect",width:706,height:522,enhanced:true)
        s.choice.resumeOnPlayback = false
        s.capture?.storage = nil
        s.capture?.warning = "The recording drive is unavailable."
        precondition(!s.canResume && s.captureHeading(.interrupted) == "Recording paused" && s.captureWarning != nil)
        try InterfaceTests.render(MonitorView(screen:s),as:"drive-unavailable",width:706,height:522,enhanced:true)
        showVideo(s)
        s.capture = p
        s.capture?.phase = .paused
        precondition(s.canResume && CaptureSpeech.current(s).change(from:held)?.contains("Resume") == true)
        s.capture = p
        print("PASS storage plan before USB, 10 GB reserve, independent timer, background activity, Pause, Stop request, duplicate, stale and disarm confirmation.")
        let started = CaptureSpeech.current(s)
        p.moments += 1
        p.uncertainMark = true
        s.capture = p
        precondition(CaptureSpeech.current(s).change(from:started)?.contains("Check the time") == true)
        p.phase = .interrupted
        s.capture = p
        s.handleDisconnect(2)
        precondition(!s.readyToResume && s.captureHeading(p.phase) == "Recording paused")
        waitForVideo(s)
        precondition(!s.readyToResume && s.captureHeading(p.phase) == "Waiting for video")
        precondition(s.canResume)
        let waiting = CaptureSpeech.current(s)
        showVideo(s)
        precondition(s.readyToResume && s.captureHeading(p.phase) == "Ready to resume")
        precondition(CaptureSpeech.current(s).change(from:waiting)?.contains("Resume") == true)
        try InterfaceTests.render(MonitorView(screen:s),as:"resume",width:540,height:460,enhanced:true)
        s.setHardware(CaptureHardware(name:"Other Capture Test",compactName:"Other USB",vendorID:0xeeee,productID:0x0039))
        precondition(!s.canResume && s.captureHeading(p.phase) == "Different adapter")
        precondition(CaptureSpeech.current(s).change(from:waiting)?.contains(device.name) == true)
        try InterfaceTests.render(MonitorView(screen:s),as:"mismatch",width:706,height:522,enhanced:true)
        showVideo(s)
        s.connector = .separate
        precondition(!s.canResume && s.captureHeading(p.phase) == "Different input")
        s.connector = .composite
        s.capture?.phase = .paused
        s.handleDisconnect(2)
        showVideo(s)
        precondition(s.capture?.phase == .paused && s.canResume && s.readyToResume && s.pendingRestore == nil)
        try InterfaceTests.render(MonitorView(screen:s),as:"manual-reconnect",width:706,height:522,enhanced:true)
        s.capture = p
        s.choice.resumeOnPlayback = true
        precondition(!s.readyToResume && s.captureHeading(p.phase) == "Waiting for playback")
        s.choice.resumeOnPlayback = false
        s.originalProfile = nil
        precondition(!s.readyToResume && s.captureHeading(p.phase) == "Restore settings")
        p.phase = .finishing
        s.capture = p
        precondition(FileCheckMeter.fraction(p) == 5.0/6.0 && p.phase.symbol != CaptureProgress.Phase.verified.symbol)
        try InterfaceTests.render(MonitorView(screen:s),as:"checks",width:540,height:460,enhanced:true)
        p.pendingMS = 0
        p.verifiedMS = 90_000
        p.checked += 1
        precondition(FileCheckMeter.fraction(p) == 1 && !p.done)
        s.capture = p
        try InterfaceTests.render(MonitorView(screen:s),as:"scene-finish",width:540,height:460,enhanced:true)
        p.phase = .verified
        s.capture = p
        try InterfaceTests.render(SpaceReadout(progress:p).breakdown,as:"disk-checked",width:366,height:380,enhanced:true)
        s.capture?.stopReason = CaptureProgress.videoLossReason
        s.automaticFinish = true
        try InterfaceTests.render(MonitorView(screen:s),as:"video-finished",width:540,height:460,enhanced:true)
        s.acknowledgeFinish()
        s.capture = p
        try InterfaceTests.render(MonitorView(screen:s),as:"verified",width:540,height:460,enhanced:true)
        try checkReceipts(s,p)
        let plan = Screen()
        plan.destination = URL(fileURLWithPath:"/Volumes/Tapes")
        let tape = TapeCard(id:UUID(uuidString:"ABCD1234-1234-4321-1234-000011112222")!,
                            label:TapeLabel(name:"The summer we rented a boat and spent a week in the islands"),takes:[])
        plan.storageEstimate = { _ in StorageEstimate(archiveRate:420_000_000) }
        plan.recordingSetup(tape:tape)
        precondition(plan.choice.estimate.archiveRate == 420_000_000)
        plan.choice.estimate = StorageEstimate()
        plan.captureTitle = "Another boat trip"
        plan.capacity = 108_000_000_000
        try InterfaceTests.render(RecordingSetup(screen:plan),as:"capture-again",width:508,height:792,enhanced:true)
        plan.plannedReserveGB = 10
        plan.choice.wait = true
        try InterfaceTests.render(RecordingSetup(screen:plan),as:"capture-again-storage",width:508,height:792,enhanced:true)
        plan.extraCompression = true
        plan.saveStorage()
        precondition(!plan.extraCompression)
        precondition(plan.storageReserveGB == 10 && plan.nextTape == nil && plan.choice.tapeName == nil)
        precondition(!plan.archiveWindow && !plan.choice.wait && plan.captureTitle.isEmpty)
        print("PASS Save Storage keeps only the folder and reserve, clearing the title, tape association and start options.")
        print("PASS preparation, armed, uncertain mark, interruption, restored picture, input mismatch, verification progress and final receipt.")
    }
}
