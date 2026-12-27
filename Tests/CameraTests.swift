// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import SwiftUI

// Interface Lab and the automated checks share these local endpoints. No
// AVCaptureDevice calls, TCC dialogs, audio output or USB clients in the lab.
@MainActor final class CameraFixture: CameraBackend {
    static let mic = CaptureSource(id:.init(backend:.avFoundation,key:"microphone"),
        name:"USB Audio",capabilities:[.audio])
    static let video = CaptureSource(id:.init(backend:.avFoundation,key:"source"),
        name:"USB Video",capabilities:[.video],associatedAudio:mic.id)
    static let other = CaptureSource(id:.init(backend:.avFoundation,key:"second"),
        name:"Studio Camera",capabilities:[.video],builtIn:true)
    static let devices = [video,mic,other]
    let transport = CaptureFixture()
    var sources = devices
    var accessVideo = CameraAccess.allowed
    var accessAudio = CameraAccess.allowed
    var changed: (() -> Void)?
    var prompts = [CameraMedia]()
    var answer: (() -> Void)?
    var scans = 0
    var rehearsing = false
    var openedSettings: CameraMedia?
    var latest: CaptureFixture.Connection { transport.latest }

    func discover(_ completion: @escaping ([CaptureSource]) -> Void) {
        scans += 1
        completion(sources)
    }
    func watch(_ changed: (() -> Void)?) { self.changed = changed }
    func access(_ media: CameraMedia) -> CameraAccess { media == .video ? accessVideo : accessAudio }
    func authorize(_ media: CameraMedia, completion: @escaping () -> Void) {
        prompts.append(media)
        answer = completion
    }
    func showSettings(_ media: CameraMedia) {
        openedSettings = media
        if rehearsing {
            accessVideo = .allowed
            accessAudio = .allowed
            changed?()
        }
    }

    func open(_ request: CaptureRequest, output: CaptureOutput,
              completion: @escaping (Result<any CaptureConnection,CaptureEnd>) -> Void) {
        transport.open(request,output:output,completion:completion)
        if rehearsing {
            latest.automaticStop = true
            ready()
        }
    }

    func ready() {
        let connection = latest
        connection.resolve()
        let interval = CMTime(value:1,timescale:25)
        connection.output.withCamera { camera in
            camera.configured(CameraConfiguration(video:"400 × 300 · BGRA",minimum:interval,maximum:interval,
                                audio:connection.output.request.audio == .none ? nil : .testStereo,hasClock:true))
        }
    }

    func simulate(_ key: Int, on camera: CameraPreview, silent: Bool = false) {
        accessVideo = key == 4 ? .denied : .allowed
        sources = key == 5 ? [Self.other] : Self.devices
        changed?()
        if key == 5 { return }
        camera.selectVideo(Self.video)
        if silent { camera.selectAudio(nil) }
        guard key == 7 || key == 8 else { return }
        var r = CameraReading()
        r.format.video = .init(width:400,height:300,pixelFormat:key == 8 ? "hvc1" : "BGRA",cadence:.init(25,1),
                               fields:.progressive,sampleAspect:.init(1,1),colour:nil)
        r.layout = key == 8 ? "No image buffer" : "Packed · 1600 bytes/row"
        r.conversion = key == 8 ? "Unavailable" : "Core Image to RGB"
        let interval = CMTime(value:1,timescale:25)
        for t in [CMTime.zero,interval] { r.video.record(t,duration:interval) }
        r.videoArrival = ProcessInfo.processInfo.systemUptime
        let sound = latest.output.request.audio != .none
        if sound {
            r.format.audio = .testStereo
            r.audio.record(.zero,duration:interval)
            r.levels = [-15,-36]
            r.audioArrival = r.videoArrival
        }
        latest.output.report(r.format)
        latest.output.withCamera { $0.receive(CameraDelivery(reading:r,video:true,image:key == 7 ? ConnectionTests.card : nil,audio:sound)) }
    }
}

private extension DeliveredFormat.Audio {
    static let testStereo = Self(rate:48_000,channels:2,layout:"Left, right",encoding:"Signed 16-bit LE PCM · interleaved")
}

@MainActor enum CameraTests {
    private static let a = CameraFixture.video, b = CameraFixture.other, mic = CameraFixture.mic

