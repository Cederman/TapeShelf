// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Network
import Darwin

// Only opt-in AirPlay needs a routable URL. Bind one hardware interface,
// accept just the same private subnet and use a different unlisted path on
// each start. The test target can only open its listener on loopback.
struct AirAddress: Equatable, Sendable {
    let interface: String
    let ip: IPv4Address
    let mask: UInt32
    var description: String { ip.rawValue.map(String.init).joined(separator:".") }
    static let loopback = Self(interface:"lo0",ip:IPv4Address("127.0.0.1")!,mask:UInt32.max)
    static func local(_ address: IPv4Address) -> Bool {
        let a = address.rawValue
        return a[0] == 10 || (a[0] == 172 && (16...31).contains(a[1])) || (a[0] == 192 && a[1] == 168)
    }
    private static func number(_ address: IPv4Address) -> UInt32 {
        address.rawValue.reduce(0) { ($0 << 8) | UInt32($1) }
    }
    func permits(_ peer: IPv4Address) -> Bool {
        if self == Self.loopback { return peer == ip }
        guard Self.local(ip), Self.local(peer), mask != 0 else { return false }
        return Self.number(ip) & mask == Self.number(peer) & mask
    }
    static func preferred(_ ip: String) -> AirAddress? {
        #if AIR_TEST || PREVIEW_TEST
        return .loopback
        #else
        let available = networks()
        return available.first { $0.description == ip } ?? available.first
        #endif
    }

    static func networks() -> [AirAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let head = list else { return [] }
        defer { freeifaddrs(head) }
        var result = [AirAddress]()
        func ipv4(_ socket: UnsafeMutablePointer<sockaddr>?) -> IPv4Address? {
            guard let socket, socket.pointee.sa_family == AF_INET else { return nil }
            var value = socket.withMemoryRebound(to:sockaddr_in.self,capacity:1) { $0.pointee.sin_addr.s_addr }
            return IPv4Address(Data(bytes:&value,count:4))
        }
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let current = cursor {
            let item = current.pointee
            cursor = item.ifa_next
            let name = String(cString:item.ifa_name)
            let required = UInt32(IFF_UP | IFF_RUNNING)
            guard name.hasPrefix("en"), item.ifa_flags & required == required,
                  let ip = ipv4(item.ifa_addr), local(ip), let subnet = ipv4(item.ifa_netmask) else { continue }
            let mask = number(subnet)
            guard mask != 0 else { continue }
            result.append(AirAddress(interface:name,ip:ip,mask:mask))
        }
        return result.sorted { $0.interface < $1.interface }
    }
}

// Both live and recorded playback expose a closed set of media resources.
// The server serializes reads. Cancellation can arrive on the network queue.
protocol AirResources: Sendable {
    var entryPoint: String { get }
    func resource(_ name: String) -> AirResource?
    func clear()
}

extension AirResources {
    var entryPoint: String { "index.m3u8" }
}

extension AirWindow: AirResources {}

struct AirHTTP: Sendable {
    private let prefix = "/" + UUID().uuidString + UUID().uuidString + "/"
    let window: any AirResources
    var path: String { prefix + window.entryPoint }
    static let maxRequest = 8192
    private func header(_ status: String, _ type: String, _ length: Int, extra: String = "") -> Data {
        Data(("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\n" +
              "Connection: close\r\nCache-Control: no-store\r\nAccept-Ranges: bytes\r\n" +
              "X-Content-Type-Options: nosniff\r\n" + extra + "\r\n").utf8)
    }
    func reply(_ bytes: Data) -> Data {
        let deny = header("404 Not Found","text/plain",0)
        guard bytes.count <= Self.maxRequest, let request = String(data:bytes,encoding:.utf8),
              request.hasSuffix("\r\n\r\n") else { return deny }
        let lines = request.components(separatedBy:"\r\n")
        let tokens = lines[0].split(separator:" ")
        guard tokens.count == 3, tokens[0] == "GET" || tokens[0] == "HEAD",
              tokens[2] == "HTTP/1.1" || tokens[2] == "HTTP/1.0", tokens[1].hasPrefix(prefix),
              let asset = window.resource(String(tokens[1].dropFirst(prefix.count))) else { return deny }
        let body = asset.bytes
        let ranges = lines.dropFirst().filter { $0.lowercased().hasPrefix("range:") }
        var start = 0, end = body.count
        var status = "200 OK", extra = ""
        if let range = ranges.first {
            let invalid = header("416 Range Not Satisfiable","text/plain",0,extra:"Content-Range: bytes */\(body.count)\r\n")
            let field = range.dropFirst(6).trimmingCharacters(in:.whitespaces).lowercased()
            guard ranges.count == 1, field.hasPrefix("bytes=") else { return invalid }
            let limits = field.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
            guard limits.count == 2, !body.isEmpty else { return invalid }
            if limits[0].isEmpty {
                guard let count = Int(limits[1]), count > 0 else { return invalid }
                start = body.count-min(count,body.count)
            } else {
                guard let index = Int(limits[0]), index >= 0, index < body.count else { return invalid }
                start = index
                if !limits[1].isEmpty {
                    guard let last = Int(limits[1]), last >= index else { return invalid }
                    end = min(last,body.count-1)+1
                }
            }
            status = "206 Partial Content"
            extra = "Content-Range: bytes \(start)-\(end-1)/\(body.count)\r\n"
        }
        var response = header(status,asset.type,end-start,extra:extra)
        if tokens[0] == "GET" { response.append(body[(body.startIndex+start)..<(body.startIndex+end)]) }
        return response
    }
}

