// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import CoreGraphics

// Use the largest observation per bin, so a short sound in a long gap is
// still legible on a small screen. The two rows represent different units.
struct LevelTrace {
    struct Bin {
        var known = false
        var motion = 0.0
        var sound = 0.0
    }
    let bins: [Bin]
    init(_ activity: TapeActivity?, in span: Range<Int>) {
        guard let activity, !span.isEmpty else { bins = []; return }
        let count = min(1440,max(20,span.count/500))
        var values = Array(repeating:Bin(),count:count)
        for sample in activity.samples where sample.kind != .unknown && sample.endMS > span.lowerBound && sample.startMS < span.upperBound {
            let from = max(0,(sample.startMS-span.lowerBound)*count/span.count)
            let to = min(count-1,(sample.endMS-1-span.lowerBound)*count/span.count)
            guard from <= to else { continue }
            let movement = min(1,max(0,(sample.motion ?? 0)/16))
            let peak = min(1,max(0,((sample.peakDB ?? -72)+72)/72))
            for i in from...to {
                values[i].known = true
                values[i].motion = max(values[i].motion,movement)
                values[i].sound = max(values[i].sound,peak)
            }
        }
        bins = values
    }
}

// A cell describes one sample, never a duration of blue, black or lost video.
private struct FilmCell {
    let area: CGRect
    let time: Int
    let image: CGImage

    static func strip(_ tiles: [(time:Int,image:CGImage)], scale: TrackScale, band: CGFloat) -> [Self] {
        let span = scale.span
        let count = min(14,max(1,Int(scale.width/(band*1.12))))
        let cell = scale.width/CGFloat(count)
        var tilesByCell = [Self]()
        var cursor = 0
        for i in 0..<count {
            let start = span.lowerBound+i*span.count/count
            let end = span.lowerBound+(i+1)*span.count/count
            let mid = start+(end-start)/2
            var best: Int?
            while cursor < tiles.count && tiles[cursor].time < end {
                let t = tiles[cursor].time
                if t >= start && (best == nil || abs(t-mid) < abs(tiles[best!].time-mid)) { best = cursor }
                cursor += 1
            }
            guard let best else { continue }
            let area = CGRect(x:cell*CGFloat(i),y:24,width:cell,height:band)
            tilesByCell.append(Self(area:area,time:tiles[best].time,image:tiles[best].image))
        }
        return tilesByCell
    }
}

