// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import Darwin

// One measured interval on the original recording clock. The name describes
// the signal. None of these readings can prove where a physical tape ends.
struct TapeSample: Equatable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case program, motion, sound, idle, dark, still, camera, unknown
        fileprivate var minimumMS: Int? {
            switch self {
            case .idle: return 8_000
            case .dark: return 12_000
            case .camera: return 20_000
            case .still: return 30_000
            default: return nil
            }
        }
    }

    fileprivate enum Picture: Equatable, Sendable {
        case unverified, stable, moving, unstable, held, decoderBlue

        var playbackCheck: TapePlaybackCheck.Kind? {
            switch self {
            case .unstable: return .unstable
            case .held: return .held
            default: return nil
            }
        }
    }

    // Independent of the editing classification. Some players keep PAL
    // sync when switching from tape to a very dark, noisy camera signal.
    enum PALInput: Equatable, Sendable {
        case other, tape, switching, darkNoise(left: Double, right: Double)
    }
    private(set) var palInput = PALInput.other
    fileprivate(set) var startMS: Int
    fileprivate(set) var endMS: Int
    fileprivate(set) var kind: Kind
    fileprivate var picture: Picture = .unverified
    // Analog noise can register as movement in a black picture. Keep the
    // motion classification for editing. Only the manual
    // playback checklist uses this extra observation.
    fileprivate var darkMotion = false
    var videoLost: Bool { picture == .decoderBlue }
    let rmsDB: Double?
    let peakDB: Double?
    let motion: Double?
    let leftFloorDB: Double
    let rightFloorDB: Double
    var noiseFloorDB: Double { max(leftFloorDB,rightFloorDB) }
    var material: Bool { kind == .program || kind == .motion || kind == .sound }
    // A held, textured picture can bracket a change of scene even with
    // silent audio. Keep the stricter program test for auto-finish and trim.
    var sceneContext: Bool { material || kind == .still }
    var movingWithSound: Bool { kind == .program }

    init(startMS: Int, endMS: Int, kind: Kind, rmsDB: Double? = nil,
         peakDB: Double? = nil, motion: Double? = nil) {
        self.startMS = startMS
        self.endMS = endMS
        self.kind = kind
        if kind == .program || kind == .motion { picture = .moving }
        else if kind == .still { picture = .stable }
        else if kind == .idle { picture = .decoderBlue }
        self.rmsDB = rmsDB
        self.peakDB = peakDB
        self.motion = motion
        leftFloorDB = max(-62,rmsDB ?? -62)
        rightFloorDB = -62
    }

    init(_ reading: CaptureReading, startMS: Int, endMS: Int) {
        self.startMS = startMS
        self.endMS = endMS
        rmsDB = [reading.leftRMSDBFS,reading.rightRMSDBFS].compactMap { $0 }.max()
        peakDB = [reading.leftPeakDBFS,reading.rightPeakDBFS].compactMap { $0 }.max()
        motion = reading.meanLumaChange
        leftFloorDB = max(-62,reading.leftRMSDBFS ?? -62)
        rightFloorDB = max(-62,reading.rightRMSDBFS ?? -62)
        let rms = rmsDB ?? -.infinity, peak = peakDB ?? -.infinity
        let valid = Self.validInput(reading,rms:rms)
        let steady = valid && Self.steadyDelivery(reading)
        if steady {
            picture = Self.assessPicture(reading,rms:rms,peak:peak)
            kind = Self.classify(reading,rms:rms,peak:peak,picture:picture)
            if kind == .motion, picture == .moving, !reading.tapeFlag,
               reading.vcrPolls >= 3, reading.vcr == 0, rms <= -60, peak <= -48,
               reading.lumaSamples > 0, let lo = reading.lumaP01, let hi = reading.lumaP99 {
                darkMotion = lo >= 0 && hi >= lo && hi <= 32
            }
        } else {
            kind = .unknown
        }
        if valid {
            palInput = Self.palInput(reading,kind:kind,steady:steady)
        }
    }

    fileprivate mutating func exclude() {
        kind = .unknown
        picture = .unverified
        darkMotion = false
        palInput = .other
    }

    // Missing audio packets or incomplete peak measurements must never be
    // interpreted as digital silence. The writer omits both numbers for a
    // channel entirely at zero. Stereo PCM always contains both channels.
    private static func valid(_ rms: Double?, _ peak: Double?) -> Bool {
        if rms == nil && peak == nil { return true }
        guard let rms, let peak else { return false }
        return (-180...0).contains(rms) && (-180...0).contains(peak) && rms <= peak + 0.001
    }

    private static func validInput(_ m: CaptureReading, rms: Double) -> Bool {
        guard (800...1_200).contains(m.intervalMS), (3...32).contains(m.polls),
              (0...m.polls).contains(m.stablePAL), m.failedReads == 0,
              (0...m.polls).contains(m.vcrPolls), (0...m.vcrPolls).contains(m.vcr),
              (0...m.polls).contains(m.colourPolls), (0...m.colourPolls).contains(m.colour),
              m.idleFrames >= 0, m.idleFrames <= m.videoFrames,
              (23...27).contains(Double(m.videoFrames)*1000/Double(m.intervalMS)),
              let gap = m.longestFrameMS, gap > 0, gap.isFinite,
              (45...51).contains(Double(m.pcmFrames)/Double(m.intervalMS)),
              m.incompleteFrames == 0, m.videoUSBErrors == 0, m.audioUSBErrors == 0,
              !m.flags.contains(where:{ ["usbErrors","missingPCM","incompleteVideo","lineShift"].contains($0) }),
              !(m.transport?.contains(where:{ ($0.key.hasSuffix("Errors") || $0.key == "audioDiscardedBytes") && $0.value > 0 }) ?? false),
              m.leftFullScale >= 0, m.rightFullScale >= 0,
              valid(m.leftRMSDBFS,m.leftPeakDBFS), valid(m.rightRMSDBFS,m.rightPeakDBFS)
        else { return false }
        switch m.audioStatus {
        case "audio unavailable", "audio stream did not start", "no PCM received": return false
        case "digital silence": return !rms.isFinite
        default: return rms.isFinite
        }
    }

    private static func steadyDelivery(_ m: CaptureReading) -> Bool {
        (m.longestFrameMS ?? .infinity) < 70 && m.shortFields == 0 && m.longFields == 0 &&
        !m.flags.contains("fieldLength") && !m.flags.contains("lowDelivery")
    }

    private static func palInput(_ m: CaptureReading, kind: Kind, steady: Bool) -> PALInput {
        guard m.stablePAL == m.polls, m.vcrPolls == m.polls, m.colourPolls == m.polls,
              m.idleFrames == 0, m.analysedFrames == m.videoFrames, m.slantedFrames == 0,
              m.lumaSamples > 0, let lo = m.lumaP01, let hi = m.lumaP99, lo >= 0, lo <= hi, hi <= 255,
              let motion = m.meanLumaChange, (0...255).contains(motion),
              let detail = m.spatialLumaDifference, (0...255).contains(detail),
              let chroma = m.chromaRowDifference, (0...255).contains(chroma),
              let left = m.leftRMSDBFS, let right = m.rightRMSDBFS,
              let leftPeak = m.leftPeakDBFS, let rightPeak = m.rightPeakDBFS,
              m.leftFullScale == 0, m.rightFullScale == 0, let audio = m.audioStatus
        else { return .other }
        if m.vcr == 0 {
            // Every counted second needs measured stereo, a neutral picture
            // in both fields and a little noise. Protect frozen black, muted
            // inputs, fine detail and even a single short sound on one side.
            guard steady, m.flags.isEmpty, m.colour == m.polls, !m.tapeFlag, m.quietCamera,
                  m.uniformDark == true, hi <= 32, (3...24).contains(hi-lo),
                  (0.5...4).contains(motion), (0.5...6).contains(detail), chroma <= 0.5,
                  audio == "both channels quiet", max(left,right) <= -68,
                  max(leftPeak,rightPeak) <= -48 else { return .other }
            return .darkNoise(left:left,right:right)
        }
        let audible = ["activity on left only","activity on right only","activity on both channels"].contains(audio)
        if m.vcr < m.vcrPolls {
            // A switch can disturb a field. EndWatch can bridge one mixed
            // reading but never credits it to either playback or idle time.
            guard audible || audio == "both channels quiet", (m.longestFrameMS ?? .infinity) <= 100,
                  m.longFields <= 2, m.shortFields <= 2 - m.longFields,
                  m.flags.allSatisfy({ ["fieldLength","lowDelivery","highlightLimit","shadowLimit"].contains($0) })
            else { return .other }
            return .switching
        }
        guard steady, m.tapeFlag, !m.quietCamera, kind == .program || kind == .sound,
              audible, max(left,right) > -50, hi > 48, detail > 1,
              m.flags.allSatisfy({ $0 == "highlightLimit" || $0 == "shadowLimit" }) else { return .other }
        return .tape
    }

    private static func classify(_ m: CaptureReading, rms: Double, peak: Double, picture: Picture) -> Kind {
        let low = rms <= -48 && peak <= -32 && m.leftFullScale == 0 && m.rightFullScale == 0
        // A soundtrack stays protected in Smart Trim even when the user
        // explicitly chooses to finish on video loss alone.
        if m.entirelyIdle && m.stablePAL == 0 {
            guard low else { return .sound }
            return picture == .decoderBlue ? .idle : .unknown
        }
        guard m.idleFrames == 0, m.stablePAL == m.polls else { return low ? .unknown : .sound }
        guard let motion = m.meanLumaChange, (0...255).contains(motion) else { return low ? .unknown : .sound }
        if !low {
            if motion > 4, (m.spatialLumaDifference ?? 0) > 1, rms > -50 { return .program }
            return .sound
        }
        // Protect quiet motion. Preserve title cards and dark scenes by
        // surfacing only long stretches as inspection-only candidates.
        if motion > 1.5 { return .motion }
        if m.lumaSamples > 0, let lo = m.lumaP01, let hi = m.lumaP99,
           lo >= 0, hi >= lo, hi <= 30, hi - lo <= 12 { return .dark }
        if m.vcrPolls >= 3 && m.vcr == 0 && rms < -62 { return .camera }
        return .still
    }

    // Transport was healthy. The decoder's exact idle signature has Y
    // min/max 35 and chroma excursion 84. Locked blue can be recorded video.
    private static func assessPicture(_ m: CaptureReading, rms: Double, peak: Double) -> Picture {
        if m.entirelyIdle, m.stablePAL == 0, m.vcrPolls >= 3,
           m.vcr == 0 || m.vcr*4 >= m.vcrPolls*3,
           m.lumaP01.map({ $0 == 35 }) ?? true, m.lumaP99.map({ $0 == 35 }) ?? true {
            return .decoderBlue
        }
        if m.polls-m.stablePAL >= 2 && m.idleFrames < m.videoFrames { return .unstable }
        guard m.stablePAL == m.polls, m.idleFrames == 0,
              let motion = m.meanLumaChange, (0...255).contains(motion),
              let spatial = m.spatialLumaDifference, spatial > 1, spatial <= 255 else { return .unverified }
        if motion > 1.5 { return .moving }
        if motion <= 0.5, rms <= -58, peak <= -42, m.leftFullScale == 0, m.rightFullScale == 0,
           m.lumaSamples > 0, let lo = m.lumaP01, let hi = m.lumaP99,
           lo >= 0, hi <= 255, hi-lo >= 12 { return .held }
        return .stable
    }
}

