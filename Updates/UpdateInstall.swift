// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import Darwin

/// A download is completely disposable. Only the installed app supplies the
/// trusted key. No script, path, host or command is taken from a release.
struct UpdateInstall {
    static let executable = "Contents/MacOS/evc-preview"
    static let problem = "TapeShelf.lastUpdateProblem"
    let app: URL
    let key: Data
    let installed: Int
    let version: String
    private let source: Source?

    private struct Source: Decodable {
        let release: Bool
        let commit: String?
        let modified: Bool?
        let ancestors: [String]?
    }

    var isLocal: Bool { source?.release == false }

    init(app: URL) throws {
        self.app = app.standardizedFileURL
        let info = try Self.info(app)
        guard let value = info[SignedRelease.keyName] as? String,
              let key = Data(base64Encoded:value), key.count == 32,
              let number = info["CFBundleVersion"] as? String, let build = Int(number), build > 0,
              let version = info["CFBundleShortVersionString"] as? String else { throw SignedRelease.invalid }
        self.key = key
        self.installed = build
        self.version = version
        if let stamp = info["TapeShelfSource"] {
            let data = try PropertyListSerialization.data(fromPropertyList:stamp,format:.binary,options:0)
            source = try PropertyListDecoder().decode(Source.self,from:data)
        } else {
            source = nil // Older installations have only a version and build number.
        }
    }

    private static func info(_ app: URL) throws -> [String:Any] {
        let data = try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        guard let fields = try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              fields["CFBundleIdentifier"] as? String == SignedRelease.identifier,
              fields["CFBundleName"] as? String == "Tape Shelf",
              fields["CFBundleExecutable"] as? String == "evc-preview" else { throw SignedRelease.invalid }
        return fields
    }

    var helper: URL { app.appendingPathComponent("Contents/Helpers/gh") }
    static let fm = FileManager.default
    static let locationIssue = UpdateIssue("Drag Tape Shelf into Applications, eject the installer and open the copy you just installed. If you can’t write to Applications, use the Applications folder in your home folder.")
    func checkLocation() throws {
        let home = Self.fm.homeDirectoryForCurrentUser
        let owner = app.deletingLastPathComponent()
        guard app.lastPathComponent == "Tape Shelf.app",
              [home.appendingPathComponent("Applications"),URL(fileURLWithPath:"/Applications")].contains(where:{
                  $0.standardizedFileURL.path == owner.path
              }),
              app.resolvingSymlinksInPath().path == app.path,
              Self.fm.isWritableFile(atPath:owner.path), Self.fm.isWritableFile(atPath:app.path)
        else { throw Self.locationIssue }
    }

