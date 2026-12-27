// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

private func logLine(_ message: String) {
    print(message)
    fflush(stdout)
}

private func seconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}

private struct Channel {
    var peak = 0
    var sumSquares: Double = 0
    var rails = 0

    mutating func add(_ sample: Int16) {
        let amplitude = Int(sample)
        peak = max(peak, abs(amplitude))
        sumSquares += Double(amplitude * amplitude)
        if sample == .min || sample == .max { rails += 1 }
    }

    func rmsDB(_ count: Int) -> Double {
        guard count > 0, peak > 0 else { return -.infinity }
        return 20 * log10(sqrt(sumSquares / Double(count)) / 32768)
    }

    func levels(_ count: Int) -> String {
        guard count > 0 else { return "missing" }
        guard peak > 0 else { return "digital silence" }
        return String(format: "%.1f/%.1f", rmsDB(count), 20 * log10(Double(peak) / 32768))
    }
}

// One owner polls libusb and runs both callbacks. Never retain device buffers.
private final class Observation {
    var display: MonitorDisplay?
    var left = Channel()
    var right = Channel()
    var sampleFrames = 0
    var lastAudio: Double?
    var lastVideo: Double?
    var firstVideo: Double?
    var spanEnd: Double?
    var lumaLow = 255
    var lumaHigh = 0
    var chromaExcursion = 0
    var evidence = PictureEvidence()
    var check = IntervalCheck()
    var timing = FrameTiming()
    // Keep only a sparse luma sample from the previous complete frame in memory.
    var previousY = [UInt8]()
    var yChange = 0
    var yComparisons = 0
    // Same-field spatial differences in luma codes. Compare nearby samples
    // with more distant ones. Random noise can have a large temporal delta.
    var across = 0
    var downField = 0
    var distant = 0
    var pairs = 0
    var spatialText: String {
        guard pairs > 0 else { return "unknown" }
        return [across, downField, distant].map {
            String(format: "%.2f", Double($0) / Double(pairs))
        }.joined(separator: "/")
    }
    var audioProduct = 0.0
    var leftSum = 0.0
    var rightSum = 0.0

    var changeText: String {
        guard yComparisons > 0 else { return "unknown" }
        return String(format: "%.2f", Double(yChange) / Double(yComparisons))
    }

    var correlation: String {
        let n = Double(sampleFrames)
        guard n > 1 else { return "unknown" }
        let x = left.sumSquares - leftSum * leftSum / n
        let y = right.sumSquares - rightSum * rightSum / n
        guard x > 0, y > 0 else { return "unknown" }
        return String(format: "%.4f", (audioProduct - leftSum * rightSum / n) / sqrt(x * y))
    }

    func observeVideo(_ data: UnsafePointer<UInt8>, width: Int, height: Int, time: UInt64, complete: Bool) {
        display?.archive(video: true, time: time, bytes: data, length: width*height*2, intact: complete)
        lastVideo = seconds()
        let timestamp = Double(time) / 1e9
        if firstVideo == nil { firstVideo = timestamp }
        spanEnd = timestamp
        guard complete else { previousY.removeAll(keepingCapacity: true); return }
        timing.complete(at: time)
        if display?.wantsTiming == true {
            check.levels.add(data, width: width, height: height)
            check.raster.add(data, width: width, height: height)
        }
        display?.submit(data, width: width, height: height, time:time)
        var index = 0
        var low = 255, high = 0, chroma = 0
        // Sparse UYVY sampling inside the picture, for assessing flat decoder output.
        for y in stride(from: height / 10, to: height * 9 / 10, by: 13) {
            for x in stride(from: 40, to: width - 40, by: 16) {
                let i = (y * width + x) * 2
                let sample = data[i + 1]
                if x + 96 < width - 40 && y + 2 < height {
                    let y0 = Int(sample)
                    across += abs(y0 - Int(data[i + 1 + 8]))
                    downField += abs(y0 - Int(data[i + 1 + width * 4]))
                    distant += abs(y0 - Int(data[i + 1 + 192]))
                    pairs += 1
                }
                if index < previousY.count {
                    yChange += abs(Int(sample) - Int(previousY[index]))
                    yComparisons += 1
                    previousY[index] = sample
                } else {
                    previousY.append(sample)
                }
                index += 1
                low = min(low, Int(sample))
                high = max(high, Int(sample))
                chroma = max(chroma, abs(Int(data[i]) - 128), abs(Int(data[i + 2]) - 128))
            }
        }
        lumaLow = min(lumaLow, low)
        lumaHigh = max(lumaHigh, high)
        chromaExcursion = max(chromaExcursion, chroma)
        evidence.add(minY: low, maxY: high, chroma: chroma)
    }