    static func run() throws {
        let info: [String:Any] = ["CFBundleIdentifier":PreviewShelf.identifier,"TapeShelfCapturePrototype":true,
                                  "NSCameraUsageDescription":"Picture","NSMicrophoneUsageDescription":"Sound"]
        let normal = try PreviewShelf.forLaunch(["CFBundleIdentifier":"local.vhscapture.signalmonitor"])
        precondition(normal == nil)
        for key in ["TapeShelfCapturePrototype","CFBundleIdentifier","NSCameraUsageDescription","NSMicrophoneUsageDescription"] {
            var broken = info
            broken.removeValue(forKey:key)
            do { _ = try PreviewShelf.forLaunch(broken); preconditionFailure("Incomplete prototype opened.") }
            catch is ArchiveError {}
        }
        for key in ["CFBundleDocumentTypes","UTExportedTypeDeclarations","TapeShelfUpdatePublicKey"] {
            var broken = info
            broken[key] = "unexpected"
            do { _ = try PreviewShelf.forLaunch(broken); preconditionFailure("Unsafe launch.") } catch is ArchiveError {}
        }
        guard let shelf = try PreviewShelf.forLaunch(info) else { throw ArchiveError("Missing temporary catalog.") }
        defer { try? FileManager.default.removeItem(at:shelf.root) }
        precondition(shelf.store.directory != CatalogStore.personal.directory && shelf.store.directory != shelf.media)
        let off = CameraFixture()
        let normalInput = CaptureCoordinator(screen:Screen(),backend:off)
        normalInput.start()
        precondition(off.transport.opens.count == 1 && off.latest.output.request == .elgato(.composite))
        precondition(off.changed == nil && off.scans == 0 && off.prompts.isEmpty)
        off.latest.resolve()
        normalInput.shutdown {}
        off.latest.finish()
        precondition(!normalInput.working)
        pairing()
        try combined()
        permissions()
        identity()
        lifecycle()
        try previewOnly(shelf)
        try samples()
        try render(shelf)
        try movies(shelf)
    }

    private static func pairing() {
        let twin = CaptureSource(id:.init(backend:.avFoundation,key:"same-name"),name:mic.name,capabilities:[.audio])
        let video = CaptureSource(id:a.id,name:a.name,capabilities:[.video])
        let mux = CaptureSource(id:b.id,name:b.name,capabilities:[.video,.audio])
        func pair(_ linked: Set<CaptureSource.ID>, reverse: Bool = false) -> CaptureSource.ID? {
            let inputs = CaptureDevices.resolve([.init(source:video,links:linked),
                .init(source:mic,links:reverse ? [video.id] : []),.init(source:twin,links:[])])
            return inputs.first { $0.id == video.id }?.associatedAudio
        }
        precondition(pair([]) == nil && pair([mic.id,twin.id]) == nil)
        precondition(pair([mic.id]) == mic.id && pair([],reverse:true) == mic.id)
        precondition(CaptureDevices.resolve([.init(source:mux,links:[])]).first?.associatedAudio == mux.id)
        print("PASS muxed, forward and reverse audio links. No guess from duplicate names or ambiguous inputs.")
    }

