// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

enum TubeChannel: Equatable {
    case waiting
    case meter(MovieProgress)

    var level: Double {
        if case .meter(let value) = self { return value.overall }
        return 0
    }

    func smooth(reduced: Bool) -> Bool {
        guard case .meter(let value) = self else { return false }
        return !reduced && !value.cancelling && value.stage != .published
    }
}

// Both channels use the same coordinates on Evening.png, before the
// artwork is cropped. Only this small rectangle redraws as the beam moves.
struct TubeGlass: View, Equatable {
    let channel: TubeChannel
    let transition: TubeTransition?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.illustrationTime) private var sample
    @Environment(\.readingStyle) private var style
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var entered = Date.timeIntervalSinceReferenceDate

    static func == (left: Self,right: Self) -> Bool {
        left.channel == right.channel && left.transition == right.transition
    }

    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.width/1536
            Group {
                if reduced || (transition == nil && channel != .waiting) {
                    raster(.on,sweep:nil)
                } else {
                    MotionLayer(running:true,framesPerSecond:channel == .waiting ? 18 : 30) { time in
                        if channel == .waiting {
                            let t = sample ?? max(0,(time ?? entered)-entered)
                            raster(.ignite(t/BeamEnvelope.warmUp),sweep:t)
                        } else if let transition {
                            raster(transition.beam(at:time ?? transition.start),sweep:nil)
                        }
                    }
                }
            }
            .frame(width:344*scale,height:288*scale)
            .position(x:1012*scale,y:432*scale)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func raster(_ beam: BeamEnvelope,sweep: TimeInterval?) -> some View {
        let smooth = channel.smooth(reduced:reduced) && transition?.closing == nil
        return TubeRaster(level:channel.level,waiting:channel == .waiting,beam:beam,sweep:sweep,
                          strong:style.strong || contrast == .increased)
            .id(smooth)
            .animation(smooth ? .linear(duration:0.18) : nil,value:channel.level)
    }
}

