// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

// The sheet holds an immutable snapshot. The playhead, selection and
// Smart Trim suggestions cannot grant permission to remove anything.
struct PermanentTrim: Sendable {
    let clip: TakeLink
    let original: RecordingProject
    let session: ArchiveSession
    let timeline: PermanentTimeline
    let inventory: TrimInventory
    let before: Int64
    let estimatedSaving: Int64
    let workspace: Int64
    let wholeParts: Int
    let mixedParts: Int
    let volume: String
    let volumeID: String

    static let changed = ArchiveError("This recording changed. Reopen it and review the exclusions again.")
    static let space = ArchiveError("There isn’t enough room to verify the shorter recording. Free some space on this drive first.")

    init(clip: TakeLink) throws {
        guard let doc = clip.document, let project = clip.project, project == clip.originalProject,
              clip.projectName == RecordingFolder.projectName,
              clip.folder.lastPathComponent == "Capture", clip.folder.isFileURL,
              clip.folder.resolvingSymlinksInPath().standardizedFileURL.path == clip.path,
              RecordingFolder.directory(clip.recordingFolder), RecordingFolder.directory(clip.folder) else {
            throw ArchiveError("Open the original Recording.tapeshelf project from Archive to free up space.")
        }
        let root = clip.recordingFolder
        let directories = try FileManager.default.contentsOfDirectory(atPath:root.path)
        guard directories.filter({ $0.lowercased().hasSuffix(".tapeshelf") }) == [RecordingFolder.projectName] else {
            throw ArchiveError("More than one project may use this Capture folder. Keep the original files together.")
        }
        let disk = try root.resourceValues(forKeys:[.volumeNameKey,.volumeSupportsFileCloningKey,.volumeIsLocalKey,.volumeUUIDStringKey])
        guard disk.volumeIsLocal == true, disk.volumeSupportsFileCloning == true, let diskID = disk.volumeUUIDString else {
            throw ArchiveError("To delete excluded parts, use a local drive that supports APFS file cloning.")
        }
        guard clip.volumeID == nil || clip.volumeID == diskID else { throw Self.changed }
        volumeID = diskID
        volume = disk.volumeName ?? "Local disk"
        let snapshot = try TrimInventory(root:root)
        let session = try ArchiveSession.read(clip.folder)
        guard clip.matches(session), clip.duration == project.durationMS,
              try RecordingProject.load(doc) == project, session.segments.allSatisfy({ $0.verified && $0.locatedMaster == nil }) else {
            throw Self.changed
        }
        try snapshot.checkNames(session)
        let timeline = try PermanentTimeline(project,session:session)
        guard let footprint = RecordingFootprint.measure(session,in:clip.folder),
              let before = footprint.bytes, let estimate = footprint.trimEstimate(for:timeline.map) else {
            throw ArchiveError("Check the recording files before removing footage.")
        }
        self.clip = clip
        self.original = project
        self.session = session
        self.inventory = snapshot
        self.timeline = timeline
        self.before = before
        wholeParts = estimate.whole
        mixedParts = estimate.mixed
        estimatedSaving = estimate.saving
        workspace = estimate.workspace
        guard try LocalStore.free(root) > workspace else { throw Self.space }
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
        let current = try store.load(projects:false)
        let siblings = try FileManager.default.contentsOfDirectory(atPath:clip.recordingFolder.path)
        guard current.revision == catalog.revision, let (i,j) = current.positions(clip.id),
              siblings.filter({ $0.lowercased().hasSuffix(".tapeshelf") }) == [RecordingFolder.projectName],
              try clip.recordingFolder.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString == volumeID,
              let (a,b) = catalog.positions(clip.id),
              catalog.tapes[a].takes[b] == clip,
              current.tapes[i].takes[j].path == clip.path,
              current.tapes[i].takes[j].projectName == clip.projectName,
              current.tapes[i].takes[j].matches(session),
              current.tapes.flatMap(\.takes).allSatisfy({ $0.id == clip.id || $0.path != clip.path }),
              let file = clip.document, try RecordingProject.load(file) == original,
              try TrimInventory(root:clip.recordingFolder) == inventory else { throw Self.changed }
    }

    // One part of lookahead lets a very short audio or video fragment
    // share its neighbour's container. Every result remains exportable.
    func stage(in stage: URL, job: ReviewJob, status: (Progress) -> Void) throws -> TakeLink {
        let output = stage.appendingPathComponent("Capture",isDirectory:true)
        let source = clip.folder
        var tools = try MediaTools.locate()
        tools.ffv1Coder = session.ffv1Coder ?? .rice
        var clock = TrimPacketClock(timeline)
        var parts = [SegmentInfo]()
        var pending = [TrimPiece]()
        var format: [MKVProbe.Stream]?
        var checkedClone = false
        var lastPicture = -1, lastSound = -1

        func write() throws {
            guard !pending.isEmpty else { return }
            try job.check()
            let id = parts.count+1
            let part: SegmentInfo
            let copied = pending.count == 1 && pending[0].shift != nil
            if copied, let shift = pending[0].shift {
                part = try TrimFiles.reuse(pending[0],shift:shift,id:id,from:source,to:output,timeline:timeline)
            } else {
                status(Progress(message:"Shortening part \(pending[0].part.id) and checking picture and sound…"))
                let raw = pending.reduce(Int64(0)) { $0 + Int64($1.part.bytes) }
                guard try LocalStore.free(output) > 2*raw+64_000_000 else { throw Self.space }
                part = try TrimFiles.shorten(pending,id:id,from:source,to:output,timeline:timeline,tools:tools,job:job)
            }
            let files = SegmentPaths(output,part)
            try job.ensureIntegrity(files,part)
            if !copied || !checkedClone {
                let streams = try MKVProbe.read(files.master,tools:tools,media:.elgatoPAL)
                guard format == nil || streams == format else {
                    throw ArchiveError("The shorter part uses different track settings. The original recording is intact.")
                }
                format = streams
                if copied { checkedClone = true }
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
            try TrimFiles.clone(source.appendingPathComponent(name),to:output.appendingPathComponent(name))
            _ = try CaptureLog.checkedHash(output,expected:hash)
        }
        if inventory.files[".DS_Store"] != nil {
            try TrimFiles.clone(source.appendingPathComponent(".DS_Store"),to:output.appendingPathComponent(".DS_Store"))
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
