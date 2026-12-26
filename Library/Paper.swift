// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

enum LabelStock {
    static let face = Color(red:0.944,green:0.922,blue:0.839)
    static let ink = Color(red:0.165,green:0.137,blue:0.114)
    static let pencil = Color(red:0.345,green:0.311,blue:0.273)
    static let lining = Color(red:0.852,green:0.831,blue:0.763)
}

enum Paper {
    static let base = Enamel.face
    static let sheet = Enamel.light
    static let recess = Enamel.night
    static let kraft = Enamel.rim
    static let rule = Color(red:0.75,green:0.79,blue:0.793)
    static let honey = Enamel.gold
    static let shade = Color.black
    static let charcoal = Color(red:0.161,green:0.158,blue:0.158)
    static func title(_ size: CGFloat) -> Font {
        Font.system(size:size,weight:.semibold)
    }
    static func marker(_ size: CGFloat, _ title: String) -> Font {
        if title.count < 42, title.unicodeScalars.allSatisfy({ $0.value < 0x300 || (0x2010...0x2026).contains($0.value) }),
           NSFont(name:"Noteworthy-Bold",size:size) != nil { return .custom("Noteworthy-Bold",size:size) }
        return .system(size:size*0.88,weight:.semibold,design:.rounded)
    }
    static func time(_ ms: Int) -> String {
        ArchiveSession.time(ms)+String(format:".%03d",max(0,ms)%1000)
    }
    static func length(_ duration: Int) -> String {
        if duration == 0 { return "—" }
        if duration < 1000 { return "\(duration) ms" }
        if duration >= 3_600_000 { return String(format:"%dh %02dm",duration/3_600_000,duration/60_000%60) }
        return duration >= 60_000 ? "\(duration/60_000)m \(duration/1000%60)s" : "\(duration/1000)s"
    }
}

extension TapeInk {
    var paint: Color {
        switch self {
        case .brick: return Color(red:0.73,green:0.281,blue:0.15)
        case .gold: return Color(red:0.914,green:0.632,blue:0.205)
        case .pine: return Color(red:0.132,green:0.43,blue:0.415)
        case .denim: return Color(red:0.259,green:0.382,blue:0.455)
        case .plum: return Color(red:0.477,green:0.286,blue:0.356)
        case .olive: return Color(red:0.358,green:0.413,blue:0.252)
        }
    }
    var onPaint: Color { self == .gold ? LabelStock.ink : Color.white }
}

struct TapeStripes: View {
    var height: CGFloat = 6
    var body: some View {
        HStack(spacing:0) {
            ForEach([TapeInk.brick,.gold,.pine],id:\.self) { ink in
                Rectangle().fill(ink.paint).frame(width:height*0.47)
            }
        }.frame(height:height).accessibilityHidden(true)
    }
}

