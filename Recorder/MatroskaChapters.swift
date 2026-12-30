// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import Darwin

// Only read the elements the muxer needs to prove. Seek over clusters so
// the size of the picture and sound never determines memory use.
enum MatroskaChapters {
    private static let invalid = ArchiveError("The MKV chapter structure failed verification. The previous file is unchanged.")

    private struct Element {
        let id: UInt64
        let start: UInt64
        let payload: Range<UInt64>
    }

    private struct Reader {
        let file: FileHandle

        func bytes(_ range: Range<UInt64>, limit: Int) throws -> Data {
            guard range.count <= limit else { throw invalid }
            // Reading a long capture visits millions of small block headers.
            // Avoid moving a shared file offset or keeping Foundation read
            // buffers alive for the lifetime of the export worker.
            var data = Data(count:range.count)
            try data.withUnsafeMutableBytes { region in
                var i = 0
                while i < region.count {
                    let count = pread(file.fileDescriptor,region.baseAddress!.advanced(by:i),region.count-i,
                                      off_t(range.lowerBound)+off_t(i))
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw invalid }
                    i += count
                }
            }
            return data
        }

        func elements(in region: Range<UInt64>, _ visit: (Element) throws -> Void) throws {
            var offset = region.lowerBound
            while offset < region.upperBound {
                let header = try bytes(offset..<min(region.upperBound,offset+12),limit:12)
                var cursor = 0
                func vint(id: Bool) throws -> UInt64 {
                    guard cursor < header.count else { throw invalid }
                    let lead = header[cursor], width = lead.leadingZeroBitCount + 1
                    guard width <= (id ? 4 : 8), width <= header.count-cursor else { throw invalid }
                    var result = UInt64(id ? lead : lead & (0xff >> width))
                    for i in 1..<width { result = result << 8 | UInt64(header[cursor+i]) }
                    cursor += width
                    // A completed, seekable FFmpeg file has known sizes.
                    if !id && result == (1 << (7*width))-1 { throw invalid }
                    return result
                }
                let id = try vint(id:true), length = try vint(id:false)
                offset += UInt64(cursor)
                guard length <= region.upperBound-offset else { throw invalid }
                try visit(Element(id:id,start:offset-UInt64(cursor),payload:offset..<(offset+length)))
                offset += length
            }
        }

        func uint(_ value: Element) throws -> UInt64 {
            try bytes(value.payload,limit:8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        }

        func checkPictures(_ element: Element, against pictures: [MKVPicture], check: () throws -> Void) throws {
            var uids = Set<UInt64>()
            var index = 0
            try elements(in:element.payload) { file in
                guard file.id == 0x61a7 else { return }
                try check()
                guard index < pictures.count else { throw invalid }
                let picture = pictures[index]
                var uid: UInt64?, name: Data?, mime: Data?, data: Data?
                try elements(in:file.payload) { field in
                    switch field.id {
                    case 0x46ae: uid = try uint(field)
                    case 0x466e: name = try bytes(field.payload,limit:64)
                    case 0x4660: mime = try bytes(field.payload,limit:32)
                    case 0x465c: data = try bytes(field.payload,limit:picture.size)
                    default: break
                    }
                }
                guard let uid, uid > 0, uids.insert(uid).inserted, name == Data(picture.name.utf8),
                      mime == Data("image/png".utf8), let data, SHA256.hash(data:data) == picture.digest else {
                    throw ArchiveError("An embedded chapter picture changed during export.")
                }
                index += 1
            }
            guard index == pictures.count else { throw invalid }
        }

        func checkEdition(_ entry: Element, against markers: [MKVMarker], duration: Int?) throws {
            var uids = Set<UInt64>()
            var index = 0
            try elements(in:entry.payload) { field in
                switch field.id {
                case 0x45db: guard try uint(field) == 1 else { throw invalid }
                case 0x45dd, 0x45bd: guard try uint(field) == 0 else { throw invalid }
                case 0xb6:
                    guard index < markers.count else { throw invalid }
                    let expected = markers[index]
                    var uid: UInt64?, start: UInt64?, end: UInt64?, title: Data?
                    try elements(in:field.payload) { atom in
                        switch atom.id {
                        case 0x73c4:
                            guard uid == nil else { throw invalid }
                            uid = try uint(atom)
                        case 0x91:
                            guard start == nil else { throw invalid }
                            start = try uint(atom)
                        case 0x92:
                            guard end == nil else { throw invalid }
                            end = try uint(atom)
                        case 0x80:
                            guard title == nil else { throw invalid }
                            try elements(in:atom.payload) { text in
                                if text.id == 0x85 {
                                    guard title == nil else { throw invalid }
                                    title = try bytes(text.payload,limit:ApprovedChapter.maximumTitleBytes)
                                }
                            }
                        case 0xb6, 0x6e67, 0x6ebc, 0x6955: throw invalid
                        default: break
                        }
                    }
                    if let duration {
                        let until = index+1 == markers.count ? duration : markers[index+1].startMS
                        guard end == UInt64(until)*1_000_000 else { throw invalid }
                    }
                    guard let uid, uid > 0, uids.insert(uid).inserted,
                          start == UInt64(expected.startMS)*1_000_000, title == Data(expected.title.utf8) else { throw invalid }
                    index += 1
                default: break
                }
            }
            guard index == markers.count else { throw invalid }
        }
    }

