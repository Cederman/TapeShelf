// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// Reopen only when the previous worker returned its device. Do not retry
// the driver's special failed-stop case in this process.
struct ReconnectPolicy {
    private(set) var token: UInt64 = 0
    private var failures = 0
    private var pendingCheck: Bool?
    mutating func start() -> UInt64 { pendingCheck = nil; token &+= 1; return token }
    mutating func queueCheck(manual: Bool) { pendingCheck = manual || pendingCheck == true }
    mutating func takeCheck(code: Int32, healthy: Bool) -> Bool? {
        defer { pendingCheck = nil }
        guard !healthy, code == 1 || code == 2 else { return nil }
        return pendingCheck
    }
    mutating func delay(code: Int32, healthy: Bool) -> Int? {
        guard code == 1 || code == 2 else { return nil }
        if healthy { failures = 0 }
        let delays = [2,4,8,15,30]
        let result = delays[failures]
        failures = min(failures+1,delays.count-1)
        return result
    }
}

struct RestoreOptions {
    var adjusted: Bool
    var levels: PictureValues?
}

struct RecordingChoice {
    var folder: URL?
    var reserveGB: Int?
    var tapeName: String?
    var estimate = StorageEstimate()
    var ffv1Coder = FFV1Coder.rice
    var wait = false
    var includeLeadIn = false
    var resumeOnPlayback = false
    var seconds = 0
    var planMinutes = 60
    var endPolicy = EndWatch.Policy.alertOnly
    var options: WriteOptions {
        var result = WriteOptions()
        result.waitForPlayback = wait
        result.leadInMS = wait && includeLeadIn ? 3000 : 0
        result.maximumMS = seconds > 0 ? seconds*1000 : nil
        result.endPolicy = endPolicy
        result.ffv1Coder = ffv1Coder
        result.resumeOnPlayback = resumeOnPlayback
        return result
    }
}

extension Screen {
    // Called with borrowed buffers on the one USB thread. Never read an
    // @Published property or wait on disk work here.
    func deliverPAL(video: Bool, arrivalEndNS time: UInt64, bytes: UnsafeRawPointer, length: Int,
                    intact: Bool, writer current: CaptureWriter?) {
        let admitted = current?.admit(video:video,time:time,bytes:bytes,length:length,intact:intact)
        airFeed.send(video:video,time:time,bytes:bytes,length:length,intact:intact,admission:admitted ?? .idle)
    }
}

@MainActor extension Screen {
    var activeWriter: CaptureWriter? { writerLock.withLock { writer } }
    var hasCapture: Bool { capture?.done == false }
    var savingQuietView: Bool {
        capture?.phase == .writing && recent.count >= 2 && recent.suffix(2).allSatisfy(\.quietCameraPossible)
    }
    var settingsLocked: Bool {
        if routing { return true }
        if capture?.phase == .paused, readyForInput, let originalProfile,
           profile.sameSource(as:originalProfile), profile != originalProfile { return false }
        return hasCapture && capture?.phase != .interrupted
    }
    // A USB loss during a manual pause leaves the writer deliberately paused.
    // Restore the controls without unlocking the adjustment UI or resuming it.
    var restoringPausedInput: Bool { capture?.phase == .paused && !routing && pendingRestore != nil }
    private var inputAvailable: Bool {
        interruption == nil && !awaitingTransport && !routing && scan == nil && !switching && !changingLevels && !settling && pendingRestore == nil
    }
    var readyForInput: Bool { camera == nil && snapshot != nil && inputAvailable }
    var liveCapabilities: Set<CaptureSource.Capability> {
        if let camera { return camera.video?.capabilities ?? [] }
        return CaptureSource.elgato.capabilities
    }
    // A picture can arrive before the first one-second signal report. Live
    // viewing can start then, even if a recording is already in progress.
    var canStreamLive: Bool {
        liveCapabilities.contains(.liveTV) && (picture != nil || snapshot != nil) &&
        lastFrameAge == nil && inputAvailable && !reviewAudio && !archiveWindow &&
        (!hasCapture || capture?.recorded?.priority.available != false)
    }
    var recordingBlocker: String? {
        if allowsMovies { return "Use Record in Viewfinder to save a QuickTime movie." }
        if !allowsNewRecordings { return "This input supports preview only. Recording is unavailable." }
        if hasCapture || activeWriter != nil { return "Finish the current recording first." }
        if backgroundWork != nil || exportJob != nil { return "Wait for file work to finish." }
        if unsafeRetry { return "Quit and reopen Tape Shelf to reconnect the adapter." }
        if !readyForInput {
            if presentation.waitingForDevice && probe != .checking {
                return "Connect \(CaptureHardware.testedAdapterName) to record."
            }
            if hardware == nil { return "Checking the USB connection…" }
            return "Checking the video input…"
        }
        return nil
    }
    var startBlocker: String? {
        if let recordingBlocker { return recordingBlocker }
        if plannedFolder == nil { return "Choose a recording folder." }
        guard let budget = recordingBudget else {
            return capacityPending ? "Checking free space…" : "Check the recording drive or choose another folder."
        }
        return budget.mayRecord ? nil : "Free up space or choose another recording folder."
    }
    var canStart: Bool { startBlocker == nil }
    var profile: CaptureProfile {
        CaptureProfile(input:connector == .composite ? "PAL composite" : "PAL S-Video",
                       picture:levels?.description ?? "Picture controls unavailable", timing:decoder.label,
                       brightness:levels?.brightness,contrast:levels?.contrast,
                       saturation:levels?.saturation,hue:levels?.hue,
                       htlHex:decoder.values.map { String(format:"%08X",$0.htl) },
                       pllHex:decoder.values.map { String(format:"%08X",$0.pll) },
                       captureDevice:hardware?.name,usbID:hardware?.usbID,usbRevision:hardware?.revisionLabel)
    }
    func mayQuit() -> Bool {
        if savingMovie { confirmMovieStop = true; return false }
        if stills.busy {
            notice = "Finish saving the still before quitting."
            return false
        }
        if hasCapture {
            if capture?.phase == .armed { notice = "Disarm the recorder before quitting." }
            else { notice = capture?.phase == .finishing ? "Wait for the master checks to finish." : "Choose Stop, then Finish Recording before closing." }
            return false
        }
        if backgroundWork != nil {
            notice = "Let the file operation finish. You can also cancel an export."
            return false
        }
        return true
    }
    func handleDisconnect(_ code: Int32) {
        setHardware(nil)
        if probe == .checking { probe = .waiting }
        air.liveInputEnded("AirPlay stopped when the input disconnected.")
        if let originalControls {
            // The previous attempt may have consumed one or both requests
            // before the device disappeared. Start over on each connection.
            pendingRestore = originalControls
        } else if pendingRestore == nil, snapshot != nil {
            pendingRestore = RestoreOptions(adjusted:decoder.active,levels:levels)
        }
        endInput(sessionID,lost:true)
        resetBlankReading()
        resetEndWatch()
        gate = PlaybackGate()
        endRemaining = nil
        endMonitorInput()
        picture = nil
        resetPhoto()
        lastFrameAge = nil
        state = nil
        snapshot = nil
        unsafeRetry = code == 3
        if unsafeRetry {
            interruption = "Tape Shelf couldn’t release the USB device. Stop the player."
            reconnectHint = "Finish any recording, then quit and reopen Tape Shelf."
        } else {
            interruption = code == 1 ? "Capture device unavailable or already in use." : "USB stream interrupted. Stop the player."
        }
    }