struct TapePlaybackCheck: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case unstable, held, darkMotion }
    static let minimumDarkMS = 60_000
    let kind: Kind
    let interval: Range<Int>
}

// All intervals are half-open source times. A suggestion is an invitation
// to review. before/after indicate sustained motion AND sound elsewhere.
struct TapeRun: Equatable, Identifiable, Sendable {
    var id: Int { startMS }
    let startMS: Int
    let endMS: Int
    let kind: TapeSample.Kind
    let protected: Bool
    let suggested: Bool
    let before: Bool
    let after: Bool
    var stableAudio = true
    var durationMS: Int { endMS-startMS }
}

struct TapeActivity: Equatable, Sendable {
    let durationMS: Int
    let samples: [TapeSample]
    let runs: [TapeRun]
    let coveredMS: Int
    let hasMaterial: Bool
    let suggestedMS: Int
    let playbackChecks: [TapePlaybackCheck]

    init(durationMS: Int, samples: [TapeSample], bookmarks: [Int] = []) {
        let length = ArchiveSession.times.contains(durationMS) ? durationMS : 0
        self.durationMS = length
        let rows = Self.timeline(samples,length:length)
        self.samples = rows
        playbackChecks = Self.playbackChecks(rows)
        var known = 0, active = 0
        var first: Int?, last: Int?
        for sample in rows {
            if sample.kind != .unknown { known += sample.endMS - sample.startMS }
            if sample.movingWithSound {
                active += sample.endMS - sample.startMS
                if active >= 2_000 {
                    if first == nil { first = sample.endMS }
                    last = sample.endMS
                }
            } else { active = 0 }
        }
        hasMaterial = first != nil
        coveredMS = known
        let marks = bookmarks.filter { (0...length).contains($0) }.sorted()
        var mark = 0, index = 0
        var candidates = [TapeRun]()
        while index < rows.count {
            let begin = rows[index]
            index += 1
            guard let threshold = begin.kind.minimumMS else { continue }
            var leftMin = begin.leftFloorDB, leftMax = leftMin
            var rightMin = begin.rightFloorDB, rightMax = rightMin
            while index < rows.count && rows[index].kind == begin.kind {
                let next = rows[index]
                leftMin = min(leftMin,next.leftFloorDB)
                leftMax = max(leftMax,next.leftFloorDB)
                rightMin = min(rightMin,next.rightFloorDB)
                rightMax = max(rightMax,next.rightFloorDB)
                index += 1
            }
            let start = begin.startMS, end = rows[index-1].endMS
            guard end-start >= threshold else { continue }
            while mark < marks.count && marks[mark] < start-2_000 { mark += 1 }
            let marked = mark < marks.count && marks[mark] <= end+2_000
            let steady = max(leftMax-leftMin,rightMax-rightMin) <= 3
            let before = first.map { $0 <= start } ?? false
            let after = last.map { $0 > end } ?? false
            let suggest = begin.kind == .idle && end-start >= 15_000 && (before || after) && steady && !marked
            candidates.append(TapeRun(startMS:start,endMS:end,kind:begin.kind,protected:marked,
                suggested:suggest,before:before,after:after,stableAudio:steady))
        }
        runs = candidates
        suggestedMS = candidates.reduce(0) { $0 + ($1.suggested ? $1.durationMS : 0) }
    }

