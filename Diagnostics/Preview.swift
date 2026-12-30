// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit
import Accelerate

// Convert the top field on one worker. Advancing two UYVY rows at a
// time leaves both captured fields and their original bytes untouched.
private let viewfinderColor: vImage_YpCbCrToARGB? = {
    var range = vImage_YpCbCrPixelRange(Yp_bias:16,CbCr_bias:128,YpRangeMax:235,CbCrRangeMax:240,
                                        YpMax:255,YpMin:0,CbCrMax:255,CbCrMin:0)
    var info = vImage_YpCbCrToARGB()
    let status = vImageConvert_YpCbCrToARGB_GenerateConversion(kvImage_YpCbCrToARGBMatrix_ITU_R_601_4,
        &range,&info,kvImage422CbYpCrYp8,kvImageARGB8888,vImage_Flags(kvImageNoFlags))
    return status == kvImageNoError ? info : nil
}()

private func render(_ source: Data, width: Int, height: Int) -> CGImage? {
    guard width > 0, width%2 == 0, height > 1, width <= source.count/height/2,
          var info = viewfinderColor else { return nil }
    let rows = height/2, stride = width*4
    guard let context = CGContext(data:nil,width:width,height:rows,bitsPerComponent:8,
                                  bytesPerRow:stride,space:CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue),
          let output = context.data else { return nil }
    let status = source.withUnsafeBytes { bytes in
        var input = vImage_Buffer(data:UnsafeMutableRawPointer(mutating:bytes.baseAddress),
            height:vImagePixelCount(rows),width:vImagePixelCount(width),rowBytes:stride)
        var image = vImage_Buffer(data:output,height:input.height,width:input.width,rowBytes:stride)
        return vImageConvert_422CbYpCrYp8ToARGB8888(&input,&image,&info,[1,2,3,0],255,vImage_Flags(kvImageDoNotTile))
    }
    return status == kvImageNoError ? context.makeImage() : nil
}

// Only this surface redraws at the incoming frame rate. The diagnostics,
// menus, archive and controls update when their own measurements change.
final class PreviewFrames: ObservableObject {
    @Published var image: CGImage?
}

struct LivePicture: View {
    @ObservedObject var frames: PreviewFrames
    var wide = false
    var stale = false
    var placeholder = ""
    var body: some View {
        if let frame = frames.image {
            Image(frame,scale:1,label:Text(stale ? "Last live frame" : "Live video preview"))
                .resizable().aspectRatio(wide ? 16/9 : 4/3,contentMode:.fit)
        } else if !placeholder.isEmpty {
            Text(placeholder).foregroundStyle(.white)
        }
    }
}

// Published state and rendering counters are confined to the main queue.
// Audio submission and toggling share a lock. Rendering uses a single bounded slot.
final class Screen: ObservableObject, @unchecked Sendable {
    let frames = PreviewFrames()
    @MainActor lazy var stills = StillSaver()
    @MainActor lazy var tubeSound = TubeSound()
    let airFeed = AirFeed()
    @MainActor lazy var air = LiveAirPlay(self)
    @MainActor lazy var replay = ViewfinderReplay(self)
    @Published var watchingReplay = false
    @MainActor var replayMuted: Bool { monitorMuted || monitorAudio == nil }
    @Published private(set) var airExternal = false
    @Published var airPreparing = false
    @Published var airPanel = false
    @Published var airPickerOpen = false
    private(set) var displayedPAL: Data?
    private(set) var precedingPAL: Data?
    @MainActor func resetPhoto() { displayedPAL = nil; precedingPAL = nil }
    // Publish only the coarse kind on this object. Frames at 25 Hz belong
    // exclusively to PreviewFrames. An opening retry keeps its waiting scene.
    @Published private(set) var raster = ViewfinderRaster.empty
    private var blueRun = 0
    @Published private(set) var hardware: CaptureHardware?
    private(set) var everConnected = false
    private(set) var hadPicture = false
    private(set) var deviceRetry = false
    @Published var probe = USBProbeFeedback.idle
    private func publish(_ image: CGImage?, kind: ViewfinderRaster) {
        let next: ViewfinderRaster = image == nil ? .empty : kind
        if next != .empty {
            everConnected = true
            deviceRetry = false
            if probe != .idle { probe = .idle }
            if state == .stable(.pal) { hadPicture = true }
        }
        // A marginal analogue source can alternate field by field. Only hold
        // entry to the waiting illustration, never the incoming pixels. The
        // first nonuniform frame still restores the picture immediately.
        blueRun = next == .decoderBlue ? min(3,blueRun+1) : 0
        if next != raster && !((raster == .picture || raster == .nearBlack) && next == .decoderBlue && blueRun < 3) {
            raster = next
        }
        frames.image = image
    }
    var picture: CGImage? {
        get { frames.image }
        set { publish(newValue,kind:.picture) }
    }
    #if PREVIEW_TEST
    @MainActor func rehearseFrame(_ image: CGImage, kind: ViewfinderRaster) {
        publish(image,kind:kind)
        lastPicture = Date()
        lastFrameAge = nil
    }
    #endif
    @Published var state: SignalState? {
        didSet { if state == .stable(.pal) && raster != .empty { hadPicture = true } }
    }
    @Published var snapshot: MonitorSnapshot?
    private let blankLock = NSLock()
    private var blankDetector = BlankDetector()
    private(set) var blankReading = BlankReading()
    @MainActor func resetBlankReading() {
        blankLock.withLock { blankDetector = BlankDetector() }
        blankReading = BlankReading()
    }
    @MainActor var visibleHint: BlankReading? {
        if capture?.phase == .writing && watch.dismissed { return nil }
        guard !routing, interruption == nil, !settling, scan == nil, lastFrameAge == nil,
              state == .absent || state == .unlocked, blankReading.headline != nil else { return nil }
        return blankReading
    }
    @Published var lastFrameAge: Int?
    @Published var interruption: String?
    @Published private(set) var listening = false
    @Published private(set) var monitorReady = false
    @Published private(set) var startingSound = false
    @Published private(set) var reviewAudio = false
    @Published var soundError = false
    @Published var capture: CaptureProgress?
    @Published var stopRequest: StopRequest?
    @MainActor var quitAfterCapture = false
    @MainActor @Published var stopSheetVisible = false
    var quitWhenSaved: (@MainActor () -> Void)?
    @Published var storageReserveGB = StoragePreferences.savedGB {
        didSet { StoragePreferences.save(storageReserveGB) }
    }
    @Published var notice: String?
    @Published var backgroundWork: String?
    @Published var destination: URL?
    @Published var capacity: Int64?
    @Published var capacityPending = false
    @MainActor var capacityTicket = 0
    @Published var archiveWindow = false
    @Published var nextTape: UUID?
    @Published var libraryExport = false
    @Published var wide = false
    @Published var fullScreen = false
    var toggleFullScreen: (@MainActor () -> Void)?
    var showShelf: (@MainActor (URL?) -> Void)?
    var showGuide: (@MainActor () -> Void)?
    var shelfUpdate: (@MainActor (URL,URL?) -> Void)?
    var storageEstimate: @MainActor (FFV1Coder) -> StorageEstimate = { _ in StorageEstimate() }
    var titleOnShelf: (@MainActor (UUID,URL) -> String?)?
    var nameOnShelf: (@MainActor (UUID,URL,String) -> String?)?
    var startedIn: (@MainActor (URL) -> Void)?
    var beforeRecording: (@MainActor () -> Void)?
    @Published var tapeLength: TapeLength? {
        didSet {
            if let tapeLength, tapeLength.valid, let value = try? JSONEncoder().encode(tapeLength) {
                monitorDefaults?.set(value,forKey:TapeLength.preference)
            } else { monitorDefaults?.removeObject(forKey:TapeLength.preference) }
        }
    }
    @Published var choice = RecordingChoice()
    @Published var endRemaining: Int?
    var gate = PlaybackGate()
    var watch = EndWatch()
    @MainActor var endPolicyChangedAt: UInt64 = 0
    @Published var automaticFinish = false
    // Keep only an identifier in preferences. Archive supplies the title,
    // location and verification status if the app opens again.
    private static let summaryKey = "TapeShelfPendingRecording"
    var pendingRecordingID: UUID? {
        monitorDefaults?.string(forKey:Self.summaryKey).flatMap(UUID.init(uuidString:))
    }
    @Published var recordingSummary: RecordingSummary? {
        didSet { monitorDefaults?.set(recordingSummary?.id.uuidString,forKey:Self.summaryKey) }
    }
    @Published var captureTitle = ""
    @Published var archive: ArchiveSession?
    @Published var latestCopy: URL?
    @Published var exportJob: ReviewJob?
    @Published var exportResult: ExportFeedback?
    @Published var lastCaptureUpdate = Date.distantPast
    @Published var reconnectHint: String?
    @Published var unsafeRetry = false
    @Published private(set) var releasingInput = false
    private var healthyBeforeLoss = false
    var pendingRestore: RestoreOptions?
    @Published var connector: PALConnector = .composite
    @Published var routing = false
    @Published var scan: PALScan?
    var compositeOptions: RestoreOptions?
    private var requestedRoute: PALConnector?
    private var pictureEpoch: UInt64 = 0
    var changingRoute: Bool { changeLock.withLock { requestedRoute != nil } }
    @MainActor func requestRoute(_ target: PALConnector) {
        changeLock.withLock { requestedRoute = target }
    }
    @MainActor func takeRequestedRoute() -> PALConnector? {
        changeLock.withLock {
            defer { requestedRoute = nil }
            return requestedRoute
        }
    }
    var originalProfile: CaptureProfile?
    var originalControls: RestoreOptions?
    @MainActor weak var input: CaptureCoordinator?
    @MainActor private(set) var sessionID: UInt64 = 0
    let writerLock = NSLock()
    var writer: CaptureWriter?
    var movieWriter: CameraMovie?
    @Published var movie: CameraMovieStatus?
    @Published var confirmMovieStop = false
    @MainActor var savingMovie: Bool { movie?.busy == true }
    // Ordered with resume admission even before the main queue processes
    // the disconnect. Never hold this lock over a volume or driver call.
    private var transportEnded = false
    // Access only under writerLock, alongside the take and input identity.
    private var latestSummaryNS: UInt64?
    var awaitingTransport: Bool { writerLock.withLock { transportEnded } }

