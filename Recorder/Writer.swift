// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin
import Synchronization

struct FrameLocation: Sendable {
    let host: UInt64
    let part, frame, time: Int
    let damaged: Bool
}

// The USB thread never acquires a playback lock. A queue spike revokes
// optional readers immediately, even before the next progress notification.
final class RecordingPriority: Sendable {
    private let pausedUntil = Atomic<UInt64>(0)
    func protect() {
        pausedUntil.store(DispatchTime.now().uptimeNanoseconds + 5_000_000_000,ordering:.relaxed)
    }
    var available: Bool { DispatchTime.now().uptimeNanoseconds >= pausedUntil.load(ordering:.relaxed) }
}

// A copy-on-write list of completed parts and the last complete packet of
// the open part. These values travel on the existing progress callback.
struct RecordedMedia: Sendable {
    let id: UUID
    let folder: URL
    let sealed: [SegmentInfo]
    let current: SegmentInfo?
    let priority: RecordingPriority
    let growing: Bool
    var final = false
    var lastVideoMS: Int?
    var end: Int { max(sealed.last?.endMS ?? 0,current?.endMS ?? 0) }
}

struct CaptureProgress: Sendable {
    enum Phase: String, Sendable {
        case preparing = "Preparing"
        case armed = "Armed"
        case disarmed = "Disarmed"
        case writing = "Recording"
        case paused = "Paused"
        case interrupted = "Waiting for input"
        case finishing = "Checking files"
        case verified = "Verified"
        case review = "Saved with issues"
        case failed = "Needs attention"
    }
    var phase: Phase = .preparing
    var folder: URL?
    var receivedMS = 0
    var verifiedMS = 0
    var video = 0
    var audio = 0
    var warning: String?
    var checked = 0
    var moments = 0
    var uncertainMark = false
    var remainingSeconds: Int?
    var estimatedSeconds: Int?
    var storage: StorageBudget?
    var blockedForSpace = false
    var stoppedForSpace = false
    var stopReason: String?
    static let timeLimitReason = "Selected time limit reached."
    static let videoLossReason = "Ended after sustained video loss. The timer ignored sound. Check for later scenes and stop the player."
    static let manualReason = "Finished manually."
    static let idleReason = "Ended after sustained idle video and low sound. Check for later scenes and stop the player."
    static let darkReason = "Idle timer expired after the picture went dark and both channels stayed quiet. Check for later scenes and stop the player."
    var stoppedForTime: Bool { stopReason == Self.timeLimitReason }
    var stoppedForVideoLoss: Bool { stopReason == Self.videoLossReason }
    var checkedBytes: Int64 = 0
    var checkedAudioBytes: Int64 = 0
    var checkedIndexBytes: Int64 = 0
    var checkedBytesPerMinute: Int64?
    var stagingBytes: Int64 = 0
    var lowSpace: Bool { (remainingSeconds ?? .max) < 300 }
    var pendingMS = 0
    var backlogBytes = 0
    var logEntries = 0
    var logWarning: String?
    var sceneScan: LiveChapterScan.Progress?
    // Read back and validate on the writer's I/O queue. The final UI
    // receipt does not synchronously reopen a possibly removable drive.
    var completedSession: ArchiveSession?
    var recorded: RecordedMedia?
    var done: Bool { [.disarmed,.verified,.review,.failed].contains(phase) }
}

// A raw-rate budget remains visible independently of this projection. No
// extrapolation from sparse frames, a short clip or just the sound track.
struct StorageRate {
    static let conservative: Int64 = StorageBudget.planningRate
    private var recent = [(bytes:Int64,ms:Int)]()
    static func usable(bytes: Int64, ms: Int, pictures: Int, samples: Int) -> Bool {
        (1000...600_000).contains(ms) && bytes > 0 && bytes < 100_000_000_000 &&
            pictures >= ms/42 && samples >= ms*45
    }
    mutating func record(bytes: Int64, ms: Int, pictures: Int, samples: Int) {
        guard Self.usable(bytes:bytes,ms:ms,pictures:pictures,samples:samples) else {
            recent.removeAll()
            return
        }
        recent.append((bytes,ms))
        if recent.count > 4 { recent.removeFirst() }
    }
    func estimate(_ headroom: Int64) -> Int? {
        let totalMS = recent.reduce(0) { $0 + $1.ms }
        guard recent.count >= 2, totalMS >= 29_000 else { return nil }
        let bytes = recent.reduce(Int64(0)) { $0 + $1.bytes }
        // Add 25% to recent output, and cap the benefit of unusually flat
        // material (blue screens, still titles) at twice the raw estimate.
        let rate = max(Self.conservative/2,1250*bytes/Int64(totalMS))
        return Int(max(0,headroom) / rate)
    }
}

struct WriteOptions {
    var tapeID: UUID?
    var waitForPlayback = false
    var leadInMS = 0
    var maximumMS: Int?
    var endPolicy = EndWatch.Policy.alertOnly
    var ffv1Coder = FFV1Coder.rice
    var resumeOnPlayback = false
    var segmentMS = 15_000
    // About 4.8 s of PAL and stereo PCM. Yield optional work at the
    // usual 12 MiB so the extra headroom is available for disk flushes.
    var memoryLimit = 96*1024*1024
    var busyThreshold: Int { min(memoryLimit/4,12*1024*1024) }
    var storageReserve: Int64 = StorageBudget.minimumReserve
    var space: (URL) throws -> Int64 = LocalStore.free
    var simulatedDelayUS: UInt32 = 0
    var preserveStaging = false
}

final class DiskLease {
    private let fd: Int32
    init(_ folder: URL, inspecting: Bool = false) throws {
        let path = folder.appendingPathComponent(".capture-lock")
        let handle: Int32
        if inspecting {
            let existing = open(path.path,O_CLOEXEC | O_NOFOLLOW | O_RDONLY | O_NONBLOCK)
            // Copied and older folders may have no lock file. A new writer
            // never adopts an existing folder. Do not edit the source.
            if existing < 0 && errno == ENOENT {
                handle = open(folder.path,O_CLOEXEC | O_NOFOLLOW | O_RDONLY | O_DIRECTORY)
            } else { handle = existing }
        } else {
            handle = open(path.path,O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_RDWR,0o600)
        }
        guard handle >= 0 else { throw ArchiveError("Cannot open the capture lock.") }
        guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            close(handle)
            throw ArchiveError("A writer is already using this recording.")
        }
        fd = handle
    }
    deinit { close(fd) }
}

