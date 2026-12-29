// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Stepped NSSliders draw a tick for every value. At 25 frames per second
// that becomes a second, nearly solid line on macOS. Leave the visual slider
// continuous and round the binding instead.
struct PositionRail: View {
    let name: String
    let value: Int
    let limits: ClosedRange<Int>
    var increment = 40
    var timecode = true
    let set: (Int) -> Void
    @Environment(\.isEnabled) private var enabled
    @FocusState private var active: Bool

    static func rounded(_ n: Double, in range: ClosedRange<Int>, increment: Int) -> Int {
        guard n.isFinite, increment > 0 else { return range.lowerBound }
        let v = min(Double(range.upperBound),max(Double(range.lowerBound),n))
        let ticks = ((v-Double(range.lowerBound))/Double(increment)).rounded()
        return min(range.upperBound,range.lowerBound+Int(ticks)*increment)
    }
    private func move(_ step: Int) { set(min(limits.upperBound,max(limits.lowerBound,value+increment*step))) }
    var body: some View {
        Slider(value:Binding(get:{ Double(min(limits.upperBound,max(limits.lowerBound,value))) },
                             set:{ set(Self.rounded($0,in:limits,increment:increment)) }),
               in:Double(limits.lowerBound)...Double(max(limits.lowerBound+1,limits.upperBound)))
            .focusable().focused($active)
            .overlay {
                if enabled && limits.lowerBound < limits.upperBound {
                    Pointer(rail:self,focus:{ active = true }).accessibilityHidden(true)
                }
            }
            .accessibilityLabel(name)
            .accessibilityValue(timecode ? Spoken.time(value,precise:true) : String(value))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(1)
                case .decrement: move(-1)
                @unknown default: break
                }
            }
            .onKeyPress(keys:[.leftArrow,.rightArrow]) { key in
                guard key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else { return .ignored }
                move(key.key == .rightArrow ? 1 : -1)
                return .handled
            }
            .disabled(limits.lowerBound == limits.upperBound)
    }

    // Route the whole press through the release event, even when the pointer
    // leaves a small thumb. The native slider retains keyboard and AX input.
    private struct Pointer: NSViewRepresentable {
        let rail: PositionRail
        let focus: () -> Void
        func makeNSView(context: Context) -> Track { Track() }
        func updateNSView(_ view: Track, context: Context) { view.input = self }

        final class Track: NSView {
            var input: Pointer?
            private var offset: CGFloat?
            private var travel: CGFloat { max(1,bounds.width-20) }
            override func resetCursorRects() { addCursorRect(bounds,cursor:.resizeLeftRight) }
            override func mouseDown(with event: NSEvent) {
                guard let input else { return }
                input.focus()
                let rail = input.rail, limits = rail.limits
                let t = CGFloat(rail.value-limits.lowerBound)/CGFloat(max(1,limits.upperBound-limits.lowerBound))
                let delta = convert(event.locationInWindow,from:nil).x-10-t*travel
                offset = abs(delta) <= 10 ? delta : 0
                mouseDragged(with:event)
            }
            override func mouseDragged(with event: NSEvent) {
                guard let rail = input?.rail, let offset else { return }
                let x = convert(event.locationInWindow,from:nil).x-10-offset
                let range = rail.limits
                let v = Double(range.lowerBound)+Double(x/travel)*Double(range.upperBound-range.lowerBound)
                rail.set(PositionRail.rounded(v,in:range,increment:rail.increment))
            }
            override func mouseUp(with event: NSEvent) {
                mouseDragged(with:event)
                offset = nil
            }
        }
    }
}

extension Paper {
    static func clock(_ ms: Int, precise: Bool = false) -> String {
        let seconds = max(0,ms)/1000
        let base = seconds >= 3600 ?
            String(format:"%d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60) :
            String(format:"%d:%02d",seconds/60,seconds%60)
        return precise && ms%1000 > 0 ? base+String(format:".%03d",ms%1000) : base
    }
}
