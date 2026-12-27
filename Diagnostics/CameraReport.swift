// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import CoreMedia

// Build the report from technical fields. A device name can include the
// owner's name. Keep names, identifiers, absolute timestamps, meter levels,
// filenames, system errors and media out of the clipboard.
@MainActor extension CameraPreview {
    var report: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "local"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "test"
        let kind = video.map { $0.builtIn ? "built-in" : "external or virtual" } ?? "unselected"
        let pairing = audio.map { $0.id == video?.associatedAudio ? "linked" : "chosen separately" } ?? "none"
        var lines = [
            "\(appName) \(version) (\(build)) · AVFoundation",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Detected \(videos.count) video and \(microphones.count) audio inputs",
            "Video \(kind) · \(phase) · camera access \(cameraAccess)",
            "Audio \(pairing) · \(sound) · microphone access \(micAccess)"
        ]
        if reading.format.video != nil || reading.format.audio != nil || active != nil {
            lines += Self.measurements(reading,active)
        } else if let last = lastMeasurements {
            lines.append("Last stream before disconnect")
            lines += last
        }
        if let movie = movieResult {
            lines.append("QuickTime \(movie.phase) · \(movie.frames) pictures · \(movie.audioSamples) audio sample frames")
            if let offset = movie.audioOffsetMS {
                lines.append("First audio PTS minus first video PTS " + String(format:"%+.3f ms",offset))
            }
            if let issue = movie.issue { lines.append(issue.rawValue) }
        }
        return lines.joined(separator:"\n")
    }

    static func measurements(_ r: CameraReading, _ active: CameraConfiguration?) -> [String] {
        func interval(_ t: CMTime) -> String {
            t.isNumeric ? "\(t.value)/\(t.timescale) s" : "unknown"
        }
        func summary(_ timing: CameraTiming) -> String {
            "Buffers \(timing.samples) · PTS gaps \(timing.gaps) · duration \(interval(timing.duration)) · last interval \(interval(timing.delta))"
        }
        func audio(_ a: DeliveredFormat.Audio) -> String {
            "\(a.rate) Hz · \(a.channels) channels · \(a.layout ?? "unknown layout") · \(a.encoding)"
        }
        func colour(_ input: String?) -> String {
            // A third-party driver can attach arbitrary text. Report only
            // the standard colour tags we know, even on an unsupported feed.
            let tags: Set<String> = ["ITU_R_601_4","ITU_R_709_2","ITU_R_2020","SMPTE_240M_1995",
                "SMPTE_C","EBU_3213","P3_D65","DCI_P3","sRGB","Linear","SMPTE_ST_2084_PQ","ITU_R_2100_HLG"]
            let known = (input ?? "").components(separatedBy:" · ").filter { item in
                let pair = item.split(separator:" ")
                return pair.count == 2 && ["Matrix","Primaries","Transfer"].contains(String(pair[0])) && tags.contains(String(pair[1]))
            }
            return known.isEmpty ? "unknown colour" : known.joined(separator:" · ")
        }
        var lines = [String]()
        if let active {
            lines.append("Requested native · " + (active.requested.map { "\($0.numerator)/\($0.denominator) s" } ?? "automatic cadence"))
            lines.append("Active \(active.video) · \(interval(active.minimum)) to \(interval(active.maximum))")
            if let a = active.audio { lines.append("Active audio "+audio(a)) }
            lines.append(active.hasClock ? "Capture session clock" : "Session clock unavailable")
        }
        if let v = r.format.video {
            let rate = v.cadence.map { "\($0.numerator)/\($0.denominator) fps" } ?? "unknown cadence"
            let aspect = v.sampleAspect.map { "\($0.numerator)∶\($0.denominator)" } ?? "unknown aspect"
            lines.append("Video \(v.width) × \(v.height) · \(v.pixelFormat) · \(rate) · \(v.fields) · \(aspect)")
            lines.append("\(r.layout) · \(colour(v.colour)) · preview \(r.conversion)")
            lines.append("Video "+summary(r.video))
        }
        if let a = r.format.audio {
            lines.append("Audio "+audio(a))
            lines.append("Audio "+summary(r.audio))
        }
        lines.append("Dropped \(r.lateDrops) late · \(r.otherDrops) other AVFoundation · \(r.queueDrops) preview queue")
        return lines
    }

    @discardableResult
    func copyReport(to board: NSPasteboard? = nil) -> Bool {
        let clipboard = board ?? .general
        let text = report
        clipboard.clearContents()
        return clipboard.setString(text,forType:.string)
    }
}
