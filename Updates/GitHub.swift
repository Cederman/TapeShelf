// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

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

    func verified(_ metadata: Data, key: Data) throws -> (SignedRelease,Asset) {
        let manifest = try asset(SignedRelease.metadata,maximum:SignedRelease.maxEnvelope)
        guard metadata.count == manifest.size else { throw SignedRelease.invalid }
        let item = try SignedRelease.verify(metadata,key:key)
        let archive = try asset(SignedRelease.archive,maximum:SignedRelease.maxArchive)
        guard item.tag == tag_name, item.bytes == archive.size else { throw SignedRelease.invalid }
        return (item,archive)
    }
}

enum GitHubIssue: Error { case access, offline, timeout, cancelled, unavailable, limited }

// Each call runs on the updater’s utility queue. The delegate streams the ZIP
// directly into the private staging directory and bounds every response.
private final class GitHubResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let done = DispatchSemaphore(value:0)
    private let limit: Int
    private let file: FileHandle?
    private let notify: (Double) -> Void
    private let asset: Bool
    private var redirects = 0
    private var count = 0
    private var percent = -1
    private(set) var data = Data()
    private(set) var failure: Error?

    init(limit: Int, asset: Bool, file: FileHandle?, notify: @escaping (Double) -> Void) {
        self.limit = limit
        self.asset = asset
        self.file = file
        self.notify = notify
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        redirects += 1
        guard asset, redirects <= 3, let url = request.url, PublicGitHub.assetURL(url) else {
            failure = SignedRelease.invalid
            completionHandler(nil)
            return
        }
        completionHandler(URLRequest(url:url))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200 where response.expectedContentLength <= limit: break
        case 403,429: failure = GitHubIssue.limited
        case 404: failure = GitHubIssue.unavailable
        case 500...599: failure = GitHubIssue.offline
        default: failure = SignedRelease.invalid
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive block: Data) {
        guard failure == nil else { return }
        do {
            guard block.count <= limit-count else { throw SignedRelease.invalid }
            count += block.count
            if let file {
                try file.write(contentsOf:block)
                let next = count * 100 / limit
                if next != percent { percent = next; notify(Double(next)/100) }
            } else { data.append(block) }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { done.signal() }
        guard failure == nil else { return }
        if let error {
            switch (error as? URLError)?.code {
            case .cancelled: failure = GitHubIssue.cancelled
            case .timedOut: failure = GitHubIssue.timeout
            default: failure = GitHubIssue.offline
            }
        } else if asset && count != limit { failure = SignedRelease.invalid }
    }
}

final class PublicGitHub: @unchecked Sendable {
    private let lock = NSLock()
    private var running: URLSessionDataTask?
    private var cancelled = false
    #if UPDATE_TESTS
    var fixture: URLProtocol.Type?
    #endif

    func cancel() {
        lock.withLock {
            cancelled = true
            running?.cancel()
        }
    }

    static func assetURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil &&
        (url.port == nil || url.port == 443) &&
        ["release-assets.githubusercontent.com","objects.githubusercontent.com",
         "github-releases.githubusercontent.com"].contains(url.host ?? "")
    }

    private func read(_ path: String, limit: Int, asset: Bool = false,
                      file: FileHandle? = nil, notify: @escaping (Double) -> Void = { _ in }) throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = file == nil ? 45 : 480
        #if UPDATE_TESTS
        if let fixture { config.protocolClasses = [fixture] }
        #endif
        let response = GitHubResponse(limit:limit,asset:asset,file:file,notify:notify)
        let session = URLSession(configuration:config,delegate:response,delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        let url = URL(string:"https://api.github.com/repos/" + SignedRelease.repository + path)!
        var request = URLRequest(url:url)
        request.setValue("TapeShelf-Updater",forHTTPHeaderField:"User-Agent")
        request.setValue(asset ? "application/octet-stream" : "application/vnd.github+json",forHTTPHeaderField:"Accept")
        try lock.withLock {
            guard !cancelled, running == nil else { throw GitHubIssue.cancelled }
            let task = session.dataTask(with:request)
            running = task
            task.resume()
        }
        response.done.wait()
        try lock.withLock {
            running = nil
            if cancelled { throw GitHubIssue.cancelled }
        }
        if let failure = response.failure { throw failure }
        return response.data
    }

    private struct Repository: Decodable {
        let full_name: String
        let node_id: String
        let isPrivate: Bool
        enum CodingKeys: String, CodingKey { case full_name, node_id; case isPrivate = "private" }
    }
    private func checkRepository() throws {
        let data = try read("",limit:131072)
        guard let repo = try? JSONDecoder().decode(Repository.self,from:data),
              !repo.isPrivate, repo.full_name == SignedRelease.repository,
              repo.node_id == "R_kgDOWhMXjw"
        else { throw GitHubIssue.access }
    }
    func latest() throws -> GitHubRelease {
        try checkRepository()
        let release = try JSONDecoder().decode(GitHubRelease.self,from:read("/releases/latest",limit:1048576))
        guard !release.draft, !release.prerelease else { throw SignedRelease.invalid }
        return release
    }
    func metadata(_ release: GitHubRelease) throws -> Data {
        let manifest = try release.asset(SignedRelease.metadata,maximum:SignedRelease.maxEnvelope)
        try checkRepository()
        return try read("/releases/assets/\(manifest.id)",limit:manifest.size,asset:true)
    }
    func download(_ asset: GitHubRelease.Asset, to url: URL, notify: @escaping (Double) -> Void) throws {
        guard asset.name == SignedRelease.archive, asset.id > 0, asset.state == "uploaded",
              (1...SignedRelease.maxArchive).contains(asset.size) else { throw SignedRelease.invalid }
        try checkRepository()
        let fd = open(url.path,O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,0o600)
        guard fd >= 0 else { throw UpdateIssue("Tape Shelf couldn’t save the update. Check your free space.") }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? file.close() }
        _ = try read("/releases/assets/\(asset.id)",limit:asset.size,asset:true,file:file,notify:notify)
        try file.synchronize()
        guard try file.offset() == UInt64(asset.size) else { throw SignedRelease.invalid }
    }
}
