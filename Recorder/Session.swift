// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import Darwin

struct ArchiveError: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
    var errorDescription: String? { description }
}

enum LocalStore {
    static func isExFAT(_ path: URL) -> Bool {
        var info = statfs()
        guard statfs(path.path,&info) == 0 else { return false }
        return withUnsafeBytes(of:info.f_fstypename) { String(decoding:$0.prefix(while:{ $0 != 0 }),as:UTF8.self) == "exfat" }
    }

    static func free(_ dir: URL) throws -> Int64 {
        var info = statfs()
        guard statfs(dir.path, &info) == 0 else { throw ArchiveError("Cannot reach the selected volume.") }
        guard info.f_flags & UInt32(MNT_LOCAL) != 0 else {
            throw ArchiveError("Choose a local disk for recording.")
        }
        return Int64(info.f_bavail) * Int64(info.f_bsize)
    }
    static func directory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw ArchiveError("Couldn’t create a new folder. Check the destination.") }
    }
    static func writer(_ path: URL) throws -> FileHandle {
        let fd = open(path.path, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw ArchiveError("Couldn’t create " + path.lastPathComponent + ". Check available space and access.") }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    static func syncFolder(_ path: URL, strict: Bool = false) throws {
        let fd = open(path.path,O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        guard fd >= 0 else { throw ArchiveError("Cannot reopen the recording folder.") }
        defer { close(fd) }
        if fsync(fd) != 0 && (strict || (errno != EINVAL && errno != ENOTSUP)) {
            throw ArchiveError("The disk could not confirm the folder update.")
        }
    }
    // Staged files belong to a new private directory. Never replace
    // an unexpected occupant. The transaction syncs the directory once
    // all its files are complete, before publishing it.
    static func stage(_ bytes: Data, at path: URL) throws {
        let handle = try writer(path)
        defer { try? handle.close() }
        try handle.write(contentsOf:bytes)
        try handle.synchronize()
        try handle.close()
    }

    static func save(_ bytes: Data, to path: URL) throws {
        let folder = path.deletingLastPathComponent()
        let temp = folder.appendingPathComponent("." + UUID().uuidString + ".writing")
        let handle = try writer(temp)
        defer { try? handle.close(); try? FileManager.default.removeItem(at:temp) }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        guard rename(temp.path, path.path) == 0 else { throw ArchiveError("The recording index could not be updated.") }
        try syncFolder(folder)
    }
    static func jsonBytes<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
    static func json<T: Encodable>(_ value: T, at path: URL) throws {
        try save(jsonBytes(value),to:path)
    }
    // Indexes come from folders the user can move or copy. Reject truncated,
    // oversized or linked files before using their counts or running a helper.
    static func readIndex(_ path: URL, limit: Int = 32 * 1024 * 1024) throws -> Data {
        let fd = open(path.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ArchiveError("Missing or unavailable index " + path.lastPathComponent + ".") }
        let input = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? input.close() }
        var stats = stat()
        guard fstat(fd,&stats) == 0, stats.st_mode & S_IFMT == S_IFREG,
              stats.st_size > 0, stats.st_size <= limit,
              let data = try input.read(upToCount:Int(stats.st_size)), data.count == stats.st_size else {
            throw ArchiveError("Check the size and contents of " + path.lastPathComponent + ".")
        }
        return data
    }
    static func load<T: Decodable>(_ path: URL) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self,from:readIndex(path))
    }

    // macOS can create a file with O_EXCL on exFAT, but returns ENOTSUP
    // for RENAME_EXCL. Never substitute a check followed by plain rename.
    static func supportsExclusiveRename(in folder: URL) -> Bool {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        var result = (length:UInt32(0), volume:vol_capabilities_attr_t())
        let size = MemoryLayout.size(ofValue:result)
        guard getattrlist(folder.path,&attributes,&result,size,0) == 0, result.length == size else { return false }
        // The second word in each tuple is VOL_CAPABILITIES_INTERFACES.
        let interfaces = result.volume.valid.1 & result.volume.capabilities.1
        return interfaces & UInt32(VOL_CAP_INT_RENAME_EXCL) != 0
    }

    static func publish(_ temp: URL, to path: URL) throws {
        guard renamex_np(temp.path, path.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ArchiveError("A file already exists or could not be published. Both copies were kept.")
        }
        try syncFolder(path.deletingLastPathComponent())
    }
    static func hash(_ url: URL, check: () throws -> Void = {}) throws -> String {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        return try hash(f,check:check)
    }
    static func hash(_ f: FileHandle, reporting bytes: Int64 = 0, progress: (Int) -> Void = { _ in },
                     check: () throws -> Void = {}) throws -> String {
        var hash = SHA256()
        var read: Int64 = 0, percent = 0
        // A multi-hour archive can be hundreds of GB. Reuse this allocation
        // even on worker threads with a long-lived autorelease pool.
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount:1<<20,alignment:64)
        defer { buffer.deallocate() }
        while true {
            try check()
            let n = Darwin.read(f.fileDescriptor,buffer.baseAddress,buffer.count)
            if n == 0 { break }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw ArchiveError("Could not read the file for verification.") }
            hash.update(bufferPointer:UnsafeRawBufferPointer(rebasing:buffer[..<n]))
            if bytes > 0 {
                read += Int64(n)
                let value = Int(min(100,read*100/bytes))
                if value > percent { percent = value; progress(value) }
            }
        }
        return digest(hash)
    }
    static func digest(_ hash: SHA256) -> String {
        hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
}

