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
                guard key.modifiers.isEmpty else { return .ignored }
                move(key.key == .rightArrow ? 1 : -1)
                return .handled
            }
            .disabled(limits.lowerBound == limits.upperBound)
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