    func observeAudio(_ pcm: UnsafePointer<Int16>, frames: Int, time: UInt64) {
        guard frames > 0 else { return }
        display?.archive(video: false, time: time, bytes: pcm, length: frames*4, intact: true)
        display?.listen(pcm, frames: frames, first: lastAudio == nil)
        lastAudio = seconds()
        sampleFrames += frames
        for i in 0..<frames {
            let l = Double(pcm[i * 2])
            let r = Double(pcm[i * 2 + 1])
            audioProduct += l * r
            leftSum += l
            rightSum += r
            left.add(pcm[i * 2])
            right.add(pcm[i * 2 + 1])
        }
    }

    func clearInterval() {
        left = Channel()
        right = Channel()
        sampleFrames = 0
        audioProduct = 0
        leftSum = 0
        rightSum = 0
        yChange = 0
        yComparisons = 0
        across = 0
        downField = 0
        distant = 0
        pairs = 0
        lumaLow = 255
        lumaHigh = 0
        chromaExcursion = 0
        evidence = PictureEvidence()
        check = IntervalCheck()
        timing.nextInterval()
    }
}

private func readSignal(_ device: OpaquePointer) -> (SignalReading?, String) {
    var status = evc_signal()
    guard evc_get_signal(device, &status) == 0 else { return (nil, "") }
    let bits = status.gen_stat
    let detail = " vlock=\((bits >> 18) & 1) colorLock=\((bits >> 19) & 1) agcLock=\((bits >> 20) & 1) vcr=\((bits >> 23) & 1)"
    return (SignalReading(present: status.video_present != 0, locked: status.hlock != 0,
                          code: Int(status.detected_fmt), vertical: bits & 0x40000 != 0,
                          vcr: bits & 0x800000 != 0, colorLocked: bits & 0x80000 != 0), detail)
}

