// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
// Independent of USB so the same logic can be checked with saved observations.
enum VideoStandard: String {
    case pal = "PAL"
    case ntsc = "NTSC-M"
}

// Missing signal normally still gives the V2's blue video and quiet PCM.
// Only retry a stalled session after *both* callback paths have gone away.
func streamStalled(now: Double, started: Double, video: Double?, audio: Double?) -> Bool {
    let mostRecent = max(started,video ?? started,audio ?? started)
    return now-mostRecent >= 5
}

struct SignalReading {
    let present: Bool
    let locked: Bool
    let code: Int
    // Older measurements recorded only horizontal lock. Keep these replays
    // distinct from a measured failure of the vertical lock bit.
    var vertical: Bool? = nil
    // Report the chip's indication as one clue. A deck can output stable
    // PAL with no tape running, and a damaged tape can lose this indication.
    var vcr: Bool? = nil
    var colorLocked: Bool? = nil
}

enum SignalState: Equatable, CustomStringConvertible {
    case unavailable, absent, unlocked
    case unknown(Int)
    case acquiring(VideoStandard)
    case mismatch(VideoStandard)
    case stable(VideoStandard)

    var description: String {
        switch self {
        case .unavailable: return "Signal status unavailable"
        case .absent: return "No video signal"
        case .unlocked: return "Video present, waiting for sync"
        case .unknown(let code): return "Unrecognized video format (code \(code))"
        case .acquiring(let format): return "Checking \(format.rawValue) sync"
        case .mismatch(let format): return "Detected \(format.rawValue) differs from capture mode"
        case .stable(let format): return "Stable \(format.rawValue) sync"
        }
    }
}

/// One second of complete frame measurements. This describes the observed
/// decoder pattern, never a tape condition or a reason to discard a frame.
struct PictureEvidence {
    private(set) var flat = 0
    private(set) var other = 0
    private var lowDelivery = false

    // Keep sync readings separate from completed frame delivery. A 1 s bin
    // can vary by one frame at either boundary. This only changes the label.
    mutating func finish(interval: Double, standard: VideoStandard) {
        let rate = standard == .pal ? 25.0 : 30_000.0 / 1001.0
        lowDelivery = interval >= 0.8 && Double(flat + other) < interval * rate - 2
    }

    mutating func add(minY: Int, maxY: Int, chroma: Int) {
        if minY == 35 && maxY == 35 && chroma == 84 {
            flat += 1
        } else {
            other += 1
        }
    }

    // Both conditions matter. A blue source with lock can be genuine video,
    // and this decoder can deliver changing pictures while reporting no lock.
    func showsIdlePattern(for state: SignalState?) -> Bool {
        state == .absent && flat > 0 && other == 0
    }

    func title(for state: SignalState?) -> String {
        guard let state else { return "Connecting" }
        switch state {
        case .stable(let standard) where lowDelivery:
            return "\(standard.rawValue) sync · too few complete frames"
        case .mismatch where lowDelivery:
            return "Irregular video · format uncertain"
        case .absent, .unlocked, .acquiring:
            if other > 0 { return "Unstable sync · showing decoder output" }
        default: break
        }
        return state.description
    }
}

/// This describes decoder sync only. A menu or stopped player can have stable sync.
struct SignalTracker {
    let configured: VideoStandard
    private var candidate: VideoStandard?
    private var since: Double?
    private var last: Double?
    private var count = 0

    init(configured: VideoStandard) { self.configured = configured }

    mutating func update(_ reading: SignalReading?, at time: Double) -> SignalState {
        // A stall or read failure breaks continuity. Never extend a previous lock
        // through a period for which we have no measurements.
        if let last, time <= last || time - last > 0.6 { candidate = nil }
        last = time
        guard let reading else { candidate = nil; return .unavailable }
        guard reading.present else { candidate = nil; return .absent }
        guard reading.locked && reading.vertical != false else { candidate = nil; return .unlocked }
        let standard: VideoStandard
        switch reading.code {
        case 4: standard = .pal
        case 1: standard = .ntsc
        default: candidate = nil; return .unknown(reading.code)
        }
        if candidate != standard {
            candidate = standard
            since = time
            count = 0
        }
        count += 1
        guard count >= 3, let since, time - since >= 0.45 else { return .acquiring(standard) }
        return standard == configured ? .stable(standard) : .mismatch(standard)
    }
}