// USB callbacks copy into a bounded queue. No file IO, hashing or encoding on
// the USB thread. All mutable archive state after admission belongs to 'io'.
// Background compression returns on that same queue before a stage is retired.
final class CaptureWriter: @unchecked Sendable {
    private let io = DispatchQueue(label:"vhs.incoming",qos:.userInitiated)
    private let encode = DispatchQueue(label:"vhs.ffv1",qos:.utility)
    private let lock = NSLock()
    private var accepting = false
    private var waiting = false
    private var suspended = false
    // A loss during a resume probe must invalidate that probe even when
    // the writer was already paused. Read and update only under lock.
    private var transportGeneration: UInt64 = 0
    private var buffer = [IncomingBlock]()
    private var bufferedBytes = 0
    private var limitStartNS: UInt64?
    private var limitBaseMS = 0
    private var limitToken: DispatchWorkItem?
    private var limitGeneration = 0
    private var queued = 0
    private var peakBacklog = 0
    private var closing = false
    private var began = false
    private let root: URL
    private let options: WriteOptions
    private let update: @Sendable (CaptureProgress) -> Void
    private var session: ArchiveSession
    private var lease: DiskLease?
    private var paths: URL?
    private var tools: MediaTools?
    private var progress = CaptureProgress()
    private let source: RecordingSource?
    // The generation and admission window are protected by lock. Both
    // timelines and all file state stay on the serial IO queue.
    private var sourceGeneration: UInt64
    private var admission = PresentationAdmission()
    private var presentation = PresentationTimeline()
    private var timeline = PacketTimeline()
    private var latestMS: Int { source == nil ? timeline.latestMS : presentation.latestMS }
    private var current: SegmentWriter?
    private var finalizing = 0
    private var ending = false
    private var failedIO = false
    private var lastSpaceMS = -1000
    private var spacePoll: DispatchSourceTimer?
    private var pendingEncodingBytes: Int64 = 0
    private var checkedLengthMS = 0
    private var hasMeasuredAll = true
    private var pendingManualJoin = false
    private var storageRate = StorageRate()
    private var lastUpdateMS = -250
    private var suspendedAt: Int?
    private var sleepInterruption = false
    private var lastTrackMS = [String:Int]()
    private var mediaFailure: String?
    private var captureLog: CaptureLog?
    private var lastFreeBytes: Int64?
    private var lastBlankState = "watching"
    private var blankEvent: Int?
    private var leadReadings = [CaptureReading]()
    private var lastFlag = [String:Int]()
    private let priority = RecordingPriority()
    private let quickScenes = CaptureScenes()
    private let sceneScan: LiveChapterScan?
    private var recentFrames = [FrameLocation]()
    private var waitingMarks = [UInt64:[Int]]()

    init(destination: URL, profile: CaptureProfile, title: String = "", options: WriteOptions = WriteOptions(),
         source: RecordingSource? = nil, generation: UInt64 = 0, sceneScan: LiveChapterScan? = LiveChapterScan(),
         update: @escaping @Sendable (CaptureProgress) -> Void) {
        root = destination
        self.source = source
        self.sceneScan = sceneScan
        sourceGeneration = generation
        session = ArchiveSession(format:source == nil ? 1 : 2,profile:profile)
        if options.ffv1Coder == .range { session.ffv1Coder = .range }
        if let tapeID = options.tapeID { session.tapeID = tapeID }
        session.requestedLimitMS = options.maximumMS
        if !title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { session.title = String(title.prefix(200)) }
        var configured = options
        configured.storageReserve = StorageBudget(free:0,reserve:options.storageReserve).reserve
        self.options = configured
        self.update = update
    }

    var recording: Bool { lock.withLock { accepting } }
    var armed: Bool { lock.withLock { waiting } }
    var canRender: Bool { lock.withLock { queued < options.busyThreshold*2 } }

    private func logFailure() {
        let issue = "Recording log incomplete. Keep the packet indexes and check the report."
        session.captureLog = captureLog?.info ?? CaptureLogInfo(sourceSessionID:session.id)
        session.captureLog?.issue = issue
        progress.logWarning = issue
        captureLog = nil
    }

    private func log(_ kind: String, at stamp: Int? = nil, through end: Int? = nil,
                     checkpoint: Bool = false, details: (inout CaptureLogEntry) -> Void = { _ in }) {
        guard let log = captureLog else { return }
        var row = CaptureLogEntry(seq:0,kind:kind,sessionID:session.id,tapeID:session.tapeID,
                                  loggedUTC:"",atMS:stamp ?? latestMS,throughMS:end)
        row.originHostNS = timeline.clock.map { String($0.origin) }
        if let excluded = timeline.clock?.pausedNS, excluded > 0 { row.pausedHostNS = String(excluded) }
        details(&row)
        do {
            try log.append(row,checkpoint:checkpoint)
            if kind == "closed" { try log.close() }
            session.captureLog = log.info
            progress.logEntries = log.info.entries
            if kind == "closed" { captureLog = nil }
        } catch { logFailure() }
    }

    private func beginLog(_ folder: URL) {
        do { captureLog = try CaptureLog(folder:folder,sessionID:session.id) }
        catch { logFailure(); return }
        log("opened",at:0,checkpoint:true) { row in
            row.appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "local-test"
            row.build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
            row.os = ProcessInfo.processInfo.operatingSystemVersionString
            row.profile = session.profile
            row.format = CaptureFormat(ffv1Coder:session.ffv1Coder)
            row.segmentMS = options.segmentMS
            row.bufferedMS = session.bufferedMS
            row.requestedLimitMS = options.maximumMS
            row.startMode = session.startedBy
            row.endCountdownSeconds = options.endPolicy.countdown
            row.smartEndSeconds = options.endPolicy.limit
            row.resumeOnPlayback = options.resumeOnPlayback
            row.queueLimitBytes = options.memoryLimit
            row.diskReserveBytes = options.storageReserve
            row.requestedLeadInMS = options.leadInMS
            row.detectionRule = "palIdleV1"
            row.freeBytes = lastFreeBytes
        }
        if options.endPolicy.videoOnly {
            log("control",at:0,checkpoint:true) { $0.reason = options.endPolicy.logReason }
        }
    }

