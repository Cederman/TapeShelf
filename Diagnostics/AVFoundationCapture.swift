// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import AppKit
import CoreAudio

private extension CameraMedia {
    var type: AVMediaType { self == .video ? .video : .audio }
}

@MainActor final class AVFoundationCapture: CameraBackend {
    private let discovery = DispatchQueue(label:"capture.discovery",qos:.userInitiated)
    private var observers = [NSObjectProtocol]()

    func watch(_ changed: (() -> Void)?) {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        guard let changed else { return }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName:name,object:nil,queue:.main) { _ in
                changed()
            })
        }
    }

    func access(_ media: CameraMedia) -> CameraAccess {
        switch AVCaptureDevice.authorizationStatus(for:media.type) {
        case .authorized: .allowed
        case .notDetermined: .unknown
        case .denied: .denied
        default: .restricted
        }
    }

    func authorize(_ media: CameraMedia, completion: @escaping () -> Void) {
        AVCaptureDevice.requestAccess(for:media.type) { _ in DispatchQueue.main.async { completion() } }
    }

    func showSettings(_ media: CameraMedia) {
        let pane = media == .video ? "Camera" : "Microphone"
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_"+pane) {
            NSWorkspace.shared.open(url)
        }
    }

    func discover(_ completion: @escaping ([CaptureSource]) -> Void) {
        discovery.async {
            let session = AVCaptureDevice.DiscoverySession(
                deviceTypes:[.external,.microphone,.builtInWideAngleCamera,.continuityCamera,.deskViewCamera],
                mediaType:nil,position:.unspecified)
            let devices = session.devices.filter(\.isConnected)
            func id(_ device: AVCaptureDevice) -> CaptureSource.ID {
                CaptureSource.ID(backend:.avFoundation,key:device.uniqueID)
            }
            let microphones = Set(devices.filter { $0.hasMediaType(.audio) }.map(id))
            let sources = devices.compactMap { device -> CaptureSource? in
                var capabilities = Set<CaptureSource.Capability>()
                if device.hasMediaType(.video) || device.hasMediaType(.muxed) { capabilities.insert(.video) }
                if microphones.contains(id(device)) || device.hasMediaType(.muxed) { capabilities.insert(.audio) }
                guard !capabilities.isEmpty else { return nil }
                let builtIn = device.deviceType == .builtInWideAngleCamera ||
                    device.transportType == Int32(kAudioDeviceTransportTypeBuiltIn)
                var source = CaptureSource(id:id(device),name:device.localizedName,capabilities:capabilities,builtIn:builtIn)
                if capabilities.contains(.video) {
                    let linked = device.linkedDevices.map(id).filter(microphones.contains)
                    if capabilities.contains(.audio) { source.associatedAudio = source.id }
                    else if linked.count == 1 { source.associatedAudio = linked.first }
                }
                return source
            }.sorted {
                if $0.builtIn != $1.builtIn { return !$0.builtIn }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            DispatchQueue.main.async { completion(sources) }
        }
    }

    func open(_ request: CaptureRequest, output: CaptureOutput,
              completion: @escaping (Result<any CaptureConnection,CaptureEnd>) -> Void) {
        guard request.video.backend == .avFoundation, request.connector == nil, request.audio != .adapter,
              access(.video) == .allowed else { completion(.failure(.unavailable)); return }
        let connection = CameraConnection(output)
        completion(.success(connection))
        connection.start()
    }
}

@MainActor private final class CameraConnection: CaptureConnection {
    private let worker: CameraWorker
    private var pending = [(CaptureEnd) -> Void]()
    private var result: CaptureEnd?

    init(_ output: CaptureOutput) { worker = CameraWorker(output) }

    func start() {
        guard pending.isEmpty, result == nil else { return }
        worker.start()
    }

    func stop(_ completion: @escaping (CaptureEnd) -> Void) {
        if let result { completion(result); return }
        pending.append(completion)
        guard pending.count == 1 else { return }
        worker.stop { [self] reason in
            result = reason
            let callbacks = pending
            pending.removeAll()
            callbacks.forEach { $0(reason) }
        }
    }
}

