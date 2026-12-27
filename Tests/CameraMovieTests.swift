// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import SwiftUI

@MainActor extension CameraTests {
    private enum End: CaseIterable {
        case stop, silent, jpeg, unplug, interrupted, changed, backwards, missingSound
        var issue: CameraMovieStatus.Issue? {
            switch self {
            case .stop,.silent,.jpeg: nil
            case .unplug: .disconnected
            case .interrupted: .interrupted
            case .changed: .changed
            case .backwards: .timestamp
            case .missingSound: .stopped
            }
        }
        var pixel: OSType {
            switch self {
            case .stop,.missingSound,.jpeg: kCVPixelFormatType_32BGRA
            case .silent: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            case .unplug: kCVPixelFormatType_422YpCbCr8
            case .interrupted: kCVPixelFormatType_422YpCbCr8_yuvs
            case .changed,.backwards: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            }
        }
        var count: Int { self == .stop ? 105 : 12 }
        var planar: Bool { self == .stop || self == .changed }
        var audioOffset: Int64 { self == .stop ? 2 : self == .unplug ? -2 : 0 }
    }

    static func movies(_ shelf: PreviewShelf) throws {
        let folder = shelf.root.appendingPathComponent("Synthetic input")
        try LocalStore.directory(folder)
        for end in End.allCases { try movie(end,folder,shelf) }
        let files = try FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)
        precondition(files.count == End.allCases.count && files.allSatisfy { $0.pathExtension == "mov" })
        let dest = folder.appendingPathComponent("Low space.mov")
        var failure: CameraMovieStatus?
        let writer = CameraMovie(format:.init(video:try video(0).formatDescription),file:dest,reserve:.max) { value in
            DispatchQueue.main.async { failure = value }
        }
        writer.begin()
        CaptureBackendTests.wait { failure?.busy == false }
        precondition(failure?.issue == .noSpace && !FileManager.default.fileExists(atPath:dest.path))
        print("PASS native QuickTime readback, BGRA, both packed 422 layouts, both NV12 ranges, JPEG, PTS gap and video only.")
        print("PASS planar float and interleaved S16 at 44100 Hz, ±20 ms offsets, field markers, interrupted files, lost audio, full disk, Quit and route guards.")
        try movieViews()
    }

    // Only the input devices are fake. Go through the sample delegates,
    // the same admission lock as the picker, and a real QuickTime file.
    private static func movie(_ end: End, _ folder: URL, _ shelf: PreviewShelf) throws {
        let backend = CameraFixture(), usb = CaptureFixture()
        backend.rehearsing = true
        let camera = CameraPreview(backend:backend), screen = Screen(inputs:.all(camera))
        let input = CaptureCoordinator(screen:screen,backend:usb)
        let model = shelf.library(for:screen)
        input.start()
        defer { input.shutdown {} }
        usb.latest.resolve(.unavailable)
        camera.selectVideo(CameraFixture.video)
        let stale = backend.latest.output
        if end == .silent { camera.selectAudio(nil) }
        let output = backend.latest.output
        let samples = CameraSamples(output)
        var heard = false
        model.live = { heard = true }
        func feed(_ buffer: CMSampleBuffer) {
            samples.queue.sync { samples.consume(buffer) }
        }
        func picture(_ tick: Int64) throws -> CMSampleBuffer {
            // Both tracks start around 1001 seconds on the same clock.
            if end == .jpeg { return try jpeg(25_025+tick) }
            return try video(30_000+tick,type:end.pixel,tagged:end == .stop)
        }
        func sound(_ tick: Int64) throws -> CMSampleBuffer {
            try audio(planar:end.planar,tick:100_100+tick+end.audioOffset)
        }
        precondition(screen.allowsMovies && screen.movieBlocker != nil && !screen.canPlan)
        try feed(picture(-1))
        try feed(sound(-1))
        CaptureBackendTests.wait { camera.phase == .live && (end == .silent || camera.sound == .live) }
        let format = output.movieFormat
        precondition(screen.movieBlocker == nil && (format.audio == nil) == (end == .silent))
        precondition(!screen.recordMovie(in:folder,generation:output.id &+ 1,format:format))
        precondition(!screen.recordMovie(in:folder,generation:output.id,format:.init()))
        precondition(screen.recordMovie(in:folder,generation:output.id,format:format))
        precondition(!screen.recordMovie(in:folder,generation:output.id,format:format))
        precondition(!screen.canChooseSource && model.transferring && screen.activeWriter == nil)
        camera.selectVideo(CameraFixture.other)
        camera.selectAudio(nil)
        input.chooseElgato()
        precondition(backend.latest.output === output && camera.video == CameraFixture.video && usb.opens.count == 1)
        precondition(StudioQuit().request(model,input:input) { preconditionFailure("Quit during a movie.") } == .terminateCancel)
        precondition(heard && screen.confirmMovieStop && !screen.mayQuit())
        screen.confirmMovieStop = false
        CaptureBackendTests.wait { screen.movie?.phase == .recording || !screen.savingMovie }
        if end == .silent {
            stale.stopMovie(.disconnected)
            let late = try picture(1)
            stale.delivered(late,video:true,format:late.formatDescription!)
        }
        for i in 0..<Int64(end.count) {
            // Leave a two-frame gap. The source clock must survive a movie fragment boundary.
            try feed(picture(i+(i >= 5 ? 2 : 0)))
            for n in 0..<3 { try feed(sound(i*3+Int64(n))) }
            RunLoop.main.run(until:Date().addingTimeInterval(0.01))
        }
        switch end {
        case .stop,.silent,.jpeg: screen.finishMovie(); screen.finishMovie()
        case .unplug:
            backend.sources = [CameraFixture.other]
            backend.changed?()
            try feed(picture(88))
        case .interrupted: samples.queue.sync { samples.interrupt(true) }
        case .changed: try feed(video(30_080))
        case .backwards: try feed(picture(1))
        case .missingSound: camera.checkAge(now:ProcessInfo.processInfo.systemUptime+1.2)
        }
        CaptureBackendTests.wait { !screen.savingMovie }
        guard let result = screen.movie, result.issue == end.issue,
              result.phase == (end.issue == nil ? .saved : .interrupted), let file = result.file,
              result.frames == end.count, result.audioSamples == (end == .silent ? 0 : end.count*3*441) else {
            throw ArchiveError("Unexpected \(end) movie result \(String(describing:screen.movie)).")
        }
        precondition(!model.transferring && screen.movieWriter == nil && screen.activity == nil)
        precondition(screen.capture == nil && screen.archive == nil && !screen.confirmMovieStop)
        precondition(camera.report.contains("QuickTime \(result.phase)") && !camera.report.contains(file.lastPathComponent))
        if end == .silent { precondition(result.audioOffsetMS == nil) }
        else {
            guard let offset = result.audioOffsetMS, abs(offset-Double(end.audioOffset)*10) < 0.001,
                  camera.report.contains("First audio PTS minus first video PTS") else {
                throw ArchiveError("Missing or incorrect stream offset in the test report.")
            }
        }
        var verified: Result<Void,Error>?
        Task { @MainActor in
            do { try await readMovie(file,end); verified = .success(()) }
            catch { verified = .failure(error) }
        }
        CaptureBackendTests.wait { verified != nil }
        try verified!.get()
        input.chooseElgato()
        precondition(usb.opens.count == 2 && screen.movie == nil && !screen.allowsMovies)
        usb.latest.resolve(.unavailable)
    }

    private static func readMovie(_ file: URL, _ end: End) async throws {
        let asset = AVURLAsset(url:file)
        let videos = try await asset.loadTracks(withMediaType:.video)
        let audio = try await asset.loadTracks(withMediaType:.audio)
        guard videos.count == 1, audio.count == (end == .silent ? 0 : 1),
              try await asset.load(.isPlayable) else { throw ArchiveError("Wrong saved tracks or unplayable movie.") }
        let videoStart = Double(max(0,-end.audioOffset))/100
        let edits = try await videos[0].load(.segments)
        guard let first = edits.first(where:{ !$0.isEmpty }), abs(first.timeMapping.target.start.seconds-videoStart) < 0.00001
        else { throw ArchiveError("The first picture moved relative to the sound.") }
        let reader = try AVAssetReader(asset:asset)
        let output = AVAssetReaderTrackOutput(track:videos[0],outputSettings:[kCVPixelBufferPixelFormatTypeKey as String:end.pixel])
        reader.add(output)
        guard reader.startReading() else { throw ArchiveError("Unreadable video track.") }
        var frames = 0
        while let sample = output.copyNextSampleBuffer(), let image = sample.imageBuffer {
            // The decoder can render the empty edit before the first actual picture.
            if sample.outputPresentationTimeStamp.seconds < videoStart { continue }
            let time = videoStart + Double(frames+(frames >= 5 ? 2 : 0)) * (end == .jpeg ? 1/25 : 1001/30000)
            let size = end == .jpeg ? (ConnectionTests.card.width,ConnectionTests.card.height) : (64,48)
            guard abs(sample.outputPresentationTimeStamp.seconds-time) < 0.00001,
                  CVPixelBufferGetWidth(image) == size.0, CVPixelBufferGetHeight(image) == size.1 else {
                throw ArchiveError("The recorder changed a frame time or scaled the picture.")
            }
            if end == .stop {
                CVPixelBufferLockBaseAddress(image,.readOnly)
                defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
                let base = CVPixelBufferGetBaseAddress(image)!
                precondition(base.load(as:UInt32.self) == 0xffff0000)
                precondition(base.load(fromByteOffset:CVPixelBufferGetBytesPerRow(image),as:UInt32.self) == 0xff0000ff)
            }
            frames += 1
        }
        guard frames == end.count, reader.status == .completed else { throw ArchiveError("Missing video frames for \(end).") }
        guard let track = audio.first else { return }
        let sound = try AVAssetReader(asset:asset)
        let samples = AVAssetReaderTrackOutput(track:track,outputSettings:nil)
        sound.add(samples)
        guard sound.startReading() else { throw ArchiveError("Unreadable audio track.") }
        var count = 0
        while let sample = samples.copyNextSampleBuffer() {
            if sample.numSamples == 0 { continue }
            let time = Double(max(0,end.audioOffset))/100 + Double(count)/44_100
            guard abs(sample.outputPresentationTimeStamp.seconds-time) < 0.00001,
                  let format = sample.formatDescription, CameraAudio.format(format)?.rate == 44_100,
                  let levels = CameraAudio.levels(sample), levels.count == 2,
                  abs(levels[0]+6.0206) < 0.001, abs(levels[1]+18.0618) < 0.001 else {
                throw ArchiveError("The movie changed the selected stereo input.")
            }
            count += sample.numSamples
        }
        guard count == end.count*3*441, sound.status == .completed else { throw ArchiveError("Missing sound for \(end).") }
    }

    private static func movieViews() throws {
        let backend = CameraFixture(), usb = CaptureFixture()
        backend.rehearsing = true
        let camera = CameraPreview(backend:backend), screen = Screen(inputs:.all(camera))
        let input = CaptureCoordinator(screen:screen,backend:usb)
        input.start()
        defer { input.shutdown {} }
        usb.latest.resolve(.unavailable)
        func proof(_ name: String, small: Bool = false) throws {
            try InterfaceTests.render(MonitorView(screen:screen),as:"movie-"+name,width:small ? 540 : 880,
                                      height:small ? 460 : 670,enhanced:small)
        }
        backend.simulate(7,on:camera)
        try proof("ready")
        try proof("ready-small",small:true)
        screen.movie = CameraMovieStatus(phase:.recording,frames:1141,seconds:45.64)
        try proof("rolling")
        try proof("rolling-small",small:true)
        screen.movie?.phase = .finishing
        try proof("check",small:true)
        screen.movie?.phase = .saved
        screen.movie?.file = FileManager.default.temporaryDirectory.appendingPathComponent("Test.mov")
        try proof("saved",small:true)
        screen.movie?.phase = .interrupted
        screen.movie?.issue = .unsupported
        try proof("problem",small:true)
        screen.movie = nil
        backend.accessAudio = .denied
        backend.simulate(7,on:camera)
        try proof("missing-audio",small:true)
        backend.simulate(7,on:camera,silent:true)
        try proof("silent",small:true)
    }
}
