// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

struct ReviewOptions: Equatable, Sendable {
    enum Audio: String, CaseIterable, Sendable {
        case mono = "White input · mono"
        case stereo = "Both inputs · stereo"
    }
    enum Gaps: String, CaseIterable, Sendable {
        case maintain = "Keep elapsed time"
        case remove = "Cut missing sections"
    }
    enum Shape: String, CaseIterable, Sendable {
        case standard = "4∶3", wide = "16∶9"
        var width: Int { self == .wide ? 1024 : 768 }
    }
    enum Field: String, CaseIterable, Sendable {
        case top = "Top field first", bottom = "Bottom field first"
        var filter: String { self == .top ? "tff" : "bff" }
    }
    static let minimumFree: Int64 = 500_000_000
    var audio = Audio.mono
    var gaps = Gaps.maintain
    var shape = Shape.standard
    var field = Field.top
    var destination: URL?
    var fromMS = 0
    var untilMS: Int?

    // Keep storage samples and the final encode on the same quality settings.
    var mp4Encoding: [String] {
        let filter = "bwdif=mode=send_field:parity=\(field.filter):deint=all,scale=\(shape.width):576:flags=lanczos,setsar=1,format=yuv420p"
        var args = ["-map","0:v:0","-map","0:a:0",
            "-vf",filter,"-fps_mode:v","passthrough","-enc_time_base:v","1/50","-c:v","libx264",
            "-threads:v","4","-preset","veryfast","-crf","17","-color_range","tv","-colorspace","bt470bg"]
        if audio == .mono { args += ["-af","pan=mono|c0=c0"] }
        args += ["-c:a","aac","-b:a",audio == .mono ? "192k" : "256k"]
        return args
    }
}

struct ReviewSpan: Codable {
    var sourceStart: Int
    var sourceEnd: Int
    var movieStart: Int
    var movieEnd: Int
    var black: Bool
    var missingSound: Bool
    var removed: Bool
}

// A human-confirmed exclusion on the original recording clock. Edits are
// half-open, in source order. A partial final PAL tick goes with its sound.
struct ReviewedCut: Codable, Equatable, Sendable {
    let startMS: Int
    let endMS: Int
    let reason: String

    fileprivate var gridEnd: Int { (endMS+39)/40*40 }

    // Same 40 ms grid as ReviewTimeline. Separate removal of missing track
    // pairs may shorten the result further. No frames have been decoded yet.
    static func retainedMS(_ cuts: [Self], duration: Int, range: ClipRange = ClipRange()) throws -> Int {
        let selection = try range.checked(duration)
        var kept = ((selection.upperBound+39)/40 - selection.lowerBound/40)*40
        var previous = selection.lowerBound
        for cut in cuts {
            guard cut.startMS >= previous, cut.startMS < cut.endMS, cut.endMS <= selection.upperBound else {
                throw ArchiveError("Keep each cut inside the clip range, in order and without overlaps.")
            }
            guard cut.startMS % 40 == 0, cut.endMS % 40 == 0 || cut.endMS == duration else {
                throw ArchiveError("Align each cut to a 40 ms PAL frame or the end of the recording.")
            }
            kept -= cut.gridEnd-cut.startMS
            previous = cut.endMS
        }
        guard kept > 0 else { throw ArchiveError("Keep at least one frame in this clip.") }
        return kept
    }
}

// A user's approved position on the original recording clock. A moved
// suggestion keeps its old time for provenance, never for seeking.
struct ApprovedChapter: Identifiable, Codable, Equatable, Sendable {
    var id: UUID = UUID()
    var atMS: Int
    var title: String
    var suggestedMS: Int? = nil
    // Older projects can link a hand-written chapter to a suggestion.
    // Only chapters we know are untouched belong to the removable batch.
    var automatic: Bool? = nil
    var isAutomatic: Bool { automatic == true && suggestedMS == atMS }
    var numbered: Bool? = nil
    var evidence: ChapterEvidence? = nil

    // Older automatic entries used generated names. Without that explicit
    // provenance even a title like “Chapter 2” belongs to the viewer.
    var generated: Bool {
        if let numbered { return numbered }
        return isAutomatic && title.hasPrefix("Chapter ") && Int(title.dropFirst(8)) != nil
    }

    static let openingTitle = "Chapter 1"
    static func numbered(_ saved: [Self], origin: Int) -> [Self] {
        var sorted = saved.sorted { $0.atMS < $1.atMS }
        let first = sorted.first?.atMS == origin ? 1 : 2
        for i in sorted.indices where sorted[i].generated {
            sorted[i].title = "Chapter \(i+first)"
        }
        return sorted
    }

    // Keep both the QuickTime chapter track and MP4's compact chpl table
    // representable. The latter has byte-sized counts and title lengths.
    static let maximumCount = 255
    static let maximumTitleBytes = 255

    static func normalizedTitle(_ title: String) throws -> String {
        guard title.utf8.count <= 2_048, !title.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control || $0.properties.isBidiControl ||
            CharacterSet.newlines.contains($0)
        }) else { throw ArchiveError("Use a single line of plain text for each chapter.") }
        let value = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .precomposedStringWithCanonicalMapping
        guard value.unicodeScalars.contains(where: {
            !$0.properties.isWhitespace && !$0.properties.isDefaultIgnorableCodePoint &&
            $0.properties.generalCategory != .format && $0.properties.generalCategory != .nonspacingMark
        }) else { throw ArchiveError("Give each chapter a visible title.") }
        guard value.utf8.count <= maximumTitleBytes else {
            throw ArchiveError("Shorten the chapter title to fit the MP4 limit of 255 UTF-8 bytes.")
        }
        // The metadata demuxer continues a line ending in a backslash
        // even when the backslash itself is escaped. Never absorb a cue.
        guard value.utf8.last != 0x5C else {
            throw ArchiveError("Remove the backslash at the end of the chapter title.")
        }
        return value
    }
}

struct MovieChapter: Codable, Equatable, Sendable {
    var source: ApprovedChapter
    var movieMS: Int

