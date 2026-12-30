// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import ImageIO

// Matroska has file attachments but no chapter image element. The muxer
// writes a THUMBNAIL tag on each chapter that has an image. The tag is the
// attachment's public filename, never a project path or private identifier.
struct MKVPicture {
    let index: Int
    let size: Int
    let digest: SHA256.Digest
    var name: String { String(format:"chapter-%05d.png",index+1) }

    init(_ frame: TapeThumbnail, index: Int, stage: URL) throws {
        let png = NSMutableData()
        guard let image = frame.image,
              let destination = CGImageDestinationCreateWithData(png,"public.png" as CFString,1,nil) else {
            throw ArchiveError("Couldn’t prepare a chapter thumbnail.")
        }
        CGImageDestinationAddImage(destination,image,nil)
        guard CGImageDestinationFinalize(destination), png.length > 0, png.length <= 96*1024 else {
            throw ArchiveError("Couldn’t save a chapter thumbnail.")
        }
        self.index = index
        size = png.length
        digest = SHA256.hash(data:png as Data)
        try LocalStore.stage(png as Data,at:stage.appendingPathComponent(name))
    }
}

struct ChapterFrames {
    let starts: [Int]
    private var current = -1
    private var picks = [Int:(part:Int, packet:PacketInfo)]()

    init(_ request: MKVExport) { starts = request.markers.map { $0.startMS+request.origin } }

    // The contact sheet and the export aim for the same intact frame.
    static func target(_ start: Int) -> Int { start + 480 }

    static func usable(_ tile: TapeThumbnail) -> Bool {
        guard tile.rgb.count == 160*120*3 else { return false }
        var lit = 0, blue = 0
        for i in stride(from:0,to:tile.rgb.count,by:15) {
            let r = Int(tile.rgb[i]), g = Int(tile.rgb[i+1]), b = Int(tile.rgb[i+2])
            if 3*r+6*g+b > 235 { lit += 1 }
            if TapeScenes.bluePixel(r,g,b) { blue += 1 }
        }
        return lit > 380 && blue < 480
    }

    // A black leader is part of the opening. Look farther into that
    // chapter for its cover without moving the start or borrowing a picture
    // from the next chapter. Bound both the batch and the total requests.
    private static func opening(in span: Range<Int>, folder: URL, source: ArchiveSession,
                                tools: MediaTools, check: () throws -> Void) throws -> TapeThumbnail? {
        var next = span.lowerBound, count = 0
        for part in source.segments where part.videoFrames > 0 && part.endMS > next {
            try check()
            if part.startMS >= span.upperBound || count >= 128 { break }
            let rows = try PacketInfo.checkedRows(SegmentPaths(folder,part).journal,part:part)
            var batch = [PacketInfo]()
            for packet in rows where packet.video && packet.complete && span.contains(packet.sessionMS) {
                guard packet.sessionMS >= next else { continue }
                batch.append(packet)
                count += 1
                let stride = count <= 64 ? 480 : max(1_000,(span.count-30_000)/64)
                next = max(next+stride,packet.sessionMS+stride-40)
                if batch.count == 64 {
                    let frames = try TapeScanner.pictures(batch,in:part,folder:folder,tools:tools,check:check)
                    if let cover = frames.first(where:usable) { return cover }
                    batch.removeAll(keepingCapacity:true)
                }
                if count == 128 { break }
            }
            if !batch.isEmpty {
                let frames = try TapeScanner.pictures(batch,in:part,folder:folder,tools:tools,check:check)
                if let cover = frames.first(where:usable) { return cover }
            }
        }
        return nil
    }

    // Consume the same checked video packets used for preflight. Stay inside
    // this chapter even for adjacent markers, dropouts and part boundaries.
    mutating func consider(_ packet: PacketInfo, part: Int) {
        guard packet.video && packet.complete && !starts.isEmpty else { return }
        while current+1 < starts.count && starts[current+1] <= packet.sessionMS { current += 1 }
        guard current >= 0 else { return }
        let target = Self.target(starts[current])
        if let prior = picks[current], abs(prior.packet.sessionMS-target) <= abs(packet.sessionMS-target) { return }
        picks[current] = (part,packet)
    }

    private init(at start: Int) { starts = [start] }

    // For one visible card, stop reading indexes once no later part can
    // improve the choice. Never jump across the following chapter.
    static func preview(in span: Range<Int>, folder: URL, session: ArchiveSession,
                        check: () throws -> Void) throws -> TapeThumbnail? {
        guard !span.isEmpty else { return nil }
        let source = try TapeScanner.verifiedSource(folder,session,check:check)
        var selection = Self(at:span.lowerBound)
        let goal = target(span.lowerBound)
        for part in source.segments where part.videoFrames > 0 && part.endMS > span.lowerBound {
            try check()
            if part.startMS >= span.upperBound { break }
            if let best = selection.picks[0], part.startMS >= goal + abs(best.packet.sessionMS-goal) { break }
            let rows = try PacketInfo.checkedRows(SegmentPaths(folder,part).journal,part:part)
            for packet in rows where span.contains(packet.sessionMS) { selection.consider(packet,part:part.id) }
        }
        guard let best = selection.picks[0], let part = source.segments.first(where:{ $0.id == best.part }) else { return nil }
        try check()
        let tools = try MediaTools.locate()
        let picture = try TapeScanner.pictures([best.packet],in:part,folder:folder,tools:tools,check:check).first
        if span.lowerBound == source.segments.first?.startMS, let picture, !usable(picture) {
            return try opening(in:span,folder:folder,source:source,tools:tools,check:check)
        }
        return picture
    }

    func write(_ source: ArchiveSession, folder: URL, stage: URL, tools: MediaTools,
               check: () throws -> Void, progress: (Int) -> Void) throws -> [MKVPicture] {
        let groups = Dictionary(grouping:picks.sorted { $0.key < $1.key },by:{ $0.value.part })
        var pictures = [MKVPicture]()
        for part in source.segments {
            guard let indices = groups[part.id] else { continue }
            for start in stride(from:0,to:indices.count,by:64) {
                try check()
                let batch = indices[start..<min(start+64,indices.count)]
                let frames = try TapeScanner.pictures(batch.map { $0.value.packet },in:part,folder:folder,tools:tools,check:check)
                guard frames.count == batch.count else { throw ArchiveError("Check chapter pictures in " + part.stem + ".") }
                for (pick,picture) in zip(batch,frames) {
                    try check()
                    var cover = picture
                    if pick.key == 0, !Self.usable(picture) {
                        let end = starts.count > 1 ? starts[1] : source.lengthMS
                        guard let frame = try Self.opening(in:starts[0]..<end,folder:folder,source:source,
                                                           tools:tools,check:check) else { continue }
                        cover = frame
                    }
                    pictures.append(try MKVPicture(cover,index:pick.key,stage:stage))
                    progress(pictures.count)
                }
            }
        }
        return pictures
    }
}
