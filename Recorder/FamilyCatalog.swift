// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import Darwin

// Archive owns tape grouping and locations. Only older recordings keep
// their clip edits in the local shelf index.
enum TapeSize: String, Codable, CaseIterable {
    case vhs = "VHS"
    case compact = "VHS-C"
    case video8 = "Video8"
}
enum TapeInk: String, Codable, CaseIterable {
    case brick = "Terracotta", pine = "Teal", gold = "Ochre"
    case denim = "Denim", olive = "Olive", plum = "Plum"
}
enum ShelfStyle: String, Codable, CaseIterable {
    case shelf = "Shelf", grid = "Sleeves", list = "Catalog"
}
enum ShelfSort: String, Codable, CaseIterable {
    case recent = "Recent captures", title = "Title", filmed = "Filming date", length = "Longest first"
}
enum ShelfFilter: String, CaseIterable {
    case all = "All tapes", undated = "Undated", needs = "To review", missing = "Locate folder", stars = "With moments"
}
struct TapeLabel: Codable, Equatable {
    var name: String
    var format = TapeSize.vhs
    var ink = TapeInk.brick
    var filmed = ""          // Optional, YYYY, YYYY-MM or YYYY-MM-DD. No time zone conversion.
    var about = ""
    var notes = ""
    // The first note keeps its original key. A newline on an older
    // cassette label is part of the note, never a separator.
    private(set) var additionalNotes: [String]?
    var noteEntries: [String] {
        get { (notes.isEmpty ? [] : [notes]) + (additionalNotes ?? []) }
        set {
            notes = newValue.first ?? ""
            additionalNotes = newValue.count > 1 ? Array(newValue.dropFirst()) : nil
        }
    }
    var era: String {
        guard let year = Int(filmed.prefix(4)), year > 0 else { return "Undated" }
        return "\(year/10*10)s"
    }
    func validate() throws {
        guard name.count <= 200, !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            throw ArchiveError("Enter a tape title of 1–200 characters.")
        }
        guard about.count <= 2048 else { throw ArchiveError("Keep the description within 2,048 characters.") }
        guard noteEntries.reduce(0,{ $0 + $1.count }) <= 32_000,
              additionalNotes?.contains(where:\.isEmpty) != true else {
            throw ArchiveError("Keep the tape notes within 32,000 characters in total.")
        }
        guard !filmed.isEmpty else { return }
        let pieces = filmed.split(separator:"-", omittingEmptySubsequences:false)
        let values = pieces.compactMap { Int($0) }
        let invalid = ArchiveError("Use a year, YYYY-MM or YYYY-MM-DD, or leave the filming date empty.")
        guard (1...3).contains(pieces.count), pieces.count == values.count,
              pieces.enumerated().allSatisfy({ $0.element.count == ($0.offset == 0 ? 4 : 2) && $0.element.utf8.allSatisfy { (48...57).contains($0) } }),
              (1...9999).contains(values[0]) else { throw invalid }
        if values.count > 1 {
            guard (1...12).contains(values[1]) else { throw invalid }
            if values.count == 3 {
                let date = DateComponents(year:values[0],month:values[1],day:values[2])
                guard date.isValidDate(in:Calendar(identifier:.gregorian)) else { throw invalid }
            }
        }
    }
}