    // Keep repeated warnings compact even when two reasons alternate on
    // every sample (e.g. no sync and blue idle). The per-second log keeps both.
    private func flagInterval(_ reason: String, track: String, code: String?, start: Int, end: Int) {
        let key = track + "\n" + reason
        if let index = lastFlag[key], let oldEnd = session.events[index].throughMS,
           start >= session.events[index].atMS, start - oldEnd <= 100 {
            session.events[index].throughMS = max(end,oldEnd)
        } else {
            lastFlag[key] = session.events.count
            session.events.append(ArchiveEvent(atMS:start,throughMS:end,track:track,reason:reason,code:code))
        }
    }

    func begin() {
        lock.withLock {
            guard !began && !closing else { return }
            began = true
            // A manual press is the start boundary. Admit immediately into
            // the existing bounded queue, behind preflight on the same IO
            // lane. No packet can reach disk if those checks fail.
            accepting = source == nil && session.profile.negotiated == nil && !options.waitForPlayback && !suspended
            if accepting { session.created = Date() }
            io.async { [self] in
                do {
                    if let source {
                        guard !source.videoID.isEmpty, !source.audioID.isEmpty, source.format == .interlaced480,
                              session.profile == .sourceTimed(source.format),
                              !options.waitForPlayback, options.leadInMS == 0, !options.resumeOnPlayback,
                              options.endPolicy == .alertOnly, options.ffv1Coder == .rice else {
                            throw ArchiveError("Check the selected source, format and manual recording settings.")
                        }
                    } else if session.profile.negotiated != nil {
                        throw ArchiveError("This format requires a source with session timestamps.")
                    }
                    var binaries = try MediaTools.locate()
                    binaries.ffv1Coder = options.ffv1Coder
                    try binaries.ready()
                    guard (0...3_000).contains(options.leadInMS),
                          options.maximumMS.map({ (40...86_400_000).contains($0) }) ?? true else {
                        throw ArchiveError("Check the selected recording duration.")
                    }
                    tools = binaries
                    if options.waitForPlayback {
                        try preflight()
                        let probe = root.appendingPathComponent("." + UUID().uuidString + ".write-test")
                        let handle = try LocalStore.writer(probe)
                        defer { try? FileManager.default.removeItem(at:probe) }
                        try handle.synchronize()
                        try handle.close()
                        let allowed = lock.withLock {
                            waiting = !closing && !suspended
                            return waiting
                        }
                        if !allowed { disarmed(); return }
                        progress.phase = .armed
                        startSpacePoll()
                        send()
                    } else { try openRecording(reason:"Manual recording") }
                } catch { abort(error) }
            }
        }
    }

    private func openRecording(reason: String) throws {
        try preflight()
        if options.waitForPlayback { session.created = Date() }
        session.startedBy = reason
        let stamp = session.created.ISO8601Format().replacingOccurrences(of:":",with:"-")
        let recording = root.appendingPathComponent("VHS " + stamp + " " + session.id.uuidString.prefix(8),isDirectory:true)
        let folder = try RecordingFolder.create(at:recording)
        session.projectLayout = 1
        lease = try DiskLease(folder)
        paths = folder
        progress.folder = folder
        session.state = "Recording"
        if let a = buffer.first, let b = buffer.last {
            session.bufferedMS = Int((max(a.hostNS,b.hostNS)-a.hostNS)/1_000_000)
        }
        try session.save(folder)
        try LocalStore.syncFolder(root)
        try checkSpace(0,starting:true)
        if source != nil {
            // The profile, time convention and first journal header must
            // survive a crash before admission opens for this source.
            session.activePart = 1
            try session.save(folder)
            current = try SegmentWriter(folder:folder,id:1,start:0,media:session.media)
        } else {
            beginLog(folder)
            try session.save(folder)
        }
        progress.phase = .writing
        lock.withLock { accepting = !closing && !suspended }
        startSpacePoll()
        scheduleLimit()
        send()
        defer { buffer.removeAll(); bufferedBytes = 0; leadReadings.removeAll() }
        for packet in buffer {
            guard !reachedLimit(packet) else { break }
            try accept(packet)
        }
        if !ending, let first = buffer.first {
            for reading in leadReadings where (UInt64(reading.endHostNS) ?? 0) > first.estimatedStart {
                recordInput(reading)
            }
        }
    }

    // While armed the optional rolling window is confined to RAM. Nothing
    // arriving before the user armed the app is eligible for the archive.
    private func remember(_ packet: IncomingBlock) {
        guard !ending else { return }
        let window = UInt64(options.leadInMS)*1_000_000
        buffer.append(packet)
        bufferedBytes += packet.payload.count
        while let a = buffer.first, packet.hostNS < a.hostNS || packet.hostNS-a.hostNS >= window ||
              buffer.count > 1_500 || bufferedBytes > 66*1024*1024 {
            bufferedBytes -= buffer.removeFirst().payload.count
        }
    }

    func trigger(manual: Bool = false) {
        lock.withLock {
            guard waiting && !closing && !suspended else { return }
            waiting = false
            // Admit new USB samples immediately behind the open on the same
            // serial queue, including while the new directory is being made.
            accepting = true
            io.async { [self] in
                guard !ending else { return }
                do { try openRecording(reason:manual ? "Manual start after arming" : "Started on sustained PAL playback evidence") }
                catch { abort(error) }
            }
        }
    }
    private func disarmed() {
        guard !ending else { return }
        stopSpacePoll()
        lock.withLock { closing = true; accepting = false; waiting = false }
        buffer.removeAll()
        bufferedBytes = 0
        leadReadings.removeAll()
        ending = true
        progress.phase = .disarmed
        send()
    }
    private func cancelLimit() {
        limitGeneration &+= 1
        limitToken?.cancel()
        limitToken = nil
    }

