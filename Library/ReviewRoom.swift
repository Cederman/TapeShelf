// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Only appears in the absence of a playable copy. This scene must never
// obscure actual media or stand in for a frame of the recording.
struct ReviewRoom: View {
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let message: String?
    let height: CGFloat
    let job: ReviewJob?
    let makeCopy: () -> Void
    @Environment(\.readingStyle) private var style
    private var compact: Bool { height < 240 }
    private var state: TakeState { model.entry(for:clip)?.state ?? .missing }
    private var heading: String {
        switch state {
        case .missing: return "Locate the recording"
        case .changed: return "Find this recording"
        case .unfinished,.incomplete: return "Recover this clip"
        case .busy: return "Saving this clip"
        case .review,.ready: return message == nil ? "Watch this tape" : "Check the viewing copy"
        }
    }
    private var detail: String {
        switch state {
        case .missing: return model.alternate != nil ? "Choose the folder with this project and its original files." :
            "Connect the drive and choose Refresh. If you moved the recording, choose Locate Recording."
        case .changed: return "Choose the recording folder containing the matching originals."
        case .unfinished,.incomplete: return "Open the recovery tools or locate a complete recording folder."
        case .busy: return "Refresh Archive once the file checks finish."
        case .review,.ready: return message ?? (compact ? "Create a viewing copy to play, scrub and save stills." : "Make a full viewing copy to play, scrub and save stills. Your original stays intact.")
        }
    }

    @ViewBuilder private var actions: some View {
        switch state {
        case .missing,.changed:
            if state == .missing && model.alternate == nil {
                Button("Refresh") { model.refresh() }
            }
            Button("Locate Recording…") { model.locate(clip) }
        case .unfinished,.incomplete:
            Button("Open in Viewfinder") { model.restore(clip) }
            Button("Locate Recording…") { model.locate(clip) }.buttonStyle(DeckButton(compact:true))
        case .busy: EmptyView()
        case .review,.ready:
            Button(action:makeCopy) {
                Label(message == nil ? "Make Viewing Copy…" : "Make New Copy…",systemImage:"play.fill")
            }
            .help("Make a complete 50p MP4 from the saved master files")
        }
    }

    var body: some View {
        if let job {
            ExportTimeline(job:job) { value,_ in room(value) }
        } else { room(nil) }
    }

    private func room(_ progress: MovieProgress?) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let narrow = w < 500 || style.large && w < 570
            let tall = height > w
            let caption = tall ? height - ReviewBackdrop.artHeight(geo.size)*0.78 : height
            let inset: CGFloat = compact ? 16 : 24
            let column = progress == nil ? max(200,w*(narrow ? 0.58 : 0.45)) : w*0.55-inset
            let width = tall ? w - 2*inset : min(column,320)
            ZStack(alignment:.topLeading) {
                ReviewBackdrop(progress:progress)
                if !tall {
                    LinearGradient(stops:[
                        .init(color:Enamel.night.opacity(0.94),location:0),
                        .init(color:Enamel.night.opacity(0.82),location:narrow ? 0.47 : 0.33),
                        .init(color:Enamel.night.opacity(0.05),location:narrow && progress == nil ? 0.78 : 0.58)
                    ],startPoint:.leading,endPoint:.trailing)
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:compact ? 8 : 13) {
                        if let progress {
                            ExportLegend(value:progress,compact:compact || caption < 190 || width < 220)
                        } else {
                            Text(heading).font(Paper.title(compact ? 18 : style.large ? 25 : 23)).tapeHeading()
                            Text(detail).font(compact ? style.label : style.body).lineSpacing(2)
                                .foregroundStyle(Enamel.type.opacity(0.92)).fixedSize(horizontal:false,vertical:true)
                            VStack(alignment:.leading,spacing:7) { actions }
                                .buttonStyle(DeckButton(finish:.primary,compact:compact))
                                .disabled(model.fileBusy)
                        }
                    }
                    .frame(maxWidth:.infinity,minHeight:max(0,caption - (compact ? 24 : 38)),alignment:.leading)
                    .padding(.vertical,compact ? 12 : 19)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width:max(0,width),height:caption)
                .padding(.leading,inset)
            }
        }
        .foregroundStyle(Enamel.type)
    }
}

// The same reading drives the three colours and their labels. The
// window's ExportMeter already announces the current operation and amount.
private struct ExportLegend: View {
    let value: MovieProgress
    let compact: Bool
    @Environment(\.readingStyle) private var style

