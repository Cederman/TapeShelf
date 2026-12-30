// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// A decision about the Mac recording. Analog RCA supplies no tape-position
// or transport metadata and a dropout is indistinguishable from an ending.
struct EndWatch: Equatable, Sendable {
    enum Decision: Equatable { case watch, countdown(Int), finish }
    static let limits = [120,300,600,1200]
    static let grace = 30
    static let shortLimits = [35,50,80]
    enum Policy: Hashable, Sendable {
        case alertOnly, idle(Int), videoLoss(Int), shortTest(Int)

        var limit: Int? {
            switch self {
            case .alertOnly: return nil
            case .idle(let s), .videoLoss(let s): return limits.contains(s) ? s : nil
            case .shortTest(let s): return shortLimits.contains(s) ? s : nil
            }
        }
        var videoOnly: Bool {
            if case .videoLoss = self { return limit != nil }
            return false
        }
        var short: Bool {
            if case .shortTest = self { return true }
            return false
        }
        var includesDarkPAL: Bool { self == .idle(600) || self == .idle(1200) }
        var countdown: Int? { limit.map { short ? $0-20 : grace } }
        var logReason: String {
            guard let limit else { return "smartEndWatchOnly" }
            return videoOnly ? "videoLossAfter\(limit)s" : "smartEndAfter\(limit)s"
        }
    }

    // Keep this path separate from decoder blue. The transition is
    // single-use. Any break requires another run of confirmed playback.
    private enum PALRun: Equatable, Sendable {
        case waiting, tape(movingMS: Int, sincePlayback: Int?), switched
        case dark(ms: Int, leftFloor: Double, rightFloor: Double)

        var ready: Bool {
            if case let .tape(_,age?) = self { return age <= 60_000 }
            return false
        }

        mutating func add(_ sample: TapeSample, span: Int, witnessed: Bool) {
            switch sample.palInput {
            case .tape:
                // The last shot may be stationary with sound. Require a
                // moving shot in the same uninterrupted run of flagged PAL.
                var moving = 0, age: Int?
                if case let .tape(ms,sincePlayback) = self { moving = ms; age = sincePlayback }
                moving = sample.movingWithSound ? moving+span : 0
                self = .tape(movingMS:moving,sincePlayback:moving >= 2_000 ? 0 : age.map { $0+span })
            case .switching:
                self = witnessed && ready ? .switched : .waiting
            case let .darkNoise(left,right):
                if case let .dark(ms,l,r) = self {
                    // Allow a deck's noise floor to settle downwards, but
                    // treat a rise on either channel as possible new audio.
                    guard left <= l+3, right <= r+3 else { self = .waiting; return }
                    self = .dark(ms:ms+span,leftFloor:min(l,left),rightFloor:min(r,right))
                } else if witnessed && (ready || self == .switched) {
                    self = .dark(ms:span,leftFloor:left,rightFloor:right)
                } else { self = .waiting }
            case .other:
                self = .waiting
            }
        }
    }

    private var pal = PALRun.waiting
    private(set) var policy = Policy.alertOnly
    private var last: Int?
    private var movingMS = 0, unknownMS = 0
    private(set) var witnessed = false
    private(set) var idleMS = 0
    private(set) var videoLossMS = 0
    private(set) var timerMS = 0
    private(set) var quietMS = 0
    private(set) var quietKind: TapeSample.Kind?
    private(set) var dismissed = false
    private(set) var lastSceneMS: Int?
    private var leftLow = 0.0, leftHigh = 0.0, rightLow = 0.0, rightHigh = 0.0
    var darkMS: Int {
        if case let .dark(ms,_,_) = pal, policy.includesDarkPAL { return ms }
        return 0
    }
    var gapMS: Int { policy.videoOnly ? videoLossMS : max(idleMS,darkMS) }
    var possibleEnd: Bool { witnessed && !dismissed && gapMS >= 45_000 }
    var longPause: Bool { witnessed && !dismissed && darkMS == 0 && quietMS >= 120_000 }
    var checkInput: Bool { !dismissed && !witnessed && gapMS >= 45_000 }
    var alert: Bool { possibleEnd || longPause || checkInput }

    // One "Keep Recording" is sufficient for this entire gap. An unrelated
    // audio blip or decoder hiccup must not start another countdown.
    mutating func keep() { dismissed = true }
    mutating func select(_ value: Policy) {
        guard value != policy else { return }
        policy = value
        timerMS = 0
    }
    mutating func reset() { self = Self() }

    mutating func add(_ sample: TapeSample, second: Int, receivedMS: Int, policy: Policy,
                      countTime: Bool = true) -> Decision {
        let span = sample.endMS - sample.startMS
        guard (800...1_200).contains(span) else { reset(); return .watch }
        if let last, second != last+1 { reset() }
        select(policy)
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
        pal.add(sample,span:span,witnessed:witnessed)
        videoLossMS = sample.videoLost ? videoLossMS + span : 0
        if sample.kind == .idle { addQuietInterval(sample,span:span) }
        else { idleMS = 0 }
        // A setting change starts a fresh timer. Neither timer can extend
        // past the current uninterrupted run of its own input condition.
        guard countTime, witnessed, !dismissed, let limit = policy.limit, let grace = policy.countdown else {
            timerMS = 0
            return .watch
        }
        timerMS = min(gapMS,timerMS+span)
        let remaining = limit-timerMS/1000
        if remaining <= 0 { return .finish }
        return remaining <= grace ? .countdown(remaining) : .watch
    }

    private mutating func addQuietInterval(_ sample: TapeSample, span: Int) {
        // Keep separate limits for both input channels. If the level drifts,
        // begin a fresh quiet period. Never average a changing track away.
        let l = sample.leftFloorDB, r = sample.rightFloorDB
        if idleMS == 0 || max(leftHigh,l)-min(leftLow,l) > 3 || max(rightHigh,r)-min(rightLow,r) > 3 {
            idleMS = 0
            leftLow = l; leftHigh = l
            rightLow = r; rightHigh = r
        }
        leftLow = min(leftLow,l); leftHigh = max(leftHigh,l)
        rightLow = min(rightLow,r); rightHigh = max(rightHigh,r)
        idleMS += span
    }
}
