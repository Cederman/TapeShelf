// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation

// exFAT has neither clonefile nor RENAME_SWAP. Keep the two Capture
// directories intact, and keep a checked copy of the small project before
// replacing it. The local transaction is durable before the first move.
//
//                         live Capture     stage/Capture     stage/Previous
//   copied                old              new               -
//   parked                -                new               old
//   installed             new              -                 old
//
// Only the saved local catalog chooses the winner. Until it changes,
// recovery walks these moves backwards, even if the new project is live.
struct CopyTrim: Codable {
    static let parked = "Previous"
    let old: TrimInventory
    let new: TrimInventory
    let newID: UUID
    private let backupID: UUID
    private let backup: TrimStamp
    private let oldProject: String
    private let newProject: String
    private let oldManifest: String
    private let newManifest: String

    // This is also a recognized scratch name if preparation is cancelled
    // before the local journal advances from building to copied.
    private var backupName: String { "." + backupID.uuidString + ".writing" }
    private static let doc = RecordingFolder.projectName

    init(plan: PermanentTrim, stage: URL, new: TrimInventory, newID: UUID) throws {
        guard let project = plan.clip.document else { throw PermanentTrim.changed }
        let data = try LocalStore.readIndex(project)
        let id = UUID()
        let file = stage.appendingPathComponent("." + id.uuidString + ".writing")
        try LocalStore.stage(data,at:file)
        guard try LocalStore.readIndex(file) == data, try RecordingProject.load(file) == plan.original else {
            throw PermanentTrim.changed
        }
        old = plan.inventory
        self.new = new
        self.newID = newID
        backupID = id
        backup = try TrimStamp(file)
        oldProject = try LocalStore.hash(file)
        newProject = try LocalStore.hash(stage.appendingPathComponent(Self.doc))
        oldManifest = plan.source.indexDigest
        newManifest = try LocalStore.hash(stage.appendingPathComponent("Capture/"+ArchiveSession.indexName))
        try LocalStore.syncFolder(stage.appendingPathComponent("Capture"),strict:true)
        try Self.sync(plan.clip.recordingFolder,stage)
    }

    private static func sync(_ root: URL, _ stage: URL) throws {
        try LocalStore.syncFolder(stage,strict:true)
        try LocalStore.syncFolder(root,strict:true)
    }

