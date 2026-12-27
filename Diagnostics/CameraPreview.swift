// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Combine

// The normal executable and the development bundle share all code. The
// bundle ID alone would still give ShelfModel the user's personal catalog.
struct PreviewShelf {
    static let identifier = "local.vhscapture.capture-preview"
    let root: URL
    var media: URL { root.appendingPathComponent("Movies",isDirectory:true) }
    var store: CatalogStore { CatalogStore(directory:root.appendingPathComponent("Shelf",isDirectory:true)) }

    static func forLaunch(_ info: [String:Any]) throws -> Self? {
        let prototype = info["CFBundleIdentifier"] as? String == identifier
        let enabled = info["TapeShelfCapturePrototype"] as? Bool == true
        guard enabled || prototype else { return nil }
        guard prototype && enabled, info["CFBundleDocumentTypes"] == nil,
              info["UTExportedTypeDeclarations"] == nil, info["TapeShelfUpdatePublicKey"] == nil,
              let video = info["NSCameraUsageDescription"] as? String, !video.isEmpty,
              let audio = info["NSMicrophoneUsageDescription"] as? String, !audio.isEmpty else {
            throw ArchiveError("Build Tape Shelf Preview again to restore its capture settings.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TapeShelf-Preview-"+UUID().uuidString,isDirectory:true)
        let shelf = Self(root:folder)
        try LocalStore.directory(shelf.root)
        try LocalStore.directory(shelf.store.directory)
        try LocalStore.directory(shelf.media)
        return shelf
    }

    @MainActor func library(for screen: Screen) -> ShelfModel {
        screen.destination = media
        return ShelfModel(screen:screen,store:store,movies:media)
    }
}

enum CameraAccess { case unknown, allowed, denied, restricted }
enum CameraMedia { case video, audio }

// Reading permission and discovering devices must never prompt. Only a
// picker action can call authorize. Interface Lab substitutes all four calls.
@MainActor protocol CameraBackend: CaptureBackend {
    func watch(_ changed: (() -> Void)?)
    func access(_ media: CameraMedia) -> CameraAccess
    func authorize(_ media: CameraMedia, completion: @escaping () -> Void)
    func showSettings(_ media: CameraMedia)
}

@MainActor final class CameraPreview: ObservableObject {
    enum Phase { case choose, permission, denied, missing, starting, waiting, live, unsupported, interrupted, failed, unsafe }
    enum Sound { case none, permission, denied, missing, waiting, live, unsupported, failed }

    let backend: any CameraBackend
    let frames = PreviewFrames()
    private weak var input: CaptureCoordinator?
    @Published private(set) var sources = [CaptureSource]()
    @Published private(set) var video: CaptureSource?
    @Published private(set) var audio: CaptureSource?
    @Published private(set) var cameraAccess = CameraAccess.unknown
    @Published private(set) var micAccess = CameraAccess.unknown
    @Published private(set) var phase = Phase.choose
    @Published private(set) var sound = Sound.none
    @Published private(set) var active: CameraConfiguration?
    @Published private(set) var reading = CameraReading()
    private(set) var lastMeasurements: [String]?
    private var scan = 0
    private var choice = 0
    private var asleep = false
    private var lastVideo: Double?
    private var lastAudio: Double?
    private var lastUpdate = 0.0

    init(backend: any CameraBackend) { self.backend = backend }

    var movieResult: CameraMovieStatus? { input?.movie }
    var previewOnly: Bool { input?.previewBundle != false }
    var appName: String { previewOnly ? "Tape Shelf Preview" : "Tape Shelf" }
    func displayName(_ source: CaptureSource, media: CameraMedia, includeKind: Bool = true) -> String {
        let devices = media == .video ? videos : microphones
        let same = devices.filter { $0.name == source.name && $0.builtIn == source.builtIn }
        var label = source.name
        if same.count > 1, let index = same.firstIndex(where:{ $0.id == source.id }) {
            label += " (\(index+1))"
        }
        if includeKind && source.builtIn { label += " (built-in)" }
        return label
    }

    var videos: [CaptureSource] { sources.filter { $0.capabilities.contains(.video) } }
    var microphones: [CaptureSource] { sources.filter { $0.capabilities.contains(.audio) } }
    private var videoPresent: Bool { videos.contains { $0.id == video?.id } }
    private var audioPresent: Bool { microphones.contains { $0.id == audio?.id } }
    var request: CaptureRequest? {
        guard !asleep, let video, videoPresent, cameraAccess == .allowed else { return nil }
        let sound: CaptureRequest.Audio
        if let audio, audioPresent, micAccess == .allowed { sound = .endpoint(audio.id) }
        else { sound = .none }
        return CaptureRequest(video:video.id,connector:nil,audio:sound)
    }

    func start(_ input: CaptureCoordinator) {
        self.input = input
        backend.watch { [weak self] in self?.refresh() }
        refresh(retry:true)
    }

    func stop() {
        scan += 1
        choice += 1
        input = nil
        backend.watch(nil)
        reset()
    }

    func sleep() {
        input?.cameraOutput?.stopMovie(.interrupted)
        asleep = true
        scan += 1
        input?.updateCamera(retry:true)
    }

