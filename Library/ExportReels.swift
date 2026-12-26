// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

extension MovieProgress {
    // Interpolate the total distance travelled on both trips. Even if
    // updates skip the turn, the right reel fills before it rewinds.
    var tapeTravel: Double {
        switch stage {
        case .prepare: return 0
        case .checkSource: return 0.15*fraction
        case .copy: return 0.15+0.85*fraction
        case .convert: return fraction
        case .decode: return 1+fraction
        case .validate:
            guard lossless else { return 2 }
            // Leave the last original file check and publication at rest.
            return 1+min(1,Double(max(0,done))/Double(max(1,total-2)))
        case .published: return 2
        }
    }
}

struct ExportReel {
    static let hub = 6.6, full = 14.5
    let radius: Double
    let degrees: Double

    init(travel: Double, left: Bool) {
        let wound = max(0,1-abs(1-travel))
        let share = left ? 1-wound : wound
        // At fixed thickness, tape length is proportional to annular
        // area. Integrating turns per unit length (1/r) gives a rotation
        // proportional to the change in radius, faster on the smaller hub.
        let core = Self.hub, outer = Self.full
        radius = sqrt(core*core+share*(outer*outer-core*core))
        degrees = (left ? outer-radius : radius-core)/(outer-core)*900
    }
}

struct ExportReels: View, Animatable {
    var travel: Double
    var animatableData: Double {
        get { travel }
        set { travel = newValue }
    }

    var body: some View {
        Canvas { context,size in
            context.scaleBy(x:size.width/100,y:size.height/51)
            for left in [true,false] {
                let reel = ExportReel(travel:travel,left:left)
                var g = context
                g.translateBy(x:left ? 22 : 78,y:24.5)
                func disk(_ radius: CGFloat) -> Path {
                    Path(ellipseIn:CGRect(x:-radius,y:-radius,width:2*radius,height:2*radius))
                }
                g.fill(disk(14.9),with:.linearGradient(Gradient(colors:[Color(white:0.29),Color(white:0.54)]),
                                                       startPoint:CGPoint(x:-6,y:-14),endPoint:CGPoint(x:6,y:14)))
                let edge = disk(reel.radius)
                g.fill(edge,with:.linearGradient(Gradient(colors:[.black,Color(red:0.26,green:0.21,blue:0.19),.black]),
                                                   startPoint:CGPoint(x:-12,y:6),endPoint:CGPoint(x:12,y:-6)))
                for r in stride(from:ExportReel.hub+1, to:reel.radius, by:1.15) {
                    g.stroke(disk(r),with:.color(.white.opacity(0.13)),lineWidth:0.38)
                }
                g.stroke(edge,with:.color(.black.opacity(0.84)),lineWidth:0.7)
                g.stroke(disk(reel.radius-0.7),with:.color(.white.opacity(0.32)),lineWidth:0.45)
                g.rotate(by:.degrees(reel.degrees))
                g.fill(disk(6.1),with:.color(Enamel.type))
                g.fill(disk(2.5),with:.color(Enamel.night))
                for i in 0..<6 {
                    g.fill(Path(roundedRect:CGRect(x:-0.96,y:-5.34,width:1.92,height:2.33),cornerRadius:0.6),
                           with:.color(i == 0 ? TapeInk.brick.paint : Enamel.face))
                    g.rotate(by:.degrees(60))
                }
            }
        }
    }
}