    // Compute the muxer's chapter positions before opening the encoder.
    // Only the elapsed-time mode has a knowable output grid at this point.
    // ReviewLog independently checks the positions against emitted ticks.
    static func mapped(_ chapters: [ApprovedChapter], duration: Int,
                       range: ClipRange = ClipRange(), cuts: [ReviewedCut] = [], forMP4: Bool = true) throws -> [Self] {
        guard !chapters.isEmpty else { return [] }
        guard !forMP4 || chapters.count <= ApprovedChapter.maximumCount else {
            throw ArchiveError("Keep at most 255 chapters in one MP4.")
        }
        let source = try range.checked(duration)
        // The uncut MKV and the project can keep source timestamps to
        // the millisecond. MP4 and its cut list still require PAL frames.
        let pal = forMP4 || !cuts.isEmpty
        let timeline = pal ? try ReviewMap(cuts,duration:duration,range:range) : nil
        let length = timeline?.duration ?? source.count
        var ids = Set<UUID>(), suggestions = Set<Int>()
        var result = [Self]()
        for var chapter in chapters.sorted(by: { $0.atMS < $1.atMS }) {
            guard source.contains(chapter.atMS) else { throw ArchiveError("Place each chapter inside the selected clip.") }
            guard !pal || chapter.atMS % 40 == 0 else {
                throw ArchiveError("Place each chapter on a 40 ms frame inside the selected clip.")
            }
            if let original = chapter.suggestedMS {
                guard (0..<duration).contains(original), !pal || original % 40 == 0,
                      suggestions.insert(original).inserted else {
                    throw ArchiveError("Check the original chapter suggestions for duplicate or invalid times.")
                }
            }
            let output: Int
            if let timeline {
                guard let at = timeline.editedMS(at:chapter.atMS) else {
                    throw ArchiveError("Move the chapter out of the selected cut or keep that part of the recording.")
                }
                output = at
            } else { output = chapter.atMS-source.lowerBound }
            guard ids.insert(chapter.id).inserted, output > (result.last?.movieMS ?? -1), output < length else {
                throw ArchiveError("Give each chapter its own position in the exported movie.")
            }
            chapter.title = try ApprovedChapter.normalizedTitle(chapter.title)
            result.append(Self(source: chapter, movieMS: output))
        }
        guard !forMP4 || result.count < ApprovedChapter.maximumCount || result.first?.movieMS == 0 else {
            throw ArchiveError("Leave room for the opening chapter or start the first chapter at the beginning.")
        }
        return result
    }
}

// An MP4 chapter track starts at zero. Explicitly fill any lead-in instead
// of allowing the muxer to move the user's first chapter back to zero.
struct ChapterTrack {
    let entries: [MovieChapter]
    let duration: Int
    var opening: String? { entries.first?.movieMS == 0 || entries.isEmpty ? nil : ApprovedChapter.openingTitle }
    var sections: [(start: Int, end: Int, title: String)] {
        var items = entries.map { ($0.movieMS, $0.source.title) }
        if let opening { items.insert((0,opening), at: 0) }
        return items.indices.map { i in
            (items[i].0, i+1 < items.count ? items[i+1].0 : duration, items[i].1)
        }
    }
    var metadata: Data { Self.metadata(sections) }

    static func metadata(_ sections: [(start:Int,end:Int,title:String)], pictures: [Int:String] = [:]) -> Data {
        var file = ";FFMETADATA1\n"
        for (index,chapter) in sections.enumerated() {
            file += "[CHAPTER]\nTIMEBASE=1/1000\nSTART=\(chapter.start)\nEND=\(chapter.end)\ntitle="
            // Escaping scalars also handles a delimiter followed by a
            // combining mark. Line breaks and controls were rejected above.
            for scalar in chapter.title.unicodeScalars {
                switch scalar {
                case "\\", ";", "#", "=": file += "\\"
                default: break
                }
                file.unicodeScalars.append(scalar)
            }
            file += "\n"
            if let picture = pictures[index] { file += "THUMBNAIL=\(picture)\n" }
        }
        return Data(file.utf8)
    }

    func verify(_ movie: URL, tools: MediaTools) throws {
        struct Probe: Decodable {
            struct Chapter: Decodable {
                struct Tags: Decodable { let title: String }
                let start, end: Int
                let time_base: String
                let tags: Tags
            }
            let chapters: [Chapter]
        }
        let json = try tools.text(tools.probe, ["-v","error","-protocol_whitelist","file",
            "-show_entries","chapter=start,end,time_base:chapter_tags=title","-of","json",movie.path])
        let expected = sections
        guard let actual = try? JSONDecoder().decode(Probe.self, from: Data(json.utf8)).chapters,
              actual.count == expected.count, zip(actual,expected).allSatisfy({ stored, planned in
                  stored.time_base == "1/1000" && stored.start == planned.start && stored.end == planned.end &&
                  stored.tags.title.utf8.elementsEqual(planned.title.utf8)
              }) else { throw ArchiveError("The MP4 chapter names or positions could not be verified.") }
    }
}

struct ReviewLog: Codable {
    var session: UUID
    var sourceTitle: String
    var masters: [String]
    var audio: String
    var gaps: String
    var originMS: Int
    var reviewedCuts: [ReviewedCut]?
    var sourceLengthMS: Int?
    var chapters: [MovieChapter]?
    var openingChapterTitle: String?
    // Hashes and packet journals checked, but no retained samples to decode.
    var indexedCutParts: [Int]?
    var frames = 0
    var droppedVideo = 0
    // Source times on the 40 ms derivative grid. Only close, intact 41 ms
    // neighbours can qualify for a cadence hold. Never bridge missing video.
    var heldPictureMS: [Int]?
    var droppedPictureMS: [Int]?
    var silentSamples = 0
    var removedTicks = 0
    var blackFrames = 0
    var spans = [ReviewSpan]()
    var width: Int?
    var field: String?
    var mp4SHA256: String?
    var timing = "Times in milliseconds. Review at 50p from 25i, top field first assumed. Frame-grid edits use 40 ms intervals. PCM is aligned to the recorded packet timeline. A gap is an estimate based on available packets."

