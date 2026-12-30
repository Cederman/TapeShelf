// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

struct ShelfSnapshot {
    var catalog: FamilyCatalog
    var entries: [UUID:ShelfEntry] = [:]
    var notes = [String]()
}

struct CatalogStore: Sendable {
    let directory: URL
    var index: URL { directory.appendingPathComponent("Shelf.json") }
    var backup: URL { directory.appendingPathComponent("Shelf.previous.json") }
    static var personal: Self {
        let home = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        return Self(directory:home.appendingPathComponent("local.vhscapture.signalmonitor",isDirectory:true))
    }

    private static func regular(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path,&info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
    private static func localFolder(_ url: URL) -> Bool {
        guard url.isFileURL, url.path.hasPrefix("/") else { return false }
        var info = stat()
        return lstat(url.path,&info) == 0 && info.st_mode & S_IFMT == S_IFDIR && (try? LocalStore.free(url)) != nil
    }
    func load(projects: Bool = true) throws -> FamilyCatalog {
        var info = stat()
        if lstat(index.path,&info) != 0 && errno == ENOENT { return FamilyCatalog() }
        do {
            var item: FamilyCatalog = try LocalStore.load(index)
            try item.validate()
            if projects {
                for i in item.tapes.indices {
                    for j in item.tapes[i].takes.indices where item.tapes[i].takes[j].portable {
                        try? item.tapes[i].takes[j].loadProject()
                    }
                }
            }
            return item
        } catch {
            throw ArchiveError("Cannot read Shelf.json. The index and previous version were left intact. Capture folders still open in the viewfinder.")
        }
    }

    // Explicit recovery only. Never let a stale recovery prompt replace an
    // index which has become readable again. Preserve the unreadable file
    // verbatim before atomically installing the validated previous revision.
    func previous() throws -> FamilyCatalog {
        let value: FamilyCatalog = try LocalStore.load(backup)
        try value.validate()
        return value
    }

    func restorePrevious(matching revision: UUID) throws -> URL {
        guard Self.localFolder(directory) else { throw ArchiveError("Cannot reach the local index folder.") }
        let lease = try DiskLease(directory)
        defer { withExtendedLifetime(lease) {} }
        guard !hasPendingTrim else { throw Self.trimInProgress }
        guard Self.regular(index), (try? load()) == nil else {
            throw ArchiveError("The current index changed. Refresh the archive before trying again.")
        }
        var old = try previous()
        guard old.revision == revision else { throw ArchiveError("The previous index changed. Refresh first.") }
        let rescue = directory.appendingPathComponent("Shelf.unreadable-\(UUID().uuidString).json")
        try FileManager.default.copyItem(at:index,to:rescue)
        try LocalStore.syncFolder(directory)
        old.revision = UUID()
        try LocalStore.json(old,at:index)
        return rescue
    }

    // A project edit can leave the entire local index unchanged. Compare
    // only the stored fields and check both revisions before each save.
    func commit(_ catalog: FamilyCatalog, holding lease: DiskLease? = nil) throws -> FamilyCatalog {
        try catalog.validate()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard Self.localFolder(directory) else { throw ArchiveError("The shelf needs a local Application Support folder.") }
        let lock = try lease ?? DiskLease(directory)
        defer { withExtendedLifetime(lock) {} }
        if lease == nil, hasPendingTrim { try protectPendingClip(in:catalog) }
        var next = catalog
        var local = catalog
        for i in local.tapes.indices {
            for j in local.tapes[i].takes.indices where local.tapes[i].takes[j].portable {
                local.tapes[i].takes[j].attach(nil)
            }
        }
        var info = stat()
        if lstat(index.path,&info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw ArchiveError("Cannot replace a linked or special index.") }
            let current = try load(projects:false)
            guard current.revision == catalog.revision else { throw ArchiveError("The shelf was changed in another window. Refresh and retry.") }
            try next.saveProjects()
            if current == local { return next }
            try LocalStore.json(current,at:backup)
        } else if errno != ENOENT { throw ArchiveError("Cannot inspect the current shelf index.") }
        else { try next.saveProjects() }
        next.revision = UUID()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(next)
        guard data.count <= 32*1024*1024 else { throw ArchiveError("The shelf has reached its index size limit. Existing edits are safe.") }
        try LocalStore.save(data,to:index)
        return next
    }

