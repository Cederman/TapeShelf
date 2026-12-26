// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// The wheels move only as the recorder receives new samples. Fixed outer
// tape packs avoid suggesting we know how much tape is on either spindle.
struct DeckCartridge: View {
    let progress: CaptureProgress?
    // When exporting, the two reels indicate file work, never tape position.
    var export: MovieProgress?
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var turn: Double {
        guard let progress, !reduced else { return 0 }
        return Double(max(progress.video * 40,progress.audio / 48))*0.103
    }
    private var running: Bool {
        if let export { return export.stage != .published && !export.cancelling }
        return progress?.phase == .writing
    }
    private var light: Color {
        if let export { return Enamel.stripe[export.pass-1] }
        switch progress?.phase {
        case .writing: return Enamel.flame
        case .armed,.finishing,.interrupted: return Enamel.gold
        case .verified: return Enamel.mint
        default: return Enamel.muted.opacity(0.6)
        }
    }

    var body: some View {
        ZStack {
            Canvas { g,b in
                g.scaleBy(x:b.width/100,y:b.height/51)
                func rect(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ r:CGFloat) -> Path {
                    Path(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerRadius:r)
                }
                let outer = rect(0.7,0.7,98.6,49.6,5)
                g.fill(outer,with:.linearGradient(Gradient(colors:[Color(white:0.31),Enamel.night,Color(white:0.04)]),startPoint:.zero,endPoint:CGPoint(x:18,y:50)))
                g.stroke(outer,with:.color(.white.opacity(0.4)),lineWidth:0.8)
                for j in 0...2 {
                    g.fill(rect(6,4+CGFloat(j)*1.6,88,0.8,0.4),with:.color(.black.opacity(0.58)))
                    g.fill(rect(9,43+CGFloat(j)*1.5,82,0.7,0.3),with:.color(.white.opacity(0.15)))
                }
                let glass = rect(5,9,90,31,3)
                g.fill(glass,with:.color(.black.opacity(0.9)))
                g.stroke(glass,with:.color(.white.opacity(0.25)),lineWidth:0.75)
                for x in [22,78] where export == nil {
                    let p = CGPoint(x:x,y:25)
                    for i in 0...5 {
                        let r = CGFloat(14-i)
                        let rim = Path(ellipseIn:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
                        g.stroke(rim,with:.color(.white.opacity(i%2==0 ? 0.21 : 0.08)),lineWidth:0.8)
                    }
                }
                let paper = rect(38,11,24,27,1.5)
                g.fill(paper,with:.linearGradient(Gradient(colors:[Paper.sheet,Paper.kraft]),startPoint:CGPoint(x:42,y:11),endPoint:CGPoint(x:59,y:38)))
                for i in 0..<3 {
                    g.fill(rect(39,14+CGFloat(i)*3.2,22,3.3,0),with:.color([TapeInk.brick.paint,TapeInk.gold.paint,TapeInk.pine.paint][i]))
                }
                g.fill(rect(41,28,18,0.7,0),with:.color(Sleeve.ink.opacity(0.58)))
                g.fill(rect(41,31,12,0.7,0),with:.color(Sleeve.ink.opacity(0.36)))
                g.fill(rect(41,34,8,0.7,0),with:.color(Sleeve.ink.opacity(0.35)))
            }
            if let export {
                ExportReels(travel:reduced ? 0 : export.tapeTravel)
                    .animation(reduced || export.cancelling ? nil : .linear(duration:export.stage == .published ? 0.4 : 0.22),value:export.tapeTravel)
            } else {
                captureReels
            }
        }
        .overlay(alignment:.bottomTrailing) {
            Capsule().fill(light).frame(width:7,height:2).shadow(color:light,radius:running ? 2 : 0)
                .padding(.trailing,6).padding(.bottom,4)
        }
        .aspectRatio(100/51,contentMode:.fit)
        .accessibilityHidden(true).allowsHitTesting(false)
    }

    private var captureReels: some View {
        GeometryReader { geo in
            ForEach(0..<2,id:\.self) { i in
                Canvas { g,b in
                    g.translateBy(x:b.width/2,y:b.height/2)
                    let scale = b.width/18
                    g.scaleBy(x:scale,y:scale)
                    func ring(_ r:CGFloat) -> Path {
                        Path(ellipseIn:CGRect(x:-r,y:-r,width:2*r,height:2*r))
                    }
                    g.fill(ring(9),with:.color(Enamel.type))
                    g.stroke(ring(8.2),with:.color(.gray),lineWidth:0.65)
                    g.fill(ring(3.2),with:.color(Enamel.night))
                    for j in 0..<6 {
                        g.fill(Path(ellipseIn:CGRect(x:-1.22,y:-7.1,width:2.44,height:3)),
                               with:.color(j == 0 ? TapeInk.brick.paint : Enamel.face))
                        g.rotate(by:.degrees(60))
                    }
                }
                .frame(width:geo.size.width*0.18,height:geo.size.width*0.18)
                .rotationEffect(.degrees(turn*(i == 0 ? 1 : 0.83)))
                .animation(!running || reduced ? nil : .linear(duration:0.24),value:turn)
                .position(x:geo.size.width*(i == 0 ? 0.22 : 0.78),y:geo.size.height*25/51)
            }
        }
    }
}

private struct SignalTrace: View {
    let readings: [MonitorSnapshot]
    @Environment(\.readingStyle) private var style
    var body: some View {
        Canvas { g,s in
            let count = 30
            let pitch = s.width/CGFloat(count)
            let samples = readings.suffix(count)
            for i in 0..<count {
                let x = CGFloat(i)*pitch
                let index = i-(count-samples.count)
                if index < 0 {
                    g.fill(Path(CGRect(x:x,y:s.height-1,width:max(pitch-0.8,1),height:1)),with:.color(.white.opacity(0.28)))
                    continue
                }
                let sample = samples[samples.startIndex+index]
                let locked = sample.check.locked > 0 && sample.check.locked == sample.check.polls
                let rate = min(1,max(0,sample.rate/25))
                let body = max(3,CGFloat(locked ? rate : rate*0.22)*s.height)
                let ink = sample.incomplete > 0 || !locked ? Enamel.flame : Enamel.mint
                let shape = CGRect(x:x,y:s.height-body,width:max(1,pitch-0.85),height:body)
                g.fill(Path(roundedRect:shape,cornerRadius:0.65),with:.linearGradient(
                    Gradient(colors:[ink,ink.opacity(style.strong ? 0.88 : 0.42)]),
                    startPoint:CGPoint(x:x,y:s.height-body),endPoint:CGPoint(x:x,y:s.height)))
                if !locked {
                    g.fill(Path(CGRect(x:x,y:0,width:max(1,pitch-1),height:1.75)),with:.color(Enamel.gold))
                }
            }
        }.frame(width:76,height:18).accessibilityHidden(true)
    }
}

struct DeckTelemetry: View {
    @Environment(\.studioCommands) private var commands
    @ObservedObject var screen: Screen
    let sample: MonitorSnapshot
    let compact: Bool
    @Binding var showingRecent: Bool
    @Environment(\.readingStyle) private var style