    // Validate the sidecar independently of the exporter. A span may combine
    // adjacent cuts or split one at a lost packet. Walk both lists once.
    func validEdits(through end: Int) -> Bool {
        if chapters != nil || openingChapterTitle != nil {
            guard let chapters, !chapters.isEmpty, chapters.count <= ApprovedChapter.maximumCount,
                  let duration = sourceLengthMS, ArchiveSession.times.contains(duration), end <= (duration+39)/40*40,
                  gaps == ReviewOptions.Gaps.maintain.rawValue else { return false }
            let range = ClipRange(start: originMS, end: min(end,duration))
            guard let plan = try? MovieChapter.mapped(chapters.map(\.source), duration: duration,
                                                      range: range, cuts: reviewedCuts ?? []),
                  plan == chapters,
                  openingChapterTitle == ChapterTrack(entries: plan, duration: frames*20).opening ||
                    (openingChapterTitle == "Opening" && plan.first?.movieMS != 0),
                  let length = try? ReviewedCut.retainedMS(reviewedCuts ?? [], duration: duration, range: range),
                  length == frames*20 else { return false }
            var index = 0
            for chapter in chapters {
                let source = chapter.source.atMS
                while index < spans.count && spans[index].sourceEnd <= source { index += 1 }
                guard index < spans.count, !spans[index].removed, source >= spans[index].sourceStart,
                      spans[index].movieStart+source-spans[index].sourceStart == chapter.movieMS else { return false }
            }
        }
        guard let cuts = reviewedCuts else { return true }
        guard !cuts.isEmpty, let duration = sourceLengthMS, ArchiveSession.times.contains(duration),
              end <= (duration+39)/40*40, let mode = ReviewOptions.Gaps(rawValue:gaps),
              (try? ReviewedCut.retainedMS(cuts,duration:duration,range:ClipRange(start:originMS,end:min(end,duration)))) != nil else {
            return false
        }
        var i = 0
        for span in spans {
            var covered = 0
            while i < cuts.count, cuts[i].startMS < span.sourceEnd {
                let cut = cuts[i]
                covered += min(cut.gridEnd,span.sourceEnd) - max(cut.startMS,span.sourceStart)
                if cut.gridEnd > span.sourceEnd { break }
                i += 1
            }
            let missing = mode == .remove && (span.black || span.missingSound)
            if span.removed {
                guard missing || covered == span.sourceEnd-span.sourceStart else { return false }
            } else if missing || covered != 0 { return false }
        }
        return i == cuts.count
    }

    mutating func add(start: Int, black: Bool, missing: Int, remove: Bool) {
        let dst = frames*20
        if remove {
            removedTicks += 1
        } else {
            if black { blackFrames += 2 }
            silentSamples += missing
            frames += 2
        }
        let count = spans.count
        if let last = spans.last, last.sourceEnd == start, last.black == black,
           last.missingSound == (missing>0), last.removed == remove {
            spans[count-1].sourceEnd = start+40
            spans[count-1].movieEnd = frames*20
        } else {
            spans.append(ReviewSpan(sourceStart:start,sourceEnd:start+40,movieStart:dst,movieEnd:frames*20,
                black:black,missingSound:missing>0,removed:remove))
        }
    }
}

struct MovieSelection: Sendable {
    let folder: URL
    let id: UUID
    let key: String
    var range: ClipRange
    var cuts: [ReviewedCut] = []
    var chapters: [ApprovedChapter] = []
    init(_ folder: URL, session: ArchiveSession, range: ClipRange = ClipRange(), cuts: [ReviewedCut] = [],
         chapters: [ApprovedChapter] = []) {
        self.folder = folder
        id = session.id
        key = session.mediaKey
        self.range = range
        self.cuts = cuts
        self.chapters = chapters
    }
}

struct FamilyMovieLog: Codable {
    struct Piece: Codable {
        var startMS: Int
        var movie: ReviewLog
    }
    var edition = 1
    var mp4SHA256: String?
    var arrangement = "Joined in the chosen order. No extra time inserted between recordings. Each source uses its own clock."
    var clips = [Piece]()
    var frames = 0
    func source(at time: Int) -> (session:UUID,time:Int)? {
        guard (0...140_000_000).contains(frames), time >= 0, time < frames*20,
              let part = clips.last(where:{ $0.startMS <= time }), part.startMS >= 0,
              let point = part.movie.sourceMS(at:time-part.startMS) else { return nil }
        return (part.movie.session,point)
    }
}

// One PAL picture and 1,920 stereo sample frames share a 40 ms interval.
// Review decodes the fields for display. Export sends the pair to its encoder.
struct ReviewTick {
    static let black: Data = {
        var b = Data(repeating:128,count:PALTransport.videoSize)
        b.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to:UInt8.self)
            for x in stride(from:1,to:p.count,by:2) { p[x] = 16 }
        }
        return b
    }()
    var pixels: Data?
    var location: FrameLocation?
    var hasPicture = false
    var indexOnly = false
    var hold = false
    var sound = Data(repeating:0,count:1920*4)
    var samples = 0
    var dropped = 0
}

// Both the local player and the MP4 exporter use this clock. Carry packets
// across part boundaries so a late picture never moves the sound with it.
final class ReviewGrid {
    let from: Int
    let until: Int
    private var next: Int
    private var buckets = [Int:ReviewTick]()
    private var nextPCM: Int?
    private var previousVideo: (packet:PacketInfo, pixels:Data?, location:FrameLocation?)?

    init(from: Int, until: Int) {
        self.from = from
        self.until = until
        next = from
    }

    static func holds(_ prior: PacketInfo, until next: PacketInfo) -> Bool {
        prior.complete && next.complete && next.sessionMS-prior.sessionMS == 41 &&
            (prior.sessionMS+19)/40 == (next.sessionMS+19)/40-2
    }

