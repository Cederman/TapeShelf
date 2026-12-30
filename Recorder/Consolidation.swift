// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation

// Changing storage must never apply a viewing cut or advance the project
// revision. Both layouts expose the same checked, part-relative media.
struct Consolidation: Sendable {
    let source: RecordingOriginal
    let request: MKVExport
    let adopting: TrimStamp?
    let workspace: Int64
    let free: Int64
    let movieBytes: Int64
    var clip: TakeLink { source.clip }
    var updating: Bool { source.session.master != nil }
    var movie: URL { clip.folder.appendingPathComponent(RecordingMaster.filename) }

    enum Step: String {
        case building, copied, mapped, prepared, exchanged, synced, exportChecked, quarantined, moved, retiring, retired
    }

    private static let changed = RecordingOriginal.changed
    private static let space = ArchiveError("There isn’t enough room to verify the MKV. Free space on the recording drive and try again.")

    init(clip: TakeLink, space: (URL) throws -> Int64 = LocalStore.free) throws {
        let source = try RecordingOriginal(clip:clip)
        let session = source.session
        guard session.finished, session.failure == nil, source.original.matches(session),
              session.segments.allSatisfy({ $0.error == nil && $0.videoFrames > 0 && $0.audioPackets > 0 }),
              (source.inventory.files[".capture-lock"]?.size ?? 0) == 0 else {
            throw ArchiveError("Consolidation needs a finished recording with verified picture and sound in every part.")
        }
        let request = try MKVExport(folder:clip.folder,session:session,chapters:clip.edits.chapters,destination:clip.mkv)
        let prior = session.master == nil ? try request.existing() : nil
        let estimate = try request.space(for:session.segments,replacing:prior)
        let adopting: TrimStamp?
        if let movie = session.master {
            guard movie.chapters != request.markers else {
                throw ArchiveError("This recording already uses one MKV with your current chapters.")
            }
            adopting = nil
        } else if prior != nil {
            guard source.original.lastExport?.chapters == request.markers else {
                throw ArchiveError("A different Full MKV is beside this project. Move that movie out of the recording folder before consolidating. It hasn’t changed.")
            }
            adopting = try TrimStamp(clip.mkv)
        } else { adopting = nil }
        var overhead: Int64 = 64_000_000
        for part in session.segments {
            guard let size = part.slice?.bytes ?? source.inventory.files[part.file]?.size,
                  (1...MasterSlice.maximumBytes).contains(size) else {
                throw ArchiveError("This recording has an unsupported part size. Keep the original recording.")
            }
            overhead += 65_536 + 96*Int64(part.videoFrames+part.audioPackets)
        }
        self.source = source
        self.request = request
        self.adopting = adopting
        movieBytes = adopting?.size ?? estimate.movie
        workspace = overhead + (adopting == nil ? estimate.required : 32_000_000+Int64(request.markers.count)*200_000)
        free = try space(clip.recordingFolder)
    }

    func recheck(_ catalog: FamilyCatalog, store: CatalogStore) throws {
        try source.recheck(catalog,store:store)
        if let adopting {
            guard try TrimStamp(clip.mkv) == adopting else { throw Self.changed }
        } else if !updating, try request.existing() != nil {
            throw ArchiveError("A Full MKV appeared beside the project. Reopen the recording and check it first.")
        }
    }