enum AudioState: String {
    case unclaimed = "audio unavailable"
    case notStarted = "audio stream did not start"
    case missing = "no PCM received"
    case silence = "digital silence"
    case quiet = "both channels quiet"
    case left = "activity on left only"
    case right = "activity on right only"
    case both = "activity on both channels"

    static func assess(claimed: Bool, started: Bool, frames: Int, leftRMS: Double, rightRMS: Double) -> Self {
        guard claimed else { return .unclaimed }
        guard started else { return .notStarted }
        guard frames > 0 else { return .missing }
        guard leftRMS.isFinite || rightRMS.isFinite else { return .silence }
        // Provisional display threshold in dBFS. Never gate a manual recording on loudness.
        switch (leftRMS > -55, rightRMS > -55) {
        case (true, true): return .both
        case (true, false): return .left
        case (false, true): return .right
        case (false, false): return .quiet
        }
    }
}

/// One timed observation shared between the USB worker and the preview.
/// A timing gap here describes callback delivery on this Mac, not tape damage.
struct MonitorSnapshot {
    let elapsed: Int
    let interval: Double
    let picture: PictureEvidence
    let incomplete: Int
    let longestGapMS: Double?
    let samples: Int
    let audio: AudioState
    let leftRMS: Double
    let rightRMS: Double
    let rails: Int
    let videoErrors: UInt64
    let audioErrors: UInt64
    let shortRuns: UInt64
    let longRuns: UInt64
    var check = IntervalCheck()

    var rate: Double { interval > 0 ? Double(picture.flat + picture.other) / interval : 0 }
    var quietCameraPossible: Bool {
        check.polls >= 3 && check.locked == check.polls && check.vcrReads >= 3 && check.vcrPositive == 0 &&
        samples > 0 && max(leftRMS,rightRMS) < -62 && picture.other > 0 && picture.flat == 0
    }
    var tapeFlag: Bool {
        check.polls >= 3 && check.locked == check.polls && check.vcrReads >= 3 && check.vcrPositive*4 >= check.vcrReads*3 &&
        picture.other > 0 && picture.flat == 0
    }

    static func levelFraction(_ db: Double) -> Double {
        guard db.isFinite else { return 0 }
        return min(1, max(0, (db + 80) / 80))
    }
}

// Count all polls, including a failed read that did not generate a frame.
struct IntervalCheck {
    var polls = 0
    var locked = 0
    var missing = 0
    var vcrReads = 0
    var vcrPositive = 0
    var colorReads = 0
    var colorPositive = 0
    var peakDB: Double?
    var rightPeakDB: Double?
    // Per-window transport counters for the recording log. CLI and replay
    // clients that only have signal evidence can omit these.
    var transport: [String:UInt64]?
    var whiteFullScale = 0
    static func peakText(_ peak: Double?) -> String {
        guard let peak, peak.isFinite else { return "—" }
        if peak == 0 { return "0.0 dB" }
        return peak > -0.05 ? ">−0.1 dB" : String(format:"%.1f dB",peak)
    }
    var levels = ImageLevels()
    var raster = RasterCheck()
    var meanChange: Double?
    var across: Double?
    mutating func add(_ state: SignalState, vertical: Bool, vcr: Bool? = nil, color: Bool? = nil) {
        polls += 1
        if let color {
            colorReads += 1
            if color { colorPositive += 1 }
        }
        if let vcr {
            vcrReads += 1
            if vcr { vcrPositive += 1 }
        }
        if state == .stable(.pal) && vertical { locked += 1 }
        if state == .unavailable { missing += 1 }
    }
}

// Skip border noise and the top-centre display. Sample both fields.
struct ImageLevels {
    var y = [Int](repeating: 0, count: 256)
    var count = 0
    private(set) var frames = 0
    private(set) var uniformDark = true