// Scales to the size of the drawn sleeve and to tiny Mac icon sizes.
// The picture is native vector artwork, independent of any captured media.
struct VideoCassette: View {
    var compact = false
    var sticker = TapeInk.brick
    var body: some View {
        Canvas { g, size in
            let w = CGFloat(compact ? 150 : 190)
            let h = CGFloat(105)
            let factor = min(size.width/w, size.height/h)
            g.translateBy(x:(size.width-w*factor)/2,y:(size.height-h*factor)/2)
            g.scaleBy(x:factor,y:factor)
            func rounded(_ x: CGFloat,_ y: CGFloat,_ a: CGFloat,_ b: CGFloat,_ r: CGFloat = 2) -> Path {
                Path(roundedRect:CGRect(x:x,y:y,width:a,height:b),cornerRadius:r)
            }
            let shell = rounded(1,1,w-2,h-2,5)
            g.fill(shell,with:.linearGradient(Gradient(colors:[Color(white:0.27),Paper.charcoal,Color(white:0.10)]),
                    startPoint:.zero,endPoint:CGPoint(x:w,y:h)))
            g.stroke(shell,with:.color(LabelStock.ink),lineWidth:2)
            g.fill(rounded(4,4,w-8,12),with:.color(Color.black.opacity(0.65)))
            g.fill(rounded(6,5,w-12,1.3),with:.color(.white.opacity(0.35)))
            g.fill(rounded(6,16,w-12,1),with:.color(.white.opacity(0.22)))
            let width = CGFloat(compact ? 35 : 48)
            for x in [9,w-width-9] {
                let frame = rounded(x,27,width,49,6)
                g.fill(frame,with:.color(LabelStock.face))
                g.stroke(frame,with:.color(.black),lineWidth:2)
                var window = g
                window.clip(to:frame)
                let mx = x == 9 ? x+width*0.86 : x+width*0.14
                func ring(_ r:CGFloat) -> Path { Path(ellipseIn:CGRect(x:mx-r,y:51-r,width:r*2,height:r*2)) }
                window.fill(ring(38),with:.color(Color(white:0.18)))
                for r in stride(from:18,through:37,by:2) {
                    window.stroke(ring(CGFloat(r)),with:.color(.black.opacity(0.40)),lineWidth:1)
                }
                window.fill(ring(17),with:.color(LabelStock.lining))
                window.fill(ring(5),with:.color(Paper.charcoal))
                window.stroke(ring(9),with:.color(Paper.shade.opacity(0.56)),style:StrokeStyle(lineWidth:3,dash:[4,3]))
                window.fill(rounded(x,28,width,4),with:.color(.white.opacity(0.23)))
            }
            let label = rounded(width+13,26,w-width*2-26,52,3)
            g.fill(label,with:.color(LabelStock.face))
            g.fill(rounded(width+13,26,w-width*2-26,9),with:.color(sticker.paint))
            for y in [45,54,63,72] {
                g.fill(rounded(width+19,CGFloat(y),w-width*2-38,1),with:.color(Paper.rule))
            }
            for i in 0..<4 {
                g.fill(rounded(11,83+CGFloat(i)*4,w-22,1.5),with:.color(.black.opacity(0.46)))
            }
            for cx in [6,w-6] {
                g.fill(rounded(cx-1.6,20,3.2,3.2),with:.color(Color(white:0.54)))
            }
        }.aspectRatio(compact ? 1.43 : 1.81,contentMode:.fit).accessibilityHidden(true)
    }
}

struct RuledSticker: View {
    var step: CGFloat = 20

    static func draw(in g: inout GraphicsContext, size: CGSize, step: CGFloat) {
        let box = Path(roundedRect:CGRect(origin:.zero,size:size),cornerRadius:3)
        g.fill(box,with:.color(LabelStock.face))
        g.clip(to:box)
        for y in stride(from:step-2,to:size.height,by:step) {
            g.fill(Path(CGRect(x:0,y:y,width:size.width,height:1)),with:.color(Paper.rule.opacity(0.83)))
        }
    }

    var body: some View {
        Canvas { g,size in
            Self.draw(in:&g,size:size,step:step)
        }.accessibilityHidden(true)
    }
}

struct TapeSpine: View {
    let tape: TapeCard
    let selected: Bool
    @Environment(\.readingStyle) private var style
    var size: CGFloat { (tape.label.format == .vhs ? 236 : tape.label.format == .video8 ? 156 : 178) + (style.large ? 36 : 0) }
    var breadth: CGFloat { style.large ? 58 : 48 }

    // Draw the case once per tape. Only the case casts a shadow, so the
    // native text stays sharp even at the smallest size.
    private func caseArt(_ ink: TapeInk) -> some View {
        Canvas { g,b in
            let rect = CGRect(origin:.zero,size:b)
            let edge = Path(roundedRect:rect,cornerRadius:3)
            g.clip(to:edge)
            g.fill(edge,with:.color(ink.paint))
            var paper = g
            paper.translateBy(x:4,y:b.height-40)
            paper.rotate(by:.degrees(-90))
            RuledSticker.draw(in:&paper,size:CGSize(width:b.height-62,height:b.width-8),step:22)
            for (i,color) in [TapeInk.brick,.gold,.pine].enumerated() {
                let x = (CGFloat(i)*b.width/3).rounded()
                let next = (CGFloat(i+1)*b.width/3).rounded()
                g.fill(Path(CGRect(x:x,y:b.height-12,width:next-x,height:7)),with:.color(color.paint))
            }
            g.fill(Path(CGRect(x:0,y:b.height-5,width:b.width,height:5)),with:.color(Color(white:0.19)))
            let light = Gradient(colors:[.white.opacity(0.19),.clear,.black.opacity(0.22)])
            for x in [CGFloat.zero,b.width-4] {
                g.fill(Path(CGRect(x:x,y:0,width:4,height:b.height)),with:.linearGradient(light,startPoint:.zero,endPoint:CGPoint(x:b.width,y:0)))
            }
            g.stroke(Path(roundedRect:rect.insetBy(dx:0.375,dy:0.375),cornerRadius:2.625),
                     with:.color(LabelStock.ink.opacity(0.68)),lineWidth:0.75)
        }
    }

