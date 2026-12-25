// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit

// Only read the elements the muxer needs to prove. Seek over clusters so
// the size of the picture and sound never determines memory use.
enum MatroskaChapters {
    private static let invalid = ArchiveError("The MKV chapter structure failed verification. The previous file is unchanged.")

    private struct Element {
        let id: UInt64
        let payload: Range<UInt64>
    }

    private struct Reader {
        let file: FileHandle

        func bytes(_ range: Range<UInt64>, limit: Int) throws -> Data {
            guard range.count <= limit else { throw invalid }
            try file.seek(toOffset:range.lowerBound)
            guard let data = try file.read(upToCount:range.count), data.count == range.count else { throw invalid }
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
                try visit(Element(id:id,payload:offset..<(offset+length)))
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

        func checkEdition(_ entry: Element, against markers: [MKVMarker]) throws {
            var uids = Set<UInt64>()
            var index = 0
            try elements(in:entry.payload) { field in
                switch field.id {
                case 0x45db: guard try uint(field) == 1 else { throw invalid }
                case 0x45dd, 0x45bd: guard try uint(field) == 0 else { throw invalid }
                case 0xb6:
                    guard index < markers.count else { throw invalid }
                    let expected = markers[index]
                    var uid: UInt64?, start: UInt64?, title: Data?
                    try elements(in:field.payload) { atom in
                        switch atom.id {
                        case 0x73c4:
                            guard uid == nil else { throw invalid }
                            uid = try uint(atom)
                        case 0x91:
                            guard start == nil else { throw invalid }
                            start = try uint(atom)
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
                       check: () throws -> Void = {}) throws {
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
                    try reader.checkEdition(child,against:markers)
                }
            }
        }
        if let pictures, attachments != (pictures.isEmpty ? 0 : 1) { throw invalid }
        let expected = markers.isEmpty ? 0 : 1
        guard segments == 1, chapters == expected, editions == expected else { throw invalid }
    }
}