    private static func playbackChecks(_ rows: [TapeSample]) -> [TapePlaybackCheck] {
        func sustainedPicture(from start: Int, step: Int, requiresMotion: Bool) -> Bool {
            var index = start, duration = 0
            while rows.indices.contains(index) {
                let row = rows[index]
                guard row.picture == .moving || (!requiresMotion && row.picture == .stable) else { break }
                duration += row.endMS-row.startMS
                if duration >= 2_000 { return true }
                index += step
            }
            return false
        }
        var checks = [TapePlaybackCheck]()
        var index = 0
        while index < rows.count {
            let first = index
            index += 1
            if rows[first].darkMotion {
                while index < rows.count && rows[index].darkMotion { index += 1 }
                let interval = rows[first].startMS..<rows[index-1].endMS
                if interval.count >= TapePlaybackCheck.minimumDarkMS {
                    checks.append(TapePlaybackCheck(kind:.darkMotion,interval:interval))
                }
                continue
            }
            guard let kind = rows[first].picture.playbackCheck else { continue }
            while index < rows.count && rows[index].picture.playbackCheck == kind { index += 1 }
            let interval = rows[first].startMS..<rows[index-1].endMS
            let requiresMotion = kind == .held
            let duration = requiresMotion ? 4_000...25_000 : 1_800...20_000
            guard duration.contains(interval.count),
                  sustainedPicture(from:first-1,step:-1,requiresMotion:requiresMotion),
                  sustainedPicture(from:index,step:1,requiresMotion:requiresMotion) else { continue }
            checks.append(TapePlaybackCheck(kind:kind,interval:interval))
        }
        return checks
    }