    private var source: String {
        if sample.picture.showsIdlePattern(for:screen.state) {
            return RecentInput(rows:screen.recent).faintSteadyLeft ? "Faint left level" : "Idle frames"
        }
        if sample.audio == .both && sample.leftRMS - sample.rightRMS > 24 { return "White dominant" }
        switch sample.audio {
        case .unclaimed: return "No audio input"
        case .notStarted: return "Audio idle"
        case .missing: return "No samples"
        case .silence: return "Digital silence"
        case .quiet: return "Both quiet"
        case .left: return "Left only"
        case .right: return "Right only"
        case .both: return "Both channels"
        }
    }
    var body: some View {
        HStack(spacing:compact ? 11 : 17) {
            DeckCartridge(progress:screen.capture)
                .frame(width:compact ? 61 : 94,height:compact ? 32 : 48)
                .shadow(color:.black.opacity(0.53),radius:3,y:2)
            VStack(alignment:.leading,spacing:1) {
                HStack(alignment:.lastTextBaseline,spacing:5) {
                    Text(String(format:"%.1f",sample.rate)).font(.system(size:compact ? 17 : 21,weight:.semibold,design:.rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("FPS").font(style.note.weight(.semibold)).foregroundStyle(Enamel.muted)
                }
                Text(source).font(style.label).lineLimit(1).foregroundStyle(Enamel.muted)
            }
            .frame(width:style.large ? 145 : compact ? 116 : 135,alignment:.leading)
            .help("Frames received per second, including idle frames. Audio activity can include noise.")
            .reading("Capture input",String(format:"%.1f frames per second, ",sample.rate) + source,live:true)
            VStack(spacing:compact ? 2 : 5) {
                ChannelMeter(name:"Left",level:sample.leftRMS,hasSamples:sample.samples > 0)
                ChannelMeter(name:"Right",level:sample.rightRMS,hasSamples:sample.samples > 0)
            }.frame(minWidth:107,maxWidth:.infinity)
                .accessibilityElement(children:.contain).accessibilityLabel("Audio input levels")
            Text("dBFS").font(style.note.weight(.medium)).foregroundStyle(Enamel.muted)
                .padding(.leading,compact ? -7 : -9)
                .accessibilityHidden(true).help("Average levels (RMS) on each input channel")
            Button(action:commands { showingRecent = true }) {
                if compact {
                    Image(systemName:"chart.bar.xaxis").imageScale(.large).foregroundStyle(Enamel.mint)
                } else {
                    VStack(alignment:.leading,spacing:2) {
                        SignalTrace(readings:screen.recent)
                        HStack(spacing:3) {
                            Text("History")
                            Image(systemName:"chevron.right").imageScale(.small)
                        }.font(style.note.weight(.medium)).foregroundStyle(Enamel.muted)
                    }.padding(.vertical,4)
                }
            }.buttonStyle(DeckButton(finish:.glass,compact:true))
                .keyboardShortcut("h",modifiers:[.command,.shift])
                .accessibilityLabel("Signal history")
                .help("See frame rate and sync for the last minute  ⇧⌘H")
                .popover(isPresented:$showingRecent) { SignalHistoryPanel(screen:screen) }
        }.foregroundStyle(Enamel.type)
    }
}