    // Shared for the entire lifetime of a normal app. Exclusive only while
    // swapping. A second launch wins over a delayed install, never vice versa.
    enum LockState: Error { case installing }
    static func acquire(exclusive: Bool) throws -> Int32 {
        let base = try fm.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            .appendingPathComponent(SignedRelease.identifier,isDirectory:true)
        try fm.createDirectory(at:base,withIntermediateDirectories:true)
        let fd = open(base.appendingPathComponent("update.lock").path,O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd >= 0 else { throw UpdateIssue("Can’t open Tape Shelf’s update lock.") }
        guard flock(fd,(exclusive ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(fd)
            if busy && !exclusive { throw LockState.installing }
            throw UpdateIssue("Tape Shelf is still open or finishing an update. Try again in a moment.")
        }
        return fd
    }

    struct Pending: Sendable {
        let id: UUID
        let release: SignedRelease
        var root: URL { UpdateInstall.folder(id) }
        func discard() { try? FileManager.default.removeItem(at:root) }
    }
    static func folder(_ id: UUID) -> URL {
        fm.temporaryDirectory.appendingPathComponent("TapeShelf-update-" + id.uuidString,isDirectory:true)
    }

    struct Offer {
        let item: SignedRelease
        let metadata: Data
        let asset: GitHubRelease.Asset
    }
    struct Difference: Equatable {
        enum Reason { case higherBuild, changes, different, unknown }
        let reason: Reason
        let version: String
        let build: Int
        var ahead: Bool { reason == .higherBuild || reason == .changes }
    }
    enum Selection {
        case available(Offer), current, local(Difference)
    }

    static let checkInterval: TimeInterval = 12 * 60 * 60

    // A cached result belongs to the last check, which might have run in
    // an older app. Never put its "ahead" badge on a newly installed release.
    func cachedRelease(_ data: Data?, checked: Date?, now: Date = Date()) -> SignedRelease? {
        guard isLocal, let data, let checked,
              (0..<Self.checkInterval).contains(now.timeIntervalSince(checked)) else { return nil }
        return try? SignedRelease.verify(data,key:key)
    }

    // Build numbers decide eligibility. Commit history only explains a local
    // build, including previews that still use the released build number.
    func difference(from item: SignedRelease) -> Difference? {
        func result(_ reason: Difference.Reason) -> Difference {
            Difference(reason:reason,version:item.version,build:item.build)
        }
        if installed > item.build { return result(.higherBuild) }
        guard installed == item.build else { return nil }
        guard let source, let commit = source.commit else { return result(.unknown) }
        if commit == item.commit {
            if source.modified == true { return result(.changes) }
            return version == item.version ? nil : result(.different)
        }
        if source.ancestors?.contains(item.commit) == true { return result(.changes) }
        return result(.different)
    }

    func select(_ release: GitHubRelease, metadata: Data, os: OperatingSystemVersion) throws -> Selection {
        let (item,asset) = try release.verified(metadata,key:key)
        if item.build > installed {
            guard item.supports(os) else {
                throw UpdateIssue("Tape Shelf \(item.version) needs macOS \(item.minimum) or later. You can keep using this version.")
            }
            return .available(Offer(item:item,metadata:metadata,asset:asset))
        }
        if let difference = difference(from:item) { return .local(difference) }
        return .current
    }

    func check(_ client: PrivateGitHub) throws -> (Selection,Data) {
        let release = try client.latest(), metadata = try client.metadata(release)
        return (try select(release,metadata:metadata,os:ProcessInfo.processInfo.operatingSystemVersion),metadata)
    }

    func download(_ offer: Offer, _ client: PrivateGitHub, progress: (Double) -> Void) throws -> Pending {
        let item = offer.item, asset = offer.asset, meta = offer.metadata
        guard item.build > installed else { throw SignedRelease.invalid }
        try checkLocation()
        let update = Pending(id:UUID(),release:item)
        let available = try app.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        guard available >= 3_000_000_000 else { throw UpdateIssue("Free at least 3 GB on the app’s drive before updating.") }
        try Self.fm.createDirectory(at:update.root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            try meta.write(to:update.root.appendingPathComponent(SignedRelease.metadata),options:.withoutOverwriting)
            let zip = update.root.appendingPathComponent(SignedRelease.archive)
            progress(0)
            try client.download(asset,to:zip,notify:progress)
            try item.checkArchive(zip)
            return update
        } catch { update.discard(); throw error }
    }

    // This runs only after a normal AppKit Quit passed the capture guards,
    // the shelf committed, and the USB owner drained. The old process exits
    // before extraction. No signals or forced termination are used.
    func handOff(_ ready: Pending, reopen: Bool) throws {
        try checkLocation()
        let process = Process()
        process.executableURL = app.appendingPathComponent(Self.executable)
        process.arguments = ["--finish-update",String(getpid()),ready.id.uuidString,reopen ? "reopen" : "quit"]
        process.currentDirectoryURL = Self.fm.homeDirectoryForCurrentUser
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
    }

    private static func run(_ exe: String,_ args: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:exe)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateIssue("The new copy didn’t pass its file checks. Tape Shelf kept the previous version.")
        }
    }

    private func verify(_ candidate: URL, _ item: SignedRelease) throws {
        let next = try Self.info(candidate)
        if let stamp = next["TapeShelfSource"] {
            guard let source = stamp as? [String:Any], source["release"] as? Bool == true,
                  source["commit"] as? String == item.commit else { throw SignedRelease.invalid }
        }
        guard next["CFBundleVersion"] as? String == String(item.build),
              next["CFBundleShortVersionString"] as? String == item.version,
              next["LSMinimumSystemVersion"] as? String == item.minimum,
              next[SignedRelease.keyName] as? String == key.base64EncodedString()
        else { throw SignedRelease.invalid }
        try Self.run("/usr/bin/codesign",["--verify","--strict","--deep",candidate.path])
        try Self.run(candidate.appendingPathComponent(Self.executable).path,["--verify-bundle"])
    }

    private func exchange(_ candidate: URL) throws {
        guard renamex_np(app.path,candidate.path,UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateIssue("macOS couldn’t replace Tape Shelf. Check that you can write to the Applications folder.")
        }
    }