// Configuration, startRunning and stopRunning all run on the same queue.
// The delegate owns a different serial queue and never waits on the UI.
private final class CameraWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label:"capture.session",qos:.userInitiated)
    private let output: CaptureOutput
    private let samples: CameraSamples
    private var session: AVCaptureSession?
    private var observers = [NSObjectProtocol]()

    init(_ output: CaptureOutput) {
        self.output = output
        samples = CameraSamples(output)
    }

    func start() {
        queue.async { [self] in
            guard !output.screen.awaitingTransport else { return }
            do { try configure() }
            catch { output.fail(.unavailable) }
        }
    }

    private func configure() throws {
        let request = output.request
        guard AVCaptureDevice.authorizationStatus(for:.video) == .authorized,
              let device = AVCaptureDevice(uniqueID:request.video.key), device.isConnected,
              device.hasMediaType(.video) || device.hasMediaType(.muxed) else { throw CaptureEnd.unavailable }
        let session = AVCaptureSession()
        self.session = session
        let input = try AVCaptureDeviceInput(device:device)
        let video = AVCaptureVideoDataOutput()
        // macOS has no preview-sized output switches. Request native
        // samples without a size override and inspect every delivered buffer.
        video.videoSettings = [:]
        video.alwaysDiscardsLateVideoFrames = true
        session.beginConfiguration()
        guard session.canAddInput(input) else { session.commitConfiguration(); throw CaptureEnd.unavailable }
        session.addInput(input)
        guard session.canAddOutput(video) else { session.commitConfiguration(); throw CaptureEnd.unavailable }
        session.addOutput(video)
        video.setSampleBufferDelegate(samples,queue:samples.queue)
        var microphone: AVCaptureDevice?
        if case .endpoint(let id) = request.audio {
            microphone = addAudio(id,video:device,session:session)
        }
        session.commitConfiguration()
        guard video.connection(with:.video) != nil else { throw CaptureEnd.unavailable }

        if let duration = request.frameDuration {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let ranges = device.activeFormat.videoSupportedFrameRateRanges.map { ($0.minFrameDuration,$0.maxFrameDuration) }
            guard let interval = CameraConfiguration.validate(duration,ranges:ranges) else { throw CaptureEnd.unavailable }
            device.activeVideoMinFrameDuration = interval
            device.activeVideoMaxFrameDuration = interval
        }
        observe(session,device:device)
        guard !output.screen.awaitingTransport else { return }
        session.startRunning()
        guard session.isRunning else { throw CaptureEnd.unavailable }
        let info = CameraConfiguration(request:request,video:device,audio:microphone,clock:session.synchronizationClock)
        samples.queue.async { [samples] in samples.configure(info) }
        DispatchQueue.main.async { [output] in output.withCamera { $0.configured(info) } }
    }

    private func addAudio(_ id: CaptureSource.ID, video: AVCaptureDevice, session: AVCaptureSession) -> AVCaptureDevice? {
        guard id.backend == .avFoundation, AVCaptureDevice.authorizationStatus(for:.audio) == .authorized,
              let device = AVCaptureDevice(uniqueID:id.key), device.isConnected,
              device.hasMediaType(.audio) || device.hasMediaType(.muxed) else { return nil }
        var separate: AVCaptureDeviceInput?
        if video.uniqueID != device.uniqueID {
            guard let input = try? AVCaptureDeviceInput(device:device), session.canAddInput(input) else { return nil }
            session.addInput(input)
            separate = input
        }
        // Connect only the selected audio port. A muxed video input may
        // expose its own microphone even when the user chose another one.
        let audio = AVCaptureAudioDataOutput()
        audio.audioSettings = nil
        guard let selected = session.inputs.compactMap({ $0 as? AVCaptureDeviceInput }).first(where:{ $0.device.uniqueID == id.key }),
              let port = selected.ports.first(where:{ $0.mediaType == .audio }), session.canAddOutput(audio) else {
            if let separate { session.removeInput(separate) }
            return nil
        }
        session.addOutputWithNoConnections(audio)
        let connection = AVCaptureConnection(inputPorts:[port],output:audio)
        guard session.canAddConnection(connection) else {
            session.removeOutput(audio)
            if let separate { session.removeInput(separate) }
            return nil
        }
        session.addConnection(connection)
        audio.setSampleBufferDelegate(samples,queue:samples.queue)
        return device
    }

    private func observe(_ session: AVCaptureSession, device: AVCaptureDevice) {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName:AVCaptureDevice.wasDisconnectedNotification,object:device,queue:nil) { [output] _ in
            output.fail(.disconnected)
        })
        observers.append(center.addObserver(forName:AVCaptureSession.runtimeErrorNotification,object:session,queue:nil) { [output] _ in
            output.fail(.runtimeError)
        })
        let interruptions = [(AVCaptureSession.wasInterruptedNotification,true),(AVCaptureSession.interruptionEndedNotification,false)]
        for (name,paused) in interruptions {
            observers.append(center.addObserver(forName:name,object:session,queue:nil) { [samples] _ in
                samples.queue.async { samples.interrupt(paused) }
            })
        }
    }

    func stop(_ completion: @escaping @MainActor (CaptureEnd) -> Void) {
        queue.async { [self] in
            let result = autoreleasepool { releaseSession() }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func releaseSession() -> CaptureEnd {
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
        guard let session else { return .stopped }
        for output in session.outputs {
            (output as? AVCaptureVideoDataOutput)?.setSampleBufferDelegate(nil,queue:nil)
            (output as? AVCaptureAudioDataOutput)?.setSampleBufferDelegate(nil,queue:nil)
        }
        session.stopRunning()
        samples.queue.sync { samples.finish() }
        guard !session.isRunning else { return .unsafe }
        session.beginConfiguration()
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        session.commitConfiguration()
        self.session = nil
        return .stopped
    }
}