private func report(signal: String, observation: Observation, previous: evc_stats,
                    stats: evc_stats, elapsed: Double, interval: Double, standard: VideoStandard) {
    let now = seconds()
    func age(_ last: Double?) -> String {
        guard let last else { return "none" }
        return String(format: "%.0f", (now - last) * 1000)
    }
    let frames = stats.frames - previous.frames
    let bad = stats.incomplete_frames - previous.incomplete_frames
    observation.evidence.finish(interval: interval, standard: standard)
    let audio = observation.sampleFrames
    let picture = observation.lumaHigh >= observation.lumaLow
        ? "Y=\(observation.lumaLow)…\(observation.lumaHigh) UVΔ=\(observation.chromaExcursion) idlePattern=\(observation.evidence.flat)" : "Y=unknown"
    let prefix = String(format: "%5.1fs", elapsed)
    let levels = "L=\(observation.left.levels(audio)) R=\(observation.right.levels(audio))"
    let activity = AudioState.assess(claimed: stats.audio_claimed != 0, started: stats.audio_started != 0,
                                     frames: audio, leftRMS: observation.left.rmsDB(audio),
                                     rightRMS: observation.right.rmsDB(audio))
    let videoErrors = stats.iso_errors - previous.iso_errors
    let audioErrors = stats.audio_errors - previous.audio_errors
    observation.check.transport = [
        "videoPackets":stats.iso_packets-previous.iso_packets,
        "audioPackets":stats.audio_packets-previous.audio_packets,
        "videoPacketErrors":videoErrors,"audioPacketErrors":audioErrors,
        "videoTransferErrors":stats.video_transfer_errors-previous.video_transfer_errors,
        "audioTransferErrors":stats.audio_transfer_errors-previous.audio_transfer_errors,
        "videoBytes":stats.bytes-previous.bytes,"audioBytes":stats.audio_bytes-previous.audio_bytes,
        "videoEmpty":stats.video_empty-previous.video_empty,"audioEmpty":stats.audio_empty-previous.audio_empty,
        "audioDiscardedBytes":stats.audio_discarded_bytes-previous.audio_discarded_bytes,
        "field1Lines":stats.f1_lines-previous.f1_lines,"field2Lines":stats.f2_lines-previous.f2_lines,
        "field1Runs":stats.f1_runs-previous.f1_runs,"field2Runs":stats.f2_runs-previous.f2_runs,
        "emptyLines":stats.empty_lines-previous.empty_lines,"lowTagLines":stats.low_tag_lines-previous.low_tag_lines
    ]
    let rails = observation.left.rails + observation.right.rails
    observation.check.whiteFullScale = observation.left.rails
    if observation.right.peak > 0 {
        observation.check.rightPeakDB = 20 * log10(Double(observation.right.peak) / 32768)
    }
    if observation.left.peak > 0 {
        observation.check.peakDB = 20 * log10(Double(observation.left.peak) / 32768)
    }
    let fields = "lines=\(stats.f1_lines - previous.f1_lines)/\(stats.f2_lines - previous.f2_lines) runs=\(stats.f1_runs - previous.f1_runs)/\(stats.f2_runs - previous.f2_runs) short=\(stats.short_runs - previous.short_runs) long=\(stats.long_runs - previous.long_runs)"
    let stream = "videoBytes=\(stats.bytes - previous.bytes) emptyLines=\(stats.empty_lines - previous.empty_lines) emptyPackets=\(stats.video_empty - previous.video_empty)/\(stats.audio_empty - previous.audio_empty) lowTags=\(stats.low_tag_lines - previous.low_tag_lines) spatialY=\(observation.spatialText)"
    let gap = observation.timing.maxGapMS.map { String(format: "%.2f", $0) } ?? "unknown"
    if observation.yComparisons > 0 {
        observation.check.meanChange = Double(observation.yChange) / Double(observation.yComparisons)
    }
    if observation.pairs > 0 {
        observation.check.across = Double(observation.across) / Double(observation.pairs)
    }
    observation.display?.summary(MonitorSnapshot(
        elapsed: Int(elapsed), interval: interval, picture: observation.evidence,
        incomplete: Int(bad), longestGapMS: observation.timing.maxGapMS,
        samples: audio, audio: activity, leftRMS: observation.left.rmsDB(audio),
        rightRMS: observation.right.rmsDB(audio), rails: rails,
        videoErrors: videoErrors + (stats.video_transfer_errors - previous.video_transfer_errors),
        audioErrors: audioErrors + (stats.audio_transfer_errors - previous.audio_transfer_errors),
        shortRuns: stats.short_runs - previous.short_runs, longRuns: stats.long_runs - previous.long_runs,
        check: observation.check))
    let polls = "stablePALPolls=\(observation.check.locked)/\(observation.check.polls) failedReads=\(observation.check.missing)"
    logLine("\(prefix) \(signal) · \(activity.rawValue) | frames=\(frames) incomplete=\(bad) \(picture) meanΔY=\(observation.changeText) | PCM=\(audio) \(levels) rails=\(rails) corr=\(observation.correlation) | packet errors V/A=\(videoErrors)/\(audioErrors) age ms V/A=\(age(observation.lastVideo))/\(age(observation.lastAudio)) | \(fields) \(stream) maxCompleteGapMS=\(gap) \(polls)")
    observation.clearInterval()
}

#if PREVIEW_STRESS
// Test-only adapter for the real callback, measurement and summary path.
// The test executable never calls evc_open or starts an audio output.
final class SyntheticBridge {
    private let observation = Observation()
    private var stats = evc_stats()
    private var previous = evc_stats()
    init(_ display: MonitorDisplay) {
        observation.display = display
        stats.audio_claimed = 1
        stats.audio_started = 1
    }
    func deliver(_ image: Data?,pcm: Data,time: UInt64,tick: Int) {
        pcm.withUnsafeBytes { b in
            observation.observeAudio(b.bindMemory(to:Int16.self).baseAddress!,frames:pcm.count/4,time:time)
        }
        if let image {
            image.withUnsafeBytes { b in
                observation.observeVideo(b.bindMemory(to:UInt8.self).baseAddress!,width:720,height:576,time:time,complete:true)
            }
            stats.frames += 1
        }
        if tick%125 == 0 {
            for _ in 0..<4 { observation.check.add(.stable(.pal),vertical:true,vcr:true,color:true) }
            report(signal:"Test feed",observation:observation,previous:previous,stats:stats,
                elapsed:Double(tick)/125,interval:1,standard:.pal)
            previous = stats
        }
    }
}
#endif

