// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Small streaming transport for uncompressed UYVY and PCM. Each cluster
// is independently delimited. A truncated final cluster can be excluded
// without decoding bytes or altering any prior packet. See RFC 9559.
enum PALTransport {
    static let videoSize = 720 * 576 * 2
    static let audioRate = 48_000
    static let audioStride = 4
    static let frameNS: UInt64 = 40_000_000

    private static func bytes(_ value: UInt64, _ n: Int) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0.suffix(n)) }
    }
    private static func uint(_ n: Int) -> Data {
        bytes(UInt64(n), max(1, (Int.bitWidth - n.leadingZeroBitCount + 7) / 8))
    }
    private static func length(_ n: Int) -> Data {
        let w = max(1, (Int.bitWidth - (n+1).leadingZeroBitCount + 6) / 7)
        precondition(w <= 8 && n >= 0)
        return bytes(UInt64(n) | (1 << (w * 7)), w)
    }
    private static func element(_ id: Int, _ data: Data) -> Data {
        uint(id) + length(data.count) + data
    }
    private static func number(_ id: Int, _ n: Int) -> Data { element(id, uint(n)) }
    private static func text(_ id: Int, _ str: String) -> Data { element(id, Data(str.utf8)) }
    static let header = header(.elgatoPAL)
    static let progressiveHeader = header(.elgatoPAL,progressive:true)
    static let interlaced480Header = header(.interlaced480)
    private static func header(_ format: RecordingFormat, progressive: Bool = false) -> Data {
        var ebml = number(0x4286, 1) + number(0x42f7, 1) + number(0x42f2, 4)
        ebml += number(0x42f3, 8) + text(0x4282, "matroska") + number(0x4287, 4) + number(0x4285, 2)
        var file = element(0x1a45dfa3, ebml) + uint(0x18538067) + Data([1,255,255,255,255,255,255,255])
        var info = number(0x2ad7b1, 1_000_000)
        info += text(0x4d80, "VHS Capture") + text(0x5741,format == .elgatoPAL ? "VHS Capture PAL" : "Tape Shelf")
        file += element(0x1549a966, info)
        // BITMAPINFOHEADER for UYVY, little endian.
        var bitmap = Data()
        for v in [UInt32(40),UInt32(format.width),UInt32(format.height),0x00100001,0x59565955,UInt32(format.videoSize),0,0,0,0] {
            withUnsafeBytes(of: v.littleEndian) { bitmap.append(contentsOf: $0) }
        }
        let display = format.width*format.aspectX/format.aspectY
        var geometry = number(0xb0,format.width) + number(0xba,format.height) + number(0x54b0,display) + number(0x54ba,format.height)
        geometry += progressive ? number(0x9a,2) : number(0x9a,1) + number(0x9d,format.fields == .bottomFirst ? 6 : 1)
        var video = number(0xd7,1) + number(0x73c5,1) + number(0x83,1) + number(0x9c,0)
        let durationNS = progressive ? 20_000_000 : Int((format.frameTicks+1)/3)
        video += number(0x23e383,durationNS) + text(0x86,"V_MS/VFW/FOURCC")
        video += element(0x63a2,bitmap) + element(0xe0,geometry)
        let pcm = element(0xb5,bytes(Double(format.sampleRate).bitPattern,8)) + number(0x9f,format.channels.count) + number(0x6264,16)
        var audio = number(0xd7,2) + number(0x73c5,2) + number(0x83,2) + number(0x9c,0)
        audio += text(0x86,"A_PCM/INT/LIT") + element(0xe1,pcm)
        file += element(0x1654ae6b,element(0xae,video) + element(0xae,audio))
        return file
    }

    // A Cluster followed by one SimpleBlock. The payload is written separately.
    // The cluster timestamp is the block PTS. Interleaving follows host arrival.
    static func prefix(video: Bool, ms: Int, bytes payloadSize: Int) -> Data {
        let time = number(0xe7,ms)
        let block = Data([0xa3]) + length(payloadSize+4) + Data([video ? 0x81 : 0x82,0,0,0x80])
        return Data([0x1f,0x43,0xb6,0x75]) + length(time.count + block.count + payloadSize) + time + block
    }
}