    func receive(_ packet: PacketInfo, data: Data?, location: FrameLocation? = nil, emit: (Int,ReviewTick) throws -> Void) throws {
        guard packet.presentation == nil else { throw ArchiveError("This playback mode requires a PAL recording.") }
        let ms = packet.sessionMS
        // Packets may arrive in adjacent parts on opposite sides of a
        // boundary. Hold a small window. Missing time never shifts one
        // received track independently of the other.
        try flush(before:(ms-120)/40,emit:emit)
        if packet.video {
            let at = (ms+19)/40
            // Timing correction can make two real adjacent frames land on
            // either side of one extra 40 ms output tick. Hold the preceding
            // picture for this tick only. Do not mask an actual dropout.
            if let prior = previousVideo, Self.holds(prior.packet,until:packet), (from..<until).contains(at-1),
               at-1 >= next, buckets[at-1]?.hasPicture != true {
                buckets[at-1,default:ReviewTick()].pixels = prior.pixels
                buckets[at-1,default:ReviewTick()].location = prior.location
                buckets[at-1,default:ReviewTick()].hasPicture = true
                if prior.pixels == nil { buckets[at-1,default:ReviewTick()].indexOnly = true }
                buckets[at-1,default:ReviewTick()].hold = true
            }
            previousVideo = (packet,data,location)
            guard (from..<until).contains(at) else { return }
            guard at >= next else { throw ArchiveError("The capture packet order changed. Check the original report.") }
            if buckets[at]?.hasPicture == true {
                buckets[at,default:ReviewTick()].dropped += 1
            }
            buckets[at,default:ReviewTick()].pixels = data
            buckets[at,default:ReviewTick()].location = location
            buckets[at,default:ReviewTick()].hasPicture = true
            if data == nil { buckets[at,default:ReviewTick()].indexOnly = true }
        } else {
            var start = ms*48
            if let expected = nextPCM, abs(expected-start) <= 48 { start = expected }
            if let expected = nextPCM, start < expected { throw ArchiveError("Overlapping sound packets. Check the original report.") }
            var count = packet.length/4, index = 0
            nextPCM = start+count
            while count > 0 {
                let at = start/1920, offset = start%1920, length = min(count,1920-offset)
                if (from..<until).contains(at) {
                    guard at >= next else { throw ArchiveError("A sound packet arrived outside the review window.") }
                    if let data {
                        let src = data.startIndex + index*4
                        buckets[at,default:ReviewTick()].sound.replaceSubrange(offset*4..<(offset+length)*4,
                            with:data[src..<(src+length*4)])
                    } else { buckets[at,default:ReviewTick()].indexOnly = true }
                    buckets[at,default:ReviewTick()].samples += length
                }
                count -= length; start += length; index += length
            }
        }
    }

    func flush(before end: Int, emit: (Int,ReviewTick) throws -> Void) throws {
        while next < min(end,until) {
            let tick = buckets.removeValue(forKey:next) ?? ReviewTick()
            try emit(next,tick)
            next += 1
        }
    }
}

private final class ReviewTimeline {
    let output: FileHandle
    let options: ReviewOptions
    let from: Int
    let until: Int
    let offsetMS: Int
    private let grid: ReviewGrid
    private let cuts: [ReviewedCut]
    private var cutIndex = 0
    private var priorCut = false
    var processed: ((Int) -> Void)?
    private(set) var hasMaterial = false
    var log: ReviewLog
    let check: () throws -> Void
    init(_ output: FileHandle, session: ArchiveSession, options: ReviewOptions, cuts: [ReviewedCut],
         offsetMS: Int, check: @escaping () throws -> Void) throws {
        self.output = output
        self.options = options
        self.check = check
        self.offsetMS = offsetMS
        self.cuts = cuts
        let actualEnd = session.segments.map(\.endMS).max() ?? 0
        guard options.fromMS >= 0, options.fromMS < actualEnd,
              (options.untilMS ?? actualEnd) > options.fromMS else { throw ArchiveError("Select a nonempty range of this recording.") }
        from = options.fromMS/40
        until = (min(actualEnd,options.untilMS ?? actualEnd)+39)/40
        grid = ReviewGrid(from:from,until:until)
        log = ReviewLog(session:session.id,sourceTitle:session.title,masters:session.segments.compactMap(\.masterSHA256),
                        audio:options.audio.rawValue,gaps:options.gaps.rawValue,originMS:from*40)
        log.width = options.shape.width
        log.field = options.field.rawValue
        if !cuts.isEmpty {
            log.reviewedCuts = cuts
            log.sourceLengthMS = actualEnd
            log.timing += " Reviewed cuts use original source times with an exclusive end. The final partial tick rounds up to a whole pair of fields."
        }
        if options.field == .bottom {
            log.timing = log.timing.replacingOccurrences(of:"top field first assumed",with:"bottom field first selected")
        }
        if offsetMS == 0 { try output.write(contentsOf:PALTransport.header) }
    }

    // Long blank sections can span hundreds of files. A checked journal
    // carries the exact picture and PCM coverage for an entirely cut part.
    // Keep a full tick of margin on either side for packet rounding/holds.
    func whollyCut(_ part: SegmentInfo) -> Bool {
        let lower = max(from*40,part.startMS-40)
        let upper = min(until*40,part.endMS+40)
        var i = cutIndex
        while i < cuts.count, cuts[i].gridEnd <= lower { i += 1 }
        return lower < upper && i < cuts.count && cuts[i].startMS <= lower && cuts[i].gridEnd >= upper
    }

    func receive(_ packet: PacketInfo, data: Data?) throws {
        try grid.receive(packet,data:data,emit:write)
    }

    func flush(before end: Int) throws {
        try grid.flush(before:end,emit:write)
    }

