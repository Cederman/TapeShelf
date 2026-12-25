// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Track a real connection once, across layout changes and full screen.
// A momentary loss of lock while a picture is still visible isn't an arrival.
struct ArrivalGate {
    static let duration = 1.32
    private(set) var began: TimeInterval?
    private var armed = false
    private var last = -Double.infinity

    mutating func observe(_ signal: ViewfinderSignal, now: TimeInterval, motion: Bool) {
        if signal.waiting { armed = true }
        if signal != .locked || !motion { began = nil }
        guard signal == .locked && armed else { return }
        armed = false
        guard motion, now-last >= 5 else { return }
        last = now
        began = now
    }

    mutating func finish(_ stamp: TimeInterval) {
        if began == stamp { began = nil }
    }
}

private enum SignalStart: EnvironmentKey {
    static let defaultValue: TimeInterval? = nil
}
private extension EnvironmentValues {
    var signalStart: TimeInterval? {
        get { self[SignalStart.self] }
        set { self[SignalStart.self] = newValue }
    }
}

struct ConnectionMotion: ViewModifier {
    let signal: ViewfinderSignal
    @State private var gate = ArrivalGate()
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        content.environment(\.signalStart,gate.began)
            .onChange(of:signal,initial:true) { _,input in
                gate.observe(input,now:Date.timeIntervalSinceReferenceDate,motion:!reduced)
            }
            .onChange(of:reduced) { _,flag in
                if flag { gate.observe(signal,now:Date.timeIntervalSinceReferenceDate,motion:false) }
            }
            .task(id:gate.began) {
                guard let stamp = gate.began else { return }
                do { try await Task.sleep(for:.milliseconds(1350)) } catch { return }
                gate.finish(stamp)
            }
    }
}

// One clock for the trim and the mark beside the title. Never animate the
// live bitmap or the player itself. Elapsed time avoids coalesced state writes
// and skips straight to the right phase if the rendering thread is busy.
private struct ArrivalLight<Content: View>: View {
    let signal: ViewfinderSignal
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.illustrationTime) private var sample
    @Environment(\.signalStart) private var start

    var body: some View {
        if signal == .locked, !reduced, start != nil || sample != nil {
            MotionLayer(running:true,framesPerSecond:30) { time in
                if let time {
                    let elapsed = sample ?? time-(start ?? time)
                    if elapsed >= 0, elapsed < ArrivalGate.duration {
                        content(elapsed / ArrivalGate.duration)
                    }
                }
            }
        }
    }
}

enum ArrivalLayout {
    static func picture(_ size: CGSize, wide: Bool, padding: CGFloat) -> CGRect {
        let aspect = wide ? 16.0/9.0 : 4.0/3.0
        let w = max(0,min(size.width-2*padding,(size.height-2*padding)*aspect))
        let h = w/aspect
        return CGRect(x:(size.width-w)/2,y:(size.height-h)/2,width:w,height:h)
    }
}

