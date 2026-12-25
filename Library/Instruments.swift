// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct ChannelMeter: View {
    let name: String
    let level: Double
    let hasSamples: Bool
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let value = hasSamples ? (level.isFinite ? String(format:"%.1f",level) : "−∞") : "—"
        let high = hasSamples && level > -3
        let amount = hasSamples ? MonitorSnapshot.levelFraction(level) : 0
        HStack(spacing:6) {
            Text(name.prefix(1)).fontWeight(.bold).frame(width:11)
            MeterStrip(fraction:amount,strong:style.strong)
                .animation(reduced || !hasSamples ? nil : .easeOut(duration:0.19),value:amount)
                .frame(height:style.large ? 12 : 10)
            Text((high ? "! " : "") + value).fontWeight(high ? .bold : .medium)
                .foregroundStyle(high ? Enamel.flame : Enamel.type)
                .frame(width:style.large ? 49 : 42,alignment:.trailing)
        }
        .font(style.label.monospacedDigit())
        .reading(name + " audio level",Spoken.level(level,hasSamples:hasSamples),live:true)
        .help(name + " input. Average level in dBFS. An exclamation mark means the level exceeds −3 dBFS.")
    }
}

private struct MeterStrip: View, Animatable {
    var fraction: Double
    let strong: Bool
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }
    var body: some View {
        Canvas { g,b in
            let count = max(10,min(48,Int(b.width/5)))
            let pitch = b.width/CGFloat(count)
            let v = min(1,max(0,fraction))
            for i in 0..<count {
                let x = Double(i)*pitch
                let band = CGRect(x:x,y:0,width:max(1,pitch-1.25),height:b.height)
                let path = Path(roundedRect:band,cornerRadius:min(1,pitch*0.19))
                let level = Double(i)/Double(count)
                let ink = level >= 0.94 ? Enamel.flame : level >= 0.8 ? Enamel.gold : Enamel.mint
                g.fill(path,with:.color(.white.opacity(strong ? 0.22 : 0.13)))
                let width = min(pitch,v*b.width-x)
                if width > 0 {
                    var tile = g
                    tile.clip(to:Path(CGRect(x:x,y:0,width:width,height:b.height)))
                    tile.fill(path,with:.linearGradient(Gradient(colors:[ink,ink.opacity(strong ? 1 : 0.79)]),startPoint:.zero,endPoint:CGPoint(x:0,y:b.height)))
                }
            }
        }
    }
}

enum InstrumentPage: String, CaseIterable {
    case video = "Video", audio = "Audio", levels = "Levels", adjust = "Adjust"

    struct Metric: Identifiable {
        var id: String { name }
        let name: String
        let value: String
        var hint = ""
        var alert = false
        var spoken: String? = nil
        var speech: String { spoken ?? (value == "—" ? "No reading" : value) }
    }