    static func workFile(_ name: String) -> Bool {
        ["Parts.ffconcat","Chapters.ffmetadata"].contains(name) ||
            name.range(of:#"^chapter-[0-9]{5,}\.png$"#,options:.regularExpression) != nil
    }

    private func stage(_ stage: URL, job: ReviewJob, checkSpace: () throws -> Void,
                       status: (PermanentTrim.Progress) -> Void, checkpoint: (Step) throws -> Void) throws -> (Swap,Swap.Pins) {
        let output = stage.appendingPathComponent("Capture",isDirectory:true)
        let target = output.appendingPathComponent(RecordingMaster.filename)
        let session = source.session
        guard let document = clip.document else { throw Self.changed }
        let projectHash = try LocalStore.hash(document,check:job.check)
        for part in session.segments {
            try job.check()
            let paths = SegmentPaths(clip.folder,part)
            try autoreleasepool { try paths.checkOriginalIndex(part) }
            let copy = SegmentPaths(output,part)
            try TrimFiles.clone(paths.index,to:copy.index)
            try TrimFiles.clone(paths.journal,to:copy.journal)
        }
        for name in [CaptureLogInfo.filename,"Capture report.md",".DS_Store"] where source.inventory.files[name] != nil {
            try TrimFiles.clone(clip.folder.appendingPathComponent(name),to:output.appendingPathComponent(name))
        }
        if let log = session.captureLog {
            guard let digest = log.sha256, log.issue == nil else {
                throw ArchiveError("Check the original recording log before consolidating.")
            }
            _ = try CaptureLog.checkedHash(output,expected:digest)
        }
        let verified = try job.buildMKV(request,session:session,stage:stage,temp:target,
                                        adopting:adopting == nil ? nil : clip.mkv,protect:true,checkSpace:checkSpace) { status(.init(message:$0)) }
        try checkpoint(.copied)
        // Never retire a source file that was moved into scratch, even
        // if its new name looks like one of the export helpers.
        let protected = source.inventory.protectedInodes(export:adopting)
        for name in try FileManager.default.contentsOfDirectory(atPath:stage.path) where name != "Capture" {
            let item = stage.appendingPathComponent(name)
            guard Self.workFile(name), let stamp = try? TrimStamp(item), !protected.contains(stamp.id.inode),
                  unlink(item.path) == 0 else { throw Self.changed }
        }
        let handle = try MasterMap.open(target)
        let stamp = try MediaStamp(target,handle:handle)
        guard stamp == verified else { throw Self.changed }
        status(.init(message:"Checking the complete MKV…"))
        let digest = try LocalStore.hash(handle,reporting:stamp.bytes,progress:{ done in
            job.update(.validate,done,100,"Checking file contents · \(done)%",lossless:true)
        },check:job.check)
        if let adopting {
            status(.init(message:"Comparing the existing export with the new recording…"))
            guard stamp.bytes == adopting.size, try TrimStamp(clip.mkv) == adopting,
                  try LocalStore.hash(MasterMap.open(clip.mkv),reporting:stamp.bytes,progress:{ done in
                      job.update(.validate,done,100,"Comparing movies · \(done)%",lossless:true)
                  },check:job.check) == digest else { throw Self.changed }
        }
        var next = session
        next.projectLayout = 2
        next.master = RecordingMaster(bytes:stamp.bytes,sha256:digest,chapters:request.markers)
        next.segments = try MasterMap.index(session.segments,from:clip.folder,to:output,check:job.check) { count in
            status(.init(message:"Checking original part \(count) of \(session.segments.count)…",part:count))
        }
        guard try MediaStamp(target) == stamp else { throw Self.changed }
        let manifest = output.appendingPathComponent(ArchiveSession.indexName)
        let expected = try LocalStore.jsonBytes(next)
        try LocalStore.stage(expected,at:manifest)
        let new = try TrimInventory(root:stage,keeping:source.inventory.document)
        let pins = try Swap.Pins(clip,inventory:new,staged:output)
        try checkpoint(.mapped)
        let checked = try ArchiveSession.read(output)
        guard try LocalStore.readIndex(manifest) == expected, try MediaStamp(target) == verified,
              checked.master == next.master, checked.segments == next.segments, source.original.matches(checked),
              try RecordingProject.load(document) == source.original else { throw Self.changed }
        try new.checkNames(checked)
        // The source journals have been parsed and the new maps have
        // reconstructed every original part. Check those exact bytes are
        // still in the directory that will become the live recording.
        for part in checked.segments {
            try autoreleasepool {
                let paths = SegmentPaths(output,part)
                guard let slice = part.slice,
                      try LocalStore.hash(MasterMap.open(paths.packetMap),check:job.check) == slice.mapSHA256,
                      try LocalStore.hash(MasterMap.open(paths.journal),check:job.check) == part.indexSHA256 else {
                    throw Self.changed
                }
            }
        }
        if let hash = checked.captureLog?.sha256 { _ = try CaptureLog.checkedHash(output,expected:hash) }
        // The report may contain information outside the session model.
        // Clone the stored bytes, including any older optional fields.
        var evidence = [String:String]()
        for name in source.inventory.files.keys where name == "Capture report.md" ||
                (name.hasPrefix("Part-") && name.hasSuffix(".json")) {
            try job.check()
            let hash = try LocalStore.hash(MasterMap.open(clip.folder.appendingPathComponent(name)),check:job.check)
            guard new.files[name] != nil,
                  try LocalStore.hash(MasterMap.open(output.appendingPathComponent(name)),check:job.check) == hash else {
                throw Self.changed
            }
            evidence[name] = hash
        }
        guard RecordingFootprint.measure(checked,in:output)?.complete == true else { throw Self.changed }
        try LocalStore.syncFolder(output,strict:true)
        try LocalStore.syncFolder(stage,strict:true)
        try pins.confirm()
        let swap = Swap(old:source.inventory,new:new,oldIndex:source.indexDigest,newIndex:MasterMap.digest(expected),
                        projectHash:projectHash,evidence:evidence,adopting:adopting)
        return (swap,pins)
    }

    @discardableResult
    func apply(to catalog: FamilyCatalog, store: CatalogStore, job: ReviewJob,
               space: (URL) throws -> Int64 = LocalStore.free,
               status: (PermanentTrim.Progress) -> Void = { _ in },
               checkpoint: (Step) throws -> Void = { _ in }) throws -> ShelfEntry {
        let root = clip.recordingFolder
        let rootID = try TrimIdentity(directory:root)
        let locks = try [DiskLease(store.directory),DiskLease(root,inspecting:true),DiskLease(clip.folder,inspecting:true)]
        defer { withExtendedLifetime(locks) {} }
        guard !store.hasPendingTrim else { throw CatalogStore.trimInProgress }
        try job.check()
        try recheck(catalog,store:store)
        func checkSpace() throws {
            guard try space(root) > workspace else { throw Self.space }
        }
        try checkSpace()
        let token = UUID(), work = TrimTransaction.folder(root,token:token)
        let output = work.appendingPathComponent("Capture",isDirectory:true)
        try LocalStore.directory(work)
        let stageID = try TrimIdentity(directory:work)
        var building = true
        defer {
            if building {
                if store.hasPendingTrim {
                    if let saved: TrimTransaction = try? LocalStore.load(store.pendingTrim),
                       saved.token == token, case .makingMovie = saved.phase {
                        try? saved.finish(store:store)
                    }
                } else if (try? TrimIdentity(directory:work)) == stageID {
                    _ = rmdir(output.path)
                    _ = rmdir(work.path)
                }
            }
        }
        try LocalStore.directory(output)
        var journal = TrimTransaction(token:token,volumeID:source.volumeID,rootID:rootID,stageID:stageID,oldID:clip.id,
            phase:.makingMovie(source:source.inventory,scratch:try TrimIdentity(directory:output),export:adopting))
        try journal.record(in:store)
        try LocalStore.syncFolder(store.directory,strict:true)
        let lock = try DiskLease(output)
        defer { withExtendedLifetime(lock) {} }
        let original = try Swap.Pins(clip,inventory:source.inventory)
        try checkpoint(.building)
        let (swap,replacement) = try stage(work,job:job,checkSpace:checkSpace,status:status,checkpoint:checkpoint)
        try recheck(catalog,store:store)
        try job.check()
        try job.publish(lossless:true) {
            status(.init(message:"Updating the recording folder…",committing:true))
            journal.phase = .movie(swap)
            try journal.record(in:store)
            building = false
            try LocalStore.syncFolder(store.directory,strict:true)
            try LocalStore.syncFolder(root,strict:true)
            try checkpoint(.prepared)
            try recheck(catalog,store:store)
            guard try TrimInventory(root:work,keeping:swap.old.document) == swap.new else { throw Self.changed }
            try original.confirm()
            try replacement.confirm()
            try journal.exchange("Capture",root:root)
            try checkpoint(.exchanged)
            status(.init(message:"Verifying the saved MKV before releasing the previous files…",committing:true))
            try journal.finish(store:store,checkpoint:checkpoint,status:{ message in
                status(.init(message:message,committing:true))
            })
        }
        let result = CatalogStore.inspect(clip)
        guard result.state.canReview, result.session?.master != nil else { throw Self.changed }
        return result
    }
}

// The project and catalog are immutable here. The on-disk directory
// identity is the commit decision, including after a lost fsync response.
extension Consolidation {
    struct Swap: Codable {
        let old, new: TrimInventory
        let oldIndex, newIndex, projectHash: String
        let evidence: [String:String]
        let adopting: TrimStamp?

