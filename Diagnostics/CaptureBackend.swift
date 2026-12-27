// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

struct CaptureSource: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        enum Backend: Sendable { case elgato, avFoundation }
        let backend: Backend
        let key: String
    }
    enum Capability: Sendable { case video, audio, palSockets, decoder, recordPAL, liveStills, liveTV }
    let id: ID
    let name: String
    let capabilities: Set<Capability>
    var usb: CaptureHardware?
    var builtIn = false
    var associatedAudio: ID?

    // libevc selects by family. A revision or an enumeration index cannot
    // distinguish two units with the same VID and PID.
    static let elgato = Self(id:ID(backend:.elgato,key:CaptureHardware.evc.usbID),
        name:CaptureHardware.evc.name,capabilities:[.video,.audio,.palSockets,.decoder,.recordPAL,.liveStills,.liveTV],
        usb:.evc)
}

struct CaptureRequest: Equatable, Sendable {
    enum Audio: Equatable, Sendable { case adapter, endpoint(CaptureSource.ID), none }
    let video: CaptureSource.ID
    let connector: PALConnector?
    let audio: Audio
    var frameDuration: DeliveredFormat.Ratio?

    static func elgato(_ connector: PALConnector) -> Self {
        Self(video:CaptureSource.elgato.id,connector:connector,audio:.adapter)
    }
}

// CaptureFormat in Recorder/CaptureLog.swift is part of the on-disk PAL
// schema. Keep negotiated input and preview metadata out of that schema.
struct DeliveredFormat: Equatable, Sendable {
    struct Ratio: Equatable, Sendable {
        let numerator: Int
        let denominator: Int
        init(_ numerator: Int, _ denominator: Int) {
            self.numerator = numerator
            self.denominator = denominator
        }
    }
    struct Video: Equatable, Sendable {
        enum Fields: String, Sendable {
            case unknown, progressive, interlaced, topFirst, bottomFirst, topFirstAssumed
        }
        let width, height: Int
        let pixelFormat: String
        let cadence: Ratio?
        let fields: Fields
        let sampleAspect: Ratio?
        let colour: String?
    }
    struct Audio: Equatable, Sendable {
        let rate: Double
        let channels: Int
        let layout: String?
        let encoding: String
    }
    enum Clock: Sendable { case monotonicArrivalEnd, sessionPresentation }
    let clock: Clock
    var video: Video?
    var audio: Audio?

    static let elgatoPAL = Self(clock:.monotonicArrivalEnd,
        video:Video(width:720,height:576,pixelFormat:"UYVY",cadence:Ratio(25,1),fields:.topFirstAssumed,
                    sampleAspect:Ratio(16,15),colour:"BT.601"),
        audio:Audio(rate:48_000,channels:2,layout:"Left, right",encoding:"Interleaved PCM S16LE"))
}

enum CaptureEnd: Int32, Error, Sendable {
    case stopped, unavailable, lost, unsafe, switched, disconnected, runtimeError

    static func elgato(_ code: Int32, switching: Bool) -> Self {
        if code == 0 && switching { return .switched }
        guard (0...4).contains(code) else { return .unsafe }
        return Self(rawValue:code) ?? .unsafe
    }
}

@MainActor protocol CaptureConnection: AnyObject {
    // Every caller gets the same result after the last callback and release.
    // An unsafe release forbids another open in this process.
    func stop(_ completion: @escaping (CaptureEnd) -> Void)
}

@MainActor protocol CaptureBackend {
    func discover(_ completion: @escaping ([CaptureSource]) -> Void)
    // A successful open hands back ownership, even if the request has since
    // been cancelled. Only the output reports when media actually starts.
    func open(_ request: CaptureRequest, output: CaptureOutput,
              completion: @escaping (Result<any CaptureConnection,CaptureEnd>) -> Void)
}

// One callback target per open. The generation comes from the attempt,
// never from the route that happens to be visible when a callback arrives.
final class CaptureOutput: @unchecked Sendable {
    let id: UInt64
    let request: CaptureRequest
    let screen: Screen
    private let ended: @MainActor (CaptureEnd) -> Void
    private var format: DeliveredFormat?
    var movieFormat = CameraMovie.Format()

