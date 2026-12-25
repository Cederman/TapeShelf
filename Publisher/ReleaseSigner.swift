// SPDX-License-Identifier: GPL-2.0-or-later
// Built separately from the app. No private-key access in the client.
import Foundation
import CryptoKit
import Darwin

@main enum ReleaseSigner {
    typealias Key = Curve25519.Signing.PrivateKey
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Tape Shelf Publisher", isDirectory:true)
    static let privateKey = directory.appendingPathComponent("release-ed25519.key")
    static func checkPermissions(_ url: URL, directory: Bool) throws {
        var info = stat()
        guard lstat(url.path,&info) == 0, info.st_uid == geteuid(),
              (info.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG),
              info.st_mode & 0o077 == 0, directory || (info.st_nlink == 1 && info.st_size == 32)
        else { throw UpdateIssue("Publisher key missing or permissions unsafe. Restore the original key on the release Mac.") }
    }
    static func key(create: Bool = false) throws -> Key {
        if create {
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,
                                                    attributes:[.posixPermissions:0o700])
        }
        try checkPermissions(directory,directory:true)
        if create {
            let fd = open(privateKey.path,O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW,0o600)
            guard fd >= 0 else { throw UpdateIssue("Key already exists or could not be created. It was not replaced.") }
            let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
            try handle.write(contentsOf:Key().rawRepresentation)
            try handle.synchronize()
            try handle.close()
        }
        try checkPermissions(privateKey,directory:false)
        return try Key(rawRepresentation:Data(contentsOf:privateKey))
    }

    static func run(_ args: [String]) throws {
        if args == ["init"] || args == ["public"] {
            print(try key(create:args[0] == "init").publicKey.rawRepresentation.base64EncodedString())
            return
        }
        guard args.count == 5, args[0] == "sign" else {
            throw UpdateIssue("Use init, public, or sign <plist> <zip> <commit> <output>.")
        }
        let signing = try key()
        let plist = try Data(contentsOf:URL(fileURLWithPath:args[1]))
        let archive = URL(fileURLWithPath:args[2])
        guard let info = try PropertyListSerialization.propertyList(from:plist,format:nil) as? [String:Any],
              let version = info["CFBundleShortVersionString"] as? String,
              let number = info["CFBundleVersion"] as? String,let build = Int(number),
              let identifier = info["CFBundleIdentifier"] as? String,
              let minimum = info["LSMinimumSystemVersion"] as? String,
              info[SignedRelease.keyName] as? String == signing.publicKey.rawRepresentation.base64EncodedString(),
              archive.lastPathComponent == SignedRelease.archive,
              let bytes = try archive.resourceValues(forKeys:[.fileSizeKey]).fileSize else {
            throw UpdateIssue("The publisher key, app identity or archive name doesn’t match.")
        }
        let item = SignedRelease(format:1,repository:SignedRelease.repository,bundle:identifier,
            version:version,build:build,minimum:minimum,bytes:bytes,
            sha256:try SignedRelease.digest(archive,bytes:bytes),commit:args[3])
        let data = try item.signed(by:signing)
        try SignedRelease.verify(data,key:signing.publicKey.rawRepresentation).checkArchive(archive)
        try data.write(to:URL(fileURLWithPath:args[4]),options:.withoutOverwriting)
        print("Signed and verified \(item.tag) build \(build) · \(item.sha256)")
    }
    static func main() {
        do { try run(Array(CommandLine.arguments.dropFirst())) }
        catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
    }
}