        // File modification times can be restored by a copy utility. Pin
        // change times too, from before hashing until the final removal.
        struct Pins {
            let folder: URL
            let document: URL
            let project: MediaStamp
            let files: [String:MediaStamp]

            init(_ clip: TakeLink, inventory: TrimInventory, staged: URL? = nil) throws {
                guard let url = clip.document else { throw changed }
                document = url
                project = try MediaStamp(url)
                folder = staged ?? clip.folder
                var stamps = [String:MediaStamp]()
                for (name,file) in inventory.files where name != ".DS_Store" && file.size > 0 {
                    stamps[name] = try MediaStamp(folder.appendingPathComponent(name))
                }
                files = stamps
            }

            func check(_ name: String) throws {
                if let original = files[name], try MediaStamp(folder.appendingPathComponent(name)) != original {
                    throw changed
                }
            }

            func confirm() throws {
                guard try MediaStamp(document) == project else { throw changed }
                for name in files.keys { try check(name) }
            }

            func beforeRemoval(_ name: String) throws {
                guard try MediaStamp(document) == project else { throw changed }
                try check(ArchiveSession.indexName)
                try check(RecordingMaster.filename)
                try check(name)
                // Recheck the winning map just before releasing its part.
                // Replacing a single master requires every map to be intact.
                if name == RecordingMaster.filename { try confirm() }
                else if name.hasSuffix(".mkv") {
                    let stem = String(name.dropLast(4))
                    for suffix in [".tsmap",".csv",".json"] { try check(stem+suffix) }
                }
            }
        }

