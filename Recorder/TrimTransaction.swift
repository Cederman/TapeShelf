// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation

// Pin the volume UUID separately. st_dev can change when a drive is
// reconnected. Even a Finder duplicate has different inode numbers.
struct TrimIdentity: Codable, Equatable, Sendable {
    let inode: ino_t
    let born: Timestamp
    struct Timestamp: Codable, Equatable {
        let seconds: Int
        let nanos: Int
        init(_ value: timespec) { seconds = value.tv_sec; nanos = value.tv_nsec }
    }
    init(_ info: stat) {
        inode = info.st_ino
        born = Timestamp(info.st_birthtimespec)
    }
    init(directory url: URL) throws {
        var info = stat()
        guard url.isFileURL, url.path != "/", url.resolvingSymlinksInPath().standardizedFileURL.path == url.path,
              lstat(url.path,&info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw PermanentTrim.changed }
        self.init(info)
    }
}

struct TrimStamp: Codable, Equatable, Sendable {
    let id: TrimIdentity
    let size: Int64
    let modified: TrimIdentity.Timestamp
    init(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, (0...Int64(1<<44)).contains(info.st_size) else {
            throw ArchiveError("Check \(url.lastPathComponent). Deleting excluded parts requires regular files without links.")
        }
        id = TrimIdentity(info)
        size = info.st_size
        modified = TrimIdentity.Timestamp(info.st_mtimespec)
    }
}

struct TrimInventory: Codable, Equatable, Sendable {
    let directory: TrimIdentity
    let document: TrimStamp
    let files: [String:TrimStamp]
    init(root: URL) throws {
        let capture = root.appendingPathComponent("Capture",isDirectory:true)
        directory = try TrimIdentity(directory:capture)
        document = try TrimStamp(root.appendingPathComponent(RecordingFolder.projectName))
        let names = try FileManager.default.contentsOfDirectory(atPath:capture.path)
        var files = [String:TrimStamp]()
        for name in names {
            files[name] = try TrimStamp(capture.appendingPathComponent(name))
        }
        self.files = files
    }

    func checkNames(_ session: ArchiveSession) throws {
        var expected: Set = [ArchiveSession.indexName]
        for part in session.segments {
            for suffix in [".mkv",".csv",".json"] { expected.insert(part.stem+suffix) }
        }
        if session.captureLog != nil { expected.insert(CaptureLogInfo.filename) }
        let existing = Set(files.keys)
        guard expected.isSubset(of:existing) else { throw ArchiveError("A part or index is missing. Check the original recording folder.") }
        guard existing.subtracting(expected).isSubset(of:[".capture-lock","Capture report.md",".DS_Store"]) else {
            throw ArchiveError("Capture contains extra files. Check the folder before removing footage.")
        }
    }

    // Only the files already checked for this transaction may be retired.
    // A restart may find that a previous pass removed some of them.
    func retire(in stage: URL) throws {
        let capture = stage.appendingPathComponent("Capture",isDirectory:true)
        let fm = FileManager.default
        let names = Set(try fm.contentsOfDirectory(atPath:stage.path))
        guard names.isSubset(of:["Capture",RecordingFolder.projectName]) else { throw PermanentTrim.changed }
        var pending: [(URL,TrimStamp)] = []
        if names.contains("Capture") {
            guard try TrimIdentity(directory:capture) == directory else { throw PermanentTrim.changed }
            for name in try fm.contentsOfDirectory(atPath:capture.path) {
                let url = capture.appendingPathComponent(name)
                guard let stamp = files[name], try TrimStamp(url) == stamp else { throw PermanentTrim.changed }
                pending.append((url,stamp))
            }
        }
        if names.contains(RecordingFolder.projectName) {
            let url = stage.appendingPathComponent(RecordingFolder.projectName)
            guard try TrimStamp(url) == document else { throw PermanentTrim.changed }
            pending.append((url,document))
        }
        for (url,stamp) in pending {
            guard try TrimStamp(url) == stamp, unlink(url.path) == 0 else { throw PermanentTrim.changed }
        }
        if names.contains("Capture"), rmdir(capture.path) != 0 { throw PermanentTrim.changed }
        guard rmdir(stage.path) == 0 else { throw PermanentTrim.changed }
    }
}