    mutating func add(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int) {
        frames += 1
        // A single caption or one field of a new scene can disappear in
        // the one-second histogram. Stop checking as soon as one frame fails.
        if uniformDark {
            uniformDark = width == 720 && height == 576 && Self.darkPAL(pixels)
        }
        guard width >= 160, height >= 160 else { return }
        for row in stride(from: 70, to: height-34, by: 5) {
            for x in stride(from: 40, to: width-40, by: 7) {
                y[Int(pixels[(width*row+x)*2+1])] += 1
                count += 1
            }
        }
    }

    // UYVY, excluding the same analogue borders as Viewfinder. Compare
    // 16 × 8 means within each field. A subject can stand out from its
    // neighbours even when every pixel is below the brightness limit.
    private static func darkPAL(_ pixels: UnsafePointer<UInt8>) -> Bool {
        let columns = (696-24)/16
        let samples = columns*16/2 * (560-16)/2
        var above = [Int](repeating:0,count:columns), twoAbove = [Int](repeating:0,count:columns)
        for field in 0...1 {
            var u = 0, v = 0
            for y in stride(from:16+field,to:560,by:16) {
                var previous = 0, twoBack = 0
                for column in 0..<columns {
                    let start = UnsafeRawPointer(pixels + (y*720+24+column*16)*2)
                    var luma = 0, cb = 0, cr = 0
                    for dy in 0...1 {
                        for dx in 0...1 {
                            let tile = start.advanced(by:dy*8*720*2+dx*16)
                            guard let sum = darkTile(tile) else { return false }
                            luma += sum.y
                            cb += sum.u
                            cr += sum.v
                        }
                    }
                    // A small chroma spike is common in analogue noise.
                    // A tint across the whole block is stronger evidence.
                    // A boundary through the middle of a block halves its
                    // contrast. Compare one more block away in both axes.
                    guard (120*64...136*64).contains(cb), (120*64...136*64).contains(cr),
                          column == 0 || abs(luma-previous) <= 5*128,
                          column < 2 || abs(luma-twoBack) <= 5*128,
                          y < 32 || abs(luma-above[column]) <= 5*128,
                          y < 48 || abs(luma-twoAbove[column]) <= 7*128 else { return false }
                    u += cb
                    v += cr
                    twoBack = previous
                    previous = luma
                    twoAbove[column] = above[column]
                    above[column] = luma
                }
            }
            // A uniform tint can have little local contrast.
            let neutral = 124*samples...132*samples
            if !neutral.contains(u) || !neutral.contains(v) { return false }
        }
        return true
    }

    // Examine all pixels in 8 × 4 field samples. A line or caption can
    // brighten one row or column while barely changing the block average.
    private static func darkTile(_ start: UnsafeRawPointer) -> (y: Int, u: Int, v: Int)? {
        let low = SIMD16<UInt8>(108,0,108,0,108,0,108,0,108,0,108,0,108,0,108,0)
        let high = SIMD16<UInt8>(148,80,148,80,148,80,148,80,148,80,148,80,148,80,148,80)
        var sum = SIMD16<UInt16>.zero
        for row in 0..<4 {
            let samples = start.loadUnaligned(fromByteOffset:row*2*720*2,as:SIMD16<UInt8>.self)
            if any(samples .< low) || any(samples .> high) { return nil }
            let wide = SIMD16<UInt16>(truncatingIfNeeded:samples)
            if wide.oddHalf.wrappedSum() > 48*8 { return nil }
            sum &+= wide
        }
        let y = Int(sum.oddHalf.wrappedSum())
        let u = Int(sum.evenHalf.evenHalf.wrappedSum())
        let v = Int(sum.evenHalf.oddHalf.wrappedSum())
        guard sum.oddHalf.max() <= 48*4, y <= 32*32,
              (116*16...140*16).contains(u), (116*16...140*16).contains(v) else { return nil }
        return (y,u,v)
    }

    func quantile(_ q: Double) -> Int {
        let target = max(1, Int(ceil(Double(count)*q)))
        var n = 0
        for (index, amount) in y.enumerated() {
            n += amount
            if n >= target { return index }
        }
        return 0
    }
    var range: String { count == 0 ? "—" : "\(quantile(0.01))–\(quantile(0.99))" }
    var limits: String {
        guard count > 0 else { return "—" }
        let k = 100.0 / Double(count)
        return String(format: "%.2f / %.2f%%", Double(y[0]+y[1])*k, Double(y[254]+y[255])*k)
    }
}

