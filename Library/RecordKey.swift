// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// A real Button retains native keyboard and accessibility behavior. Its action
// is dispatched immediately; the pressed appearance never gates recording.
struct RecordKey: View {
    var title: String = "Record"
    let action: () -> Void

    var body: some View {
        Button(action:action) {
            HStack(spacing:7) {
                Image(systemName:"record.circle")
                    .font(.system(size:15,weight:.bold))
                    .accessibilityHidden(true)
                Text(title).fontWeight(.bold)
            }
        }
        .buttonStyle(RecordKeyStyle())
    }
}

private struct RecordKeyStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.readingStyle) private var reading
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius:10,style:.continuous)
        let pressed = configuration.isPressed && enabled
        configuration.label
            .font(reading.body)
            .foregroundStyle(.white)
            .lineLimit(1).fixedSize()
            .padding(.horizontal,13).frame(minHeight:40)
            .background {
                shape.fill(LinearGradient(colors:[
                    Color(red:0.80,green:0.10,blue:0.17),
                    Color(red:0.68,green:0.035,blue:0.10),
                    Color(red:0.43,green:0.015,blue:0.055)
                ],startPoint:.top,endPoint:.bottom))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors:[.white.opacity(reading.strong ? 0.9 : 0.58),
                    .white.opacity(0.10),.black.opacity(0.55)],startPoint:.top,endPoint:.bottom),lineWidth:reading.strong ? 2 : 1)
            }
            .overlay(alignment:.top) {
                shape.fill(LinearGradient(colors:[.white.opacity(0.18),.clear],startPoint:.top,endPoint:.bottom))
                    .padding(2).frame(height:18).clipShape(shape).allowsHitTesting(false)
            }
            .overlay { shape.fill(.black.opacity(pressed ? 0.20 : 0)).allowsHitTesting(false) }
            .overlay { shape.inset(by:-3).stroke(focused ? Enamel.gold : .clear,lineWidth:2) }
            .shadow(color:.black.opacity(pressed ? 0.12 : 0.4),radius:pressed ? 1 : 3,y:pressed ? 1 : 3)
            .shadow(color:Color.red.opacity(enabled && hovered && !pressed ? 0.28 : 0),radius:7)
            .scaleEffect(reduced ? 1 : pressed ? 0.96 : hovered && enabled ? 1.015 : 1)
            .animation(reduced ? nil : .spring(duration:0.22,bounce:0.16),value:pressed)
            .animation(reduced ? nil : .easeOut(duration:0.16),value:hovered)
            .opacity(enabled ? 1 : 0.48)
            .contentShape(shape).focusEffectDisabled().onHover { hovered = $0 }
    }
}

// The gold rim acknowledges verified parts, not the success of the whole job.
struct LiveRecordLamp: View {
    let progress: CaptureProgress
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.readingStyle) private var reading
    @State private var start = Date.timeIntervalSinceReferenceDate

    var body: some View {
        let active = progress.phase == .writing
        let ink = progress.phase.tint
        ZStack {
            if active {
                MotionLayer(running:true,framesPerSecond:15) { time in
                    let elapsed = max(0,(time ?? start)-start)
                    let energy = time == nil ? 0 : max(0,1-elapsed/2.5)
                    let breath = time.map { 0.5 + 0.5*sin($0 * 1.15) } ?? 0.5
                    Circle().fill(ink.opacity(0.08 + 0.07*breath + 0.10*energy))
                        .scaleEffect(0.88 + 0.08*breath + 0.10*energy)
                }
                Circle().fill(RadialGradient(colors:[Color(red:1,green:0.38,blue:0.39),
                    Color(red:0.78,green:0.04,blue:0.10),Color(red:0.38,green:0.01,blue:0.04)],
                    center:.init(x:0.35,y:0.28),startRadius:0,endRadius:11))
                    .frame(width:13,height:13)
                    .overlay(Circle().strokeBorder(progress.checked > 0 ? Enamel.gold : .white.opacity(0.45),
                                                   lineWidth:progress.checked > 0 || reading.strong ? 1.4 : 0.7))
                    .overlay(Circle().fill(.white.opacity(0.78)).frame(width:4,height:2.5).offset(x:-2,y:-3))
            } else {
                Image(systemName:progress.phase.symbol).foregroundStyle(ink)
                    .contentTransition(reduced ? .identity : .symbolEffect(.replace))
            }
        }
        .frame(width:24,height:24)
        .onChange(of:active) { _,value in if value { start = Date.timeIntervalSinceReferenceDate } }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
