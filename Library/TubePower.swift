// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// A warm cathode lights a wide raster. On shutdown vertical deflection
// fails first, leaving a line, then a point that cools on the glass.
struct BeamEnvelope: Equatable {
    var width = 1.0
    var height = 1.0
    var light = 1.0
    var bloom = 0.0
    var spark = 0.0

    static let off = Self(width:0.81,height:0.62,light:0)
    static let on = Self()

    private static func smooth(_ value: Double) -> Double {
        let t = min(1,max(0,value))
        return t*t*(3-2*t)
    }

    static func ignite(_ t: Double) -> Self {
        guard t > 0 else { return .off }
        guard t < 1 else { return .on }
        let swell = smooth(t/0.55)*(1-smooth((t-0.55)/0.45))
        return Self(width:0.81+0.19*smooth(t/0.43)+0.026*swell,
                    height:0.62+0.38*smooth(t/0.52)+0.026*swell,
                    light:smooth(t/0.73),bloom:smooth(t/0.33)*(1-smooth((t-0.34)/0.66)))
    }

    static func collapse(_ t: Double) -> Self {
        guard t > 0 else { return .on }
        guard t < 1 else { return .off }
        let line = smooth(t/0.22)
        let point = smooth((t-0.28)/0.22)
        let tail = exp(-4.9*max(0,t-0.55))*(1-smooth((t-0.75)/0.25))
        return Self(width:1-point,height:1-line,light:1-line,spark:line*tail)
    }

    func starting(at previous: Self, fraction t: Double) -> Self {
        let amount = Self.smooth(t/0.24)
        func mix(_ a: Double,_ b: Double) -> Double { a+(b-a)*amount }
        return Self(width:mix(previous.width,width),height:mix(previous.height,height),
                    light:mix(previous.light,light),bloom:mix(previous.bloom,bloom),spark:mix(previous.spark,spark))
    }
}

struct TubeSource: Equatable {
    let recording: UUID
    let job: ReviewJob?
    var picture = false
    var reduced = false

    static func == (left: Self,right: Self) -> Bool {
        left.recording == right.recording && left.job === right.job &&
        left.picture == right.picture && left.reduced == right.reduced
    }
}

struct TubeTransition: Equatable {
    let start: TimeInterval
    let closing: MovieProgress?
    var interrupted: BeamEnvelope?
    var duration: TimeInterval { closing == nil ? 0.46 : 0.42 }

    func beam(at now: TimeInterval) -> BeamEnvelope {
        let t = (now-start)/duration
        let value = closing == nil ? BeamEnvelope.ignite(t) : .collapse(t)
        if let interrupted, t < 0.24 { return value.starting(at:interrupted,fraction:t) }
        return value
    }

    static func change(from prior: TubeSource, to next: TubeSource, during transition: Self?,
                       at now: TimeInterval) -> Self? {
        guard !next.reduced, !next.picture, prior.recording == next.recording,
              (prior.job == nil) != (next.job == nil) else { return nil }
        let current = transition.flatMap { now < $0.start+$0.duration ? $0.beam(at:now) : nil }
        return Self(start:now,closing:prior.job?.progress,interrupted:current)
    }
}
