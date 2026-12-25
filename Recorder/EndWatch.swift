// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A decision about the Mac recording. Analog RCA supplies no tape-position
// or transport metadata and a dropout is indistinguishable from an ending.
struct EndWatch: Equatable, Sendable {
    enum Decision: Equatable { case watch, countdown(Int), finish }
    static let limits = [120,300,600,1200]
    static let grace = 30
    static let shortLimits = [35,50,80]
    private var last: Int?
    private var movingMS = 0, unknownMS = 0
    private(set) var witnessed = false
    private(set) var idleMS = 0
    private(set) var timerMS = 0
    private(set) var quietMS = 0
    private(set) var quietKind: TapeSample.Kind?
    private(set) var dismissed = false
    private(set) var lastSceneMS: Int?
    private var leftLow = 0.0, leftHigh = 0.0, rightLow = 0.0, rightHigh = 0.0
    var idleSeconds: Int { idleMS/1000 }
    var possibleEnd: Bool { witnessed && !dismissed && idleMS >= 45_000 }
    var longPause: Bool { witnessed && !dismissed && quietMS >= 120_000 }
    var checkInput: Bool { !dismissed && !witnessed && idleMS >= 45_000 }
    var alert: Bool { possibleEnd || longPause || checkInput }

    // One "Keep Recording" is sufficient for this entire gap. An unrelated
    // audio blip or decoder hiccup must not start another countdown.
    mutating func keep() { dismissed = true }
    mutating func restartTimer() { timerMS = 0 }
    mutating func reset() { self = Self() }

    mutating func add(_ sample: TapeSample, second: Int, receivedMS: Int, limit: Int?) -> Decision {
        let span = sample.endMS - sample.startMS
        guard (800...1_200).contains(span) else { reset(); return .watch }
        if let last, second != last+1 { reset() }
        last = second
        if sample.kind == .unknown {
            unknownMS += span
            if unknownMS > 2_000 { reset(); return .watch }
        } else { unknownMS = 0 }
        if sample.kind == .program {
            movingMS += span
            if movingMS >= 2_000 {
                witnessed = true
                dismissed = false
                lastSceneMS = max(0,receivedMS)
            }
        } else { movingMS = 0 }
        if [.still,.dark,.camera].contains(sample.kind) {
            quietMS = (quietKind == sample.kind ? quietMS : 0) + span
            quietKind = sample.kind
        } else {
            quietKind = nil
            quietMS = 0
        }
        guard sample.kind == .idle else { timerMS = 0; idleMS = 0; return .watch }
        // Keep separate limits for both input channels. If the level drifts,
        // begin a fresh quiet period. Never average a changing track away.
        let l = sample.leftFloorDB, r = sample.rightFloorDB
        if idleMS == 0 || max(leftHigh,l)-min(leftLow,l) > 3 || max(rightHigh,r)-min(rightLow,r) > 3 {
            timerMS = 0
            idleMS = 0
            leftLow = l; leftHigh = l
            rightLow = r; rightHigh = r
        }
        leftLow = min(leftLow,l); leftHigh = max(leftHigh,l)
        rightLow = min(rightLow,r); rightHigh = max(rightHigh,r)
        idleMS += span
        guard witnessed, !dismissed, let limit, Self.limits.contains(limit) || Self.shortLimits.contains(limit) else { return .watch }
        timerMS += span
        let remaining = limit-timerMS/1000
        if remaining <= 0 { return .finish }
        let grace = Self.shortLimits.contains(limit) ? limit-20 : Self.grace
        return remaining <= grace ? .countdown(remaining) : .watch
    }
}