// Save the recovery record in the local catalog, never in an imported
// recording. The durable shelf entry decides which pair of files wins.
private struct TrimTransaction: Codable {
    let token: UUID
    let volumeID: String
    let rootID: TrimIdentity
    let stageID: TrimIdentity
    let oldID: UUID
    // The local journal exists before the first clone or decode. A
    // power loss while checking a long tape mustn't strand the spool.
    enum Phase: Codable {
        case building(source: TrimIdentity, scratch: TrimIdentity)
        case ready(old: TrimInventory, new: TrimInventory, newID: UUID)
    }
    var phase: Phase

    func link(in catalog: FamilyCatalog) throws -> TakeLink {
        let old = catalog.positions(oldID)
        if case let .ready(_,_,newID) = phase, let (i,j) = catalog.positions(newID) {
            guard old == nil else { throw PermanentTrim.changed }
            return catalog.tapes[i].takes[j]
        }
        guard let (i,j) = old else { throw PermanentTrim.changed }
        return catalog.tapes[i].takes[j]
    }

    func record(in store: CatalogStore) throws {
        let bytes = try JSONEncoder().encode(self)
        guard bytes.count <= 32*1024*1024 else { throw ArchiveError("Too many files for a safe trim.") }
        try LocalStore.save(bytes,to:store.pendingTrim)
    }

    static func folder(_ root: URL, token: UUID) -> URL {
        root.appendingPathComponent(".TapeShelf-\(token.uuidString)",isDirectory:true)
    }

    func exchange(_ name: String, root: URL) throws {
        let stage = Self.folder(root,token:token)
        guard try root.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString == volumeID,
              try TrimIdentity(directory:root) == rootID, try TrimIdentity(directory:stage) == stageID,
              renamex_np(root.appendingPathComponent(name).path,stage.appendingPathComponent(name).path,UInt32(RENAME_SWAP)) == 0 else {
            throw ArchiveError("The disk couldn’t safely exchange the two versions of the recording.")
        }
        try LocalStore.syncFolder(root)
        try LocalStore.syncFolder(stage)
    }

