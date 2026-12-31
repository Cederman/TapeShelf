// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

// The sheet holds an immutable snapshot. The playhead, selection and
// Smart Trim suggestions cannot grant permission to remove anything.
struct PermanentTrim: Sendable {
    let source: RecordingOriginal
    var clip: TakeLink { source.clip }
    var original: RecordingProject { source.original }
    var session: ArchiveSession { source.session }
    var inventory: TrimInventory { source.inventory }
    var before: Int64 { source.before }
    var volume: String { source.volume }
    var volumeID: String { source.volumeID }
    let timeline: PermanentTimeline
    let estimatedSaving: Int64
    let workspace: Int64
    let wholeParts: Int
    let mixedParts: Int

    static let changed = RecordingOriginal.changed
    static let space = ArchiveError("There isn’t enough room to verify the shorter recording. Free some space on this drive first.")

    init(clip: TakeLink, space: (URL) throws -> Int64 = LocalStore.free) throws {
        let source = try RecordingOriginal(clip:clip,allowExFAT:true)
        let timeline = try PermanentTimeline(source.original,session:source.session)
        guard let estimate = source.footprint.trimEstimate(for:timeline.map,copying:source.copiesFiles) else {
            throw ArchiveError("Check the recording files before removing footage.")
        }
        self.source = source
        self.timeline = timeline
        wholeParts = estimate.whole
        mixedParts = estimate.mixed
        estimatedSaving = estimate.saving
        let extra = source.copiesFiles ? [CaptureLogInfo.filename,".DS_Store"].reduce(source.inventory.document.size) {
            $0 + (source.inventory.files[$1]?.size ?? 0)
        } : 0
        let room = estimate.workspace.addingReportingOverflow(extra)
        guard !room.overflow else { throw Self.space }
        workspace = room.partialValue
        guard try space(clip.recordingFolder) > workspace else {
            if source.copiesFiles {
                throw ArchiveError("There isn’t enough room on \(source.volume). Tape Shelf needs about \(StorageText.size(workspace)) free to copy and verify the footage you keep. Your edits are saved.")
            }
            throw Self.space
        }
    }

    struct Receipt {
        let catalog: FamilyCatalog
        let clip: TakeLink
        let entry: ShelfEntry
        let reduction: Int64
        let warning: String?
    }

    struct Progress: Sendable {
        let message: String
        var part: Int? = nil
        var committing = false
    }

    func recheck(_ catalog: FamilyCatalog, store: CatalogStore) throws {
        try source.recheck(catalog,store:store)
    }