    // One adjustment per settled interval, with actual hardware read-back.
    // These are viewfinder preferences only. Recording requires a user action.
    func restoreMonitoring() {
        guard var pending = pendingRestore, !switching, !changingLevels, !settingsLocked || restoringPausedInput,
              interruption == nil else { return }
        if let originalProfile, !profile.sameSource(as:originalProfile) {
            // Don't send the previous adapter's picture settings to a replacement.
            pendingRestore = nil
            return
        }
        if pending.adjusted {
            pending.adjusted = false
            pendingRestore = pending
            if !decoder.active && !decoder.identical {
                if decoder.values != nil { requestTiming(restoring:true); return }
                notice = "The device reconnected. Check the input timing before recording."
            }
        }
        if let values = pending.levels, values != levels {
            pending.levels = nil
            pendingRestore = pending
            if levels != nil { requestLevels(values,restoring:true); return }
            notice = "The device reconnected, but its picture controls are unavailable."
        }
        pendingRestore = nil
    }

    func chooseFolder(_ title: String, prompt: String, initial: URL? = nil, create: Bool = false) -> URL? {
        let picker = NSOpenPanel()
        picker.message = title
        picker.prompt = prompt
        picker.directoryURL = initial
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = create
        picker.resolvesAliases = true
        guard picker.runModal() == .OK else { return nil }
        return picker.url?.resolvingSymlinksInPath()
    }

    func recordingSetup(tape: TapeCard? = nil) {
        guard canPlan else { return }
        notice = nil
        choice = RecordingChoice(tapeName:tape?.label.name,estimate:storageEstimate(.rice))
        nextTape = tape?.id
        captureTitle = tape?.label.name ?? ""
        if destination == nil { destination = FileManager.default.urls(for:.moviesDirectory,in:.userDomainMask).first }
        archiveWindow = true
        refreshCapacity()
    }

    func cancelSetup() {
        capacityTicket &+= 1
        capacityPending = false
        capacity = nil
        choice = RecordingChoice()
        captureTitle = ""
        nextTape = nil
        notice = nil
        archiveWindow = false
    }

    var canQuickRecord: Bool {
        !archiveWindow && recordingBlocker == nil
    }

    func quickRecord() {
        guard canQuickRecord else { return }
        if destination == nil { destination = FileManager.default.urls(for:.moviesDirectory,in:.userDomainMask).first }
        guard destination != nil else { notice = "Open Plan and choose a local folder."; return }
        // Never reuse a previous title, tape association, timer or auto-end.
        choice = RecordingChoice()
        nextTape = nil
        captureTitle = Self.dateTitle()
        startCapture(immediate:true)
    }