    // Scratch is a private directory we created and never exchanged.
    // Never recurse into an unexpected directory or follow a link when
    // cleaning up an interrupted encode.
    private func discardScratch(_ stage: URL, expected: TrimIdentity) throws {
        let capture = stage.appendingPathComponent("Capture")
        let fm = FileManager.default
        let contents = try fm.contentsOfDirectory(atPath:stage.path)
        var files: [(URL,TrimStamp)] = []
        func temporary(_ name: String, suffix: String) -> Bool {
            name.hasPrefix(".") && name.hasSuffix(suffix) &&
                UUID(uuidString:String(name.dropFirst().dropLast(suffix.count))) != nil
        }
        for name in contents where name != "Capture" {
            guard name == RecordingFolder.projectName || temporary(name,suffix:".writing") else { throw PermanentTrim.changed }
            let file = stage.appendingPathComponent(name)
            files.append((file,try TrimStamp(file)))
        }
        if contents.contains("Capture") {
            guard try TrimIdentity(directory:capture) == expected else { throw PermanentTrim.changed }
            let known = [ArchiveSession.indexName,CaptureLogInfo.filename,"Capture report.md",".capture-lock",".DS_Store"]
            for name in try fm.contentsOfDirectory(atPath:capture.path) {
                guard known.contains(name) || temporary(name,suffix:".writing") || temporary(name,suffix:".log") ||
                    name.range(of:#"^Part-[0-9]{5,}\.(csv|json|mkv|incoming\.mkv)$"#,options:.regularExpression) != nil ||
                    name.range(of:#"^\.Part-[0-9]{5,}-[A-F0-9-]{36}\.pending\.mkv$"#,options:.regularExpression) != nil else {
                    throw PermanentTrim.changed
                }
                let file = capture.appendingPathComponent(name)
                files.append((file,try TrimStamp(file)))
            }
        }
        for (url,stamp) in files {
            guard try TrimStamp(url) == stamp, unlink(url.path) == 0 else { throw PermanentTrim.changed }
        }
        if contents.contains("Capture"), rmdir(capture.path) != 0 { throw PermanentTrim.changed }
        guard rmdir(stage.path) == 0 else { throw PermanentTrim.changed }
    }

    func finish(store: CatalogStore) throws {
        let clip = try link(in:store.load(projects:false)), root = clip.recordingFolder
        let stage = Self.folder(root,token:token)
        guard clip.projectName == RecordingFolder.projectName,
              try root.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString == volumeID,
              try TrimIdentity(directory:root) == rootID else {
            throw PermanentTrim.changed
        }
        var info = stat()
        let exists = lstat(stage.path,&info) == 0
        if exists { guard try TrimIdentity(directory:stage) == stageID else { throw PermanentTrim.changed } }
        else if errno != ENOENT { throw PermanentTrim.changed }
        switch phase {
        case let .building(source,scratch):
            guard try TrimIdentity(directory:clip.folder) == source else { throw PermanentTrim.changed }
            if exists { try discardScratch(stage,expected:scratch) }
        case let .ready(old,new,newID):
            try resolve(clip,stage:exists ? stage : nil,keep:clip.id == newID ? new : old,
                        other:clip.id == newID ? old : new)
        }
        try LocalStore.syncFolder(root)
        guard unlink(store.pendingTrim.path) == 0 else { throw PermanentTrim.changed }
        try LocalStore.syncFolder(store.directory)
    }

    private func resolve(_ clip: TakeLink, stage: URL?, keep: TrimInventory, other: TrimInventory) throws {
        let root = clip.recordingFolder
        if let stage {
            let doc = RecordingFolder.projectName
            if try TrimStamp(root.appendingPathComponent(doc)) == other.document {
                guard try TrimStamp(stage.appendingPathComponent(doc)) == keep.document else { throw PermanentTrim.changed }
                try exchange(doc,root:root)
            }
            if try TrimIdentity(directory:clip.folder) == other.directory {
                guard try TrimIdentity(directory:stage.appendingPathComponent("Capture")) == keep.directory else {
                    throw PermanentTrim.changed
                }
                try exchange("Capture",root:root)
            }
        }
        guard try TrimInventory(root:root) == keep,
              let file = clip.document, try RecordingProject.load(file).recordingID == clip.id,
              try clip.matches(ArchiveSession.read(clip.folder)) else { throw PermanentTrim.changed }
        if let stage { try other.retire(in:stage) }
    }
}

extension CatalogStore {
    fileprivate var pendingTrim: URL { directory.appendingPathComponent("PendingTrim.json") }
    var hasPendingTrim: Bool {
        var info = stat()
        return lstat(pendingTrim.path,&info) == 0 || errno != ENOENT
    }
    static let trimInProgress = ArchiveError("Reconnect the recording drive and refresh Archive to finish the previous trim.")

    func pendingClip(in catalog: FamilyCatalog) throws -> TakeLink {
        let transaction: TrimTransaction = try LocalStore.load(pendingTrim)
        return try transaction.link(in:catalog)
    }

    // A disconnected drive mustn't prevent saving another recording or
    // quitting. Freeze just the pending clip, including its local link.
    func protectPendingClip(in next: FamilyCatalog) throws {
        let current = try pendingClip(in:load(projects:false))
        var proposed = try pendingClip(in:next)
        guard proposed.project == proposed.originalProject else { throw Self.trimInProgress }
        proposed.attach(nil)
        guard proposed == current else { throw Self.trimInProgress }
    }

    func resumeTrim() throws {
        guard hasPendingTrim else { return }
        let lease = try DiskLease(directory)
        defer { withExtendedLifetime(lease) {} }
        let saved: TrimTransaction = try LocalStore.load(pendingTrim)
        let clip = try saved.link(in:load(projects:false))
        let locks = try [DiskLease(clip.recordingFolder,inspecting:true),DiskLease(clip.folder,inspecting:true)]
        defer { withExtendedLifetime(locks) {} }
        try saved.finish(store:self)
    }
}

extension PermanentTrim {
    enum Step { case prepared, capture, project, catalog }

