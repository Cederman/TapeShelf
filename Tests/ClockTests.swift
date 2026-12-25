// SPDX-License-Identifier: GPL-2.0-or-later
// Fast timing-only replay of a PAL session. Schedules use a shared host
// clock with independently configurable packet cadences. No payload reads,
// USB or file writing. Tests use the exact writer's packet clock.
import Foundation

@main enum ClockTests {
    struct Result {
        var video = 0, pcm = 0, soundBlocks = 0
        var lastPicture = -1, lastSound = -1
        var excursions = 0, notes = 0
        var worstSkew = 0.0, worstOrder = 0
        var endSkew = 0.0
        var closestPicture: Double?
        var lastWire = -1, firstError: Int?
        var lastPartStart = 0
        var holes = 0
        var evidence = ClockEvidence()
        mutating func ingest(_ block: TimestampedBlock, nominalStart: Double) {
            if block.event != nil { notes += 1 }
            let at = block.ms
            if at - lastPartStart >= 15_000 { lastPartStart = at }
            if at < lastPartStart {
                excursions += 1
                if firstError == nil { firstError = at }
            }
            worstOrder = max(worstOrder,lastWire-at)
            lastWire = max(lastWire,at)
            if block.source.video {
                precondition(at>lastPicture)
                if lastPicture >= 0 && (at+19)/40 != (lastPicture+19)/40+1 { holes += 1 }
                lastPicture = at
                video += 1
                if let relative = closestPicture {
                    endSkew = Double(at) - nominalStart - relative
                    worstSkew = max(worstSkew,abs(endSkew))
                }
            } else {
                precondition(at>lastSound)
                lastSound = at
                soundBlocks += 1
                pcm += block.source.payload.count/4
                closestPicture = Double(at)-nominalStart
            }
        }
    }

    static func run(videoPPM: Int, audioPPM: Int, seconds: Int = 10800, jitter: Bool = false, batch: Bool = false,
                    audioGap: Range<Int>? = nil, density: Int = 0) -> Result {
        let start = 2_000_000_000
        let boundary = seconds*1_000_000_000
        var timeline = PacketTimeline()
        let sound = (383...385).map { Data(repeating:0,count:$0*4) }
        // A fixed USB service interval can carry a variable number of PCM
        // frames. Each group of 41 blocks has one extra or one fewer frame.
        func payload(_ index: Int) -> Data {
            if density == 0 { return sound[1] }
            let slot = index % 41
            let deviation = slot == 40 ? density : [0,-1,1][slot % 3]
            return sound[1+deviation]
        }
        let picture = Data() // Clock uses the declared frame period.
        let v = (1_000_000-videoPPM)*40, a = (1_000_000-audioPPM)*8
        var vt = v, at = a
        var result = Result()
        func drain(_ final: Bool) {
            while let packet = timeline.next(draining:final) {
                let base = packet.source.video ? result.video*v : result.soundBlocks*a
                result.ingest(packet,nominalStart:Double(base)/1e6)
            }
            precondition(timeline.pendingCount <= 88)
        }
        while min(vt,at) <= boundary {
            let video = vt < at
            let wire = video ? vt : at
            // Deterministic delivery jitter, applied after the nominal time.
            let delay = batch && !video && wire>1_000_000_000 ? max(0,48_000_000 - (wire%2_000_000_000)) : (jitter ? (wire/1009 % 3_000_000) : 0)
            if !video, audioGap?.contains(at/a) == true { at += a; continue }
            let block = IncomingBlock(video:video,hostNS:UInt64(start+wire+delay),payload:video ? picture : payload(at/a-1),intact:true)
            timeline.append(block)
            drain(false)
            if video { vt += v } else { at += a }
        }
        drain(true)
        precondition(timeline.pendingCount == 0)
        result.evidence = timeline.clock!.evidence
        let count = boundary/a-(audioGap?.count ?? 0)
        let extra = density*(count/41) - (density != 0 && (count%41)%3 == 2 ? 1 : 0)
        precondition(result.video == boundary/v && result.soundBlocks == count && result.pcm == count*384+extra)
        return result
    }

    static func main() {
        setbuf(stdout,nil)
        for (v,a,noisy) in [(0,0,false),(60,60,false),(-60,-60,false),(0,60,false),(0,-60,false),(75,75,true)] {
            let r = run(videoPPM:v,audioPPM:a,jitter:noisy)
            print(String(format:"3h V/A %d/%d ppm ±%d ms · %d frames · %d PCM · %.3f ms max |skew| · %d notes · %d ms reorder · %d late crossings · %d grid slips · first at %d ms",
                  v,a,noisy ? 3 : 0,r.video,r.pcm,r.worstSkew,r.notes,r.worstOrder,r.excursions,r.holes,r.firstError ?? -1))
            precondition(r.worstSkew < 10 && r.worstOrder == 0 && r.excursions == 0 && r.notes == 0 && r.evidence.valid)
            if v == a { precondition(r.holes == 0 && r.evidence.videoSteps == 0) }
            if a != 0 { precondition(abs(r.evidence.audioOffsetMS - a*10800/1000) <= 6) }
        }
        for density in [-1,1] {
            let r = run(videoPPM:0,audioPPM:0,jitter:true,density:density)
            print(String(format:"3h variable PCM %+d per 41 · %d frames · %d PCM · %.3f ms max |skew| · %d notes · %d late crossings · %d ms PCM correction · %d grid slips",
                  density,r.video,r.pcm,r.worstSkew,r.notes,r.excursions,r.evidence.audioOffsetMS,r.holes))
            precondition(r.worstSkew < 10 && r.worstOrder == 0 && r.excursions == 0 && r.notes == 0 && r.evidence.valid)
            precondition(abs(r.evidence.audioOffsetMS - (r.pcm-518400000)/48) <= 6)
        }
        let held = run(videoPPM:0,audioPPM:0,seconds:181,batch:true)
        print("PCM delivery bursts · \(held.evidence.batchedAudio) batched packets · \(held.notes) timing notes · \(held.worstSkew) ms max |skew|")
        precondition(held.excursions == 0 && held.evidence.batchedAudio == 360 && held.worstSkew < 1 && held.notes == 0)
        // A late packet right at Finish has no later observation to prove
        // catch-up. Keep the uncertain interval instead of hiding it.
        let last = run(videoPPM:0,audioPPM:0,seconds:180,batch:true)
        precondition(last.notes == 1 && last.lastSound == 180_040 && last.evidence.batchedAudio == 356)
        let loss = run(videoPPM:0,audioPPM:0,seconds:60,audioGap:1200..<1205)
        precondition(loss.notes == 1 && loss.evidence.batchedAudio == 0 && loss.lastSound == 59_992 && loss.pcm == 2_878_080)
        print("PASS eight accelerated three-hour timing runs, 90 recovered USB bursts, one isolated final delay and a true 40 ms sound gap.")
    }
}