    @MainActor init(_ screen: Screen, request: CaptureRequest, ended: @escaping @MainActor (CaptureEnd) -> Void) {
        self.id = screen.sessionID
        self.request = request
        self.screen = screen
        self.ended = ended
    }

    func report(_ value: DeliveredFormat) {
        screen.withInput(id) { _ in format = value }
    }

    func fail(_ reason: CaptureEnd) {
        guard screen.endInput(id,lost:pal && reason == .lost) else { return }
        DispatchQueue.main.async { [self] in ended(reason) }
    }

    @MainActor func withCamera(_ deliver: (CameraPreview) -> Void) {
        guard request.video.backend == .avFoundation, let camera = screen.camera,
              screen.sessionID == id, !screen.awaitingTransport else { return }
        deliver(camera)
    }
}

// Only libevc produces these borrowed buffers. Writer, preview, sound and
// AirPlay copy or reuse owned data before returning to the USB callback.
extension CaptureOutput: MonitorDisplay {
    private var pal: Bool {
        guard let connector = request.connector else { return false }
        return request == .elgato(connector)
    }
    var changingRoute: Bool { screen.changingRoute }
    var wantsTiming: Bool { pal && CaptureSource.elgato.capabilities.contains(.decoder) }
    func connected(_ hardware: CaptureHardware) {
        guard pal else { return }
        report(.elgatoPAL)
        screen.withInput(id) { _ in screen.connected(hardware) }
    }
    func inputLost() { fail(.lost) }

    func archive(video: Bool, time: UInt64, bytes: UnsafeRawPointer, length: Int, intact: Bool) {
        screen.withInput(id) { writer in
            guard pal, format == .elgatoPAL, video ? length == PALTransport.videoSize : length > 0 && length%4 == 0 else { return }
            screen.deliverPAL(video:video,arrivalEndNS:time,bytes:bytes,length:length,intact:intact,writer:writer)
        }
    }
    func submit(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, time: UInt64?) {
        screen.withInput(id) { writer in
            guard pal, format == .elgatoPAL, width == 720, height == 576, writer?.canRender != false else { return }
            screen.enqueuePreview(pixels,width:width,height:height,time:time)
        }
    }
    func listen(_ pcm: UnsafePointer<Int16>, frames: Int, first: Bool) {
        screen.withInput(id) { _ in
            guard pal, format == .elgatoPAL else { return }
            screen.listen(pcm,frames:frames,first:first)
        }
    }
    func signal(_ state: SignalState) {
        screen.withInput(id) { _ in if pal { screen.signal(state) } }
    }
    func summary(_ snapshot: MonitorSnapshot) {
        screen.withInput(id) { writer in
            if pal, format == .elgatoPAL { screen.receiveSummary(snapshot,writer:writer) }
        }
    }
    func nextPictureChange() -> PictureValues? {
        screen.withInput(id) { _ in wantsTiming ? screen.nextPictureChange() : nil } ?? nil
    }
    func nextTimingChange() -> Bool? {
        screen.withInput(id) { _ in wantsTiming ? screen.nextTimingChange() : nil } ?? nil
    }
    func pictureResult(_ settings: PictureValues?, error: String?) {
        screen.withInput(id) { _ in if wantsTiming { screen.pictureResult(settings,error:error) } }
    }
    func timingResult(_ result: DecoderTiming) {
        screen.withInput(id) { _ in if wantsTiming { screen.timingResult(result) } }
    }
}

struct ElgatoBackend: CaptureBackend {
    func discover(_ completion: @escaping ([CaptureSource]) -> Void) {
        DispatchQueue.global(qos:.userInitiated).async {
            let count = CaptureDeviceArrival.elgatoCount()
            DispatchQueue.main.async { completion(count == 1 ? [.elgato] : []) }
        }
    }

    func open(_ request: CaptureRequest, output: CaptureOutput,
              completion: @escaping (Result<any CaptureConnection,CaptureEnd>) -> Void) {
        guard let connector = request.connector, request == .elgato(connector) else {
            completion(.failure(.unavailable))
            return
        }
        discover { sources in
            guard !sources.isEmpty, !output.screen.awaitingTransport else {
                completion(.failure(.unavailable))
                return
            }
            let connection = ElgatoConnection()
            completion(.success(connection))
            connection.start(connector,output:output)
        }
    }
}

