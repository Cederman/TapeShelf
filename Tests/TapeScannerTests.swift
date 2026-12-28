// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum TapeScannerTests {
    private struct Cancelled: Error {}

    // Grayscale levels identify the original packet. One red picture also
    // checks channel order, including after a seek across parts.
    private static func picture(_ ms: Int) -> Data {
        var image = Data(repeating: 128, count: PALTransport.videoSize)
        let level = UInt8(25 + (ms / 7) % 195)
        image.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            if ms == 1_503 {
                for i in stride(from: 0, to: bytes.count, by: 4) {
                    bytes[i] = 90
                    bytes[i+1] = 81
                    bytes[i+2] = 240
                    bytes[i+3] = 81
                }
            } else {
                for i in stride(from: 1, to: bytes.count, by: 2) { bytes[i] = level }
            }
        }
        return image
    }

    private static func fixture(_ folder: URL) throws -> ArchiveSession {
        let tools = try MediaTools.locate()
        var session = ArchiveSession(profile: CaptureProfile())
        let times = [[41, 421, 460, 520, 1_480],
                     [1_503, 1_950, 2_500, 3_500, 4_003, 4_498, 4_542, 5_501],
                     Array(stride(from: 8_500, through: 22_500, by: 1_000))]
        let damaged = Set([421, 2_500, 4_498])
        for (i, stamps) in times.enumerated() {
            let writer = try SegmentWriter(folder: folder, id: i+1, start: [0, 1_490, 8_060][i])
            for ms in stamps {
                let source = IncomingBlock(video: true, hostNS: UInt64(ms + 40) * 1_000_000,
                                           payload: picture(ms), intact: !damaged.contains(ms))
                try writer.write(TimestampedBlock(source: source, ms: ms))
            }
            session.segments.append(try tools.finalize(writer.finish(), folder: folder))
        }
        session.closed = Date()
        session.incomingMS = session.lengthMS
        session.state = "Verified"
        try session.save(folder)
        return session
    }

    private static func checkPicture(_ pixels: [UInt8], _ ms: Int, _ size: Int) {
        precondition(pixels.count == size)
        if ms == 1_503 {
            precondition(pixels[0] > 245 && pixels[1] < 8 && pixels[2] < 8)
            return
        }
        let expected = Double(25 + (ms / 7) % 195 - 16) * 255 / 219
        for point in [0, size / 2, size - 1] {
            precondition(abs(Double(pixels[point]) - expected) < 5, "Incorrect source picture at \(ms) ms.")
        }
    }

    static func run() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Scan " + UUID().uuidString)
        try LocalStore.directory(dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = try fixture(dir)
        let before = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        var updates = [Double]()
        var frames = [SceneFrame]()
        let thumbnails = try TapeScanner.scan(folder:dir,session:source,check:{},
                                              receive:{ frames.append($0) },progress:{ updates.append($0) })
        let expected = [520, 1_503, 3_500, 4_542, 5_501] + Array(stride(from: 8_500, through: 22_500, by: 1_000))
        precondition(frames.map(\.atMS) == expected)
        precondition(thumbnails.count == 16)
        let tiles = thumbnails.map(\.atMS)
        precondition(Set(tiles).count == 16 && tiles == tiles.sorted() && Set(tiles).isSubset(of: expected))
        precondition(updates.first == 0 && updates.last == 1 && updates == updates.sorted())
        for frame in frames { checkPicture(frame.rgb, frame.atMS, 48 * 36 * 3) }
        for tile in thumbnails { checkPicture(tile.rgb, tile.atMS, 160 * 120 * 3) }

        let boundary = try TapeScanner.preview(folder: dir, session: source,
            atMS: [1_502, 1_503, 1_507, 1_543, 2_500, 4_499, 4_542, 7_000, Int.min, Int.max], check: {})
        precondition(boundary.map(\.atMS) == [1_480, 1_503, 4_542])
        let late = try TapeScanner.preview(folder: dir, session: source, atMS: [22_539, 21_515, 22_540], check: {})
        precondition(late.map(\.atMS) == [21_500, 22_500])
        for tile in boundary + late { checkPicture(tile.rgb, tile.atMS, 160 * 120 * 3) }
        // A raw packet can begin a few milliseconds after its PAL tick.
        // Never show the previous picture or fill a damaged or absent tick.
        let grid = try TapeScanner.preview(folder:dir,session:source,atMS:[40,400,1_480,1_520,2_480,4_480,4_520,4_560,7_000],
                                           playbackClock:true,check:{})
        precondition(grid.map(\.atMS) == [40,1_480,1_520,4_560])
        for (frame,ms) in zip(grid,[41,1_480,1_503,4_542]) { checkPicture(frame.rgb,ms,160*120*3) }
        let pair = try TapeScanner.preview(folder:dir,session:source,atMS:[1_519,1_520,1_553,1_560],
                                           playbackClock:true,check:{})
        precondition(pair.map(\.atMS) == [1_519,1_520,1_553])
        for (frame,ms) in zip(pair,[1_480,1_503,1_503]) { checkPicture(frame.rgb,ms,160*120*3) }
        precondition(!ChapterFrames.usable(TapeThumbnail(atMS:0,rgb:[UInt8](repeating:0,count:160*120*3))))
        precondition(ChapterFrames.usable(boundary[0]))

        // A missing frame at +480 ms, a part boundary, a short chapter
        // with no intact frame and a long dropout before the next picture.
        for (span,expectedMS) in [(0..<490,460),(1_020..<1_600,1_503),(2_500..<3_500,nil),(6_000..<9_000,8_500)] {
            let frame = try ChapterFrames.preview(in:span,folder:dir,session:source,check:{})
            precondition(frame?.atMS == expectedMS)
        }
        print("PASS chapter pictures across part boundaries, short intervals and missing frames.")

        var checks = 0
        do {
            _ = try TapeScanner.chapters(folder:dir,session:source,check:{
                checks += 1
                if checks == 2 { throw Cancelled() }
            },progress:{ _ in preconditionFailure("Started decoding after cancelling the log read.") })
            preconditionFailure("The optional log read swallowed cancellation.")
        } catch is Cancelled {}
        // Cancel after the first actual picture has crossed the pipe.
        var cancel = false
        do {
            _ = try TapeScanner.scan(folder: dir, session: source, check: { if cancel { throw Cancelled() } },
                                     receive: { _ in cancel = true }, progress: { _ in })
            preconditionFailure("The scan ignored cancellation.")
        } catch is Cancelled {}
        cancel = false
        do {
            _ = try TapeScanner.chapters(folder:dir,session:source,check:{ if cancel { throw Cancelled() } },
                                         progress:{ if $0 > 0.1 { cancel = true } })
            preconditionFailure("The field scan ignored cancellation.")
        } catch is Cancelled {}
        let after = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        precondition(before == after)
        for part in source.segments {
            let paths = SegmentPaths(dir, part)
            let hash = try LocalStore.hash(paths.master)
            precondition(hash == part.masterSHA256)
            _ = try PacketInfo.checkedRows(paths.journal, part: part)
        }

        func reject(_ invalid: ArchiveSession) throws {
            do {
                _ = try TapeScanner.scan(folder:dir,session:invalid,check:{},receive:{_ in},progress:{_ in})
                preconditionFailure("The scanner accepted a changed or unreadable source.")
            } catch is ArchiveError {}
        }
        var invalid = source
        invalid.id = UUID()
        try reject(invalid)
        let paths = SegmentPaths(dir, source.segments[0])
        let journal = try Data(contentsOf: paths.journal)
        try (journal + Data([0])).write(to: paths.journal)
        try reject(source)
        try journal.write(to: paths.journal)
        let saved = dir.appendingPathComponent("original.mkv")
        try FileManager.default.moveItem(at: paths.master, to: saved)
        try FileManager.default.createSymbolicLink(at: paths.master, withDestinationURL: saved)
        try reject(source)
        // A preview reads only the original part which covers the requested
        // time. An unrelated first part must never be opened for this seek.
        let last = try TapeScanner.preview(folder: dir, session: source, atMS: [22_501], check: {})
        precondition(last.map(\.atMS) == [22_500])
        try FileManager.default.removeItem(at: paths.master)
        try Data([0,1,2,3]).write(to: paths.master)
        try reject(source)
        invalid = source
        invalid.segments[0].masterSHA256 = try LocalStore.hash(paths.master)
        try invalid.save(dir)
        try reject(invalid) // Decoder exits without a picture, even with a matching file checksum.
        print("PASS original FFV1 pictures, source clock, gaps, cancellation and integrity checks")
    }
}