struct ClipRange: Codable, Equatable {
    var start = 0
    var end: Int?
    var trimmed: Bool { start != 0 || end != nil }
    func checked(_ duration: Int) throws -> Range<Int> {
        let until = end ?? duration
        guard start >= 0, start < until, until <= duration, ArchiveSession.times.contains(duration) else {
            throw ArchiveError("Choose a start before the end, within the recording.")
        }
        return start..<until
    }
    // Use whole pairs of PAL fields. An endpoint may equal the actual end,
    // including the last partial tick occupied by sound alone.
    static func near(_ mark: Int, radius: Int, length: Int) -> Self {
        let point = max(0,min(mark,length))
        let margin = min(max(radius,40),length)
        return Self(start:max(0,(point-margin)/40*40),end:min(length,((point+margin+39)/40)*40))
    }
}
struct SavedMoment: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var atMS: Int
    var part: Int?
    var frame: Int?
    var uncertain = false
    init(name: String, at time: Int, in session: ArchiveSession, folder: URL) throws {
        guard (0..<session.lengthMS).contains(time) else { throw ArchiveError("Choose a time inside the recording.") }
        atMS = time
        let text = name.trimmingCharacters(in:.whitespacesAndNewlines)
        self.name = text.isEmpty ? "Moment" : String(text.prefix(160))
        if session.media.clock == .sessionPTS {
            for segment in session.segments where segment.verified && segment.startMS <= time && time < segment.endMS {
                let path = SegmentPaths(folder,segment).journal
                let rows = try PacketInfo.checkedRows(path,part:segment).filter(\.video)
                if let i = rows.firstIndex(where:{ $0.sessionMS <= time && time < $0.endMS }) {
                    part = segment.id
                    frame = i+1
                    return
                }
            }
            uncertain = true
            return
        }
        // Find the picture on the same grid as playback, including a
        // collision or cadence hold spanning two original parts. A gap
        // without a source picture must never get a frame reference.
        let tick = time/40
        var next: PacketInfo?
        for segment in session.segments.reversed() where segment.verified && segment.videoFrames > 0 &&
            segment.startMS <= tick*40+60 && tick*40 <= segment.endMS+60 {
            let path = SegmentPaths(folder,segment).journal
            let rows = try PacketInfo.checkedRows(path,part:segment).filter(\.video)
            for i in rows.indices.reversed() {
                let row = rows[i]
                let at = (row.sessionMS+19)/40
                if at > tick { next = row; continue }
                if at == tick || (at == tick-1 && next.map { ReviewGrid.holds(row,until:$0) } == true) {
                    part = segment.id
                    frame = i+1
                    uncertain = !row.complete
                    return
                }
                break
            }
        }
        uncertain = true
    }
}

extension ArchiveSession {
    var lengthMS: Int { segments.map(\.endMS).max() ?? 0 }
    var mediaKey: String {
        var hash = SHA256()
        for p in segments {
            hash.update(data:Data("\(p.id)|\(p.startMS)|\(p.endMS)|\(p.indexSHA256)|\(p.masterSHA256 ?? "-")\n".utf8))
        }
        return LocalStore.digest(hash)
    }
}

// Cached fields support finding a tape even when an external drive is
// offline. They are never used as authorization to export the folder.
struct TakeLink: Codable, Identifiable, Equatable {
    let id: UUID
    let originalTape: UUID
    var path: String
    var previous = [String]()
    var title: String
    var created: Date
    var duration: Int
    var checked: Int
    var issues: Bool
    var finished: Bool
    var key: String?
    var marked: Int
    var viewingCopy: String?
    var projectName: String?
    var volumeID: String?
    private var legacyTrim: ClipRange?
    private var legacyMoments: [SavedMoment]?
    private var legacyDecisions: TapeEdits?
    private var legacyExport: RecordingProject.Export?

    // Project contents are available to review and search in memory only.
    private enum CodingKeys: String, CodingKey {
        case id, originalTape, path, previous, title, created, duration, checked, issues, finished, key, marked
        case viewingCopy, projectName, volumeID, legacyExport
        case legacyTrim = "trim", legacyMoments = "moments", legacyDecisions = "decisions"
    }
    private(set) var originalProject: RecordingProject?
    var project: RecordingProject?
    var portable: Bool { projectName != nil }
    var recordingFolder: URL { portable ? folder.deletingLastPathComponent() : folder }
    var exports: URL { RecordingFolder.exports(for:folder,portable:portable) }
    var document: URL? { projectName.map { recordingFolder.appendingPathComponent($0) } }
    var mkv: URL { recordingFolder.appendingPathComponent(RecordingFolder.movieName) }
    mutating func rememberCopy(_ file: URL) {
        if portable, file.deletingLastPathComponent().standardizedFileURL.path == exports.standardizedFileURL.path {
            project?.viewingCopy = "Exports/" + file.lastPathComponent
            viewingCopy = nil
        } else { viewingCopy = file.path }
    }
    var trim: ClipRange {
        get { project?.trim ?? legacyTrim ?? ClipRange() }
        set { if portable { project?.trim = newValue } else { legacyTrim = newValue } }
    }
    var moments: [SavedMoment] {
        get { project?.moments ?? legacyMoments ?? [] }
        set { if portable { project?.moments = newValue } else { legacyMoments = newValue } }
    }
    var decisions: TapeEdits? {
        get { project?.edits ?? legacyDecisions }
        set { if portable { project?.edits = newValue ?? TapeEdits() } else { legacyDecisions = newValue } }
    }
    var lastExport: RecordingProject.Export? {
        get { project?.lastExport ?? legacyExport }
        set { if portable { project?.lastExport = newValue } else { legacyExport = newValue } }
    }
    var edits: TapeEdits { decisions ?? TapeEdits() }