    // Preserve holes explicitly. Overlapping, contradictory observations
    // cannot supply reliable trim evidence even when one is idle.
    private static func timeline(_ input: [TapeSample], length: Int) -> [TapeSample] {
        var rows = [TapeSample]()
        var next = 0
        func unknown(_ start: Int, _ end: Int) {
            guard end > start else { return }
            if rows.last?.kind == .unknown && rows.last?.picture == .unverified { rows[rows.count-1].endMS = end }
            else { rows.append(TapeSample(startMS:start,endMS:end,kind:.unknown)) }
        }
        for var row in input.sorted(by:{ $0.startMS < $1.startMS }) {
            row.startMS = max(0,row.startMS)
            row.endMS = min(row.endMS,length)
            guard row.endMS > row.startMS else { continue }
            if row.startMS < next {
                let previous = rows.removeLast()
                next = max(next,row.endMS)
                unknown(previous.startMS,next)
                continue
            }
            unknown(next,row.startMS)
            if row.kind == .unknown && row.picture == .unverified { unknown(row.startMS,row.endMS) }
            else { rows.append(row) }
            next = row.endMS
        }
        unknown(next,length)
        return rows
    }
}

extension TapeActivity {
    static func read(folder: URL, session: ArchiveSession, bookmarks: [Int] = [],
                     check: () throws -> Void = {}) throws -> TapeActivity {
        let rows = try RecordingSignals.read(folder:folder,session:session,check:check)
        return TapeActivity(durationMS:session.lengthMS,samples:rows,bookmarks:bookmarks+session.moments.map(\.atMS))
    }
}

