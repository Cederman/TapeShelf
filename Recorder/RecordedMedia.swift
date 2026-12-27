// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

extension RecordedMedia {
    var media: RecordingFormat { sealed.first?.media ?? current?.media ?? .elgatoPAL }
}

// Only the main thread and optional readers share this lock. The recorder
// hands off a value and continues writing, even if a reader stops completely.
final class ReplaySource: @unchecked Sendable {
    let folder: URL
    let id: UUID
    let priority: RecordingPriority
    private let lock = NSLock()
    private var latest: RecordedMedia

    init(_ initial: RecordedMedia) {
        latest = initial
        id = initial.id
        folder = initial.folder
        priority = initial.priority
    }

    var snapshot: RecordedMedia { lock.withLock { latest } }
    func update(_ media: RecordedMedia) {
        guard media.id == id, media.folder == folder else { return }
        lock.withLock { latest = media }
    }

    func check() throws {
        if !priority.available { throw ArchiveError("Replay paused to give recording priority.") }
    }

    // The writer can retire its spool a few milliseconds before the new
    // progress value arrives. Wait off the main thread for that handoff.
    func open(_ item: SegmentInfo, check: () throws -> Void) throws -> (SegmentInfo,SpoolReader?) {
        guard !item.verified else { return (item,nil) }
        let until = ProcessInfo.processInfo.systemUptime + 1
        repeat {
            try check()
            try self.check()
            let media = snapshot
            if item.id <= media.sealed.count, media.sealed[item.id-1].verified {
                return (media.sealed[item.id-1],nil)
            }
            if let raw = try SpoolReader(folder:folder,part:item) { return (item,raw) }
            usleep(10_000)
        } while ProcessInfo.processInfo.systemUptime < until
        throw ArchiveError("This section is still being checked. Try replay again.")
    }
}

// Read only bytes covered by the writer's packet count, length and running
// journal digest. Never open a spool named by an imported recording.
final class SpoolReader: @unchecked Sendable {
    private let source: FileHandle
    private let part: SegmentInfo
    private let files: SegmentPaths
    private let bytes: Int
    private static let changed = ArchiveError("This part of the recording is unavailable for replay.")

    init?(folder: URL, part: SegmentInfo) throws {
        guard let spool = part.spool, !part.verified, part.id > 0,
              (1...8*1024*1024).contains(spool.journalBytes) else { throw Self.changed }
        self.part = part
        files = SegmentPaths(folder,part)
        bytes = spool.journalBytes
        let fd = open(files.staging.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Self.changed }
        source = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_dev == spool.device, info.st_ino == spool.inode,
              info.st_size >= part.bytes else { throw Self.changed }
    }

    func packets() throws -> [PacketInfo] {
        let fd = open(files.journal.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Self.changed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= bytes else { throw Self.changed }
        return try PacketInfo.checkedRows(Self.read(fd,offset:0,size:bytes),part:part)
    }

    func read(_ row: PacketInfo) throws -> Data {
        guard row.end <= part.bytes else { throw Self.changed }
        return try Self.read(source.fileDescriptor,offset:row.offset,size:row.length)
    }

    private static func read(_ fd: Int32, offset: UInt64, size: Int) throws -> Data {
        var data = Data(count:size)
        try data.withUnsafeMutableBytes { region in
            var done = 0
            while done < size {
                let n = pread(fd,region.baseAddress!+done,size-done,off_t(offset)+off_t(done))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw changed }
                done += n
            }
        }
        return data
    }

    // The growing Matroska has no cues. Read just the requested picture
    // packets plus one neighbour on each side for the same field filter
    // used for a finished part. All sound comes straight from packet offsets.
    func video(_ tools: MediaTools, pictures: [PacketInfo], frames: Range<Int>) throws -> MasterDecoder {
        let start = max(0,frames.lowerBound-1)
        let end = min(pictures.count,frames.upperBound+1)
        let filter = "bwdif=mode=send_field:parity=\(part.media.parity):deint=all,trim=start_frame=\(2*(frames.lowerBound-start))"
        let args = MediaTools.base + ["-filter_threads","2","-threads:v","1","-f","rawvideo",
            "-pixel_format","uyvy422","-video_size","\(part.media.width)x\(part.media.height)","-framerate",part.media.fps,"-i","pipe:0",
            "-vf",filter,"-frames:v",String(frames.count*2),"-threads:v","1","-pix_fmt","uyvy422","-f","rawvideo","pipe:1"]
        let pipe = Pipe(), sink = pipe.fileHandleForWriting
        guard fcntl(sink.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else { throw Self.changed }
        let decoder = try MasterDecoder(tools.ffmpeg,arguments:args,source:pipe.fileHandleForReading,part:part,background:true)
        try pipe.fileHandleForReading.close()
        DispatchQueue.global(qos:.utility).async { [self] in
            defer { try? sink.close() }
            do {
                for row in pictures[start..<end] { try sink.write(contentsOf:read(row)) }
            } catch {
                // A cancelled reader closes the pipe. Any early EOF is also
                // checked against the exact output length by MasterDecoder.
            }
        }
        return decoder
    }
}
