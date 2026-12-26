// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

// A cached check belongs to one open recording. Replacement, writes and
// metadata changes all invalidate it, even when the file size stays the same.
struct MediaStamp: Equatable {
    private let info: stat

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
    private let changed: ArchiveError

    init(_ path: URL, part: SegmentInfo, verified: MediaStamp? = nil, check: () throws -> Void) throws {
        self.path = path
        changed = ArchiveError(part.stem + " has changed. Check the original recording.")
        let fd = open(path.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw changed }
        source = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        stamp = try MediaStamp(path,handle:source)
        if stamp != verified {
            guard try LocalStore.hash(source,check:check) == part.masterSHA256 else { throw changed }
            try source.seek(toOffset:0)
        }
        try check()
        try confirm()
    }

    func confirm() throws {
        guard try MediaStamp(path) == stamp else { throw changed }
    }

    func secondTrack() throws -> FileHandle {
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