@MainActor private final class ElgatoConnection: CaptureConnection {
    private let signal = DispatchSemaphore(value:0)
    private var waiters = [(CaptureEnd) -> Void]()
    private var result: CaptureEnd?

    func start(_ connector: PALConnector, output: CaptureOutput) {
        DispatchQueue.global(qos:.userInitiated).async { [signal] in
            // Synchronous control transfers in evc_start can deliver data
            // before the driver returns its connected notification.
            output.report(.elgatoPAL)
            let code = run(input:connector.driver,mode:"pal",duration:nil,display:output,stop:signal)
            // run has now executed its deferred evc_close, including on a
            // startup failure. Loss was signalled before the drain began.
            let reason = CaptureEnd.elgato(code,switching:output.changingRoute)
            output.fail(reason)
            DispatchQueue.main.async { [self] in
                result = reason
                let pending = waiters
                waiters.removeAll()
                for reply in pending { reply(reason) }
            }
        }
    }

    func stop(_ completion: @escaping (CaptureEnd) -> Void) {
        if let result { completion(result); return }
        waiters.append(completion)
        if waiters.count == 1 { signal.signal() }
    }
}

// A pending open owns the slot until it fails or its connection releases
// the device. Retiring media admission never retires that obligation.
@MainActor final class CaptureCoordinator {
    private final class Attempt {
        let output: CaptureOutput
        var connection: (any CaptureConnection)?
        var end: CaptureEnd?
        var stopping = false
        init(_ output: CaptureOutput) { self.output = output }
    }

    private let screen: Screen
    private let backend: any CaptureBackend
    private var active: Attempt?
    private var retry = ReconnectPolicy()
    private var arrival: CaptureDeviceArrival?
    private var closing = false
    private var drained = [() -> Void]()
    private(set) var selected: CaptureRequest?
    private var reopenSource = false
    var working: Bool { active != nil }
    var previewBundle: Bool { screen.previewBundle }
    var movie: CameraMovieStatus? { screen.movie }
    var cameraOutput: CaptureOutput? {
        guard !closing, let active, active.end == nil, active.connection != nil,
              active.output.request.video.backend == .avFoundation,
              active.output.request == screen.camera?.request else { return nil }
        return active.output
    }

    convenience init(screen: Screen) {
        self.init(screen:screen,backend:ElgatoBackend())
    }

    init(screen: Screen, backend: any CaptureBackend) {
        self.screen = screen
        self.backend = backend
        if screen.camera == nil { selected = .elgato(screen.connector) }
        screen.input = self
    }

    func start() {
        screen.devices?.start(self)
        guard screen.camera == nil else { return }
        arrival = CaptureDeviceArrival { [weak self] in
            DispatchQueue.main.asyncAfter(deadline:.now()+0.22) { [weak self] in
                guard let self, self.screen.camera == nil, self.screen.hardware == nil,
                      self.screen.interruption != nil || self.screen.deviceRetry else { return }
                self.connect(arrival:true)
            }
        }
        connect()
    }

    func connect(manual: Bool = false, arrival: Bool = false) {
        guard !closing, !screen.unsafeRetry, let selected else { return }
        if working {
            if (manual || arrival) && screen.hardware == nil {
                retry.queueCheck(manual:manual)
                if manual { screen.probe = .checking }
            }
            return
        }
        let token = retry.start()
        if manual { screen.probe = .checking }
        screen.reconnectHint = nil
        screen.beginSession(rechecking:screen.interruption != nil)
        let output = CaptureOutput(screen,request:selected) { [weak self] reason in
            guard let self, self.retry.token == token, let attempt = self.active else { return }
            self.stop(attempt,reason:reason)
        }
        let attempt = Attempt(output)
        active = attempt
        let driver: any CaptureBackend
        if let camera = screen.camera { driver = camera.backend }
        else { driver = backend }
        driver.open(selected,output:output) { [self] result in
            switch result {
            case .success(let connection):
                attempt.connection = connection
                if let reason = attempt.end { stop(attempt,reason:reason) }
            case .failure(let reason):
                released(attempt,reason:reason)
            }
        }
    }