struct CaptureProfile: Codable, Equatable {
    var input = "PAL composite"
    var picture = "Neutral"
    var timing = "Original"
    var monitoring = "White input in mono"
    var geometry = "720 × 576, 25 interlaced fps, UYVY, 16:15 SAR, top field first assumed"
    var sound = "48 kHz, stereo 16-bit PCM, unchanged"
    var brightness: Int?
    var contrast: Int?
    var saturation: Int?
    var hue: Int?
    var htlHex: String?
    var pllHex: String?
    // Optional for pre-device-identity archives and synthetic inputs. Never a serial number.
    var captureDevice: String?
    var usbID: String?
    var usbRevision: String?
    var negotiated: RecordingFormat?

    static func sourceTimed(_ mode: RecordingFormat) -> Self {
        Self(input:"AVFoundation",picture:"Native delivery",timing:"Capture session timestamps",
             monitoring:"Stereo",geometry:"\(mode.width) × \(mode.height), \(mode.fps) fps, \(mode.packing), \(mode.aspect) SAR, \(mode.fieldDescription)",
             sound:"\(mode.sampleRate) Hz, stereo 16-bit PCM, unchanged",negotiated:mode)
    }
}

struct ArchiveEvent: Codable, Equatable {
    var atMS: Int
    var throughMS: Int?
    var track: String
    var reason: String
    var uncertain = true
    var code: String?
    var valid: Bool {
        ArchiveSession.times.contains(atMS) && (throughMS.map { $0 >= atMS && ArchiveSession.times.contains($0) } ?? true)
    }
}

struct ArchiveMark: Codable, Identifiable {
    var id = UUID()
    var atMS: Int
    var name: String
    var estimated = true
    var hostNS: UInt64?
    var part: Int?
    var frame: Int?
    var uncertain: Bool?
}

