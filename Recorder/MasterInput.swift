// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

// A cached check belongs to one open recording. Replacement, writes and
// metadata changes all invalidate it, even when the file size stays the same.
struct MediaStamp: Equatable {
    private let info: stat
    var bytes: Int64 { info.st_size }
    var exclusive: Bool { info.st_nlink == 1 }

    init(_ url: URL, handle: FileHandle? = nil) throws {
        var value = stat()
        let status = handle.map { fstat($0.fileDescriptor,&value) } ?? lstat(url.path,&value)
        guard status == 0, value.st_mode & S_IFMT == S_IFREG, value.st_size > 0 else {
            throw ArchiveError("Check the original file \(url.lastPathComponent).")
        }
        info = value
    }

    static func == (left: Self, right: Self) -> Bool {
        let a = left.info, b = right.info
        return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
            a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
            a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
}

// Decode through the verified descriptor. The helper receives no path from
// the project. Separate audio and video readers need independent file offsets.
struct MasterInput {
    let source: FileHandle
    let stamp: MediaStamp
    private let path: URL
    private let map: (URL,MediaStamp)?
    private let other: FileHandle?
    private let changed: ArchiveError

    init(_ path: URL, part: SegmentInfo, verified: MediaStamp? = nil, check: () throws -> Void) throws {
        self.path = path
        changed = ArchiveError(part.stem + " has changed. Check the original recording.")
        let fd = open(path.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw changed }
        let input = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        stamp = try MediaStamp(path,handle:input)
        if let slice = part.slice {
            let paths = SegmentPaths(path.deletingLastPathComponent(),part)
            map = (paths.packetMap,try MediaStamp(paths.packetMap))
            let scratch = try Self.scratch(slice.bytes)
            try MasterMap.extract(paths,part:part,movie:input,to:scratch.writer,check:check)
            try scratch.writer.close()
            source = scratch.video
            other = scratch.audio
        } else {
            map = nil
            other = nil
            source = input
            if stamp != verified {
                guard try LocalStore.hash(source,check:check) == part.masterSHA256 else { throw changed }
                try source.seek(toOffset:0)
            }
        }
        try check()
        try confirm()
    }

    // The movie is never handed to a decoder expecting a numbered part.
    // Open two independent read positions before unlinking the empty file.
    // An interrupted process cannot strand playable scratch in the temp folder.
    private static func scratch(_ bytes: Int64) throws -> (writer:FileHandle,video:FileHandle,audio:FileHandle) {
        let folder = FileManager.default.temporaryDirectory
        guard (1...MasterSlice.maximumBytes).contains(bytes), try LocalStore.free(folder) > bytes+8_000_000 else {
            throw ArchiveError("Free some temporary space on this Mac to read the recording.")
        }
        let url = folder.appendingPathComponent(UUID().uuidString)
        let writer = try LocalStore.writer(url)
        let error = ArchiveError("Couldn’t open temporary space for the recording.")
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        func reader() throws -> FileHandle {
            let fd = open(url.path,flags)
            guard fd >= 0 else { throw error }
            return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        }
        let video = try? reader(), audio = try? reader()
        var written = stat(), found = stat()
        guard fstat(writer.fileDescriptor,&written) == 0, lstat(url.path,&found) == 0,
              written.st_ino == found.st_ino, written.st_dev == found.st_dev,
              unlink(url.path) == 0, let video, let audio else { throw error }
        for handle in [video,audio] {
            guard fstat(handle.fileDescriptor,&found) == 0, found.st_nlink == 0,
                  written.st_ino == found.st_ino, written.st_dev == found.st_dev else { throw error }
        }
        return (writer,video,audio)
    }

    static func verify(_ paths: SegmentPaths, part: SegmentInfo, check: () throws -> Void) throws {
        let file = try MasterMap.open(paths.master)
        let stamp = try MediaStamp(paths.master,handle:file)
        if part.slice != nil {
            let index = try MediaStamp(paths.packetMap)
            try MasterMap.extract(paths,part:part,movie:file,check:check)
            guard try MediaStamp(paths.packetMap) == index else { throw ArchiveError("The original files changed during verification.") }
        } else if try LocalStore.hash(file,check:check) != part.masterSHA256 {
            throw ArchiveError(part.stem + " changed. Export stopped. Check the original files.")
        }
        guard try MediaStamp(paths.master) == stamp else { throw ArchiveError("The original files changed during verification.") }
    }

    func confirm() throws {
        guard try MediaStamp(path) == stamp else { throw changed }
        if let (url,prior) = map, try MediaStamp(url) != prior { throw changed }
    }

    // The playback queue is serial. Once both decoders have stopped it
    // can reuse this verified part for nearby seeks or the next TV chunk.
    func rewindSlice() throws {
        guard let other else { throw changed }
        try confirm()
        try source.seek(toOffset:0)
        try other.seek(toOffset:0)
    }

    func secondTrack() throws -> FileHandle {
        if let other {
            try confirm()
            return other
        }
        let fd = open(path.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw changed }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        guard try MediaStamp(path,handle:handle) == stamp else { throw changed }
        return handle
    }
}

// One bounded pipe per track. A reader can stop at any point in a part.
// Read into the destination buffer so a PAL field needs no growing Data copy.
final class MasterDecoder {
    private let child = Process()
    private let output: FileHandle
    private let failure: ArchiveError

    init(_ binary: URL, arguments: [String], source: FileHandle, part: SegmentInfo, background: Bool = false) throws {
        let pipe = Pipe()
        output = pipe.fileHandleForReading
        failure = ArchiveError("Couldn’t decode \(part.stem). Check the original recording.")
        if background { child.qualityOfService = .utility }
        child.executableURL = binary
        child.arguments = arguments
        child.standardInput = source
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        try child.run()
    }

    deinit {
        try? output.close()
        if child.isRunning {
            child.terminate()
            let deadline = ProcessInfo.processInfo.systemUptime + 0.4
            while child.isRunning && ProcessInfo.processInfo.systemUptime < deadline { usleep(1_000) }
            if child.isRunning {
                kill(child.processIdentifier,SIGKILL)
                child.waitUntilExit()
            }
        }
    }

    func read(_ count: Int, check: () throws -> Void) throws -> Data {
        var data = Data(count:count)
        try data.withUnsafeMutableBytes { region in
            var filled = 0
            while filled < region.count {
                let read = try receive(UnsafeMutableRawBufferPointer(rebasing:region[filled...]),check:check)
                guard read > 0 else { throw failure }
                filled += read
            }
        }
        return data
    }

    func finish(check: () throws -> Void) throws {
        var byte: UInt8 = 0
        let extra = try withUnsafeMutableBytes(of:&byte) { try receive($0,check:check) }
        guard extra == 0 else { throw failure }
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while child.isRunning {
            try check()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw failure }
            usleep(1_000)
        }
        guard child.terminationStatus == 0 else { throw failure }
    }

    private func receive(_ buffer: UnsafeMutableRawBufferPointer, check: () throws -> Void) throws -> Int {
        var poller = pollfd(fd:output.fileDescriptor,events:Int16(POLLIN),revents:0)
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        while true {
            try check()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw failure }
            let ready = poll(&poller,1,25)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw failure }
            let n = Darwin.read(poller.fd,buffer.baseAddress,buffer.count)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n >= 0 else { throw failure }
            return n
        }
    }
}
