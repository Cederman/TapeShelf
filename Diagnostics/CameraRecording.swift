// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation

extension CaptureOutput {
    // The delegate reports native data before the preview renderer touches
    // it. Keep the two descriptions scoped to this particular open attempt.
    func delivered(_ sample: CMSampleBuffer, video: Bool, format: CMFormatDescription) {
        guard request.video.backend == .avFoundation, video || request.audio != .none else { return }
        screen.withInput(id) { _ in
            if video { movieFormat.video = format }
            else { movieFormat.audio = format }
            screen.movieWriter?.admit(sample,video:video)
        }
    }

    func stopMovie(_ reason: CameraMovieStatus.Issue) {
        screen.withInput(id) { _ in screen.movieWriter?.stop(reason) }
    }
}

@MainActor extension Screen {
    var movieBlocker: String? {
        guard allowsMovies, let camera else { return "This input is for preview only." }
        guard canChooseSource, !stills.busy else { return "Finish the current task first." }
        guard camera.video != nil else { return "Choose a video source." }
        if camera.phase == .unsupported { return "Check the format in Details." }
        guard camera.phase == .live, camera.reading.video.pts.isNumeric, input?.cameraOutput != nil else {
            return "Wait for a live picture with timestamps."
        }
        if camera.audio != nil {
            guard camera.sound == .live, camera.reading.audio.pts.isNumeric else {
                return "Check Audio or choose “No audio selected”."
            }
            guard camera.active?.hasClock == true else { return "The selected inputs have no shared session clock." }
        }
        return nil
    }

    func recordMovie() {
        guard movieBlocker == nil, let output = input?.cameraOutput,
              let format = withInput(output.id,{ _ in output.movieFormat }) else { return }
        let generation = sessionID
        guard let folder = chooseFolder("Save a QuickTime test movie outside Archive. Uncompressed video can fill a disk quickly. Keep \(storageReserveGB) GB free.",
                                        prompt:"Record",initial:destination,create:true) else { return }
        if !recordMovie(in:folder,generation:generation,format:format), allowsMovies, movie == nil {
            movie = CameraMovieStatus(phase:.failed,issue:.changed)
        }
    }

    @discardableResult
    func recordMovie(in folder: URL, generation: UInt64, format: CameraMovie.Format) -> Bool {
        guard movie == nil, movieBlocker == nil, let output = input?.cameraOutput, output.id == generation else { return false }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier:"en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let suffix = UUID().uuidString.prefix(6)
        let file = folder.appendingPathComponent("Tape Shelf \(stamp.string(from:Date())) \(suffix).mov")
        let reserve = spaceToKeep
        let wantsAudio = output.request.audio != .none
        let started = withInput(generation) { _ -> Bool in
            guard movieWriter == nil, writer == nil, format.video != nil, format == output.movieFormat,
                  (format.audio != nil) == wantsAudio else { return false }
            let current = CameraMovie(format:format,file:file,reserve:reserve) { [weak self] value in
                DispatchQueue.main.async { [weak self] in self?.movieUpdated(value) }
            }
            movieWriter = current
            current.begin()
            return true
        }
        guard started == true else { return false }
        movie = CameraMovieStatus()
        beforeRecording?()
        activity = ProcessInfo.processInfo.beginActivity(options:Self.recordingActivity,reason:"Saving a QuickTime movie")
        return true
    }

    func finishMovie() {
        guard savingMovie else { return }
        writerLock.withLock { movieWriter?.stop() }
        movie?.phase = .finishing
    }

    private func movieUpdated(_ value: CameraMovieStatus) {
        if movie?.phase == .finishing && value.phase == .recording { return }
        if !value.busy {
            writerLock.withLock { movieWriter = nil }
            confirmMovieStop = false
            if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        }
        movie = value
    }
}
