// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// The section lane shares the ruler's source coordinates. It deliberately
// has different hit targets: selecting a clip never scrubs the recording.
struct SectionStrip: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var drag: TrimDrag
    let clip: TakeLink
    let pieces: [EditSection]
    @Environment(\.readingStyle) private var style
    @FocusState private var focused: Bool
    private var selected: Int? { pieces.firstIndex { $0.range == desk.sectionRange } }
    private var gutter: CGFloat { TrackScale.gutter(large:style.large) }
    private var height: CGFloat { style.large ? 26 : 23 }

    private func describe(_ item: EditSection) -> String {
        (item.excluded ? "Excluded" : "Kept") + "  " + Paper.clock(item.id,precise:true) + " – " +
            Paper.clock(item.range.upperBound,precise:true)
    }

    private func select(_ index: Int) {
        guard pieces.indices.contains(index), desk.canCut(model) else { return }
        let section = pieces[index]
        desk.sectionRange = section.range
        if !desk.viewport(clip.duration).overlaps(section.range) { desk.centerMS = section.id }
        focused = true
    }

    private var list: some View {
        TapeMenu(name:"Select section",value:selected.map { describe(pieces[$0]) } ?? "No selection",radius:5) {
            Button("Previous Section") { select((selected ?? pieces.count)-1) }.disabled(selected == 0)
            Button("Next Section") { select((selected ?? -1)+1) }.disabled(selected == pieces.count-1)
            Divider()
            // Keep a very long project keyboard navigable without putting
            // thousands of view objects in its timeline.
            let start = min(max(0,(selected ?? 0)-12),max(0,pieces.count-25))
            ForEach(start..<min(pieces.count,start+25),id:\.self) { i in
                Button { select(i) } label: {
                    if selected == i { Label(describe(pieces[i]),systemImage:"checkmark") }
                    else { Text(describe(pieces[i])) }
                }
            }
        } label: {
            HStack(spacing:3) {
                Text("Sections")
                Image(systemName:"chevron.down").imageScale(.small)
            }.font(style.note.weight(.medium)).foregroundStyle(Enamel.muted)
        }
        .help("Select a section without moving the playhead.")
    }

    var body: some View {
        let span = desk.viewport(clip.duration)
        let first = pieces.first(where:{ !$0.excluded })?.id ?? 0
        let last = pieces.last(where:{ !$0.excluded })?.range.upperBound ?? clip.duration
        let preview = drag.preview
        let left = preview.flatMap { $0.edge == .start ? $0.boundary : nil } ?? first
        let right = preview.flatMap { $0.edge == .end ? $0.boundary : nil } ?? last
        GeometryReader { geo in
            let axis = TrackScale.ruler(span,width:geo.size.width,large:style.large)
            HStack(spacing:0) {
                list.frame(width:gutter,alignment:.leading)
                ZStack(alignment:.leading) {
                    paint(axis,first:left,last:right)
                    SectionInput(desk:desk,model:model,axis:axis,start:first,end:last,select:{ time in
                        if let i = pieces.firstIndex(where:{ $0.range.contains(time) }) { select(i) }
                    }).accessibilityHidden(true)
                    if let preview {
                        let time = Paper.time(preview.boundary)
                        Text((preview.edge == .start ? "Start  " : "End  ") + time)
                            .font(style.code).padding(.horizontal,7).padding(.vertical,4)
                            .background(Enamel.night,in:Capsule()).foregroundStyle(Enamel.mint)
                            .fixedSize().offset(x:min(axis.width-170,max(0,axis.x(preview.boundary)-80)),y:-height-3)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width:axis.width,height:height)
                .focusable().focused($focused).tapeFocus(focused,radius:5)
                .onKeyPress(keys:[.leftArrow,.rightArrow]) { key in
                    guard key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else { return .ignored }
                    select(key.key == .leftArrow ? (selected ?? pieces.count)-1 : (selected ?? -1)+1)
                    return .handled
                }
                .accessibilityElement(children:.ignore)
                .accessibilityLabel("Timeline section")
                .accessibilityValue(selected.map { describe(pieces[$0]) } ?? "No selection")
                .accessibilityAdjustableAction { direction in
                    select(direction == .increment ? (selected ?? -1)+1 : (selected ?? pieces.count)-1)
                }
                .help("Click a section to select it. Drag a mint handle to trim. Press Escape to cancel a drag.")
            }
        }
        .frame(height:height)
        .disabled(!desk.canCut(model))
    }

    private func paint(_ axis: TrackScale,first: Int,last: Int) -> some View {
        let selected = desk.sectionRange
        let font = style.note.weight(.semibold)
        return Canvas { g,bounds in
            let h = bounds.height
            for piece in pieces where piece.range.overlaps(axis.span) {
                let x = axis.x(piece.id), w = axis.x(piece.range.upperBound)-x
                let area = CGRect(x:x+0.75,y:1,width:max(1,w-1.5),height:h-2)
                let active = piece.range == selected
                let color = piece.excluded ? Enamel.flame : Enamel.mint
                let box = Path(roundedRect:area,cornerRadius:min(4,w/3))
                g.fill(box,with:.color(color.opacity(active ? 0.30 : 0.11)))
                g.stroke(box,with:.color(active ? Enamel.type : color.opacity(0.65)),lineWidth:active ? 2 : 1)
                guard w > 38 else { continue }
                let length = Paper.clock(piece.range.count,precise:true)
                let name = pieces.count == 1 ? "Drag the edges to trim" : piece.excluded ? "Excluded" : "Kept"
                for title in [name + "  ·  " + length,name,length] {
                    let text = g.resolve(Text(title).font(font).foregroundColor(active ? Enamel.type : color))
                    if text.measure(in:CGSize(width:400,height:h)).width < w-28 {
                        g.draw(text,at:CGPoint(x:area.midX,y:h/2))
                        break
                    }
                }
            }
            if let preview = drag.preview {
                let x = axis.x(preview.boundary)
                let area = CGRect(x:preview.edge == .start ? 0 : x,y:0,
                                  width:preview.edge == .start ? x : bounds.width-x,height:h)
                g.fill(Path(area),with:.color(Enamel.flame.opacity(0.45)))
            }
            for (edge,t) in [(TrimEdge.start,first),(.end,last)] where t >= axis.span.lowerBound && t <= axis.span.upperBound {
                let x = min(bounds.width-11,max(0,axis.x(t)-(edge == .start ? 0 : 11)))
                g.fill(Path(roundedRect:CGRect(x:x,y:0,width:11,height:h),cornerRadius:3),with:.color(Enamel.mint))
                for dx: CGFloat in [3.5,6.5] {
                    g.fill(Path(CGRect(x:x+dx,y:5,width:1,height:h-10)),with:.color(Enamel.night))
                }
            }
        }
    }
}