    // Identify a full export for the storage readout and legacy project
    // links. Review, marks and playback always use the source recording.
    static func playbackLog(_ movie: URL, for item: ArchiveSession) -> ReviewLog? {
        let sidecar = movie.deletingPathExtension().appendingPathExtension("json")
        guard movie.isFileURL, movie.pathExtension.lowercased() == "mp4", regular(movie), regular(sidecar),
              let log: ReviewLog = try? LocalStore.load(sidecar), log.session == item.id, item.finished,
              log.masters == item.segments.compactMap(\.masterSHA256), log.originMS == 0,
              log.removedTicks == 0, log.frames == ((item.lengthMS+39)/40)*2,
              log.gaps == ReviewOptions.Gaps.maintain.rawValue, !log.spans.contains(where:\.removed),
              log.validMap else { return nil }
        return log
    }
    static func copy(for link: TakeLink, session: ArchiveSession) -> URL? {
        if let path = link.viewingCopy, path.hasPrefix("/") {
            let url = URL(fileURLWithPath:path)
            if playbackLog(url,for:session) != nil { return url }
        }
        guard localFolder(link.exports) else { return nil }
        if let relative = link.project?.viewingCopy {
            let url = link.recordingFolder.appendingPathComponent(relative)
            if playbackLog(url,for:session) != nil { return url }
        }
        let contents = (try? FileManager.default.contentsOfDirectory(at:link.exports,
            includingPropertiesForKeys:[.contentModificationDateKey],options:[.skipsHiddenFiles])) ?? []
        let movies = contents.filter { $0.pathExtension.lowercased() == "mp4" }
        let latest = movies.sorted {
            let l = try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
            let r = try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
            return (l ?? .distantPast) > (r ?? .distantPast)
        }
        return latest.first { playbackLog($0,for:session) != nil }
    }

    static func inspect(_ take: TakeLink, exclude: URL? = nil) -> ShelfEntry {
        let url = take.folder
        if let exclude, url.standardizedFileURL.path == exclude.standardizedFileURL.path { return ShelfEntry(state:.busy) }
        guard localFolder(url) else { return ShelfEntry(state:.missing) }
        guard let item = try? RecordingFolder.readMedia(url), take.matches(item) else { return ShelfEntry(state:.changed) }
        if item.finished && take.finished && take.portable && take.project?.matches(item) != true { return ShelfEntry(state:.changed) }
        if !item.finished, (try? DiskLease(url,inspecting:true)) == nil { return ShelfEntry(state:.busy) }
        let footprint = RecordingFootprint.measure(item,in:url)
        if !ArchiveRecovery.missingParts(item,in:url).isEmpty { return ShelfEntry(state:.incomplete,session:item,footprint:footprint) }
        if !item.finished { return ShelfEntry(state:.unfinished,session:item,footprint:footprint) }
        var shown = item
        if item.captureLog?.sha256 != nil && !regular(url.appendingPathComponent(CaptureLogInfo.filename)) {
            shown.captureLog?.issue = "Recording log missing. The master files are still available."
        }
        let movie = copy(for:take,session:shown)
        return ShelfEntry(state:shown.hasIssues ? .review : .ready,session:shown,copy:movie,footprint:footprint,
                          viewingCopyBytes:movie.flatMap(RecordingFootprint.viewingCopyBytes))
    }

    // Relinking is explicit and verifies every previously checked file. A
    // copy of Capture.json alone is not enough to replace a working link.
    static func relink(_ take: TakeLink, at chosen: URL, progress: @Sendable (String) -> Void = { _ in }) throws -> TakeLink {
        let url = RecordingFolder.capture(in:chosen)
        guard localFolder(url) else { throw ArchiveError("Choose the local capture folder itself.") }
        let lease = try DiskLease(url,inspecting:true)
        defer { withExtendedLifetime(lease) {} }
        let session = try RecordingFolder.readMedia(url)
        var new = take
        try new.update(session,at:url)
        if session.finished {
            try new.loadProject()
            if let project = new.project, !project.matches(session) { throw ArchiveError("The project does not match these files.") }
        }
        if let master = session.master {
            progress("Checking the consolidated MKV…")
            try master.verify(in:url)
        }
        for part in session.segments where part.verified {
            progress("Checking \(part.stem) of \(session.segments.count)")
            let files = SegmentPaths(url,part)
            if part.slice != nil { try autoreleasepool { try files.checkOriginalIndex(part) } }
            guard regular(files.master), regular(files.journal),
                  (try? MasterInput.verify(files,part:part,check:{})) != nil,
                  try (part.slice != nil || LocalStore.hash(files.journal) == part.indexSHA256) else {
                throw ArchiveError("The checked files in this folder do not match. Kept the original location.")
            }
        }
        if let digest = session.captureLog?.sha256 {
            progress("Checking the signal log…")
            do { _ = try CaptureLog.checkedHash(url,expected:digest) }
            catch { throw ArchiveError("The master files matched, but the recording log is missing or changed. Kept the original location.") }
        }
        return new
    }