    mutating func attach(_ value: RecordingProject?, named name: String? = nil) {
        if let name { projectName = name }
        project = value
        originalProject = value
    }

    mutating func loadProject() throws {
        guard var file = document else { return }
        guard RecordingFolder.directory(recordingFolder) else { throw ArchiveError("Reconnect the recording disk.") }
        if !RecordingFolder.regular(file) {
            let candidates = try FileManager.default.contentsOfDirectory(at:recordingFolder,includingPropertiesForKeys:nil,
                options:[.skipsHiddenFiles]).filter { $0.pathExtension.lowercased() == "tapeshelf" }
            guard candidates.count == 1 else { throw ArchiveError("Locate the .tapeshelf project for this recording.") }
            file = candidates[0]
        }
        let value = try RecordingProject.load(file)
        guard value.recordingID == id, value.tapeID == originalTape, value.mediaKey == key,
              value.durationMS == duration else { throw ArchiveError("The project belongs to a different recording.") }
        attach(value,named:file.lastPathComponent)
    }

    mutating func saveProject() throws {
        guard project != originalProject else { return }
        guard let project, let originalProject, let document else { throw ArchiveError("Reopen the original project.") }
        attach(try project.save(to:document,replacing:originalProject))
    }
    var folder: URL { URL(fileURLWithPath:path,isDirectory:true) }
    init(_ item: ArchiveSession, at folder: URL) {
        id = item.id
        originalTape = item.tapeID
        path = folder.standardizedFileURL.path
        title = item.title
        created = item.created
        duration = item.lengthMS
        checked = item.verifiedMS
        issues = item.hasIssues
        finished = item.finished
        marked = item.moments.count
        key = item.finished ? item.mediaKey : nil
        if item.projectLayout == 1 && folder.lastPathComponent == "Capture" {
            projectName = RecordingFolder.projectName
            volumeID = try? folder.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString
        } else {
            legacyTrim = ClipRange()
            legacyMoments = []
        }
    }
    init(metadata value: RecordingProject, file: URL) {
        id = value.recordingID
        originalTape = value.tapeID
        path = file.deletingLastPathComponent().appendingPathComponent(value.capture,isDirectory:true).standardizedFileURL.path
        title = value.title
        created = value.created
        duration = value.durationMS
        checked = 0
        issues = true
        finished = false
        marked = 0
        key = value.mediaKey
        attach(value,named:file.lastPathComponent)
    }

