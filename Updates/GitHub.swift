// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Only GitHub CLI handles authorization. No token argument, API URL supplied
// by release notes, or login using an account shared between installations.
struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let id: Int
        let name: String
        let size: Int
        let state: String
    }
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    func asset(_ name: String, maximum: Int) throws -> Asset {
        let found = assets.filter { $0.name == name }
        guard !draft, !prerelease, found.count == 1, let asset = found.first,
              asset.id > 0, asset.state == "uploaded", (1...maximum).contains(asset.size)
        else { throw SignedRelease.invalid }
        return asset
    }

    func resolve(_ metadata: Data, key: Data, installed: Int, os: OperatingSystemVersion) throws -> (SignedRelease,Asset)? {
        let manifest = try asset(SignedRelease.metadata,maximum:SignedRelease.maxEnvelope)
        guard metadata.count == manifest.size else { throw SignedRelease.invalid }
        let item = try SignedRelease.verify(metadata,key:key)
        let archive = try asset(SignedRelease.archive,maximum:SignedRelease.maxArchive)
        guard item.tag == tag_name, item.bytes == archive.size else { throw SignedRelease.invalid }
        guard item.build > installed else { return nil }
        guard item.supports(os) else { throw UpdateIssue("Tape Shelf \(item.version) needs macOS \(item.minimum) or later. You can keep using this version.") }
        return (item,archive)
    }
}

enum GitHubIssue: Error { case signIn, access, offline, timeout, cancelled, login }
final class PrivateGitHub: @unchecked Sendable {
    private let tool: URL
    private let lock = NSLock()
    private var running: Process?
    private var cancelled = false
    init(tool: URL) { self.tool = tool }
    func cancel() {
        lock.withLock {
            cancelled = true
            if let running, running.isRunning { running.terminate() }
        }
    }