        private func verify(_ clip: TakeLink, keeping target: TrimInventory, index: String,
                            status: (String) -> Void) throws -> ArchiveSession {
            let folder = clip.folder
            guard let project = clip.document, try TrimInventory(root:clip.recordingFolder).sameRecording(as:target),
                  try LocalStore.hash(project) == projectHash,
                  try LocalStore.hash(folder.appendingPathComponent(ArchiveSession.indexName)) == index else { throw changed }
            let session = try ArchiveSession.read(folder)
            guard clip.matches(session), try RecordingProject.load(project).matches(session) else { throw changed }
            try target.checkNames(session)
            for (name,hash) in evidence {
                guard target.files[name] != nil, !name.contains("/"),
                      try LocalStore.hash(MasterMap.open(folder.appendingPathComponent(name)),check:{}) == hash else {
                    throw changed
                }
            }
            // Inventories alone cannot detect an in-place write followed by
            // restoring mtime. The sealed manifest covers all logical hashes.
            try session.master?.verify(in:folder,progress:{ status("Verifying the saved MKV · \($0)%") })
            status("Checking the saved packet indexes…")
            for part in session.segments {
                try autoreleasepool {
                    let paths = SegmentPaths(folder,part)
                    try paths.checkOriginalIndex(part)
                    if let slice = part.slice {
                        guard try LocalStore.hash(paths.packetMap) == slice.mapSHA256 else { throw changed }
                    } else { try MasterInput.verify(paths,part:part,check:{}) }
                }
            }
            if let hash = session.captureLog?.sha256 { _ = try CaptureLog.checkedHash(folder,expected:hash) }
            guard try TrimInventory(root:clip.recordingFolder).sameRecording(as:target) else { throw changed }
            return session
        }

