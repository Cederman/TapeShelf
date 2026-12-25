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
    func load() throws -> FamilyCatalog {
        var info = stat()
        if lstat(index.path,&info) != 0 && errno == ENOENT { return FamilyCatalog() }
        do {
            let item: FamilyCatalog = try LocalStore.load(index)
            try item.validate()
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

    // Only the app's small index changes. Fail closed on a concurrent change
    // or a broken file, keeping the previous good revision beside this one.
    func commit(_ catalog: FamilyCatalog) throws -> FamilyCatalog {
        try catalog.validate()
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard Self.localFolder(directory) else { throw ArchiveError("The shelf needs a local Application Support folder.") }
        let lock = try DiskLease(directory)
        defer { withExtendedLifetime(lock) {} }
        var info = stat()
        if lstat(index.path,&info) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { throw ArchiveError("Cannot replace a linked or special index.") }
            let current = try load()
            guard current.revision == catalog.revision else { throw ArchiveError("The shelf was changed in another window. Refresh and retry.") }
            if current == catalog { return catalog }
            try LocalStore.json(current,at:backup)
        } else if errno != ENOENT { throw ArchiveError("Cannot inspect the current shelf index.") }
        var next = catalog
        next.revision = UUID()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(next)
        guard data.count <= 32*1024*1024 else { throw ArchiveError("The shelf has reached its index size limit. Existing edits are safe.") }
        try LocalStore.save(data,to:index)
        return next
    }

    // An arbitrary MP4 in the same folder is not a trusted timeline. Only a
    // complete no-cuts derivative of this exact set of masters can be used
    // to place new marks. Keep cut or joined movies for standalone viewing.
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
        let contents = (try? FileManager.default.contentsOfDirectory(at:link.folder,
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
        guard let item = try? ArchiveSession.read(url), take.matches(item) else { return ShelfEntry(state:.changed) }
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
    static func relink(_ take: TakeLink, at url: URL, progress: @Sendable (String) -> Void = { _ in }) throws -> TakeLink {
        guard localFolder(url) else { throw ArchiveError("Choose the local capture folder itself.") }
        let lease = try DiskLease(url,inspecting:true)
        defer { withExtendedLifetime(lease) {} }
        let session = try ArchiveSession.read(url)
        var new = take
        try new.update(session,at:url)
        for part in session.segments where part.verified {
            progress("Checking \(part.stem) of \(session.segments.count)")
            let files = SegmentPaths(url,part)
            guard regular(files.master), regular(files.journal),
                  try LocalStore.hash(files.master) == part.masterSHA256,
                  try LocalStore.hash(files.journal) == part.indexSHA256 else {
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
    static func refresh(_ catalog: FamilyCatalog, roots: [URL] = [], specific: [URL] = [], exclude: URL? = nil) -> ShelfSnapshot {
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
        var scanned = Set<String>()
        for url in list {
            let path = url.standardizedFileURL.path
            guard path != exclude?.standardizedFileURL.path, !known.contains(path),
                  scanned.insert(path).inserted, localFolder(url) else { continue }
            let file = url.appendingPathComponent(ArchiveSession.indexName)
            guard regular(file) else {
                if specific.contains(url) { result.notes.append("Select a folder containing Capture.json.") }
                continue
            }
            do {
                let item = try ArchiveSession.read(url)
                if let (i,j) = result.catalog.positions(item.id), result.catalog.tapes[i].takes[j].path != path {
                    if specific.contains(url) || !FileManager.default.fileExists(atPath:result.catalog.tapes[i].takes[j].path) {
                        result.notes.append("Already listed. Use Locate to verify the new folder for \(item.title.prefix(80)).")
                    }
                    continue
                }
                try result.catalog.include(item,at:url)
            } catch { result.notes.append("Could not read " + url.lastPathComponent + ".") }
        }
        for take in result.catalog.tapes.flatMap(\.takes) {
            var entry = inspect(take,exclude:exclude)
            if let item = entry.session {
                do { try result.catalog.edit(take.id) { try $0.update(item,at:take.folder) } }
                catch { entry = ShelfEntry(state:.changed) }
            }
            result.entries[take.id] = entry
        }
        return result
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