    private static func dateTitle() -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier:"en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "VHS " + stamp.string(from:Date())
    }

    func startCapture(options: WriteOptions = WriteOptions(), immediate: Bool = false) {
        guard allowsNewRecordings, (immediate ? canQuickRecord : canStart), activeWriter == nil,
              let root = immediate ? destination : plannedFolder else { return }
        if !immediate { applyStorage() }
        if captureTitle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { captureTitle = Self.dateTitle() }
        var options = options
        options.storageReserve = max(options.storageReserve,spaceToKeep)
        if let nextTape { options.tapeID = nextTape }
        let current = CaptureWriter(destination:root,profile:profile,title:captureTitle,options:options) { [weak self] value in
            DispatchQueue.main.async { [weak self] in self?.progress(value) }
        }
        guard withInput(sessionID,{ _ in
            guard writer == nil else { return false }
            current.begin()
            writer = current
            return true
        }) == true else { return }
        if watchingReplay { replay.leave(stopTV:true) }
        beforeRecording?()
        recordingSummary = nil
        stopRequest = nil
        quitAfterCapture = false
        acknowledgeFinish()
        nextTape = nil
        archiveWindow = false
        notice = nil
        archive = nil
        latestCopy = nil
        originalProfile = profile
        originalControls = RestoreOptions(adjusted:decoder.active,levels:levels)
        endPolicyChangedAt = DispatchTime.now().uptimeNanoseconds
        resetEndWatch()
        gate = PlaybackGate()
        endRemaining = nil
        capture = CaptureProgress()
        lastCaptureUpdate = Date()
        activity = ProcessInfo.processInfo.beginActivity(options:Self.recordingActivity,
            reason:"Recording and verifying a tape on this Mac")
    }

    private func progress(_ value: CaptureProgress) {
        if (value.phase == .writing || value.phase == .armed) && (interruption != nil || snapshot == nil) {
            withInput(sessionID) { $0?.suspend() }
        }
        lastCaptureUpdate = Date()
        let opened = capture?.folder == nil ? value.folder : nil
        let last = capture
        capture = value
        if watchingReplay { replay.receive(value) }
        if let stopRequest, !stopRequest.applies(to:value) { self.stopRequest = nil }
        // A periodic disk update is not another interruption. Keep two
        // consecutive playback reports together across that update.
        if (value.phase != last?.phase || value.blockedForSpace),
           value.phase == .paused || value.phase == .interrupted {
            gate = PlaybackGate()
        }
        if value.phase == .writing && value.lowSpace && last?.lowSpace != true { attention(true) }
        if last?.lowSpace == true && !value.lowSpace && !watch.alert && !automaticFinish { attention(false) }
        if let opened {
            let recording = opened.lastPathComponent == "Capture" ? opened.deletingLastPathComponent() : opened
            startedIn?(recording.deletingLastPathComponent())
        }
        if value.phase == .finishing || value.phase == .interrupted || value.phase == .paused { resetEndWatch() }
        if (value.stoppedForSpace && last?.stoppedForSpace != true) ||
            (value.stoppedForTime && last?.stoppedForTime != true) {
            automaticFinish = true
            attention(true)
        }
        if value.done {
            writerLock.withLock { writer = nil }
            if originalControls != nil { pendingRestore = nil }
            originalProfile = nil
            originalControls = nil
            if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
            notice = nil
            resetEndWatch()
            gate = PlaybackGate()
            endRemaining = nil
            if !automaticFinish { attention(false) }
            if value.phase == .disarmed {
                capture = nil
                notice = "Disarmed. No footage saved."
                completeQuit()
                return
            }
            if let folder = value.folder {
                archive = value.completedSession
                showRecordingSummary(value)
                if value.warning == nil { notice = archive?.evidence?.warning }
                shelfUpdate?(folder,nil)
            }
            if quitAfterCapture {
                if value.completedSession?.finished == true, value.phase != .failed, value.warning == nil {
                    completeQuit()
                } else {
                    quitAfterCapture = false
                    notice = "Quit cancelled. Check the recording before closing Tape Shelf."
                }
            }
        }
    }

    // Disarming can finish before the sheet has left the window. Wait
    // for both events, and discard this consent if a new take has begun.
    func completeQuit() {
        guard quitAfterCapture, !hasCapture, !stopSheetVisible else { return }
        quitAfterCapture = false
        StudioQuit.nextTurn { [weak self] in
            guard let self, !self.hasCapture, self.activeWriter == nil else { return }
            self.quitWhenSaved?()
        }
    }

    func observePlayback(_ s: MonitorSnapshot, observedAt: UInt64?) {
        if capture?.phase == .interrupted {
            guard choice.resumeOnPlayback, canResume, lastFrameAge == nil, stopRequest == nil,
                  let writer = activeWriter, !writer.recording else {
                gate = PlaybackGate()
                return
            }
            if gate.add(s,armed:true,endSeconds:nil) == .start {
                gate = PlaybackGate()
                resumeCapture(automatic:true)
            }
            return
        }
        guard readyForInput, lastFrameAge == nil, let stage = capture?.phase, stage == .armed || stage == .writing,
              let current = activeWriter else {
            if capture?.phase == .writing { resetEndWatch() }
            return
        }
        if stage == .armed && storageHold != nil { gate = PlaybackGate(); return }
        var result = gate.add(s,armed:stage == .armed,endSeconds:nil)
        if stage == .armed {
            if PlaybackEvidence(s) == .movingWithAudio { _ = updateWatch(s,current:current,observedAt:observedAt) }
            else { resetEndWatch() }
        } else if current.recording {
            let action = updateWatch(s,current:current,observedAt:observedAt)
            if choice.endPolicy.limit != nil {
                switch action {
                case .watch: result = .none
                case .countdown(let left): result = .countdown(left)
                case .finish: result = .finish
                }
            }
        }
        switch result {
        case .none:
            if endRemaining != nil { current.control("endCountdownReset"); endRemaining = nil; if !watch.alert { attention(false) } }
        case .start:
            guard current.armed, profile == originalProfile else { return }
            triggerWriter()
        case .countdown(let remaining):
            if endRemaining == nil { current.control("endCountdownStarted"); attention(true) }
            endRemaining = remaining
        case .finish:
            let note = choice.endPolicy.videoOnly ? CaptureProgress.videoLossReason :
                watch.darkMS > 0 ? CaptureProgress.darkReason : CaptureProgress.idleReason
            guard finishCountdown(current,observedAt:observedAt,note:note) else { return }
            endRemaining = nil
            resetEndWatch()
            automaticFinish = true
            attention(true)
        }
    }
    func cancelCountdown() {
        if endRemaining != nil { activeWriter?.control("endCountdownCancelled") }
        gate.keepRecording()
        watch.keep()
        attention(false)
        objectWillChange.send()
        endRemaining = nil
    }

    func requestStop() {
        guard let value = capture, stopRequest == nil else { return }
        if value.phase == .interrupted { gate = PlaybackGate() }
        stopRequest = StopRequest(value)
    }

    func requestQuit() {
        guard let value = capture, stopRequest == nil, !quitAfterCapture else { return }
        if value.phase == .interrupted { gate = PlaybackGate() }
        airPanel = false
        stopRequest = StopRequest(value,quitting:true)
        if stopRequest == nil { notice = "Wait for the master checks to finish before quitting." }
    }

    func confirmStop(_ request: StopRequest) {
        guard let value = capture, request == stopRequest, request.applies(to:value) else { return }
        stopRequest = nil
        if let change = request.change {
            switch change {
            case .pause: pauseCapture(confirmed:true)
            case .resume: resumeCapture(confirmed:true)
            }
            return
        }
        guard activeWriter?.finish(disarmOnly:request.disarm) == true else { return }
        quitAfterCapture = request.quitting
        resetEndWatch()
        notice = nil
        endRemaining = nil
    }

    func pauseCapture(confirmed: Bool = false) {
        guard let capture, capture.phase == .writing, stopRequest == nil, activeWriter?.recording == true else { return }
        if watchingReplay && !confirmed { stopRequest = StopRequest(capture,change:.pause); return }
        resetEndWatch()
        gate = PlaybackGate()
        notice = nil
        activeWriter?.pause()
    }

    func resumeCapture(automatic: Bool = false, confirmed: Bool = false) {
        guard allowsNewRecordings, capture?.phase == .interrupted || (!automatic && capture?.phase == .paused),
              !automatic || (choice.resumeOnPlayback && lastFrameAge == nil), readyForInput, stopRequest == nil,
              !unsafeRetry, storageHold == nil else { return }
        guard profile == originalProfile else {
            notice = resumeMismatch?.detail
            return
        }
        if watchingReplay && !automatic && !confirmed, let capture {
            stopRequest = StopRequest(capture,change:.resume)
            return
        }
        resetEndWatch()
        gate = PlaybackGate()
        notice = nil
        resumeWriter(profile:profile,automatic:automatic)
    }

    func openCapture(_ selection: URL, verified: ArchiveSession? = nil) {
        guard camera == nil, !hasCapture, backgroundWork == nil else { return }
        do {
            let folder = RecordingFolder.capture(in:selection)
            var item = try ArchiveSession.read(folder)
            recordingSummary = nil
            if watchingReplay { replay.leave(stopTV:true) }
            // Reuse renamed files already matched by digest in Archive.
            // Avoid hashing an entire recording on the main thread.
            if let verified, verified.finished, item.id == verified.id, item.mediaKey == verified.mediaKey,
               item.segments.count == verified.segments.count {
                for i in item.segments.indices { item.segments[i].locatedMaster = verified.segments[i].locatedMaster }
            }
            acknowledgeFinish()
            // Reflect a moved disk or an incomplete copy immediately. These
            // flags are presentation state only. Never edit the original.
            let missing = ArchiveRecovery.missingParts(item,in:folder)
            if !missing.isEmpty {
                for id in missing {
                    item.segments[id-1].verified = false
                    item.segments[id-1].error = "Master or packet index unavailable."
                }
                item.failure = item.master == nil
                    ? "Missing files in \(missing.count) parts. Find the complete folder or recover the sections Tape Shelf can read."
                    : "The recording MKV or its indexes are incomplete. Locate a backup of the whole folder in Archive."
            }
            let phase: CaptureProgress.Phase = item.finished ? (item.hasIssues ? .review : .verified) : .failed
            captureTitle = item.title == "Untitled VHS" ? "" : item.title
            capture = CaptureProgress(phase:phase,folder:folder,receivedMS:item.incomingMS,verifiedMS:item.verifiedMS,
                video:item.segments.reduce(0) { $0+$1.videoFrames },audio:item.segments.reduce(0) { $0+$1.soundFrames },
                warning:item.failure ?? (item.finished ? item.evidence?.warning : "This recording is incomplete. Recover it to a new folder."),
                checked:item.segments.filter(\.verified).count,moments:item.moments.count)
            archive = item
            latestCopy = nil
            notice = nil
        } catch { notice = "Choose a recording folder or its Capture folder. " + error.localizedDescription }
    }

    func reviewSavedRecording() {
        guard let capture, capture.done, let folder = capture.folder, archive?.finished == true,
              backgroundWork == nil, let showShelf else { return }
        showShelf(folder)
    }

    func returnToPreview() {
        acknowledgeFinish()
        guard !hasCapture, backgroundWork == nil else { return }
        if watchingReplay { replay.leave(stopTV:true) }
        recordingSummary = nil
        capture = nil
        notice = nil
        captureTitle = ""
        latestCopy = nil
        archive = nil
    }

    func recover(_ source: URL, to root: URL) {
        guard !hasCapture, backgroundWork == nil else { return }
        backgroundWork = "Recovering readable video and sound to a new folder…"
        notice = nil
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result { try ArchiveRecovery.recover(source,to:root,tools:MediaTools.locate()) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.backgroundWork = nil
                switch result {
                case let .success(folder): self.openCapture(folder); self.shelfUpdate?(folder,nil)
                case let .failure(error): self.notice = error.localizedDescription
                }
            }
        }
    }

    func makeCopy(_ folder: URL, options: ReviewOptions) {
        guard !hasCapture, backgroundWork == nil, archive?.finished == true else { return }
        if let reason = archive?.media.playbackLimit { notice = reason; return }
        let job = ReviewJob()
        notice = nil
        latestCopy = nil
        backgroundWork = "Checking the masters…"
        exportJob = job
        DispatchQueue.global(qos:.utility).async { [weak self] in
            let result = Result {
                try job.export(folder:folder,options:options) { [weak self] text in
                    DispatchQueue.main.async { [weak self] in self?.backgroundWork = text }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.backgroundWork = nil
                switch result {
                case let .success(file):
                    self.exportResult = .mp4
                    self.latestCopy = file
                    self.shelfUpdate?(folder,file)
                case let .failure(error):
                    self.exportResult = job.progress.cancelling ? .cancelled : .failed
                    self.notice = error.localizedDescription
                }
                self.exportJob = nil
            }
        }
    }
}