    private static func combined() throws {
        let mac = CameraFixture(), usb = CaptureFixture()
        let camera = CameraPreview(backend:mac)
        let screen = Screen(inputs:.all(camera)), input = CaptureCoordinator(screen:screen,backend:usb)
        input.start()
        precondition(screen.camera == nil && screen.canPlan && !screen.previewBundle)
        precondition(mac.scans == 1 && mac.prompts.isEmpty && mac.transport.opens.isEmpty)
        let first = usb.latest
        first.resolve(.unavailable)
        precondition(!input.working && screen.canChooseSource && !screen.canChangeInput)
        screen.showGuide = {}
        let view = MonitorView(screen:screen).environment(\.illustrationTime,3.10)
        try InterfaceTests.render(view,as:"inputs-missing",width:890,height:702)
        try InterfaceTests.render(view,as:"inputs-missing-small",width:540,height:460,enhanced:true)
        precondition(CaptureSpeech.current(screen).change(from:CaptureSpeech())?.contains("video source") == true)
        camera.selectVideo(a)
        let open = mac.latest
        precondition(input.selected?.video == a.id && screen.camera === camera && !screen.canPlan)
        precondition(input.selected?.audio == .endpoint(mic.id) && open.stops == 0)
        input.chooseElgato()
        precondition(open.stops == 0 && usb.opens.count == 1 && camera.video == nil)
        open.resolve()
        precondition(open.stops == 1 && usb.opens.count == 1)
        open.finish()
        precondition(usb.opens.count == 2 && input.selected == .elgato(.composite) && screen.camera == nil)
        let pal = usb.latest
        pal.resolve()
        open.output.withCamera { _ in preconditionFailure("An old camera sent a frame to Elgato.") }
        mac.changed?()
        precondition(pal.stops == 0 && mac.transport.opens.count == 1)
        screen.capture = CaptureProgress(phase:.paused)
        camera.selectVideo(a)
        precondition(screen.camera == nil && pal.stops == 0)
        screen.capture = nil
        camera.selectVideo(b)
        precondition(pal.stops == 1 && mac.transport.opens.count == 1)
        camera.selectVideo(a)
        pal.finish()
        precondition(mac.transport.opens.count == 2 && mac.latest.output.request.video == a.id)
        mac.ready()
        pal.output.fail(.lost)
        precondition(!screen.awaitingTransport && input.working && screen.camera === camera)
        screen.libraryExport = true
        input.chooseElgato()
        precondition(screen.camera === camera && mac.latest.stops == 0)
        screen.libraryExport = false
        input.chooseElgato()
        mac.latest.finish(.unsafe)
        precondition(screen.unsafeRetry && !input.working && usb.opens.count == 2)
        input.shutdown {}
        precondition(mac.changed == nil)
        print("PASS automatic discovery alongside Elgato, no automatic camera open, locked routes, pending opens and safe handoff in both directions.")
    }

    private static func permissions() {
        let backend = CameraFixture()
        backend.sources = []
        backend.accessVideo = .unknown
        backend.accessAudio = .unknown
        let camera = CameraPreview(backend:backend)
        let input = CaptureCoordinator(screen:Screen(inputs:.preview(camera)))
        input.start()
        precondition(camera.phase == .choose && camera.videos.isEmpty && !input.working)
        precondition(backend.prompts.isEmpty && backend.scans == 1 && input.selected == nil)
        backend.sources = CameraFixture.devices
        backend.changed?()
        precondition(input.selected == nil && !input.working && backend.prompts.isEmpty)
        camera.selectVideo(a)
        precondition(backend.prompts == [.video] && camera.phase == .permission && camera.audio == mic)
        backend.accessVideo = .denied
        backend.answer?()
        precondition(camera.phase == .denied && camera.video == a && !input.working && backend.prompts == [.video])
        camera.backend.showSettings(.video)
        precondition(backend.openedSettings == .video)
        backend.accessVideo = .allowed
        camera.refresh()
        precondition(input.working && backend.latest.output.request.audio == .none)
        backend.ready()
        camera.selectAudio(mic)
        precondition(backend.prompts == [.video,.audio] && backend.latest.stops == 1)
        backend.accessAudio = .denied
        backend.answer?()
        backend.latest.finish()
        backend.ready()
        precondition(camera.phase == .waiting && camera.sound == .denied && input.selected?.audio == CaptureRequest.Audio.none)
        backend.accessAudio = .allowed
        camera.refresh()
        precondition(backend.latest.stops == 1)
        backend.latest.finish()
        precondition(backend.latest.output.request.audio == .endpoint(mic.id))
        backend.ready()
        backend.sources = [a,b]
        backend.changed?()
        backend.latest.finish()
        backend.ready()
        precondition(camera.video == a && camera.audio == mic && camera.sound == .missing && camera.phase == .waiting)
        input.shutdown {}
        backend.latest.finish()
        precondition(backend.changed == nil && !input.working)
        let oldCount = backend.transport.opens.count
        backend.answer?()
        precondition(backend.transport.opens.count == oldCount)
        print("PASS discovery without prompts or selection. Camera denial, regrant, video-only fallback, microphone regrant and missing audio.")
    }