    private func write(_ next: Int, _ frame: ReviewTick) throws {
        try check()
        var tick = frame
        if tick.dropped > 0 {
            log.droppedVideo += tick.dropped
            if log.droppedPictureMS == nil { log.droppedPictureMS = [] }
            log.droppedPictureMS?.append(contentsOf:repeatElement(next*40,count:tick.dropped))
        }
        let source = next*40
        while cutIndex < cuts.count, cuts[cutIndex].endMS <= source { cutIndex += 1 }
        let excluded = cutIndex < cuts.count && cuts[cutIndex].startMS <= source
        guard !tick.indexOnly || excluded else {
            throw ArchiveError("A source packet crossed the reviewed cut. Export stopped before writing an incomplete frame.")
        }
        // A cadence hold borrows its picture from one tick earlier.
        // Never reintroduce a removed picture on the other side of a cut.
        if priorCut && !excluded && tick.hold {
            tick.pixels = nil
            tick.hasPicture = false
            tick.hold = false
        }
        priorCut = excluded
        if !excluded && (tick.hasPicture || tick.samples > 0) { hasMaterial = true }
        let ms = offsetMS + log.frames*20
        let missing = max(0,1920-tick.samples)
        let trim = excluded || (options.gaps == .remove && (!tick.hasPicture || missing > 0))
        if tick.hold && !trim {
            if log.heldPictureMS == nil { log.heldPictureMS = [] }
            log.heldPictureMS?.append(next*40)
        }
        log.add(start:next*40,black:!tick.hasPicture,missing:missing,remove:trim)
        if (next+1) % 5 == 0 || next+1 == until { processed?((next+1-from)*40) }
        if trim { return }
        let image = tick.pixels ?? ReviewTick.black
        try output.write(contentsOf:PALTransport.prefix(video:true,ms:ms,bytes:image.count))
        try output.write(contentsOf:image)
        try output.write(contentsOf:PALTransport.prefix(video:false,ms:ms,bytes:tick.sound.count))
        try output.write(contentsOf:tick.sound)
    }
}

// Describe the file that passed verification, including any automatic
// opening chapter. The player and its current selection can change later.
struct ExportSummary: Equatable, Sendable {
    let file: URL
    let durationMS: Int
    let chapters: Int
    let clips: Int
    let cuts: Int
    let excerpt: Bool
    let bytes: Int64?
    var lossless: Bool { file.pathExtension.lowercased() == "mkv" }

    init(file: URL, durationMS: Int, chapters: Int, clips: Int = 1, cuts: Int = 0, excerpt: Bool = false) {
        self.file = file
        self.durationMS = durationMS
        self.chapters = chapters
        self.clips = clips
        self.cuts = cuts
        self.excerpt = excerpt
        bytes = (try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize).map(Int64.init)
    }
}

// Separate measured stages. The running total is in source time (including
// any removed gaps), then decoded movie time, then checked file groups.
// No wall-clock estimate is presented as work done.
struct MovieProgress: Equatable, Sendable {
    enum Stage: Int, Sendable { case prepare, checkSource, convert, copy, decode, validate, published }
    var stage: Stage = .prepare
    var done = 0
    var total = 0
    var detail = ""
    var cancelling = false
    var lossless = false

    // The movie, the CRT and spoken progress use the same three passes.
    // These are fractions of the work in this pass, never time estimates.
    var pass: Int {
        switch stage {
        case .prepare,.checkSource,.convert: return 1
        case .copy,.decode: return 2
        case .validate,.published: return 3
        }
    }
    var overall: Double { stage == .published ? 1 : (Double(pass-1)+fraction)/3 }
    var percent: Int { stage == .published ? 100 : min(99,Int(overall*100)) }
    func fill(_ lane: Int) -> Double {
        if stage == .published || pass > lane { return 1 }
        return lane == pass ? fraction : 0
    }

    var fraction: Double { total <= 0 ? 0 : min(1,max(0,Double(done)/Double(total))) }
}

// Owns only the child processes for this one export. No changes to the USB
// owner, input profile, volume, masters, capture report or other copies.
final class ReviewJob: @unchecked Sendable {
    private let lock = NSLock()
    private var lastChange = ProcessInfo.processInfo.systemUptime
    var lastProgressTime: TimeInterval { lock.withLock { lastChange } }
    private var measurement = MovieProgress() {
        didSet {
            guard measurement != oldValue else { return }
            lastChange = ProcessInfo.processInfo.systemUptime
            guard !readers.isEmpty else { return }
            if measurement.cancelling || measurement.stage == .published {
                for reader in readers.values { reader.yield(measurement) }
            } else if !scheduled {
                scheduled = true
                DispatchQueue.main.asyncAfter(deadline:.now()+0.22) { [weak self] in self?.report() }
            }
        }
    }
    var progress: MovieProgress { lock.withLock { measurement } }

    // Both visible meters share one pending update. A stalled export or
    // a hidden window needs no display timer. Never queue older readings.
    private var readers = [UUID:AsyncStream<MovieProgress>.Continuation]()
    private var scheduled = false
    func readings() -> AsyncStream<MovieProgress> {
        let id = UUID()
        return AsyncStream(bufferingPolicy:.bufferingNewest(1)) { reader in
            reader.onTermination = { [weak self] _ in
                self?.lock.withLock { self?.readers[id] = nil }
            }
            lock.withLock {
                readers[id] = reader
                reader.yield(measurement)
            }
        }
    }
    private func report() {
        lock.withLock {
            scheduled = false
            if !measurement.cancelling && measurement.stage != .published {
                for reader in readers.values { reader.yield(measurement) }
            }
        }
    }
    func update(_ stage: MovieProgress.Stage, _ amount: Int, _ total: Int, _ detail: String, lossless: Bool = false) {
        lock.withLock {
            guard !cancelled else { return }
            measurement = MovieProgress(stage:stage,done:min(amount,total),total:total,detail:detail,lossless:lossless)
        }
    }
    private var cancelled = false
    private var committing = false
    private var children = [Process]()
    func cancel() {
        let active = lock.withLock { () -> [Process] in
            guard !committing, measurement.stage != .published else { return [] }
            cancelled = true
            measurement.cancelling = true
            return children
        }
        for child in active where child.isRunning { child.terminate() }
    }
    func check() throws {
        if lock.withLock({cancelled}) { throw ArchiveError("Export cancelled. Original files are unchanged.") }
    }
    // Close cancellation before the final renames. Release the progress
    // lock before doing disk I/O so the interface stays responsive.
    func publish(lossless: Bool, _ commit: () throws -> Void) throws {
        try lock.withLock {
            guard !cancelled else { throw ArchiveError("Export cancelled.") }
            committing = true
        }
        defer { lock.withLock { committing = false } }
        try commit()
        update(.published,1,1,lossless ? "MKV ready" : "MP4 ready",lossless:lossless)
    }

