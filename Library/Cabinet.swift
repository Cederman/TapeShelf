// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct ShelfBacking: View {
    @Environment(\.readingStyle) private var style
    var body: some View {
        Canvas { g,b in
            let area = CGRect(origin:.zero,size:b)
            let border = Path(roundedRect:area,cornerRadius:8)
            g.clip(to:border)
            g.fill(border,with:.linearGradient(Gradient(stops:[
                .init(color:Color.black.opacity(0.7),location:0),
                .init(color:Paper.recess,location:0.135),
                .init(color:Enamel.light,location:0.72),
                .init(color:Paper.kraft,location:0.93),
                .init(color:Enamel.night,location:0.99)
            ]),startPoint:.zero,endPoint:CGPoint(x:0,y:b.height)))
            let width = b.width
            let height = b.height
            // Grazing light in the recess, contact shade at the joints.
            g.fill(border,with:.linearGradient(Gradient(stops:[
                .init(color:Paper.shade.opacity(0.16),location:0),
                .init(color:.white.opacity(0.035),location:0.036),
                .init(color:.clear,location:0.82),
                .init(color:Paper.shade.opacity(0.2),location:1)
            ]),startPoint:.zero,endPoint:CGPoint(x:width,y:0)))
            if !style.strong {
                for i in 0..<4 {
                    let x = width*(0.5+Double(i)*0.18)
                    var ray = Path()
                    ray.move(to:CGPoint(x:x,y:0))
                    ray.addLine(to:CGPoint(x:x+width*0.16,y:0))
                    ray.addLine(to:CGPoint(x:x-height*0.73+width*0.16,y:height))
                    ray.addLine(to:CGPoint(x:x-height*0.73,y:height))
                    ray.closeSubpath()
                    g.fill(ray,with:.color(Color(red:1,green:0.98,blue:0.78).opacity(0.033)))
                }
            }
            g.stroke(border,with:.color(Paper.shade.opacity(0.27)),lineWidth:1.75)
        }.accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct BirchEdge: View {
    var body: some View {
        Canvas { g,b in
            let board = Path(CGRect(origin:.zero,size:b))
            g.fill(board,with:.linearGradient(Gradient(stops:[
                .init(color:Color(red:0.60,green:0.427,blue:0.259),location:0),
                .init(color:Color(red:0.931,green:0.809,blue:0.605),location:0.22),
                .init(color:Color(red:1,green:0.944,blue:0.796),location:0.27),
                .init(color:Color(red:0.93,green:0.812,blue:0.639),location:0.37),
                .init(color:Color(red:0.854,green:0.71,blue:0.516),location:0.83),
                .init(color:Color(red:0.723,green:0.571,blue:0.372),location:1)
            ]),startPoint:.zero,endPoint:CGPoint(x:0,y:b.height)))
            for i in 0..<26 {
                let v = CGFloat(i)
                let x = (0.3+0.58*sin(v*1.6))*b.width
                let y = b.height*(0.64+sin(5.2*v)*0.245)
                var line = Path()
                line.move(to:CGPoint(x:x,y:y))
                line.addCurve(to:CGPoint(x:x+b.width*0.6,y:y+cos(v)),
                              control1:CGPoint(x:x+b.width*0.16,y:y+3*sin(v*2)),
                              control2:CGPoint(x:x+b.width*0.43,y:y-3*cos(v)))
                g.stroke(line,with:.color(i%2==0 ? .white.opacity(0.25) : Paper.shade.opacity(0.13)),lineWidth:0.5)
            }
        }
        .frame(height:18)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

// Hover lifts only the visible tape. The layout and the clickable slot
// stay put so a neighboring tape never moves underneath a press.
struct TapeSlot: ButtonStyle {
    let presentation: ShelfStyle
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.isFocused) private var focused
    @State private var over = false
    func makeBody(configuration: Configuration) -> some View {
        let spine = presentation == .shelf
        let lift = over || focused
        let resting: CGFloat = selected && spine ? 3 : 0
        let elevation: CGFloat = reduced || presentation == .list ? 0 :
            configuration.isPressed ? 1 : lift ? (spine ? 9 : 4) : resting
        return configuration.label
            .overlay {
                if over && presentation != .shelf {
                    RoundedRectangle(cornerRadius:6).strokeBorder(Sleeve.teal.opacity(0.75),lineWidth:1.5)
                }
            }
            .background {
                if spine {
                    Capsule().fill(.black.opacity(0.36)).frame(height:6)
                        .blur(radius:2).frame(maxHeight:.infinity,alignment:.bottom)
                }
            }
            .shadow(color:Paper.shade.opacity(elevation > 4 ? 0.3 : 0),radius:3,x:2,y:4)
            .offset(y:-elevation)
            .rotation3DEffect(.degrees(reduced || !spine || !lift ? 0 : -5),axis:(x:0,y:1,z:0),anchor:.leading,perspective:0.17)
            .scaleEffect(reduced || presentation == .list || !configuration.isPressed ? 1 : 0.979)
            .animation(reduced ? nil : TapeMotion.lift,value:elevation)
            .animation(reduced ? nil : TapeMotion.press,value:configuration.isPressed)
            .contentShape(Rectangle())
            .onHover { inside in over = inside }
            .onDisappear { if over { over = false } }
    }
}

// Original cassette and matching paper sleeve. The required result is the
// last pose. The motion is a single, interruptible presentation, never a timer.
struct SleeveArrival: View {
    var tint: TapeInk = .pine
    var confirmed = false
    var small = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.illustrationTime) private var sample
    @State private var seated = false
    var body: some View {
        let w: CGFloat = small ? 90 : 205
        let end: Double = confirmed ? 1 : 0.54
        let amount = reduced ? end : sample.map { min(1,max(0,$0))*end } ?? (seated ? end : 0)
        ZStack {
            RoundedRectangle(cornerRadius:w*0.034).fill(Paper.kraft)
                .frame(width:w,height:w*0.50).offset(y:0.12*w)
            VideoCassette(sticker:tint)
                .frame(width:w*0.946,height:w*0.53)
                .rotationEffect(.degrees(-8+8*amount))
                .offset(x:(0.049-0.049*amount)*w,y:(-0.28+0.314*amount)*w)
                .shadow(color:.black.opacity(0.27),radius:2,y:2)
            ZStack {
                RoundedRectangle(cornerRadius:w*0.03)
                    .fill(LinearGradient(colors:[LabelStock.face,LabelStock.lining],startPoint:.topLeading,endPoint:.bottomTrailing))
                HStack(spacing:0) {
                    ForEach([TapeInk.brick,.gold,.pine],id:\.self) { color in
                        Rectangle().fill(color.paint).frame(width:w*0.095)
                    }
                }.frame(height:w*0.72).rotationEffect(.degrees(29)).offset(x:-0.20*w)
                if confirmed {
                    Image(systemName:"checkmark.seal.fill").font(.system(size:w*0.24))
                        .foregroundStyle(TapeInk.pine.paint).rotationEffect(.degrees(-8))
                        .offset(x:w*0.27)
                        .opacity(reduced || seated || sample != nil ? 1 : 0)
                } else {
                    VStack(alignment:.leading,spacing:w*0.03) {
                        RoundedRectangle(cornerRadius:1).fill(LabelStock.ink).frame(width:w*0.23,height:w*0.035)
                        ForEach(0..<3,id:\.self) { _ in
                            Rectangle().fill(Paper.rule).frame(width:w*0.29,height:1)
                        }
                    }.offset(x:w*0.24)
                }
            }
            .frame(width:w,height:w*0.465).clipShape(RoundedRectangle(cornerRadius:w*0.03))
            .overlay(RoundedRectangle(cornerRadius:w*0.03).strokeBorder(Paper.shade.opacity(0.4),lineWidth:1))
            .offset(y:w*0.145).shadow(color:Paper.shade.opacity(0.18),radius:2,y:2)
        }
        .rotationEffect(.degrees(-5))
        .frame(width:w*1.13,height:w*0.82)
        .shadow(color:Paper.shade.opacity(0.18),radius:w*0.04,x:2,y:w*0.046)
        .onAppear { withAnimation(reduced ? nil : .spring(duration:0.78,bounce:0.12)) { seated = true } }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}