    private static func identity() {
        let backend = CameraFixture()
        let camera = CameraPreview(backend:backend), input = CaptureCoordinator(screen:Screen(inputs:.preview(camera)))
        let twin = CaptureSource(id:.init(backend:.avFoundation,key:"another"),name:a.name,capabilities:[.video])
        let local = CaptureSource(id:mic.id,name:mic.name,capabilities:[.audio],builtIn:true)
        backend.sources = [a,local,b]
        input.start()
        camera.selectVideo(a)
        backend.ready()
        precondition(camera.audio == nil && backend.latest.output.request.audio == .none)
        camera.sleep()
        precondition(camera.phase == .interrupted && backend.latest.stops == 1)
        backend.sources = [twin,b,local]
        backend.changed?()
        backend.latest.finish()
        camera.refresh(retry:true)
        precondition(camera.phase == .missing && camera.video == a && !input.working)
        precondition(backend.transport.opens.count == 1 && backend.prompts.isEmpty)
        backend.sources = [twin,b,local,a]
        backend.changed?()
        backend.ready()
        precondition(backend.latest.output.request.video == a.id && camera.audio == nil)
        camera.selectAudio(local)
        backend.latest.finish()
        backend.ready()
        precondition(backend.latest.output.request.audio == .endpoint(local.id))
        camera.selectVideo(twin)
        backend.latest.finish(.unsafe)
        camera.refresh(retry:true)
        camera.selectVideo(a)
        precondition(camera.phase == .unsafe && !input.working && backend.transport.opens.count == 3)
        input.shutdown {}
        print("PASS wake skips a same-name replacement, built-in audio requires a choice and failed release blocks reopening.")
    }

    private static func lifecycle() {
        let backend = CameraFixture(), screen = Screen(inputs:.preview(CameraPreview(backend:backend)))
        let camera = screen.camera!, input = CaptureCoordinator(screen:screen)
        input.start()
        camera.selectVideo(a)
        let first = backend.latest
        backend.ready()
        first.output.withCamera { $0.interrupted(true) }
        precondition(camera.phase == .interrupted && camera.announcement?.contains("interrupted") == true)
        first.output.withCamera { $0.interrupted(false) }
        precondition(camera.phase == .waiting)
        camera.selectVideo(b)
        precondition(camera.audio == nil && first.stops == 1 && backend.transport.opens.count == 1)
        first.finish()
        let second = backend.latest
        backend.ready()
        camera.selectVideo(a)
        second.finish()
        backend.ready()
        for old in [first,second] {
            old.output.withCamera { $0.interrupted(true) }
            old.output.fail(.disconnected)
        }
        precondition(camera.phase == .waiting && !screen.awaitingTransport && input.working)
        let third = backend.latest
        backend.sources = [b]
        backend.changed?()
        precondition(camera.phase == .missing && camera.video == a && camera.audio == mic && third.stops == 1)
        backend.sources = CameraFixture.devices
        backend.changed?()
        precondition(backend.transport.opens.count == 3 && third.stops == 1)
        third.finish()
        precondition(backend.latest.output.request.video == a.id && backend.latest.output.id != first.output.id)
        backend.latest.resolve(.unavailable)
        precondition(camera.phase == .failed && !input.working)
        camera.refresh(retry:true)
        backend.ready()
        var live = CameraReading()
        live.levels = [-6,-18]
        live.videoArrival = ProcessInfo.processInfo.systemUptime
        live.audioArrival = live.videoArrival
        backend.latest.output.withCamera {
            $0.receive(CameraDelivery(reading:live,video:true,image:ConnectionTests.card,audio:true))
        }
        precondition(camera.frames.image != nil && camera.sound == .live)
        backend.latest.output.fail(.runtimeError)
        CaptureBackendTests.wait { backend.latest.stops == 1 }
        precondition(camera.frames.image == nil && camera.reading.levels == nil && input.working)
        backend.latest.finish()
        precondition(camera.phase == .failed && camera.video == a)
        camera.selectVideo(b)
        let opening = backend.latest
        var done = false
        input.shutdown { done = true }
        opening.resolve()
        precondition(opening.stops == 1 && !done && input.working)
        opening.finish()
        precondition(done && !input.working && camera.frames.image == nil)
        print("PASS delayed A to B to A callbacks, interruption, hot-plug during stop, startup and runtime errors and Quit during open.")
    }

