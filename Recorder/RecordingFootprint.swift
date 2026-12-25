// SPDX-License-Identifier: GPL-2.0-or-later
import Darwin
import Foundation

// Logical file lengths. APFS clones, sparse files and filesystem metadata can
// make the volume's free-space change differ from these lengths.
struct RecordingFootprint {
    private struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private var ordinaryBytes: Int64 = 0
    private var linkedBytes = [FileID:Int64]()
    private(set) var hasFiles = false
    private(set) var complete = true
    var bytes: Int64? {
        hasFiles ? linkedBytes.values.reduce(ordinaryBytes,Self.add) : nil
    }

    private static func add(_ a: Int64,_ b: Int64) -> Int64 {
        let (sum,overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }

    private mutating func record(_ file: stat) {
        hasFiles = true
        if file.st_nlink > 1 {
            let id = FileID(device:file.st_dev,inode:file.st_ino)
            linkedBytes[id] = max(linkedBytes[id] ?? 0,file.st_size)
        } else {
            ordinaryBytes = Self.add(ordinaryBytes,file.st_size)
        }
    }

    static func total(_ recordings: [Self?]) -> Self {
        var total = Self()
        total.complete = !recordings.isEmpty
        for recording in recordings {
            guard let recording else { total.complete = false; continue }
            total.hasFiles = total.hasFiles || recording.hasFiles
            total.complete = total.complete && recording.complete
            total.ordinaryBytes = add(total.ordinaryBytes,recording.ordinaryBytes)
            total.linkedBytes.merge(recording.linkedBytes,uniquingKeysWith:max)
        }
        return total
    }

    // Pin each directory component before inspecting names relative to it.
    // No directory listing, file read, or link traversal is needed.
    private static func directory(_ url: URL) -> Int32? {
        guard url.isFileURL, url.path.hasPrefix("/") else { return nil }
        let flags = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW
        var fd = open("/",flags)
        guard fd >= 0 else { return nil }
        for part in url.path.split(separator:"/") {
            let next = part == "." || part == ".." ? -1 : openat(fd,String(part),flags)
            close(fd)
            guard next >= 0 else { return nil }
            fd = next
        }
        return fd
    }

    private static func file(_ name: String,in fd: Int32) -> stat? {
        var info = stat()
        guard fstatat(fd,name,&info,AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return nil }
        return info
    }

    static func measure(_ session: ArchiveSession,in folder: URL) -> Self? {
        guard let fd = directory(folder) else { return nil }
        defer { close(fd) }
        guard let index = file(ArchiveSession.indexName,in:fd) else { return nil }
        var result = Self()
        result.complete = session.finished
        result.record(index)
        func include(_ name: String,required: Bool = false) {
            if let info = file(name,in:fd) { result.record(info) }
            else if required { result.complete = false }
        }
        include("Capture report.md")
        include(CaptureLogInfo.filename,required:session.captureLog != nil)
        for part in session.segments {
            let files = SegmentPaths(folder,part)
            include(files.master.lastPathComponent,required:part.verified)
            include(files.journal.lastPathComponent,required:part.verified)
            include(files.index.lastPathComponent)
            include(files.staging.lastPathComponent)
        }
        if let id = session.activePart {
            let files = SegmentPaths(folder,SegmentInfo(id:id,startMS:0,endMS:0))
            include(files.master.lastPathComponent)
            include(files.journal.lastPathComponent)
            include(files.index.lastPathComponent)
            include(files.staging.lastPathComponent)
        }
        return result
    }

    static func viewingCopyBytes(_ movie: URL) -> Int64? {
        guard let fd = directory(movie.deletingLastPathComponent()) else { return nil }
        defer { close(fd) }
        return file(movie.lastPathComponent,in:fd)?.st_size
    }
}