    // Read only app-created folders immediately inside the selected roots.
    // A user-chosen single recording can have any name, even after a move.
    static func refresh(_ catalog: FamilyCatalog, roots: [URL] = [], specific: [URL] = [], exclude: URL? = nil,
                        pendingTrim: UUID? = nil, restoreRemoved: Bool = false) -> ShelfSnapshot {
        var result = ShelfSnapshot(catalog:catalog)
        var list = specific
        var seen = Set<String>()
        for parent in roots+catalog.roots.map({URL(fileURLWithPath:$0,isDirectory:true)}) where seen.insert(parent.standardizedFileURL.path).inserted {
            guard localFolder(parent),
                  let found = try? FileManager.default.contentsOfDirectory(at:parent,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles]) else {
                result.notes.append("Cannot reach " + parent.lastPathComponent + ".")
                continue
            }
            list += found.filter { $0.lastPathComponent.hasPrefix("VHS ") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        let known = Set(catalog.tapes.flatMap(\.takes).map(\.path))
        let removed = Set(catalog.removed.flatMap(\.takes).map(\.id))
        var scanned = Set<String>()
        for selection in list {
            let url = RecordingFolder.capture(in:selection)
            let path = url.standardizedFileURL.path
            guard path != exclude?.standardizedFileURL.path, !known.contains(path),
                  scanned.insert(path).inserted, localFolder(url) else { continue }
            let file = url.appendingPathComponent(ArchiveSession.indexName)
            guard regular(file) else {
                if specific.contains(selection) { result.notes.append("Select a recording folder or its Capture folder.") }
                continue
            }
            do {
                let item = try ArchiveSession.read(url)
                // A background capture notification can name a specific
                // folder too. Only an explicit Add or Open should restore.
                if removed.contains(item.id) && !(restoreRemoved && specific.contains(selection)) { continue }
                if let (i,j) = result.catalog.positions(item.id), result.catalog.tapes[i].takes[j].path != path {
                    if specific.contains(selection) || !FileManager.default.fileExists(atPath:result.catalog.tapes[i].takes[j].path) {
                        result.notes.append("Already listed. Use Locate Recording to verify the new folder for \(item.title.prefix(80)).")
                    }
                    continue
                }
                if item.portable && url.lastPathComponent != "Capture" {
                    throw ArchiveError("Choose the whole recording folder. Keep the original parts in Capture.")
                }
                if item.finished && item.portable {
                    var take = TakeLink(item,at:url)
                    try take.loadProject()
                    guard take.project?.matches(item) == true else { throw ArchiveError("The project does not match the recording.") }
                }
                try result.catalog.include(item,at:url)
            } catch { result.notes.append(selection.lastPathComponent + ". " + error.localizedDescription) }
        }
        for var take in result.catalog.tapes.flatMap(\.takes) {
            if take.id == pendingTrim {
                result.entries[take.id] = ShelfEntry(state:.busy)
                continue
            }
            if take.portable, take.finished, localFolder(take.recordingFolder) {
                do { try take.loadProject() }
                catch {
                    take.attach(nil)
                    result.notes.append(error.localizedDescription)
                }
            }
            var entry = inspect(take,exclude:exclude)
            do {
                if let item = entry.session {
                    let newlyClosed = !take.finished && item.finished
                    try take.update(item,at:take.folder)
                    if newlyClosed { try take.loadProject(); entry = inspect(take,exclude:exclude) }
                }
                try result.catalog.edit(take.id) { $0 = take }
            } catch { entry = ShelfEntry(state:.changed) }
            result.entries[take.id] = entry
        }
        return result
    }
}

private extension FamilyCatalog {
    mutating func saveProjects() throws {
        for i in tapes.indices {
            for j in tapes[i].takes.indices where tapes[i].takes[j].portable {
                try tapes[i].takes[j].saveProject()
            }
        }
    }
}

extension ReviewLog {
    var validMap: Bool {
        guard (1...140_000_000).contains(frames), ArchiveSession.times.contains(originMS),
              !spans.isEmpty, originMS % 40 == 0 else { return false }
        var input = originMS, output = 0
        for s in spans {
            guard s.sourceStart == input, s.sourceEnd > input, s.sourceEnd <= 2_678_400_040,
                  s.movieStart == output, s.sourceEnd%40 == 0,
                  s.movieEnd == output + (s.removed ? 0 : s.sourceEnd-input) else { return false }
            input = s.sourceEnd
            output = s.movieEnd
        }
        let holds = heldPictureMS ?? []
        let drops = droppedPictureMS ?? []
        guard holds.allSatisfy({ $0 >= max(40,originMS) && $0 < input && $0%40 == 0 }),
              zip(holds,holds.dropFirst()).allSatisfy({ $0 < $1 }),
              droppedPictureMS == nil || drops.count == droppedVideo,
              drops.allSatisfy({ $0 >= originMS && $0 < input && $0%40 == 0 }) else { return false }
        return output == frames*20 && removedTicks == (input-originMS-output)/40 && validEdits(through:input)
    }
    func sourceMS(at movie: Int) -> Int? {
        guard validMap, movie >= 0, movie < frames*20,
              let span = spans.first(where:{ $0.movieStart <= movie && movie < $0.movieEnd }) else { return nil }
        return span.sourceStart + (movie-span.movieStart)
    }
    func movieMS(at source: Int) -> Int? {
        guard validMap, let span = spans.first(where:{ $0.sourceStart <= source && source < $0.sourceEnd }), !span.removed else { return nil }
        return span.movieStart + (source-span.sourceStart)
    }
}