final class AirServer: @unchecked Sendable {
    private let work = DispatchQueue(label:"vhs.air.local",qos:.userInitiated)
    private let replies = DispatchQueue(label:"vhs.air.resources",qos:.utility)
    private let listener: NWListener
    private let address: AirAddress
    private let http: AirHTTP
    private var connections = [UUID:NWConnection]()
    private var closed = false
    init(address: AirAddress, window: any AirResources) throws {
        #if AIR_TEST || PREVIEW_TEST
        guard address == .loopback else { throw ArchiveError("Test requires loopback.") }
        #else
        guard AirAddress.networks().contains(address) else {
            throw ArchiveError("Join the same private Wi-Fi or Ethernet network as your TV.")
        }
        #endif
        self.address = address
        self.http = AirHTTP(window:window)
        let config = NWParameters.tcp
        config.requiredLocalEndpoint = .hostPort(host:.ipv4(address.ip),port:.any)
        config.includePeerToPeer = false
        self.listener = try NWListener(using:config)
    }
    func start(_ result: @escaping @Sendable (URL?) -> Void) {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                guard let port = self.listener.port else { result(nil); return }
                result(URL(string:"http://\(self.address.description):\(port.rawValue)\(self.http.path)"))
            case .failed, .waiting: result(nil)
            default: break
            }
        }
        listener.start(queue:work)
    }
    private func accept(_ connection: NWConnection) {
        guard !closed, connections.count < 12,
              case let .hostPort(.ipv4(peer),_) = connection.endpoint, address.permits(peer) else {
            connection.cancel()
            return
        }
        let id = UUID()
        connections[id] = connection
        connection.start(queue:work)
        work.asyncAfter(deadline:.now()+6) { [weak self] in self?.close(id) }
        read(id,Data())
    }
    private func close(_ id: UUID) { connections.removeValue(forKey:id)?.cancel() }
    private func read(_ id: UUID, _ prefix: Data) {
        guard !closed, let client = connections[id] else { return }
        guard prefix.count < AirHTTP.maxRequest else { close(id); return }
        client.receive(minimumIncompleteLength:1,maximumLength:AirHTTP.maxRequest-prefix.count) {
            [weak self] part,_,complete,error in
            guard let self, !self.closed, self.connections[id] != nil else { return }
            guard error == nil, let part, !part.isEmpty else { self.close(id); return }
            let bytes = prefix+part
            if bytes.range(of:Data("\r\n\r\n".utf8)) == nil {
                if complete { self.close(id) } else { self.read(id,bytes) }
                return
            }
            // Seeking may require decoding a new fragment. Keep admission,
            // timeouts and Stop responsive even when the drive is slow.
            self.replies.async { [weak self] in
                guard let self, self.work.sync(execute:{ self.connections[id] != nil }) else { return }
                let data = autoreleasepool { self.http.reply(bytes) }
                self.work.async { [weak self] in
                    self?.connections[id]?.send(content:data,completion:.contentProcessed { [weak self] _ in self?.close(id) })
                }
            }
        }
    }
    func stop() {
        work.async { [self] in
            guard !closed else { return }
            closed = true
            listener.cancel()
            for conn in connections.values { conn.cancel() }
            connections.removeAll()
            http.window.clear()
        }
    }
}