    private static func previewOnly(_ shelf: PreviewShelf) throws {
        let backend = CameraFixture()
        backend.rehearsing = true
        let camera = CameraPreview(backend:backend), screen = Screen(inputs:.preview(camera))
        let input = CaptureCoordinator(screen:screen)
        input.start()
        backend.simulate(7,on:camera)
        precondition(camera.phase == .live && camera.frames.image != nil && camera.sound == .live)
        let model = shelf.library(for:screen)
        precondition(model.movies == shelf.media && screen.destination == shelf.media)
        precondition(!screen.allowsMovies && screen.movieBlocker != nil)
        precondition(!screen.recordMovie(in:shelf.media,generation:screen.sessionID,format:.init()))
        precondition(screen.movieWriter == nil && screen.movie == nil)
        InterfaceLab.populate(model,root:shelf.media)
        // Even a stale PAL reading, a selected tape and plenty of space
        // cannot turn the preview into a recorder.
        screen.capacity = 25_000_000_000
        screen.snapshot = ConnectionTests.sample(false,locked:true)
        screen.picture = ConnectionTests.card
        precondition(!screen.canStreamLive && !screen.canOfferTV && !screen.canTakeStill && screen.freezeStill() == nil)
        precondition(!screen.canResume && !screen.canStart && !screen.canPlan && !screen.canQuickRecord && !model.canPlanRecording)
        screen.recordingSetup()
        screen.quickRecord()
        screen.startCapture(immediate:true)
        screen.startCapture()
        screen.chooseInput(.separate)
        precondition(!input.select(.elgato(.separate)) && screen.connector == .composite)
        model.live = { preconditionFailure("Archive requested a PAL handoff.") }
        model.capture(again:false)
        model.capture(again:true)
        model.restore(model.index.tapes[0].takes[0])
        precondition(!screen.archiveWindow && screen.activeWriter == nil && screen.capture == nil)
        let studio = StudioState(library:model)
        let window = StudioWindow(contentRect:NSRect(x:0,y:0,width:938,height:680),styleMask:[.titled],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.studio = studio
        let host = NSHostingView(rootView:TapeStudio(state:studio).tapeAppearance())
        window.contentView = host
        for page in [StudioPage.live,.archive,.live] {
            precondition(studio.select(page))
            host.layoutSubtreeIfNeeded()
            window.layoutIfNeeded()
            for flags: NSEvent.ModifierFlags in [.command,[.command,.shift]] {
                let key = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:0,
                    windowNumber:window.windowNumber,context:nil,characters:"r",charactersIgnoringModifiers:"r",
                    isARepeat:false,keyCode:15)!
                _ = window.performKeyEquivalent(with:key)
                precondition(!screen.archiveWindow && screen.activeWriter == nil && screen.capture == nil)
            }
        }
        let count = backend.transport.opens.count
        for phase: CaptureProgress.Phase in [.preparing,.armed,.writing,.paused,.interrupted,.finishing] {
            screen.capture = CaptureProgress(phase:phase)
            screen.originalProfile = screen.profile
            camera.selectVideo(b)
            screen.resumeCapture(confirmed:true)
            screen.resumeCapture(automatic:true)
            precondition(!screen.canResume && camera.video == a && screen.activeWriter == nil)
        }
        screen.capture = nil
        screen.backgroundWork = "Recovery"
        camera.selectVideo(b)
        screen.backgroundWork = nil
        screen.libraryExport = true
        camera.selectAudio(nil)
        screen.libraryExport = false
        precondition(backend.transport.opens.count == count && camera.audio == mic)
        let dormant = CaptureWriter(destination:shelf.media,profile:screen.profile) { _ in }
        screen.writerLock.withLock { screen.writer = dormant }
        var gated = false
        screen.withInput(screen.sessionID) { gated = $0 == nil }
        screen.resumeWriter(profile:screen.profile,automatic:false)
        backend.latest.output.report(.elgatoPAL)
        let picture = Endurance.image(0)
        picture.withUnsafeBytes { bytes in
            backend.latest.output.archive(video:true,time:1,bytes:bytes.baseAddress!,length:bytes.count,intact:true)
        }
        screen.writerLock.withLock { screen.writer = nil }
        let files = try FileManager.default.contentsOfDirectory(atPath:shelf.media.path)
        precondition(gated && !dormant.recording && files.isEmpty)
        camera.selectVideo(b)
        precondition(camera.frames.image == nil && camera.reading.levels == nil && camera.audio == nil)
        input.shutdown {}
        print("PASS isolated shelf, Archive handoffs, Record and Plan shortcuts, setup, Resume, writer admission, live TV and stills all gated.")
    }