private struct SectionInput: NSViewRepresentable {
    let desk: ReviewDesk
    let model: ShelfModel
    let axis: TrackScale
    let start, end: Int
    let select: (Int) -> Void
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.input = self
        view.window?.invalidateCursorRects(for:view)
    }

    final class Surface: NSView {
        var input: SectionInput?
        private var press: (x:CGFloat,edge:TrimEdge?,time:Int,axis:TrackScale)?
        private var dragging = false

        private func handles() -> [(edge:TrimEdge,x:CGFloat)] {
            guard let input else { return [] }
            return [(TrimEdge.start,input.start),(.end,input.end)].compactMap { edge,t in
                guard input.axis.span.lowerBound <= t && t <= input.axis.span.upperBound else { return nil }
                let center = input.axis.x(t)+(edge == .start ? 5.5 : -5.5)
                return (edge,min(bounds.width-5.5,max(5.5,center)))
            }
        }
        override func resetCursorRects() {
            for (_,x) in handles() {
                addCursorRect(bounds.intersection(CGRect(x:x-9,y:0,width:18,height:bounds.height)),cursor:.resizeLeftRight)
            }
        }
        override func viewWillMove(toWindow window: NSWindow?) {
            cancel()
            NotificationCenter.default.removeObserver(self,name:NSWindow.didResignKeyNotification,object:self.window)
            if let window {
                NotificationCenter.default.addObserver(self,selector:#selector(cancel),name:NSWindow.didResignKeyNotification,object:window)
            }
            super.viewWillMove(toWindow:window)
        }
        @objc private func cancel() {
            if let input, dragging { input.desk.finishTrim(input.model,commit:false) }
            press = nil
            dragging = false
        }
        override func mouseDown(with event: NSEvent) {
            guard let input, input.desk.canCut(input.model) else { return }
            let x = convert(event.locationInWindow,from:nil).x
            let hit = handles().filter { abs($0.x-x) <= 9 }.min { abs($0.x-x) < abs($1.x-x) }
            let t = hit.map { $0.edge == .start ? input.start : input.end } ?? input.axis.time(x)
            press = (x,hit?.edge,t,input.axis)
        }
        override func mouseDragged(with event: NSEvent) {
            guard let input, let press, let edge = press.edge else { return }
            let delta = convert(event.locationInWindow,from:nil).x-press.x
            if !dragging {
                guard abs(delta) >= 3 else { return }
                input.desk.beginTrim(edge,in:input.model,from:press.time)
                dragging = true
            }
            input.desk.moveTrim(to:press.axis.time(press.axis.x(press.time)+delta),in:input.model)
        }
        override func mouseUp(with event: NSEvent) {
            defer { press = nil; dragging = false }
            guard let input, let press else { return }
            if dragging {
                mouseDragged(with:event)
                input.desk.finishTrim(input.model,commit:true)
            } else {
                input.select(min(press.axis.time(press.x),input.model.player.length-1))
            }
        }
    }
}
