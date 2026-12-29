// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A checked three-part master with an interrupted middle, a cadence hold at
// 40 ms, a collision at 120 ms and a final 32 ms of sound without a picture.
// Reuse the recorder's silent input and gradient images. No devices or UI.
enum CutExportTests {
    // Check decoded pictures independently of the JSON map. The recorded
    // gradient has Y = (x+y+ms)%254 + 1. After 720 → 768 scaling, the small
    // patch at (192,80) averages (ms+10)%254, or 16 for a filled gap.
    private static func checkMovie(_ movie: URL, sources: [Int?], tools: MediaTools) throws {
        let report = try tools.text(tools.probe,["-v","error","-protocol_whitelist","file",
            "-show_entries","stream=codec_type,start_time,duration","-of","compact=p=0:nk=0",movie.path])
        let rows = report.split(separator:"\n").map { line in
            Dictionary(uniqueKeysWithValues:line.split(separator:"|").compactMap { pair -> (String,String)? in
                let values = pair.split(separator:"=")
                return values.count == 2 ? (String(values[0]),String(values[1])) : nil
            })
        }
        precondition(rows.count == 2 && Set(rows.compactMap { $0["codec_type"] }) == ["video","audio"])
        for track in rows {
            let start = Double(track["start_time"] ?? "") ?? .infinity
            let duration = Double(track["duration"] ?? "") ?? .infinity
            precondition(abs(start) < 0.0001 && abs(duration-Double(sources.count)*0.040) < 0.001)
        }
        let readings = try tools.text(tools.ffmpeg,MediaTools.base+["-protocol_whitelist","file","-i",movie.path,
            "-an","-vf","crop=4:4:192:80,signalstats,metadata=print:key=lavfi.signalstats.YAVG:file=-","-f","null","-"])
        let prefix = "lavfi.signalstats.YAVG="
        let luma = readings.split(separator:"\n").compactMap { line in
            line.hasPrefix(prefix) ? Double(line.dropFirst(prefix.count)) : nil
        }
        precondition(luma.count == sources.count*2)
        for (frame,measured) in luma.enumerated() {
            let expected = sources[frame/2].map { ($0+10)%254 } ?? 16
            precondition(abs(measured-Double(expected)) < 4,"Wrong picture at frame \(frame)")
        }
    }

    private static func fixture(_ tools: MediaTools, _ folder: URL) throws -> ArchiveSession {
        var session = ArchiveSession(profile:CaptureProfile())
        for (i,span) in [0..<320,320..<720,1000..<1432].enumerated() {
            let writer = try SegmentWriter(folder:folder,id:i+1,start:span.lowerBound)
            for ms in span {
                let picture = ms < 160 ? [20,61,101,140].contains(ms) : ms%40 == 0 && ms+40 <= span.upperBound
                for video in [false,true] where video ? picture : ms%8 == 0 {
                    let block = IncomingBlock(video:video,hostNS:UInt64(ms+(video ? 40 : 8))*1_000_000,
                                              payload:video ? RecorderTests.image(ms) : RecorderTests.quiet,intact:true)
                    try writer.write(TimestampedBlock(source:block,ms:ms))
                }
            }
            session.segments.append(try tools.finalize(writer.finish(),folder:folder))
        }
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = 1432
        try session.save(folder)
        precondition(session.finished && session.lengthMS == 1432)
        return session
    }

    static func mapping() throws {
        func cut(_ a: Int,_ b: Int) -> ReviewedCut { ReviewedCut(startMS:a,endMS:b,reason:"Timeline") }
        let full = try ReviewMap([],duration:92_000)
        let edited = try ReviewMap([cut(22_000,41_000)],duration:92_000)
        precondition(full.playback(from:200) == [200..<92_000])
        precondition(edited.duration == 73_000 && edited.sourceMS(at:45_000) == 64_000)
        precondition(edited.editedMS(at:64_000) == 45_000 && edited.editedMS(at:22_000) == nil)
        precondition(edited.sourceMS(at:22_000) == 41_000 && edited.sourceMS(at:73_000) == nil)
        precondition(edited.playback(from:21_960) == [21_960..<22_000,41_000..<92_000])
        precondition(edited.playback(from:32_000) == [41_000..<92_000])
        precondition(edited.retainedPoint(32_000) == 41_000)
        precondition(edited.editedMS(at:-1) == nil && edited.editedMS(at:92_000) == nil)
        precondition(edited.sourceMS(at:-1) == nil)
        for i in 0..<edited.duration {
            let time = edited.sourceMS(at:i)!
            precondition(time == (i < 22_000 ? i : i+19_000))
            precondition(edited.editedMS(at:time) == i)
        }
        let partial = try ReviewMap([cut(0,40),cut(400,480),cut(480,600)],duration:1_432)
        precondition(partial.duration == 1_200 && partial.sourceMS(at:360) == 600)
        precondition(partial.sourceMS(at:1_191) == 1_431 && partial.sourceMS(at:1_192) == nil)
        precondition(partial.retainedPoint(0) == 40)
        let tail = try ReviewMap([cut(1200,1432)],duration:1432)
        precondition(tail.duration == 1200 && tail.retainedPoint(1400) == 1160 && tail.playback(from:1200).isEmpty)
        print("PASS 92 s → 73 s, chapter 64 s → 45 s, source/edited round trip for every millisecond, adjacent cuts and partial tails.")
    }