    @discardableResult
    func select(_ request: CaptureRequest) -> Bool {
        guard screen.camera == nil, !closing, !screen.inputSelectionLocked, !screen.routing, !screen.awaitingTransport,
              let attempt = active, attempt.end == nil, let connector = request.connector,
              request == .elgato(connector), request != selected,
              screen.readyForInput || screen.scan != nil else { return false }
        guard screen.endInput(attempt.output.id,lost:false) else { return false }
        screen.prepareRoute(to:connector)
        stop(attempt,reason:.switched)
        return true
    }

    // A picker change must pass the same checks as a socket change. Device
    // removal and permission revocation still have to stop an existing stream.
    func chooseCamera(video: CaptureSource?, audio: CaptureSource?) {
        guard !closing, screen.canChooseSource, let camera = screen.devices,
              camera.canChoose(video:video,audio:audio) else { return }
        if screen.camera == nil {
            if let active { screen.endInput(active.output.id,lost:false) }
            screen.showCamera(true)
        }
        screen.movie = nil
        camera.choose(video:video,audio:audio)
    }

    func chooseElgato() {
        guard !closing, !screen.previewBundle, screen.canChooseSource, let camera = screen.camera else { return }
        if let active { screen.endInput(active.output.id,lost:false) }
        camera.clearChoice()
        screen.showCamera(false)
        selected = .elgato(screen.connector)
        restartSource()
    }

    func updateCamera(retry: Bool) {
        guard !closing, !screen.unsafeRetry, let camera = screen.camera,
              retry || selected != camera.request else { return }
        selected = camera.request
        if let active { screen.endInput(active.output.id,lost:false) }
        camera.reset()
        restartSource()
    }

    private func restartSource() {
        if let active {
            reopenSource = true
            stop(active,reason:.switched)
        } else { connect() }
    }

    private func stop(_ attempt: Attempt, reason: CaptureEnd) {
        guard active === attempt, !attempt.stopping else { return }
        if attempt.end == nil {
            attempt.end = reason
            if !closing && reason != .switched { screen.camera?.failed(reason) }
        }
        screen.endInput(attempt.output.id,lost:reason == .lost)
        guard let connection = attempt.connection else { return }
        attempt.stopping = true
        connection.stop { [self] result in
            released(attempt,reason:result == .stopped ? attempt.end ?? .stopped : result)
        }
    }

    private func released(_ attempt: Attempt, reason: CaptureEnd) {
        guard active === attempt else { return }
        screen.endInput(attempt.output.id,lost:reason == .lost)
        active = nil
        if reason == .unsafe { screen.unsafeRetry = true }
        let reopen = reopenSource
        reopenSource = false
        if reopen && !closing && reason != .unsafe { connect(); return }
        if let camera = screen.camera {
            if closing { finishShutdown() }
            else {
                if attempt.end != reason { camera.failed(reason) }
                camera.refresh(retry:reason == .disconnected)
            }
            return
        }
        let code = reason.rawValue
        if closing {
            if screen.routing { _ = screen.readyToReopen(code:code) }
            if screen.releasingInput || reason == .unsafe { _ = screen.inputClosed(code) }
            finishShutdown()
            return
        }
        if screen.readyToReopen(code:code) {
            selected = .elgato(screen.connector)
            connect()
            return
        }
        let releasing = screen.releasingInput
        let healthy = screen.inputClosed(code)
        if let manual = retry.takeCheck(code:code,healthy:healthy && !releasing) {
            connect(manual:manual)
            return
        }
        guard let delay = retry.delay(code:code,healthy:healthy) else { return }
        let token = retry.token
        screen.reconnectHint = "Checking automatically every \(delay) seconds."
        DispatchQueue.main.asyncAfter(deadline:.now()+Double(delay)) { [weak self] in
            guard let self, self.screen.camera == nil, self.retry.token == token else { return }
            self.connect()
        }
    }

    func prepareForQuit() { closing = true }

    func shutdown(_ completion: @escaping () -> Void) {
        closing = true
        arrival = nil
        screen.devices?.stop()
        drained.append(completion)
        if let active { stop(active,reason:.stopped) }
        else { finishShutdown() }
    }

    private func finishShutdown() {
        screen.endMonitorInput()
        let callbacks = drained
        drained.removeAll()
        for callback in callbacks { callback() }
    }

    func cancelShutdown() {
        guard closing else { return }
        closing = false
        if !working { start() }
        else { screen.devices?.refresh() }
    }
}