    private static func present(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path,&info) == 0 { return true }
        guard errno == ENOENT else { throw PermanentTrim.changed }
        return false
    }

    // Both parents are pinned and the two versions are leased. Only a
    // directory moves into a vacant slot. A directory rename cannot
    // overwrite a file or a nonempty directory. Never use this for files.
    private static func move(_ from: URL, to: URL, expecting id: TrimIdentity) throws {
        guard try TrimIdentity(directory:from) == id, try !present(to),
              rename(from.path,to.path) == 0, try TrimIdentity(directory:to) == id else {
            throw PermanentTrim.changed
        }
        try sync(from.deletingLastPathComponent(),to.deletingLastPathComponent())
    }

    // Replace an existing, identified document, never a missing path.
    private static func replace(_ source: URL, _ stamp: TrimStamp, _ hash: String,
                                over file: URL, _ expected: TrimStamp, _ previous: String) throws {
        guard try TrimStamp(source) == stamp, try TrimStamp(file) == expected,
              try LocalStore.hash(source) == hash, try LocalStore.hash(file) == previous,
              try TrimStamp(source) == stamp, try TrimStamp(file) == expected,
              rename(source.path,file.path) == 0, try TrimStamp(file) == stamp else { throw PermanentTrim.changed }
        try sync(file.deletingLastPathComponent(),source.deletingLastPathComponent())
    }

    func checkParked(_ stage: URL) throws {
        let file = stage.appendingPathComponent(backupName)
        guard try TrimInventory(root:stage,keeping:old.document,captureName:Self.parked) == old,
              try TrimStamp(file) == backup, try LocalStore.hash(file) == oldProject,
              try LocalStore.hash(stage.appendingPathComponent(Self.parked+"/"+ArchiveSession.indexName)) == oldManifest
        else { throw PermanentTrim.changed }
    }

    func install(root: URL, stage: URL, transaction: TrimTransaction,
                 checkpoint: (PermanentTrim.Step) throws -> Void) throws {
        let live = root.appendingPathComponent("Capture")
        let next = stage.appendingPathComponent("Capture")
        let saved = stage.appendingPathComponent(backupName)
        try transaction.checkFolders(root:root,stage:stage)
        guard try TrimStamp(saved) == backup, try LocalStore.hash(saved) == oldProject,
              try LocalStore.hash(next.appendingPathComponent(ArchiveSession.indexName)) == newManifest else {
            throw PermanentTrim.changed
        }
        try Self.move(live,to:stage.appendingPathComponent(Self.parked),expecting:old.directory)
        try checkpoint(.parked)
        try transaction.checkFolders(root:root,stage:stage)
        try checkParked(stage)
        try Self.move(next,to:live,expecting:new.directory)
        try checkpoint(.capture)
        try transaction.checkFolders(root:root,stage:stage)
        try checkParked(stage)
        try Self.replace(stage.appendingPathComponent(Self.doc),new.document,newProject,
                         over:root.appendingPathComponent(Self.doc),old.document,oldProject)
    }

    private func restore(root: URL, stage: URL, transaction: TrimTransaction) throws {
        let live = root.appendingPathComponent("Capture")
        let parked = stage.appendingPathComponent(Self.parked)
        let project = root.appendingPathComponent(Self.doc)
        let stamp = try TrimStamp(project)
        guard stamp == old.document || stamp == backup || stamp == new.document else { throw PermanentTrim.changed }
        if try Self.present(parked) {
            try checkParked(stage)
            if try Self.present(live) {
                guard try TrimInventory(root:root,keeping:new.document) == new else { throw PermanentTrim.changed }
                try Self.move(live,to:stage.appendingPathComponent("Capture"),expecting:new.directory)
            }
            try transaction.checkFolders(root:root,stage:stage)
            try Self.move(parked,to:live,expecting:old.directory)
        }
        if stamp == new.document {
            guard try TrimInventory(root:root,keeping:old.document) == old else { throw PermanentTrim.changed }
            try Self.replace(stage.appendingPathComponent(backupName),backup,oldProject,
                             over:project,new.document,newProject)
        }
    }

    func resolve(_ clip: TakeLink, transaction: TrimTransaction, stage: URL?, status: (String) -> Void) throws {
        let root = clip.recordingFolder
        let committed = clip.id == newID
        if !committed, let stage { try restore(root:root,stage:stage,transaction:transaction) }
        guard let file = clip.document else { throw PermanentTrim.changed }
        let document = try TrimStamp(file)
        let keep = committed ? new : old.withDocument(document)
        let pins = try TrimInventory.Pins(clip,inventory:keep)
        let session = try ArchiveSession.read(clip.folder)
        let project = try RecordingProject.load(file)
        guard committed || document == old.document || document == backup,
              try TrimInventory(root:root) == keep, project.matches(session), clip.matches(session),
              try LocalStore.hash(file) == (committed ? newProject : oldProject),
              try LocalStore.hash(clip.folder.appendingPathComponent(ArchiveSession.indexName)) ==
                (committed ? newManifest : oldManifest) else { throw PermanentTrim.changed }
        guard let stage else { return }

        // A restart may follow a drive disconnect. Re-read the selected
        // recording before removing even one file from the other version.
        try keep.checkNames(session)
        try session.master?.verify(in:clip.folder,check:{})
        for part in session.segments {
            status("Verifying saved part \(part.id) of \(session.segments.count)…")
            try autoreleasepool {
                let paths = SegmentPaths(clip.folder,part)
                try paths.checkOriginalIndex(part)
                if let slice = part.slice {
                    guard try LocalStore.hash(paths.packetMap) == slice.mapSHA256 else { throw PermanentTrim.changed }
                } else { try MasterInput.verify(paths,part:part,check:{}) }
            }
        }
        if let log = session.captureLog {
            guard let digest = log.sha256 else { throw PermanentTrim.changed }
            _ = try CaptureLog.checkedHash(clip.folder,expected:digest)
        }
        try transaction.checkFolders(root:root,stage:stage)
        guard try TrimInventory(root:root) == keep else { throw PermanentTrim.changed }
        try pins.confirm()
        try Self.sync(root,stage)
        let saved = stage.appendingPathComponent(backupName)
        if try Self.present(saved) {
            guard try TrimStamp(saved) == backup, try LocalStore.hash(saved) == oldProject else {
                throw PermanentTrim.changed
            }
        }
        if committed {
            try old.withDocument(backup).retire(in:stage,captureName:Self.parked,projectName:backupName,
                                                beforeRemoval:pins.beforeRemoval)
        } else {
            if try Self.present(saved) {
                guard try TrimStamp(saved) == backup, unlink(saved.path) == 0 else { throw PermanentTrim.changed }
            }
            try new.retire(in:stage,beforeRemoval:pins.beforeRemoval)
        }
    }
}