    static func run(_ tools: MediaTools, root: URL) throws {
        try mapping()
        try longMap()
        let destination = root.appendingPathComponent("Cut test "+UUID().uuidString)
        try LocalStore.directory(destination)
        let source = destination.appendingPathComponent("Masters")
        try LocalStore.directory(source)
        let session = try fixture(tools,source)
        let before = try LocalStore.hash(source.appendingPathComponent(ArchiveSession.indexName))
        func cut(_ a: Int,_ b: Int) -> ReviewedCut {
            ReviewedCut(startMS:a,endMS:b,reason:"Reviewed interval \(a)")
        }
        let edits = [cut(0,40),cut(240,360),cut(360,400),cut(600,840),cut(1040,1120),cut(1360,1432)]
        let kept = try ReviewedCut.retainedMS(edits,duration:1432)
        let full = try ReviewedCut.retainedMS([],duration:1432)
        precondition(kept == 840 && full == 1440)
        func reject(_ action: () throws -> Void) {
            do { try action(); fatalError("Invalid reviewed cut accepted") }
            catch is ArchiveError { }
            catch { fatalError("Unexpected error \(error)") }
        }
        let chosen = MovieSelection(source,session:session,cuts:edits)
        let options = ReviewOptions(destination:destination)
        for invalid in [[cut(-40,120)], [cut(200,160)], [cut(80,80)], [cut(40,1431)],
                        [cut(0,1440)], [cut(0,Int.max)], [cut(41,160)], [cut(0,1432)],
                        [cut(80,240),cut(200,320)], [cut(120,160),cut(40,80)],
                        [cut(0,120),cut(120,1432)]] {
            var other = chosen
            other.cuts = invalid
            reject { _ = try ReviewJob().export(selections:[chosen,other],options:options) }
        }
        reject { _ = try ReviewedCut.retainedMS([cut(40,160)],duration:1432,range:ClipRange(start:80,end:400)) }
        reject { _ = try ReviewedCut.retainedMS([cut(80,440)],duration:1432,range:ClipRange(start:80,end:400)) }
        let directory = try FileManager.default.contentsOfDirectory(atPath:destination.path)
        precondition(directory == ["Masters"])
        print("PASS reviewed cuts validated before writing, including a bad second selection, ordering, PAL ticks, end limits and empty edits.")

        let movie = try ReviewJob().export(selections:[chosen],options:options)
        let log: ReviewLog = try LocalStore.load(movie.deletingPathExtension().appendingPathExtension("json"))
        let movieHash = try LocalStore.hash(movie)
        precondition(log.mp4SHA256 == movieHash && log.reviewedCuts == edits && log.sourceLengthMS == 1432)
        precondition(log.validMap && log.frames == kept/20 && log.removedTicks == 15)
        precondition(log.heldPictureMS == nil && log.droppedPictureMS == [120])
        precondition(log.blackFrames == 10 && log.silentSamples == 4*1920)
        precondition(CatalogStore.playbackLog(movie,for:session) == nil)
        let head = [61,140,160,200,400,440,480,520,560]
        let tail = [1000,1120,1160,1200,1240,1280,1320]
        let firstCopy: [Int?] = [nil] + head + [nil,nil,nil,nil] + tail
        try checkMovie(movie,sources:firstCopy,tools:tools)
        var target = 0
        for time in 0..<1432 {
            if edits.contains(where:{ $0.startMS <= time && time < $0.endMS }) {
                precondition(log.movieMS(at:time) == nil)
            } else {
                precondition(log.sourceMS(at:target) == time && log.movieMS(at:time) == target)
                target += 1
            }
        }
        precondition(target == kept && log.sourceMS(at:target) == nil)
        var corrupt = log
        corrupt.reviewedCuts = [cut(0,80)] + edits.dropFirst()
        precondition(!corrupt.validMap)
        corrupt = log
        corrupt.removedTicks = 0
        precondition(!corrupt.validMap)
        corrupt = log
        corrupt.sourceLengthMS = nil
        precondition(!corrupt.validMap)
        print("PASS reviewed MP4 and timing notes. \(kept) ms retained across 6 edits, adjacent cuts, gap overlap, no borrowed frame across a cut and no full-copy promotion.")

        let second = MovieSelection(source,session:session,range:ClipRange(start:80,end:640),cuts:[cut(240,400)])
        let family = try ReviewJob().export(selections:[chosen,second],
            options:ReviewOptions(audio:.stereo,gaps:.remove,destination:destination))
        let joined: FamilyMovieLog = try LocalStore.load(family.deletingPathExtension().appendingPathExtension("json"))
        precondition(joined.clips.count == 2 && joined.frames == 52)
        precondition(joined.clips[0].movie.removedTicks == 20 && joined.clips[0].movie.reviewedCuts == edits)
        precondition(joined.clips[1].startMS == 640 && joined.clips[1].movie.reviewedCuts == second.cuts)
        precondition(joined.source(at:0)?.time == 80 && joined.source(at:639)?.time == 1359)
        precondition(joined.source(at:640)?.time == 80 && joined.source(at:799)?.time == 239)
        precondition(joined.source(at:800)?.time == 400 && joined.source(at:1039)?.time == 639)
        precondition(joined.source(at:1040) == nil)
        try checkMovie(family,sources:head+tail+head+[600],tools:tools)

        // The entire first part lies inside the removal. Read its checked
        // index without decoding FFV1, retaining coverage and collision data.
        let short = MovieSelection(source,session:session,range:ClipRange(start:0,end:640),cuts:[cut(0,560)])
        let excerpt = try ReviewJob().export(selections:[short],options:options)
        let index: ReviewLog = try LocalStore.load(excerpt.deletingPathExtension().appendingPathExtension("json"))
        precondition(index.validMap && index.indexedCutParts == [1] && index.frames == 4)
        precondition(index.sourceMS(at:0) == 560 && index.droppedPictureMS == [120])
        precondition(index.spans.first?.black == false && index.spans.first?.missingSound == false)
        try checkMovie(excerpt,sources:[560,600],tools:tools)
        print("PASS 98 decoded pictures match source gradients and gap fills. Both tracks start at zero and end together. Fully cut parts use checked packet indices.")
        let gapOnly = MovieSelection(source,session:session,range:ClipRange(start:680,end:1040),
                                     cuts:[cut(680,720),cut(1000,1040)])
        reject { _ = try ReviewJob().export(selections:[chosen,gapOnly],options:options) }
        let remaining = try FileManager.default.contentsOfDirectory(atPath:destination.path)
        precondition(remaining.filter { $0.hasSuffix(".mp4") }.count == 3 && !remaining.contains { $0.contains(".partial.") })
        let after = try LocalStore.hash(source.appendingPathComponent(ArchiveSession.indexName))
        precondition(after == before)
        for part in session.segments {
            let paths = SegmentPaths(source,part)
            let video = try LocalStore.hash(paths.master), index = try LocalStore.hash(paths.journal)
            precondition(video == part.masterSHA256 && index == part.indexSHA256)
        }
        print("PASS stereo joined trims, no double cuts across lost packets, gap-only rejection, exact source times and unchanged masters, journals and manifest.")
    }