    static func video(_ tick: Int64, type: OSType = kCVPixelFormatType_32BGRA, tagged: Bool = false) throws -> CMSampleBuffer {
        var image: CVPixelBuffer?
        let width = 64, height = 48
        guard CVPixelBufferCreate(nil,width,height,type,nil,&image) == kCVReturnSuccess, let image,
              CVPixelBufferLockBaseAddress(image,[]) == kCVReturnSuccess else { throw ArchiveError("Missing video fixture.") }
        if CVPixelBufferIsPlanar(image) {
            for plane in 0..<CVPixelBufferGetPlaneCount(image) {
                memset(CVPixelBufferGetBaseAddressOfPlane(image,plane)!,128,
                       CVPixelBufferGetBytesPerRowOfPlane(image,plane)*CVPixelBufferGetHeightOfPlane(image,plane))
            }
        } else {
            for y in 0..<height {
                let line = CVPixelBufferGetBaseAddress(image)!+y*CVPixelBufferGetBytesPerRow(image)
                if type == kCVPixelFormatType_32BGRA {
                    for i in 0..<width {
                        line.storeBytes(of:y%2 == 0 ? UInt32(0xffff0000) : UInt32(0xff0000ff),toByteOffset:i*4,as:UInt32.self)
                    }
                } else { memset(line,128,CVPixelBufferGetBytesPerRow(image)) }
            }
        }
        CVPixelBufferUnlockBaseAddress(image,[])
        if tagged {
            CVBufferSetAttachment(image,kCVImageBufferFieldCountKey,2 as CFNumber,.shouldPropagate)
            CVBufferSetAttachment(image,kCVImageBufferFieldDetailKey,kCVImageBufferFieldDetailTemporalBottomFirst,.shouldPropagate)
            CVBufferSetAttachment(image,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_ITU_R_709_2,.shouldPropagate)
            CVBufferSetAttachment(image,kCVImageBufferPixelAspectRatioKey,
                [kCVImageBufferPixelAspectRatioHorizontalSpacingKey:8,kCVImageBufferPixelAspectRatioVerticalSpacingKey:9] as CFDictionary,.shouldPropagate)
        }
        let format = try CMVideoFormatDescription(imageBuffer:image)
        let timing = CMSampleTimingInfo(duration:CMTime(value:1001,timescale:30000),
            presentationTimeStamp:CMTime(value:tick*1001,timescale:30000),decodeTimeStamp:.invalid)
        return try CMSampleBuffer(imageBuffer:image,formatDescription:format,sampleTiming:timing)
    }

