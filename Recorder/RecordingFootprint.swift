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
    private struct Part {
        let start: Int
        let end: Int
        let size: Int64
        let raw: Int64
    }
    private var parts = [Part]()
    private var length = 0
    private var consolidated = false
    private(set) var hasFiles = false
    private(set) var complete = true
    private(set) var typicalPALBytesPerMinute: Int64?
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
        result.length = session.lengthMS
        result.record(index)
        @discardableResult func include(_ name: String,required: Bool = false) -> Int64 {
            if let info = file(name,in:fd) { result.record(info); return info.st_size }
            if required { result.complete = false }
            return 0
        }
        include("Capture report.md")
        include(CaptureLogInfo.filename,required:session.captureLog != nil)
        // Reuse the file lengths from the catalog scan. A median keeps a
        // short blank tail from dragging the next estimate down.
        let sample = result.complete && StorageEstimate.canSample(session)
        var rates = [Int64]()
        if let movie = session.master {
            result.consolidated = true
            if include(RecordingMaster.filename,required:true) != movie.bytes { result.complete = false }
        }
        for part in session.segments {
            let files = SegmentPaths(folder,part)
            let master: Int64
            if let slice = part.slice {
                if include(files.packetMap.lastPathComponent,required:true) == 0 { result.complete = false }
                // Logical original sizes feed the trim estimate only. The
                // physical MKV was already counted once above.
                master = slice.bytes
            } else { master = include(files.master.lastPathComponent,required:part.verified) }
            let journal = include(files.journal.lastPathComponent,required:part.verified)
            let index = include(files.index.lastPathComponent)
            if part.slice != nil && (index == 0 || journal == 0) { result.complete = false }
            include(files.staging.lastPathComponent)
            let ms = part.duration
            let bytes = add(master,add(journal,index))
            if result.complete, part.verified, master > 0, journal > 0, index > 0, let raw = Int64(exactly:part.bytes) {
                result.parts.append(Part(start:part.startMS,end:part.endMS,size:bytes,raw:raw))
            }
            guard sample, result.complete, ms >= 10_000,
                  master > Int64(part.soundFrames*session.media.audioStride), journal > 0 else { continue }
            guard StorageRate.usable(bytes:bytes,ms:ms,pictures:part.videoFrames,samples:part.soundFrames),
                  bytes <= StorageBudget.planningRate * Int64(ms) / 1000 else { continue }
            rates.append(bytes * 60_000 / Int64(ms))
        }
        if result.complete, rates.count >= 4 {
            rates.sort()
            let middle = rates.count/2
            result.typicalPALBytesPerMinute = (rates[(rates.count-1)/2] + rates[middle])/2
        }
        if let id = session.activePart {
            let files = SegmentPaths(folder,SegmentInfo(id:id,startMS:0,endMS:0))
            include(files.master.lastPathComponent)
            include(files.journal.lastPathComponent)
            include(files.index.lastPathComponent)
            include(files.staging.lastPathComponent)
        }
        if result.parts.count != session.segments.count { result.parts = [] }
        return result
    }

    struct TrimEstimate {
        let saving: Int64
        let workspace: Int64
        let whole: Int
        let mixed: Int
    }

    // Archive already measured these files. Only prorate parts that cross
    // a cut, since a blank stretch can take much less space than a scene.
    func trimEstimate(for map: ReviewMap, copying: Bool = false) -> TrimEstimate? {
        guard complete, !parts.isEmpty, linkedBytes.isEmpty, map.sourceLength == length,
              !map.joins.isEmpty, ordinaryBytes < Int64.max else { return nil }
        var saving: Int64 = 0, staging: Int64 = 0, longest: Int64 = 0, mixed = 0, whole = 0
        for part in parts {
            let duration = part.end-part.start
            guard duration > 0 else { return nil }
            let kept = map.keptBefore(part.end)-map.keptBefore(part.start)
            if kept == 0 {
                whole += 1
                saving += part.size
            } else if kept < duration {
                mixed += 1
                let estimate = Int64(Double(part.size)*Double(kept)/Double(duration))
                saving += part.size-estimate
                staging = Self.add(staging,estimate)
                longest = max(longest,part.raw)
            } else if consolidated || copying {
                staging = Self.add(staging,part.size)
            }
        }
        // The lossless writer reserves the raw input size again while it
        // encodes. Only one boundary is spooled at a time.
        let overhead = Int64(parts.count)*144_000+64_000_000
        let room = Self.add(Self.add(staging,overhead),Self.add(longest,longest))
        return TrimEstimate(saving:saving,workspace:room,whole:whole,mixed:mixed)
    }

    static func viewingCopyBytes(_ movie: URL) -> Int64? {
        guard let fd = directory(movie.deletingLastPathComponent()) else { return nil }
        defer { close(fd) }
        return file(movie.lastPathComponent,in:fd)?.st_size
    }
}