// Relative picture diagnostics. A diagonal edge in the subject can contribute
// to displacement. These measurements never decide which frames to capture.
struct RasterCheck {
    var comparisons = 0, chroma = 0, frames = 0, slanted = 0
    var delta: Double? { comparisons == 0 ? nil : Double(chroma) / Double(comparisons) }
    mutating func add(_ buffer: UnsafePointer<UInt8>, width: Int, height: Int) {
        guard width >= 240, height >= 120 else { return }
        var plus = 0, minus = 0, rows = 0
        for y in stride(from: 40, to: height - 48, by: 14) {
            let top = buffer + 2 * y * width, bottom = top + 16 * width
            var u = 0, v = 0, n = 0
            for x in stride(from: 48, to: width - 48, by: 12) {
                u += Int(top[2*x]) - Int(bottom[2*x])
                v += Int(top[2*x+2]) - Int(bottom[2*x+2])
                n += 1
            }
            comparisons += 2*n
            chroma += abs(u) + abs(v)
            // Look for a consistent displacement across most of the picture
            // eight scan lines apart within one field. Prefer zero on ties.
            var best = Int.max, shift = 0, unshifted = 0
            for dx in [0, -2, 2, -4, 4, -6, 6, -8, 8, -10, 10, -12, 12] {
                var difference = 0
                for x in stride(from: 48, to: width - 48, by: 12) {
                    difference += abs(Int(top[2*x+1]) - Int(bottom[2*(x+dx)+1]))
                }
                if dx == 0 { unshifted = difference }
                if difference < best { best = difference; shift = dx }
            }
            rows += 1
            if unshifted > 4*n && best*10 < unshifted*8 {
                if shift >= 2 { plus += 1 }
                if shift <= -2 { minus += 1 }
            }
        }
        if max(plus, minus)*2 > rows { slanted += 1 }
        frames += 1
    }
}

/// Display observations only. Never infer speed, start/stop, or the absence
/// of a recording on a cassette from a short decoder or audio measurement.
struct RecentInput {
    let rows: [MonitorSnapshot]
    // Compare only stable tape intervals. Contrast or timing changes clear
    // the recent history. A stopped lens, menu or idle field would dilute it.
    struct TapeLevels {
        var intervals = 0, nearWhite = 0, nearBlack = 0, samples = 0, hot = 0
        var peak: Double?
        var fullScale = 0, hits = 0
        var limits: String {
            guard samples > 0 else { return "—" }
            return String(format:"%.2f / %.2f%%",100*Double(nearBlack)/Double(samples),100*Double(nearWhite)/Double(samples))
        }
        var peakText: String {
            IntervalCheck.peakText(peak) + (hits > 0 ? " · \(hits) s max" : "")
        }
    }
    var tapeLevels: TapeLevels {
        var result = TapeLevels()
        for r in rows.suffix(60) {
            let c = r.check, levels = c.levels
            guard c.polls >= 3, c.locked == c.polls, c.vcrReads >= 3, c.vcrPositive*4 >= c.vcrReads*3,
                  r.picture.flat == 0, r.picture.other > 0, levels.count > 0 else { continue }
            let white = levels.y[254] + levels.y[255]
            result.intervals += 1
            result.fullScale += c.whiteFullScale
            if c.whiteFullScale > 0 { result.hits += 1 }
            result.nearWhite += white
            result.nearBlack += levels.y[0]+levels.y[1]
            result.samples += levels.count
            if white*100 >= levels.count { result.hot += 1 }
            if let peak = c.peakDB, peak.isFinite { result.peak = max(peak,result.peak ?? peak) }
        }
        return result
    }