    func launch(_ child: Process) throws {
        try lock.withLock {
            guard !cancelled else { throw ArchiveError("Export cancelled.") }
            try child.run()
            children.append(child)
        }
    }
    func retire(_ child: Process, abort: Bool) {
        if abort && child.isRunning { child.terminate() }
        child.waitUntilExit()
        lock.withLock { children.removeAll { $0 === child } }
    }
    func stream(_ binary: URL, _ args: [String], directory: URL? = nil, log: FileHandle = .nullDevice,
                source: FileHandle = .nullDevice, failure: String, overflow: String? = nil, consume: (FileHandle) throws -> Void) throws {
        let child = Process(), pipe = Pipe()
        child.executableURL = binary
        child.currentDirectoryURL = directory
        child.arguments = args
        child.standardError = log
        child.standardInput = source
        child.standardOutput = pipe
        try launch(child)
        do {
            try consume(pipe.fileHandleForReading)
            guard (try pipe.fileHandleForReading.read(upToCount:1) ?? Data()).isEmpty else { throw ArchiveError(overflow ?? failure) }
        } catch {
            try? pipe.fileHandleForReading.close()
            retire(child,abort:true)
            try check()
            throw error
        }
        retire(child,abort:false)
        try check()
        guard child.terminationStatus == 0 else { throw ArchiveError(failure) }
    }

    private func input(_ tools: MediaTools, _ args: [String], _ log: FileHandle, _ source: FileHandle, read: (FileHandle) throws -> Void) throws {
        try stream(tools.ffmpeg,args,log:log,source:source,failure:"Could not decode a checked master.",
                   overflow:"The decoded track is longer than its index.",consume:read)
    }