    /// The caller holds the installation lock. Re-verify the signed manifest
    /// and ZIP after the app has closed. Never execute an unverified download.
    func install(_ id: UUID, afterSwap: () throws -> Void = {}) throws -> Int {
        let root = Self.folder(id)
        var details = stat()
        guard lstat(root.path,&details) == 0, (details.st_mode & S_IFMT) == S_IFDIR,
              details.st_uid == geteuid(), details.st_mode & 0o077 == 0 else { throw SignedRelease.invalid }
        let manifest = root.appendingPathComponent(SignedRelease.metadata)
        let zip = root.appendingPathComponent(SignedRelease.archive)
        guard (try manifest.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) <= SignedRelease.maxEnvelope
        else { throw SignedRelease.invalid }
        let item = try SignedRelease.verify(Data(contentsOf:manifest),key:key)
        let current = try UpdateInstall(app:app)
        guard item.build > installed, current.installed == installed, current.key == key,
              item.supports(ProcessInfo.processInfo.operatingSystemVersion) else { throw SignedRelease.invalid }

        // Copy to a unique private directory on the destination volume. Only
        // ever extract the checked copy. The app path stays in place on error.
        let work = try Self.fm.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:app,create:true)
        var clean = true
        defer { if clean { try? Self.fm.removeItem(at:work) } }
        let local = work.appendingPathComponent("download.zip")
        let archive = try zip.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
        guard archive.isRegularFile == true, archive.isSymbolicLink != true,
              try zip.resourceValues(forKeys:[.fileSizeKey]).fileSize == item.bytes else { throw SignedRelease.invalid }
        try Self.fm.copyItem(at:zip,to:local)
        try item.checkArchive(local)
        let candidate = work.appendingPathComponent("Tape Shelf.app",isDirectory:true)
        try Self.run("/usr/bin/ditto",["-x","-k",local.path,work.path])
        try verify(candidate,item)
        try exchange(candidate)
        clean = false
        do {
            try afterSwap()
            try verify(app,item)
        } catch {
            // If rollback itself fails keep both copies. Do not remove the
            // previous bundle from the temporary directory in that case.
            do { try exchange(candidate) } catch {
                throw UpdateIssue("The update couldn’t be rolled back. The previous app is at \(candidate.path).")
            }
            clean = true
            throw error
        }
        // Retire only the previous verified bundle, never user recordings.
        #if UPDATE_TESTS
        clean = true // The previous bundle is a test fixture. Never put it in the user's Trash.
        #else
        do { try Self.fm.trashItem(at:candidate,resultingItemURL:nil); clean = true }
        catch { /* Leave the old app in the replacement directory. */ }
        #endif
        return item.build
    }

    static func finish(_ args: [String]) -> Int32 {
        guard args.count == 4, let parent = pid_t(args[1]), parent > 1, parent != getpid(),
              let id = UUID(uuidString:args[2]), ["reopen","quit"].contains(args[3]),
              let updater = try? Self(app:Bundle.main.bundleURL),
              (try? updater.checkLocation()) != nil else { return 1 }
        let defaults = UserDefaults.standard
        var success = false
        do {
            let limit = ProcessInfo.processInfo.systemUptime + 45
            while kill(parent,0) == 0 {
                guard ProcessInfo.processInfo.systemUptime < limit else { throw UpdateIssue("Tape Shelf was still closing. Try the update again.") }
                Thread.sleep(forTimeInterval:0.1)
            }
            guard errno == ESRCH else { throw SignedRelease.invalid }
            let fd = try acquire(exclusive:true)
            defer { close(fd) }
            _ = try updater.install(id)
            success = true
            defaults.removeObject(forKey:problem)
        } catch {
            defaults.set((error as? UpdateIssue)?.reason ?? "Tape Shelf couldn’t finish the update. Try again in Check for Updates.",forKey:problem)
        }
        // Never delete arbitrary input paths supplied on the command line.
        if success { try? fm.removeItem(at:folder(id)) }
        if args[3] == "reopen" {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = true
            let result: Int32 = success ? 0 : 1
            NSWorkspace.shared.openApplication(at:updater.app,configuration:configuration) { _,_ in exit(result) }
            RunLoop.main.run(until:Date(timeIntervalSinceNow:20))
        }
        return success ? 0 : 1
    }
}