    private func scheduleLimit(afterPause: Bool = false) {
        cancelLimit()
        guard let ms = options.maximumMS else { return }
        if afterPause { limitStartNS = nil; limitBaseMS = latestMS }
        let duration = max(0,ms-(afterPause ? latestMS : (session.bufferedMS ?? 0)))
        let generation = limitGeneration
        let token = DispatchWorkItem { [weak self] in
            guard let self, self.limitGeneration == generation, !self.ending else { return }
            self.finish(note:CaptureProgress.timeLimitReason)
        }
        limitToken = token
        io.asyncAfter(deadline:.now() + .milliseconds(duration),execute:token)
    }
    private func reachedLimit(_ block: IncomingBlock) -> Bool {
        guard let maxMS = options.maximumMS else { return false }
        if limitStartNS == nil { limitStartNS = block.hostNS }
        guard let start = limitStartNS, block.hostNS >= start,
              block.hostNS-start >= UInt64(max(0,maxMS-limitBaseMS))*1_000_000 else { return false }
        lock.withLock { closing = true; accepting = false }
        session.finishReason = CaptureProgress.timeLimitReason
        end(nil)
        return true
    }

    // A monitor may share an immutable packet only after it has a place in
    // the writer queue. Leave at least three quarters for disk stalls.
    enum Admission {
        case idle, accepted(IncomingBlock), busy
    }

    func receive(video: Bool, time: UInt64, bytes: UnsafeRawPointer, length: Int, intact: Bool) {
        _ = admit(video:video,time:time,bytes:bytes,length:length,intact:intact)
    }

    func admit(video: Bool, time: UInt64, bytes: UnsafeRawPointer, length: Int, intact: Bool) -> Admission {
        lock.withLock {
            guard source == nil, accepting || (waiting && options.leadInMS > 0),
                  !closing, !suspended, length > 0 else { return .idle }
            return enqueueLocked(length:length) {
                IncomingBlock(video:video,hostNS:time,payload:Data(bytes:bytes,count:length),intact:intact)
            }
        }
    }

    // Only the original source may continue a take. The first changed
    // packet closes admission before the next callback can enter.
    @discardableResult
    func admit(_ packet: IncomingBlock, from route: RecordingSource, generation: UInt64) -> Admission {
        lock.withLock {
            guard let source, generation == sourceGeneration, accepting, !closing, !suspended else { return .idle }
            guard source == route, packet.intact, let timing = packet.presentation,
                  timing.valid(source.format,video:packet.video,length:packet.payload.count),
                  admission.accept(timing,video:packet.video) else {
                pauseLocked(manual:false,reason:"The source, format or timestamp changed. Check the input before resuming.")
                return .idle
            }
            return enqueueLocked(length:packet.payload.count) { packet }
        }
    }

    func interrupt(generation: UInt64, reason: String) {
        lock.withLock {
            guard source != nil, sourceGeneration == generation else { return }
            pauseLocked(manual:false,reason:reason)
        }
    }

    private func enqueueLocked(length: Int, makePacket: () -> IncomingBlock) -> Admission {
        let rolling = waiting
        guard length <= options.memoryLimit - queued else {
            accepting = false
            waiting = false
            closing = true
            io.async { [self] in
                if rolling { disarmed(); return }
                end("The capture queue filled. Recording stopped before further loss. Check the disk speed.")
            }
            priority.protect()
            return .busy
        }
        queued += length
        peakBacklog = max(peakBacklog,queued)
        let packet = makePacket()
        io.async { [self] in
            defer { lock.withLock { queued -= length } }
            guard !failedIO, !ending else { return }
            if rolling { remember(packet); return }
            guard !reachedLimit(packet) else { return }
            if options.simulatedDelayUS > 0 { usleep(options.simulatedDelayUS) }
            do { try accept(packet) } catch { abort(error) }
        }
        if queued >= options.busyThreshold { priority.protect(); return .busy }
        return .accepted(packet)
    }

    @discardableResult func finish(reason: String? = nil, note: String? = nil, disarmOnly: Bool = false,
                                   endWatch: Bool = false) -> Bool {
        lock.withLock {
            // A trigger can run before its UI update reaches the main queue.
            guard began && !closing && (!disarmOnly || waiting) else { return false }
            guard !endWatch || (accepting && !suspended) else { return false }
            accepting = false
            waiting = false
            closing = true
            io.async { [self] in
                guard !ending else { return }
                if progress.phase == .armed { disarmed(); return }
                if endWatch { log("control") { $0.reason = "endCountdownFinished" } }
                session.finishReason = note ?? CaptureProgress.manualReason
                end(reason)
            }
            return true
        }
    }

    private func resolve(_ i: Int, to location: FrameLocation) {
        session.moments[i].atMS = location.time
        session.moments[i].part = location.part
        session.moments[i].frame = location.frame
        session.moments[i].estimated = false
        if location.damaged { session.moments[i].uncertain = true }
        log("markFrame",at:location.time) { row in
            row.markID = session.moments[i].id
            row.part = location.part
            row.frame = location.frame
            row.frameMS = location.time
            row.frameHostNS = String(location.host)
            row.uncertain = session.moments[i].uncertain
        }
    }