    var cue: String? {
        let pair = rows.suffix(2)
        guard pair.count == 2, let a = pair.first, let b = pair.last, a.elapsed+1 == b.elapsed else { return nil }
        let latest = PlaybackEvidence(b)
        guard latest == PlaybackEvidence(a) else { return nil }
        switch latest {
        case .movingWithAudio: return "PAL · moving picture and sound"
        case .quietSource: return "PAL · quiet input, no VCR flag"
        default: return nil
        }
    }
    var faintSteadyLeft: Bool {
        let last = rows.suffix(4)
        guard last.count == 4, let start = last.first?.elapsed else { return false }
        for (i, row) in last.enumerated() {
            guard row.elapsed == start + i, (0.8...1.2).contains(row.interval),
                  row.audio == .left, row.samples > 0, row.audioErrors == 0,
                  row.picture.flat > 0, row.picture.other == 0, row.check.locked == 0,
                  (-55.0 ... -45.0).contains(row.leftRMS) else { return false }
        }
        let levels = last.map { $0.leftRMS }
        return levels.max()! - levels.min()! <= 1.5
    }

    var vcrReading: String {
        guard let check = rows.last?.check, check.vcrReads > 0 else { return "—" }
        return "\(check.vcrPositive) of \(check.vcrReads)"
    }
}

/// One-second observations. Keep the requested Play interval separate from
/// startup, preparation and Stop. Times can't verify physical button presses.
struct PlaybackSummary {
    static let prep = 3
    static let stopAt = prep + 12
    static let duration = stopAt + 4
    var windows = 0, locked = 0, audio = 0, changing = 0, steady = 0
    // Same one-second interval. This cannot establish content or A/V timing.
    var audioWithLock = 0
    var complete = 0, incomplete = 0, failedReads = 0
    var usbErrors: UInt64 = 0
    var seconds = 0.0
    var gap = 0.0
    mutating func add(_ s: MonitorSnapshot, menu: Bool) {
        guard menu || (s.elapsed > Self.prep && s.elapsed <= Self.stopAt) else { return }
        windows += 1
        seconds += s.interval
        complete += s.picture.flat + s.picture.other
        incomplete += s.incomplete
        usbErrors += s.videoErrors + s.audioErrors
        failedReads += s.check.missing
        gap = max(gap, s.longestGapMS ?? 0)
        let held = s.check.polls >= 3 && s.check.polls == s.check.locked
        if held { locked += 1 }
        if [.both, .left, .right].contains(s.audio) {
            audio += 1
            if held { audioWithLock += 1 }
        }
        // The Panasonic's counter over black reached 3.10 luma codes of
        // frame-to-frame change (run 39). Keep a margin above that noise.
        // This display hint can miss subtle motion. Never gate frames on it.
        let varied = (s.check.meanChange ?? 0) > 4 && (s.check.across ?? 0) > 1
        if varied { changing += 1 }
        if held && varied && s.interval >= 0.8 && s.interval <= 1.2 &&
            s.rate >= 23 && s.rate <= 27 && s.incomplete == 0 &&
            s.shortRuns == 0 && s.longRuns == 0 && s.videoErrors == 0 &&
            s.picture.flat == 0 && (s.longestGapMS ?? .infinity) < 70 {
            steady += 1
        }
    }
}

// A count of locked intervals alone can understate what the user sees.
// Compare the input polls to delivered frames and PCM on separate lanes.
// No picture, sound, new history buffer or change to the recording gate.
struct DeliveryHistory {
    let rows: [MonitorSnapshot]
    let summary: PlaybackSummary
    let silentInput: Int
    let idleFrames: Int
    let lowRate: Int
    let soundFrames: Int
    let polls: Int
    let lockedPolls: Int
    init(_ samples: [MonitorSnapshot]) {
        rows = Array(samples.suffix(60))
        summary = rows.reduce(into:PlaybackSummary()) { $0.add($1,menu:true) }
        idleFrames = rows.reduce(0) { $0+$1.picture.flat }
        silentInput = rows.filter { $0.samples == 0 }.count
        lowRate = rows.filter { $0.interval >= 0.8 && $0.rate < 23 }.count
        soundFrames = rows.reduce(0) { $0+$1.samples }
        polls = rows.reduce(0) { $0+$1.check.polls }
        lockedPolls = rows.reduce(0) { $0+$1.check.locked }
    }
    var message: String {
        if rows.isEmpty { return "Waiting for the first reading." }
        if summary.usbErrors > 0 { return "The Mac reported USB errors. Finish any recording before checking the connection." }
        if idleFrames > 0 {
            return "The decoder sent its blue idle pattern. It can send blue frames at the normal frame rate. Check the picture before recording."
        }
        if summary.incomplete > 0 || lowRate > 0 || summary.gap >= 70 {
            return "Some frames arrived late or incomplete. Check the recording report for timing changes."
        }
        if silentInput > 0 { return "Some readings had no audio packets. Check the audio input before a long recording." }
        if summary.failedReads > 0 || polls == 0 { return "Tape Shelf couldn’t read the signal in some intervals. Check the picture and audio meters." }
        if summary.locked < rows.count {
            return "PAL sync varied while frames kept arriving. Check the picture for distortion."
        }
        if summary.audio == 0 { return "PAL sync held. The audio came in at quiet levels. Check the scene and the white plug." }
        return "PAL sync held and the audio meters moved. Check that the tape is playing."
    }
}