enum Sleeve {
    static let paper = Enamel.face
    static let ink = Enamel.type
    static let muted = Enamel.muted
    static let red = Enamel.flame
    static let teal = Enamel.mint
    static let amber = Enamel.gold
}
struct RecordingSetup: View {
    @ObservedObject var screen: Screen
    @State private var reminder = true
    var body: some View {
        let suggested: CGFloat = 677 + (screen.choice.wait ? 63 : 0) + (screen.choice.endPolicy.limit != nil ? 60 : 27)
        let height = max(275, min(suggested,(NSScreen.main?.visibleFrame.height ?? 800)-200))
        VStack(spacing:12) {
            ScrollView {
                options.padding(.trailing,10).fixedSize(horizontal:false,vertical:true)
            }.frame(height:height - (screen.canStart ? 0 : 28))
                .scrollBounceBehavior(.basedOnSize)
            Divider()
            if let reason = screen.startBlocker {
                Text(reason).font(.callout).foregroundStyle(Enamel.gold)
                    .frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Button("Cancel") { screen.cancelSetup() }.keyboardShortcut(.cancelAction)
                if screen.storageChanged {
                    Button("Save Storage") { screen.saveStorage() }
                        .disabled(screen.recordingBudget == nil)
                        .help("Keep only the folder and free space setting. Close Plan without recording.")
                }
                Spacer()
                RecordKey(title:screen.choice.wait ? "Arm Recording" : "Start Recording") { screen.startCapture(options:screen.choice.options) }
                    .disabled(!screen.canStart)
                    .accessibilityHint(screen.startBlocker ?? "")
            }.fixedSize(horizontal:false,vertical:true)
        }.font(.callout).padding(20).frame(width:508).background(Sleeve.paper).foregroundStyle(Sleeve.ink)
            .task { await screen.pollSetupSpace() }
    }

