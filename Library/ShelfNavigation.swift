// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A search can find a tape by its label, notes, clip title or several
// different times. Seek only when one named position explains the match.
struct SearchPosition {
    enum Target { case moment(String), chapter(ChapterChoice) }
    let clip: UUID
    let name: String
    let time: Int
    let target: Target
    var isMoment: Bool { if case .moment = target { return true }; return false }
    var action: String { isMoment ? "Go to Moment" : "Go to Chapter" }
    var hint: String { "Open \(isMoment ? "moment" : "chapter") \(name) at \(Spoken.time(time,precise:true)), paused." }

    static func unique(_ query: String, on tape: TapeCard, entries: [UUID:ShelfEntry]) -> Self? {
        guard !query.isEmpty, !tape.searchText(includeTimes:false).localizedStandardContains(query) else { return nil }
        var result: Self?
        for take in tape.takes {
            for mark in take.moments where mark.name.localizedStandardContains(query) {
                guard result == nil else { return nil }
                result = Self(clip:take.id,name:mark.name,time:mark.atMS,target:.moment(mark.id.uuidString))
            }
            for mark in entries[take.id]?.session?.moments ?? [] where mark.name.localizedStandardContains(query) {
                guard result == nil else { return nil }
                result = Self(clip:take.id,name:mark.name,time:mark.atMS,target:.moment(mark.ribbonID))
            }
            let origin = entries[take.id]?.session?.segments.first?.startMS ?? take.project?.originMS ?? 0
            for chapter in take.edits.chapterList(origin:origin) where chapter.title.localizedStandardContains(query) {
                guard result == nil else { return nil }
                result = Self(clip:take.id,name:chapter.title,time:chapter.atMS,target:.chapter(ChapterChoice(approval:chapter)))
            }
        }
        guard let result, entries[result.clip]?.state.canReview == true,
              let take = tape.takes.first(where:{ $0.id == result.clip }), (0..<take.duration).contains(result.time) else { return nil }
        return result
    }
}

// Keep filtering, localized sorting and row indexing independent of hover,
// keyboard selection, transfer ticks and the act of revisiting the archive.
// The owner replaces this snapshot on any search, filter, label or file change.
@MainActor final class ShelfResults {
    let cards: [TapeCard]
    let positions: [UUID:SearchPosition]
    let sections: [String:[TapeCard]]
    let allFoldersMissing: Bool
    private let grouped: Bool
    private var lastLayout: (columns:Int, navigation:ShelfNavigation)?

    init(_ catalog: FamilyCatalog, entries: [UUID:ShelfEntry], search: String, filter: ShelfFilter) {
        let matches = catalog.visible(search:search,filter:filter,states:entries)
        cards = matches
        let query = search.trimmingCharacters(in:.whitespacesAndNewlines)
        var hits = [UUID:SearchPosition]()
        if !query.isEmpty {
            for tape in matches { hits[tape.id] = SearchPosition.unique(query,on:tape,entries:entries) }
        }
        positions = hits
        // A filter can show only missing folders on an otherwise healthy shelf.
        // Leave the warning off until every recording has a known state.
        let takes = catalog.tapes.lazy.flatMap(\.takes)
        allFoldersMissing = !takes.isEmpty && takes.allSatisfy { entries[$0.id]?.state == .missing }
        grouped = catalog.groupEras
        sections = catalog.groupEras ? Dictionary(grouping:matches) { $0.label.era } : ["":matches]
    }

    func layout(columns: Int) -> ShelfNavigation {
        if let lastLayout, lastLayout.columns == columns { return lastLayout.navigation }
        let rows = ShelfNavigation(cards,columns:columns,grouped:grouped)
        lastLayout = (columns,rows)
        return rows
    }
}

// Start a fresh row at every decade header. A global ±columns step skips
// tapes if the preceding decade ends in a partially occupied row.
struct ShelfNavigation {
    enum Direction { case left, right, up, down, first, last }
    let ids: [UUID]
    let rows: [Range<Int>]
    private var positions = [UUID:(row:Int,column:Int)]()

    init(_ cards: [TapeCard], columns: Int, grouped: Bool) {
        ids = cards.map(\.id)
        var lines = [Range<Int>]()
        var start = 0
        for i in cards.indices {
            if i > start && (i-start >= max(1,columns) || (grouped && cards[i].label.era != cards[i-1].label.era)) {
                lines.append(start..<i)
                start = i
            }
            positions[cards[i].id] = (lines.count,i-start)
        }
        if start < cards.count { lines.append(start..<cards.count) }
        rows = lines
    }

    func target(from id: UUID, _ direction: Direction) -> UUID? {
        guard let (row,column) = positions[id] else { return nil }
        let index = rows[row].lowerBound+column
        switch direction {
        case .left: return ids[max(0,index-1)]
        case .right: return ids[min(ids.count-1,index+1)]
        case .up,.down:
            let next = row + (direction == .up ? -1 : 1)
            guard rows.indices.contains(next) else { return id }
            return ids[min(rows[next].lowerBound+column,rows[next].upperBound-1)]
        case .first: return ids.first
        case .last: return ids.last
        }
    }
}