struct PictureValues: Codable, Equatable, Sendable {
    var brightness = 128
    var contrast = 128
    var saturation = 128
    var hue = 0
    var bridge: evc_picture {
        evc_picture(brightness: Int32(brightness), contrast: Int32(contrast),
                    saturation: Int32(saturation), hue: Int32(hue))
    }
    static func read(_ p: evc_picture) -> Self {
        Self(brightness: Int(p.brightness), contrast: Int(p.contrast),
             saturation: Int(p.saturation), hue: Int(p.hue))
    }
    var description: String {
        "Brightness \(brightness) · Contrast \(contrast) · Saturation \(saturation) · Hue \(hue)"
    }
}

struct DecoderTiming {
    var values: evc_timing?
    var error: String?
    var active: Bool { (values?.alternative ?? 0) != 0 }
    var identical: Bool {
        guard let v = values else { return false }
        return !active && (v.htl & 0xfffff) == 0x802 && (v.pll & 0xffff) == 0x1000
    }
    var label: String {
        if let error { return error }
        guard let v = values else { return "Checking timing…" }
        let name = active ? "Test" : identical ? "Already matched" : "Original"
        return name + String(format: "  ·  HTL %08X  ·  PLL %08X", v.htl, v.pll)
    }
}

// A model is reported by the driver that opened the stream, never inferred
// from a frame, a socket preference, or a USB arrival notification. evc_open
// can claim only this VID/PID pair. A different driver supplies its own value.
struct CaptureHardware: Equatable, Sendable {
    let name: String
    let compactName: String
    let vendorID: UInt16
    let productID: UInt16
    var usbID: String { String(format:"%04x:%04x",vendorID,productID) }
    var revision: UInt16? = nil
    var revisionLabel: String? { revision.map { String(format:"%04x",$0) } }
    static let evc = evcDevice(revision:0)
    // Setup guidance only. The driver reports the actual connected revision.
    static let testedAdapterName = evcDevice(revision:0x4002).name
    static func evcDevice(revision: UInt16) -> Self {
        let suffix = revision == 0x4002 ? " V2" : ""
        return Self(name:"Elgato Video Capture" + suffix,compactName:"Elgato" + suffix,
                    vendorID:UInt16(EVC_VID),productID:UInt16(EVC_PID),revision:revision == 0 ? nil : revision)
    }
}

protocol MonitorDisplay: AnyObject {
    func connected(_ hardware: CaptureHardware)
    func inputLost()
    var changingRoute: Bool { get }
    func archive(video: Bool, time: UInt64, bytes: UnsafeRawPointer, length: Int, intact: Bool)
    func nextPictureChange() -> PictureValues?
    func pictureResult(_ settings: PictureValues?, error: String?)
    var wantsTiming: Bool { get }
    func nextTimingChange() -> Bool?
    func timingResult(_ result: DecoderTiming)
    func submit(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, time: UInt64?)
    func listen(_ pcm: UnsafePointer<Int16>, frames: Int, first: Bool)
    func signal(_ state: SignalState)
    func summary(_ snapshot: MonitorSnapshot)
}

extension MonitorDisplay {
    func connected(_ hardware: CaptureHardware) {}
    func inputLost() {}
    var changingRoute: Bool { false }
    func archive(video: Bool, time: UInt64, bytes: UnsafeRawPointer, length: Int, intact: Bool) {}
    func nextPictureChange() -> PictureValues? { nil }
    func pictureResult(_ settings: PictureValues?, error: String?) {}
    var wantsTiming: Bool { false }
    func nextTimingChange() -> Bool? { nil }
    func timingResult(_ result: DecoderTiming) {}
    func listen(_ pcm: UnsafePointer<Int16>, frames: Int, first: Bool) {}
}