    // Consume on a utility queue. The deadline bounds hung CLI/network jobs
    // and the byte limit applies before a response can fill memory or disk.
    private func run(_ arguments: [String], limit: Int, timeout: Double = 45,
                     login: Bool = false, receive: (Data,Int) throws -> Void) throws {
        let task = Process(), pipe = Pipe()
        task.executableURL = tool
        task.arguments = arguments
        task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        task.environment = [
            "PATH":"/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME":FileManager.default.homeDirectoryForCurrentUser.path,
            "GH_HOST":"github.com","GH_PROMPT_DISABLED":"1","NO_COLOR":"1",
            "GH_NO_UPDATE_NOTIFIER":"1","GH_NO_EXTENSION_UPDATE_NOTIFIER":"1",
            "GH_PAGER":"cat", "LANG":"en_US.UTF-8"
        ]
        task.standardInput = FileHandle.nullDevice
        // gh sends its device-code prompt on stderr. Never print or retain a
        // subprocess transcript, OAuth response or the active account name.
        task.standardError = login ? pipe : FileHandle.nullDevice
        task.standardOutput = pipe
        try lock.withLock {
            guard !cancelled else { throw GitHubIssue.cancelled }
            try task.run()
            running = task
        }
        let deadline = DispatchTime.now() + timeout
        let watchdog = DispatchWorkItem { [weak self,weak task] in
            guard let self, let task else { return }
            self.lock.withLock {
                if self.running === task, task.isRunning { task.terminate() }
            }
        }
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:deadline,execute:watchdog)
        defer {
            watchdog.cancel()
            lock.withLock { running = nil }
            try? pipe.fileHandleForReading.close()
            if task.isRunning { task.terminate() }
        }
        var total = 0
        while true {
            // Login waits for the person to approve a short prompt. Waiting
            // for a full buffer here would leave both parties waiting.
            let block = pipe.fileHandleForReading.availableData
            if block.isEmpty { break }
            total += block.count
            guard total <= limit else { throw SignedRelease.invalid }
            try receive(block,total)
        }
        task.waitUntilExit()
        if lock.withLock({ cancelled }) { throw GitHubIssue.cancelled }
        if .now() >= deadline { throw GitHubIssue.timeout }
        guard task.terminationStatus == 0 else { throw login ? GitHubIssue.login : GitHubIssue.offline }
    }

    static func browserCode(_ output: String) -> String? {
        guard let match = output.firstMatch(of: /one-time code: ([A-Z0-9]{4}-[A-Z0-9]{4})(?:\s|$)/) else { return nil }
        return String(match.1)
    }
    func signIn(show: (String) -> Void) throws {
        var prefix = Data(), displayed = false
        try run(["auth","login","--hostname","github.com","--web","--skip-ssh-key","--git-protocol","https","--clipboard=false"],
                limit:16384,timeout:930,login:true) { block,_ in
            guard !displayed else { return }
            prefix.append(block)
            if let code = Self.browserCode(String(decoding:prefix,as:UTF8.self)) {
                displayed = true
                prefix.removeAll()
                show(code)
            }
        }
    }

    private static let repo = "repos/" + SignedRelease.repository
    private func api(_ path: String, binary: Bool = false) -> [String] {
        ["api","--hostname","github.com","--method","GET",Self.repo + path,
         "-H",binary ? "Accept: application/octet-stream" : "Accept: application/vnd.github+json"]
    }
    private func read(_ path: String, binary: Bool = false, limit: Int) throws -> Data {
        var data = Data()
        try run(api(path,binary:binary),limit:limit) { block,_ in data.append(block) }
        return data
    }
    private struct Repository: Decodable {
        let full_name: String
        let node_id: String?
        let isPrivate: Bool
        enum CodingKeys: String, CodingKey { case full_name, node_id; case isPrivate = "private" }
    }
    private func checkRepository() throws {
        let data = try read("",limit:131072)
        guard let repo = try? JSONDecoder().decode(Repository.self,from:data),
              repo.isPrivate, repo.full_name == SignedRelease.repository,
              repo.node_id == "R_kgDOWhMXjw"
        else { throw GitHubIssue.access }
    }
    func latest() throws -> GitHubRelease {
        do {
            try checkRepository()
        } catch GitHubIssue.offline {
            // Distinguish a missing login from a captive network. No stdout
            // from auth status ever leaves this child.
            do {
                try run(["auth","status","--hostname","github.com","--active"],limit:32768) { _,_ in }
            } catch GitHubIssue.offline {
                let profile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/gh/hosts.yml")
                throw FileManager.default.fileExists(atPath:profile.path) ? GitHubIssue.offline : GitHubIssue.signIn
            }
            throw GitHubIssue.access
        }
        do {
            let release = try JSONDecoder().decode(GitHubRelease.self,from:read("/releases/latest",limit:1048576))
            guard !release.draft, !release.prerelease else { throw SignedRelease.invalid }
            return release
        } catch GitHubIssue.offline {
            throw UpdateIssue("GitHub couldn’t find the latest release. Check the releases page or try again later.")
        }
    }
    func metadata(_ release: GitHubRelease) throws -> Data {
        let manifest = try release.asset(SignedRelease.metadata,maximum:SignedRelease.maxEnvelope)
        try checkRepository()
        return try read("/releases/assets/\(manifest.id)",binary:true,limit:manifest.size)
    }
    func download(_ asset: GitHubRelease.Asset, to url: URL, notify: (Double) -> Void) throws {
        try checkRepository()
        guard FileManager.default.createFile(atPath:url.path,contents:nil,attributes:[.posixPermissions:0o600])
        else { throw UpdateIssue("Tape Shelf couldn’t save the update. Check your free space.") }
        let file = try FileHandle(forWritingTo:url)
        defer { try? file.close() }
        var last = -1
        try run(api("/releases/assets/\(asset.id)",binary:true),limit:asset.size,timeout:480) { block,count in
            try file.write(contentsOf:block)
            let percent = count * 100 / asset.size
            if percent != last { last = percent; notify(Double(percent)/100) }
        }
        try file.synchronize()
        guard try file.offset() == UInt64(asset.size) else { throw SignedRelease.invalid }
    }
}
