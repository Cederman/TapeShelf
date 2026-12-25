// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Keep filtering, localized sorting and row indexing independent of hover,
// keyboard selection, transfer ticks and the act of revisiting the archive.
// The owner replaces this snapshot on any search, filter, label or file change.
@MainActor final class ShelfResults {
    let cards: [TapeCard]
    let sections: [String:[TapeCard]]
    private let grouped: Bool
    private var lastLayout: (columns:Int, navigation:ShelfNavigation)?

    init(_ catalog: FamilyCatalog, entries: [UUID:ShelfEntry], search: String, filter: ShelfFilter) {
        let matches = catalog.visible(search:search,filter:filter,states:entries)
        cards = matches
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