    // The generation check and the synchronous handoff must be indivisible.
    // Callers may queue bounded work here, but never wait for the UI or disk.
    @discardableResult
    func withInput<T>(_ id: UInt64, _ deliver: (CaptureWriter?) -> T) -> T? {
        writerLock.withLock {
            guard !transportEnded, changeLock.withLock({ pictureEpoch == id }) else { return nil }
            return deliver(recordingEnabled ? writer : nil)
        }
    }

    @MainActor func resumeWriter(profile: CaptureProfile, automatic: Bool) {
        withInput(sessionID) { $0?.resume(profile:profile,automatic:automatic) }
    }
    @MainActor func triggerWriter(manual: Bool = false) {
        guard readyForInput, profile == originalProfile else { return }
        withInput(sessionID) { $0?.trigger(manual:manual) }
    }

    @MainActor func finishCountdown(_ current: CaptureWriter, observedAt: UInt64?, note: String) -> Bool {
        withInput(sessionID) { writer in
            // A newer reading may already contain the next scene, even
            // while the main queue is still processing the last quiet one.
            guard writer === current else { return false }
            if let observedAt {
                let now = DispatchTime.now().uptimeNanoseconds
                guard observedAt == latestSummaryNS, now >= observedAt,
                      now-observedAt <= 250_000_000 else { return false }
            } else {
                #if !PREVIEW_TEST
                return false
                #endif
            }
            return current.finish(note:note,endWatch:true)
        } == true
    }
    var activity: NSObjectProtocol?
    @Published var decoder = DecoderTiming()
    @Published var switching = false
    @Published var levels: PictureValues?
    @Published var levelsError: String?
    @Published var changingLevels = false
    @Published var settling = false
    private var requestedLevels: PictureValues?
    private let changeLock = NSLock()
    private var requested: Bool?
    @MainActor func requestTiming(restoring: Bool = false) {
        guard decoder.values != nil, !decoder.identical, !switching, !changingLevels, interruption == nil,
              !settingsLocked || (restoring && restoringPausedInput) else { return }
        switching = true
        let next = !decoder.active
        changeLock.withLock { requested = next }
    }
    func nextTimingChange() -> Bool? {
        changeLock.withLock {
            defer { requested = nil }
            return requested
        }
    }
    func timingResult(_ value: DecoderTiming) {
        let epoch = changeLock.withLock { pictureEpoch }
        DispatchQueue.main.async { [self] in
            guard epoch == changeLock.withLock({ pictureEpoch }), !routing, interruption == nil else { return }
            recent.removeAll()
            resetBlankReading()
            decoder = value
            settling = true
            switching = false
        }
    }
    @MainActor func requestLevels(_ p: PictureValues, restoring: Bool = false) {
        guard let levels, p != levels, !changingLevels, !switching, interruption == nil,
              !settingsLocked || (restoring && restoringPausedInput) else { return }
        changingLevels = true
        changeLock.withLock { requestedLevels = p }
    }
    func nextPictureChange() -> PictureValues? {
        changeLock.withLock {
            defer { requestedLevels = nil }
            return requestedLevels
        }
    }
    func pictureResult(_ settings: PictureValues?, error: String?) {
        let epoch = changeLock.withLock { pictureEpoch }
        DispatchQueue.main.async { [self] in
            guard epoch == changeLock.withLock({ pictureEpoch }), !routing, interruption == nil else { return }
            recent.removeAll()
            resetBlankReading()
            levels = settings
            levelsError = error
            changingLevels = false
            settling = true
        }
    }
    // Only the live app supplies the Mac output and its saved mute preference.
    // Diagnostics and headless tests don't open a sound device.
    private let monitorAudio: MonitorAudio?
    private let monitorDefaults: UserDefaults?
    private static let muteKey = "TapeShelfMonitorMuted"
    private var monitorMuted: Bool
    enum Inputs { case elgato, all(CameraPreview), preview(CameraPreview) }
    // Discovery continues while Elgato owns the input. Only the coordinator
    // selects a backend. The development bundle never starts the USB driver.
    let devices: CameraPreview?
    let previewBundle: Bool
    @Published private(set) var camera: CameraPreview?
    private let recordingEnabled: Bool
    @MainActor var allowsNewRecordings: Bool { recordingEnabled && camera == nil }
    @MainActor var allowsMovies: Bool { recordingEnabled && camera != nil }
    init(monitorAudio: MonitorAudio? = nil, monitorDefaults: UserDefaults? = nil,
         allowsNewRecordings: Bool = true, inputs: Inputs = .elgato) {
        switch inputs {
        case .elgato: devices = nil; previewBundle = false
        case .all(let sources): devices = sources; previewBundle = false
        case .preview(let sources): devices = sources; previewBundle = true; camera = sources
        }
        recordingEnabled = allowsNewRecordings && !previewBundle
        self.monitorAudio = monitorAudio
        self.monitorDefaults = monitorDefaults
        monitorMuted = monitorDefaults?.bool(forKey:Self.muteKey) ?? false
        tapeLength = TapeLength.saved(in:monitorDefaults)
    }
    @MainActor func showCamera(_ enabled: Bool) {
        guard !previewBundle, enabled != (camera != nil) else { return }
        if enabled {
            air.liveInputEnded("AirPlay closed when you changed inputs.")
            if connector == .composite { compositeOptions = RestoreOptions(adjusted:decoder.active,levels:levels) }
        } else {
            pendingRestore = connector == .composite ? compositeOptions : nil
        }
        endMonitorInput()
        setHardware(nil)
        picture = nil
        resetPhoto()
        snapshot = nil
        lastFrameAge = nil
        interruption = nil
        reconnectHint = nil
        probe = .idle
        movie = nil
        camera = enabled ? devices : nil
    }
    private(set) var listeningSpeed: Double?
    private(set) var recent: [MonitorSnapshot] = []
    var sessionTime: String {
        let t = snapshot?.elapsed ?? 0
        return String(format: "%02d:%02d:%02d", t / 3600, (t / 60) % 60, t % 60)
    }