struct FrameTiming {
    private var last: UInt64?
    private(set) var maxGapMS: Double?

    mutating func complete(at timeNS: UInt64) {
        if let last, timeNS > last {
            maxGapMS = max(maxGapMS ?? 0, Double(timeNS - last) / 1e6)
        }
        last = timeNS
    }

    // Keep the preceding arrival for a gap across interval boundaries.
    mutating func nextInterval() { maxGapMS = nil }
}

// Local to this PAL composite path. These describe what the decoder and
// meters saw, never the cassette's physical position or format.
enum PlaybackEvidence: String, Equatable {
    case movingWithAudio, tapeSignal, quietSource, idle, uncertain
    init(_ s: MonitorSnapshot) {
        let c = s.check
        guard (0.8...1.2).contains(s.interval), c.polls >= 3, c.missing == 0,
              s.videoErrors == 0, s.audioErrors == 0, s.samples > 0,
              s.rate >= 22, s.rate <= 28 else { self = .uncertain; return }
        let sound = max(s.leftRMS,s.rightRMS)
        let quiet = sound < -62 && (s.audio == .quiet || s.audio == .silence)
        guard c.vcrReads >= 3 else { self = .uncertain; return }
        if c.vcrPositive == 0 && quiet {
            if s.picture.flat > 0 && s.picture.other == 0 && c.locked == 0 { self = .idle; return }
            if c.locked == c.polls && s.picture.flat == 0 && (c.meanChange ?? 99) <= 3.5 {
                self = .quietSource
                return
            }
        }
        guard c.locked == c.polls, c.vcrPositive*4 >= c.vcrReads*3,
              s.picture.flat == 0, s.picture.other > 0 else { self = .uncertain; return }
        if (c.meanChange ?? 0) > 4 && (c.across ?? 0) > 1 && sound > -50 &&
            [.left,.right,.both].contains(s.audio) && s.incomplete == 0 {
            self = .movingWithAudio
        } else { self = .tapeSignal }
    }
}

// Describes the input only. Never stops the recorder or edits a tape.
// The Panasonic emits the decoder's idle signature with a persistent VCR
// flag and a faint, steady audio floor. The hardware cannot confirm
// cassette presence or distinguish an ejection from the end of a scene.
struct BlankReading: Equatable, Sendable {
    enum Phase: String, Sendable { case watching, idle, noPicture, likelyBlank, possibleEnd }
    var phase: Phase = .watching
    var observedPlayback = false
    var durationMS = 0
    var seconds: Int { durationMS/1000 }
    var headline: String? {
        switch phase {
        case .noPicture: return "No recorded picture detected here"
        case .likelyBlank: return "Likely blank section"
        case .possibleEnd: return "Possible end of recording"
        default: return nil
        }
    }
    var detail: String {
        let duration = seconds >= 60 ? String(format:"%d:%02d",seconds/60,seconds%60) : "\(seconds) s"
        return "\(duration) of idle video and low sound. More scenes may follow."
    }
}

