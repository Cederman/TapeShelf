// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum USBProbeFeedback { case idle, checking, waiting }

// Display evidence for Viewfinder and the live TV waiting screen. It never
// changes recording, local audio, stills or the independent end-of-tape watch.
enum ViewfinderRaster: Equatable {
    case empty, picture, decoderBlue, nearBlack

    // The windowed signal report can lag by a second. Only replace a flat
    // output if the *entire current UYVY frame* is a uniform decoder field.
    // Even a single changed pixel gets through on the very next render.
    static func classify(_ data: Data, width: Int, height: Int) -> Self {
        guard width == 720, height == 576, data.count == 720*576*2 else { return .picture }
        if isNearBlack(data) { return .nearBlack }
        return data.withUnsafeBytes { bytes in
            guard let p = bytes.baseAddress?.assumingMemoryBound(to:UInt8.self),
                  p[1] == 35, p[3] == 35, p[0] == 212,
                  abs(Int(p[2])-128) <= 84,
                  memcmp(p,p.advanced(by:4),bytes.count-4) == 0 else { return .picture }
            return .decoderBlue
        }
    }

    static func isNearBlack(_ bytes: Data) -> Bool {
        guard bytes.count == PALTransport.videoSize else { return false }
        return bytes.withUnsafeBytes { raw in
            let p = raw.bindMemory(to:UInt8.self)
            // Exclude the noisy analogue borders. Check luma and both
            // chroma channels so a dark colour or caption stays visible.
            for row in 16..<560 {
                var i = (row*720+24)*2
                let end = (row*720+696)*2
                while i < end {
                    if p[i+1] > 34 || p[i] < 108 || p[i] > 148 { return false }
                    i += 2
                }
            }
            return true
        }
    }
}

enum ViewfinderSignal: Equatable {
    case starting, needsDevice, deviceLeft, restart, switching
    case acquiring, needsVideo, videoLeft, showing, locked, stalled

    var waitingForDevice: Bool { self == .needsDevice || self == .deviceLeft }
    var waitingForVideo: Bool { self == .needsVideo || self == .videoLeft }
    var waiting: Bool { waitingForDevice || waitingForVideo || self == .restart || self == .starting || self == .switching || self == .acquiring }
    var connectionCount: Int {
        switch self {
        case .needsDevice,.deviceLeft,.restart,.starting: return 0
        case .needsVideo,.videoLeft,.acquiring,.switching: return 1
        case .showing,.stalled: return 2
        case .locked: return 3
        }
    }

    var shortLabel: String {
        switch self {
        case .needsDevice: return "Waiting for USB"
        case .deviceLeft: return "USB disconnected"
        case .restart: return "Restart needed"
        case .starting: return "Checking USB"
        case .switching: return "Switching input"
        case .acquiring: return "USB connected"
        case .needsVideo: return "Waiting for video"
        case .videoLeft: return "Video signal lost"
        case .showing: return "Checking sync"
        case .locked: return "PAL picture"
        case .stalled: return "Last frame"
        }
    }

    static func resolve(blocked: Bool, disconnected: Bool, reconnecting: Bool, routing: Bool,
                        stale: Bool, previousDevice: Bool, previousPicture: Bool,
                        raster: ViewfinderRaster, state: SignalState?, sample: MonitorSnapshot?,
                        connected: Bool = false) -> Self {
        if blocked { return .restart }
        if routing { return .switching }
        if disconnected || (reconnecting && sample == nil && raster == .empty) {
            return previousDevice ? .deviceLeft : .needsDevice
        }
        if stale && raster != .empty { return .stalled }
        if raster == .empty {
            return !connected && state == nil && sample == nil ? .starting : .acquiring
        }
        // While the very first interval is filling, the adapter can already
        // supply its blue field. Stay in setup only with a real absence poll.
        // Unknown/weak sync and all non-uniform pictures are always visible.
        if raster == .decoderBlue && state == .absent && sample == nil && !previousPicture {
            return .acquiring
        }
        if raster == .decoderBlue, let sample, sample.interval >= 0.75,
           sample.picture.flat >= 12, sample.picture.showsIdlePattern(for:state),
           sample.check.locked == 0, sample.check.polls >= 3, sample.check.missing == 0 {
            return previousPicture ? .videoLeft : .needsVideo
        }
        return state == .stable(.pal) ? .locked : .showing
    }
}

@MainActor extension Screen {
    var quietBlackInput: Bool {
        guard presentation == .locked, let last = recent.last, let prior = recent.dropLast().last,
              last.elapsed == prior.elapsed+1 else { return false }
        return Self.quietBlack(prior) && Self.quietBlack(last)
    }

    var playbackLooksPaused: Bool { raster == .nearBlack && quietBlackInput }

    private static func quietBlack(_ sample: MonitorSnapshot) -> Bool {
        let check = sample.check
        return sample.quietCameraPossible && check.vcrReads == check.polls && check.missing == 0 &&
            (0.8...1.2).contains(sample.interval) && (23...27).contains(sample.rate) &&
            sample.incomplete == 0 && sample.videoErrors == 0 && sample.audioErrors == 0 &&
            sample.shortRuns == 0 && sample.longRuns == 0 &&
            (45_000...51_000).contains(Double(sample.samples)/sample.interval) &&
            (sample.audio == .quiet || sample.audio == .silence) &&
            (check.peakDB ?? -.infinity) < -42 && (check.rightPeakDB ?? -.infinity) < -42 &&
            check.levels.count > 0 && check.levels.quantile(0.99) <= 22
    }

    var presentation: ViewfinderSignal {
        ViewfinderSignal.resolve(blocked:unsafeRetry,disconnected:interruption != nil,
            reconnecting:deviceRetry,routing:routing,stale:lastFrameAge != nil,
            previousDevice:everConnected,previousPicture:hadPicture,
            raster:raster,state:state,sample:snapshot,connected:hardware != nil)
    }
}
