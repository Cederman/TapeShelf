// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit

// Public on-disk contract in docs/CAPTURE-LOG.md. The signal measurements are
// independent of frame integrity. A non-finite dB value is omitted.
struct CaptureReading: Codable, Sendable {
    var endHostNS: String
    var intervalMS: Int
    var classification: String
    var blankState: String
    var idleRunMS: Int
    var playbackSeen: Bool
    var polls: Int
    var stablePAL: Int
    var failedReads: Int
    var vcr: Int
    var vcrPolls: Int
    var colour: Int
    var colourPolls: Int
    var videoFrames: Int
    var incompleteFrames: Int
    var idleFrames: Int
    var videoUSBErrors: UInt64
    var audioUSBErrors: UInt64
    var shortFields: UInt64
    var longFields: UInt64
    var longestFrameMS: Double?
    var meanLumaChange: Double?
    var spatialLumaDifference: Double?
    var slantedFrames: Int
    var analysedFrames: Int
    var chromaRowDifference: Double?
    var lumaSamples: Int
    var lumaP01: Int?
    var lumaP99: Int?
    var lowLimitSamples: Int
    var highLimitSamples: Int
    var pcmFrames: Int
    var leftRMSDBFS: Double?
    var rightRMSDBFS: Double?
    var leftPeakDBFS: Double?
    var rightPeakDBFS: Double?
    var leftFullScale: Int
    var rightFullScale: Int
    var flags: [String]
    var tapeFlag: Bool
    var quietCamera: Bool
    var audioStatus: String?
    var transport: [String:UInt64]?
    // Absent in older logs and whenever any complete frame went unmeasured.
    var uniformDark: Bool?
    var entirelyIdle: Bool { idleFrames > 0 && idleFrames == videoFrames }
    var hot: Bool { lumaSamples > 0 && highLimitSamples * 100 >= lumaSamples }
    var moving: Bool { classification == "movingWithAudio" }
}

struct CaptureFormat: Codable {
    var width = 720, height = 576
    var framesPerSecond = 25
    var fieldsPerSecond = 50
    var interlaced = true
    var fieldOrder = "topFirstAssumed"
    var sampleAspect = "16:15"
    var inputPacking = "UYVY"
    var masterVideo = "ffv1"
    var ffv1Coder: FFV1Coder?
    var masterAudio = "pcm_s16le"
    var sampleRate = 48000
    var channels = ["left","right"]
}

struct CaptureLogEntry: Codable {
    var schemaVersion = 1
    var seq: Int
    var kind: String
    var sessionID: UUID
    var tapeID: UUID
    var loggedUTC: String
    var atMS: Int
    var throughMS: Int?
    var originHostNS: String?
    var appVersion: String?
    var build: String?
    var os: String?
    var profile: CaptureProfile?
    var format: CaptureFormat?
    var segmentMS: Int?
    var requestedLimitMS: Int?
    var bufferedMS: Int?
    var startMode: String?
    var endCountdownSeconds: Int?
    var smartEndSeconds: Int?
    var resumeOnPlayback: Bool?
    var queueLimitBytes: Int?
    var diskReserveBytes: Int64?
    var workingSpaceBytes: Int64?
    var verifiedBytes: Int64?
    var measuredBytesPerMinute: Int64?
    var pausedHostNS: String?
    var requestedLeadInMS: Int?
    var detectionRule: String?
    var part: Int?
    var frame: Int?
    var frameMS: Int?
    var frameHostNS: String?
    var reading: CaptureReading?
    var observationOverlapsStart: Bool?
    var clock: ClockEvidence?
    var queueBytes: Int?
    var uncompressedThroughMS: Int?
    var encodingParts: Int?
    var freeBytes: Int64?
    var videoFrames: Int?
    var pcmFrames: Int?
    var verifiedMS: Int?
    var damagedFrames: Int?
    var masterSHA256: String?
    var indexSHA256: String?
    var markID: UUID?
    var estimated: Bool?
    var uncertain: Bool?
    var reason: String?
}

// Owned by CaptureWriter.io. One private, append-only stream per recording.
// It never has access to a picture, an audio buffer or a USB handle.
final class CaptureLog {
    private let file: FileHandle
    private let url: URL
    private let encoder = JSONEncoder()
    private let dates = ISO8601DateFormatter()
    private var hash = SHA256()
    private var lastSyncMS = 0
    private(set) var info: CaptureLogInfo

    init(folder: URL, sessionID: UUID) throws {
        url = folder.appendingPathComponent(CaptureLogInfo.filename)
        file = try LocalStore.writer(url)
        info = CaptureLogInfo(sourceSessionID:sessionID)
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        dates.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
    }

    func append(_ row: CaptureLogEntry, checkpoint: Bool) throws {
        var entry = row
        entry.seq = info.entries + 1
        entry.loggedUTC = dates.string(from:Date())
        var data = try encoder.encode(entry)
        data.append(10)
        try file.write(contentsOf:data)
        hash.update(data:data)
        info.entries += 1
        if entry.reading != nil { info.measurements += 1 }
        let end = entry.throughMS ?? entry.atMS
        if checkpoint || end - lastSyncMS >= 2000 {
            try file.synchronize()
            lastSyncMS = max(lastSyncMS,end)
        }
    }

    func close() throws {
        try file.synchronize()
        try file.close()
        let expected = LocalStore.digest(hash)
        guard try LocalStore.hash(url) == expected else {
            throw ArchiveError("Recording log changed during capture.")
        }
        info.sha256 = expected
    }

    // Recheck the sidecar separately from the movie. Only follow the fixed
    // sibling file, never a path stored in an imported JSON document.
    static func checkedHash(_ folder: URL, expected: String? = nil) throws -> String {
        let url = folder.appendingPathComponent(CaptureLogInfo.filename)
        let v = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard v.isRegularFile == true, v.isSymbolicLink != true, let size = v.fileSize, size <= 512*1024*1024 else {
            throw ArchiveError("The recording log is unavailable or too large.")
        }
        let actual = try LocalStore.hash(url)
        if let expected, actual != expected { throw ArchiveError("The recording log has changed.") }
        return actual
    }

    // Recovery carries the source log, including a possible torn final
    // line, without changing its identifiers or inventing missing readings.
    static func carry(_ info: CaptureLogInfo?, from source: URL, to folder: URL) -> CaptureLogInfo? {
        guard var info else { return nil }
        let old = source.appendingPathComponent(CaptureLogInfo.filename)
        let new = folder.appendingPathComponent(CaptureLogInfo.filename)
        do {
            let original = try checkedHash(source,expected:info.sha256)
            try FileManager.default.copyItem(at:old,to:new)
            _ = try checkedHash(folder,expected:original)
            if info.sha256 == nil {
                info.issue = "The original recording log was not sealed. Use only complete lines. Its final counts may be out of date."
            }
        } catch {
            info.sha256 = nil
            info.issue = "Recording log unavailable or unchecked. Keep the original folder. Review the master checks separately."
        }
        return info
    }
}