    static func verify(_ movie: URL, markers: [MKVMarker], pictures: [MKVPicture]? = nil,
                       duration: Int? = nil, check: () throws -> Void = {}) throws {
        let file = try FileHandle(forReadingFrom:movie)
        defer { try? file.close() }
        let reader = Reader(file:file)
        var segments = 0, chapters = 0, editions = 0, attachments = 0
        try reader.elements(in:0..<(try file.seekToEnd())) { top in
            guard top.id == 0x18538067 else { return }
            segments += 1
            try reader.elements(in:top.payload) { element in
                try check()
                if element.id == 0x1941a469, let pictures {
                    attachments += 1
                    try reader.checkPictures(element,against:pictures,check:check)
                }
                guard element.id == 0x1043a770 else { return }
                chapters += 1
                try reader.elements(in:element.payload) { child in
                    guard child.id == 0x45b9 else { return }
                    editions += 1
                    try reader.checkEdition(child,against:markers,duration:duration)
                }
            }
        }
        if let pictures, attachments != (pictures.isEmpty ? 0 : 1) { throw invalid }
        let expected = markers.isEmpty ? 0 : 1
        guard segments == 1, chapters == expected, editions == expected else { throw invalid }
    }
}

// The recorder and the stream-copy muxer use one un-laced SimpleBlock
// per packet, with a one-byte track number (RFC 9559 §10.2). Never treat
// a raw spool offset, a timestamp or a guessed byte sequence as a block.
extension MatroskaChapters {
    static func packets(_ file: FileHandle, checkSeeks: Bool, check: () throws -> Void,
                        visit: (Bool,Range<UInt64>) throws -> Void) throws {
        let reader = Reader(file:file)
        let unsupported = ArchiveError("The MKV has an unsupported packet layout or seek index. Keep the original recording.")
        var segments = 0, frames = 0, cues = 0
        // Compare the entire cue list to the keyframes in order. Streaming
        // the two lists avoids retaining a seek table for a long tape.
        var expected = SHA256(), actual = SHA256()
        func record(_ hash: inout SHA256, _ time: UInt64, _ cluster: UInt64, _ relative: UInt64) {
            for n in [time,cluster,relative] { withUnsafeBytes(of:n.bigEndian) { hash.update(bufferPointer:$0) } }
        }
        try reader.elements(in:0..<(try file.seekToEnd())) { top in
            guard top.id == 0x18538067 else { return }
            segments += 1
            try reader.elements(in:top.payload) { element in
                try check()
                if checkSeeks && element.id == 0x1c53bb6b {
                    try reader.elements(in:element.payload) { point in
                        guard point.id == 0xbb else { return }
                        try check()
                        var time: UInt64?, cluster: UInt64?, relative: UInt64?, track: UInt64?
                        try reader.elements(in:point.payload) { item in
                            if item.id == 0xb3 { time = try reader.uint(item) }
                            if item.id == 0xb7 {
                                try reader.elements(in:item.payload) { entry in
                                    switch entry.id {
                                    case 0xf7: track = try reader.uint(entry)
                                    case 0xf1: cluster = try reader.uint(entry)
                                    case 0xf0: relative = try reader.uint(entry)
                                    default: break
                                    }
                                }
                            }
                        }
                        guard track == 1, let time, let cluster, let relative else { throw unsupported }
                        record(&actual,time,cluster,relative)
                        cues += 1
                    }
                }
                guard element.id == 0x1f43b675 else { return }
                var timestamp: UInt64?
                try reader.elements(in:element.payload) { block in
                    switch block.id {
                    case 0xe7: timestamp = try reader.uint(block)
                    case 0xbf,0xec: break
                    case 0xa3:
                        try check()
                        let base = block.payload.lowerBound
                        guard block.payload.count > 4, let timestamp, timestamp <= ArchiveSession.times.upperBound else {
                            throw unsupported
                        }
                        let head = try reader.bytes(base..<(base+4),limit:4)
                        guard head[0] == 0x81 || head[0] == 0x82, head[3] & 0x06 == 0 else { throw unsupported }
                        let video = head[0] == 0x81
                        if checkSeeks, video, head[3] & 0x80 != 0 {
                            let relative = Int16(bitPattern:UInt16(head[1]) << 8 | UInt16(head[2]))
                            guard let ms = UInt64(exactly:Int64(timestamp)+Int64(relative)) else { throw unsupported }
                            record(&expected,ms,element.start-top.payload.lowerBound,block.start-element.payload.lowerBound)
                            frames += 1
                        }
                        try visit(video,(base+4)..<block.payload.upperBound)
                    default: throw unsupported
                    }
                }
            }
        }
        guard segments == 1, !checkSeeks || (frames > 0 && cues == frames && expected.finalize() == actual.finalize()) else {
            throw unsupported
        }
    }
}