    func listen(_ pcm: UnsafePointer<Int16>, frames: Int, first: Bool = false) {
        guard frames > 0, let monitorAudio else { return }
        if first {
            // Start once per stream, without waiting for the first one-second report.
            let epoch = changeLock.withLock { pictureEpoch }
            DispatchQueue.main.async { [weak self] in
                guard let self, epoch == self.changeLock.withLock({ self.pictureEpoch }) else { return }
                self.monitorInputArrived()
            }
        }
        monitorAudio.submit(pcm,frames)
    }

    @MainActor private func monitorInputArrived() {
        guard monitorAudio != nil, !monitorReady, interruption == nil, !routing else { return }
        monitorReady = true
        applyMonitorPreference()
    }
    @MainActor func endMonitorInput() {
        if monitorReady { monitorReady = false }
        setSound(false)
    }
    @MainActor var canToggleSound: Bool {
        monitorReady && interruption == nil && !routing && !reviewAudio && !airExternal
    }
    @MainActor func toggleSound() {
        guard canToggleSound else { return }
        monitorMuted = listening
        monitorDefaults?.set(monitorMuted,forKey:Self.muteKey)
        setSound(!monitorMuted)
    }
    @MainActor func setReviewAudio(_ active: Bool) {
        if active { tubeSound.silence() }
        reviewAudio = active
        applyMonitorPreference()
    }
    @MainActor func setAirExternal(_ active: Bool, restoreSound: Bool = true) {
        if active { tubeSound.silence() }
        airExternal = active
        if watchingReplay { replay.routeChanged() }
        if active || restoreSound { applyMonitorPreference() }
    }
    @MainActor private func applyMonitorPreference() {
        guard !soundError else { return }
        setSound(canToggleSound && !monitorMuted)
    }
    @MainActor func setSound(_ on: Bool, comparison:Bool = false) {
        guard let monitorAudio, !on || (monitorReady && !reviewAudio && (!airExternal || comparison)) else { return }
        if soundError { soundError = false }
        guard listening != on else { return }
        if on { tubeSound.silence() }
        listeningSpeed = nil
        startingSound = on
        listening = on
        let epoch = sessionID
        monitorAudio.change(to:on) { [weak self] succeeded in
            guard let self, self.sessionID == epoch, !on || !self.awaitingTransport else { return }
            self.startingSound = false
            if !succeeded {
                self.listening = false
                self.soundError = true
            }
        }
    }

    func connected(_ hardware: CaptureHardware) {
        let epoch = changeLock.withLock { pictureEpoch }
        DispatchQueue.main.async { [weak self] in
            guard let self, epoch == self.changeLock.withLock({ self.pictureEpoch }) else { return }
            self.setHardware(hardware)
        }
    }

    // Signal loss immediately, before the driver drains outstanding USB work.
    // Only the worker completion below can release the connection for retry.
    @discardableResult
    func endInput(_ id: UInt64, lost: Bool) -> Bool {
        let ended = writerLock.withLock {
            guard !transportEnded, changeLock.withLock({ pictureEpoch == id }) else { return false }
            transportEnded = true
            changeLock.withLock { pictureEpoch &+= 1 }
            movieWriter?.stop(.disconnected)
            if lost { writer?.suspend() }
            return true
        }
        guard ended && lost else { return ended }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.sessionID == id, self.awaitingTransport,
                  !self.releasingInput, self.interruption == nil else { return }
            self.healthyBeforeLoss = (self.snapshot?.elapsed ?? 0) >= 10
            self.releasingInput = true
            self.handleDisconnect(2)
        }
        return true
    }

    @MainActor func inputClosed(_ code: Int32) -> Bool {
        let healthy = releasingInput ? healthyBeforeLoss : (snapshot?.elapsed ?? 0) >= 10
        if !releasingInput || code != 2 { handleDisconnect(code) }
        releasingInput = false
        healthyBeforeLoss = false
        return healthy
    }

    @MainActor func setHardware(_ device: CaptureHardware?) {
        if device != nil {
            guard interruption == nil, !routing else { return }
            everConnected = true
            deviceRetry = false
            if probe != .idle { probe = .idle }
        }
        if hardware != device { hardware = device }
    }

    @MainActor func beginSession(rechecking: Bool = false) {
        endMonitorInput()
        resetEndWatch()
        gate = PlaybackGate()
        setHardware(nil)
        deviceRetry = rechecking
        hadPicture = false
        interruption = nil
        decoder = DecoderTiming()
        switching = false
        levels = nil
        levelsError = nil
        changingLevels = false
        settling = false
        sessionID = writerLock.withLock {
            transportEnded = false
            latestSummaryNS = nil
            return changeLock.withLock {
                requested = nil; requestedLevels = nil; pictureEpoch &+= 1
                return pictureEpoch
            }
        }
        recent.removeAll()
        resetBlankReading()
        state = nil
        picture = nil
        resetPhoto()
        pictureHostNS = nil
        lastFrameAge = nil
        snapshot = nil
    }

    @MainActor func accept(_ value: MonitorSnapshot, hint: BlankReading? = nil, observedAt: UInt64? = nil) {
        guard !routing, interruption == nil else { return }
        everConnected = true
        deviceRetry = false
        if probe != .idle { probe = .idle }
        blankReading = hint ?? blankLock.withLock { blankDetector.add(value) }
        // Keep numerical readings only, even when the viewfinder runs all day.
        recent.removeAll { $0.elapsed <= value.elapsed - 60 }
        recent.append(value)
        if value.samples > 0 { monitorInputArrived() }
        listeningSpeed = monitorAudio?.renderRate()
        settling = false
        snapshot = value
        restoreMonitoring()
        observeInputScan(value)
        observePlayback(value,observedAt:observedAt)
    }

    private let queue = DispatchQueue(label: "preview.convert", qos: .userInitiated)
    private let slot = DispatchSemaphore(value: 1)
    private struct PreviewFrame {
        let epoch: UInt64
        let arrival: Date
        let time: UInt64?
        let pal: Data?
        let kind: ViewfinderRaster
        let image: CGImage
    }
    // At most one conversion and one ready-to-display frame. Keep the newest
    // ready frame if the window is busy. Never queue a catch-up sequence or
    // conflate this preview path with the writer's full packet stream.
    private let frameLock = NSLock()
    private var pendingFrame: PreviewFrame?
    private(set) var rendered = 0
    private(set) var lastPicture = Date.distantPast

    @MainActor func checkPreviewAge(now: Date = Date()) {
        guard picture != nil else { return }
        let age = now.timeIntervalSince(lastPicture)
        if age >= 1 {
            let seconds = Int(age)
            if seconds != lastFrameAge {
                if lastFrameAge == nil { resetEndWatch() }
                lastFrameAge = seconds
            }
        }
    }

    private(set) var pictureHostNS: UInt64?
    @MainActor func markVisibleFrame() {
        if watchingReplay { markReplayFrame(); return }
        activeWriter?.mark(host:pictureHostNS,stale:lastFrameAge != nil || picture == nil || state != .stable(.pal))
    }

    func enqueuePreview(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, time: UInt64?) {
        // Never gate available complete frames on a potentially intermittent flag.
        guard slot.wait(timeout: .now()) == .success else { return }
        let epoch = changeLock.withLock { pictureEpoch }
        let arrival = Date()
        let frame = Data(bytes: pixels, count: width * height * 2)
        queue.async { [self] in
            defer { slot.signal() }
            let kind = ViewfinderRaster.classify(frame,width:width,height:height)
            guard let image = render(frame,width:width,height:height) else { return }
            let ready = PreviewFrame(epoch:epoch,arrival:arrival,time:time,
                                     pal:width == 720 && height == 576 ? frame : nil,
                                     kind:kind,image:image)
            let schedule = frameLock.withLock {
                let wasEmpty = pendingFrame == nil
                pendingFrame = ready
                return wasEmpty
            }
            if schedule { DispatchQueue.main.async { [self] in presentLatest() } }
        }
    }

    @MainActor private func presentLatest() {
        let ready = frameLock.withLock {
            defer { pendingFrame = nil }
            return pendingFrame
        }
        guard let ready, interruption == nil, !routing,
              ready.epoch == changeLock.withLock({ pictureEpoch }) else { return }
        let adjacent = ready.time.map { t in pictureHostNS.map { t > $0 && t-$0 < 62_000_000 } == true } ?? false
        precedingPAL = adjacent ? displayedPAL : nil
        displayedPAL = ready.pal
        lastPicture = ready.arrival
        pictureHostNS = ready.time
        let age = Date().timeIntervalSince(ready.arrival)
        if age >= 1 {
            if lastFrameAge == nil { resetEndWatch() }
            lastFrameAge = Int(age)
        } else if lastFrameAge != nil { lastFrameAge = nil }
        rendered += 1
        publish(ready.image,kind:ready.kind)
    }

    #if PREVIEW_TEST
    // Wait exclusively for the conversion lane while deliberately keeping
    // the UI loop still. Never compiled into the shipping preview.
    @MainActor func finishPreviewConversion() { queue.sync {} }
    #endif

    func signal(_ value: SignalState) {
        let epoch = changeLock.withLock { pictureEpoch }
        DispatchQueue.main.async { [self] in
            guard interruption == nil, !routing, epoch == changeLock.withLock({ pictureEpoch }) else { return }
            if state != value { state = value }
        }
    }

    func receiveSummary(_ value: MonitorSnapshot, writer: CaptureWriter?) {
        let epoch = changeLock.withLock { pictureEpoch }
        let host = DispatchTime.now().uptimeNanoseconds
        latestSummaryNS = host
        let hint = blankLock.withLock { blankDetector.add(value) }
        if let writer, writer.recording || writer.armed {
            writer.observeInput(CaptureReading(sample:value,hint:hint,at:host))
        }
        let produced = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [self] in
            guard epoch == changeLock.withLock({ pictureEpoch }), writer === activeWriter else { return }
            // Stale observations after a blocked UI must never operate a gate.
            if ProcessInfo.processInfo.systemUptime-produced > 1.5 {
                resetEndWatch()
                gate = PlaybackGate()
                endRemaining = nil
                return
            }
            accept(value,hint:hint,observedAt:host)
        }
    }
}