    var body: some View {
        let ink = tape.label.ink
        VStack(spacing:0) {
            Text(tape.label.format.rawValue).font(.system(size:style.large ? 13 : 11,weight:.black,design:.rounded)).italic()
                .lineLimit(1).minimumScaleFactor(0.82)
                .frame(height:22).foregroundStyle(ink.onPaint)
            VStack(alignment:.leading,spacing:0) {
                Text(tape.label.name).font(Paper.marker(style.large ? 18 : 15,tape.label.name))
                    .lineLimit(1).minimumScaleFactor(0.84).foregroundStyle(LabelStock.ink)
                Text(tape.label.filmed.isEmpty ? "Undated" : tape.label.filmed)
                    .font(style.code).foregroundStyle(LabelStock.pencil)
            }.padding(.horizontal,7)
                .frame(width:size-62,height:breadth-8,alignment:.leading)
                .rotationEffect(.degrees(-90)).frame(width:breadth-8,height:size-62)
            Spacer(minLength:0)
            Text(tape.code).font(.system(size:style.large ? 12 : 10,weight:.bold,design:.monospaced))
                .foregroundStyle(ink.onPaint).padding(.bottom,17)
        }.frame(width:breadth,height:size)
        .background(caseArt(ink).shadow(color:Paper.shade.opacity(0.29),radius:2,x:2,y:2))
        .overlay(RoundedRectangle(cornerRadius:4).inset(by:-2).stroke(selected ? Sleeve.teal : .clear,lineWidth:style.strong ? 3.5 : 2.5))
        .padding(.horizontal,3).padding(.vertical,4)
        .accessibilityHidden(true)
    }
}
struct TapeFace: View {
    let tape: TapeCard
    @Environment(\.readingStyle) private var style
    var body: some View {
        let ink = tape.label.ink
        let small = tape.label.format != .vhs
        VStack(spacing:0) {
            HStack {
                Text(tape.label.format.rawValue).font(.system(size:15,weight:.black,design:.rounded)).italic()
                Spacer()
                Text(tape.code).font(style.code.weight(.semibold))
            }.foregroundStyle(ink.onPaint).padding(.horizontal,12).frame(height:31).background(ink.paint)
            ZStack(alignment:.topLeading) {
                RuledSticker(step:25)
                Text(tape.label.name).font(Paper.marker(style.large ? 21 : 18,tape.label.name))
                    .foregroundStyle(LabelStock.ink).lineSpacing(1).lineLimit(3).multilineTextAlignment(.leading)
                    .padding(.horizontal,7).padding(.top,3)
            }.frame(height:style.large ? 86 : 73).padding(.horizontal,8).padding(.top,8)
            VideoCassette(compact:small,sticker:ink).padding(.horizontal,small ? 24 : 9)
                .frame(height:80)
            HStack {
                Text(tape.label.filmed.isEmpty ? "Undated" : tape.label.filmed)
                Spacer()
                if tape.marks > 0 { Image(systemName:"star.fill"); Text(String(tape.marks)) }
            }.font(style.code.weight(.semibold))
                .foregroundStyle(LabelStock.ink).padding(.horizontal,10).padding(.bottom,7)
        }.background(LabelStock.lining)
        .clipShape(RoundedRectangle(cornerRadius:5))
        .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(Paper.shade.opacity(0.45),lineWidth:1))
        .shadow(color:Paper.shade.opacity(0.18),radius:2,x:1,y:3)
        .accessibilityHidden(true)
    }
}