    func mark(host: UInt64? = nil, stale: Bool = false, replay: (UUID,FrameLocation)? = nil) {
        lock.withLock {
            // A paused take can still receive a mark for a recorded
            // picture. Never attach a live mark while input is suspended.
            guard !closing, accepting || (suspended && replay != nil) else { return }
            io.async { [self] in
                guard !ending, let folder = paths else { return }
                // A replay mark already has an exact journal row. It can
                // predate the small live preview history by several hours.
                if let (id,location) = replay {
                    guard session.id == id, location.part > 0, location.frame > 0,
                          location.time >= 0, location.time <= latestMS else { return }
                    let part = location.part <= session.segments.count ? session.segments[location.part-1] : current?.part
                    guard let part, part.id == location.part, location.frame <= part.videoFrames else { return }
                }
                let host = replay?.1.host ?? host
                let name = "Moment " + String(session.moments.count+1)
                let i = session.moments.count
                session.moments.append(ArchiveMark(atMS:latestMS,name:name,hostNS:host,uncertain:stale))
                log("mark") { row in
                    row.markID = session.moments[i].id
                    row.frameHostNS = host.map(String.init)
                    row.estimated = true
                    row.uncertain = stale
                }
                if let (_,frame) = replay { resolve(i,to:frame) }
                else if let host {
                    if let frame = recentFrames.last(where:{ $0.host == host }) {
                        resolve(i,to:frame)
                    } else if timeline.containsFrame(host:host) || presentation.containsFrame(host:host) {
                        waitingMarks[host,default:[]].append(i)
                    } else { session.moments[i].uncertain = true }
                }
                do { try session.save(folder); send() } catch { abort(error) }
            }
        }
    }

    func observeInput(_ reading: CaptureReading) {
        lock.withLock {
            let rolling = waiting && options.leadInMS > 0
            guard source == nil, (accepting || rolling) && !closing && !suspended else { return }
            io.async { [self] in
                guard !ending else { return }
                if rolling {
                    leadReadings.append(reading)
                    if leadReadings.count > 4 { leadReadings.removeFirst() }
                } else { recordInput(reading) }
            }
        }
    }

    private func recordInput(_ m: CaptureReading) {
        // Locate this poll independently of the ~180 ms look-ahead inside
        // the writer. Each row also references an actual written frame.
        var end = latestMS
        if let origin = timeline.clock?.timeOrigin, let host = UInt64(m.endHostNS), host >= origin {
            let estimate = Int((host-origin)/1_000_000) + (timeline.clock?.evidence.audioOffsetMS ?? 0)
            if estimate >= 0 && estimate <= latestMS + 2000 { end = estimate }
        }
        let start = max(0,end-m.intervalMS)
        let anchor = recentFrames.last { $0.time <= end }
        log("sample",at:start,through:end) { row in
            row.reading = m
            row.observationOverlapsStart = end < m.intervalMS
            row.clock = timeline.clock?.evidence
            row.part = anchor?.part
            row.frame = anchor?.frame
            row.frameMS = anchor?.time
            row.frameHostNS = anchor.map { String($0.host) }
            row.queueBytes = lock.withLock { queued }
            row.uncompressedThroughMS = latestMS
            row.encodingParts = finalizing
            row.freeBytes = lastFreeBytes
            row.workingSpaceBytes = progress.storage?.workspace
            row.verifiedBytes = progress.checkedBytes
            row.measuredBytesPerMinute = progress.checkedBytesPerMinute
            row.videoFrames = progress.video
            row.pcmFrames = progress.audio
            row.verifiedMS = session.verifiedMS
        }
        var result = session.evidence ?? CaptureEvidence()
        result.windows += 1
        if m.tapeFlag { result.stableVCR += 1 }
        if m.moving {
            result.changingWithAudio += 1
            if result.firstPlaybackMS == nil { result.firstPlaybackMS = start }
            result.lastPlaybackMS = end
        }
        if m.quietCamera { result.quietNoVCR += 1 }
        if m.entirelyIdle { result.idle += 1 }
        if m.tapeFlag && m.hot { result.overWhite += 1 }
        if let peak = m.leftPeakDBFS { result.peakDB = max(result.peakDB ?? peak,peak) }
        session.evidence = result
        for code in m.flags {
            let label: (String,String)
            switch code {
            case "usbErrors": label = ("USB","USB transfer errors")
            case "unstableSync": label = ("Video","Check PAL sync")
            case "idleVideo": label = ("Video","Flat blue output detected")
            case "fullScale": label = ("Audio","Full-scale samples")
            case "missingPCM": label = ("Audio","No PCM received")
            case "lineShift": label = ("Video","Possible sideways shift")
            case "fieldLength": label = ("Video","Irregular field lengths")
            case "incompleteVideo": label = ("Video","Incomplete frames")
            case "lowDelivery": label = ("Video","Too few complete frames")
            default: continue
            }
            flagInterval(label.1,track:label.0,code:code,start:start,end:end)
        }
        let state = m.blankState
        if state == "likelyBlank" || state == "possibleEnd" || state == "noPicture" {
            let onset = max(0,end-m.idleRunMS)
            let name = state == "possibleEnd" ? "Possible end of recording. More scenes may follow."
                : state == "likelyBlank" ? "Likely blank section" : "No recorded picture detected here"
            if blankEvent == nil {
                blankEvent = session.events.count
                session.events.append(ArchiveEvent(atMS:onset,throughMS:end,track:"Input",reason:name,code:state))
            }
            if let i = blankEvent {
                session.events[i].throughMS = end
                session.events[i].code = state
                session.events[i].reason = name
            }
            if state != lastBlankState {
                log("blankHint",at:onset,through:end,checkpoint:true) { row in
                    row.reason = state
                    row.uncertain = true
                }
            }
        } else if blankEvent != nil {
            log("blankCleared",at:start,through:end) { $0.reason = m.classification }
            blankEvent = nil
        }
        lastBlankState = state
    }

    func control(_ reason: String) {
        lock.withLock {
            guard accepting, !closing else { return }
            io.async { [self] in
                guard !ending else { return }
                log("control") { $0.reason = reason }
            }
        }
    }

    func suspend(forSleep: Bool = false) { pause(manual:false,forSleep:forSleep) }

    func pause(manual: Bool = true, forSleep: Bool = false) {
        lock.withLock { pauseLocked(manual:manual,forSleep:forSleep) }
    }