    // One part of lookahead lets a very short audio or video fragment
    // share its neighbour's container. Every result remains exportable.
    func stage(in stage: URL, job: ReviewJob, status: (Progress) -> Void) throws -> TakeLink {
        let output = stage.appendingPathComponent("Capture",isDirectory:true)
        let source = clip.folder
        try session.master?.verify(in:source,check:job.check)
        var tools = try MediaTools.locate()
        tools.ffv1Coder = session.ffv1Coder ?? .rice
        var clock = TrimPacketClock(timeline)
        var parts = [SegmentInfo]()
        var pending = [TrimPiece]()
        var format: [MKVProbe.Stream]?
        var checkedWholePart = false
        var lastPicture = -1, lastSound = -1

        func write() throws {
            guard !pending.isEmpty else { return }
            try job.check()
            let id = parts.count+1
            let part: SegmentInfo
            let copied = pending.count == 1 && pending[0].shift != nil
            if copied, let shift = pending[0].shift {
                part = try TrimFiles.reuse(pending[0],shift:shift,id:id,from:source,to:output,timeline:timeline,
                                           copying:self.source.copiesFiles,check:job.check)
            } else {
                status(Progress(message:"Shortening part \(pending[0].part.id) and checking picture and sound…"))
                let raw = pending.reduce(Int64(0)) { $0 + Int64($1.part.bytes) }
                guard try LocalStore.free(output) > 2*raw+64_000_000 else { throw Self.space }
                part = try TrimFiles.shorten(pending,id:id,from:source,to:output,timeline:timeline,tools:tools,job:job)
            }
            let files = SegmentPaths(output,part)
            try job.ensureIntegrity(files,part)
            if !copied || !checkedWholePart {
                let streams = try MKVProbe.read(files.master,tools:tools,media:.elgatoPAL)
                guard format == nil || streams == format else {
                    throw ArchiveError("The shorter part uses different track settings. The original recording is intact.")
                }
                format = streams
                if copied { checkedWholePart = true }
            }
            let rows = try PacketInfo.checkedRows(files.journal,part:part)
            guard part.valid(id:id), rows.contains(where:{ $0.pts == 0 }),
                  (parts.last?.startMS ?? -1) < part.startMS else { throw Self.changed }
            var next = 0
            for piece in pending {
                for packet in piece.packets {
                    guard next < rows.count else { throw Self.changed }
                    let row = rows[next], original = piece.rows[packet.index]
                    guard row.sessionMS == packet.time, row.length == packet.bytes.count,
                          row.host == original.host, row.video == original.video, row.complete == original.complete,
                          row.sessionMS > (row.video ? lastPicture : lastSound) else {
                        throw ArchiveError("A packet moved out of order across a cut. Try a nearby frame.")
                    }
                    if row.video { lastPicture = row.sessionMS } else { lastSound = row.sessionMS }
                    next += 1
                }
            }
            guard next == rows.count else { throw Self.changed }
            parts.append(part)
            pending.removeAll()
        }

        for part in session.segments {
            try job.check()
            status(Progress(message:"Checking part \(part.id) of \(session.segments.count)…",part:part.id))
            let files = SegmentPaths(source,part)
            let index: SegmentInfo = try LocalStore.load(files.index)
            guard index.verified, index.id == part.id, index.startMS == part.startMS, index.endMS == part.endMS,
                  index.masterSHA256 == part.masterSHA256, index.indexSHA256 == part.indexSHA256,
                  index.pictureSHA256 == part.pictureSHA256, index.soundSHA256 == part.soundSHA256,
                  index.soundFrames == part.soundFrames, index.videoFrames == part.videoFrames else { throw Self.changed }
            let rows = try PacketInfo.checkedRows(files.journal,part:part)
            guard let piece = try clock.piece(part,rows:rows) else {
                try job.ensureIntegrity(files,part)
                continue
            }
            if pending.contains(where:\.hasBothTracks) && piece.hasBothTracks { try write() }
            if piece.shift == nil || !piece.hasBothTracks {
                try job.ensureIntegrity(files,part)
            }
            pending.append(piece)
            guard pending.count <= 4 else {
                throw ArchiveError("Too many parts have a missing track at this cut. Adjust the cut or keep these files.")
            }
        }
        try clock.finish()
        try write()
        try job.check()
        status(Progress(message:"Checking chapters, bookmarks and the recording log…"))
        if let log = session.captureLog {
            guard let hash = log.sha256, log.issue == nil else {
                throw ArchiveError("The recording log is incomplete. Check the original folder first.")
            }
            let name = CaptureLogInfo.filename
            try TrimFiles.keep(source.appendingPathComponent(name),to:output.appendingPathComponent(name),
                               copying:self.source.copiesFiles,check:job.check)
            _ = try CaptureLog.checkedHash(output,expected:hash)
        }
        if inventory.files[".DS_Store"] != nil {
            try TrimFiles.keep(source.appendingPathComponent(".DS_Store"),to:output.appendingPathComponent(".DS_Store"),
                               copying:self.source.copiesFiles,check:job.check)
        }
        let next = try timeline.session(session,parts:parts,in:output)
        let document = try timeline.project(original,session:next,in:output)
        let file = stage.appendingPathComponent(RecordingFolder.projectName)
        try LocalStore.save(document.bytes(),to:file)
        try next.save(output)
        try next.saveReport(output)
        try LocalStore.syncFolder(output)
        try LocalStore.syncFolder(stage)
        let read = try ArchiveSession.read(output)
        guard try RecordingProject.load(file) == document, document.matches(read),
              document.edits.chapters.map(\.id) == original.edits.chapters.map(\.id),
              document.moments.map(\.id) == original.moments.map(\.id),
              read.moments.map(\.id) == session.moments.map(\.id) else { throw Self.changed }
        var link = TakeLink(read,at:source)
        link.attach(document)
        return link
    }
}