    func refresh(retry: Bool = false) {
        guard input != nil, phase != .unsafe else { return }
        if retry { asleep = false }
        guard !asleep else { return }
        scan += 1
        let ticket = scan
        backend.discover { [weak self] devices in
            guard let self, self.scan == ticket, let input = self.input else { return }
            let old = self.request
            self.sources = devices.filter { $0.id.backend == .avFoundation }
            self.cameraAccess = self.backend.access(.video)
            self.micAccess = self.backend.access(.audio)
            // Keep the names of absent endpoints. Never substitute the next
            // item in the list, even if it has exactly the same display name.
            if let found = self.videos.first(where:{ $0.id == self.video?.id }) { self.video = found }
            if let found = self.microphones.first(where:{ $0.id == self.audio?.id }) { self.audio = found }
            let restart = retry && (!input.working || self.phase == .failed || self.phase == .interrupted ||
                                    self.phase == .waiting || self.sound == .failed)
            if old == self.request && !restart {
                if self.request == nil { self.reset() }
                else if self.request?.audio == CaptureRequest.Audio.none { self.sound = self.audioState }
            }
            input.updateCamera(retry:restart)
        }
    }

    func selectVideo(_ source: CaptureSource?) {
        let linked = source?.associatedAudio.flatMap { id in microphones.first { $0.id == id && !$0.builtIn } }
        input?.chooseCamera(video:source,audio:linked)
    }

    func selectAudio(_ source: CaptureSource?) {
        input?.chooseCamera(video:video,audio:source)
    }

    func canChoose(video: CaptureSource?, audio: CaptureSource?) -> Bool {
        (video == nil || videos.contains(where:{ $0.id == video?.id }) || video == self.video) &&
            (audio == nil || video != nil && microphones.contains(where:{ $0.id == audio?.id }))
    }

    func clearChoice() {
        choice += 1
        video = nil
        audio = nil
        lastMeasurements = nil
        reset()
    }

    func choose(video: CaptureSource?, audio: CaptureSource?) {
        guard let input, canChoose(video:video,audio:audio) else { return }
        choice += 1
        lastMeasurements = nil
        reading = CameraReading()
        self.video = video
        self.audio = audio
        input.updateCamera(retry:true)
        if video != nil { askIfNeeded(choice) }
    }

    private func askIfNeeded(_ ticket: Int) {
        guard choice == ticket, input != nil else { return }
        if backend.access(.video) == .unknown {
            authorize(.video)
        } else if backend.access(.video) == .allowed, audio != nil, backend.access(.audio) == .unknown {
            authorize(.audio)
        }
    }

    func authorize(_ media: CameraMedia) {
        guard input != nil, backend.access(media) == .unknown else { return }
        let ticket = choice
        backend.authorize(media) { [weak self] in
            guard let self, self.input != nil else { return }
            self.refresh()
            if media == .video && self.backend.access(.video) == .allowed { self.askIfNeeded(ticket) }
        }
    }

    private var audioState: Sound {
        guard audio != nil else { return .none }
        if micAccess == .denied || micAccess == .restricted { return .denied }
        if micAccess == .unknown { return .permission }
        return audioPresent ? .waiting : .missing
    }

    func reset() {
        if video != nil, reading.format.video != nil || reading.format.audio != nil {
            lastMeasurements = Self.measurements(reading,active)
        }
        frames.image = nil
        reading = CameraReading()
        active = nil
        lastVideo = nil
        lastAudio = nil
        lastUpdate = 0
        sound = audioState
        if asleep { phase = .interrupted }
        else if cameraAccess == .denied || cameraAccess == .restricted { phase = .denied }
        else if video == nil { phase = .choose }
        else if cameraAccess == .unknown { phase = .permission }
        else if !videoPresent { phase = .missing }
        else { phase = .starting }
    }

    func configured(_ info: CameraConfiguration) {
        active = info
        if info.audioUnavailable { sound = .failed }
        if phase == .starting { phase = .waiting }
    }

    func interrupted(_ value: Bool) {
        frames.image = nil
        lastVideo = nil
        lastAudio = nil
        sound = active?.audioUnavailable == true ? .failed : audioState
        phase = value ? .interrupted : .waiting
    }

    func failed(_ reason: CaptureEnd) {
        reset()
        if reason == .unsafe { phase = .unsafe; return }
        phase = reason == .disconnected ? .missing : .failed
    }

    // Only the picture surface runs at camera speed. Slow readings and
    // accessible state changes belong to the controls.
    func receive(_ sample: CameraDelivery, now: Double = ProcessInfo.processInfo.systemUptime) {
        guard phase != .interrupted else { return }
        let fresh = sample.reading
        var changed = fresh.format != reading.format
        if sample.video {
            lastVideo = fresh.videoArrival
            let next: Phase = sample.image == nil ? .unsupported : .live
            if phase != next { phase = next; changed = true }
            frames.image = sample.image
        }
        if sample.audio {
            lastAudio = fresh.audioArrival
            let next: Sound = fresh.levels == nil ? .unsupported : .live
            if sound != next { sound = next; changed = true }
        }
        if changed || now-lastUpdate >= 0.1 {
            lastUpdate = now
            reading = fresh
        }
        checkAge(now:now)
    }

    func checkAge(now: Double = ProcessInfo.processInfo.systemUptime) {
        if let lastVideo, now-lastVideo > 1.5 {
            input?.cameraOutput?.stopMovie(.stopped)
            self.lastVideo = nil
            frames.image = nil
            phase = .waiting
        }
        if let lastAudio, now-lastAudio > 1 {
            input?.cameraOutput?.stopMovie(.stopped)
            self.lastAudio = nil
            sound = .waiting
        }
    }
}