    private func pauseLocked(manual: Bool, forSleep: Bool = false, reason: String? = nil) {
        if !manual { transportGeneration &+= 1 }
        guard began && !closing && !suspended, !manual || accepting else { return }
        suspended = true
        accepting = false
        waiting = false
        io.async { [self] in
            if progress.phase == .armed { disarmed(); return }
            guard !ending, let folder = paths else { return }
            do {
                try drain()
                try seal()
                quickScenes.pause()
                if manual {
                    cancelLimit()
                    progress.phase = .paused
                    session.state = "Paused"
                } else {
                    suspendedAt = latestMS
                    sleepInterruption = forSleep
                    progress.phase = .interrupted
                    session.state = forSleep ? "Mac sleep" : reason ?? (source == nil ? "USB disconnected" : "Capture interrupted")
                    if let reason {
                        progress.warning = reason
                        session.events.append(ArchiveEvent(atMS:latestMS,track:"Both",reason:reason))
                    }
                }
                blankEvent = nil
                lastBlankState = "watching"
                lastFlag.removeAll()
                log(manual ? "control" : "disconnected",checkpoint:true) { row in
                    if manual { row.reason = "manualPause" }
                    if forSleep { row.reason = "systemSleep" }
                }
                session.incomingMS = latestMS
                try session.save(folder)
                send()
            } catch { abort(error) }
        }
    }

    func resume(profile: CaptureProfile, automatic: Bool = false, source route: RecordingSource? = nil,
                generation next: UInt64 = 0) {
        lock.withLock {
            guard began && suspended && !accepting && !closing, source == route else { return }
            if source != nil {
                guard !automatic, next > sourceGeneration else { return }
                sourceGeneration = next
                transportGeneration &+= 1
            }
            let generation = transportGeneration
            io.async { [self] in
                let manual = progress.phase == .paused
                guard !ending, manual ? !automatic : progress.phase == .interrupted,
                      let folder = paths, lock.withLock({ !closing && transportGeneration == generation }) else { return }
                do {
                    guard session.profile == profile else {
                        progress.warning = "Match the original picture and timing settings before resuming."
                        log("resumeRefused") { $0.reason = "profileMismatch" }
                        send()
                        return
                    }
                    let budget: StorageBudget
                    do { budget = try readSpace() }
                    catch {
                        progress.storage = nil
                        progress.remainingSeconds = nil
                        progress.estimatedSeconds = nil
                        progress.warning = error.localizedDescription
                        progress.blockedForSpace = true
                        send()
                        return
                    }
                    guard budget.mayRecord else {
                        progress.warning = budget.refusal
                        if !progress.blockedForSpace { log("resumeRefused") { $0.reason = "lowDiskSpace" } }
                        progress.blockedForSpace = true
                        send()
                        return
                    }
                    // Neither the volume probe nor atomic manifest write may
                    // hold the USB lock. Admit packets only after both finish
                    // and only if this is still the transport we checked.
                    let previous = session.state
                    if lock.withLock({ !closing && transportGeneration == generation }) {
                        session.state = "Recording"
                        try session.save(folder)
                    }
                    let admitted = lock.withLock {
                        guard !closing, suspended, transportGeneration == generation else { return false }
                        if source != nil { admission.resume(join:manual,end:presentation.endTicks) }
                        suspended = false
                        accepting = true
                        return true
                    }
                    guard admitted else {
                        if session.state != previous {
                            session.state = previous
                            try session.save(folder)
                        }
                        if !lock.withLock({ closing }) {
                            log("resumeRefused") { $0.reason = "transportChanged" }
                            send()
                        }
                        return
                    }
                    progress.blockedForSpace = false
                    lastSpaceMS = latestMS
                    if source != nil { presentation.resume(join:manual) }
                    if manual {
                        pendingManualJoin = latestMS > 0
                        if source == nil { timeline.joinAfterPause() }
                        scheduleLimit(afterPause:true)
                    }
                    log("resumeRequested") {
                        $0.profile = profile
                        $0.reason = manual ? "manualResume" : automatic ? "playbackDetected" : "inputRestored"
                    }
                    progress.phase = .writing
                    progress.warning = nil
                    send()
                } catch { abort(error) }
            }
        }
    }

    private func send() {
        progress.receivedMS = latestMS
        progress.backlogBytes = lock.withLock { queued }
        progress.stagingBytes = pendingEncodingBytes + Int64(current?.part.bytes ?? 0)
        progress.checked = session.segments.filter(\.verified).count
        progress.verifiedMS = session.verifiedMS
        progress.pendingMS = session.segments.reduce(0) { $0 + ($1.verified ? 0 : $1.duration) } + (current?.part.duration ?? 0)
        if let folder = progress.folder, progress.video > 0 {
            if progress.pendingMS > max(30_000,options.segmentMS*2) || failedIO || mediaFailure != nil {
                priority.protect()
            }
            progress.recorded = RecordedMedia(id:session.id,folder:folder,sealed:session.segments,
                current:current?.written,priority:priority,growing:progress.phase == .writing,
                final:progress.done || progress.phase == .finishing,lastVideoMS:recentFrames.last?.time)
        }
        if !progress.done, progress.folder != nil {
            progress.sceneScan = sceneScan?.progress(priority)
        }
        progress.moments = session.moments.count
        progress.uncertainMark = session.moments.last?.uncertain == true
        progress.warning = session.failure ?? mediaFailure ?? progress.logWarning ?? progress.warning
        if progress.done, let folder = progress.folder, progress.completedSession == nil {
            progress.completedSession = try? ArchiveSession.read(folder)
        }
        update(progress)
        lastUpdateMS = latestMS
    }

    private func readSpace() throws -> StorageBudget {
        let bytes = try options.space(paths ?? root)
        let budget = StorageBudget(free:bytes,reserve:options.storageReserve,
                                   pendingRaw:pendingEncodingBytes + Int64(current?.part.bytes ?? 0),media:session.media)
        lastFreeBytes = budget.free
        progress.storage = budget
        progress.remainingSeconds = budget.seconds
        progress.estimatedSeconds = source == nil && finalizing < 2 && !options.preserveStaging && mediaFailure == nil
            ? storageRate.estimate(budget.available) : nil
        return budget
    }

    private func preflight() throws {
        try RecordingFolder.checkDestination(root)
        let budget = try readSpace()
        guard budget.mayRecord else { throw ArchiveError(budget.refusal) }
    }