    var body: some View {
        let steps = value.lossless ? ["Prepare","Copy tracks","Verify MKV"] :
            ["Make MP4","Check playback","Verify originals"]
        let title = value.lossless ? "Exporting MKV" : "Exporting MP4"
        Text(value.cancelling ? "Cancelling…" : title)
            .font(Paper.title(compact ? 18 : style.large ? 25 : 23)).tapeHeading()
        VStack(alignment:.leading,spacing:compact ? 5 : 8) {
            ForEach(steps.indices,id:\.self) { i in
                let finished = value.pass > i+1 || value.stage == .published
                let active = value.pass == i+1 && !finished
                let ink = Enamel.stripe[i]
                HStack(spacing:7) {
                    Image(systemName:finished ? "checkmark.circle.fill" : active ? "circle.inset.filled" : "circle")
                        .foregroundStyle(ink).frame(width:16)
                    Text(steps[i]).fontWeight(active ? .semibold : .regular)
                        .foregroundStyle(active ? Enamel.type : Enamel.muted)
                    if active && value.total > 0 && !value.cancelling {
                        Text("\(Int(value.fraction*100))%").monospacedDigit().foregroundStyle(Enamel.type)
                    }
                }
            }
        }
        .font(compact ? style.label : style.body)
        .fixedSize(horizontal:false,vertical:true)
        .accessibilityHidden(true)
    }
}

// With the chapter inspector open the picture can be taller than wide.
// Put the caption above the set before the screen would crop off the right.
struct ReviewBackdrop: View {
    let progress: MovieProgress?

    static func artHeight(_ size: CGSize) -> CGFloat {
        size.height > size.width ? min(size.width,size.height*0.72) : size.height
    }

    var body: some View {
        GeometryReader { geo in
            let tall = geo.size.height > geo.size.width
            let anchor = UnitPoint(x:tall ? 1 : 0.45,y:0.44)
            Landscape(painting:.room,alignment:anchor,animate:false,export:progress)
                .overlay {
                    if tall {
                        LinearGradient(stops:[.init(color:Enamel.night,location:0),
                                              .init(color:.clear,location:0.32)],
                                       startPoint:.top,endPoint:.bottom)
                    }
                }
                .frame(height:Self.artHeight(geo.size))
                .frame(maxHeight:.infinity,alignment:.bottom)
        }
        .background(Enamel.night)
    }
}

struct TelevisionProgress: View {
    let value: MovieProgress
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.readingStyle) private var style

    var body: some View {
        GeometryReader { geo in
            // Register the glass in Evening.png before aspect-fill crops it.
            let scale = geo.size.width/1536
            TubeMeter(level:value.reelShare,strong:style.strong)
                .frame(width:344*scale,height:288*scale)
                .position(x:1012*scale,y:432*scale)
                .animation(reduced || value.cancelling ? nil : .linear(duration:0.18),value:value.reelShare)
        }.accessibilityHidden(true)
    }
}

// One measured pass per colour. Only interpolate between real readings.
// A stalled job leaves both the raster and its reflection still.
private struct TubeMeter: View, Animatable {
    var level: Double
    let strong: Bool
    @Environment(\.displayScale) private var displayScale
    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        Canvas { g,size in
            let scale = size.width/344
            guard scale > 0 else { return }
            // The cabinet is seen slightly from the left. The right edge
            // of the raster is taller. Rows bow away from the tube centre.
            func point(_ x: Double,_ y: Double) -> CGPoint {
                let u = 2*x-1
                let px = 172 + u*(119 - 4*y*y) + y*0.9
                let py = 145 - 3*u + y*(43 + 2.3*u - 5*u*u)
                return CGPoint(x:px*scale,y:py*scale)
            }
            func band(_ start: Double,_ end: Double,_ row: Double,_ half: Double) -> Path {
                var path = Path()
                path.move(to:point(start,row-half))
                func edge(_ a: Double,_ b: Double,_ y: Double) {
                    let p = point(a,y), q = point(b,y), mid = point((a+b)/2,y)
                    path.addQuadCurve(to:q,control:CGPoint(x:2*mid.x-(p.x+q.x)/2,y:2*mid.y-(p.y+q.y)/2))
                }
                edge(start,end,row-half)
                path.addLine(to:point(end,row+half))
                edge(end,start,row+half)
                path.closeSubpath()
                return path
            }
            let lines = max(2,Int((23*scale*displayScale/2.5).rounded()))
            let pitch = 0.54/Double(lines)
            for i in 0..<3 {
                let fill = min(1,max(0,level*3-Double(i)))
                let row = Double(i-1), ink = Enamel.stripe[i]
                let track = band(0,1,row,0.27)
                g.fill(track,with:.color(ink.opacity(strong ? 0.13 : 0.065)))
                guard fill > 0 else { continue }
                let stripe = band(0,fill,row,0.27)
                if !strong {
                    var halo = g
                    halo.addFilter(.blur(radius:14*scale))
                    halo.fill(stripe,with:.color(ink.opacity(0.53)))
                }
                // Raster lines follow the same curve as the luminous core.
                // Screen blending keeps the painted window visible in the glass.
                g.fill(stripe,with:.color(ink.opacity(strong ? 0.82 : 0.52)))
                for line in 0..<lines {
                    let y = row - 0.27 + (Double(line)+0.5)*pitch
                    g.fill(band(0,fill,y,pitch*0.32),with:.color(ink.opacity(0.95)))
                }
            }
        }
        .saturation(1.35)
        .blendMode(.screen)
    }
}