    private var options: some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                TapeStripes(height:18)
                Text(screen.nextTape == nil ? "New recording" : "Capture again").font(Paper.title(22)).tapeHeading()
                Spacer()
                Text(screen.wide ? "PAL  ·  16∶9 preview" : "PAL  ·  4∶3").font(.headline).foregroundStyle(Sleeve.teal)
            }
            if let tape = screen.choice.tapeName {
                Text("Add a clip to “\(tape)”").lineLimit(2).truncationMode(.middle).help(tape)
            }
            TapeLengthButton(screen:screen)
            TextField(screen.nextTape == nil ? "Tape title (optional)" : "Clip title (optional)",text:$screen.captureTitle)
                .textFieldStyle(.roundedBorder)
            Divider()
            HStack {
                Text("Save in").font(.headline)
                Spacer()
                Button("Choose Folder…") {
                    if let root = screen.chooseFolder("Save a new recording in this folder",prompt:"Choose",initial:screen.plannedFolder,create:true) {
                        screen.choice.folder = root
                        screen.refreshCapacity()
                    }
                }
            }
            Text(screen.plannedFolder?.path ?? "Choose a local folder").lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            StoragePlanner(screen:screen)
            if screen.storageChanged {
                Text("Save Storage closes Plan. It keeps this folder until you quit and remembers the free space setting next time.")
                    .foregroundStyle(Sleeve.muted).font(.caption).fixedSize(horizontal:false,vertical:true)
                if screen.nextTape != nil {
                    Text(screen.choice.wait
                         ? "Choose Arm Recording to add a clip to this tape."
                         : "Choose Start Recording to add a clip to this tape.")
                        .foregroundStyle(Sleeve.muted).font(.caption).fixedSize(horizontal:false,vertical:true)
                }
            }
            Divider()
            HStack {
                Picker("Start",selection:$screen.choice.wait) {
                    Text("Manually").tag(false)
                    Text("On playback").tag(true)
                }
                Picker("Limit",selection:$screen.choice.seconds) {
                    Text("None").tag(0)
                    ForEach([12,30,60,300,900,1800,3600,5400,7200,10800,14400,21600],id:\.self) { s in
                        Text(s < 60 ? "\(s) seconds" : (s == 60 ? "1 minute" : "\(s/60) minutes")).tag(s)
                    }
                }
            }
            if screen.choice.wait {
                Text("Tape Shelf starts after two seconds of moving PAL video with sound. It can miss quiet scenes or weak signals. Choose Start Now to begin immediately.")
                    .fixedSize(horizontal:false,vertical:true)
                Toggle("Include up to 3 seconds before the recording starts",isOn:$screen.choice.includeLeadIn)
            }
            EndPolicyPicker(screen:screen)
            Toggle("Resume after USB loss when moving video and sound return",isOn:$screen.choice.resumeOnPlayback)
                .help("Tape Shelf resumes this recording after two seconds of moving video with sound on the original input and with the same picture settings. The report lists the gap.")
            Divider()
            Text("Tape Shelf saves the full picture and both audio channels, even when muted. Check for a camera view or a counter on screen.")
                .fixedSize(horizontal:false,vertical:true)
            DisclosureGroup("Recording format and picture settings") {
                VStack(alignment:.leading,spacing:5) {
                    Text("Lossless master · FFV1 and PCM · " + screen.connector.rawValue).font(.headline)
                    Text("720 × 576 interlaced · 25 fps · 48 kHz · both inputs")
                    Text(screen.profile.picture)
                    Text(screen.profile.timing).font(.system(.caption,design:.monospaced))
                    Text("Tape Shelf saves a signal log beside the recording.")
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if reminder {
                HStack(alignment:.top) {
                    Text(screen.choice.wait
                         ? "Cue the tape and check write protection. Choose Arm Recording, then press Play on the player."
                         : "Cue the tape and check write protection. To catch the start, choose Start Recording before you press Play on the player.")
                        .fixedSize(horizontal:false,vertical:true)
                    Button { reminder = false } label: { Image(systemName:"xmark.circle") }
                        .buttonStyle(InstrumentButton(compact:true)).accessibilityLabel("Dismiss tape reminder")
                }.foregroundStyle(Sleeve.muted)
            }
            if let notice = screen.notice { Text(notice).foregroundStyle(Sleeve.red) }
            if screen.readyForInput, screen.snapshot?.quietCameraPossible == true && !screen.choice.wait {
                Text("Tape Shelf hasn’t detected playback. Check whether the player is stopped or empty, or choose On playback to wait for a signal.")
                    .foregroundStyle(Sleeve.red).fixedSize(horizontal:false,vertical:true)
            } else if screen.readyForInput, screen.state != .stable(.pal) || (screen.snapshot?.samples ?? 0) == 0 {
                Text("Check the picture and sound. Tape Shelf can record a weak signal.").foregroundStyle(Sleeve.red)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

// Advances only with packets which have actually reached the writer. There is
// no independent clock to imply progress when input or the disk has stalled.
struct CapturePanel: View {
    @ObservedObject var screen: Screen
    var tapeLengthAbove = false
    @Environment(\.studioCommands) private var commands
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var copySheet = false
    @State private var reportSheet = false
    @State private var nameSheet = false
    @State private var title = ""
    @State private var nameError: String?

    private var recordControls: some View {
        HStack(spacing:7) {
            Button(action:commands { screen.recordingSetup() }) {
                ViewThatFits(in:.horizontal) {
                    Label("Plan",systemImage:"internaldrive").fixedSize()
                    Image(systemName:"internaldrive").fixedSize()
                }
            }
                .buttonStyle(PaperKey()).disabled(!screen.canPlan)
                .accessibilityLabel("Plan storage and recording options")
                .help(screen.canPlan ? "Set storage and start options  ⇧⌘R" :
                      screen.recordingBlocker ?? "Finish the current task before opening Plan.")
                .keyboardShortcut("r",modifiers:[.command,.shift])
            RecordKey(action:commands(screen.quickRecord))
                .disabled(!screen.canQuickRecord).fixedSize()
                .keyboardShortcut("r",modifiers:[.command])
                .accessibilityLabel("Record now")
                .help(screen.recordingBlocker ??
                      "Record now to \(screen.destination?.path ?? "~/Movies")  ⌘R\nKeep \(screen.storageReserveGB) GB free. Name the tape after capture.")
        }
    }
    private func nameTape(_ clip: ArchiveSession, folder: URL) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Name this tape").font(Paper.title(22)).tapeHeading()
            TextField("Tape title",text:$title).textFieldStyle(.roundedBorder)
            Text("Choose the name you’ll see for this tape in Archive.")
                .font(.callout).fixedSize(horizontal:false,vertical:true)
            if let error = nameError { Text(error).foregroundStyle(Sleeve.red) }
            HStack {
                Spacer()
                Button("Cancel") { nameSheet = false }.keyboardShortcut(.cancelAction)
                Button("Save Name") {
                    guard let write = screen.nameOnShelf else { nameError = "Archive is unavailable."; return }
                    nameError = write(clip.id,folder,title)
                    if nameError == nil {
                        screen.notice = "Tape named “\(title.trimmingCharacters(in:.whitespacesAndNewlines))” in Archive."
                        nameSheet = false
                    }
                }.keyboardShortcut(.defaultAction).buttonStyle(DeckButton(finish:.primary,compact:true))
                    .disabled(title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || title.count > 200)
            }
        }.frame(width:370).padding(22).background(Sleeve.paper)
    }

    @ViewBuilder private var sound: some View {
        if screen.airExternal {
            AirSound(air:screen.air)
        } else if screen.watchingReplay {
            ReplaySound(replay:screen.replay)
        } else {
        Button(action:commands { screen.toggleSound() }) {
            ViewThatFits(in:.horizontal) {
                Label(screen.reviewAudio ? "Review sound" : screen.soundError ? "Retry sound" : screen.startingSound ? "Starting…" : screen.listening ? "Mute" : "Listen · Mono",
                    systemImage:screen.listening ? "speaker.wave.2" : "speaker.slash").fixedSize()
                if !screen.reviewAudio && !screen.soundError && !screen.startingSound && !screen.listening {
                    Label("Listen",systemImage:"speaker.slash").fixedSize()
                }
                Image(systemName:screen.listening ? "speaker.wave.2" : "speaker.slash").fixedSize()
            }
        }.buttonStyle(PaperKey(emphasized:screen.listening)).disabled(!screen.canToggleSound)
         .symbolEffect(.bounce,value:reduced ? false : screen.listening)
         .keyboardShortcut("l",modifiers:[.command,.shift])
         .accessibilityLabel(screen.reviewAudio ? "Review sound active" : screen.soundError ? "Retry Mac sound" :
            screen.startingSound ? "Starting Mac monitor audio. Mute" :
            screen.listening ? "Mute Mac monitor" : "Listen to white input in mono")
         .help(screen.reviewAudio ? "Pause Archive playback to hear the live input." :
               !screen.monitorReady ? "Waiting for audio from the capture device." :
               screen.startingSound ? "Starting Mac audio. Click to stay muted.  ⇧⌘L" :
               screen.listening ? "Mute the live preview. Recordings keep both channels.  ⇧⌘L" :
               "Play the white audio input in mono on the Mac.  ⇧⌘L")
        }
    }
    private func recording(_ folder: URL) -> URL {
        folder.lastPathComponent == "Capture" &&
            (screen.archive == nil || screen.archive?.portable == true) ? folder.deletingLastPathComponent() : folder
    }
    private func reveal(_ folder: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([recording(folder)])
    }

    @ViewBuilder private func saving(_ p: CaptureProgress) -> some View {
        if let n = screen.endRemaining {
            HStack {
                Text("Finishing capture in \(n) s").foregroundStyle(Enamel.gold).monospacedDigit()
                Spacer()
                Button("Keep Recording") { screen.cancelCountdown() }
                    .buttonStyle(DeckButton(finish:.warm,compact:true))
                    .keyboardShortcut("k",modifiers:[.command,.shift])
                    .help("Cancel the countdown and keep recording  ⇧⌘K")
            }
        } else if let blocker = screen.storageHold ?? screen.resumeMismatch?.detail {
            HStack {
                Label(blocker,systemImage:"exclamationmark.triangle")
                    .font(style.label).fixedSize(horizontal:false,vertical:true).foregroundStyle(Enamel.gold)
                Spacer(minLength:0)
                if p.phase == .interrupted && screen.choice.resumeOnPlayback { waitForMe }
            }
        } else if p.phase == .paused {
            Label(screen.canResume ? "Pause the player separately. Choose Resume to join the next section." :
                  "Pause the player separately. Check the input before resuming.",systemImage:"pause.circle")
                .font(style.label).fixedSize(horizontal:false,vertical:true).foregroundStyle(Enamel.gold)
        } else if p.phase == .writing && p.lowSpace && !p.stoppedForSpace {
            Label("Low space. Recording stops early to keep " + StorageText.size(p.storage?.reserve ?? screen.spaceToKeep) + " free.",
                  systemImage:"internaldrive")
                .font(style.label.bold()).fixedSize(horizontal:false,vertical:true).foregroundStyle(Enamel.gold)
        } else if p.phase == .interrupted && screen.choice.resumeOnPlayback {
            HStack {
                Text("Waiting for moving video and sound on the original input.")
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
                Spacer()
                waitForMe
            }
        } else if p.phase == .writing && screen.watch.alert {
            EndWarning(screen:screen)
        } else if screen.savingQuietView {
            Label("Recording quiet input. A stopped or empty camera may be showing its lens view.",systemImage:"exclamationmark.triangle")
                .foregroundStyle(Sleeve.red).font(.callout).fixedSize(horizontal:false,vertical:true)
        }
        HStack(spacing:8) {
            LiveRecordLamp(progress:p)
            Text(screen.captureHeading(p.phase)).font(style.title).foregroundStyle(p.phase.tint)
                .lineLimit(1).minimumScaleFactor(0.82).layoutPriority(1).tapeHeading()
                .contentTransition(reduced ? .identity : .opacity)
            if p.phase != .preparing && p.phase != .armed {
                Text(ArchiveSession.time(p.receivedMS)).font(style.title.monospacedDigit()).fixedSize()
                    .accessibilityLabel("Received " + Spoken.time(p.receivedMS))
                if let ms = screen.choice.options.maximumMS, p.phase == .writing {
                    Text("/ " + ArchiveSession.time(ms)).monospacedDigit().foregroundStyle(Sleeve.muted)
                        .accessibilityLabel("Time limit " + Spoken.time(ms))
                }
            }
            Spacer()
            if !tapeLengthAbove && !screen.showReplayBar && p.phase != .finishing {
                TapeLengthButton(screen:screen,elapsed:p.receivedMS).layoutPriority(-1)
            }
            if p.storage != nil { SpaceReadout(progress:p).layoutPriority(p.lowSpace ? 1 : 0) }
            sound
        }
        if p.phase == .preparing {
            HStack {
                Label("Checking disk space and setting up the recording folder",systemImage:"internaldrive")
                    .font(style.label).foregroundStyle(Sleeve.muted).lineLimit(2)
                Spacer()
                Button("Stop…",action:commands(screen.requestStop))
                    .buttonStyle(PaperKey())
                    .keyboardShortcut(.return,modifiers:[.command,.shift])
                    .help("Stop recording on the Mac, then stop the tape on the player.")
            }
        } else if p.phase == .armed {
            if screen.storageHold == nil {
                Text(screen.choice.includeLeadIn ? "Waiting for picture and sound. Keeping up to 3 s in memory." : "Waiting for moving video with sound. Nothing saved yet.")
                    .font(.callout).foregroundStyle(Sleeve.muted)
            }
            HStack {
                Button("Disarm…",action:commands(screen.requestStop))
                Spacer()
                RecordKey(title:"Start Now") { screen.triggerWriter(manual:true) }
                    .disabled(!screen.readyForInput || screen.profile != screen.originalProfile || screen.storageHold != nil)
            }
        } else {
        HStack {
            if let folder = p.folder {
                Button { reveal(folder) } label: {
                    Label(recording(folder).deletingLastPathComponent().lastPathComponent,systemImage:"folder")
                        .lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help(recording(folder).path)
                 .accessibilityLabel("Reveal recording folder")
                 .accessibilityValue(recording(folder).path)
                 .layoutPriority(-1)
                if p.logEntries > 0 {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent(CaptureLogInfo.filename)])
                    } label: { Label("Log",systemImage:"doc.text") }
                        .buttonStyle(.plain).fixedSize().accessibilityLabel("Show recording log")
                        .accessibilityValue("\(p.logEntries) entries")
                        .help("Show CaptureLog.jsonl in Finder · \(p.logEntries) entries")
                }
            }
            Spacer()
            if p.phase == .writing, let scan = p.sceneScan {
                SceneScanLabel(scan:scan)
                Text("·").accessibilityHidden(true)
            }
            let parts = Spoken.count(p.checked,"part") + " verified"
            if p.storage != nil, p.checkedBytesPerMinute != nil {
                // Storage opens the measured rate, checked size and free space.
                Text(parts).monospacedDigit().lineLimit(1)
            } else if let rate = p.checkedBytesPerMinute {
                let storage = StorageText.size(p.checkedBytes) + " checked  ·  " + StorageText.perMinute(rate)
                ViewThatFits(in:.horizontal) {
                    Text(storage + "  ·  " + parts).fixedSize()
                    Text(storage).fixedSize()
                    Text(StorageText.perMinute(rate)).fixedSize()
                }.monospacedDigit().foregroundStyle(Enamel.muted)
                    .reading("Checked recording files",storage + ". " + parts,live:true)
                    .help("Includes checked video, audio and part indexes. The first total appears after Tape Shelf checks a part.")
            } else {
                let status = p.storage == nil ? parts : StorageText.size(p.stagingBytes) + " pending  ·  Measuring size/min…"
                Text(status).monospacedDigit().lineLimit(1).help(status)
                    .reading("Capture totals",Spoken.count(p.video,"video frame") + ", " + Spoken.count(p.audio,"audio sample frame") + ". " + Spoken.count(p.moments,"moment") + ". " + status,live:true)
            }
        }.font(.callout).foregroundStyle(Sleeve.muted)
        HStack(spacing:8) {
            ViewThatFits(in:.horizontal) {
                VStack(alignment:.leading,spacing:0) {
                    Text("Checked \(ArchiveSession.time(p.verifiedMS))")
                    Text("Pending \(ArchiveSession.time(p.pendingMS))").font(.caption).foregroundStyle(Sleeve.muted)
                }.monospacedDigit().font(.callout).fixedSize()
                    .reading("File checks","Verified " + Spoken.time(p.verifiedMS) + ". Pending " + Spoken.time(p.pendingMS))
                Color.clear.frame(width:0,height:0)
            }.layoutPriority(-1)
            Spacer(minLength:0)
            switch p.phase {
            case .writing:
                EndWatchButton(screen:screen)
                MomentKey(count:p.moments,uncertain:p.uncertainMark,action:commands(screen.markVisibleFrame))
                Button { screen.pauseCapture() } label: {
                    if screen.showReplayBar { Text("Pause Recording").fixedSize() }
                    else {
                        ViewThatFits(in:.horizontal) {
                            Label("Pause",systemImage:"pause.fill").fixedSize()
                            Image(systemName:"pause.fill")
                        }
                    }
                }.buttonStyle(PaperKey()).disabled(p.stoppedForSpace)
                    .accessibilityLabel("Pause recording")
                    .help("Pause recording on the Mac. Pause the tape separately. Choose Resume to join the next section.")
            case .paused,.interrupted:
                if screen.watchingReplay {
                    MomentKey(count:p.moments,uncertain:p.uncertainMark,action:commands(screen.markVisibleFrame))
                }
                Button(screen.showReplayBar ? "Resume Recording" : "Resume") { screen.resumeCapture() }
                    .buttonStyle(DeckButton(finish:screen.readyToResume ? .primary : .plain))
                    .disabled(!screen.canResume)
                    .help(screen.storageHold ?? screen.resumeMismatch?.detail ??
                          (p.phase == .paused ? "Join the next section to this recording. Use the player controls to start the tape." :
                           "Resume recording from this input. The report lists the interruption."))
            case .finishing:
                FileCheckMeter(progress:p)
            default: EmptyView()
            }
            if p.phase != .finishing {
                Button(action:commands(screen.requestStop)) {
                    Label(screen.showReplayBar ? "Stop Recording…" : "Stop…",systemImage:"stop.fill")
                }
                .buttonStyle(PaperKey()).fixedSize().layoutPriority(2).disabled(p.stoppedForSpace)
                .keyboardShortcut(.return,modifiers:[.command,.shift])
                .help("Review and finish the recording  ⇧⌘Return\nStop the tape on the player.")
            }
        }
        }
    }

    private var waitForMe: some View {
        Button("Wait for Me") { screen.choice.resumeOnPlayback = false }
            .help("Wait until you choose Resume.")
    }

    private func reviewLine(_ item: ArchiveSession, folder: URL, cue: ReviewCue?) -> some View {
        HStack(spacing:8) {
            if let cue {
                Text(cue.message).lineLimit(1).help(cue.message)
                Text("near " + ArchiveSession.time(cue.atMS)).monospacedDigit().fixedSize()
            } else if item.recoveredCopy {
                Text(item.failure == nil ? "Check the ending." : "Check the gaps in the report.")
                    .foregroundStyle(Enamel.gold)
            } else {
                let name = screen.titleOnShelf?(item.id,folder) ?? item.title
                Text(name).lineLimit(1).truncationMode(.middle).help(name)
            }
            Spacer(minLength:0)
            if screen.showShelf != nil {
                Button("Review in Archive",action:commands(screen.reviewSavedRecording))
                    .buttonStyle(PaperKey(compact:true,emphasized:true)).fixedSize()
                    .help("Open this recording in Archive to check the picture and sound")
            }
            Button("Export MP4…") { copySheet = true }
                .buttonStyle(PaperKey(compact:true)).fixedSize()
                .disabled(item.media.playbackLimit != nil)
                .help(item.media.playbackLimit ?? "Export an MP4 and timing notes")
                .sheet(isPresented:$copySheet) {
                    ReviewSetup(screen:screen,folder:folder,item:item)
                }
        }.font(style.label)
    }

    @ViewBuilder private func saved(_ p: CaptureProgress) -> some View {
        let cue = p.phase == .review ? screen.archive.flatMap(ReviewCue.init) : nil
        HStack {
            let source = p.phase == .review && screen.archive?.playbackOnlyWarning == true
            let recovered = p.phase == .review && screen.archive?.recoveredCopy == true
            let status = recovered ? "Recovered copy" : source ? "Saved · check playback" :
                cue != nil ? "Saved · check input" : p.phase == .verified ? "Files verified" : p.phase.rawValue
            HStack(spacing:6) {
                VerificationSeal(valid:p.phase == .verified,needsReview:p.phase == .review)
                Text(status)
            }.font(style.title).tapeHeading().foregroundStyle(p.phase.tint)
                .help(source ? "File checks passed. Play the recording to check whether it contains tape footage." : cue != nil ? "All parts passed file checks. Review the flagged section in Archive." : p.phase.rawValue)
            Text(ArchiveSession.time(p.verifiedMS)).font(.callout).monospacedDigit()
                .accessibilityLabel("Verified " + Spoken.time(p.verifiedMS))
            if p.checkedBytes > 0 { SpaceReadout(progress:p) }
            Spacer()
            sound
        }
        if let message = screen.backgroundWork {
            if let job = screen.exportJob {
                ExportStatus(job:job)
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(message).lineLimit(2)
                    Spacer()
                }
            }
        } else {
            if let item = screen.archive, item.finished, let folder = p.folder {
                reviewLine(item,folder:folder,cue:cue)
            }
            HStack(spacing:8) {
                if let folder = p.folder {
                    Button { reveal(folder) } label: { Image(systemName:"folder") }
                        .accessibilityLabel("Show Files").help(recording(folder).path)
                    if let recording = screen.archive, recording.finished {
                        Button("Name…") {
                            title = screen.titleOnShelf?(recording.id,folder) ?? recording.title
                            nameError = nil
                            nameSheet = true
                        }.help("Name this tape in Archive")
                         .sheet(isPresented:$nameSheet) { nameTape(recording,folder:folder) }
                    }
                    if screen.archive != nil {
                        Button("Report") { reportSheet = true }
                            .sheet(isPresented:$reportSheet) {
                                if let session = screen.archive { CaptureReport(item:session,folder:folder) }
                            }
                    }
                    if screen.archive?.finished == false && screen.archive?.master == nil {
                        Button("Recover…") {
                            if let root = screen.chooseFolder("Choose where to save a recovered copy",prompt:"Recover",initial:recording(folder).deletingLastPathComponent(),create:true) {
                                screen.recover(folder,to:root)
                            }
                        }
                    }
                }
                Spacer()
                recordControls
                Button("Done") { screen.returnToPreview() }
            }.controlSize(.small).fixedSize(horizontal:false,vertical:true)
        }
    }

    var body: some View {
        if screen.camera != nil {
            HStack(spacing:10) {
                Label("Preview only",systemImage:"eye").font(style.title).foregroundStyle(Enamel.mint).fixedSize()
                Text("Recording is off until this format has been verified.")
                    .font(style.label).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }.accessibilityElement(children:.combine)
        } else {
            controls
        }
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:7) {
            if screen.automaticFinish {
                HStack {
                    Label(screen.finishReminder,systemImage:"stop.circle")
                        .font(style.label.bold()).foregroundStyle(Enamel.gold)
                    Spacer(minLength:5)
                    Button("Dismiss") { screen.acknowledgeFinish() }.buttonStyle(DeckButton(compact:true))
                }
            }
            if let text = screen.notice ?? screen.captureWarning {
                HStack {
                    Text(text).font(.callout).lineLimit(3).fixedSize(horizontal:false,vertical:true)
                        .foregroundStyle(Sleeve.ink).help(text)
                    Spacer()
                    if screen.notice != nil {
                        Button { screen.notice = nil } label: { Image(systemName:"xmark.circle") }
                            .buttonStyle(InstrumentButton(compact:true)).accessibilityLabel("Dismiss message")
                    }
                }
            }
            if let file = screen.latestCopy, screen.backgroundWork == nil, screen.notice == nil {
                MovieReceipt(file:file) { screen.latestCopy = nil }
            }
            if let p = screen.capture {
                if p.done { saved(p) } else { saving(p) }
            } else if screen.libraryExport, let message = screen.backgroundWork {
                HStack {
                    if let job = screen.exportJob {
                        ExportStatus(job:job)
                    } else {
                        Text(message).lineLimit(2)
                        Spacer()
                    }
                    sound.fixedSize()
                }
            } else {
                HStack(spacing:8) {
                    VStack(alignment:.leading,spacing:2) {
                        Label("Preview only",systemImage:"eye")
                            .font(style.label.weight(.semibold)).fixedSize()
                            .accessibilityLabel("Preview only. No recording in progress.")
                        Text("Session \(screen.sessionTime)")
                            .font(style.note.monospacedDigit())
                            .foregroundStyle(Sleeve.muted).fixedSize()
                            .help("Time since Tape Shelf connected to the capture device.")
                            .reading("Capture session",Spoken.time((screen.snapshot?.elapsed ?? 0)*1000),live:true)
                    }
                    if !tapeLengthAbove { TapeLengthButton(screen:screen).layoutPriority(-1) }
                    Spacer(minLength:0)
                    Button {
                        guard commands.active else { return }
                        if let folder = screen.chooseFolder("Select a recording folder or its Capture folder",prompt:"Open",initial:screen.destination) {
                            screen.openCapture(folder)
                        }
                    } label: { Image(systemName:"folder") }
                        .buttonStyle(InstrumentButton(prominent:true))
                        .accessibilityLabel("Open Capture…").help("Open a saved or interrupted recording  ⌘O")
                        .keyboardShortcut("o",modifiers:.command)
                    sound.layoutPriority(-1)
                    recordControls
                }.lineLimit(1)
            }
        }.sheet(isPresented:$screen.archiveWindow) { RecordingSetup(screen:screen) }
            .sheet(item:$screen.stopRequest,onDismiss:{
                screen.stopSheetVisible = false
                screen.completeQuit()
            }) { request in
                StopConfirmation(screen:screen,request:request).onAppear { screen.stopSheetVisible = true }
            }
    }
}

