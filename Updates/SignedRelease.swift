// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit

struct UpdateIssue: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

// The GitHub account controls access, not trust. Only the publisher can
// authorize exact archive bytes and the build number that goes with them.
struct SignedRelease: Codable {
    static let repository = "Cederman/TapeShelf"
    static let identifier = "local.vhscapture.signalmonitor"
    static let archive = "TapeShelf-macOS-arm64.zip"
    static let metadata = "TapeShelf-update.json"
    static let maxArchive = 256 * 1024 * 1024
    static let maxEnvelope = 16 * 1024
    static let keyName = "TapeShelfUpdatePublicKey"
    let format: Int
    let repository: String
    let bundle: String
    let version: String
    let build: Int
    let minimum: String
    let bytes: Int
    let sha256: String
    let commit: String
    var tag: String { "v" + version }

    private struct Envelope: Codable { let payload: Data; let signature: Data }
    static let invalid = UpdateIssue("The publisher’s signature or release details didn’t match. Your current app is unchanged.")

    private func validate() throws {
        guard format == 1, repository == Self.repository, bundle == Self.identifier,
              version.wholeMatch(of: /[0-9]{1,5}\.[0-9]{1,5}(\.[0-9]{1,5})?/) != nil,
              build > 0, build < 1_000_000_000,
              minimum.wholeMatch(of: /[0-9]{1,3}\.[0-9]{1,3}(\.[0-9]{1,3})?/) != nil,
              bytes > 0, bytes <= Self.maxArchive,
              sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil,
              commit.wholeMatch(of: /[0-9a-f]{40}/) != nil else { throw Self.invalid }
    }
    func supports(_ os: OperatingSystemVersion) -> Bool {
        let v = minimum.split(separator:".").compactMap { Int($0) }
        guard v.count == 2 || v.count == 3 else { return false }
        let current = [os.majorVersion,os.minorVersion,os.patchVersion]
        return !current.lexicographicallyPrecedes(v + (v.count == 2 ? [0] : []))
    }
    #if UPDATE_PUBLISHER || UPDATE_TESTS
    func signed(by key: Curve25519.Signing.PrivateKey) throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
        let payload = try encoder.encode(self)
        return try encoder.encode(Envelope(payload:payload,signature:key.signature(for:payload)))
    }
    #endif
    static func verify(_ data: Data, key: Data) throws -> Self {
        guard data.count <= maxEnvelope,
              let envelope = try? JSONDecoder().decode(Envelope.self,from:data),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation:key),
              publicKey.isValidSignature(envelope.signature,for:envelope.payload),
              let item = try? JSONDecoder().decode(Self.self,from:envelope.payload)
        else { throw invalid }
        try item.validate()
        return item
    }
    static func digest(_ url: URL, bytes: Int) throws -> String {
        guard bytes > 0, bytes <= maxArchive else { throw invalid }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var count = 0, hash = SHA256()
        while let block = try file.read(upToCount:262144), !block.isEmpty {
            count += block.count
            guard count <= bytes else { throw invalid }
            hash.update(data:block)
        }
        guard count == bytes else { throw invalid }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    func checkArchive(_ url: URL) throws {
        guard try Self.digest(url,bytes:bytes) == sha256 else { throw Self.invalid }
    }
}