    func matches(_ item: ArchiveSession) -> Bool {
        guard item.id == id, item.tapeID == originalTape else { return false }
        return key.map { item.finished && item.mediaKey == $0 } ?? true
    }
    mutating func update(_ item: ArchiveSession, at folder: URL) throws {
        guard matches(item) else { throw ArchiveError("This is a different recording or the list of checked files changed. Choose the original folder.") }
        let old = self
        self = TakeLink(item,at:folder)
        previous = old.previous
        if path != old.path { previous = Array(([old.path]+previous.filter { $0 != path && $0 != old.path }).prefix(5)) }
        guard old.portable == portable else {
            throw ArchiveError("Choose the complete recording folder, including its project and Capture folder.")
        }
        if portable {
            attach(old.project,named:old.projectName)
        } else {
            moments = old.moments
            trim = old.trim
            decisions = old.decisions
            lastExport = old.lastExport
        }
        viewingCopy = old.viewingCopy
    }
}
struct TapeCard: Codable, Identifiable, Equatable {
    let id: UUID
    var label: TapeLabel
    var takes: [TakeLink]
    var length: Int { takes.reduce(0) { $0+$1.duration } }
    var last: Date { takes.map(\.created).max() ?? .distantPast }
    var marks: Int { takes.reduce(0) { $0+$1.marked+$1.moments.count } }
    var code: String { String(id.uuidString.prefix(6)) }
    var searchable: String { searchText(includeTimes:true) }
    func searchText(includeTimes: Bool) -> String {
        let fields = [label.name,label.filmed,label.about,label.format.rawValue,code] + label.noteEntries
        let clips = takes.flatMap { [$0.title,String($0.id.uuidString.prefix(8))] + (includeTimes ? $0.moments.map(\.name) : []) }
        let chapters = includeTimes ? takes.flatMap { $0.edits.chapterList(origin:$0.project?.originMS ?? 0).map(\.title) } : []
        let notes = takes.compactMap { $0.project?.notes }
        return (fields+clips+chapters+notes).joined(separator:" ")
    }
}
enum TakeState: String, Equatable {
    case ready = "Verified", review = "Review notes", missing = "Locate folder", changed = "Check folder"
    case unfinished = "Recovery needed", incomplete = "Missing files", busy = "In use"
    var canReview: Bool { self == .ready || self == .review }
    var needsAttention: Bool { self != .ready && self != .busy && self != .missing }
    var explanation: String {
        switch self {
        case .missing: return "Reconnect the drive and refresh Archive, or locate the folder if you moved it."
        case .review: return "Open the recording to review the notes from capture."
        case .ready: return "File checks passed. Open the recording to review the picture and sound."
        case .busy: return "This recording is in use. Refresh Archive when it finishes."
        case .incomplete: return "Some recording files are missing from the folder."
        case .unfinished: return "Open the recovery tools to check the unfinished recording."
        case .changed: return "The folder does not match the saved recording. Check its location."
        }
    }
}
struct ShelfEntry {
    var state: TakeState
    var session: ArchiveSession?
    var copy: URL?
    var footprint: RecordingFootprint?
    var viewingCopyBytes: Int64?
}

// Local review state only. It never changes the portable edit decisions or
// becomes part of an export. Ignore a stale location after a media change.
struct ReviewLocation: Codable, Equatable {
    let clip: UUID
    let key: String
    let path: String
    let time: Int
    let page: String
    let zoomed: Bool
    let center: Int
    var visibleMS: Int? = nil
    let chapter: String?
    let gap: String?
    let note: String?
    let notesExpanded: Bool
    let included: Set<UUID>
    let trimDraft: ClipRange?
    let muted: Bool
    let stereo: Bool

    // A Finder copy shares its recording ID and media key with the original.
    // The local path is for comparison only. Never open a file from here.
    func matches(_ take: TakeLink) -> Bool {
        clip == take.id && key == take.key && path == (take.document?.path ?? take.path)
    }
}

struct FamilyCatalog: Codable, Equatable {
    var version = 1
    var revision = UUID()
    var tapes = [TapeCard]()
    // Removed cards stay out of automatic scans. Keep their labels and
    // locations so Restore also works with a disconnected drive.
    private var removedTapes: [TapeCard]?
    var removed: [TapeCard] { removedTapes ?? [] }
    var roots = [String]()
    var style: ShelfStyle = .shelf
    var sort: ShelfSort = .recent
    var groupEras = false
    var selected: UUID?
    var focused: UUID?
    var search: String?
    var filter: String?
    var review: ReviewLocation?
    // Preserve a second position if a different tape is open in Archive.
    var replay: ReviewLocation?

    func positions(_ take: UUID) -> (Int,Int)? {
        for (i,tape) in tapes.enumerated() {
            if let j = tape.takes.firstIndex(where:{ $0.id == take }) { return (i,j) }
        }
        return nil
    }