private struct TubeRaster: View, Animatable {
    var level: Double
    let waiting: Bool
    let beam: BeamEnvelope
    let sweep: TimeInterval?
    let strong: Bool
    @Environment(\.displayScale) private var displayScale

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        Canvas { g,size in
            let scale = size.width/344
            guard scale > 0, beam != .off else { return }
            g.scaleBy(x:scale,y:scale)
            g.clip(to:Self.glass)
            let pixels = scale*displayScale
            if beam.bloom > 0 { warmUp(&g,pixels:pixels) }
            if beam.light > 0 {
                var raster = g
                raster.translateBy(x:172,y:145)
                raster.scaleBy(x:beam.width,y:beam.height)
                raster.translateBy(x:-172,y:-145)
                raster.opacity = beam.light
                if waiting { stripes(&raster,pixels:pixels) }
                else { meter(&raster,pixels:pixels) }
            }
            if beam.spark > 0 { discharge(&g,pixels:pixels) }
        }
        .blendMode(.screen)
    }

    // Trace the inside of the painted bevel. All dimensions below are
    // illustration pixels relative to the upper left of this rectangle.
    private static let glass: Path = {
        var path = Path()
        path.move(to:CGPoint(x:42,y:43))
        path.addCurve(to:CGPoint(x:299,y:26),control1:CGPoint(x:67,y:20),control2:CGPoint(x:275,y:9))
        path.addCurve(to:CGPoint(x:321,y:240),control1:CGPoint(x:325,y:37),control2:CGPoint(x:333,y:194))
        path.addQuadCurve(to:CGPoint(x:299,y:265),control:CGPoint(x:317,y:259))
        path.addCurve(to:CGPoint(x:43,y:259),control1:CGPoint(x:249,y:280),control2:CGPoint(x:110,y:278))
        path.addCurve(to:CGPoint(x:42,y:43),control1:CGPoint(x:12,y:248),control2:CGPoint(x:15,y:71))
        path.closeSubpath()
        return path
    }()
    private static let warm = Color(red:1,green:0.86,blue:0.65)
    // The paint underneath already contributes blue light.
    private static let phosphor = [Color(red:1,green:0.24,blue:0.05),
                                    Color(red:1,green:0.76,blue:0.19),
                                    Color(red:0.18,green:0.94,blue:0.67)]

    private func glow(_ g: inout GraphicsContext, x: Double = 172, y: Double = 145,
                      width: Double, height: Double, color: Color, amount: Double) {
        var spot = g
        spot.translateBy(x:x,y:y)
        spot.scaleBy(x:width,y:height)
        let gradient = Gradient(stops:[.init(color:color.opacity(amount),location:0),
                                       .init(color:color.opacity(amount*0.48),location:0.39),
                                       .init(color:.clear,location:1)])
        spot.fill(Path(ellipseIn:CGRect(x:-1,y:-1,width:2,height:2)),
                  with:.radialGradient(gradient,center:.zero,startRadius:0,endRadius:1))
    }

    // The thin streak expands behind the first colours. Keep its centre
    // softer than the bright point left on the glass at power-off.
    private func warmUp(_ g: inout GraphicsContext,pixels: Double) {
        let energy = beam.bloom*(strong ? 0.55 : 1)
        glow(&g,width:144*beam.width,height:101*beam.height,color:Self.warm,amount:0.46*energy)
        var line = tilted(g)
        glow(&line,width:63,height:13,color:Self.warm,amount:0.28*energy)
        glow(&line,width:133*beam.width,height:max(2.4,1.35/pixels),color:Self.warm,amount:0.56*energy)
    }

    private func tilted(_ g: GraphicsContext) -> GraphicsContext {
        var line = g
        line.translateBy(x:172,y:145)
        line.rotate(by:.radians(-0.025))
        line.translateBy(x:-172,y:-145)
        return line
    }

    private func discharge(_ g: inout GraphicsContext, pixels: Double) {
        let half = 116*beam.width
        let strength = beam.spark
        let haze = (strong ? 0.46 : 1)*strength
        let heat = Color(red:1,green:0.67+0.24*strength,blue:0.40+0.39*strength)
        // The soft inner reflection spreads much further than the core.
        var line = tilted(g)
        glow(&line,width:half+66,height:54,color:Self.warm,amount:0.31*haze)
        glow(&line,width:half+27,height:17,color:heat,amount:0.58*haze)
        glow(&line,width:33+18*beam.width,height:20+11*beam.width,color:heat,amount:0.58*haze)
        glow(&line,width:9+8*beam.width,height:6+3*beam.width,color:heat,amount:0.76*strength)
        let radius = max(1.05/pixels,(3.8-2.1*beam.width)*(0.45+0.55*strength))
        let rect = CGRect(x:172-half-radius,y:145-radius,width:2*(half+radius),height:2*radius)
        let gradient = Gradient(colors:[heat.opacity(0.52*strength),heat.opacity(0.94*strength),heat.opacity(0.52*strength)])
        line.fill(Path(roundedRect:rect,cornerRadius:radius),with:.linearGradient(gradient,
                  startPoint:CGPoint(x:rect.minX,y:145),endPoint:CGPoint(x:rect.maxX,y:145)))
    }

    // The cabinet is seen slightly from the left. The right edge of
    // the raster is taller. Rows bow away from the tube centre.
    private func point(_ x: Double,_ y: Double) -> CGPoint {
        let u = 2*x-1
        return CGPoint(x:172+u*(119-4*y*y)+y*0.9,y:145-3*u+y*(43+2.3*u-5*u*u))
    }
    private func band(_ start: Double,_ end: Double,_ row: Double,_ half: Double) -> Path {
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

    private func scanlines(_ g: inout GraphicsContext,top: Double,height: Double,
                           fill: Double,pixels: Double) {
        let amount = min(1,max(0,(250*pixels-90)/60))*(strong ? 0.025 : 0.105)
        guard amount > 0 else { return }
        let count = max(1,Int((height*43*pixels/3.2).rounded()))
        let pitch = height/Double(count)
        var lines = Path()
        for n in 0..<count {
            lines.addPath(band(0,fill,top+(Double(n)+0.5)*pitch,pitch*0.24))
        }
        var modulation = g
        modulation.blendMode = .destinationOut
        modulation.fill(lines,with:.color(.white.opacity(amount)))
    }

    private func meter(_ g: inout GraphicsContext,pixels: Double) {
        for i in 0..<3 {
            let fill = min(1,max(0,level*3-Double(i)))
            let row = Double(i-1), ink = Self.phosphor[i]
            g.fill(band(0,1,row,0.27),with:.color(ink.opacity(strong ? 0.015 : 0.035)))
            guard fill > 0 else { continue }
            let core = band(0,fill,row,0.27)
            if !strong {
                var halo = g
                halo.addFilter(.blur(radius:10*pixels/displayScale))
                halo.fill(core,with:.color(ink.opacity(0.45)))
            }
            g.fill(core,with:.color(ink.opacity(strong ? 0.97 : 0.91)))
            scanlines(&g,top:row-0.27,height:0.54,fill:fill,pixels:pixels)
        }
    }

    private func stripes(_ g: inout GraphicsContext,pixels: Double) {
        let t = (sweep ?? 2.5).truncatingRemainder(dividingBy:6)
        let wave = 0.5-0.5*cos(t * .pi / 3)
        for i in 0..<3 {
            let offset = Double(i-1), x = 172+offset*29, y = 145-offset*0.7
            let pulse = sweep == nil ? 1 : 0.85+0.15*sin(t*Double.pi/1.5-offset*0.65)
            let h = 108*pulse, ink = Self.phosphor[i]
            glow(&g,x:x,y:y,width:58,height:h*0.99,color:ink,amount:strong ? 0.12 : 0.28+0.10*wave)
            let core = Path(roundedRect:CGRect(x:x-10,y:y-h/2,width:20,height:h),cornerRadius:5)
            g.fill(core,with:.color(ink.opacity(strong ? 0.96 : 0.82)))
            var clipped = g
            clipped.clip(to:core)
            scanlines(&clipped,top:-1.36,height:2.72,fill:1,pixels:pixels)
        }
        if sweep != nil {
            let y = (t/6-0.5)*4.9
            let light = Gradient(colors:[.clear,Self.warm.opacity((strong ? 0.16 : 0.32)*wave),.clear])
            g.fill(band(-0.10,1.10,y,0.046),with:.linearGradient(light,startPoint:point(-0.1,y),endPoint:point(1.1,y)))
        }
    }
}