    static func audio(planar: Bool, tick: Int64 = 0) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat:planar ? .pcmFormatFloat32 : .pcmFormatInt16,
                                   sampleRate:44_100,channels:2,interleaved:!planar)!
        let pcm = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:441)!
        pcm.frameLength = 441
        for n in 0..<441 {
            if planar {
                pcm.floatChannelData![0][n] = 0.5
                pcm.floatChannelData![1][n] = 0.125
            } else {
                pcm.int16ChannelData![0][2*n] = 16_384
                pcm.int16ChannelData![0][2*n+1] = 4096
            }
        }
        let time = CMSampleTimingInfo(duration:CMTime(value:1,timescale:44_100),
            presentationTimeStamp:CMTime(value:tick*441,timescale:44_100),decodeTimeStamp:.invalid)
        let sample = try CMSampleBuffer(dataBuffer:nil,formatDescription:format.formatDescription,
                                        numSamples:441,sampleTimings:[time],sampleSizes:[])
        try sample.setDataBuffer(fromAudioBufferList:pcm.audioBufferList)
        return sample
    }

    static func jpeg(_ tick: Int64 = 0) throws -> CMSampleBuffer {
        let card = ConnectionTests.card
        let bitmap = NSBitmapImageRep(cgImage:card)
        guard let data = bitmap.representation(using:.jpeg,properties:[:]) else { throw ArchiveError("Missing compressed fixture.") }
        let block = try CMBlockBuffer(length:data.count)
        let status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with:$0.baseAddress!,blockBuffer:block,offsetIntoDestination:0,dataLength:$0.count)
        }
        guard status == noErr else { throw ArchiveError("Couldn’t load the compressed fixture.") }
        let format = try CMVideoFormatDescription(videoCodecType:.jpeg,width:card.width,height:card.height)
        let timing = CMSampleTimingInfo(duration:CMTime(value:1,timescale:25),
            presentationTimeStamp:CMTime(value:tick,timescale:25),decodeTimeStamp:.invalid)
        return try CMSampleBuffer(dataBuffer:block,formatDescription:format,numSamples:1,sampleTimings:[timing],sampleSizes:[data.count])
    }

    private static func samples() throws {
        let duration = CMTime(value:1001,timescale:30000)
        let ranges = [(duration,duration)]
        precondition(CameraConfiguration.validate(.init(1001,30000),ranges:ranges) == duration)
        precondition(CameraConfiguration.validate(.init(1,30),ranges:ranges) == nil)
        precondition(CameraConfiguration.validate(.init(-1,25),ranges:ranges) == nil)
        let backend = CameraFixture()
        backend.rehearsing = true
        let camera = CameraPreview(backend:backend)
        let screen = Screen(inputs:.preview(camera)), input = CaptureCoordinator(screen:screen)
        input.start()
        camera.selectVideo(a)
        let samples = CameraSamples(backend.latest.output)
        let first = try video(0), second = try video(1), third = try video(4,tagged:true)
        let audio = try audio(planar:false), planar = try self.audio(planar:true)
        let queue = samples.queue
        queue.sync {
            samples.consume(first)
            samples.consume(second)
            samples.dropped(kCMSampleBufferDroppedFrameReason_FrameWasLate as String)
            samples.dropped(kCMSampleBufferDroppedFrameReason_OutOfBuffers as String)
            samples.consume(third)
            samples.consume(audio)
        }
        let limit = Date().addingTimeInterval(3)
        while camera.reading.video.samples == 0 && Date() < limit { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
        let r = camera.reading
        guard let frame = camera.frames.image, frame.width == 64, frame.height == 48 else {
            throw ArchiveError("Core Image couldn’t draw the BGRA fixture. Run this check in a logged-in Mac session.")
        }
        guard let v = r.format.video,
              v.fields == .bottomFirst, v.colour != nil, v.sampleAspect == .init(8,9), v.cadence == .init(30000,1001),
              r.video.samples == 3, r.video.pts == CMTime(value:4004,timescale:30000), r.video.gaps == 1,
              r.lateDrops == 1, r.otherDrops == 1, r.queueDrops == 2, r.layout.contains("bytes/row"),
              r.format.clock == .sessionPresentation else { throw ArchiveError("Missing video format, timing or drop information.") }
        guard let ctx = CGContext(data:nil,width:64,height:48,bitsPerComponent:8,bytesPerRow:256,
              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = ctx.data?.assumingMemoryBound(to:UInt8.self) else { throw ArchiveError("Missing test raster.") }
        ctx.draw(frame,in:CGRect(x:0,y:0,width:64,height:48))
        for row in 0..<47 {
            let p = pixels.advanced(by:row*256)
            guard abs(Int(p[0])-Int(p[256])) > 180, abs(Int(p[2])-Int(p[258])) > 180 else {
                throw ArchiveError("The preview lost one of the alternating field markers.")
            }
        }
        guard let audioFormat = r.format.audio, audioFormat.rate == 44_100, audioFormat.channels == 2,
              let levels = r.levels, let separate = CameraAudio.levels(planar), separate == levels,
              abs(levels[0]+6.0206) < 0.001, abs(levels[1]+18.0618) < 0.001 else { throw ArchiveError("Unexpected stereo levels.") }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        guard camera.copyReport(to:board), let report = board.string(forType:.string),
              report == camera.report, report.contains("30000/1001 fps"), report.contains("44100"),
              report.contains("PTS gaps 1"), report.contains("1 late"), report.contains("2 preview queue"),
              !report.contains(a.name), !report.contains(mic.name), !report.contains("4004/30000"),
              !report.contains("dBFS"), !report.contains("6.020") else {
            throw ArchiveError("Missing or identifying input report data.")
        }
        let nv12 = try video(5,type:kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        queue.sync { samples.consume(nv12) }
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        guard camera.reading.layout.contains("2 planes"), camera.phase == .live,
              camera.reading.format.video?.fields == .unknown, camera.reading.format.video?.colour == nil else {
            throw ArchiveError("Untyped fields or colour were inferred from a previous format.")
        }
        let unsupported = try video(6,type:kCVPixelFormatType_OneComponent8)
        queue.sync { samples.consume(unsupported) }
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        guard camera.phase == .unsupported, camera.frames.image == nil,
              camera.detail.contains("L008") else { throw ArchiveError("An unsupported sample reused the previous picture.") }
        let compressed = try jpeg()
        queue.sync { samples.consume(compressed) }
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        guard camera.phase == .live, camera.frames.image?.width == ConnectionTests.card.width,
              camera.reading.format.video?.pixelFormat == "jpeg", camera.reading.conversion.hasPrefix("JPEG") else {
            throw ArchiveError("Missing native JPEG sample or preview.")
        }
        camera.checkAge(now:ProcessInfo.processInfo.systemUptime+2)
        precondition(camera.phase == .waiting && camera.sound == .waiting)
        // A main-queue delivery from before the interruption must neither
        // revive that image nor steal the first fresh picture after it.
        queue.sync {
            samples.consume(unsupported)
            samples.interrupt(true)
            samples.interrupt(false)
            samples.consume(second)
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        guard camera.phase == .live && camera.frames.image?.width == 64 else {
            throw ArchiveError("Lost the first frame after a session interruption.")
        }
        queue.sync { samples.consume(first); samples.consume(audio) }
        camera.selectVideo(b)
        RunLoop.main.run(until:Date().addingTimeInterval(0.03))
        precondition(camera.frames.image == nil && camera.reading.levels == nil && camera.phase == .waiting && camera.sound == .none)
        queue.sync { samples.finish() }
        input.shutdown {}
        print("PASS real sample buffers, 30000/1001 fps, both field markers, NV12 planes, missing metadata, unsupported picture, JPEG and fresh meters.")
        print("PASS 44,100 Hz stereo, interleaved S16 and planar float at −6.02 and −18.06 dBFS. One late frame, one other drop, two queue drops and one PTS gap.")
    }

    private static func render(_ shelf: PreviewShelf) throws {
        // Same card and meter readings as the camera, with no take in progress.
        let pal = Screen()
        ConnectionTests.showVideo(pal)
        let sample = ConnectionTests.sample(false,second:2,locked:true)
        pal.accept(MonitorSnapshot(elapsed:3,interval:1,picture:sample.picture,incomplete:0,
            longestGapMS:40,samples:48000,audio:.both,leftRMS:-15,rightRMS:-36,rails:0,
            videoErrors:0,audioErrors:0,shortRuns:0,longRuns:0,check:sample.check))
        try InterfaceTests.render(MonitorView(screen:pal),as:"camera-pal",width:880,height:670)
        try InterfaceTests.render(MonitorView(screen:pal),as:"camera-pal-small",width:540,height:460,enhanced:true)

        let backend = CameraFixture()
        backend.rehearsing = true
        let camera = CameraPreview(backend:backend), screen = Screen(inputs:.preview(camera))
        let model = shelf.library(for:screen)
        let input = CaptureCoordinator(screen:screen), studio = StudioState(library:model)
        input.start()
        func proof(_ name: String,_ width: CGFloat,_ height: CGFloat,_ large: Bool = false) throws {
            try InterfaceTests.render(MonitorView(screen:screen),as:"camera-"+name,width:width,height:height,enhanced:large)
        }
        try proof("choose",890,702)
        try proof("choose-large",706,522,true)
        backend.simulate(4,on:camera)
        try proof("denied",540,460,true)
        backend.simulate(6,on:camera)
        try proof("wait",890,702)
        try proof("wait-small",540,460,true)
        backend.simulate(7,on:camera)
        try proof("live",880,670)
        try proof("live-small",540,460,true)
        try InterfaceTests.render(CameraDetails(camera:camera),as:"camera-details",width:514,height:550,enhanced:true)
        try InterfaceTests.render(TapeStudio(state:studio),as:"camera-studio",width:1140,height:805)
        try InterfaceTests.render(TapeStudio(state:studio),as:"camera-top",width:706,height:580,enhanced:true)
        backend.accessAudio = .denied
        backend.simulate(7,on:camera)
        try proof("muted",540,460,true)
        backend.accessAudio = .allowed
        backend.simulate(8,on:camera)
        try proof("unsupported",540,460,true)
        backend.simulate(5,on:camera)
        try proof("missing",540,460,true)
        precondition(camera.report.contains("Last stream before disconnect") && camera.report.contains("hvc1"))
        input.shutdown {}
        print("PASS camera chooser, denial, missing source, no frames, live, unsupported, audio denial and details at matched sizes.")
    }
}