// Approximate one-second observations from live input. Keep these separate
// from file integrity and from the physical tape's remaining contents.
struct CaptureEvidence: Codable, Equatable {
    var windows = 0
    var stableVCR = 0
    var changingWithAudio = 0
    var quietNoVCR = 0
    var idle = 0
    var overWhite = 0
    var peakDB: Double?
    var firstPlaybackMS: Int?
    var lastPlaybackMS: Int?
    var warning: String? {
        guard windows >= 3, stableVCR == 0 else { return nil }
        if quietNoVCR >= windows-1 { return "No tape playback detected. A stopped or empty camera can show a live lens view." }
        if idle >= windows-1 { return "The input showed the decoder’s idle picture. Check the recording." }
        return "Tape playback was not confirmed. Check the picture and sound."
    }
    var description: String {
        var result = "Stable PAL with VCR flag in \(stableVCR) of \(windows) checks. Motion with sound in \(changingWithAudio). Quiet PAL without the flag in \(quietNoVCR). Blue idle output in \(idle)."
        if let peakDB { result += String(format:" White input peak %.1f dBFS.",peakDB) }
        if overWhite > 0 { result += " High picture levels in \(overWhite) tape checks." }
        if let start = firstPlaybackMS, let end = lastPlaybackMS {
            result += " First and last motion with audio near \(ArchiveSession.time(start)) and \(ArchiveSession.time(end))."
        }
        return result
    }
}

// This identity lives only in the open recorder. It lets a separate reader
// reopen an already-written prefix without inheriting the writer's file offset.
struct SpoolIdentity: Sendable, Equatable {
    let device: dev_t
    let inode: ino_t
    var journalBytes: Int