#if PREVIEW_TEST
// Older fixtures also drive individual display methods directly. Production
// workers can only deliver through the output created for their attempt.
extension Screen: MonitorDisplay {
    var wantsTiming: Bool { true }
    func inputLost() {
        endInput(changeLock.withLock { pictureEpoch },lost:true)
    }
    func summary(_ value: MonitorSnapshot) {
        withInput(changeLock.withLock { pictureEpoch }) { receiveSummary(value,writer:$0) }
    }
    func submit(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, time: UInt64? = nil) {
        withInput(changeLock.withLock { pictureEpoch }) { writer in
            if writer?.canRender != false { enqueuePreview(pixels,width:width,height:height,time:time) }
        }
    }
    func archive(video: Bool, time: UInt64, bytes: UnsafeRawPointer, length: Int, intact: Bool) {
        withInput(changeLock.withLock { pictureEpoch }) {
            deliverPAL(video:video,arrivalEndNS:time,bytes:bytes,length:length,intact:intact,writer:$0)
        }
    }
}
#endif

private struct PictureControls: View {
    @ObservedObject var screen: Screen
    @State var proposed: PictureValues
    @Environment(\.dismiss) var dismiss

    func control(_ label: String, _ key: WritableKeyPath<PictureValues, Int>,
                 _ bounds: ClosedRange<Int>) -> some View {
        let binding = Binding(get: { proposed[keyPath:key] }, set: { proposed[keyPath:key] = $0 })
        return HStack {
            Text(label).frame(width: 84, alignment: .leading)
            PositionRail(name:label,value:binding.wrappedValue,limits:bounds,increment:1,timecode:false) {
                binding.wrappedValue = $0
            }
            Text("\(binding.wrappedValue)").monospacedDigit().frame(width: 32, alignment: .trailing)
            Stepper(label, value: binding, in: bounds).labelsHidden()
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Input picture").font(Paper.title(20)).tapeHeading()
            Text("These settings change what you record. Compare the same scene before you start.")
                .font(.callout).foregroundStyle(Sleeve.muted).fixedSize(horizontal: false, vertical: true)
            control("Brightness", \.brightness, 96...160)
            control("Contrast", \.contrast, 80...160)
            control("Saturation", \.saturation, 64...176)
            control("Hue", \.hue, -24...24)
            HStack {
                Button("Neutral") { proposed = PictureValues() }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { screen.requestLevels(proposed); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width:365).foregroundStyle(Sleeve.ink).background(Sleeve.paper).environment(\.colorScheme,.dark)
    }
}

struct MonitorView: View {
    @ObservedObject var screen: Screen
    @State var expanded = false
    @State private var tuning = false
    @Environment(\.studio) private var studio
    @State private var showingRecent = false
    var reconnect: () -> Void = {}

    private var title: String {
        if screen.routing { return "Switching PAL input…" }
        if screen.scan != nil { return "Looking for PAL video…" }
        if screen.devices != nil && screen.presentation == .needsDevice { return "Elgato offline" }
        if screen.presentation.waiting { return screen.presentation.shortLabel }
        if let n = screen.lastFrameAge { return "Last live frame · \(n) s ago" }
        if screen.state == .stable(.pal), let cue = RecentInput(rows:screen.recent).cue { return cue }
        return (screen.snapshot?.picture ?? PictureEvidence()).title(for:screen.state)
    }

    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func deckHeader(size: CGSize, heading: String, warning: Bool) -> some View {
        let compact = size.height < 550 || size.width < 630
        return HStack(spacing:5) {
            VStack(alignment:.leading,spacing:4) {
                Text(screen.watchingReplay ? "Replay" : "Viewfinder")
                    .font(compact ? Paper.title(20) : style.pageTitle).tracking(-0.45)
                    .tapeHeading()
                HStack(spacing:6) {
                    SignalMark(signal:screen.presentation)
                    Text(screen.watchingReplay ? "Live input · " + heading : heading).font(style.label.weight(.medium))
                        .lineLimit(1).truncationMode(.tail).contentTransition(reduced ? .identity : .opacity)
                        .help(heading).foregroundStyle(warning ? Enamel.gold : screen.presentation == .locked ? Enamel.mint : Enamel.muted)
                }
            }
            Spacer(minLength:0)
            InputMenu(screen:screen,compact:size.width < 740)
            if !compact { Divider().frame(height:18).overlay(Enamel.muted.opacity(0.35)).padding(.horizontal,4) }
            if studio == nil {
                Button { screen.showShelf?(screen.capture?.done == true ? screen.capture?.folder : nil) } label: {
                    Label("Archive",systemImage:"books.vertical")
                }.labelStyle(.iconOnly).buttonStyle(InstrumentButton()).font(.title3).help("Archive  ⌘2")
            }
            PictureActions(screen:screen)
            if studio == nil {
                Button { screen.showGuide?() } label: { Image(systemName:"questionmark.circle").font(.title3) }
                .buttonStyle(InstrumentButton()).accessibilityLabel("Tape Guide").help("Tape Guide  ⌘?")
            }
        }.foregroundStyle(Enamel.type).environment(\.deckSurface,true)
    }

    private func deck(_ size: CGSize) -> some View {
        let hint = screen.visibleHint
        let tight = size.height < 580
        let compact = tight || size.width < 644
        let heading = hint?.headline ?? title
        let frame = RoundedRectangle(cornerRadius:tight ? 6 : 10,style:.continuous)
        return VStack(spacing:tight ? 7 : 12) {
            deckHeader(size:size,heading:heading,warning:hint != nil || screen.presentation == .videoLeft || screen.unsafeRetry || screen.lastFrameAge != nil)
            ViewfinderSurface(screen:screen,reconnect:reconnect)
                .padding(tight ? 4 : 7)
                .background(.black,in:frame)
                .overlay(frame.strokeBorder(LinearGradient(colors:[.black,.white.opacity(0.32)],startPoint:.top,endPoint:.bottom),lineWidth:1.2))
                .overlay { if !screen.watchingReplay { SignalArrival(signal:screen.presentation,radius:tight ? 6 : 10,padding:tight ? 4 : 7,wide:screen.wide) } }
                .shadow(color:.black.opacity(0.25),radius:3,y:-1)
                .frame(minHeight:78,maxHeight:.infinity)
                .accessibilityElement(children:.contain)
            if screen.showReplayBar && (screen.watchingReplay || size.height < 670) {
                EmptyView()
            } else if screen.interruption == nil, !screen.routing, let sample = screen.snapshot {
                DeckTelemetry(screen:screen,sample:sample,compact:compact,showingRecent:$showingRecent)
                    .fixedSize(horizontal:false,vertical:true)
            } else if let devices = screen.devices, screen.presentation == .needsDevice {
                CameraSourceCount(camera:devices).frame(maxWidth:.infinity,minHeight:compact ? 32 : 46,alignment:.leading)
            } else {
                Label(screen.unsafeRetry ? "The capture device is still in use. Tape Shelf has paused reconnection." :
                        screen.presentation.waitingForDevice ? "Tape Shelf checks for a capture device automatically." :
                        screen.routing ? "Preparing the selected input…" : "Opening the capture device…",
                      systemImage:screen.unsafeRetry ? "exclamationmark.triangle" : "cable.connector")
                    .font(style.label).foregroundStyle(screen.unsafeRetry ? Enamel.gold : Enamel.muted).lineLimit(2)
                    .frame(maxWidth:.infinity,minHeight:compact ? 32 : 46,alignment:.leading)
            }
            // Keep the timeline anchored when Live meters give way to Replay.
            if screen.showReplayBar {
                ReplayBar(screen:screen,replay:screen.replay).fixedSize(horizontal:false,vertical:true)
            }
        }
        .padding(.horizontal,Enamel.gutter).padding(.top,tight ? 10 : 18).padding(.bottom,tight ? 8 : 13)
        .background {
            LinearGradient(stops:[.init(color:Enamel.face,location:0),
                                  .init(color:Enamel.face,location:0.48),
                                  .init(color:Enamel.face,location:1)],startPoint:.topLeading,endPoint:.bottomTrailing)
        }
    }

    @State var page = InstrumentPage.video
    @State private var floatingDiagnostics = false

    @ViewBuilder private func readingBlock(_ sample: MonitorSnapshot) -> some View {
        Group {
            if page == .adjust { adjustments }
            else { ReadingsTable(readings:page.metrics(sample,screen:screen)) }
        }
        .padding(.horizontal,11).padding(.vertical,6)
        .frame(maxWidth:.infinity)
        .background(Paper.sheet,in:RoundedRectangle(cornerRadius:8))
        .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(style.strong ? Sleeve.ink : Paper.kraft,lineWidth:style.stroke))
    }

    private var tapeLengthAbove: Bool {
        guard screen.interruption == nil, let sample = screen.snapshot,
              sample.videoErrors == 0, sample.audioErrors == 0,
              !screen.showReplayBar, !screen.libraryExport else { return false }
        if let capture = screen.capture {
            return !capture.done && capture.phase != .finishing &&
                !(screen.presentation.waitingForVideo && capture.phase == .writing)
        }
        return true
    }

    private func diagnostics(_ sample: MonitorSnapshot, floating: Bool) -> some View {
        let errors = sample.videoErrors != 0 || sample.audioErrors != 0
        let waiting = screen.presentation.waitingForVideo
        let text = errors ? "USB errors · video \(sample.videoErrors) · audio \(sample.audioErrors)" :
            waiting ? (screen.capture?.phase == .writing ? "Recording · no signal" : "USB connected") : "No USB errors"
        let showing = floating ? floatingDiagnostics : expanded
        return VStack(spacing:6) {
            HStack(spacing:8) {
                Button {
                    guard studio == nil || studio?.page == .live else { return }
                    if floating { floatingDiagnostics.toggle() }
                    else { withAnimation(reduced ? nil : TapeMotion.settle) { expanded.toggle() } }
                } label: {
                    HStack(spacing:6) {
                        Image(systemName:floating ? "slider.horizontal.3" : "chevron.right")
                            .font(style.note.bold()).frame(width:12)
                            .rotationEffect(.degrees(!floating && showing ? 90 : 0))
                        Text(floating ? "Diagnostics…" : "Diagnostics").fontWeight(.semibold)
                    }.padding(.horizontal,4)
                }
                .buttonStyle(InstrumentButton(compact:true))
                .accessibilityLabel(showing ? "Hide diagnostics" : "Show diagnostics")
                .keyboardShortcut("d",modifiers:[.command])
                .accessibilityValue(text)
                .help(text + ". Show or hide diagnostics  ⌘D")
                .popover(isPresented:$floatingDiagnostics) {
                    VStack(alignment:.leading,spacing:12) {
                        HStack {
                            Text("Diagnostics").font(Paper.title(20)).tapeHeading()
                            Spacer()
                            Button { floatingDiagnostics = false } label: { Image(systemName:"xmark.circle") }
                                .buttonStyle(InstrumentButton(compact:true)).accessibilityLabel("Close diagnostics")
                                .keyboardShortcut(.cancelAction)
                        }
                        PaperChoices(name:"Diagnostic readings",options:InstrumentPage.allCases,selection:$page)
                        if let current = screen.snapshot { readingBlock(current) }
                    }.frame(width:458).padding(18).background(Paper.base)
                    .foregroundStyle(Sleeve.ink).environment(\.colorScheme,.dark)
                }
                if expanded && !floating {
                    PaperChoices(name:"Diagnostic readings",options:InstrumentPage.allCases,selection:$page)
                        .transition(.opacity)
                } else {
                    EmptyView()
                }
                Spacer(minLength:0)
                if tapeLengthAbove {
                    TapeLengthButton(screen:screen,elapsed:screen.capture?.receivedMS)
                } else if errors || showing || (waiting && screen.capture?.phase == .writing) {
                    Label(errors ? "USB errors" : text,systemImage:errors ? "exclamationmark.triangle.fill" :
                            waiting ? (screen.capture?.phase == .writing ? "video.slash" : "cable.connector") : "checkmark.circle")
                        .font(style.label.weight(.medium)).fixedSize()
                        .foregroundStyle(errors ? Sleeve.red : waiting ? Enamel.gold : Enamel.muted)
                        .accessibilityLabel(text).help(text)
                }
            }.font(style.label)
            if errors {
                Text(text).font(style.label.weight(.semibold)).foregroundStyle(Sleeve.red)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
            if expanded && !floating {
                readingBlock(sample)
                    .fixedSize(horizontal:false,vertical:true)
                    .transition(.opacity)
            }
        }.monospacedDigit()
         .onChange(of:floating) { _,sheet in if !sheet { floatingDiagnostics = false } }
    }

    private var adjustments: some View {
        VStack(spacing:2) {
            if let p = screen.levels {
                HStack {
                    Text("Contrast \(p.contrast)").font(.callout).monospacedDigit()
                    ForEach([128,120,112], id: \.self) { c in
                        Button("\(c)") { var v = p; v.contrast = c; screen.requestLevels(v) }
                            .disabled(p.contrast == c)
                            .accessibilityLabel("Set contrast to \(c)")
                    }
                    Spacer()
                    Button("Neutral") { screen.requestLevels(PictureValues()) }.disabled(p == PictureValues())
                    Button("Picture…") { tuning = true }
                        .popover(isPresented: $tuning) { PictureControls(screen: screen, proposed: p) }
                }
                .help(p.description)
                .disabled(screen.changingLevels || screen.switching || screen.settingsLocked || screen.scan != nil)
                .padding(.top, 4)
            }
            if let e = screen.levelsError { Text(e).foregroundStyle(Sleeve.red) }
            if screen.connector == .composite {
            HStack {
                Text(screen.decoder.label).font(.system(.caption, design: .monospaced))
                Spacer()
                if screen.settling { Text("Measuring…").font(.caption) }
                Button(screen.switching ? "Checking…" : screen.decoder.active ? "Restore timing" : "Test timing") {
                    screen.requestTiming()
                }
                .disabled(screen.switching || screen.changingLevels || screen.decoder.values == nil || screen.decoder.identical || screen.settingsLocked || screen.scan != nil)
                .help("Try this if the picture leans sideways. Tape Shelf restores the original timing when you quit normally.")
            }.padding(.top, 6)
            } else {
                Text("S-Video · use both audio plugs for stereo or white for mono.").font(.callout)
            }
        }
    }

    var body: some View {
        if let camera = screen.camera {
            CameraViewfinder(screen:screen,camera:camera)
        } else {
            Group {
                if let result = screen.visibleSummary {
                    RecordingFinishedView(screen:screen,result:result)
                } else if screen.fullScreen {
                    TheaterView(screen:screen,heading:title,reconnect:reconnect)
                } else {
                    console
                }
            }
            .modifier(ConnectionMotion(signal:screen.presentation))
            .onChange(of:expanded) { _,value in studio?.expanded = value }
            .onChange(of:page) { _,value in studio?.instrument = value }
        }
    }

    private var console: some View {
        GeometryReader { geo in
            let tight = geo.size.height < 550
            VStack(spacing:0) {
                deck(geo.size)
                VStack(spacing:tight ? 5 : 10) {
                    if let hint = screen.visibleHint, !screen.watch.alert, screen.endRemaining == nil {
                        Label(hint.detail + (screen.capture?.phase == .writing ? " Still recording." : ""),
                              systemImage:"info.circle")
                            .font(style.label.weight(.medium)).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                            .frame(maxWidth:.infinity,alignment:.leading).foregroundStyle(Enamel.gold)
                            .help("A stopped player or a lost signal can look like blank tape. This warning won’t stop the recording. Set a timer if you want it to stop on its own.")
                    }
                    if screen.interruption == nil, let sample = screen.snapshot {
                        let extra = screen.notice != nil || screen.latestCopy != nil || screen.capture?.warning != nil || screen.visibleHint != nil || screen.endRemaining != nil
                        let crowded = geo.size.height < (screen.capture == nil ? (extra ? 545 : 482) : (extra ? 620 : 548))
                        diagnostics(sample,floating:crowded || (screen.showReplayBar && geo.size.height < 804))
                        Divider()
                    }
                    CapturePanel(screen:screen,tapeLengthAbove:tapeLengthAbove)
                        .fixedSize(horizontal:false,vertical:true).layoutPriority(2)
                }
                .padding(.horizontal,Enamel.gutter).padding(.vertical,tight ? 8 : 12)
                .background(Enamel.face)
                .overlay(alignment:.top) { Divider() }
                .layoutPriority(1)
            }
            .foregroundStyle(Sleeve.ink)
        }
        .frame(minWidth:540,minHeight:460)
        .background(Paper.base).environment(\.colorScheme,.dark)
    }
}

// A request during capture is cancelled immediately. Only a confirmed,
// completed take can initiate a fresh quit. Save while the window and input
// are still usable so the owner can correct a failed write and retry.
@MainActor final class StudioQuit {
    private let pending = DispatchGroup()
    var afterDrain: (() -> Void)?
    var saveFailed: ((String) -> Void)?
    private(set) var closing = false
    private var waitingForInput = false

    // terminateLater runs a nested AppKit loop. Start the new request
    // outside DispatchQueue.main so save and USB callbacks can run there.
    static func nextTurn(_ action: @escaping @MainActor () -> Void) {
        Timer.scheduledTimer(withTimeInterval:0,repeats:false) { _ in
            MainActor.assumeIsolated { action() }
        }
    }

    func request(_ library: ShelfModel, input: CaptureCoordinator, close: @escaping () -> Void) -> NSApplication.TerminateReply {
        // Account for the coordinator even if an open or a retry changes
        // state between the first shelf save and the request to shut down.
        let reply = request(library,inputActive:true) { [self] in
            close()
            input.shutdown { [self] in inputClosed() }
        }
        if closing { input.prepareForQuit() }
        return reply
    }

    func request(_ library: ShelfModel,inputActive: Bool,close: @escaping () -> Void) -> NSApplication.TerminateReply {
        if closing { return .terminateLater }
        let screen = library.screen
        if screen.savingMovie {
            library.live()
            screen.confirmMovieStop = true
            return .terminateCancel
        }
        if screen.hasCapture {
            library.live()
            screen.requestQuit()
            return .terminateCancel
        }
        guard screen.mayQuit() else { return .terminateCancel }
        guard library.reviewDraft.desk.saveName(library) else {
            saveFailed?(library.reviewDraft.desk.issue ?? library.notice ?? "Finish the chapter name and try again.")
            return .terminateCancel
        }
        library.player.pause()
        if screen.watchingReplay {
            screen.replay.pause()
            screen.air.holdReplay()
        }
        closing = true
        screen.backgroundWork = "Closing Tape Shelf…"
        if inputActive { waitingForInput = true; pending.enter() }
        library.finishForQuit { [self] in
            // Even an empty shelf must reply after AppKit has received
            // terminateLater. Never block the main thread on disk or USB.
            DispatchQueue.main.async { [self] in
                guard saved(library) else { return }
                close()
                pending.notify(queue:.main) { [self] in
                    // A final folder can arrive as the USB worker drains.
                    let finish = { [self] in
                        guard saved(library) else { return }
                        afterDrain?()
                        afterDrain = nil
                        NSApp.reply(toApplicationShouldTerminate:true)
                    }
                    if !library.archiveSaved { library.finishForQuit(finish) }
                    else { finish() }
                }
            }
        }
        return .terminateLater
    }

    private func saved(_ library: ShelfModel) -> Bool {
        guard let error = library.quitSaveError else { return true }
        inputClosed()
        closing = false
        afterDrain = nil
        library.screen.backgroundWork = nil
        NSApp.reply(toApplicationShouldTerminate:false)
        saveFailed?(error)
        return false
    }

    func inputClosed() {
        guard waitingForInput else { return }
        waitingForInput = false
        pending.leave()
    }
}

#if !PREVIEW_TEST
@main
@MainActor
private final class Preview: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let screen: Screen
    private let library: ShelfModel
    private var prototype: Bool { screen.previewBundle }
    private var appName: String { prototype ? "Tape Shelf Preview" : "Tape Shelf" }

    private init(shelf: PreviewShelf?) {
        if let shelf {
            screen = Screen(inputs:.preview(CameraPreview(backend:AVFoundationCapture())))
            library = shelf.library(for:screen)
        } else {
            screen = Screen(monitorAudio:MonitorAudio(),monitorDefaults:.standard,inputs:.all(CameraPreview(backend:AVFoundationCapture())))
            library = ShelfModel(screen:screen)
        }
        super.init()
    }

    private lazy var studio = StudioState(library:library)
    private lazy var updates = TapeUpdates(studio:studio)
    private var preparation: Task<Void,Never>?
    private var window: NSWindow?
    private let readingMenu = ReadingMenu()
    private lazy var studioMenu = StudioMenu(studio)
    private var fullItem: NSMenuItem?
    private var pinned = false
    private var transitioning = false
    private var timer: Timer?
    private let quit = StudioQuit()
    private var closing: Bool { quit.closing }
    private lazy var input = CaptureCoordinator(screen:screen)

    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let shelf: PreviewShelf?
        do {
            shelf = try PreviewShelf.forLaunch(Bundle.main.infoDictionary ?? [:])
            if args.first == "--verify-capture-prototype" {
                guard let shelf else { throw ArchiveError("Missing preview bundle settings.") }
                defer { try? FileManager.default.removeItem(at:shelf.root) }
                let owner = Preview(shelf:shelf)
                guard owner.input.selected == nil, !owner.input.working, owner.prototype,
                      !owner.screen.allowsNewRecordings, !owner.screen.allowsMovies, !owner.library.canPlanRecording,
                      owner.library.movies == shelf.media, owner.screen.destination == shelf.media else {
                    throw ArchiveError("Preview isolation check failed.")
                }
                print("PASS signed preview bundle, temporary shelf and media, no documents, updates or selected input.")
                return
            }
        } catch { print(error.localizedDescription); exit(1) }
        if args.first == "--finish-update" { guard shelf == nil else { exit(1) }; exit(UpdateInstall.finish(args)) }
        if args.first == "--verify-bundle" {
            guard shelf == nil else { exit(1) }
            do {
                let apps = try MediaTools.locate()
                let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers")
                guard apps.ffmpeg.deletingLastPathComponent().standardizedFileURL.path == helpers.standardizedFileURL.path else {
                    throw ArchiveError("Missing embedded media helpers.")
                }
                try apps.ready()
                _ = try UpdateInstall(app:Bundle.main.bundleURL)
                guard !FileManager.default.fileExists(atPath:helpers.appendingPathComponent("gh").path) else {
                    throw ArchiveError("Unexpected GitHub CLI in the public app.")
                }
                for scene in ArchivePainting.allCases {
                    guard let image = scene.image, image.isValid, image.size.width >= 880 else {
                        throw ArchiveError("Missing or unusable Tape Shelf artwork.")
                    }
                }
                for cue in TubeSound.Cue.allCases {
                    guard let effect = cue.load(), effect.duration > 0 else {
                        throw ArchiveError("Missing or unusable CRT sound effect.")
                    }
                }
                print("PASS embedded FFV1, PCM and FFprobe preflight. USB was not opened.")
                return
            } catch { print(error.localizedDescription); exit(1) }
        }
        // A running app holds a shared lock. Failure to create the lock
        // disables installation, never normal capture on a read-only Mac.
        let installLock: Int32?
        do { installLock = try shelf == nil ? UpdateInstall.acquire(exclusive:false) : nil }
        catch UpdateInstall.LockState.installing {
            let alert = NSAlert()
            alert.messageText = "Tape Shelf is updating"
            alert.informativeText = "Give it a moment, then open Tape Shelf again."
            alert.runModal()
            return
        } catch { installLock = nil }
        defer { if let installLock { close(installLock) } }
        let app = NSApplication.shared
        app.appearance = NSAppearance(named:.darkAqua)
        let owner = Preview(shelf:shelf)
        if !owner.prototype { owner.updates.holdsLock = installLock != nil }
        app.setActivationPolicy(.regular)
        app.delegate = owner
        withExtendedLifetime(owner) { app.run() }
    }