    // Packet checks follow recorded time. The wall-clock check also runs
    // with an idle source, an armed recorder or an intentional pause. All
    // probes share the serial writer lane, never the USB or UI thread.
    private func startSpacePoll() {
        guard spacePoll == nil else { return }
        let poll = DispatchSource.makeTimerSource(queue:io)
        poll.schedule(deadline:.now()+2,repeating:2,leeway:.milliseconds(200))
        poll.setEventHandler { [weak self] in
            guard let self, !self.ending, !self.lock.withLock({ self.closing }) else { return }
            if self.progress.phase == .writing {
                do { try self.checkSpace(self.lastSpaceMS) }
                catch { self.abort(error); return }
            } else {
                do {
                    let budget = try self.readSpace()
                    if !budget.mayRecord {
                        self.progress.warning = budget.refusal
                        self.progress.blockedForSpace = true
                    } else if self.progress.blockedForSpace {
                        self.progress.warning = nil
                        self.progress.blockedForSpace = false
                    }
                } catch {
                    self.progress.storage = nil
                    self.progress.remainingSeconds = nil
                    self.progress.estimatedSeconds = nil
                    self.progress.warning = error.localizedDescription
                    self.progress.blockedForSpace = true
                }
            }
            self.send()
        }
        spacePoll = poll
        poll.resume()
    }

    private func stopSpacePoll() {
        spacePoll?.cancel()
        spacePoll = nil
    }

    private func checkSpace(_ at: Int, starting: Bool = false) throws {
        let budget = try readSpace()
        lastSpaceMS = at
        if starting && !budget.mayRecord { throw ArchiveError(budget.refusal) }
        guard budget.free > budget.reserve else {
            throw ArchiveError("Low disk space. The last part needs checking.")
        }
        // Close admission once. finish runs *behind* all packets that have
        // already been accepted. The current block and the look-ahead window
        // still reach the normal drain, encoder and verification path.
        if !ending && !budget.mayRecord && finish(note:StorageBudget.stopNote) {
            progress.stoppedForSpace = true
            progress.stopReason = StorageBudget.stopNote
            log("control",checkpoint:true) { row in
                row.reason = "storageLimitReached"
                row.freeBytes = budget.free
                row.diskReserveBytes = budget.reserve
                row.workingSpaceBytes = budget.workspace
            }
        }
    }
    private func accept(_ packet: IncomingBlock) throws {
        if let timing = packet.presentation { presentation.append(packet,timing:timing) }
        else { timeline.append(packet) }
        try processTimeline(draining:false)
        if latestMS - lastUpdateMS >= 250 { send() }
    }

    private func processTimeline(draining: Bool) throws {
        while let block = source == nil ? timeline.next(draining:draining) : presentation.next(draining:draining) {
            session.originNS = timeline.clock?.origin
            session.clockEvidence = timeline.clock?.evidence
            if pendingManualJoin {
                session.manualJoinsMS = (session.manualJoinsMS ?? []) + [block.ms]
                log("control",at:block.ms,checkpoint:true) { $0.reason = "manualJoin" }
                pendingManualJoin = false
            }
            if let stop = suspendedAt {
                session.events.append(ArchiveEvent(atMS:stop,throughMS:max(stop,block.ms),track:"Both",
                    reason:sleepInterruption ? "Mac went to sleep" : source == nil ? "USB connection interrupted" : "Capture interrupted"))
                log("usbGap",at:stop,through:max(stop,block.ms),checkpoint:true) { row in
                    if sleepInterruption { row.reason = "systemSleep" }
                }
                suspendedAt = nil
            }
            if let event = block.event {
                log("timing",at:event.atMS,through:event.throughMS) { row in
                    row.reason = event.track + " · " + event.reason
                    row.uncertain = event.uncertain
                }
            }
            try write(block)
        }
    }

    private func write(_ block: TimestampedBlock) throws {
        guard let folder = paths else { throw ArchiveError("Recording folder is unavailable.") }
        if block.ms - lastSpaceMS >= 1000 {
            try checkSpace(block.ms)
            session.incomingMS = latestMS
            try session.save(folder)
        }
        if let p = current, block.ms - p.part.startMS >= options.segmentMS { try seal() }
        if current == nil {
            let id = session.segments.count+1
            session.activePart = id
            try session.save(folder)
            current = try SegmentWriter(folder:folder,id:id,start:block.ms,media:session.media)
            log("partOpened",at:block.ms) { $0.part = id }
        }
        try current?.write(block)
        if block.source.video, let part = current?.part {
            if source == nil { quickScenes.observe(block,available:priority.available) }
            progress.video += 1
            let frame = FrameLocation(host:block.source.hostNS,part:part.id,frame:part.videoFrames,time:block.ms,damaged:!block.source.intact)
            recentFrames.append(frame)
            if recentFrames.count > 80 { recentFrames.removeFirst() }
            if let indices = waitingMarks.removeValue(forKey:frame.host) {
                for i in indices { resolve(i,to:frame) }
            }
        } else { progress.audio += block.source.payload.count/session.media.audioStride }
        lastTrackMS[block.source.video ? "Video" : "Audio"] = block.end
    }

    private func drain() throws {
        try processTimeline(draining:true)
    }

