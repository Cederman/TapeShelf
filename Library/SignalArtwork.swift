// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// All points below belong to the two bundled paintings, before aspect-fill
// cropping. The camera lens and CRT keep their glints when the window moves.
// The live renderer never passes through this drawing code.
struct SignalArtwork: View {
    let television: Bool
    @Environment(\.readingStyle) private var style
    var body: some View {
        let painting = television ? ArchivePainting.room : .desk
        let anchor = UnitPoint(x:television ? 0.39 : 0.31,y:television ? 0.46 : 0.51)
        Landscape(painting:painting,alignment:anchor,animate:true)
            .overlay {
                if let image = painting.image {
                    GeometryReader { geo in
                        let ratio = image.size.width/max(image.size.height,1)
                        let w = max(geo.size.width,geo.size.height*ratio)
                        let h = w/ratio
                        let x = (geo.size.width-w)*anchor.x
                        let y = (geo.size.height-h)*anchor.y
                        if television {
                            TubeLight().frame(width:w*0.215,height:h*0.276)
                                .position(x:x+w*0.659,y:y+h*0.421)
                        } else {
                            LensLight().frame(width:h*0.30,height:h*0.30)
                                .position(x:x+w*0.669,y:y+h*0.488)
                        }
                    }
                }
            }
            .clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct LensLight: View {
    var body: some View {
        MotionLayer(running:true,framesPerSecond:20) { time in
            Canvas { g,bounds in
                let diameter = min(bounds.width,bounds.height)
                let center = CGPoint(x:diameter/2,y:diameter/2)
                let t = (time ?? 0).truncatingRemainder(dividingBy:8.0)
                let breathe = 0.5+0.5*cos(t * .pi / 4)
                let sweep = time == nil ? 0 : pow(max(0,sin(.pi*(t-1.6)/3.0)),6)
                let size = diameter*(0.39+0.10*breathe)
                g.blendMode = .screen
                let glass = Path(ellipseIn:CGRect(x:center.x-diameter*0.18,y:center.y-diameter*0.275,
                                                    width:diameter*0.36,height:diameter*0.55))
                let glow = Path(ellipseIn:CGRect(x:center.x-size,y:center.y-size,width:size*2,height:size*2))
                g.fill(glow,with:.radialGradient(Gradient(colors:[
                    Enamel.mint.opacity(0.13+0.13*breathe),Color.cyan.opacity(0.09+0.11*sweep),.clear
                ]),center:center,startRadius:0,endRadius:size))
                g.drawLayer { layer in
                    layer.clip(to:glass)
                    let a = center.x+diameter*(t-3.1)*0.28
                    let b = center.y
                    let tint = Gradient(colors:[.clear,Enamel.mint.opacity(0.13),Color.white.opacity(0.64),.clear])
                    layer.fill(glass,with:.linearGradient(tint,startPoint:CGPoint(x:a-diameter*0.10,y:b),
                                    endPoint:CGPoint(x:a+diameter*0.07,y:b+diameter*0.06)))
                }
                let spark = CGPoint(x:center.x+diameter*0.09,y:center.y-diameter*0.113)
                let reach = diameter*(0.06+0.31*sweep)
                let glowRect = CGRect(x:spark.x-reach,y:spark.y-diameter*0.016,width:reach*2,height:diameter*0.032)
                g.fill(Path(ellipseIn:glowRect),with:.linearGradient(
                    Gradient(colors:[.clear,.white.opacity(0.54*sweep),.clear]),
                    startPoint:CGPoint(x:spark.x-reach,y:spark.y),endPoint:CGPoint(x:spark.x+reach,y:spark.y)))
                let r = diameter*(0.027+0.07*sweep)
                g.fill(Path(ellipseIn:CGRect(x:spark.x-r,y:spark.y-r,width:r*2,height:r*2)),
                    with:.radialGradient(Gradient(colors:[.white.opacity(0.24+0.66*sweep),.clear]),
                                          center:spark,startRadius:0,endRadius:r))
            }
        }
    }
}

// A slowly travelling phosphor line wakes the three familiar stripes on
// the television glass. It never simulates tape frames, levels or noise.
private struct TubeLight: View {
    var body: some View {
        MotionLayer(running:true,framesPerSecond:18) { time in
            Canvas { g,bounds in
                let w = bounds.width, h = bounds.height
                let t = (time ?? 2.5).truncatingRemainder(dividingBy:6.0)
                let wave = 0.5-0.5*cos(t * .pi / 3)
                let center = CGPoint(x:w*0.51,y:h*0.51)
                let glass = Path(roundedRect:CGRect(x:0,y:0,width:w,height:h),cornerRadius:h*0.19)
                g.blendMode = .screen
                let wash = Gradient(colors:[Enamel.mint.opacity(0.13+wave*0.14),Color.cyan.opacity(0.10),.clear])
                g.fill(glass,with:.radialGradient(wash,center:center,startRadius:0,endRadius:w*0.57))
                for i in 0..<3 {
                    let u = Double(i)
                    let scale = time == nil ? 1 : 0.85+0.15*sin(t*Double.pi/1.5-u*0.65)
                    let x = w*(0.394+u*0.087)
                    let length = h*0.38*scale
                    let rect = CGRect(x:x,y:center.y-length/2,width:w*0.061,height:length)
                    let color = Enamel.stripe[i]
                    let halo = Path(roundedRect:rect.insetBy(dx:-w*0.06,dy:-w*0.06),cornerRadius:w*0.09)
                    g.fill(halo,with:.radialGradient(Gradient(colors:[color.opacity(0.31),.clear]),
                        center:CGPoint(x:rect.midX,y:rect.midY),startRadius:0,endRadius:w*0.19))
                    g.fill(Path(roundedRect:rect,cornerRadius:w*0.017),with:.color(color.opacity(0.85)))
                }
                if time != nil {
                    let y = h*(0.05+0.9*t/6.0)
                    let scan = CGRect(x:w*0.03,y:y,width:w*0.94,height:max(0.8,h*0.015))
                    g.fill(Path(ellipseIn:scan),with:.linearGradient(
                        Gradient(colors:[.clear,Color.white.opacity(0.33*wave),.clear]),
                        startPoint:CGPoint(x:0,y:y),endPoint:CGPoint(x:w,y:y)))
                }
            }
        }
    }
}
