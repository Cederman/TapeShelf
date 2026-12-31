// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Pin the original location, project and saved decisions for any operation
// that can retire recording files. Export and editing need no such access.
struct RecordingOriginal: Sendable {
    let clip: TakeLink
    let original: RecordingProject
    let session: ArchiveSession
    let inventory: TrimInventory
    let indexDigest: String
    let before: Int64
    let volume: String
    let volumeID: String
    let copiesFiles: Bool

    static let changed = ArchiveError("This recording changed. Reopen the project and check it again.")

    // Only permanent trim has a journal for a drive without directory
    // exchange. Consolidation still requires the original APFS operation.
    init(clip: TakeLink, allowExFAT: Bool = false) throws {
        guard let doc = clip.document, let project = clip.project, project == clip.originalProject,
              clip.projectName == RecordingFolder.projectName,
              clip.folder.lastPathComponent == "Capture", clip.folder.isFileURL,
              clip.folder.resolvingSymlinksInPath().standardizedFileURL.path == clip.path,
              RecordingFolder.directory(clip.recordingFolder), RecordingFolder.directory(clip.folder) else {
            throw ArchiveError("Open the original Recording.tapeshelf project from Archive.")
        }
        let root = clip.recordingFolder
        let directories = try FileManager.default.contentsOfDirectory(atPath:root.path)
        guard directories.filter({ $0.lowercased().hasSuffix(".tapeshelf") }) == [RecordingFolder.projectName] else {
            throw ArchiveError("More than one project may use this Capture folder. Keep the original files together.")
        }
        let disk = try root.resourceValues(forKeys:[.volumeNameKey,.volumeSupportsFileCloningKey,.volumeIsLocalKey,.volumeUUIDStringKey])
        copiesFiles = allowExFAT && LocalStore.isExFAT(root)
        guard disk.volumeIsLocal == true, copiesFiles || disk.volumeSupportsFileCloning == true,
              let diskID = disk.volumeUUIDString, !diskID.isEmpty else {
            if allowExFAT { throw ArchiveError("Use a local APFS or exFAT drive to delete excluded parts.") }
            throw ArchiveError("Use a local APFS drive that supports file cloning to change the recording files.")
        }
        guard clip.volumeID == nil || clip.volumeID == diskID else { throw Self.changed }
        volumeID = diskID
        volume = disk.volumeName ?? "Local disk"
        let snapshot = try TrimInventory(root:root)
        let file = clip.folder.appendingPathComponent(ArchiveSession.indexName)
        let stamp = try MediaStamp(file)
        let session = try ArchiveSession.read(clip.folder)
        indexDigest = try LocalStore.hash(file)
        guard try MediaStamp(file) == stamp, clip.matches(session), clip.duration == project.durationMS,
              try RecordingProject.load(doc) == project, session.segments.allSatisfy({ $0.verified && $0.locatedMaster == nil }) else {
            throw Self.changed
        }
        try snapshot.checkNames(session)
        guard let footprint = RecordingFootprint.measure(session,in:clip.folder), footprint.complete,
              let before = footprint.bytes else { throw Self.changed }
        self.clip = clip
        self.original = project
        self.session = session
        self.inventory = snapshot
        self.before = before
        self.footprint = footprint
    }

    let footprint: RecordingFootprint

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
              try LocalStore.hash(clip.folder.appendingPathComponent(ArchiveSession.indexName)) == indexDigest,
              try TrimInventory(root:clip.recordingFolder) == inventory else { throw Self.changed }
    }
}
