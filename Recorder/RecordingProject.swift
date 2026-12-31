// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

// The recorder, packet indexes and log reader continue to work in Capture/.
// The enclosing directory is the unit a person moves or copies in Finder.
enum RecordingFolder {
    static let projectName = "Recording.tapeshelf"
    static let movieName = RecordingMaster.filename

    static func directory(_ url: URL) -> Bool {
        var info = stat()
        return url.isFileURL && lstat(url.path,&info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    static func regular(_ url: URL) -> Bool {
        var info = stat()
        return url.isFileURL && lstat(url.path,&info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    static func capture(in selection: URL) -> URL {
        if regular(selection.appendingPathComponent(ArchiveSession.indexName)) { return selection }
        let nested = selection.appendingPathComponent("Capture",isDirectory:true)
        return directory(selection) && directory(nested) ? nested : selection
    }

    static func checkDestination(_ parent: URL) throws {
        var folder = parent.resolvingSymlinksInPath().standardizedFileURL
        while folder.path != "/" {
            if regular(folder.appendingPathComponent(ArchiveSession.indexName)) ||
                regular(folder.appendingPathComponent("Capture/Capture.json")) {
                throw ArchiveError("Choose a destination outside the existing recording folder.")
            }
            let next = folder.deletingLastPathComponent()
            if next.path == folder.path { break }
            folder = next
        }
    }

    static func create(at root: URL) throws -> URL {
        try checkDestination(root.deletingLastPathComponent())
        try LocalStore.directory(root)
        let capture = root.appendingPathComponent("Capture",isDirectory:true)
        try LocalStore.directory(capture)
        try LocalStore.directory(root.appendingPathComponent("Exports",isDirectory:true))
        try LocalStore.syncFolder(root)
        return capture
    }

    static func exports(for capture: URL, portable: Bool) -> URL {
        portable ? capture.deletingLastPathComponent().appendingPathComponent("Exports",isDirectory:true) : capture
    }

    // The export sheet can resolve a destination without creating a folder.
    static func proposedExport(_ chosen: URL?, capture: URL, portable: Bool) throws -> URL {
        guard portable else { return chosen ?? capture }
        let root = capture.deletingLastPathComponent()
        let exports = self.exports(for:capture,portable:true)
        if let chosen, ![root,capture,exports].contains(where:{ $0.standardizedFileURL.path == chosen.standardizedFileURL.path }) {
            try checkDestination(chosen)
            return chosen
        }
        return exports
    }

    static func exportDestination(_ chosen: URL?, capture: URL, portable: Bool) throws -> URL {
        let exports = try proposedExport(chosen,capture:capture,portable:portable)
        if portable, exports == self.exports(for:capture,portable:true), !directory(exports) {
            try LocalStore.directory(exports)
        }
        return exports
    }

    // Only search for a renamed master when its numbered path is absent.
    // The verified digest is the sole match criterion. Never rename a source.
    static func readMedia(_ capture: URL, check: () throws -> Void = {}) throws -> ArchiveSession {
        var session = try ArchiveSession.read(capture)
        guard session.projectLayout == 1, capture.lastPathComponent == "Capture" else { return session }
        let missing = session.segments.indices.filter {
            let item = session.segments[$0]
            return item.verified && !regular(SegmentPaths(capture,item).master)
        }
        guard !missing.isEmpty else { return session }
        let expected = Set(session.segments.map(\.file))
        let files = try FileManager.default.contentsOfDirectory(at:capture,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles])
        var byDigest = [String:[String]]()
        for file in files where file.pathExtension.lowercased() == "mkv" && !expected.contains(file.lastPathComponent) &&
            !file.lastPathComponent.hasSuffix(".incoming.mkv") && regular(file) {
            try check()
            if let digest = try? LocalStore.hash(file,check:check) { byDigest[digest,default:[]].append(file.lastPathComponent) }
        }
        try check()
        for i in missing {
            if let hash = session.segments[i].masterSHA256, let names = byDigest[hash], names.count == 1 {
                session.segments[i].locatedMaster = names[0]
                byDigest.removeValue(forKey:hash)
            }
        }
        return session
    }
}

extension ArchiveSession {
    // Until the project is durable, keep the last in-progress manifest
    // recoverable. A finished recording must have both files.
    @discardableResult
    func finishRecording(in folder: URL, chapters: [TapeChapter] = []) throws -> TapeEdits {
        let saved = projectLayout == 1 && finished
            ? try RecordingProject.create(for:self,in:folder,chapters:chapters) : TapeEdits()
        try save(folder)
        try saveReport(folder)
        return saved
    }
}

struct RecordingProject: Codable, Equatable, Sendable {
    var version = 1
    var revision = UUID()
    let recordingID: UUID
    let tapeID: UUID
    let mediaKey: String
    let title: String
    let created: Date
    let originMS: Int
    let durationMS: Int
    var capture = "Capture"
    var notes = ""
    var trim = ClipRange()
    var moments = [SavedMoment]()
    var edits = TapeEdits()
    var viewingCopy: String?
    var lastExport: Export?

    struct Export: Codable, Equatable, Sendable {
        var file = RecordingFolder.movieName
        let chapters: [MKVMarker]
    }

    init(_ session: ArchiveSession) throws {
        guard session.finished, let first = session.segments.first else {
            throw ArchiveError("Recover or finish the recording before creating a project.")
        }
        recordingID = session.id
        tapeID = session.tapeID
        mediaKey = session.mediaKey
        title = session.title
        created = session.created
        originMS = first.startMS
        durationMS = session.lengthMS
    }

    var snapshot: [MKVMarker]? {
        try? MKVMarker.snapshot(edits.chapters,origin:originMS,end:durationMS)
    }

    func matches(_ session: ArchiveSession) -> Bool {
        session.finished && session.id == recordingID && session.tapeID == tapeID &&
        session.mediaKey == mediaKey && session.lengthMS == durationMS && session.segments.first?.startMS == originMS
    }

    private func validate() throws {
        let invalid = ArchiveError("This project contains invalid recording data. The file is unchanged.")
        guard version == 1, capture == "Capture", ArchiveSession.times.contains(durationMS),
              (0..<durationMS).contains(originMS), notes.count <= 32_000, mediaKey.utf8.count == 64,
              mediaKey.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              Set(moments.map(\.id)).count == moments.count,
              moments.allSatisfy({ (0..<durationMS).contains($0.atMS) && $0.name.count <= 160 }) else { throw invalid }
        if let viewingCopy {
            let components = viewingCopy.split(separator:"/",omittingEmptySubsequences:false)
            guard components.count == 2, components[0] == "Exports", components[1].hasSuffix(".mp4"),
                  !components[1].hasPrefix("."), !viewingCopy.contains("\0") else { throw invalid }
        }
        if let lastExport {
            guard lastExport.file == RecordingFolder.movieName,
                  lastExport.chapters.first.map({ $0.startMS == 0 }) ?? true else { throw invalid }
            var last = -1
            for chapter in lastExport.chapters {
                guard chapter.startMS > last, chapter.startMS < durationMS-originMS,
                      try ApprovedChapter.normalizedTitle(chapter.title) == chapter.title else { throw invalid }
                last = chapter.startMS
            }
        }
        _ = try trim.checked(durationMS)
        try edits.checked(duration:durationMS,marks:moments.map(\.atMS))
    }

    static func load(_ file: URL) throws -> Self {
        struct Header: Decodable { let version: Int }
        let raw = try LocalStore.readIndex(file)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let invalid = ArchiveError("Tape Shelf can’t read this project. Check the original .tapeshelf file. It hasn’t changed.")
        guard let header = try? decoder.decode(Header.self,from:raw) else { throw invalid }
        guard header.version == 1 else {
            throw ArchiveError("This project uses version \(header.version). Open it with a compatible version of Tape Shelf. The file is unchanged.")
        }
        guard let item = try? decoder.decode(Self.self,from:raw) else { throw invalid }
        try item.validate()
        return item
    }

    func bytes() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        guard data.count <= 32*1024*1024 else { throw ArchiveError("The changes exceed the project size limit.") }
        return data
    }

    @discardableResult
    static func create(for session: ArchiveSession, in capture: URL, chapters: [TapeChapter] = []) throws -> TapeEdits {
        let root = capture.deletingLastPathComponent()
        let file = root.appendingPathComponent(RecordingFolder.projectName)
        var project = try Self(session)
        // Optional chapter analysis must never prevent saving the recording.
        var detected = TapeEdits()
        detected.addScenes(TapeScenes.recordingStarts(chapters),origin:project.originMS)
        if (try? detected.checked(duration:project.durationMS)) != nil { project.edits = detected }
        if LocalStore.supportsExclusiveRename(in:root) {
            let temp = root.appendingPathComponent(".\(UUID().uuidString).project")
            defer { try? FileManager.default.removeItem(at:temp) }
            try LocalStore.stage(try project.bytes(),at:temp)
            try LocalStore.publish(temp,to:file)
        } else {
            try LocalStore.stage(try project.bytes(),at:file)
            try LocalStore.syncFolder(root)
        }
        return project.edits
    }

    func save(to file: URL, replacing original: Self) throws -> Self {
        let root = file.deletingLastPathComponent()
        let lock = try DiskLease(root,inspecting:true)
        defer { withExtendedLifetime(lock) {} }
        guard file.pathExtension.lowercased() == "tapeshelf", try Self.load(file) == original,
              original.revision == revision, original.recordingID == recordingID, original.mediaKey == mediaKey else {
            throw ArchiveError("Someone changed this project. Reopen it before saving your changes.")
        }
        var next = self
        next.revision = UUID()
        try LocalStore.save(next.bytes(),to:file)
        return next
    }
}
