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

    static func recordingStates() throws {
        let s = Screen()
        s.capacity = 108_000_000_000
        s.destination = URL(fileURLWithPath:"/Volumes/Tapes")
        precondition(s.canPlan && !s.canStart && s.plannedSeconds == 3600)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan",width:508,height:792)
        s.choice.planMinutes = 180
        s.storageReserveGB = 10
        precondition(s.recordingBudget?.reserve == 10_000_000_000 && s.plannedSeconds == 10800)
        try InterfaceTests.render(RecordingSetup(screen:s),as:"plan-short",width:508,height:792,enhanced:true)
        s.choice.seconds = 30
        precondition(s.plannedSeconds == 30)
        s.choice = RecordingChoice()
        showVideo(s)
        precondition(s.canStart && s.canQuickRecord)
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
        p.checkedBytesPerMinute = 786_400_000
        p.folder = s.destination
        p.logEntries = 100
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
        s.stopRequest = nil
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
        s.capture?.remainingSeconds = 48
        try InterfaceTests.render(MonitorView(screen:s),as:"protect",width:540,height:460,enhanced:true)
        s.capture?.phase = .paused
        precondition(s.readyToResume)
        try InterfaceTests.render(MonitorView(screen:s),as:"paused",width:540,height:460,enhanced:true)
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
        let waiting = CaptureSpeech.current(s)
        showVideo(s)
        precondition(s.readyToResume && s.captureHeading(p.phase) == "Ready to resume")
        precondition(CaptureSpeech.current(s).change(from:waiting)?.contains("Resume") == true)
        try InterfaceTests.render(MonitorView(screen:s),as:"resume",width:540,height:460,enhanced:true)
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
        p.phase = .verified
        s.capture = p
        try InterfaceTests.render(MonitorView(screen:s),as:"verified",width:540,height:460,enhanced:true)
        print("PASS preparation, armed, uncertain mark, interruption, restored picture, input mismatch, verification progress and final receipt.")
    }
}