// Only the interactive viewfinder requests an open-ended session.
func run(input: evc_input, mode: String, duration: Int?, display: MonitorDisplay? = nil,
         probeBlueOff: Bool = false, stop: DispatchSemaphore = stopRequest) -> Int32 {
    var handle: OpaquePointer?
    guard evc_open(&handle, 1) == 0, let device = handle else { return 1 }
    defer { evc_close(device) }
    var standard = mode == "pal" ? EVC_STD_PAL : EVC_STD_NTSC
    guard evc_init(device, standard, input) == 0 else {
        logLine("Decoder initialization failed.")
        return 1
    }
    if mode == "auto" { standard = evc_autodetect_std(device) }
    if probeBlueOff {
        guard evc_probe_blue_off(device, 1) == 0 else {
            logLine("Decoder comparison unavailable. Closing the device.")
            return 1
        }
        logLine("Temporary test with decoder blue field disabled. Signal flags still apply.")
    }
    let observation = Observation()
    observation.display = display
    if let display, display.wantsTiming {
        var t = evc_timing()
        display.timingResult(evc_timing_read(device, &t) == 0
            ? DecoderTiming(values: t) : DecoderTiming(error: "Timing comparison unavailable"))
        var p = evc_picture()
        if evc_picture_read(device, &p) == 0 {
            display.pictureResult(.read(p), error: nil)
        } else {
            display.pictureResult(nil, error: "Picture adjustments unavailable")
        }
    }
    let context = Unmanaged.passUnretained(observation).toOpaque()
    let started = evc_start(device, { context, pixels, count, width, height, time, complete in
        guard let context, let pixels, count == Int(width) * Int(height) * 2 else { return }
        let state = Unmanaged<Observation>.fromOpaque(context).takeUnretainedValue()
        state.observeVideo(pixels, width: Int(width), height: Int(height), time: time, complete: complete != 0)
    }, { context, pcm, count, time in
        guard let context, let pcm else { return }
        let state = Unmanaged<Observation>.fromOpaque(context).takeUnretainedValue()
        state.observeAudio(pcm, frames: count, time: time)
    }, context)
    guard started == 0 else {
        logLine("Stream start failed.")
        if withExtendedLifetime(observation, { evc_stop(device) }) != 0 { return 3 }
        return 1
    }
    display?.connected(.evcDevice(revision:evc_revision(device)))
    let start = seconds()
    var previous = evc_stats()
    var stats = evc_stats()
    evc_get_stats(device, &stats)
    let selected = input == EVC_INPUT_COMPOSITE ? "Composite" : "S-Video"
    let geometry = standard == EVC_STD_PAL ? "720x576" : "720x480"
    logLine("\(selected) · configured \(geometry) (\(mode)) · audio claimed=\(stats.audio_claimed) started=\(stats.audio_started) · RMS/peak dBFS · preview opened without recording")
    var tracker = SignalTracker(configured: standard == EVC_STD_PAL ? .pal : .ntsc)
    var lastState: SignalState?
    var nextCheck = 0.0
    var nextReport = 1.0
    var previousReport = 0.0
    var reads = 0
    var failedReads = 0
    var longestRead = 0.0
    var exitCode: Int32 = 0
    while stop.wait(timeout: .now()) == .timedOut {
        // Select a new physical socket only after an orderly stop and close.
        // A failed stop overrides this request and forbids a second owner.
        if display?.changingRoute == true { exitCode = 4; break }
        var adjustment = false
        if let display, let enable = display.nextTimingChange() {
            var t = evc_timing()
            let status = evc_timing_set(device, enable ? 1 : 0, &t)
            let result: DecoderTiming
            if status == 0 { result = DecoderTiming(values: t) }
            else if status == -2 { result = DecoderTiming(error: "Restore failed. Reconnect USB.") }
            else { result = DecoderTiming(error: "Couldn’t apply timing test") }
            display.timingResult(result)
            logLine(result.label)
            adjustment = true
        } else if let display, let change = display.nextPictureChange() {
            var actual = evc_picture()
            var settings = change.bridge
            let result = evc_picture_apply(device, &settings, &actual)
            if result == 0 {
                display.pictureResult(.read(actual), error: nil)
            } else if result != -2 && evc_picture_read(device, &actual) == 0 {
                display.pictureResult(.read(actual), error: "Change failed. Check actual values.")
            } else {
                display.pictureResult(nil, error: "Check picture settings. Reconnect USB.")
            }
            adjustment = true
        }
        if adjustment {
            // Don't mix measurements from different profiles.
            observation.clearInterval()
            observation.previousY.removeAll(keepingCapacity: true)
            evc_get_stats(device, &previous)
            previousReport = seconds() - start
            nextCheck = previousReport + 0.25
            nextReport = previousReport + 1
        }
        let result = evc_poll(device, 20)
        if result != 0 || evc_alive(device) == 0 {
            display?.inputLost()
            logLine("USB stream interrupted (poll=\(result), alive=\(evc_alive(device))).")
            exitCode = 2
            break
        }
        let elapsed = seconds() - start
        if elapsed >= nextCheck || elapsed >= nextReport {
            // Synchronous USB control reads can deliver callbacks. Snapshot counters
            // and compute ages after the read so they all describe the same interval.
            let (reading, detail) = readSignal(device)
            let end = seconds() - start
            reads += 1
            if reading == nil { failedReads += 1 }
            longestRead = max(longestRead, end - elapsed)
            let state = tracker.update(reading, at: end)
            observation.check.add(state, vertical: reading?.vertical == true, vcr: reading?.vcr, color: reading?.colorLocked)
            let flags = reading.map { " (present=\($0.present ? 1 : 0) lock=\($0.locked ? 1 : 0) code=\($0.code)\(detail))" } ?? ""
            let signal = state.description + flags
            if state != lastState {
                display?.signal(state)
                logLine(String(format: "%6.3fs ", end) + signal)
                lastState = state
            }
            if end >= nextCheck { nextCheck += (floor((end-nextCheck)*4) + 1) / 4 }
            if end >= nextReport {
                evc_get_stats(device, &stats)
                report(signal: signal, observation: observation, previous: previous, stats: stats, elapsed: end,
                       interval: end - previousReport, standard: tracker.configured)
                if display?.wantsTiming == true, duration == nil,
                   streamStalled(now:start+end,started:start,video:observation.lastVideo,audio:observation.lastAudio) {
                    display?.inputLost()
                    logLine("No video or audio callbacks for five seconds. Releasing USB before reopening.")
                    exitCode = 2
                    break
                }
                previousReport = end
                previous = stats
                nextReport += floor(end - nextReport) + 1
            }
            if let duration, end >= Double(duration) { break }
        }
    }
    evc_get_stats(device, &stats)
    let stopped = withExtendedLifetime(observation) { evc_stop(device) }
    let span = (observation.spanEnd ?? 0) - (observation.firstVideo ?? 0)
    let rate = span > 0 ? String(format: "%.3f", Double(stats.frames - 1) / span) : "unknown"
    logLine("Signal checks=\(reads) failed=\(failedReads) slowest ms=" + String(format: "%.2f", longestRead * 1000))
    logLine("Total frames=\(stats.frames) incomplete=\(stats.incomplete_frames) fps=\(rate) PCM=\(stats.audio_bytes / 4) packets V/A=\(stats.iso_packets)/\(stats.audio_packets) errors V/A=\(stats.iso_errors)/\(stats.audio_errors) transfer errors V/A=\(stats.video_transfer_errors)/\(stats.audio_transfer_errors) empty audio=\(stats.audio_empty) discarded audio bytes=\(stats.audio_discarded_bytes) stop=\(stopped)")
    if stopped != 0 { return 3 }
    if probeBlueOff && evc_probe_blue_off(device, 0) != 0 {
        logLine("Could not verify restoration of normal decoder output.")
        return 3
    }
    return exitCode
}

// Standalone diagnostics share this signal. The app supplies one per open.
let stopRequest = DispatchSemaphore(value: 0)

#if !PREVIEW && !PLAYBACK_CHECK
@main
enum Monitor {
    static func main() {
        let arguments = CommandLine.arguments
        let probe = arguments.count == 5 && arguments[4] == "--probe-blue-off"
        guard arguments.count == 4 || probe, ["composite", "svideo"].contains(arguments[1]),
              ["auto", "pal", "ntsc"].contains(arguments[2]),
              let duration = Int(arguments[3]), duration > 0,
              !probe || (arguments[1] == "composite" && arguments[2] == "pal" && duration <= 180) else {
            logLine("Usage: evc-monitor composite|svideo auto|pal|ntsc SECONDS [--probe-blue-off (composite pal only, up to 180 s)]")
            exit(64)
        }
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { stopRequest.signal() }
            source.resume()
            return source
        }
        let result = withExtendedLifetime(signals) {
            run(input: arguments[1] == "svideo" ? EVC_INPUT_SVIDEO : EVC_INPUT_COMPOSITE,
                mode: arguments[2], duration: duration, probeBlueOff: probe)
        }
        exit(result)
    }
}
#endif