struct SignalArrival: View {
    let signal: ViewfinderSignal
    var radius: CGFloat = 10
    let padding: CGFloat
    let wide: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.signalStart) private var start
    @Environment(\.illustrationTime) private var sample

    var body: some View {
        ZStack(alignment:.bottom) {
            ArrivalLight(signal:signal) { amount in
                Canvas { g,b in
                    guard b.width > 40, b.height > 30 else { return }
                    let picture = ArrivalLayout.picture(b,wide:wide,padding:padding)
                    let edge = Path(roundedRect:CGRect(origin:.zero,size:b),cornerRadius:radius)
                    g.clip(to:edge)
                    g.clip(to:Path(picture.insetBy(dx:-1,dy:-1)),options:.inverse)
                    let progress = 1-pow(1-amount,1.5)
                    spill(&g,b,picture,amount)
                    chase(&g,b,progress)
                }
            }
            // This reflection is already on the bezel before the first
            // picture. It brightens as frames arrive, at exactly the point
            // from which the two trails depart. No overlay in full screen.
            if !reduced && padding >= 4 {
                if signal.waitingForVideo || signal == .acquiring || signal == .showing {
                    reflection.opacity(signal == .showing ? 0.91 : 0.46)
                } else if signal == .locked && (start != nil || sample != nil) {
                    ArrivalLight(signal:signal) { amount in
                        reflection.opacity(max(0,0.91-amount*5))
                    }
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.bottom)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var reflection: some View {
        Capsule().fill(LinearGradient(colors:[.clear,Enamel.stripe[0],Enamel.gold,Enamel.mint,.white,
                      Enamel.mint,Enamel.gold,Enamel.stripe[0],.clear],startPoint:.leading,endPoint:.trailing))
            .frame(width:98,height:2).padding(.bottom,1)
    }

    // Coloured phosphor travels from the bottom corners up through the empty
    // bars, then contracts into the rim. It never paints a single video pixel.
    private func spill(_ g: inout GraphicsContext,_ size: CGSize,_ picture: CGRect,_ phase: Double) {
        let horizontal = picture.minX >= picture.minY
        let along = horizontal ? size.height : size.width
        let margin = horizontal ? picture.minX : picture.minY
        guard margin > 7 else { return }
        let brightness = pow(sin(.pi*min(1,phase/0.93)),1.28)
        guard brightness > 0 else { return }
        g.drawLayer { light in
            if !horizontal {
                light.translateBy(x:size.width,y:0)
                light.rotate(by:.degrees(90))
            }
            light.blendMode = .plusLighter
            let across = horizontal ? size.width : size.height
            for _ in 0..<2 {
                for i in 0..<3 {
                    let f = Double(i)
                    let p = max(0,min(1,(phase-0.09-f*0.072)/0.58))
                    let y = along*(1.12-1.24*p)
                    let radius = min(margin*1.35,along*0.52)
                    let tint = Enamel.stripe[i]
                    let c = CGPoint(x:margin*0.84,y:y)
                    let glow = Gradient(colors:[tint.opacity(0.52*brightness),tint.opacity(0.19*brightness),.clear])
                    let rect = CGRect(x:0,y:0,width:margin,height:along)
                    light.fill(Path(rect),with:.radialGradient(glow,center:c,startRadius:0,endRadius:radius))
                    let beam = CGRect(x:0,y:y-1.4,width:margin,height:2.8)
                    let beamTint = Gradient(colors:[.clear,tint.opacity(0.28*brightness),.white.opacity(0.80*brightness)])
                    light.fill(Path(beam),with:.linearGradient(beamTint,startPoint:CGPoint(x:0,y:y),
                        endPoint:CGPoint(x:margin,y:y)))
                }
                light.translateBy(x:across,y:0)
                light.scaleBy(x:-1,y:1)
            }
        }
    }

    private func chase(_ g: inout GraphicsContext,_ b: CGSize,_ progress: Double) {
            let w = b.width, h = b.height
            let inset: CGFloat = 2.2
            let r = max(0,min(radius-inset,h/4))
            var line = Path()
            line.move(to:CGPoint(x:w/2,y:h-inset))
            line.addLine(to:CGPoint(x:inset+r,y:h-inset))
            line.addQuadCurve(to:CGPoint(x:inset,y:h-inset-r),control:CGPoint(x:inset,y:h-inset))
            line.addLine(to:CGPoint(x:inset,y:inset+r))
            line.addQuadCurve(to:CGPoint(x:inset+r,y:inset),control:CGPoint(x:inset,y:inset))
            line.addLine(to:CGPoint(x:w/2,y:inset))
            for _ in 0..<2 {
                for i in 0..<3 {
                    let head = progress*1.52-Double(i)*0.105
                    guard head > 0 && head < 1.33 else { continue }
                    let color = Enamel.stripe[i]
                    let visible = line.trimmedPath(from:max(0,head-0.31),to:min(1,head))
                    g.stroke(visible,with:.color(color.opacity(0.33)),style:StrokeStyle(lineWidth:4,lineCap:.round))
                    guard head < 1.12 else { continue }
                    let racer = line.trimmedPath(from:max(0,head-0.12),to:min(1,head))
                    g.stroke(racer,with:.color(color),style:StrokeStyle(lineWidth:2,lineCap:.round))
                    guard head < 1.009 else { continue }
                    let leader = line.trimmedPath(from:max(0,head-0.009),to:min(1,head))
                    g.stroke(leader,with:.color(.white.opacity(0.88)),style:StrokeStyle(lineWidth:1.45,lineCap:.round))
                }
                g.translateBy(x:w,y:0)
                g.scaleBy(x:-1,y:1)
            }
    }
}
// One small focus mark near the title, independent of the picture. The
// stripes form a neat, still triplet when PAL sync has settled.
struct SignalMark: View {
    let signal: ViewfinderSignal
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        HStack(spacing:2) {
            ForEach(0..<3,id:\.self) { i in
                let on = i < signal.connectionCount
                RoundedRectangle(cornerRadius:1.1)
                    .fill(on ? Enamel.stripe[i] : Enamel.muted.opacity(0.5))
                    .frame(width:3.5,height:on ? 13 : 6)
                    .animation(reduced ? nil : .spring(duration:0.45,bounce:0.24).delay(Double(i)*0.056),value:on)
            }
        }.frame(width:15,height:14)
        .overlay {
            ArrivalLight(signal:signal) { phase in
                HStack(spacing:2) {
                    ForEach(0..<3,id:\.self) { i in
                        let pulse = pow(max(0,1-abs(phase-0.66-Double(i)*0.065)/0.16),2)
                        RoundedRectangle(cornerRadius:1.2)
                            .fill(Enamel.stripe[i]).frame(width:3.5,height:13+5*pulse)
                            .shadow(color:Enamel.stripe[i].opacity(pulse),radius:3)
                            .opacity(min(1,pulse*5))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}