    func apply(to catalog: FamilyCatalog, store: CatalogStore, job: ReviewJob,
               status: (Progress) -> Void = { _ in }, checkpoint: (Step) throws -> Void = { _ in }) throws -> Receipt {
        let root = clip.recordingFolder
        let rootID = try TrimIdentity(directory:root)
        let lease = try DiskLease(store.directory)
        let locks = try [DiskLease(root,inspecting:true),DiskLease(clip.folder,inspecting:true)]
        defer { withExtendedLifetime((lease,locks)) {} }
        guard !store.hasPendingTrim else { throw CatalogStore.trimInProgress }
        try job.check()
        try recheck(catalog,store:store)
        guard try LocalStore.free(root) > workspace else { throw Self.space }
        let token = UUID()
        let stage = TrimTransaction.folder(root,token:token)
        try LocalStore.directory(stage)
        let stageID = try TrimIdentity(directory:stage)
        let capture = stage.appendingPathComponent("Capture",isDirectory:true)
        var building = true
        defer {
            if building {
                if store.hasPendingTrim {
                    if let saved: TrimTransaction = try? LocalStore.load(store.pendingTrim),
                       saved.token == token, case .building = saved.phase {
                        try? saved.finish(store:store)
                    }
                } else if (try? TrimIdentity(directory:stage)) == stageID {
                    // A failure before the journal was created can leave
                    // only these two empty directories.
                    _ = rmdir(capture.path)
                    _ = rmdir(stage.path)
                }
            }
        }
        try LocalStore.directory(capture)
        var transaction = TrimTransaction(token:token,volumeID:volumeID,rootID:rootID,stageID:stageID,oldID:clip.id,
            phase:.building(source:inventory.directory,scratch:try TrimIdentity(directory:capture)))
        try transaction.record(in:store)
        let destinationLock = try DiskLease(capture)
        defer { withExtendedLifetime(destinationLock) {} }
        let result = try self.stage(in:stage,job:job,status:status)
        let new = try TrimInventory(root:stage)
        let stagedSession = try ArchiveSession.read(capture)
        try new.checkNames(stagedSession)
        guard let measured = RecordingFootprint.measure(stagedSession,in:capture), measured.complete,
              let after = measured.bytes, after < before else {
            throw ArchiveError("This cut wouldn’t free disk space. Your exclusions are still saved.")
        }
        var next = catalog
        guard next.tapes.flatMap(\.takes).allSatisfy({ $0.project == $0.originalProject }) else {
            throw ArchiveError("Save your project edits before removing footage.")
        }
        try next.edit(clip.id) { $0 = result }
        if next.focused == clip.id { next.focused = result.id }
        if next.review?.clip == clip.id { next.review = nil }
        if next.replay?.clip == clip.id { next.replay = nil }
        try next.validate()
        try checkpoint(.prepared)
        try recheck(catalog,store:store)
        try job.check()
        var warning: String?
        try job.publish(lossless:true) {
            status(Progress(message:"Updating Archive…",committing:true))
            transaction.phase = .ready(old:inventory,new:new,newID:result.id)
            try transaction.record(in:store)
            building = false
            do {
                guard try TrimInventory(root:root) == inventory, try TrimInventory(root:stage) == new else { throw Self.changed }
                try transaction.exchange("Capture",root:root)
                try checkpoint(.capture)
                try transaction.exchange(RecordingFolder.projectName,root:root)
                try checkpoint(.project)
                guard try TrimInventory(root:root) == new, try TrimInventory(root:stage) == inventory,
                      CatalogStore.inspect(result).state.canReview else { throw Self.changed }
                next = try store.commit(next,holding:lease)
                try checkpoint(.catalog)
            } catch {
                // A failed directory sync can follow a successful rename.
                // Inspect the durable revision before choosing what to undo.
                let saved = try store.load()
                if saved.positions(result.id) == nil {
                    try transaction.finish(store:store)
                    throw error
                }
                next = saved
            }
            status(Progress(message:"Releasing the excluded files…",committing:true))
            do { try transaction.finish(store:store) }
            catch { warning = "The shorter recording is saved. Refresh Archive to finish releasing space." }
        }
        return Receipt(catalog:next,clip:result,entry:CatalogStore.inspect(result),reduction:before-after,warning:warning)
    }
}
