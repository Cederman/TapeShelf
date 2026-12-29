// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Only the ruler, picture strip and signals scrub. Chapter buttons and
// edit handles have their own lanes. Keep the mapping fixed during a drag
// unless the pointer explicitly travels beyond the viewport.
struct TimelineInput: NSViewRepresentable {
    let desk: ReviewDesk
    let player: FamilyPlayer
    let focus: () -> Void

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.input = self }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.finish() }

    final class Surface: NSView {
        var input: TimelineInput?
        private var edgeTimer: Timer?
        private var dragX: CGFloat?
        private var grabOffset: CGFloat = 0
        override var isFlipped: Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds,cursor:.resizeLeftRight)
        }

        override func viewWillMove(toWindow window: NSWindow?) {
            finish()
            NotificationCenter.default.removeObserver(self,name:NSWindow.didResignKeyNotification,object:self.window)
            if let window {
                NotificationCenter.default.addObserver(self,selector:#selector(finish),
                    name:NSWindow.didResignKeyNotification,object:window)
            }
            super.viewWillMove(toWindow:window)
        }

        @objc func finish() {
            edgeTimer?.invalidate()
            edgeTimer = nil
            if dragX != nil { input?.desk.scrubbing = false }
            dragX = nil
        }

        // Include both outer corners of the thumb even at the ends.
        private let inset = TrackScale.overhang
        private var scale: TrackScale? {
            guard let input, bounds.width > 0 else { return nil }
            return TrackScale(span:input.desk.viewport(input.player.length),width:max(1,bounds.width-2*inset))
        }

        override func mouseDown(with event: NSEvent) {
            guard let input, let scale else { return }
            input.focus()
            let player = input.player
            if player.running || player.auditioning { player.pause() }
            input.desk.scrubbing = true
            let hit = convert(event.locationInWindow,from:nil)
            let delta = hit.x-inset-scale.x(player.point)
            let onThumb = scale.span.lowerBound <= player.point && player.point <= scale.span.upperBound
                && hit.y >= 11 && hit.y < 29 && abs(delta) <= inset
            grabOffset = inset + (onThumb ? delta : 0)
            move(to:hit.x-grabOffset)
        }

        override func mouseDragged(with event: NSEvent) {
            guard dragX != nil else { return }
            move(to:convert(event.locationInWindow,from:nil).x-grabOffset)
        }

        override func mouseUp(with event: NSEvent) {
            guard dragX != nil else { return }
            move(to:convert(event.locationInWindow,from:nil).x-grabOffset)
            finish()
        }

        private func move(to x: CGFloat) {
            guard let input, let scale else { return }
            dragX = x
            let time = scale.time(x)
            if input.player.point != time { input.player.seek(time) }
            let outside = (x < 0 && scale.span.lowerBound > 0) ||
                          (x > scale.width && scale.span.upperBound < input.player.length)
            if outside && edgeTimer == nil {
                let timer = Timer(timeInterval:1/30,target:self,selector:#selector(advance),userInfo:nil,repeats:true)
                RunLoop.main.add(timer,forMode:.common)
                edgeTimer = timer
            } else if !outside {
                edgeTimer?.invalidate()
                edgeTimer = nil
            }
        }

        @objc private func advance() {
            guard let input, let x = dragX, let scale, NSEvent.pressedMouseButtons & 1 != 0 else {
                finish()
                return
            }
            let distance = x < 0 ? x : x-scale.width
            let rate = min(1,abs(distance)/80) * (distance < 0 ? -1 : 1)
            let shift = Int((rate*CGFloat(scale.span.count)/45).rounded(.awayFromZero))
            input.desk.pan(to:scale.span.lowerBound+shift,length:input.player.length)
            move(to:x)
        }

        override func magnify(with event: NSEvent) {
            zoom(event,by:exp(-event.magnification*2))
        }

        private func zoom(_ event: NSEvent, by factor: CGFloat) {
            guard dragX == nil, let input, let scale, factor.isFinite else { return }
            let time = scale.time(convert(event.locationInWindow,from:nil).x-inset)
            let target = Int((CGFloat(scale.span.count)*min(3,max(0.33,factor))).rounded())
            input.desk.zoom(to:target,anchor:time,length:input.player.length)
        }

        override func scrollWheel(with event: NSEvent) {
            guard dragX == nil, let input, let scale else { return }
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            let units: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 28
            let horizontal = abs(dx) > abs(dy) || event.modifierFlags.contains(.shift)
            if horizontal {
                let delta = abs(dx) > abs(dy) ? dx : dy
                input.desk.pan(to:scale.span.lowerBound-Int((delta*units*CGFloat(scale.span.count)/scale.width).rounded()),
                               length:input.player.length)
            } else if event.momentumPhase.isEmpty {
                zoom(event,by:exp(-dy*units/170))
            }
        }
    }
}