    // Three logical hours. Exercise the same source clock and compressed
    // sidecar as an export, without creating media for a long tape.
    private static func longMap() throws {
        let length = 3*3600*1000
        let cuts = stride(from:0,to:length,by:20_000).map {
            ReviewedCut(startMS:$0+7000,endMS:$0+17_000,reason:"Quiet idle signal")
        }
        let expected = try ReviewedCut.retainedMS(cuts,duration:length)
        var report = ReviewLog(session:UUID(),sourceTitle:"Test",masters:[],audio:ReviewOptions.Audio.mono.rawValue,
                               gaps:ReviewOptions.Gaps.maintain.rawValue,originMS:0)
        report.reviewedCuts = cuts
        report.sourceLengthMS = length
        for ms in stride(from:0,to:length,by:40) {
            report.add(start:ms,black:false,missing:0,remove:(7000..<17_000).contains(ms%20_000))
        }
        precondition(report.validMap && report.frames*20 == expected && expected == length/2)
        precondition(report.spans.count == 2*cuts.count+1 && cuts.count == 540)
        precondition(report.sourceMS(at:expected-3000) == length-3000 && report.movieMS(at:length-3001) == nil)
        precondition(report.sourceMS(at:expected-3001) == length-13_001)
        print("PASS three-hour synthetic timing map, 540 reviewed cuts and 270,000 PAL ticks.")
    }
}