struct ActivityTrack: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var player: FamilyPlayer
    let notes: [RibbonNote]
    let plan: TapeEdits
    let trim: ClipRange
    let compact: Bool
    var canSwitchTools = true
    var chooseFlag: ((ChapterFlag) -> Void)?
    @State private var hovering: CGPoint?
    @State private var legend = false
    @FocusState private var focused: Bool
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var span: Range<Int> {
        let duration = max(1,player.length)
        guard desk.zoomed && duration > 60_000 else { return 0..<duration }
        let origin = max(0,min(duration-60_000,desk.centerMS-30_000))
        return origin..<(origin+60_000)
    }
    private var band: CGFloat { compact ? 29 : 50 }
    private var chart: CGFloat { desk.showsSignals ? (compact ? 30 : 42) : 0 }
    private var height: CGFloat { 24+band+chart+19 }
    private var gutter: CGFloat { style.large ? 78 : 68 }
    private var selection: Range<Int>? {
        if desk.page == .gaps, let row = desk.selectedGap(desk.gaps(plan)), row.start < row.end { return row.start..<row.end }
        if desk.page == .chapters, let time = desk.checkingStart { return time..<(time+1) }
        if desk.page == .chapters, let row = desk.selectedChapter(desk.chapters(plan)) { return row.atMS..<(row.atMS+1) }
        return nil
    }
    private var flags: [ChapterFlag] {
        let starts = desk.chapters(plan).map(ChapterFlag.start)
        let possible = plan.pending.map(ChapterFlag.possible)
        return (starts+possible).sorted { $0.id < $1.id }
    }

    private func scale(_ width: CGFloat) -> TrackScale {
        TrackScale(span:span,width:max(1,width-gutter-4))
    }

    var body: some View {
        let domain = span
        let h = height
        let stripeY: CGFloat = 24
        let soundY = stripeY + band
        GeometryReader { geo in
            let axis = scale(geo.size.width)
            let w = axis.width
            let tiles = desk.zoomed && !desk.focusTiles.isEmpty ? desk.focusTiles : desk.tiles
            let cells = FilmCell.strip(tiles,scale:axis,band:band)
            ZStack(alignment:.topLeading) {
                TrackInk(desk:desk,span:domain,band:band,chart:chart,trim:trim,cells:cells,flags:flags,
                         plan:plan,notes:notes,selection:selection,style:style)
                    .frame(width:w,height:h)
                    .offset(x:gutter)
                    .accessibilityHidden(true)
                Text("Chapters").font(style.note.weight(.medium)).foregroundStyle(Enamel.muted)
                    .frame(height:stripeY).accessibilityHidden(true)
                Group {
                    if chart > 0 {
                        Text("Motion").frame(height:chart/2).offset(y:soundY)
                        Text("Audio").frame(height:chart/2).offset(y:soundY+chart/2)
                    }
                }.font(style.note.weight(.medium)).foregroundStyle(Enamel.muted).accessibilityHidden(true)
                AtPlayhead(position:player.position) { ms in
                    if domain.lowerBound <= ms && ms <= domain.upperBound {
                        let pos = gutter+axis.x(ms)
                        if let frame = player.position.frame {
                            PlayheadFrame(sample:frame,wide:player.wide,band:band,x:axis.x(ms),width:w)
                                .id(ObjectIdentifier(frame.picture)).id(player.wide)
                                .offset(x:gutter,y:stripeY)
                        }
                        ZStack(alignment:.topLeading) {
                            Capsule().fill(Enamel.type).frame(width:2,height:band+chart+8)
                                .overlay(Capsule().strokeBorder(Enamel.night.opacity(0.35),lineWidth:0.5))
                                .shadow(color:.black,radius:1).offset(x:pos-1,y:stripeY-6)
                            Image(systemName:"arrowtriangle.down.fill").font(.system(size:10,weight:.bold))
                                .foregroundStyle(Enamel.type).offset(x:pos-5,y:stripeY-6)
                        }.accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
                if let hover = hovering {
                    let time = axis.time(hover.x-gutter)
                    let sample = cells.first { $0.area.contains(CGPoint(x:hover.x-gutter,y:hover.y)) }
                    let message = "Pointer " + Paper.time(time) + (sample.map { "  ·  Sample " + Paper.time($0.time) } ?? "")
                    Rectangle().fill(Enamel.type.opacity(0.7)).frame(width:1,height:band+chart)
                        .offset(x:gutter+axis.x(time),y:stripeY)
                    Text(message).font(style.code).padding(.horizontal,7).padding(.vertical,4)
                        .background(Enamel.night,in:Capsule()).foregroundStyle(Enamel.type)
                        .frame(width:min(400,w)).offset(x:max(gutter,min(geo.size.width-min(400,w),hover.x-min(400,w)/2)),y:stripeY+2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .frame(width:geo.size.width,height:h,alignment:.leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged {
                guard $0.startLocation.x >= gutter-5, $0.startLocation.y >= stripeY else { return }
                if player.running || player.auditioning { player.pause() }
                player.seek(axis.time($0.location.x-gutter))
            }.onEnded { drag in
                guard canSwitchTools, drag.startLocation.x >= gutter-5,
                      abs(drag.translation.width) < 4, abs(drag.translation.height) < 4 else { return }
                guard drag.startLocation.y >= stripeY else { return }
                let requested = axis.time(drag.location.x-gutter)
                if drag.location.y >= soundY-(chart == 0 ? 5 : 0) || desk.page == .gaps,
                          let row = desk.gaps(plan).first(where:{ $0.start <= requested && requested < $0.end }) {
                    desk.page = .gaps; desk.gapID = row.id
                }
            })
            .onContinuousHover { phase in
                if case let .active(point) = phase, point.x >= gutter, point.y >= stripeY { hovering = point }
                else { hovering = nil }
            }
        }.frame(height:h)
        .focusable(true).focused($focused).tapeFocus(focused)
        .onKeyPress(keys:[.leftArrow,.rightArrow]) { key in
            guard key.modifiers.isEmpty else { return .ignored }
            return player.stepFrame(key.key == .rightArrow ? 1 : -1) ? .handled : .ignored
        }
        .accessibilityRepresentation {
            AtPlayhead(position:player.position) { ms in
                Slider(value:Binding(get:{Double(ms)},set:{player.pause(); player.seek(Int($0))}),in:0...Double(max(1,player.length)))
                    .accessibilityLabel("Scrub recording")
                    .accessibilityValue(Spoken.time(ms,precise:true) + " of " + Spoken.time(player.length,precise:true))
                    .disabled(player.length == 0)
            }
        }
        .accessibilityAdjustableAction { player.stepFrame($0 == .increment ? 1 : -1) }
        .onReceive(player.position.$ms.dropFirst()) { point in
            if desk.zoomed && (point < span.lowerBound || (point >= span.upperBound && point < player.length)) { desk.centerMS = point }
        }
        .help("Drag to seek. Stars show moments and flags show chapters. Gold marks gaps to check, coral stripes show cuts and grey stripes show missing readings.")
        .overlay(alignment:.topLeading) {
            Button { legend.toggle() } label: {
                VStack(spacing:0) {
                    if !compact { Image(systemName:"info.circle") }
                    Text("Sampled").lineLimit(1)
                    Text("pictures").lineLimit(1)
                }
                .font(style.note.weight(.medium)).foregroundStyle(Enamel.muted)
                .frame(width:gutter-8,height:band-1)
                .background(Enamel.light,in:RoundedRectangle(cornerRadius:5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("How to read the timeline")
            .help("Sampled pictures show an overview. Click for the timeline key.")
            .popover(isPresented:$legend) {
                VStack(alignment:.leading,spacing:8) {
                    Text("Reading the timeline").font(style.title).tapeHeading()
                    Text("Each tile shows one sample. Pause or drag to see the picture at the playhead in a white border.")
                    Label("Jump to a chapter",systemImage:"flag.fill").foregroundStyle(Enamel.mint)
                    Label("Check a possible chapter",systemImage:"flag").foregroundStyle(Enamel.mint)
                    Label("Saved moment",systemImage:"star.fill").foregroundStyle(Enamel.gold)
                    Text("Gold marks sections to review. Grey stripes mean missing or unreliable readings. Coral stripes show cuts you chose.")
                }.font(style.label).fixedSize(horizontal:false,vertical:true).padding(15).frame(width:290)
            }
            .padding(.top,stripeY)
        }
        .overlay(alignment:.topLeading) {
            GeometryReader { geo in
                if let chooseFlag {
                    ChapterFlags(flags:flags,scale:scale(geo.size.width),choose:chooseFlag)
                        .disabled(!canSwitchTools).offset(x:gutter)
                }
            }.frame(height:stripeY)
        }
        .animation(reduced ? nil : TapeMotion.settle,value:desk.zoomed)
    }
}

// The player clock overlays this track. Moving it never requires refreshing
// filmstrip pixels, fetching a file or reading an audio packet.
private struct TrackInk: View {
    @ObservedObject var desk: ReviewDesk
    let span: Range<Int>
    let band, chart: CGFloat
    let trim: ClipRange
    let cells: [FilmCell]
    let flags: [ChapterFlag]
    let plan: TapeEdits
    let notes: [RibbonNote]
    let selection: Range<Int>?
    let style: ReadingStyle
    var body: some View {
        let samples = chart > 0 ? desk.trace(for:span).bins : []
        let cutIDs = Set(plan.removals.compactMap(\.candidateMS))
        Canvas { g,bounds in
            let width = bounds.width, top: CGFloat = 24, bottom = top+band+chart
            let axis = TrackScale(span:span,width:width)
            func x(_ ms: Int) -> CGFloat { axis.x(ms) }
            func bar(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ color: Color) {
                guard w > 0, h > 0 else { return }
                g.fill(Path(CGRect(x:x,y:y,width:w,height:h)),with:.color(color))
            }
            func hatch(_ area: CGRect,_ color: Color, _ step: CGFloat) {
                var clip = g
                clip.clip(to:Path(area))
                var path = Path()
                for px in stride(from:area.minX-area.height,through:area.maxX,by:step) {
                    path.move(to:CGPoint(x:px,y:area.maxY))
                    path.addLine(to:CGPoint(x:px+area.height,y:area.minY))
                }
                clip.stroke(path,with:.color(color),lineWidth:1.2)
            }
            func label(_ name: String,_ center: CGPoint) {
                let t = g.resolve(Text(name).font(style.code).foregroundColor(Enamel.muted))
                let size = t.measure(in:CGSize(width:width,height:max(band,chart)))
                bar(center.x-size.width/2-5,center.y-size.height/2-1,size.width+10,size.height+2,Enamel.night)
                g.draw(t,at:center,anchor:.center)
            }
            func tag(_ title: String, _ left: CGFloat, _ length: CGFloat, _ color: Color) {
                guard length >= 58, !cells.isEmpty else { return }
                let string = g.resolve(Text(title).font(style.note.weight(.semibold)).foregroundColor(color))
                let size = string.measure(in:CGSize(width:400,height:24))
                guard size.width+12 < length else { return }
                let rect = CGRect(x:left+(length-size.width-12)/2,y:top+(band-size.height-5)/2,
                                  width:size.width+12,height:size.height+5)
                g.fill(Path(roundedRect:rect,cornerRadius:4),with:.color(Enamel.night.opacity(0.94)))
                g.draw(string,at:CGPoint(x:rect.midX,y:rect.midY),anchor:.center)
            }
            func symbol(_ name: String,_ position: CGFloat,_ tint: Color) {
                var image = g.resolve(Image(systemName:name))
                image.shading = .color(tint)
                let left = min(width-14,max(0,position-7))
                bar(left,top,14,14,Enamel.night.opacity(0.82))
                g.draw(image,in:CGRect(x:left+1,y:top+1,width:12,height:12))
            }
            let theater = CGRect(x:0,y:top,width:width,height:band)
            bar(0,top,width,band,Enamel.light)
            for tile in cells {
                let area = tile.area.insetBy(dx:0.5,dy:0)
                var crop = g
                crop.clip(to:Path(area))
                let drawW = max(area.width,area.height*4/3), drawH = drawW*0.75
                crop.draw(Image(decorative:tile.image,scale:1),in:CGRect(x:area.midX-drawW/2,y:area.midY-drawH/2,width:drawW,height:drawH))
            }
            let mid = top+band
            bar(0,mid,width,chart,Enamel.night)
            if !samples.isEmpty {
                let unit = width/CGFloat(samples.count)
                var movement = Path(), peaks = Path()
                var unknown: CGFloat?
                for (i,s) in samples.enumerated() {
                    let left = unit*CGFloat(i)
                    if !s.known { if unknown == nil { unknown = left }; continue }
                    if let origin = unknown {
                        hatch(CGRect(x:origin,y:mid,width:left-origin,height:chart),Enamel.muted.opacity(0.4),6)
                        unknown = nil
                    }
                    let high = max(1,s.motion*(chart/2-3))
                    movement.addRect(CGRect(x:left,y:mid+chart/2-1-high,width:max(1,unit-0.45),height:high))
                    let audio = max(1,s.sound*(chart/2-3))
                    peaks.addRect(CGRect(x:left,y:mid+chart*0.75-audio/2,width:max(1,unit-0.45),height:audio))
                }
                if let origin = unknown { hatch(CGRect(x:origin,y:mid,width:width-origin,height:chart),Enamel.muted.opacity(0.4),6) }
                g.fill(movement,with:.color(Enamel.mint.opacity(0.87)))
                g.fill(peaks,with:.color(Enamel.type.opacity(0.76)))
            }
            for item in desk.activity?.runs ?? [] where item.startMS < span.upperBound && item.endMS > span.lowerBound {
                let a = x(item.startMS), w = max(2,x(item.endMS)-a)
                let isKept = plan.kept.contains(item.id)
                let tint = isKept ? Enamel.muted : Enamel.gold
                bar(a,mid,w,chart,tint.opacity(isKept ? 0.11 : 0.21))
                bar(a,chart > 0 ? mid : mid-2,w,2,tint)
                if chart > 0 && !cutIDs.contains(item.id) { tag(isKept ? "Keep" : item.label,a,w,tint) }
            }
            for n in notes where span.contains(n.time) {
                if n.kind == .moment { symbol("star.fill",x(n.time),Enamel.gold) }
                else if n.kind == .flagged { bar(x(n.time),bottom-2,max(2,x(n.through ?? n.time)-x(n.time)),2,Enamel.gold) }
                else { bar(x(n.time),bottom-6,1,6,Enamel.type) }
            }
            for group in FlagGroup.visible(flags,scale:axis) {
                if group.items.count == 1 {
                    bar(x(group.id),top,1,group.first.confirmed ? band : 5,Enamel.mint)
                } else {
                    // A dense group needs a few short ticks. Drawing every
                    // line through the picture obscures the filmstrip.
                    var lastTick: CGFloat = -4
                    for flag in group.items where x(flag.id)-lastTick >= 4 {
                        lastTick = x(flag.id)
                        bar(lastTick,top,1,5,Enamel.mint)
                    }
                }
            }
            for cut in plan.removals where cut.cut.startMS < span.upperBound && cut.cut.endMS > span.lowerBound {
                let a = x(cut.cut.startMS), w = max(3,x(cut.cut.endMS)-a)
                bar(a,top,w,band+chart,Enamel.night.opacity(0.62))
                hatch(CGRect(x:a,y:top,width:w,height:band+chart),Enamel.flame,7)
                bar(a,bottom-3,w,3,Enamel.flame)
                tag("Cut  −"+Paper.length(cut.cut.endMS-cut.cut.startMS),a,w,Enamel.flame)
            }
            if trim.trimmed {
                let start = x(trim.start), end = x(trim.end ?? span.upperBound)
                bar(0,top,start,band+chart,Enamel.night.opacity(0.75))
                bar(end,top,width-end,band+chart,Enamel.night.opacity(0.75))
                bar(start,top,2,band+chart,Enamel.mint)
                bar(end-1,top,2,band+chart,Enamel.mint)
            }
            if cells.isEmpty {
                label(desk.loadingFilm ? "Loading pictures…" : "Picture samples unavailable",CGPoint(x:width/2,y:theater.midY))
            }
            if chart > 0 && samples.isEmpty {
                label(desk.readingLog ? "Reading signal log…" : "No verified signal log",CGPoint(x:width/2,y:mid+chart/2))
            }
            if let selection, selection.overlaps(span) {
                let a = x(selection.lowerBound), w = max(3,x(selection.upperBound)-a)
                g.stroke(Path(CGRect(x:a,y:top,width:w,height:band+chart)),with:.color(Enamel.gold),lineWidth:2)
            }
            let ticks = max(2,Int(width/(span.count < 10_000 ? 150 : 132)))
            for i in 0...ticks {
                let moment = span.lowerBound+i*span.count/ticks
                let t = Text(span.count < 10_000 ? Paper.time(moment) : ArchiveSession.time(moment)).font(style.code).foregroundColor(Enamel.muted)
                g.draw(t,at:CGPoint(x:x(moment),y:bottom+11),anchor:i == 0 ? .leading : i == ticks ? .trailing : .center)
            }
        }
    }
}