    init?(_ handle: FileHandle, journalBytes: Int) {
        var info = stat()
        guard fstat(handle.fileDescriptor,&info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        self.journalBytes = journalBytes
    }
}

// Layout 2 has one physical Matroska movie. Part digests and journal
// clocks still describe the original, independently decodable inputs.
struct MKVMarker: Codable, Equatable, Sendable {
    let startMS: Int
    let title: String
}

struct RecordingMaster: Codable, Equatable, Sendable {
    static let filename = "Recording.mkv"
    let bytes: Int64
    let sha256: String
    let chapters: [MKVMarker]
}

struct MasterSlice: Codable, Equatable, Sendable {
    // Limit a single seek even when opening an untrusted, moved project.
    static let maximumBytes: Int64 = 1 << 30
    let bytes: Int64
    let mapSHA256: String
}

func validRecordingDigest(_ text: String) -> Bool {
    text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

struct SegmentInfo: Codable, Identifiable, Equatable {
    // Excluded from CodingKeys, so a saved project can never request access
    // to unfinished media.
    var spool: SpoolIdentity?
    var id: Int
    var startMS: Int
    var endMS: Int
    var stem: String { String(format:"Part-%05d",id) }
    // A verified, renamed file can be used without editing Capture.json.
    var locatedMaster: String?
    var slice: MasterSlice?
    var file: String { slice == nil ? (locatedMaster ?? stem + ".mkv") : RecordingMaster.filename }
    private enum CodingKeys: String, CodingKey {
        case id, startMS, endMS, videoFrames, soundFrames, audioPackets, audioLimits, damaged, bytes
        case pictureSHA256, soundSHA256, indexSHA256, masterSHA256, verified, error, events, negotiated, slice
    }
    var negotiated: RecordingFormat?
    var media: RecordingFormat { negotiated ?? .elgatoPAL }
    var videoFrames = 0
    var soundFrames = 0
    var audioPackets = 0
    var audioLimits: AudioLimits?
    var damaged = 0
    var bytes: UInt64 = 0
    var pictureSHA256 = ""
    var soundSHA256 = ""
    var indexSHA256 = ""
    var masterSHA256: String?
    var verified = false
    var error: String?
    var events = [ArchiveEvent]()
    var duration: Int { max(0,endMS-startMS) }
    // Parts normally span 15 s. Allow a wide margin for future part sizes
    // and interruptions while keeping packet arithmetic and memory bounded.
    func valid(id expected: Int) -> Bool {
        guard negotiated == nil || negotiated == .interlaced480,
              id == expected, ArchiveSession.times.contains(startMS), ArchiveSession.times.contains(endMS),
              endMS >= startMS, endMS-startMS <= 600_000, (0...60_000).contains(videoFrames),
              (0...1_000_000).contains(audioPackets), (0...28_800_000).contains(soundFrames),
              (0...videoFrames).contains(damaged), soundFrames >= audioPackets,
              (soundFrames == 0) == (audioPackets == 0), videoFrames + audioPackets > 0,
              events.allSatisfy(\.valid) else { return false }
        if let counts = audioLimits, !counts.left.valid(self) || !counts.right.valid(self) { return false }
        let rawBytes = UInt64(videoFrames * media.videoSize + soundFrames * media.audioStride + media.header.count)
        guard bytes >= rawBytes, bytes <= rawBytes + UInt64(videoFrames + audioPackets)*64 else { return false }
        if let slice {
            guard verified, (1...MasterSlice.maximumBytes).contains(slice.bytes),
                  validRecordingDigest(slice.mapSHA256) else { return false }
        }
        return validRecordingDigest(pictureSHA256) && validRecordingDigest(soundSHA256) &&
            validRecordingDigest(indexSHA256) && (masterSHA256.map(validRecordingDigest) ?? !verified)
    }
}

// Optional for archives from before 0.7. Recovered recordings retain
// the original log identity, even when segment numbers have changed.
struct CaptureLogInfo: Codable, Equatable {
    static let filename = "CaptureLog.jsonl"
    var file = filename
    var schemaVersion = 1
    let sourceSessionID: UUID
    var entries = 0
    var measurements = 0
    var sha256: String?
    var issue: String?
    // The original log stays sealed. A shorter recording uses only these
    // intervals of its clock, in order, even after several permanent cuts.
    var retained: [Range<Int>]?
}

// All parts in a recording need the same FFV1 header for a stream-copy
// export. Older recordings used Rice coding and omit this field.
enum FFV1Coder: String, Codable, Sendable {
    case rice, range = "range_tab"
}

struct ArchiveSession: Codable, Identifiable {
    var format = 1
    var projectLayout: Int?
    var portable: Bool { projectLayout == 1 || projectLayout == 2 }
    var master: RecordingMaster?
    var id = UUID()
    var tapeID = UUID()
    var created = Date()
    var title = "Untitled VHS"
    var startedBy: String?
    var requestedLimitMS: Int?
    var bufferedMS: Int?
    var finishReason: String?
    // Positions of intentional joins. Separate from transport errors and
    // user bookmarks. A pause without a following packet creates no entry.
    var manualJoinsMS: [Int]?
    var evidence: CaptureEvidence?
    var ffv1Coder: FFV1Coder?
    var captureLog: CaptureLogInfo?
    var clockEvidence: ClockEvidence?
    var profile: CaptureProfile
    var media: RecordingFormat { profile.negotiated ?? .elgatoPAL }
    var originNS: UInt64?
    var state = "Preparing"
    var closed: Date?
    var failure: String?
    var segments = [SegmentInfo]()
    var events = [ArchiveEvent]()
    var moments = [ArchiveMark]()
    var activePart: Int?
    var incomingMS = 0
    var verifiedMS: Int {
        var total = 0, end = 0
        for s in segments where s.verified {
            total += max(0,s.endMS-max(end,s.startMS))
            end = max(end,s.endMS)
        }
        return total
    }
    var hasIssues: Bool {
        failure != nil || captureLog?.issue != nil || evidence?.warning != nil || !events.isEmpty || segments.contains { !$0.verified || !$0.events.isEmpty || $0.damaged > 0 }
    }
    var finished: Bool { closed != nil && activePart == nil && !segments.isEmpty && segments.allSatisfy(\.verified) }
    // A verified copy of a quiet camera feed has a source question,
    // separate from damage, a USB interruption or a failed file check.
    var playbackOnlyWarning: Bool {
        finished && evidence?.warning != nil && failure == nil && captureLog?.issue == nil &&
        events.isEmpty && segments.allSatisfy { $0.events.isEmpty && $0.damaged == 0 }
    }
    static let indexName = "Capture.json"
    static let times = 0...2_678_400_000
    func save(_ folder: URL) throws { try LocalStore.json(self,at:folder.appendingPathComponent(Self.indexName)) }
    static func read(_ folder: URL) throws -> Self {
        let session: Self
        do { session = try LocalStore.load(folder.appendingPathComponent(indexName)) }
        catch is DecodingError { throw ArchiveError("The capture index is incomplete or uses an unsupported format.") }
        guard (session.format == 1 && session.profile.negotiated == nil) ||
              (session.format == 2 && session.profile.negotiated == .interlaced480 && session.clockEvidence == nil &&
               session.originNS == nil && session.evidence == nil && session.captureLog == nil),
              session.segments.allSatisfy({ $0.negotiated == session.profile.negotiated }) else {
            throw ArchiveError("This capture uses an unsupported or inconsistent recording format.")
        }
        guard session.validLayout, times.contains(session.incomingMS),
              session.evidence.map({ (0...3_000_000).contains($0.windows) }) ?? true,
              session.clockEvidence?.valid ?? true,
              session.activePart == nil || session.activePart == session.segments.count+1,
              session.events.allSatisfy(\.valid),
              session.manualJoinsMS?.allSatisfy(times.contains) ?? true,
              session.moments.allSatisfy({ times.contains($0.atMS) }),
              Set(session.moments.map(\.id)).count == session.moments.count,
              session.segments.enumerated().allSatisfy({ $0.element.valid(id:$0.offset+1) }),
              zip(session.segments,session.segments.dropFirst()).allSatisfy({ $0.startMS <= $1.startMS }) else {
            throw ArchiveError("This capture index has an unsupported layout.")
        }
        return session
    }
    private var validLayout: Bool {
        guard projectLayout == 2 else {
            return (projectLayout == nil || projectLayout == 1) && master == nil && segments.allSatisfy { $0.slice == nil }
        }
        guard let master, finished, let origin = segments.first?.startMS, Self.times.contains(origin),
              (1...Int64(1<<44)).contains(master.bytes), validRecordingDigest(master.sha256),
              segments.allSatisfy({ $0.slice != nil && Self.times.contains($0.endMS) }) else { return false }
        let length = (segments.map(\.endMS).max() ?? 0)-origin
        var last = -1
        for marker in master.chapters {
            guard marker.startMS > last, marker.startMS < length, last >= 0 || marker.startMS == 0,
                  !marker.title.isEmpty, marker.title.utf8.count <= 4096 else { return false }
            last = marker.startMS
        }
        return length > 0
    }

    static func time(_ ms: Int) -> String {
        let s = max(0,ms)/1000
        return String(format:"%02d:%02d:%02d",s/3600,s/60%60,s%60)
    }
    func saveReport(_ folder: URL) throws {
        var rows = ["# " + title, "", state, "", "Captured on " + created.ISO8601Format(),
                    "",startedBy ?? "Manual recording",
                    bufferedMS.map { "Included about \($0) ms from the armed buffer." } ?? "",
                    requestedLimitMS.map { "Selected limit \($0/1000) seconds." } ?? "",
                    finishReason ?? "",
                    "","## Source", "",profile.input,profile.geometry,profile.sound,profile.picture,profile.timing,
                    ffv1Coder == .range ? "Extra lossless compression (FFV1 range coding)." : "Standard lossless compression (FFV1 Rice coding).",
                    "", "## File checks","",
                    "Checked files were closed and decoded. Their video and PCM hashes, packet counts, timestamps and stream formats matched the incoming samples. This does not rate picture quality or establish lip sync.",
                    "","Part | Start | End | Video frames | PCM sample frames | Checked","---|---|---|---|---|---"]
        for s in segments {
            rows.append([s.stem,Self.time(s.startMS),Self.time(s.endMS),String(s.videoFrames),String(s.soundFrames),s.verified ? "Yes" : "Pending"].joined(separator:" | "))
        }
        rows += ["","## Things to review","",media.clock == .sessionPTS
            ? "Times follow the capture session. Packet indexes retain source timestamps and durations. Gaps remain in the master."
            : "Time estimates use USB arrival and sample clocks. A delayed block may also reflect host buffering. Missing frames and audio are never invented for the master."]
        if let failure { rows += ["",failure] }
        if let log = captureLog {
            rows += ["","## Recording log","",
                     "CaptureLog.jsonl · version \(log.schemaVersion) · \(log.entries) entries · \(log.measurements) signal readings.",
                     "Each complete line is one JSON record. Times are milliseconds from the Mac recording’s origin. Match signal samples to the host_ns column in Part-*.csv. The first interval can overlap the start.",
                     "A likely blank interval estimates what reached the capture device. More recorded scenes may follow. The app preserves these intervals.",
                     "Source recording ID \(log.sourceSessionID.uuidString)."]
            if let kept = log.retained {
                rows += ["The log keeps the original clock and part numbers. The shorter recording joins these source intervals in order (milliseconds, end excluded).",
                         kept.map { "\($0.lowerBound)–\($0.upperBound)" }.joined(separator:", ")]
            } else if log.sourceSessionID != id {
                rows += ["The log uses the original recording’s part numbers. Match by session time in this recovered copy."]
            }
            if let hash = log.sha256 { rows += ["Log SHA-256 \u{60}\(hash)\u{60}"] }
            if let issue = log.issue { rows += ["",issue] }
        }
        if let clockEvidence { rows += ["",clockEvidence.description] }
        if let stats = measuredAudio {
            rows += ["",stats.left.summary(media.clock == .sessionPTS ? "Left" : "White"),
                     stats.right.summary(media.clock == .sessionPTS ? "Right" : "Red"),
                     "These counts refer to the saved PCM. Full-scale samples alone do not prove distortion."]
        }
        if let evidence {
            if let message = evidence.warning { rows += ["",message] }
            rows += ["",evidence.description,"Live checks describe the source around each interval. The VCR flag alone cannot establish what was recorded on a cassette."]
        }
        for s in segments {
            if let error = s.error { rows.append("- " + s.stem + " · " + error) }
            if s.damaged > 0 { rows.append("- " + s.stem + " · " + String(s.damaged) + " flagged video frames may include reused rows.") }
        }
        if let joins = manualJoinsMS, !joins.isEmpty {
            rows += ["", "## Recording pauses", "", "The Mac omitted the paused time. Check these joins in the archive."]
            for time in joins { rows.append("- " + Self.time(time) + " · resumed recording") }
        }
        let allEvents = (events + segments.flatMap(\.events)).sorted { $0.atMS < $1.atMS }
        for event in allEvents {
            let when = Self.time(event.atMS) + (event.throughMS.map { "–" + Self.time($0) } ?? "")
            rows.append("- " + when + " · " + event.track + " · " + event.reason)
        }
        if !hasIssues { rows += ["", "No interruptions were flagged in the incoming tracks."] }
        if !moments.isEmpty {
            rows += ["","## Moments",""]
            for m in moments {
                var location = Self.time(m.atMS) + String(format:".%03d",m.atMS%1000)
                if let p = m.part, let f = m.frame { location += " · Part \(p), frame \(f)" }
                if m.estimated { location += " · estimated" }
                if m.uncertain == true { location += " · check signal" }
                rows.append("- " + location + " · " + m.name)
            }
        }
        rows += ["","Full timing details and hashes are in Capture.json and each part’s CSV. Keep these files together.", ""]
        try LocalStore.save(Data(rows.joined(separator:"\n").utf8),to:folder.appendingPathComponent("Capture report.md"))
    }
}