struct ReviewSetup: View {
    @ObservedObject var screen: Screen
    let folder: URL
    let item: ArchiveSession
    @Environment(\.dismiss) var dismiss
    @State private var options = ReviewOptions()
    @State private var trim = false
    @State private var range = ClipRange()
    private var length: Int { max(1,item.lengthMS) }
    private var destination: URL {
        options.destination ?? RecordingFolder.exports(for:folder,portable:item.portable)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Label("Export MP4",systemImage:"film").font(.title2.bold())
            Text("MP4 · \(String(options.shape.width)) × 576 · 50p · H.264 and AAC").font(.headline)
            Text(item.title).lineLimit(1).truncationMode(.middle)
            HStack {
                Picker("Picture",selection:$options.shape) {
                    ForEach(ReviewOptions.Shape.allCases,id:\.rawValue) { Text($0.rawValue).tag($0) }
                }
                Picker("Motion",selection:$options.field) {
                    ForEach(ReviewOptions.Field.allCases,id:\.rawValue) { Text($0.rawValue).tag($0) }
                }
            }
            Picker("Sound",selection:$options.audio) {
                ForEach(ReviewOptions.Audio.allCases,id:\.rawValue) { Text($0.rawValue).tag($0) }
            }
            Picker("Gaps",selection:$options.gaps) {
                ForEach(ReviewOptions.Gaps.allCases,id:\.rawValue) { Text($0.rawValue).tag($0) }
            }
            if options.gaps == .maintain {
                Text("Fill missing picture with black and missing sound with silence so the other track can keep playing.")
                    .fixedSize(horizontal:false,vertical:true)
            } else {
                Text("Cut 40 ms intervals where either track is missing. This removes the same interval from both tracks.")
                    .foregroundStyle(Sleeve.red).fixedSize(horizontal:false,vertical:true)
            }
            Toggle("Select a range",isOn:$trim)
            if trim { RangeEditor(duration:length,trim:$range) }
            Divider()
            HStack {
                Text(destination.path).lineLimit(2).truncationMode(.middle)
                Spacer()
                Button("Change…") {
                    if let root = screen.chooseFolder("Save an MP4 and timing notes",prompt:"Choose",initial:destination,create:true) {
                        options.destination = root
                    }
                }
            }
            Text("This creates a new MP4 and a timing report from the original. For Smart Trim cuts or chapters, export from Archive.")
                .foregroundStyle(Sleeve.muted).fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export MP4") {
                    var copy = options
                    if trim { copy.fromMS = range.start; copy.untilMS = range.end }
                    dismiss()
                    screen.makeCopy(folder,options:copy)
                }.buttonStyle(DeckButton(finish:.primary,compact:true))
            }
        }.padding(22).frame(width:470).background(Sleeve.paper).foregroundStyle(Sleeve.ink)
         .onAppear { options.shape = screen.wide ? .wide : .standard }
    }
}

