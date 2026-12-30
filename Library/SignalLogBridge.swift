// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Convert one completed measurement to a small value type before the USB
// thread resumes. No paths, memory addresses, pictures or PCM leave here.
extension CaptureReading {
    init(sample s: MonitorSnapshot, hint: BlankReading, at host: UInt64) {
        let c = s.check, levels = c.levels
        func number(_ v: Double?) -> Double? {
            guard let v, v.isFinite else { return nil }
            return v
        }
        let high = levels.y[254] + levels.y[255]
        let low = levels.y[0] + levels.y[1]
        var flags: [String] = []
        if s.videoErrors > 0 || s.audioErrors > 0 { flags.append("usbErrors") }
        if c.polls == 0 || c.locked < c.polls { flags.append("unstableSync") }
        if s.picture.flat > 0 { flags.append("idleVideo") }
        if s.rails > 0 { flags.append("fullScale") }
        if s.samples == 0 { flags.append("missingPCM") }
        if c.raster.slanted >= 4 { flags.append("lineShift") }
        if s.shortRuns > 0 || s.longRuns > 0 { flags.append("fieldLength") }
        if s.incomplete > 0 { flags.append("incompleteVideo") }
        if s.interval >= 0.8 && s.rate < 23 { flags.append("lowDelivery") }
        if levels.count > 0 && high * 100 >= levels.count { flags.append("highlightLimit") }
        if levels.count > 0 && low * 100 >= levels.count { flags.append("shadowLimit") }
        self.init(endHostNS:String(host),intervalMS:Int((s.interval*1000).rounded()),
                  classification:PlaybackEvidence(s).rawValue,blankState:hint.phase.rawValue,
                  idleRunMS:hint.durationMS,playbackSeen:hint.observedPlayback,
                  polls:c.polls,stablePAL:c.locked,failedReads:c.missing,
                  vcr:c.vcrPositive,vcrPolls:c.vcrReads,colour:c.colorPositive,colourPolls:c.colorReads,
                  videoFrames:s.picture.flat+s.picture.other,incompleteFrames:s.incomplete,idleFrames:s.picture.flat,
                  videoUSBErrors:s.videoErrors,audioUSBErrors:s.audioErrors,shortFields:s.shortRuns,longFields:s.longRuns,
                  longestFrameMS:number(s.longestGapMS),meanLumaChange:number(c.meanChange),
                  spatialLumaDifference:number(c.across),slantedFrames:c.raster.slanted,analysedFrames:c.raster.frames,
                  chromaRowDifference:number(c.raster.delta),lumaSamples:levels.count,
                  lumaP01:levels.count > 0 ? levels.quantile(0.01) : nil,
                  lumaP99:levels.count > 0 ? levels.quantile(0.99) : nil,
                  lowLimitSamples:low,highLimitSamples:high,pcmFrames:s.samples,
                  leftRMSDBFS:number(s.leftRMS),rightRMSDBFS:number(s.rightRMS),
                  leftPeakDBFS:number(c.peakDB),rightPeakDBFS:number(c.rightPeakDB),
                  leftFullScale:c.whiteFullScale,rightFullScale:max(0,s.rails-c.whiteFullScale),
                  flags:flags,tapeFlag:s.tapeFlag,quietCamera:s.quietCameraPossible,
                  audioStatus:s.audio.rawValue,transport:c.transport,
                  uniformDark:levels.frames > 0 && levels.frames == s.picture.flat+s.picture.other ? levels.uniformDark : nil)
    }
}
