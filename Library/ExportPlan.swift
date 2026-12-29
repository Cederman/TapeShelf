// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum ExportScope: String, CaseIterable {
    case edited = "Edited MP4", excerpt = "Excerpt MP4", full = "Full MKV"
}

// Each choice has a separate time base. In particular a recovered MKV starts
// at the first saved packet, while MP4 can pad missing time at the beginning.
struct ExportPlan {
    let length: Int
    var movie: MoviePreflight?
    var markers = [MKVMarker]()
    var count: Int {
        guard let movie else { return markers.count }
        return movie.chapters.count + (movie.opening ? 1 : 0)
    }

    init(_ clip: TakeLink, scope: ExportScope, session: ArchiveSession?, range: ClipRange) throws {
        if scope != .full, let reason = session?.media.playbackLimit { throw ArchiveError(reason) }
        switch scope {
        case .edited:
            let check = try MoviePreflight(clip,captured:session?.moments.map(\.atMS) ?? [])
            movie = check
            length = check.length
        case .excerpt:
            length = try ReviewedCut.retainedMS([],duration:clip.duration,range:range)
        case .full:
            let origin = session?.segments.first?.startMS ?? clip.project?.originMS ?? 0
            markers = try MKVMarker.snapshot(clip.edits.chapters,origin:origin,end:clip.duration)
            length = clip.duration-origin
        }
    }

    // x264 uses a quality target, not a byte limit. Prefer a known full-length
    // viewing copy, otherwise illustrate an explicit 8 Mbit/s combined rate.
    func mp4Size(originalMS: Int, previousBytes: Int64?) -> (bytes: Int64, basis: String) {
        if let bytes = previousBytes, bytes > 0, originalMS > 0,
           let scaled = Int64(exactly:(Double(bytes)*Double(length)/Double(originalMS)).rounded()) {
            return (scaled,"Based on the full MP4")
        }
        return (Int64(length)*1000,"At 8 Mb/s")
    }
}

// Read-only disk inspection. Recheck all limits in the export worker, after
// acquiring its lease, since both free space and the file can change.
struct ExportSpace: Sendable {
    let available: Int64
    var mkv: MKVExport.Space?
    var existing: MKVExport.Existing?
    var minimum: Int64 { mkv?.required ?? ReviewOptions.minimumFree }
    var enough: Bool { available > minimum }

    static func check(_ clip: TakeLink, session: ArchiveSession, folder: URL, lossless: Bool,
                      free: (URL) throws -> Int64 = LocalStore.free) throws -> Self {
        if lossless {
            let request = try MKVExport(clip:clip,session:session)
            let prior = try request.existing()
            let size = try request.space(for:session.segments,replacing:prior)
            return Self(available:try free(clip.recordingFolder),mkv:size,existing:prior)
        }
        let target = try RecordingFolder.proposedExport(folder,capture:clip.folder,portable:clip.portable)
        if clip.portable, target == clip.exports, !RecordingFolder.directory(target) {
            guard !FileManager.default.fileExists(atPath:target.path) else {
                throw ArchiveError("Choose a different folder for the MP4.")
            }
            return Self(available:try free(clip.recordingFolder))
        }
        return Self(available:try free(target))
    }
}