struct BlankDetector {
    private var last: Int?
    private var good = 0, stopped = 0, elapsedMS = 0
    private var observed = false
    private var quietLevels = [Double]()
    mutating func add(_ s: MonitorSnapshot) -> BlankReading {
        if let last, last+1 != s.elapsed { self = BlankDetector() }
        last = s.elapsed
        let c = s.check
        guard (0.8...1.2).contains(s.interval), c.polls >= 3, c.missing == 0,
              s.audioErrors == 0, s.videoErrors == 0, s.samples > 0,
              (45_000...51_000).contains(Double(s.samples)/s.interval),
              s.rate >= 23, s.rate <= 27, s.incomplete == 0,
              s.shortRuns == 0, s.longRuns == 0, (s.longestGapMS ?? .infinity) < 70 else {
            elapsedMS = 0; good = 0; stopped = 0; quietLevels.removeAll()
            if s.audioErrors > 0 || s.videoErrors > 0 || s.samples == 0 || s.interval > 1.2 { observed = false }
            return BlankReading(observedPlayback:observed)
        }
        good = PlaybackEvidence(s) == .movingWithAudio ? good+1 : 0
        if good >= 2 { observed = true }
        stopped = c.locked == c.polls && c.vcrReads >= 3 && c.vcrPositive == 0 ? stopped+1 : 0
        if stopped >= 2 { observed = false }
        let level = max(s.leftRMS,s.rightRMS)
        guard s.picture.flat > 0, s.picture.other == 0, c.locked == 0,
              c.vcrReads >= 3, c.vcrPositive*4 >= c.vcrReads*3,
              s.audio != .missing, s.audio != .notStarted, s.audio != .unclaimed,
              !s.leftRMS.isNaN, !s.rightRMS.isNaN, level <= -48,
              (c.peakDB ?? -.infinity) <= -32, (c.rightPeakDB ?? -.infinity) <= -32,
              s.rails == 0 else {
            elapsedMS = 0; quietLevels.removeAll()
            return BlankReading(observedPlayback:observed)
        }
        // A faint changing soundtrack can reach the same average as hiss.
        // Treat tiny digital/silence-level differences below -62 as quiet.
        quietLevels.append(max(-62,level))
        if quietLevels.count > 8 { quietLevels.removeFirst() }
        if quietLevels.max()! - quietLevels.min()! > 3.0 {
            quietLevels = [max(-62,level)]
            elapsedMS = 0
        }
        elapsedMS += Int((s.interval*1000).rounded())
        let phase: BlankReading.Phase
        if elapsedMS < 15_000 { phase = .idle }
        else if !observed { phase = .noPicture }
        else if elapsedMS < 45_000 { phase = .likelyBlank }
        else { phase = .possibleEnd }
        return BlankReading(phase:phase,observedPlayback:observed,durationMS:elapsedMS)
    }
}

// Both the start and the end rules are opt-in. The latter requires a
// previously witnessed moving tape and sound, then the same quiet state
// for 20 complete intervals before a separate, cancellable countdown.
struct PlaybackGate {
    enum Decision: Equatable {
        case none, start, countdown(Int), finish
    }
    private var last: Int?
    private var previous: PlaybackEvidence?
    private var good = 0
    private var quiet = 0
    private var observed = false
    private var suppressed = false

    mutating func keepRecording() { suppressed = true; quiet = 0 }
    mutating func add(_ s: MonitorSnapshot, armed: Bool, endSeconds: Int?) -> Decision {
        let evidence = PlaybackEvidence(s)
        if let last, s.elapsed != last+1 { good = 0; quiet = 0 }
        last = s.elapsed
        defer { previous = evidence }
        if evidence == .movingWithAudio {
            good += 1
            quiet = 0
            if good >= 2 {
                observed = true
                suppressed = false
                if armed { return .start }
            }
            return .none
        }
        good = 0
        guard !armed, let endSeconds, observed, !suppressed, evidence == .idle || evidence == .quietSource else {
            quiet = 0
            return .none
        }
        quiet = previous == evidence ? quiet + 1 : 1
        guard quiet >= 20 else { return .none }
        let remaining = endSeconds - (quiet - 20)
        if remaining <= 0 { suppressed = true; return .finish }
        return .countdown(remaining)
    }
}