    // Copies share IDs with their originals. Removing a card from the
    // shelf must not silently authorize a change to its saved location.
    func savedLink(_ id: UUID) -> TakeLink? {
        if let (i,j) = positions(id) { return tapes[i].takes[j] }
        return removed.lazy.flatMap(\.takes).first { $0.id == id }
    }

    mutating func edit(_ take: UUID, _ change: (inout TakeLink) throws -> Void) throws {
        guard let (i,j) = positions(take) else { throw ArchiveError("The clip is no longer on the shelf.") }
        try change(&tapes[i].takes[j])
    }

    mutating func removeTape(_ expected: TapeCard) throws {
        guard let i = tapes.firstIndex(where:{ $0.id == expected.id }), tapes[i] == expected,
              expected.takes.allSatisfy({ $0.project == $0.originalProject }) else {
            throw ArchiveError("This tape changed. Review it again before removing it.")
        }
        var card = tapes.remove(at:i)
        // A portable project is loaded from its own file on restore.
        // Never keep a writable, stale copy in the removed list.
        for j in card.takes.indices where card.takes[j].portable { card.takes[j].attach(nil) }
        removedTapes = [card] + removed
        let clips = Set(card.takes.map(\.id))
        if selected == card.id { selected = nil; focused = nil }
        if let focused, clips.contains(focused) { self.focused = nil }
        if let review, clips.contains(review.clip) { self.review = nil }
        if let replay, clips.contains(replay.clip) { self.replay = nil }
    }

    mutating func restoreTape(_ id: UUID) throws {
        guard let i = removedTapes?.firstIndex(where:{ $0.id == id }),
              let card = removedTapes?.remove(at:i) else {
            throw ArchiveError("This tape is no longer in Removed Tapes.")
        }
        if removedTapes?.isEmpty == true { removedTapes = nil }
        tapes.append(card)
    }

    // Only UUIDs can associate two passes. Titles and E-180 sleeve labels
    // are not physical identifiers. Duplicates never create a second take.
    @discardableResult
    mutating func include(_ item: ArchiveSession, at url: URL, relink: Bool = false) throws -> UUID {
        let folder = url.standardizedFileURL
        if let (i,j) = positions(item.id) {
            let old = tapes[i].takes[j]
            if old.path != folder.path && !relink { return tapes[i].id }
            try tapes[i].takes[j].update(item,at:folder)
            return tapes[i].id
        }
        // An explicitly opened recording can bring back its original
        // grouping. Verify identity before changing the removed list.
        if let card = removed.first(where:{ $0.takes.contains(where:{ $0.id == item.id }) }),
           let j = card.takes.firstIndex(where:{ $0.id == item.id }) {
            var link = card.takes[j]
            guard relink || link.path == folder.path else {
                throw ArchiveError("Restore the tape from Add → Removed Tapes, then use Locate Recording to switch folders.")
            }
            try link.update(item,at:folder)
            try restoreTape(card.id)
            tapes[tapes.count-1].takes[j] = link
            return card.id
        }
        let take = TakeLink(item,at:folder)
        if let idx = tapes.firstIndex(where:{ $0.id == item.tapeID }) {
            tapes[idx].takes.append(take)
        } else {
            let ink = TapeInk.allCases[tapes.count % TapeInk.allCases.count]
            let name = item.title.trimmingCharacters(in:.whitespacesAndNewlines)
            let details = TapeLabel(name:name.isEmpty ? "Untitled VHS" : String(name.prefix(200)),ink:ink)
            let id = removed.contains(where:{ $0.id == item.tapeID }) ? UUID() : item.tapeID
            tapes.append(TapeCard(id:id,label:details,takes:[take]))
            return id
        }
        return item.tapeID
    }

    mutating func reorder(_ take: UUID, by step: Int) {
        guard let (i,j) = positions(take), (step == -1 || step == 1), tapes[i].takes.indices.contains(j+step) else { return }
        tapes[i].takes.swapAt(j,j+step)
    }