    private func seal() throws {
        guard let writer = current, let folder = paths, let tools else { return }
        guard writer.part.videoFrames + writer.part.audioPackets > 0 else { return }
        let part = try writer.finish()
        current = nil
        session.segments.append(part)
        session.activePart = nil
        log("partClosed",at:part.startMS,through:part.endMS,checkpoint:true) { row in
            row.part = part.id
            row.videoFrames = part.videoFrames
            row.pcmFrames = part.soundFrames
            row.damagedFrames = part.damaged
            row.indexSHA256 = part.indexSHA256
        }
        try session.save(folder)
        finalizing += 1
        pendingEncodingBytes += Int64(part.bytes)
        encode.async { [self] in
            var result = part
            do { result = try tools.finalize(part,folder:folder,keepingFree:options.storageReserve) }
            catch { result.error = error.localizedDescription }
            let finished = result
            io.async { [self] in
                finalizing -= 1
                pendingEncodingBytes -= Int64(part.bytes)
                session.segments[part.id-1] = finished
                if let fault = finished.error { mediaFailure = fault; sceneScan?.cancel() }
                log(finished.verified ? "partVerified" : "partFailed",at:part.startMS,through:part.endMS,checkpoint:true) { row in
                    row.part = part.id
                    row.masterSHA256 = finished.masterSHA256
                    row.verifiedMS = session.verifiedMS
                    if !finished.verified { row.reason = "checkPartReport" }
                }
                do {
                    try session.save(folder)
                    // This is the writer's temporary spool only. Retire it
                    // after verified read-back and both durable metadata writes.
                    if finished.verified {
                        let files = SegmentPaths(folder,finished)
                        if !options.preserveStaging { try? FileManager.default.removeItem(at:files.staging) }
                        var master = stat(), journal = stat(), index = stat()
                        if lstat(files.master.path,&master) == 0, lstat(files.journal.path,&journal) == 0,
                           lstat(files.index.path,&index) == 0 {
                            let measured = master.st_size + journal.st_size + index.st_size
                            progress.checkedBytes += measured
                            progress.checkedAudioBytes += Int64(finished.soundFrames * finished.media.audioStride)
                            progress.checkedIndexBytes += journal.st_size + index.st_size
                            checkedLengthMS += finished.duration
                            if !FileManager.default.fileExists(atPath:files.staging.path) {
                                storageRate.record(bytes:measured,ms:finished.duration,
                                    pictures:finished.videoFrames,samples:finished.soundFrames)
                            } else { storageRate = StorageRate() }
                        } else { hasMeasuredAll = false; storageRate = StorageRate() }
                        if hasMeasuredAll && checkedLengthMS > 0 {
                            progress.checkedBytesPerMinute = Int64(Double(progress.checkedBytes) * 60_000 / Double(checkedLengthMS))
                        } else { progress.checkedBytesPerMinute = nil }
                        sceneScan?.offer(finished,afterPause:session.resumes(at:finished),folder:folder,
                                         tools:tools,priority:priority)
                    }
                } catch { abort(error); return }
                if ending { settle() } else { send() }
            }
        }
    }

    private func abort(_ error: Error) {
        failedIO = true
        lock.withLock { closing = true; accepting = false; waiting = false }
        buffer.removeAll()
        let message = error.localizedDescription
        log("writerError",checkpoint:true) { $0.reason = "checkCaptureReport" }
        if session.failure == nil { session.failure = message }
        if !ending { end(message) } else { settle() }
    }

    private func end(_ reason: String?) {
        guard !ending else { return }
        cancelLimit()
        stopSpacePoll()
        progress.stopReason = session.finishReason
        ending = true
        if failedIO || reason != nil { sceneScan?.cancel() }
        else { sceneScan?.endInput() }
        progress.phase = .finishing
        session.state = "Finishing"
        if let reason {
            session.failure = reason
            session.events.append(ArchiveEvent(atMS:latestMS,track:"Both",reason:reason))
        }
        if !failedIO {
            do {
                try drain()
                try seal()
            } catch {
                session.failure = error.localizedDescription
                failedIO = true
            }
        }
        if suspendedAt != nil {
            session.events.append(ArchiveEvent(atMS:suspendedAt!,track:"Both",reason:sleepInterruption ?
                "Mac went to sleep before recording finished" : "Disconnected before recording finished"))
        }
        for (track,end) in lastTrackMS where latestMS-end > 100 {
            session.events.append(ArchiveEvent(atMS:end,throughMS:latestMS,track:track,reason:"Track ended before the other input"))
        }
        current = nil
        session.incomingMS = latestMS
        log("finishing",checkpoint:true) { row in
            row.reason = session.failure != nil ? "checkCaptureReport" : session.finishReason
            row.encodingParts = finalizing
        }
        if let folder = paths { try? session.save(folder) }
        settle()
    }
    private func settle() {
        guard ending, finalizing == 0 else { send(); return }
        if session.segments.isEmpty && session.failure == nil { session.failure = "No complete part was received." }
        if session.segments.contains(where:{ !$0.verified }) || session.failure != nil || session.activePart != nil {
            progress.phase = progress.checked > 0 || session.segments.contains(where: \.verified) ? .review : .failed
        } else {
            progress.phase = session.hasIssues ? .review : .verified
        }
        session.state = progress.phase.rawValue
        session.closed = Date()
        log("closed",checkpoint:true) { row in
            row.verifiedBytes = progress.checkedBytes
            row.measuredBytesPerMinute = progress.checkedBytesPerMinute
            row.reason = session.state
            row.videoFrames = progress.video
            row.pcmFrames = progress.audio
            row.verifiedMS = session.verifiedMS
            row.queueBytes = lock.withLock { peakBacklog }
            row.clock = session.clockEvidence
        }
        if session.captureLog?.issue != nil && progress.phase == .verified {
            progress.phase = .review
            session.state = progress.phase.rawValue
        }
        guard let folder = paths, session.finished, session.failure == nil else {
            sceneScan?.cancel()
            saveRecording(chapters:[])
            return
        }
        let readings = (try? RecordingSignals.read(folder:folder,session:session,check:{})) ?? []
        let phase = progress.phase
        progress.phase = .finishing
        send()
        let finish: @Sendable ([TapeChapter]?) -> Void = { [self] found in
            progress.phase = phase
            progress.sceneScan = sceneScan?.progress(priority)
            if let found {
                progress.sceneScan?.phase = .complete
                saveRecording(chapters:found)
            } else {
                let activity = TapeActivity(durationMS:session.lengthMS,samples:readings)
                saveRecording(chapters:quickScenes.chapters(activity:activity))
            }
        }
        if let sceneScan { sceneScan.finish(readings:readings,on:io,completion:finish) }
        else { finish(nil) }
    }

    private func saveRecording(chapters: [TapeChapter]) {
        if let folder = paths {
            do {
                let edits = try session.finishRecording(in:folder,chapters:chapters)
                progress.sceneScan?.chapters = edits.chapterList(origin:session.segments.first?.startMS ?? 0).count
                progress.sceneScan?.possible = edits.pending.count
            } catch {
                session.failure = "Couldn’t finish saving the recording folder. Check the index, report and project. " + error.localizedDescription
                progress.phase = .failed
            }
        }
        lease = nil
        send()
    }
}
