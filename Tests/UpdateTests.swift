// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation
import Synchronization

private final class FixtureGitHub: URLProtocol, @unchecked Sendable {
    static let directory = Mutex<URL?>(nil)
    static let stalled = DispatchSemaphore(value:0)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let root = Self.directory.withLock { $0! }
        let url = request.url!
        precondition(url.scheme == "https" && url.host == "api.github.com" && request.httpMethod == "GET")
        for field in ["Authorization","Cookie","Proxy-Authorization"] {
            precondition(request.value(forHTTPHeaderField:field) == nil)
        }
        let base = "/repos/Cederman/TapeShelf"
        let file: String
        switch url.path {
        case base: file = "repository"
        case base+"/releases/latest": file = "latest"
        case base+"/releases/assets/101": file = "manifest"
        case base+"/releases/assets/102": file = "archive"
        default: preconditionFailure("Unexpected URL")
        }
        let binary = file == "manifest" || file == "archive"
        precondition(request.value(forHTTPHeaderField:"Accept") == (binary ? "application/octet-stream" : "application/vnd.github+json"))
        let marker = file == "latest" ? "release" : file
        try! Data().write(to:root.appendingPathComponent(marker+"-requested"))
        if FileManager.default.fileExists(atPath:root.appendingPathComponent("stall").path) {
            Self.stalled.signal()
            return
        }
        let status = (try? String(contentsOf:root.appendingPathComponent("status"),encoding:.utf8)).flatMap(Int.init) ?? 200
        let payload = try! Data(contentsOf:root.appendingPathComponent(file+(file == "archive" ? ".zip" : ".json")))
        let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:nil)!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:payload.prefix(10))
        client?.urlProtocol(self,didLoad:payload.dropFirst(10))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
enum UpdateTests {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private struct Envelope: Codable {
        var payload: Data
        let signature: Data
    }

    private struct Rollback: Error {}