    private func exactly(_ count: Int, from handle: FileHandle) throws -> Data {
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            try check()
            guard let block = try handle.read(upToCount:count-result.count), !block.isEmpty else {
                throw ArchiveError("A decoded track ended early.")
            }
            result.append(block)
        }
        return result
    }

    private func read(_ part: SegmentInfo, folder: URL, tools: MediaTools, log: FileHandle, into timeline: ReviewTimeline) throws {
        let paths = SegmentPaths(folder,part)
        let entries = try PacketInfo.checkedRows(paths.journal,part:part)
        if timeline.whollyCut(part) {
            try ensureIntegrity(paths,part)
            if timeline.log.indexedCutParts == nil { timeline.log.indexedCutParts = [] }
            timeline.log.indexedCutParts?.append(part.id)
            for entry in entries {
                try check()
                try timeline.receive(entry,data:nil)
            }
            return
        }
        try decodeRows(entries,part:part,paths:paths,tools:tools,log:log) { row, data in
            try timeline.receive(row,data:data)
        }
    }

    // Both paths need the original interlaced pictures and stereo packets.
    // The movie renderer alone fills holes and applies viewing filters.
    func decodeRows(_ entries: [PacketInfo], part: SegmentInfo, paths: SegmentPaths, tools: MediaTools,
                    log: FileHandle = .nullDevice, receive: (PacketInfo, Data) throws -> Void) throws {
        let master = try MasterInput(paths.master,part:part,check:check)
        let base = MediaTools.base + ["-protocol_whitelist","fd","-f","matroska","-i","fd:"]
        var pcm = Data()
        if part.soundFrames > 0 {
            try input(tools,base+["-map","0:a:0","-c:a","copy","-f","s16le","pipe:1"],log,master.secondTrack()) { source in
                pcm = try exactly(part.soundFrames*4,from:source)
            }
        }
        func combine(_ frames: FileHandle?) throws {
            var cursor = 0
            for entry in entries {
                try autoreleasepool {
                    try check()
                    if entry.video {
                        guard let frames else { throw ArchiveError("Missing video stream.") }
                        try receive(entry,exactly(entry.length,from:frames))
                    } else {
                        guard cursor+entry.length <= pcm.count else { throw ArchiveError("Missing PCM samples.") }
                        try receive(entry,pcm[cursor..<(cursor+entry.length)])
                        cursor += entry.length
                    }
                }
            }
            guard cursor == pcm.count else { throw ArchiveError("Unindexed sound in master.") }
        }
        if part.videoFrames > 0 {
            let args = ["-map","0:v:0","-fps_mode:v","passthrough","-pix_fmt","uyvy422","-c:v","rawvideo","-f","rawvideo","pipe:1"]
            try input(tools,base+args,log,master.source) { try combine($0) }
        } else { try combine(nil) }
        try master.confirm()
    }

    func ensureIntegrity(_ paths: SegmentPaths, _ part: SegmentInfo) throws {
        for file in [paths.master,paths.journal] {
            let values = try file.resourceValues(forKeys:[.isSymbolicLinkKey,.isRegularFileKey])
            guard values.isRegularFile == true && values.isSymbolicLink != true else { throw ArchiveError("Missing capture components.") }
        }
        try MasterInput.verify(paths,part:part,check:check)
        guard part.verified, try LocalStore.hash(paths.journal,check:check) == part.indexSHA256 else {
            throw ArchiveError(part.stem + " changed. Export stopped. Check the original files.")
        }
    }

    func export(folder: URL, options: ReviewOptions = ReviewOptions(),
                status: @escaping @Sendable (String) -> Void = { _ in }) throws -> URL {
        try check()
        let session = try ArchiveSession.read(folder)
        let selection = MovieSelection(folder,session:session,range:ClipRange(start:options.fromMS,end:options.untilMS.map { min($0,session.lengthMS) }))
        return try export(selections:[selection],options:options,status:status)
    }

    // Read each requested range from the verified masters into one encoder.
    // Clocks restart per capture. Only the MP4 clock is continuous.
    func export(selections: [MovieSelection], options: ReviewOptions = ReviewOptions(),
                status: @escaping @Sendable (String) -> Void = { _ in }) throws -> URL {
        try makeMP4(selections:selections,options:options,status:status).file
    }

    func makeMP4(selections: [MovieSelection], options: ReviewOptions,
                 status: @escaping @Sendable (String) -> Void) throws -> ExportSummary {
        try check()
        guard let first = selections.first, selections.count <= 1000 else { throw ArchiveError("Select between one and 1,000 clips.") }
        let withChapters = selections.contains { !$0.chapters.isEmpty }
        guard !withChapters || (selections.count == 1 && options.gaps == .maintain) else {
            throw ArchiveError("For chapters, export one clip with Keep elapsed time selected.")
        }
        var total = 0
        var track: ChapterTrack?
        let sources = try selections.map { request -> ArchiveSession in
            let session = try RecordingFolder.readMedia(request.folder,check:check)
            guard session.finished else { throw ArchiveError("Recover or finish the recording before exporting.") }
            if let reason = session.media.playbackLimit { throw ArchiveError(reason) }
            guard session.id == request.id, session.mediaKey == request.key else {
                throw ArchiveError("The chosen folder no longer matches the recording. Locate the original.")
            }
            let selection = try request.range.checked(session.lengthMS)
            let kept = try ReviewedCut.retainedMS(request.cuts,duration:session.lengthMS,range:request.range)
            if !request.cuts.isEmpty {
                // Capture marks can be amended between the inspector and the
                // moment this worker opens the source. Never drop one silently.
                try TapeEdits.checkMarks(session.moments.map(\.atMS),cuts:request.cuts)
            }
            if !request.chapters.isEmpty {
                let chapters = try MovieChapter.mapped(request.chapters, duration: session.lengthMS,
                                                        range: request.range, cuts: request.cuts)
                track = ChapterTrack(entries: chapters, duration: kept)
            }
            total += ((selection.upperBound+39)/40-selection.lowerBound/40)*40
            guard ArchiveSession.times.contains(total) else { throw ArchiveError("Choose a shorter movie.") }
            return session
        }
        let tools = try MediaTools.locate()
        let root = try RecordingFolder.exportDestination(options.destination,capture:first.folder,
            portable:sources[0].portable && first.folder.lastPathComponent == "Capture")
        guard try LocalStore.free(root) > ReviewOptions.minimumFree else { throw ArchiveError("Choose a local folder with more free space.") }
        let id = UUID().uuidString
        let prefix = sources.count == 1 ? "VHS " : "Combined "
        let stem = prefix + sources[0].created.ISO8601Format().replacingOccurrences(of:":",with:"-") + " " + id
        let out = root.appendingPathComponent(stem + ".mp4")
        let logURL = root.appendingPathComponent("." + id + ".log")
        let temp = root.appendingPathComponent("." + id + ".partial.mp4")
        let err = try LocalStore.writer(logURL)
        defer {
            try? err.close()
            try? FileManager.default.removeItem(at:logURL)
            try? FileManager.default.removeItem(at:temp)
        }
        let encoder = Process(), pipe = Pipe()
        var args = MediaTools.base + ["-f","matroska","-i","pipe:0"]
        var metadataURL: URL?
        defer { if let metadataURL { try? FileManager.default.removeItem(at: metadataURL) } }
        if let track {
            let path = root.appendingPathComponent("." + id + ".ffmetadata")
            let file = try LocalStore.writer(path)
            metadataURL = path
            try file.write(contentsOf: track.metadata)
            try file.close()
            args += ["-protocol_whitelist","file","-f","ffmetadata","-i",path.path,
                     "-map_chapters","1","-force_key_frames:v","chapters"]
        }
        args += options.mp4Encoding + ["-movflags","+faststart","-f","mp4",temp.path]
        encoder.executableURL = tools.ffmpeg
        encoder.standardInput = pipe
        encoder.standardOutput = FileHandle.nullDevice
        encoder.standardError = err
        encoder.arguments = args
        let sink = pipe.fileHandleForWriting
        guard fcntl(sink.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else { throw ArchiveError("Couldn’t open the export channel.") }
        try launch(encoder)
        var completed = false
        defer { if !completed { try? sink.close(); retire(encoder,abort:true) } }
        var report = FamilyMovieLog()
        var used = [(URL,SegmentInfo)]()
        var sourceMS = 0
        update(.convert,0,total,"Checking masters")
        do {
            for (position,selection) in selections.enumerated() {
                try check()
                let session = sources[position], offset = report.frames*20
                var opt = options
                opt.fromMS = selection.range.start
                opt.untilMS = selection.range.end
                let timeline = try ReviewTimeline(sink,session:session,options:opt,cuts:selection.cuts,offsetMS:offset,check:check)
                // Include one neighbouring picture at each trim boundary so
                // cadence mapping is identical to an untrimmed derivative.
                let parts = session.segments.filter { $0.endMS > timeline.from*40-40 && $0.startMS < timeline.until*40+40 }
                guard !parts.isEmpty else { throw ArchiveError("Clip \(position+1) falls entirely in a gap. Include recorded picture or sound.") }
                for (i,part) in parts.enumerated() {
                    try check()
                    guard try LocalStore.free(root) > 250_000_000 else { throw ArchiveError("Low space. Export stopped.") }
                    let progress = sources.count > 1 ? "Clip \(position+1) of \(sources.count)" : "Exporting MP4"
                    status("\(progress) · part \(i+1) of \(parts.count)")
                    let detail = (sources.count > 1 ? "Clip \(position+1)/\(sources.count) · " : "") + "Part \(i+1)/\(parts.count)"
                    update(.convert,self.progress.done,total,detail)
                    timeline.processed = { [weak self, sourceMS, total] ms in
                        self?.update(.convert,sourceMS+ms,total,detail)
                    }
                    try read(part,folder:selection.folder,tools:tools,log:err,into:timeline)
                    used.append((selection.folder,part))
                }
                try timeline.flush(before:timeline.until)
                sourceMS += (timeline.until-timeline.from)*40
                guard timeline.hasMaterial else { throw ArchiveError("Clip \(position+1) contains only a gap. Include some recorded picture or sound.") }
                guard timeline.log.frames > 0 else {
                    throw ArchiveError("Clip \(position+1) has no complete picture and sound pairs. Choose Keep elapsed time.")
                }
                if let track {
                    timeline.log.sourceLengthMS = session.lengthMS
                    timeline.log.chapters = track.entries
                    timeline.log.openingChapterTitle = track.opening
                    timeline.log.timing += " Chapter positions use source.atMS on the original and movieMS in this MP4."
                }
                guard timeline.log.validMap else { throw ArchiveError("Could not verify the export timeline.") }
                report.clips.append(.init(startMS:offset,movie:timeline.log))
                report.frames += timeline.log.frames
            }
            update(.convert,sourceMS,total,"Finishing MP4")
            try sink.close()
        } catch {
            try check()
            throw error
        }
        retire(encoder,abort:false)
        completed = true
        try check()
        guard encoder.terminationStatus == 0 else {
            let reason = (try? String(contentsOf:logURL,encoding:.utf8)) ?? ""
            throw ArchiveError("MP4 encoding failed. " + String(reason.prefix(200)))
        }
        status("Checking the MP4 and original files…")
        update(.decode,0,report.frames*20,"Checking format")
        try track?.verify(temp, tools: tools)
        try check()
        try verifyMovie(temp,frames:report.frames,width:options.shape.width,mono:options.audio == .mono,tools:tools,log:err)
        update(.validate,0,used.count+1,"Checking originals")
        for (i,pair) in used.enumerated() {
            let (folder,part) = pair
            try check()
            try ensureIntegrity(SegmentPaths(folder,part),part)
            update(.validate,i+1,used.count+1,i+1 == used.count ? "Saving file & timing notes" : "Checking originals")
        }
        try check()
        let handle = try FileHandle(forWritingTo:temp)
        try handle.synchronize()
        try handle.close()
        guard chmod(temp.path,0o600) == 0 else { throw ArchiveError("Couldn’t protect the local movie.") }
        let sidecar = root.appendingPathComponent(stem + ".json")
        let outputHash = try LocalStore.hash(temp,check:check)
        try check()
        if report.clips.count == 1 {
            report.clips[0].movie.mp4SHA256 = outputHash
            try LocalStore.json(report.clips[0].movie,at:sidecar)
        } else {
            report.mp4SHA256 = outputHash
            try LocalStore.json(report,at:sidecar)
        }
        do {
            try publish(lossless:false) { try LocalStore.publish(temp,to:out) }
        } catch {
            if !FileManager.default.fileExists(atPath:out.path) { try? FileManager.default.removeItem(at:sidecar) }
            throw error
        }
        return ExportSummary(file:out,durationMS:report.frames*20,chapters:track?.sections.count ?? 0,
                             clips:selections.count,cuts:selections.reduce(0) { $0+$1.cuts.count },
                             excerpt:selections.contains { $0.range.trimmed })
    }

    private func verifyMovie(_ temp: URL, frames: Int, width: Int, mono: Bool, tools: MediaTools, log: FileHandle) throws {
        let query = "stream=codec_type,codec_name,width,height,sample_aspect_ratio,field_order,channels,sample_rate,nb_frames,avg_frame_rate,duration"
        let text = try tools.text(tools.probe,["-v","error","-protocol_whitelist","file","-show_entries",query,
            "-of","compact=p=0:nk=0",temp.path])
        let lines = text.split(separator:"\n").map { line in
            Dictionary(uniqueKeysWithValues:line.split(separator:"|").compactMap { pair -> (String,String)? in
                let split = pair.split(separator:"=",maxSplits:1)
                return split.count == 2 ? (String(split[0]),String(split[1])) : nil
            })
        }
        let video = lines.first { $0["codec_type"] == "video" } ?? [:]
        let audio = lines.first { $0["codec_type"] == "audio" } ?? [:]
        guard video["codec_name"]=="h264",video["width"]==String(width),video["height"]=="576",
              video["sample_aspect_ratio"]=="1:1",video["nb_frames"]==String(frames),
              video["field_order"]=="progressive",video["avg_frame_rate"]=="50/1",
              audio["codec_name"]=="aac",audio["channels"]==(mono ? "1" : "2"),audio["sample_rate"]=="48000",
              let duration = Double(audio["duration"] ?? ""),abs(duration-Double(frames)/50)<0.025 else {
            throw ArchiveError("The MP4 geometry, timing or sound check failed. " + String(text.prefix(460)))
        }
        let child = Process()
        child.executableURL = tools.ffmpeg
        child.arguments = MediaTools.base+["-stats_period","0.2","-progress","pipe:1","-protocol_whitelist","file",
            "-i",temp.path,"-map","0:v:0","-map","0:a:0","-f","null","-"]
        child.standardError = log
        let telemetry = Pipe()
        child.standardOutput = telemetry
        child.standardInput = FileHandle.nullDevice
        try launch(child)
        // Drain concurrently with the decode. The movie itself goes to the
        // null muxer. Only FFmpeg's key-value progress lines reach this pipe.
        readProgress(telemetry.fileHandleForReading,stage:.decode,total:frames*20,detail:"Picture & sound")
        retire(child,abort:false)
        try check()
        guard child.terminationStatus == 0 else { throw ArchiveError("The MP4 could not be decoded completely.") }
        update(.decode,frames*20,frames*20,"Picture & sound")
    }

    // Shared by real-time FFmpeg progress from the MKV muxer and MP4
    // playback check. The output clock can lag or repeat at interleaves.
    func readProgress(_ pipe: FileHandle, stage: MovieProgress.Stage, total: Int, detail: String) {
        var pending = Data(), last = 0
        while true {
            let bytes = pipe.availableData
            if bytes.isEmpty { break }
            pending.append(bytes)
            while let end = pending.firstIndex(of:10) {
                let line = String(decoding:pending[..<end],as:UTF8.self)
                pending.removeSubrange(...end)
                if line.hasPrefix("out_time_us="), let us = Int(line.dropFirst(12)), us/1000 > last {
                    last = min(total,us/1000)
                    update(stage,last,total,detail,lossless:stage == .copy)
                }
            }
            if pending.count > 4096 { pending.removeAll() }
        }
    }
}