    // A user can correct the association without rewriting either manifest.
    // Keep an emptied card when it carries notes, so grouping cannot erase them.
    mutating func move(_ take: UUID, to target: UUID?) throws {
        guard let (i,j) = positions(take) else { throw ArchiveError("Missing clip.") }
        if let target {
            guard let dest = tapes.firstIndex(where:{ $0.id == target }), dest != i else { throw ArchiveError("Choose a different tape.") }
            let clip = tapes[i].takes.remove(at:j)
            tapes[dest].takes.append(clip)
            selected = target
        } else {
            guard tapes[i].takes.count > 1 else { throw ArchiveError("This is already a separate tape.") }
            let clip = tapes[i].takes.remove(at:j)
            let id = (tapes + removed).contains(where:{ $0.id == clip.originalTape }) ? UUID() : clip.originalTape
            let newName = String(clip.title.prefix(200))
            let card = TapeCard(id:id,label:TapeLabel(name:newName.isEmpty ? "Untitled VHS" : newName,
                format:tapes[i].label.format,ink:tapes[i].label.ink),takes:[clip])
            tapes.append(card)
            selected = id
        }
        if tapes[i].takes.isEmpty && tapes[i].label.noteEntries.isEmpty && tapes[i].label.about.isEmpty &&
           tapes[i].label.filmed.isEmpty { tapes.remove(at:i) }
        focused = take
    }

    func visible(search: String = "",filter: ShelfFilter = .all,states: [UUID:ShelfEntry]) -> [TapeCard] {
        let q = search.trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = tapes.filter { tape in
            if !q.isEmpty && !tape.searchable.localizedStandardContains(q) &&
                !tape.takes.contains(where: { states[$0.id]?.session?.moments.contains(where: { $0.name.localizedStandardContains(q) }) == true }) { return false }
            switch filter {
            case .all: return true
            case .needs: return tape.takes.contains { states[$0.id]?.state.needsAttention ?? true }
            case .missing: return tape.takes.contains { states[$0.id]?.state == .missing }
            case .undated: return tape.label.filmed.isEmpty
            case .stars: return tape.marks > 0
            }
        }
        return matches.sorted { a,b in
            if groupEras && a.label.era != b.label.era { return a.label.era < b.label.era }
            switch sort {
            case .recent: if a.last != b.last { return a.last > b.last }
            case .title:
                let result = a.label.name.localizedStandardCompare(b.label.name)
                if result != .orderedSame { return result == .orderedAscending }
            case .filmed:
                let x = a.label.filmed, y = b.label.filmed
                if x != y { return (x.isEmpty ? "~" : x) < (y.isEmpty ? "~" : y) }
            case .length: if a.length != b.length { return a.length > b.length }
            }
            return a.id.uuidString < b.id.uuidString
        }
    }
    func validate() throws {
        let cards = tapes + removed
        let takes = cards.flatMap(\.takes)
        guard version == 1, cards.count <= 100000, takes.count <= 200000,
              Set(cards.map(\.id)).count == cards.count, Set(takes.map(\.id)).count == takes.count,
              roots.allSatisfy({$0.hasPrefix("/")}) else { throw ArchiveError("Invalid shelf format or repeated tape IDs.") }
        for tape in cards {
            try tape.label.validate()
            for item in tape.takes {
                if let name = item.projectName {
                    guard !name.contains("/"), !name.contains("\0"), !name.hasPrefix("."),
                          name.lowercased().hasSuffix(".tapeshelf"), item.folder.lastPathComponent == "Capture" else {
                        throw ArchiveError("The Archive entry has an invalid project path.")
                    }
                }
                guard item.path.hasPrefix("/"), ArchiveSession.times.contains(item.duration),
                      ArchiveSession.times.contains(item.checked),(0...1000000).contains(item.marked),
                      Set(item.moments.map(\.id)).count == item.moments.count,
                      item.moments.allSatisfy({ $0.atMS >= 0 && $0.atMS < item.duration }),
                      (!item.trim.trimmed || (try? item.trim.checked(item.duration)) != nil)
                else { throw ArchiveError("A clip or its edits are outside the saved duration.") }
                try item.decisions?.checked(duration:item.duration,marks:item.moments.map(\.atMS))
            }
        }
    }
}