    private static let fm = FileManager.default
    private static let supported = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 1)

    static func main() throws {
        switch Array(CommandLine.arguments.dropFirst()) {
        case []:
            try withTemporaryDirectory { root in
                let key = Curve25519.Signing.PrivateKey()
                try synthetic(root, key:key)
            }
        case let args where args.count == 3 && args[0] == "--verify-candidate":
            try withTemporaryDirectory { root in
                let folder = URL(fileURLWithPath:args[1],isDirectory:true)
                let plist = try Data(contentsOf:URL(fileURLWithPath:"Diagnostics/Info.plist"))
                let info = try PropertyListSerialization.propertyList(from:plist,format:nil) as! [String:Any]
                let key = Data(base64Encoded:info[SignedRelease.keyName] as! String)!
                let metadata = try Data(contentsOf:folder.appendingPathComponent(SignedRelease.metadata))
                let item = try SignedRelease.verify(metadata,key:key)
                try expect(item.commit == args[2] && item.version == info["CFBundleShortVersionString"] as? String &&
                           String(item.build) == info["CFBundleVersion"] as? String,"Unexpected release commit or version")
                let file = folder.appendingPathComponent(SignedRelease.archive)
                try item.checkArchive(file)
                try download(root,item:item,metadata:metadata,zip:file,key:key)
                try install(root,item:item,metadata:metadata,zip:file,key:key)
                print("PASS signed candidate",item.version,"build",item.build)
            }
        case let args where args.count == 2 && args[0] == "--verify-release":
            try withTemporaryDirectory { root in
                try verifyRelease(URL(fileURLWithPath:args[1],isDirectory:true),root:root)
            }
        default:
            throw Failure("Usage: update-tests [--verify-release <app> | --verify-candidate <directory> <commit>]")
        }
    }

    private static func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.appendingPathComponent("TapeShelf-update-test-" + UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:root) }
        try body(root)
    }

    private static func expect(_ predicate: @autoclosure () throws -> Bool,_ message: String) throws {
        guard try predicate() else { throw Failure(message) }
    }

    private static func reject(_ message: String,_ block: () throws -> Void) throws {
        do { try block() }
        catch { return }
        throw Failure(message)
    }

    private static func expectAccessDenied(_ block: () throws -> Void) throws {
        do {
            try block()
            throw Failure("A repository failed the identity check but was still queried")
        } catch GitHubIssue.access {}
    }

    private static func command(_ executable: String,_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try expect(process.terminationStatus == 0,"Test fixture command failed: " + executable)
    }

    private static func mockInfo(_ app: URL,build: Int,version: String,minimum: String,key: Data,
                                 source: [String:Any]? = nil) throws {
        var info: [String:Any] = [
            "CFBundleIdentifier":SignedRelease.identifier,"CFBundleName":"Tape Shelf",
            "CFBundleExecutable":"evc-preview","CFBundlePackageType":"APPL",
            "CFBundleVersion":String(build),"CFBundleShortVersionString":version,
            "LSMinimumSystemVersion":minimum,SignedRelease.keyName:key.base64EncodedString()
        ]
        info["TapeShelfSource"] = source
        let plist = try PropertyListSerialization.data(fromPropertyList:info,format:.xml,options:0)
        try plist.write(to:app.appendingPathComponent("Contents/Info.plist"))
    }

    private static func mockApp(_ app: URL,build: Int,version: String,minimum: String,key: Data,
                                source: [String:Any]? = nil) throws {
        let executable = app.appendingPathComponent(UpdateInstall.executable)
        try fm.createDirectory(at:executable.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(contentsOf:URL(fileURLWithPath:"/usr/bin/true")).write(to:executable)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:executable.path)
        try mockInfo(app,build:build,version:version,minimum:minimum,key:key,source:source)
        try command("/usr/bin/codesign",["--force","--sign","-",app.path])
    }

    private static func package(_ app: URL,to zip: URL,build: Int,version: String,key: Data) throws -> SignedRelease {
        let minimum = "14.0"
        let commit = String(repeating:"a",count:40)
        try mockApp(app,build:build,version:version,minimum:minimum,key:key,source:["release":true,"commit":commit])
        try command("/usr/bin/ditto",["-c","-k","--norsrc","--keepParent",app.path,zip.path])
        let bytes = try zip.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        let digest = try SignedRelease.digest(zip,bytes:bytes)
        return SignedRelease(format:1,repository:SignedRelease.repository,bundle:SignedRelease.identifier,
                             version:version,build:build,minimum:minimum,bytes:bytes,
                             sha256:digest,commit:commit)
    }

    private static func asset(_ name: String,id: Int,size: Int,state: String = "uploaded") -> [String:Any] {
        ["id":id,"name":name,"size":size,"state":state]
    }

    private static func releaseData(_ tag: String,assets: [[String:Any]],draft: Bool = false,
                                    prerelease: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject:["tag_name":tag,"draft":draft,"prerelease":prerelease,"assets":assets])
    }

    private static func signatureAndSelection(_ root: URL,item: SignedRelease,metadata: Data,
                                              key: Curve25519.Signing.PrivateKey) throws {
        let trusted = key.publicKey.rawRepresentation
        let signed = try SignedRelease.verify(metadata,key:trusted)
        try expect(signed.sha256 == item.sha256 && signed.commit == item.commit && signed.build == item.build,
                   "Signed release fields changed")
        try reject("Envelope signed by the wrong key was accepted") {
            _ = try SignedRelease.verify(metadata,key:Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        }
        var modified = try JSONDecoder().decode(Envelope.self,from:metadata)
        var fields = try JSONSerialization.jsonObject(with:modified.payload) as? [String:Any] ?? [:]
        fields["build"] = item.build + 1
        modified.payload = try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes])
        try reject("Payload modification retained a valid signature") {
            _ = try SignedRelease.verify(JSONEncoder().encode(modified),key:trusted)
        }
        fields["repository"] = "Example/Other"
        let wrongRepository = try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes])
        let unauthorizedRelease = Envelope(payload:wrongRepository,signature:try key.signature(for:wrongRepository))
        try reject("Signed release for a different repository was accepted") {
            _ = try SignedRelease.verify(JSONEncoder().encode(unauthorizedRelease),key:trusted)
        }
        try reject("Oversize envelope was accepted") {
            _ = try SignedRelease.verify(Data(repeating:1,count:SignedRelease.maxEnvelope+1),key:trusted)
        }

        let manifestAsset = asset(SignedRelease.metadata,id:101,size:metadata.count)
        let archiveAsset = asset(SignedRelease.archive,id:102,size:item.bytes)
        let assets = [manifestAsset,archiveAsset]
        func read(_ tag: String? = nil,assets: [[String:Any]]? = nil,
                  draft: Bool = false,prerelease: Bool = false) throws -> GitHubRelease {
            let data = try releaseData(tag ?? item.tag,assets:assets ?? [manifestAsset,archiveAsset],
                                       draft:draft,prerelease:prerelease)
            return try JSONDecoder().decode(GitHubRelease.self,from:data)
        }
        let release = try read()
        let app = root.appendingPathComponent("comparison/Tape Shelf.app",isDirectory:true)
        try fm.createDirectory(at:app.appendingPathComponent("Contents"),withIntermediateDirectories:true)
        func installed(_ build: Int, source: [String:Any]? = nil) throws -> UpdateInstall {
            try mockInfo(app,build:build,version:item.version,minimum:item.minimum,key:trusted,source:source)
            return try UpdateInstall(app:app)
        }
        let prior = try installed(item.build-1)
        guard case .available(let offer) = try prior.select(release,metadata:metadata,os:supported) else {
            throw Failure("Valid release was not selected")
        }
        try expect(offer.item.build == item.build && offer.asset.id == 102,"Wrong update offered")
        let local: [String:Any] = ["release":false,"commit":item.commit,"modified":false]
        let tip = String(repeating:"b",count:40)
        let cases: [(Int,[String:Any]?,UpdateInstall.Difference.Reason?)] = [
            (item.build,["release":true,"commit":item.commit],nil),
            (item.build,local,nil),
            (item.build,["release":false,"commit":item.commit,"modified":true],.changes),
            (item.build,["release":false,"commit":tip,"ancestors":[item.commit]],.changes),
            (item.build,["release":false,"commit":tip,"modified":true],.different),
            (item.build,["release":false],.unknown),
            (item.build,nil,.unknown),
            (item.build+1,local,.higherBuild)]
        for (build,source,reason) in cases {
            let copy = try installed(build,source:source)
            switch try copy.select(release,metadata:metadata,os:supported) {
            case .available: throw Failure("Equal or older build selected for download")
            case .current: try expect(reason == nil,"Local changes were reported as current")
            case .local(let difference):
                try expect(reason == difference.reason && difference.version == item.version && difference.build == item.build,
                           "Incorrect local build comparison")
                try expect(difference.ahead == (reason == .changes || reason == .higherBuild),"Incorrect title bar status")
            }
            try reject("A local comparison accepted unsigned metadata") {
                _ = try copy.select(release,metadata:Data(repeating:0,count:metadata.count),os:supported)
            }
        }
        let now = Date()
        let newer = try installed(item.build+1,source:local)
        let recent = now.addingTimeInterval(-30)
        let expired = now.addingTimeInterval(-UpdateInstall.checkInterval)
        try expect(newer.cachedRelease(metadata,checked:recent,now:now)?.commit == item.commit,
                   "A fresh verified comparison was lost after relaunch")
        try expect(newer.cachedRelease(metadata,checked:expired,now:now) == nil &&
                   newer.cachedRelease(metadata,checked:now.addingTimeInterval(1),now:now) == nil &&
                   newer.cachedRelease(metadata.dropLast(),checked:recent,now:now) == nil,
                   "An expired, future or invalid result survived relaunch")
        let published = try installed(item.build+1,source:["release":true,"commit":tip])
        try expect(published.cachedRelease(metadata,checked:recent,now:now) == nil,
                   "Old release details put an ahead badge on a new release")
        print("PASS matching, modified, descendant, divergent, unknown and higher local builds with signed GitHub metadata")
        let unsupported = OperatingSystemVersion(majorVersion:13,minorVersion:6,patchVersion:9)
        try reject("Newer release with an unsupported minimum system version was selected") {
            _ = try prior.select(release,metadata:metadata,os:unsupported)
        }
        let invalid = try [
            read(draft:true),read(prerelease:true),read("v99.1"),
            read(assets:assets+[manifestAsset]),read(assets:assets+[archiveAsset]),read(assets:[manifestAsset]),
            read(assets:[manifestAsset,asset(SignedRelease.archive,id:102,size:item.bytes+1)]),
            read(assets:[manifestAsset,asset(SignedRelease.archive,id:102,size:item.bytes,state:"new")]),
            read(assets:[asset(SignedRelease.metadata,id:101,size:metadata.count-1),archiveAsset]),
            read(assets:[manifestAsset,asset(SignedRelease.archive,id:0,size:item.bytes)])
        ]
        for (index,release) in invalid.enumerated() {
            try reject("Invalid release fixture \(index) was selected") {
                _ = try prior.select(release,metadata:metadata,os:supported)
            }
        }
        print("PASS signed payload, exact repository and assets, minimum macOS and build ordering")
    }

    private static func repository(_ root: URL,name: String = "Cederman/TapeShelf",
                                   node: String? = "R_kgDOWhMXjw",isPrivate: Bool = false) throws {
        var fields: [String:Any] = ["full_name":name,"private":isPrivate]
        if let node { fields["node_id"] = node }
        try JSONSerialization.data(withJSONObject:fields).write(to:root.appendingPathComponent("repository.json"))
    }

    private static func mockGitHub(_ root: URL,item: SignedRelease,metadata: Data,zip: URL) throws -> PublicGitHub {
        try repository(root)
        let assets = [asset(SignedRelease.metadata,id:101,size:metadata.count),asset(SignedRelease.archive,id:102,size:item.bytes)]
        try releaseData(item.tag,assets:assets).write(to:root.appendingPathComponent("latest.json"))
        try metadata.write(to:root.appendingPathComponent("manifest.json"))
        try fm.copyItem(at:zip,to:root.appendingPathComponent("archive.zip"))
        let client = PublicGitHub()
        FixtureGitHub.directory.withLock { $0 = root }
        client.fixture = FixtureGitHub.self
        return client
    }

    private static func download(_ root: URL,item: SignedRelease,metadata: Data,zip: URL,key: Data) throws {
        let client = try mockGitHub(root,item:item,metadata:metadata,zip:zip)
        defer { FixtureGitHub.directory.withLock { $0 = nil } }
        let host = "release-assets.githubusercontent.com"
        try expect(PublicGitHub.assetURL(URL(string:"https://"+host+"/file")!),"Rejected GitHub asset URL")
        for name in ["http://"+host, "https://"+host+".example.org", "https://user@"+host,
                     "https://"+host+":8080", "https://example.org"] {
            try expect(!PublicGitHub.assetURL(URL(string:name)!),"Unexpected redirect accepted")
        }
        let status = root.appendingPathComponent("status")
        for (number,expected) in [(404,GitHubIssue.unavailable),(429,.limited),(403,.limited),(503,.offline)] {
            try Data(String(number).utf8).write(to:status)
            do { _ = try client.latest(); throw Failure("Accepted HTTP error") }
            catch let issue as GitHubIssue { try expect(issue == expected,"Incorrect HTTP error") }
        }
        try fm.removeItem(at:status)
        let prior = root.appendingPathComponent("prior/Tape Shelf.app",isDirectory:true)
        try mockApp(prior,build:item.build-1,version:"0.1",minimum:item.minimum,key:key)
        let updater = try UpdateInstall(app:prior)
        let fetchedRelease = root.appendingPathComponent("release-requested")
        for (name,node,privateRepo) in [
            ("Cederman/TapeShelf","R_replaced",false),
            ("other/TapeShelf","R_kgDOWhMXjw",false),
            ("Cederman/TapeShelf","R_kgDOWhMXjw",true),
            ("Cederman/TapeShelf",nil,false)
        ] {
            try repository(root,name:name,node:node,isPrivate:privateRepo)
            try expectAccessDenied { _ = try client.latest() }
            try expect(!fm.fileExists(atPath:fetchedRelease.path),"Repository identity failure still queried releases")
        }
        try repository(root)
        let latestURL = root.appendingPathComponent("latest.json")
        let visibleRelease = try Data(contentsOf:latestURL)
        let manifestRequest = root.appendingPathComponent("manifest-requested")
        for (draft,prerelease) in [(true,false),(false,true)] {
            let assets = [asset(SignedRelease.metadata,id:101,size:metadata.count),asset(SignedRelease.archive,id:102,size:item.bytes)]
            try releaseData(item.tag,assets:assets,draft:draft,prerelease:prerelease).write(to:latestURL)
            try reject("A draft or prerelease was offered") { _ = try updater.check(client) }
            try expect(!fm.fileExists(atPath:manifestRequest.path),"Checking a draft or prerelease requested its manifest")
        }
        try visibleRelease.write(to:latestURL)
        let (selection,envelope) = try updater.check(client)
        guard case .available(let offer) = selection, envelope == metadata else {
            throw Failure("No release from the offline GitHub fixture")
        }
        let fetchedArchive = root.appendingPathComponent("archive-requested")
        try expect(offer.metadata == metadata && offer.item.build == item.build && offer.asset.id == 102,
                   "GitHub response changed the selected manifest or asset")
        try expect(!fm.fileExists(atPath:fetchedArchive.path),"Checking for updates downloaded the archive")
        try reject("Production download accepted an app outside Applications") {
            _ = try updater.download(offer,client) { _ in }
        }
        try expect(!fm.fileExists(atPath:fetchedArchive.path),"An unsupported app location started a download")
        let asset = offer.asset
        let downloaded = root.appendingPathComponent("downloaded.zip")
        try repository(root,node:"R_replaced")
        try expectAccessDenied { try client.download(asset,to:downloaded) { _ in } }
        try expect(!fm.fileExists(atPath:fetchedArchive.path) && !fm.fileExists(atPath:downloaded.path),
                   "Repository replacement after release selection started a download")
        try repository(root)
        var progress = [Double]()
        try client.download(asset,to:downloaded) { progress.append($0) }
        try offer.item.checkArchive(downloaded)
        try expect(!progress.isEmpty && progress.last == 1 && progress == progress.sorted()
                   && progress.allSatisfy{ (0...1).contains($0) },"Download did not report bounded, monotonic progress")
        let source = root.appendingPathComponent("archive.zip")
        let exact = try Data(contentsOf:source)
        try exact.dropLast().write(to:source)
        try reject("Short download was accepted") {
            try client.download(asset,to:root.appendingPathComponent("short.zip")) { _ in }
        }
        try (exact+Data([0])).write(to:source)
        try reject("Oversize download was accepted") {
            try client.download(asset,to:root.appendingPathComponent("long.zip")) { _ in }
        }
        var bad = exact
        bad[0] ^= 1
        try bad.write(to:downloaded)
        try reject("Same-size corrupt archive passed the signed hash check") { try offer.item.checkArchive(downloaded) }
        try Data().write(to:root.appendingPathComponent("stall"))
        let cancelled = DispatchSemaphore(value:0)
        DispatchQueue.global(qos:.utility).async {
            do { _ = try client.latest() }
            catch GitHubIssue.cancelled { cancelled.signal() }
            catch {}
        }
        try expect(FixtureGitHub.stalled.wait(timeout:.now()+5) == .success,"Fixture did not receive request")
        client.cancel()
        try expect(cancelled.wait(timeout:.now()+5) == .success,"Cancellation did not interrupt the request")
        do {
            _ = try client.latest()
            throw Failure("Cancelled client executed a request")
        } catch GitHubIssue.cancelled {}
        print("PASS anonymous GitHub requests, public repository identity, redirects, HTTP errors, size limits and cancellation")
    }

    private static func stage(_ item: SignedRelease,metadata: Data,_ fill: (URL) throws -> Void) throws -> UpdateInstall.Pending {
        let pending = UpdateInstall.Pending(id:UUID(),release:item)
        try fm.createDirectory(at:pending.root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            try metadata.write(to:pending.root.appendingPathComponent(SignedRelease.metadata),options:.withoutOverwriting)
            try fill(pending.root.appendingPathComponent(SignedRelease.archive))
            return pending
        } catch {
            pending.discard()
            throw error
        }
    }

    private static func install(_ root: URL,item: SignedRelease,metadata: Data,zip: URL,key: Data) throws {
        let app = root.appendingPathComponent("Tape Shelf.app",isDirectory:true)
        let oldBuild = item.build-1
        try mockApp(app,build:oldBuild,version:"0.1",minimum:item.minimum,key:key)
        let updater = try UpdateInstall(app:app)
        let originalPlist = try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        let sentinelURL = root.appendingPathComponent("mock-library")
        let sentinel = Data("unchanged".utf8)
        try sentinel.write(to:sentinelURL)
        let corrupt = try stage(item,metadata:metadata) { destination in
            var data = try Data(contentsOf:zip)
            data[0] ^= 1
            try data.write(to:destination)
        }
        defer { corrupt.discard() }
        try reject("Modified ZIP was installed") { _ = try updater.install(corrupt.id) }
        try expect(try UpdateInstall(app:app).installed == oldBuild,"Bad download replaced the existing app")

        let valid = try stage(item,metadata:metadata) { try fm.copyItem(at:zip,to:$0) }
        defer { valid.discard() }
        var exchanged = false
        do {
            _ = try updater.install(valid.id) {
                try expect(try UpdateInstall(app:app).installed == item.build,"Rollback hook did not follow bundle exchange")
                exchanged = true
                throw Rollback()
            }
            throw Failure("Post-swap failure did not propagate")
        } catch is Rollback {}
        try expect(exchanged && (try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))) == originalPlist,
                   "Rollback did not restore the prior bundle")
        try command("/usr/bin/codesign",["--verify","--strict","--deep",app.path])
        let installed = try updater.install(valid.id)
        try expect(installed == item.build && (try UpdateInstall(app:app).installed) == item.build,"Verified update did not install")
        try reject("Outdated installer snapshot ran again") { _ = try updater.install(valid.id) }
        try expect(try Data(contentsOf:sentinelURL) == sentinel,"Installer touched files outside either bundle")
        print("PASS real signed fixture bundle exchange, injected rollback, stale plan refusal and sibling file preservation")
    }

    private static func synthetic(_ root: URL,key: Curve25519.Signing.PrivateKey) throws {
        let trusted = key.publicKey.rawRepresentation
        let source = root.appendingPathComponent("source",isDirectory:true)
        let zip = root.appendingPathComponent("fixture.zip")
        let item = try package(source.appendingPathComponent("Tape Shelf.app"),to:zip,build:12,version:"1.2",key:trusted)
        let metadata = try item.signed(by:key)
        try signatureAndSelection(root,item:item,metadata:metadata,key:key)
        try download(root,item:item,metadata:metadata,zip:zip,key:trusted)
        try install(root,item:item,metadata:metadata,zip:zip,key:trusted)
    }

    private static func verifyRelease(_ app: URL,root: URL) throws {
        let current = try UpdateInstall(app:app)
        let client = PublicGitHub()
        let latest = try client.latest()
        let metadata = try client.metadata(latest)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let selection = try current.select(latest,metadata:metadata,os:os)
        let (item,asset) = try latest.verified(metadata,key:current.key)
        guard item.build > 1, item.supports(os) else { throw Failure("This release has no eligible prior build for the installation rehearsal") }
        let pending = try stage(item,metadata:metadata) { zip in
            try client.download(asset,to:zip) { _ in }
            try item.checkArchive(zip)
        }
        defer { pending.discard() }
        let mock = root.appendingPathComponent("Tape Shelf.app",isDirectory:true)
        try mockApp(mock,build:item.build-1,version:"0.1",minimum:item.minimum,key:current.key)
        let installed = try UpdateInstall(app:mock).install(pending.id)
        try expect(installed == item.build && (try UpdateInstall(app:mock).installed) == item.build,"Release install rehearsal failed")
        print("PASS signed GitHub release \(item.version) (build \(item.build)) and install rehearsal")
        switch selection {
        case .current: print("Installed Tape Shelf matches the release (build \(current.installed)).")
        case .available: print("Build \(item.build) is available for installed build \(current.installed).")
        case .local(let difference):
            let status = difference.ahead ? "Local build ahead" : "No verified match"
            print("\(status). Installed build \(current.installed), GitHub build \(item.build).")
        }
    }
}