        // The user explicitly chose to move this exact export. The verified
        // clone is already installed. Quarantine by exclusive rename before
        // unlinking, so a replacement at the public path is never deleted.
        private func finishMove(clip: TakeLink, stage: URL, master: RecordingMaster, original: TrimStamp, pins: Pins,
                                checkpoint: (Step) throws -> Void, status: (String) -> Void) throws {
            let root = clip.recordingFolder, movie = clip.mkv
            let held = stage.appendingPathComponent("VerifiedExport.mkv")
            var info = stat()
            if lstat(held.path,&info) != 0 {
                guard errno == ENOENT else { throw changed }
                // A restart after the unlink may find a new export here.
                // Its identity grants no permission to touch it.
                if lstat(movie.path,&info) != 0 {
                    guard errno == ENOENT else { throw changed }
                    return
                }
                guard (try? TrimStamp(movie)) == original else { return }
                let input = try MasterMap.open(movie)
                let stamp = try MediaStamp(movie,handle:input)
                let digest = try LocalStore.hash(input,reporting:stamp.bytes,progress:{
                    status("Checking the export before moving it · \($0)%")
                })
                try checkpoint(.exportChecked)
                // A long hash gives Finder time to replace the public file.
                // Keep any new export at its own path, including an in-place edit.
                guard digest == master.sha256, (try? TrimStamp(movie)) == original,
                      (try? MediaStamp(movie)) == stamp else { return }
                guard renamex_np(movie.path,held.path,UInt32(RENAME_EXCL)) == 0 else { throw changed }
                try LocalStore.syncFolder(root,strict:true)
                try LocalStore.syncFolder(stage,strict:true)
                try checkpoint(.quarantined)
            }
            guard try TrimStamp(held) == original else { throw changed }
            let heldStamp = try MediaStamp(held)
            guard try LocalStore.hash(MasterMap.open(held),reporting:heldStamp.bytes,progress:{
                status("Verifying the moved export · \($0)%")
            }) == master.sha256 else { throw changed }
            try pins.confirm()
            guard try MediaStamp(held) == heldStamp, unlink(held.path) == 0 else { throw changed }
            try LocalStore.syncFolder(stage,strict:true)
            try checkpoint(.moved)
        }

        func finish(clip: TakeLink, stage: URL?, checkpoint: (Step) throws -> Void, status: (String) -> Void) throws {
            let root = clip.recordingFolder
            let identity = try TrimIdentity(directory:clip.folder)
            guard old.document == new.document, old.directory != new.directory,
                  identity == old.directory || identity == new.directory else { throw changed }
            let switched = identity == new.directory
            let keep = switched ? new : old, discard = switched ? old : new
            try LocalStore.syncFolder(clip.folder,strict:true)
            try LocalStore.syncFolder(root,strict:true)
            if let stage { try LocalStore.syncFolder(stage,strict:true) }
            try checkpoint(.synced)
            let pins = try Pins(clip,inventory:keep)
            let session = try verify(clip,keeping:keep,index:switched ? newIndex : oldIndex,status:status)
            try pins.confirm()
            guard let stage else { return }
            if switched, let adopting {
                guard let master = session.master else { throw changed }
                try finishMove(clip:clip,stage:stage,master:master,original:adopting,pins:pins,checkpoint:checkpoint,status:status)
            }
            try pins.confirm()
            guard try TrimInventory(root:root).sameRecording(as:keep) else { throw changed }
            status("Removing the previous recording files…")
            var first = true
            try discard.retire(in:stage,captureOnly:true,beforeRemoval:pins.beforeRemoval) {
                if first {
                    first = false
                    try checkpoint(.retiring)
                    try pins.confirm()
                }
            }
            try checkpoint(.retired)
        }
    }
}