    private var launchDocuments = [URL]()
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !prototype else { return }
        guard window != nil else { launchDocuments.append(contentsOf:urls); return }
        navigate(.archive)
        guard studio.page == .archive, window?.attachedSheet == nil else {
            screen.notice = "Finish the open dialog before opening a recording."
            return
        }
        for file in urls { library.openProject(file) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        studio.restoreLayout(from:.standard)
        library.live = { [weak self] in self?.showViewfinder() }
        screen.showShelf = { [weak self] folder in self?.openShelf(folder) }
        screen.showGuide = { [weak self] in self?.showTapeGuide() }
        screen.shelfUpdate = { [weak self] folder,copy in self?.library.receive(folder,copy:copy) }
        screen.startedIn = { [weak self] folder in self?.library.remember(folder) }
        screen.beforeRecording = { [weak self] in self?.library.player.captureChanged(true) }
        screen.quitWhenSaved = { NSApp.terminate(nil) }
        quit.saveFailed = { [weak self] reason in
            DispatchQueue.main.async {
                guard let self else { return }
                self.input.cancelShutdown()
                if !self.prototype { self.updates.cancelQuit() }
                guard let panel = self.window else { return }
                self.showSaveFailure(reason,in:panel)
            }
        }
        let frame = NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1160,height:840)
        let size = NSSize(width:min(1140,frame.width-36),height:min(805,frame.height-54))
        let panel = StudioWindow(contentRect:NSRect(origin:.zero,size:size),
                                 styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        panel.studio = studio
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.title = appName
        panel.collectionBehavior.insert(.fullScreenPrimary)
        screen.toggleFullScreen = { [weak self] in self?.togglePicture() }
        panel.appearance = NSAppearance(named:.darkAqua)
        panel.contentMinSize = StudioState.minimum
        panel.contentView = NSHostingView(rootView:TapeStudio(state:studio,reconnect:{ [weak self] in
            self?.screen.devices?.refresh(retry:true)
            self?.input.connect(manual:true)
        }).tapeAppearance())
        panel.setContentSize(size)
        panel.delegate = self
        panel.center()
        panel.setFrameAutosaveName("TapeShelfStudio")
        window = panel
        let bar = NSMenu()
        let menu = NSMenu()
        menu.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if !prototype { updates.attach(to:panel,menu:menu) }
        menu.addItem(NSMenuItem.separator())
        let item = NSMenuItem()
        item.submenu = menu
        bar.addItem(item)
        studioMenu.install(in:bar,application:menu,name:appName)
        menu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        NSApp.mainMenu = bar
        let windowMenu = StudioMenu.windowMenu(in:bar,for:panel)
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle:"Show Viewfinder",action:#selector(showViewfinder),keyEquivalent:"1").target = self
        windowMenu.addItem(withTitle:"Archive",action:#selector(showArchive),keyEquivalent:"2").target = self
        windowMenu.addItem(withTitle:"Tape Guide",action:#selector(showTapeGuide),keyEquivalent:"3").target = self
        windowMenu.addItem(NSMenuItem.separator())
        let full = windowMenu.addItem(withTitle:"Enter Full Screen",action:#selector(togglePicture),keyEquivalent:"f")
        full.keyEquivalentModifierMask = [.control,.command]
        full.target = self
        fullItem = full
        let pin = windowMenu.addItem(withTitle:"Keep Tape Shelf in Front",action:#selector(togglePin(_:)),keyEquivalent:"")
        pin.target = self
        if !prototype {
            let wide = windowMenu.addItem(withTitle:"Widescreen Preview (16∶9)",action:#selector(toggleWide(_:)),keyEquivalent:"")
            wide.target = self
            wide.state = screen.wide ? .on : .off
        }
        readingMenu.add(to:windowMenu)
        studioMenu.installHelp(in:bar,guideTarget:self,guideAction:#selector(showTapeGuide))
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(wake),
            name:NSWorkspace.didWakeNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),
            name:NSWorkspace.willSleepNotification,object:nil)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [screen] _ in
            Task { @MainActor in
                if let camera = screen.camera { camera.checkAge() }
                else { screen.checkPreviewAge() }
            }
        }
        input.start()
        library.boot()
        if !launchDocuments.isEmpty {
            application(NSApp,open:launchDocuments)
            launchDocuments.removeAll()
        }
    }

    // Let launch, device startup and the initial shelf read go first. Split
    // the two one-time layouts across separate idle periods. Neither runs
    // while showing a real picture, transferring, editing or browsing.
    func windowDidBecomeKey(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        preparation?.cancel()
        preparation = Task { @MainActor [weak self] in
            for page in [StudioPage.archive,.guide] {
                do { try await Task.sleep(for:.milliseconds(950)) } catch { return }
                guard let self, let panel = self.window, panel.isKeyWindow,
                      panel.occlusionState.contains(.visible), panel.attachedSheet == nil,
                      !panel.inLiveResize, !self.transitioning, !self.closing,
                      NSEvent.pressedMouseButtons == 0 else { return }
                if let event = NSApp.currentEvent, event.window === panel,
                   ProcessInfo.processInfo.systemUptime-event.timestamp < 0.6 { return }
                self.studio.prepareWhenIdle(page)
            }
        }
    }

    @objc private func togglePicture() {
        guard let window, !transitioning, window.attachedSheet == nil else { return }
        window.toggleFullScreen(nil)
    }
    private func mode(_ full: Bool, changing: Bool) {
        transitioning = changing
        window?.level = pinned && !full && !changing ? .floating : .normal
        screen.fullScreen = full
        studio.fullScreen = full
        fullItem?.title = full ? "Exit Full Screen" : "Enter Full Screen"
    }
    func windowWillEnterFullScreen(_ note: Notification) {
        if note.object as? NSWindow === window { mode(true,changing:true) }
    }
    func windowDidEnterFullScreen(_ note: Notification) {
        if note.object as? NSWindow === window { mode(true,changing:false) }
    }
    func windowWillExitFullScreen(_ note: Notification) {
        if note.object as? NSWindow === window { transitioning = true }
    }
    func windowDidExitFullScreen(_ note: Notification) {
        if note.object as? NSWindow === window { mode(false,changing:false) }
    }
    func windowDidFailToEnterFullScreen(_ sender: NSWindow) {
        if sender === window { mode(false,changing:false) }
    }
    func windowDidFailToExitFullScreen(_ sender: NSWindow) {
        if sender === window { mode(true,changing:false) }
    }
    @objc private func toggleWide(_ sender: NSMenuItem) {
        if screen.airPreparing || library.player.onTV {
            screen.notice = "Stop AirPlay before changing the aspect ratio."
            return
        }
        screen.wide.toggle()
        sender.state = screen.wide ? .on : .off
    }

    @objc private func showArchive() { openShelf(nil) }

    private func navigate(_ page: StudioPage, resumeReview: Bool = true) {
        guard let window, window.attachedSheet == nil, !transitioning,
              studio.select(page,resumeReview:resumeReview) else { return }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func showTapeGuide() { navigate(.guide) }

    private func openShelf(_ folder: URL?) {
        // An explicit recording takes precedence over the last review.
        navigate(.archive,resumeReview:folder == nil)
        guard studio.page == .archive, let folder else { return }
        library.receive(folder,open:true)
    }
    @objc private func sleeping(_ notification: Notification) {
        screen.air.stop(message:"AirPlay stopped when the Mac went to sleep.")
        if screen.watchingReplay { screen.replay.pause() }
        library.player.pause()
        library.player.stopTV()
        if let camera = screen.camera { camera.sleep() }
        else { screen.systemWillSleep() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if !closing { screen.devices?.refresh() }
    }

    @objc private func wake(_ notification: Notification) {
        guard !closing else { return }
        screen.devices?.refresh(retry:true)
        guard screen.camera == nil, !input.working else { return }
        input.connect()
    }

    @objc private func showViewfinder() { navigate(.live) }
    @objc private func togglePin(_ sender: NSMenuItem) {
        guard let window else { return }
        pinned.toggle()
        if !screen.fullScreen && !transitioning { window.level = pinned ? .floating : .normal }
        sender.state = pinned ? .on : .off
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        navigate(studio.page)
        return true
    }
    private func showSaveFailure(_ reason: String, in panel: NSWindow) {
        panel.deminiaturize(nil)
        panel.makeKeyAndOrderFront(nil)
        guard panel.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Tape Shelf couldn’t save your changes"
        alert.informativeText = reason + " Your work is still open."
        alert.addButton(withTitle:"Keep Editing")
        alert.addButton(withTitle:"Try Again and Quit")
        alert.beginSheetModal(for:panel) { response in
            if response == .alertSecondButtonReturn { StudioQuit.nextTurn { NSApp.terminate(nil) } }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if screen.fullScreen { togglePicture() }
        else if screen.savingMovie {
            showViewfinder()
            screen.confirmMovieStop = true
        } else if screen.hasCapture {
            showViewfinder()
            screen.requestStop()
        } else if screen.mayQuit(), library.reviewDraft.desk.saveName(library) {
            library.player.pause()
            library.player.stopTV()
            if library.persist() { sender.miniaturize(nil) }
            else if let reason = library.notice { showSaveFailure(reason,in:sender) }
        }
        return false
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A sheet may own unsaved text, a mark, or an unconfirmed cut.
        // Return to that sheet instead of dismissing the unfinished edit.
        if !closing, let sheet = window?.attachedSheet {
            window?.deminiaturize(nil)
            sheet.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        if !quit.closing {
            let eligible = !prototype && updates.mayInstallOnQuit
            quit.afterDrain = { [weak self] in
                self?.studio.saveLayout(to:.standard)
                if let self, !self.prototype { self.updates.finishQuit(eligible:eligible) }
            }
        }
        let reply = quit.request(library,input:input) { [self] in
            preparation?.cancel()
            screen.air.stop(restoreSound:false)
            if screen.watchingReplay { screen.replay.leave(stopTV:true) }
            library.player.clear()
        }
        if !prototype {
            if reply == .terminateLater { updates.closing() }
            else if reply == .terminateCancel { updates.cancelQuit() }
        }
        return reply
    }
}
#endif
