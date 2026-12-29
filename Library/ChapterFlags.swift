// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct TrackScale {
    let span: Range<Int>
    let width: CGFloat
    static let overhang: CGFloat = 8
    static func gutter(large: Bool) -> CGFloat { large ? 78 : 68 }
    static func ruler(_ span: Range<Int>, width: CGFloat, large: Bool) -> Self {
        Self(span:span,width:max(1,width-gutter(large:large)-overhang))
    }

    func x(_ ms: Int) -> CGFloat {
        min(1,max(0,CGFloat(ms-span.lowerBound)/CGFloat(span.count)))*width
    }

    func time(_ x: CGFloat) -> Int {
        let fraction = min(1,max(0,x/max(1,width)))
        return span.lowerBound + Int((fraction*CGFloat(span.count)).rounded())
    }
}

enum ChapterFlag: Identifiable {
    case start(ChapterChoice)
    case possible(TapeEdits.Possible)

    var id: Int {
        switch self {
        case .start(let row): return row.atMS
        case .possible(let item): return item.atMS
        }
    }
    var name: String {
        switch self {
        case .start(let row): return row.label
        case .possible: return "Possible chapter"
        }
    }
    var confirmed: Bool {
        if case .start = self { return true }
        return false
    }
    var action: String { confirmed ? "Jump to start" : "Check start" }
    var label: String { name + " · " + Paper.time(id) }
    var spoken: String { name + ", " + Spoken.time(id,precise:true) }
    var icon: String { confirmed ? "flag.fill" : "flag" }
}

struct FlagGroup: Identifiable {
    let first: ChapterFlag
    var items: [ChapterFlag]
    var id: Int { first.id }
    var hint: String {
        if items.count == 1 { return first.label + " · " + first.action }
        return "\(items.count) chapter flags · " + Paper.time(id) + " to " + Paper.time(items.last!.id) + " · Choose a start"
    }

    // Group by available screen space, never by recording time. A zoom
    // separates flags without changing their order or their destinations.
    static func visible(_ flags: [ChapterFlag], scale: TrackScale) -> [Self] {
        var groups = [Self]()
        for flag in flags where scale.span.contains(flag.id) {
            if let last = groups.last?.id, scale.x(flag.id)-scale.x(last) < 36 {
                groups[groups.count-1].items.append(flag)
            } else {
                groups.append(Self(first:flag,items:[flag]))
            }
        }
        // Keep the last hit target inside the window at maximum zoom.
        if groups.count > 1, let last = groups.last, scale.width-scale.x(groups[groups.count-2].id) < 48 {
            groups.removeLast()
            groups[groups.count-1].items.append(contentsOf:last.items)
        }
        return groups
    }
}

struct ChapterFlags: View {
    let flags: [ChapterFlag]
    let scale: TrackScale
    let choose: (ChapterFlag) -> Void
    @State private var hovering: Int?
    @FocusState private var focused: Int?
    @Environment(\.readingStyle) private var style

    var body: some View {
        let groups = FlagGroup.visible(flags,scale:scale)
        ZStack(alignment:.topLeading) {
            ForEach(groups) { group in
                let clustered = group.items.count > 1
                let half: CGFloat = clustered ? 17 : 12
                let center = min(scale.width-half,max(half-10,scale.x(group.id)))
                Group {
                    if clustered { menu(group) }
                    else { button(group.first) }
                }
                .help(group.hint)
                .onHover { inside in
                    if inside { hovering = group.id }
                    else if hovering == group.id { hovering = nil }
                }
                .offset(x:center-half)
            }
            if let id = hovering ?? (FocusCues.visible(focused != nil) ? focused : nil),
               let group = groups.first(where:{ $0.id == id }) {
                let w = min(scale.width,420)
                Text(group.hint)
                    .font(style.label.weight(.medium)).lineLimit(3).fixedSize(horizontal:false,vertical:true)
                    .padding(.horizontal,9).padding(.vertical,5)
                    .foregroundStyle(Enamel.type)
                    .background(Enamel.night,in:RoundedRectangle(cornerRadius:6))
                    .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Enamel.mint))
                    .frame(width:w)
                    .offset(x:max(0,min(scale.width-w,scale.x(id)-w/2)),y:24)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .frame(width:scale.width,height:24,alignment:.topLeading)
    }

    private func button(_ flag: ChapterFlag) -> some View {
        Button {
            choose(flag)
            // An accessibility press can leave keyboard focus in the sidebar.
            // Keep Space on playback after jumping to a confirmed start.
            if flag.confirmed { focused = flag.id }
        } label: {
            Image(systemName:flag.icon).font(.system(size:13,weight:.semibold))
                .foregroundStyle(Enamel.mint)
                .frame(width:24,height:24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(true).focused($focused,equals:flag.id).tapeFocus(focused == flag.id,radius:5)
        .focusedValue(\.chapterTools,!flag.confirmed)
        .onKeyPress(.return) { choose(flag); return .handled }
        .accessibilityLabel(flag.spoken)
        .accessibilityHint(flag.action)
    }

    private func menu(_ group: FlagGroup) -> some View {
        TapeMenu(name:Spoken.count(group.items.count,"chapter flag"),value:"Choose a start",radius:5) {
            ForEach(group.items) { flag in
                Button {
                    if flag.confirmed { focused = nil }
                    choose(flag)
                } label: { Label(flag.label,systemImage:flag.icon) }
                .accessibilityLabel(flag.spoken).accessibilityHint(flag.action)
            }
        } label: {
            HStack(spacing:2) {
                Image(systemName:group.items.contains(where:\.confirmed) ? "flag.fill" : "flag")
                Text(String(group.items.count)).monospacedDigit()
            }
            .font(style.note.bold()).lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(Enamel.mint)
            .frame(width:34,height:22)
            .background(Enamel.light,in:RoundedRectangle(cornerRadius:5))
            .contentShape(Rectangle())
        }
        .focused($focused,equals:group.id)
        .focusedValue(\.chapterTools,true)
    }
}