// The two review tools may read the same verified measurements. Only
// Smart Trim groups them into runs and considers exclusions or bookmarks.
enum RecordingSignals {
    // Read the fixed sibling file only. Hash and decode the same bytes,
    // returning no suggestions until the whole file and its counts match.
    // Cancellation is checked between 64 KiB reads. A three-hour log needs
    // only its compact sample values after each chunk is decoded.
    static func read(folder: URL, session: ArchiveSession, check: () throws -> Void) throws -> [TapeSample] {
        try check()
        let length = session.lengthMS
        guard session.finished, length > 0, ArchiveSession.times.contains(length) else {
            throw ArchiveError("Finish or recover this recording before reviewing quiet sections.")
        }
        guard let info = session.captureLog, info.file == CaptureLogInfo.filename,
              info.schemaVersion == 1, info.issue == nil, let seal = info.sha256,
              seal.utf8.count == 64, info.entries >= 2, info.measurements >= 0 else {
            throw ArchiveError("This capture has no complete signal log. Review the picture and sound manually.")
        }
        let file = folder.appendingPathComponent(CaptureLogInfo.filename)
        let fd = open(file.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ArchiveError("The recording log is missing or unreadable.") }
        let input = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? input.close() }
        var stats = stat()
        guard fstat(fd,&stats) == 0, stats.st_mode & S_IFMT == S_IFREG,
              stats.st_size > 0, stats.st_size <= 512*1024*1024, info.measurements <= 200_000 else {
            throw ArchiveError("The recording log is empty, unsupported or too large to analyse.")
        }
        let clock = try info.retained.map { try SignalClock($0,length:length) }
        var excluded = exclusions(session,length:length)
        var rows = [TapeSample]()
        let decoder = JSONDecoder()
        var seq = 0, count = 0
        let invalid = ArchiveError("The recording log does not match this capture. Check the original folder.")
        func consume(_ data: Data) throws {
            seq += 1
            guard let row = try? decoder.decode(CaptureLogEntry.self,from:data),
                  row.schemaVersion == 1, row.seq == seq,
                  row.sessionID == info.sourceSessionID, row.tapeID == session.tapeID,
                  (row.kind == "opened") == (seq == 1), (row.kind == "closed") == (seq == info.entries),
                  (row.kind == "sample") == (row.reading != nil),
                  ArchiveSession.times.contains(row.atMS),
                  row.throughMS.map({ ArchiveSession.times.contains($0) && $0 >= row.atMS }) ?? true
            else { throw invalid }
            if row.kind == "opened", let f = row.format {
                guard f.framesPerSecond == 25, f.sampleRate == 48_000, f.channels.count == 2,
                      f.width == 720, f.height == 576 else { throw invalid }
            }
            switch row.kind {
            case "sample":
                count += 1
                guard count <= info.measurements, let m = row.reading, let end = row.throughMS,
                      UInt64(m.endHostNS) != nil else { throw invalid }
                guard end > row.atMS else { return }
                let start: Int
                if let clock {
                    guard let moved = clock.time(row.atMS,through:end) else { return }
                    start = moved
                } else { start = row.atMS }
                guard start < length else { return }
                var sample = TapeSample(m,startMS:start,endMS:min(start+(end-row.atMS),length))
                if end-row.atMS != m.intervalMS || row.observationOverlapsStart == true {
                    sample.exclude()
                }
                // Interval rounding and PCM clock steering can differ by
                // a few milliseconds. Never bridge a missing poll or any
                // logged transport gap, even if both neighbours look idle.
                if let prior = rows.last, prior.startMS < sample.startMS,
                   abs(prior.endMS-sample.startMS) <= 5, prior.endMS < sample.endMS {
                    let playbackBoundary = prior.kind != .idle && sample.kind != .idle &&
                        (prior.picture.playbackCheck != nil || sample.picture.playbackCheck != nil)
                    if prior.kind == sample.kind || playbackBoundary {
                        sample.startMS = prior.endMS
                    } else if prior.endMS > sample.startMS {
                        // Give a tiny disputed overlap to the side that
                        // cannot become a cut. Keep either scene boundary.
                        if prior.kind.minimumMS == nil { sample.startMS = prior.endMS }
                        else { rows[rows.count-1].endMS = sample.startMS }
                    }
                }
                rows.append(sample)
            case "disconnected", "usbGap", "timing", "partFailed", "writerError":
                guard excluded.count < 500_000 else { throw invalid }
                let end = max(row.atMS+1,row.throughMS ?? row.atMS)
                if let clock {
                    let start = clock.boundary(row.atMS), until = clock.boundary(end)
                    if start < until { excluded.append(start..<until) }
                } else { excluded.append(row.atMS..<end) }
            default: break
            }
        }
        var bytes = 0, hash = SHA256(), tail = Data()
        while let block = try input.read(upToCount:64*1024), !block.isEmpty {
            try check()
            bytes += block.count
            guard bytes <= stats.st_size else { throw invalid }
            hash.update(data:block)
            var start = block.startIndex
            while let stop = block[start...].firstIndex(of:10) {
                guard tail.count+stop-start <= 128*1024 else { throw invalid }
                if tail.isEmpty { try consume(block[start..<stop]) }
                else {
                    tail.append(block[start..<stop])
                    try consume(tail)
                    tail.removeAll(keepingCapacity:true)
                }
                start = stop+1
            }
            tail.append(block[start...])
            guard tail.count <= 128*1024 else { throw invalid }
        }
        guard tail.isEmpty, bytes == stats.st_size, seq == info.entries,
              count == info.measurements, LocalStore.digest(hash) == seal else { throw invalid }
        try check()
        rows.sort { $0.startMS < $1.startMS }
        excluded.sort { $0.lowerBound < $1.lowerBound }
        var hole = 0
        for i in rows.indices {
            while hole < excluded.count && excluded[hole].upperBound <= rows[i].startMS { hole += 1 }
            if hole < excluded.count && excluded[hole].lowerBound < rows[i].endMS { rows[i].exclude() }
        }
        try check()
        return rows
    }

    // Bridge no missing footage in a recovered recording. The copied
    // log retains its original ID, measurements, timestamps and part
    // numbers. Only regions covered by this copy's healthy parts count.
    private static func exclusions(_ session: ArchiveSession, length: Int) -> [Range<Int>] {
        var result = [Range<Int>]()
        func block(_ event: ArchiveEvent) {
            guard ArchiveSession.times.contains(event.atMS) else { return }
            let stop = max(event.atMS+1,event.throughMS ?? event.atMS)
            result.append(event.atMS..<stop)
        }
        var cursor = 0
        for part in session.segments {
            if cursor < part.startMS { result.append(cursor..<part.startMS) }
            if part.videoFrames == 0 || part.soundFrames == 0 || part.damaged != 0 || part.error != nil {
                if part.endMS > part.startMS { result.append(part.startMS..<part.endMS) }
            }
            for event in part.events { block(event) }
            cursor = max(cursor,part.endMS)
        }
        if cursor < length { result.append(cursor..<length) }
        for event in session.events {
            switch event.code {
            case "unstableSync", "idleVideo", "noPicture", "likelyBlank", "possibleEnd", "shadowLimit", "highlightLimit": continue
            default: block(event)
            }
        }
        return result
    }
}
