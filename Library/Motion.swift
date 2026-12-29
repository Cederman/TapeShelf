// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

enum TapeMotion {
    static let press = Animation.easeOut(duration:0.11)
    static let hover = Animation.easeOut(duration:0.16)
    static let select = Animation.spring(duration:0.32,bounce:0.14)
    static let lift = Animation.spring(duration:0.39,bounce:0.16)
    static let settle = Animation.easeInOut(duration:0.28)
    static let stamp = Animation.spring(duration:0.4,bounce:0.21)
}

// Decoration owns neither a display link nor an input timer. A window can
// stay alive behind another Space or after Close. Stop clocks in both cases.
final class WindowObserverView: NSView {
    var change: ((Bool) -> Void)?
    private var last: Bool?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(self,selector:#selector(read),name:NSWindow.didChangeOcclusionStateNotification,object:window)
        }
        read()
    }
    @objc func read() {
        let showing = window?.occlusionState.contains(.visible) == true
        guard last != showing else { return }
        last = showing
        DispatchQueue.main.async { [weak self] in
            guard let self, self.last == showing else { return }
            self.change?(showing)
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
struct WindowObserver: NSViewRepresentable {
    @Binding var visible: Bool
    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.setAccessibilityElement(false)
        view.change = { visible = $0 }
        return view
    }
    func updateNSView(_ nsView: WindowObserverView, context: Context) {}
}

// Test only. Render the same native layers at a chosen animation phase.
private enum IllustrationTime: EnvironmentKey {
    static let defaultValue: TimeInterval? = nil
}
extension EnvironmentValues {
    var illustrationTime: TimeInterval? {
        get { self[IllustrationTime.self] }
        set { self[IllustrationTime.self] = newValue }
    }
}

struct MotionClock {
    let active: Bool
    let sample: TimeInterval?
    init(running: Bool, visible: Bool, reduced: Bool, sample: TimeInterval?) {
        active = running && visible && !reduced && sample == nil
        self.sample = running && !reduced ? sample : nil
    }
}

struct MotionLayer<Content: View>: View {
    let running: Bool
    let framesPerSecond: Double
    @ViewBuilder let content: (TimeInterval?) -> Content
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.illustrationTime) private var sample

    var body: some View {
        let clock = MotionClock(running:running,visible:visible,reduced:reduced,sample:sample)
        TimelineView(.animation(minimumInterval:1 / max(1,min(30,framesPerSecond)),paused:!clock.active)) { frame in
            content(clock.active ? frame.date.timeIntervalSinceReferenceDate : clock.sample)
        }
        .background(WindowObserver(visible:$visible))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Paint and ink for instruments. The darkest color is reserved for video.
// All interface surfaces use the same dark ramp. Light paper is confined to
// illustrations of a physical cassette and never used behind controls.
enum Enamel {
    static let night = Color(red:0.049,green:0.064,blue:0.076)
    static let face = Color(red:0.090,green:0.110,blue:0.126)
    static let light = Color(red:0.132,green:0.161,blue:0.178)
    static let raised = Color(red:0.172,green:0.204,blue:0.221)
    static let rim = Color(red:0.246,green:0.286,blue:0.31)
    static let type = Color(red:0.956,green:0.967,blue:0.973)
    static let muted = Color(red:0.698,green:0.744,blue:0.767)
    static let mint = Color(red:0.466,green:0.902,blue:0.773)
    static let gold = Color(red:1,green:0.793,blue:0.489)
    static let flame = Color(red:1,green:0.568,blue:0.473)
    static let gutter: CGFloat = 20
    static let radius: CGFloat = 9
    static let stripe = [Color(red:0.964,green:0.382,blue:0.217),gold,mint]
    static let key = LinearGradient(colors:[light,face],startPoint:.top,endPoint:.bottom)
}
struct Inlay: View {
    var height: CGFloat = 17
    var body: some View {
        HStack(spacing:height*0.08) {
            ForEach(0..<3,id:\.self) { i in
                RoundedRectangle(cornerRadius:height*0.08)
                    .fill(Enamel.stripe[i]).frame(width:height*0.31,height:height)
            }
        }.fixedSize().accessibilityHidden(true)
    }
}

// A raised key with different pressed, focused, disabled and hovered states.
// Scale only the drawing. The interactive bounds stay fixed throughout.
struct DeckButton: ButtonStyle {
    enum Finish { case light, primary, glass, plain, warm, destructive }
    var finish: Finish = .glass
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @KeyFocus private var focused
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false

    private var foreground: Color {
        switch finish {
        case .light,.warm,.primary,.destructive: return Enamel.night
        case .glass,.plain: return Enamel.type
        }
    }
    private var fill: Color {
        switch finish {
        case .light: return Enamel.mint
        case .primary: return Enamel.mint
        case .warm: return Enamel.gold
        case .destructive: return Enamel.flame
        case .glass: return Enamel.raised.opacity(0.97)
        case .plain: return .clear
        }
    }
    func makeBody(configuration: Configuration) -> some View {
        let over = hovering && enabled
        let box = RoundedRectangle(cornerRadius:compact ? 8 : 10,style:.continuous)
        let down = configuration.isPressed
        let rim: Color = focused ? Enamel.type : style.strong ? Enamel.muted : .white.opacity(over ? 0.38 : finish == .plain ? 0 : 0.13)
        configuration.label
            .font((compact ? style.label : style.body).weight(.semibold))
            .foregroundStyle(enabled ? foreground : Enamel.muted)
            .lineLimit(1).fixedSize()
            .padding(.horizontal,compact ? 9 : 13)
            .frame(minWidth:compact ? 29 : 34,minHeight:compact ? 29 : 34)
            .background(box.fill(enabled ? fill : Enamel.light))
            .background(box.fill(Enamel.night.opacity(finish == .plain ? 0 : 0.65)).offset(y:down ? 0 : 1))
            .overlay(box.fill(down ? .black.opacity(0.13) : over ? .white.opacity(0.09) : .clear))
            .overlay(box.strokeBorder(rim,lineWidth:style.stroke))
            .overlay(box.inset(by:-3).stroke(focused ? Enamel.gold : .clear,lineWidth:2))
            .scaleEffect(reduced ? 1 : down ? 0.966 : over ? 1.015 : 1)
            .animation(reduced ? nil : TapeMotion.press,value:down)
            .animation(reduced ? nil : TapeMotion.hover,value:over)
            .saturation(enabled ? 1 : 0)
            .contentShape(Rectangle()).focusEffectDisabled().onHover { hovering = $0 }
    }
}