    @MainActor func metrics(_ s: MonitorSnapshot, screen: Screen) -> [Metric] {
        let check = s.check
        let input = RecentInput(rows:screen.recent)
        switch self {
        case .video:
            let summary = screen.recent.reduce(into:PlaybackSummary()) { $0.add($1,menu:true) }
            return [
                Metric(name:"Stable PAL checks",value:"\(check.locked) of \(check.polls)",hint:"Stable sync checks out of all checks in the last interval. The heading shows the latest result."),
                Metric(name:"Incomplete frames",value:"\(s.incomplete)",alert:s.incomplete > 0),
                Metric(name:"VCR flag",value:input.vcrReading,hint:"A signal from the decoder. Check the player to confirm motion and speed."),
                Metric(name:"Idle frames",value:"\(s.picture.flat)"),
                Metric(name:"Longest interval",value:s.longestGapMS.map { String(format:"%.1f ms",$0) } ?? "—",hint:"Longest gap between complete frames on this Mac."),
                Metric(name:"Short / long fields",value:"\(s.shortRuns) / \(s.longRuns)",alert:s.shortRuns != 0 || s.longRuns != 0,
                       spoken:"\(s.shortRuns) short and \(s.longRuns) long field runs"),
                Metric(name:"Steady changes",value:"\(summary.steady) of \(summary.windows) s",hint:"Moving picture with stable sync in recent history."),
                Metric(name:"Audio with PAL sync",value:"\(summary.audioWithLock) s",hint:"Intervals with both sound and PAL lock. Watch the recording to check lip sync.")
            ]
        case .audio:
            let minute = input.tapeLevels
            let seconds = screen.recent.reduce(0.0) { $0 + $1.interval }
            let rate = Double(screen.recent.reduce(0) { $0 + $1.samples }) / max(0.01,seconds)
            let speed = screen.listeningSpeed.map { String(format:"%.3f×",$0) } ?? (screen.listening ? "Checking" : "Off")
            return [
                Metric(name:"Incoming audio",value:seconds < 2.5 ? "—" : String(format:"%.0f Hz",rate),hint:"Average input sample frames per second. Expect about 48,000."),
                Metric(name:"Mac playback",value:speed,hint:"Local audio speed over up to 12 seconds. Tape speed is unknown."),
                Metric(name:"Sample frames",value:s.samples.formatted()),
                Metric(name:"Full-scale samples",value:"\(s.rails)",alert:s.rails > 0),
                Metric(name:"White input peak",value:IntervalCheck.peakText(check.peakDB)),
                Metric(name:"Tape peak · white",value:IntervalCheck.peakText(minute.peak),hint:"Peak on the white input during recent stable PAL tape checks."),
                Metric(name:"Tape at full scale",value:"\(minute.hits) of \(minute.intervals) s",hint:"\(minute.fullScale) samples reached the digital limit. Listen to the passage to check for distortion.",alert:minute.hits > 1),
                Metric(name:"Mac monitor",value:screen.airExternal ? "AirPlay" : screen.reviewAudio ? "Review" : screen.listening ? "White · mono" : "Muted")
            ]
        case .levels:
            let r = check.raster, minute = input.tapeLevels
            return [
                Metric(name:"Luma · 1–99%",value:check.levels.range,hint:"Brightness range in the central picture, excluding the top and bottom one percent."),
                Metric(name:"Low / high limits",value:check.levels.limits,hint:"Share of central picture samples at 0–1 or 254–255. A high value can suggest lost detail."),
                Metric(name:"Colour lock",value:"\(check.colorPositive) of \(check.colorReads)"),
                Metric(name:"Colour row difference",value:r.delta.map { String(format:"%.2f",$0) } ?? "—",hint:"Average colour change eight rows apart. This varies with the scene."),
                Metric(name:"Line shift · frames",value:"\(r.slanted) of \(r.frames)",hint:"An estimate from picture detail. Diagonal lines in the scene can count as a shift."),
                Metric(name:"Tape limits",value:minute.limits,hint:"Low and high samples from the past minute when PAL and the VCR flag agreed. Adjusting the picture resets the count."),
                Metric(name:"Bright extremes",value:"\(minute.hot) of \(minute.intervals) s",hint:"Checks with at least one percent of tape samples at the upper limit."),
                Metric(name:"Contrast",value:screen.levels.map { String($0.contrast) } ?? "—",hint:"Select Adjust to change incoming levels before capture.")
            ]
        case .adjust: return []
        }
    }
}

struct ReadingsTable: View {
    let readings: [InstrumentPage.Metric]
    @Environment(\.readingStyle) private var style
    private func cell(_ metric: InstrumentPage.Metric) -> some View {
        HStack(spacing:4) {
            Text(metric.name).foregroundStyle(style.strong ? Sleeve.ink : Sleeve.muted)
            Spacer(minLength:0)
            if metric.alert {
                Image(systemName:"exclamationmark.triangle.fill").font(.caption).foregroundStyle(Sleeve.red)
            }
            Text(metric.value).fontWeight(.semibold).foregroundStyle(metric.alert ? Sleeve.red : Sleeve.ink)
                .monospacedDigit().layoutPriority(1)
        }.lineLimit(1).minimumScaleFactor(0.9).frame(minHeight:style.large ? 22 : 18)
            .reading(metric.name,metric.speech,help:metric.hint.isEmpty ? nil : metric.hint,live:true)
            .help(metric.hint.isEmpty ? metric.name + " · " + metric.speech : metric.hint)
    }

    var body: some View {
        VStack(spacing:0) {
            ForEach(0..<(readings.count+1)/2,id:\.self) { i in
                HStack(spacing:12) {
                    cell(readings[i*2]).frame(maxWidth:.infinity)
                    Divider().frame(height:13)
                    if readings.count > i*2+1 { cell(readings[i*2+1]).frame(maxWidth:.infinity) }
                }.accessibilityElement(children:.contain)
                if i < (readings.count-1)/2 { Divider() }
            }
        }.font(style.label).accessibilityElement(children:.contain)
    }
}