struct CaptureReport: View {
    let item: ArchiveSession
    let folder: URL
    @Environment(\.dismiss) var dismiss
    private var events: [ArchiveEvent] {
        (item.events + item.segments.flatMap(\.events)).sorted { $0.atMS < $1.atMS }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Capture report").font(.title2.bold())
                Spacer()
                Text(item.playbackOnlyWarning ? "Check playback" : item.finished ? (item.hasIssues ? "Review needed" : "Verified") : "Incomplete")
                    .font(.headline).foregroundStyle(item.finished && !item.hasIssues ? Sleeve.teal : Sleeve.red)
            }
            Text(item.title).font(.title3).lineLimit(2)
            Text(item.created.formatted(date:.long,time:.shortened)).foregroundStyle(Sleeve.muted)
            Divider()
            ScrollView {
                LazyVStack(alignment:.leading,spacing:10) {
                    Text("Checked \(ArchiveSession.time(item.verifiedMS)) · \(item.segments.filter(\.verified).count) of \(item.segments.count) parts")
                        .font(.headline.monospacedDigit())
                    Text("Tape Shelf checked the saved picture, sound, timestamps and packet counts against the incoming data. Play the recording to check picture quality and lip sync.")
                    if let cue = ReviewCue(item) {
                        Label(cue.message+" · check near "+Paper.time(cue.atMS),systemImage:"exclamationmark.triangle")
                            .font(.callout.weight(.medium)).foregroundStyle(Sleeve.red)
                    }
                    if let error = item.failure { Text(error).foregroundStyle(Sleeve.red) }
                    Text(item.profile.geometry)
                    Text(item.profile.sound)
                    Text(item.profile.picture)
                    Text(item.profile.timing)
                    if let log = item.captureLog {
                        Divider()
                        HStack {
                            Text("Recording log").font(.headline)
                            Spacer()
                            if let guide = Bundle.main.url(forResource:"CAPTURE-LOG",withExtension:"md",subdirectory:"Recording Log") {
                                Button("Log Guide") {
                                    NSWorkspace.shared.activateFileViewerSelecting([guide])
                                }.help("Show the log guide and optional reader in Finder.")
                            }
                            Button("Show Log") {
                                NSWorkspace.shared.activateFileViewerSelecting([folder.appendingPathComponent(CaptureLogInfo.filename)])
                            }.disabled(log.entries == 0)
                        }
                        Text("\(log.measurements) signal readings · \(log.entries) entries · JSON Lines v\(log.schemaVersion)")
                        if let issue = log.issue { Text(issue).foregroundStyle(Sleeve.red) }
                        else if log.sha256 == nil { Text("The log is open or incomplete. Read only complete lines.") }
                        else { Text("Tape Shelf checked this log when it closed. Use the packet indexes to match readings to a part and frame.") }
                    }
                    if let clock = item.clockEvidence {
                        Divider()
                        Text("Picture and sound timing").font(.headline)
                        Text(clock.description)
                    }
                    if let limits = item.measuredAudio {
                        Divider()
                        Text("Saved sound").font(.headline)
                        Text(limits.left.summary("White"))
                        Text(limits.right.summary("Red"))
                        Text("Listen to loud passages to check for distortion.")
                    }
                    if let evidence = item.evidence {
                        Divider()
                        Text("Playback checks").font(.headline)
                        if let warning = evidence.warning { Text(warning).foregroundStyle(Sleeve.red) }
                        Text(evidence.description)
                    }
                    if !item.moments.isEmpty {
                        Divider()
                        Text("Marked moments").font(.headline)
                        ForEach(item.moments) { m in
                            Label(ArchiveSession.time(m.atMS) + "   " + m.name,systemImage:"star.fill")
                                .monospacedDigit()
                        }
                    }
                    Divider()
                    Text("Things to check").font(.headline)
                    if !item.hasIssues && item.finished { Text("No input interruptions were flagged.") }
                    ForEach(Array(events.enumerated()),id:\.offset) { _, e in
                        Text(Paper.time(e.atMS) + " · " + e.track + " · " + e.reason)
                            .monospacedDigit()
                    }
                    Divider()
                    Text("Master files").font(.headline)
                    ForEach(item.segments) { part in
                        HStack {
                            Text(part.stem)
                            Text(ArchiveSession.time(part.startMS))
                            Spacer()
                            Text("\(part.videoFrames) frames")
                            Text(part.verified ? "Verified" : "Pending")
                        }.font(.callout.monospacedDigit())
                        if let issue = part.error { Text(issue).foregroundStyle(Sleeve.red) }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled).padding(.trailing,10)
            }
            Divider()
            HStack {
                Button("Show Recording Folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([item.portable ? folder.deletingLastPathComponent() : folder])
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width:500,height:548).background(Sleeve.paper).foregroundStyle(Sleeve.ink)
    }
}
