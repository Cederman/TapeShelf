// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

@main
enum SignalTests {
    static func main() {
        if CommandLine.arguments.contains("--replay-local") {
            do {
                try replay()
                try replayPlayback()
                try replayCadence()
                try replaySocketChange()
                try replayVerticalLock()
                try replayTimedCheck()
                try replayPanasonic()
            } catch {
                let message = "Cannot replay local measurements in Validation/. \(error.localizedDescription)\nUse make test for synthetic checks.\n"
                FileHandle.standardError.write(Data(message.utf8))
                exit(EXIT_FAILURE)
            }
            return
        }
        deliveryChecks()
        timedCheck()
        recentInput()
        rasterChecks()
        darkFrameChecks()
        timingAndLevels()
        transitions()
        channels()
        gateChecks()
        blankChecks()
    }

    static func darkFrameChecks() {
        let width = 720, height = 576
        var noise = [UInt8](repeating:128,count:width*height*2)
        for i in 0..<(width*height) {
            noise[i*2+1] = UInt8(13 + i%16)
            noise[i*2] = UInt8(124 + i%9)
        }
        func check(_ image: [UInt8], width: Int = 720) -> ImageLevels {
            var levels = ImageLevels()
            levels.add(image,width:width,height:height)
            return levels
        }
        var levels = check(noise)
        precondition(levels.uniformDark && levels.frames == 1 && levels.count > 0)
        precondition(!check(noise,width:704).uniformDark)
        for field in 0...1 {
            // Detail in just one field, outside the sparse histogram grid.
            let start = (720*(16+field)+24)*2
            var flash = noise
            flash[start+1] = 160
            let bright = check(flash)
            precondition(!bright.uniformDark && bright.y == levels.y)
            var detail = noise, coloured = noise
            for row in 0..<4 {
                for x in 0..<8 {
                    let offset = start + (row*2*720+x)*2
                    detail[offset+1] = 36
                    if x%2 == field { coloured[offset] = 144 }
                }
            }
            precondition(!check(detail).uniformDark && !check(coloured).uniformDark)
            // These subjects are too dim for an absolute brightness test.
            // Move the patch off the tile grid and show it in one field.
            for (shade,w,h) in [(10,64,24),(30,64,24),(64,1,24),(64,64,1)] {
                var subject = noise
                for dy in 0..<h {
                    for dx in 0..<w {
                        subject[((180+field+2*dy)*width+283+dx)*2+1] = UInt8(shade)
                    }
                }
                var final = levels
                final.add(subject,width:width,height:height)
                precondition(!final.uniformDark)
            }
            // Centre each edge inside a block. The adjacent means can
            // differ by less than five levels even with a visible title.
            for columns in [82..<146,24..<696] {
                var band = noise
                for dy in 0..<24 {
                    for x in columns { band[((88+field+2*dy)*width+x)*2+1] = 30 }
                }
                precondition(!check(band).uniformDark)
            }
            var tint = noise
            for i in stride(from:field*2,to:tint.count,by:4) { tint[i] = 134 }
            precondition(!check(tint).uniformDark)
            var patch = noise
            for row in 0..<8 {
                for x in 0..<8 { patch[start+row*4*width+4*x] = 138 }
            }
            precondition(!check(patch).uniformDark)
        }
        var last = noise
        last[(559*width+695)*2] = 52
        levels.add(last,width:width,height:height)
        levels.add(noise,width:width,height:height)
        precondition(!levels.uniformDark && levels.frames == 3 && levels.count == 3*check(noise).count)
        print("PASS PAL dark frame checks cover both fields, a single highlight, local detail, tint and a late colour change.")
    }

    static func blankChecks() {
        var index = 0, detector = BlankDetector(), gate = PlaybackGate()
        // Recreate the numbers from run 56. This is generated test data.
        func row(blue: Bool = true, steady: Bool = false, vcr: Bool = true,
                 audio: Double = -53.4, peak: Double = -41.7, usb: UInt64 = 0, samples: Int = 48000,
                 skip: Bool = false, flatContent: Bool = false) -> MonitorSnapshot {
            index += skip ? 2 : 1
            var pic = PictureEvidence(), check = IntervalCheck()
            for _ in 0..<4 { check.add(steady ? .stable(.pal) : .absent,vertical:steady,vcr:vcr) }
            for _ in 0..<25 { pic.add(minY:35,maxY:blue ? 35 : 200,chroma:84) }
            check.peakDB = peak
            check.across = 3
            check.meanChange = flatContent ? 0 : 7
            return MonitorSnapshot(elapsed:index,interval:1,picture:pic,incomplete:0,longestGapMS:40.3,
                samples:samples,audio:samples == 0 ? .missing : audio < -55 ? .quiet : .left,
                leftRMS:audio,rightRMS:-78,rails:0,videoErrors:usb,audioErrors:0,
                shortRuns:0,longRuns:0,check:check)
        }
        func play() -> MonitorSnapshot { row(blue:false,steady:true,audio:-21,peak:-9) }
        for _ in 1...60 { precondition(detector.add(row()).phase != .possibleEnd) }
        precondition(detector.add(row()).phase == .noPicture)
        for _ in 1...3 {
            let r = play()
            precondition(detector.add(r).headline == nil)
            precondition(gate.add(r,armed:false,endSeconds:15) == .none)
        }
        for i in 1...60 {
            let r = row(audio:[-53.2,-53.9,-52.7,-53.4][i%4])
            let info = detector.add(r)
            precondition(info.durationMS == i*1000)
            precondition(info.phase == (i < 15 ? .idle : i < 45 ? .likelyBlank : .possibleEnd))
            precondition(gate.add(r,armed:false,endSeconds:15) == .none)
        }
        precondition(detector.add(play()).phase == .watching)
        for i in 1...60 {
            precondition(detector.add(row(blue:false,steady:true,audio:-75,peak:-66,flatContent:true)).headline == nil)
            precondition(detector.add(row(steady:true)).headline == nil)
            precondition(detector.add(row(audio:-21,peak:-10)).headline == nil)
            precondition(detector.add(row(vcr:false)).headline == nil)
            precondition(detector.add(row(samples:0)).headline == nil)
            precondition(detector.add(row(usb:1)).headline == nil)
            precondition(detector.add(row(skip:true)).headline == nil)
            precondition(detector.add(row(audio:i%2 == 0 ? -53 : -50,peak:-25)).headline == nil)
        }
        _ = detector.add(play()); _ = detector.add(play())
        for i in 1...60 { precondition(detector.add(row(audio:i%2 == 0 ? -54 : -48.2)).headline == nil) }
        for _ in 1...2 { _ = detector.add(row(blue:false,steady:true,vcr:false,audio:-76)) }
        for _ in 1...60 { precondition(detector.add(row()).phase != .possibleEnd) }
        print("PASS blank at 15 s, possible end at 45 s after playback. Clears on return. No auto finish at run 56 levels, no end on idle startup, locked blue, still, soundtrack, missing audio, cable loss or USB errors.")
    }

    static func gateChecks() {
        var elapsed = 0
        func row(vcr: Bool = true, sound: Bool = true, moving: Bool = true, flat: Bool = false,
                 unavailable: Bool = false, irregular: Bool = false) -> MonitorSnapshot {
            elapsed += irregular ? 2 : 1
            var pic = PictureEvidence(), check = IntervalCheck()
            for _ in 0..<4 { check.add(flat ? .absent : .stable(.pal),vertical:!flat,vcr:vcr,color:!vcr) }
            for _ in 0..<25 { pic.add(minY:35,maxY:flat ? 35 : 185,chroma:84) }
            check.meanChange = moving ? 8 : 1.5
            check.across = flat ? 0 : 7
            return MonitorSnapshot(elapsed:elapsed,interval:1,picture:pic,incomplete:0,longestGapMS:40.1,
                samples:unavailable ? 0 : 48000,audio:unavailable ? .missing : (sound ? .left : .quiet),
                leftRMS:sound ? -39 : -76,rightRMS:-75,rails:0,videoErrors:0,audioErrors:0,
                shortRuns:0,longRuns:0,check:check)
        }
        var oneDip = row()
        oneDip.check.locked = 3
        let variable = DeliveryHistory([row(),oneDip,row()])
        precondition(variable.summary.locked == 2 && variable.lockedPolls == 11 && variable.polls == 12)
        precondition(variable.summary.complete == 75 && variable.summary.audio == 3 && variable.summary.audioWithLock == 2)
        precondition(variable.message.contains("sync varied"))
        let idle = DeliveryHistory([row(sound:false,flat:true)])
        precondition(idle.idleFrames == 25 && idle.message.contains("idle pattern"))
        let quiet = DeliveryHistory([row(sound:false)])
        precondition(quiet.silentInput == 0 && quiet.message.contains("quiet levels"))
        let missing = DeliveryHistory([row(sound:false,unavailable:true)])
        precondition(missing.silentInput == 1 && missing.message.contains("no audio packets"))
        let full = DeliveryHistory([row(flat:true)] + (0..<60).map { _ in row() })
        precondition(full.rows.count == 60 && full.summary.complete == 1500 && full.soundFrames == 2_880_000)
        precondition(full.idleFrames == 0 && full.message.contains("sync held"))
        precondition(DeliveryHistory([]).message.contains("Waiting"))
        print("PASS rolling signal history distinguishes sync dips, delivered frames, idle video, quiet audio and missing PCM.")
        var gate = PlaybackGate()
        func evaluate(_ r: MonitorSnapshot,_ armed: Bool = true) -> PlaybackGate.Decision {
            gate.add(r,armed:armed,endSeconds:15)
        }
        for _ in 0..<5 {
            precondition(evaluate(row(vcr:false,sound:false,moving:false,flat:true)) == .none)
            precondition(evaluate(row(vcr:false)) == .none)
            precondition(evaluate(row(sound:false)) == .none)
            precondition(evaluate(row(moving:false)) == .none)
        }
        precondition(evaluate(row()) == .none && evaluate(row(irregular:true)) == .none)
        precondition(evaluate(row()) == .start)
        for _ in 0..<45 {
            precondition(evaluate(row(sound:false,moving:false),false) == .none)
            precondition(evaluate(row(vcr:false,sound:false,moving:false,unavailable:true),false) == .none)
        }
        func endLike() -> PlaybackGate.Decision { evaluate(row(vcr:false,sound:false,moving:false),false) }
        for _ in 1...19 { precondition(endLike() == .none) }
        precondition(endLike() == .countdown(15))
        precondition(evaluate(row(),false) == .none)
        for _ in 1...19 { precondition(endLike() == .none) }
        precondition(endLike() == .countdown(15))
        gate.keepRecording()
        for _ in 1...60 { precondition(endLike() == .none) }
        for _ in 1...3 { precondition(evaluate(row(),false) == .none) }
        for _ in 1...19 { precondition(endLike() == .none) }
        for i in stride(from:15,to:0,by:-1) { precondition(endLike() == .countdown(i)) }
        precondition(endLike() == .finish)
        print("PASS optional playback gate rejects menu, pause, idle, isolated noise, stale intervals and missing audio. Countdown is reversible.")
    }

    static func rasterChecks() {
        var raster = RasterCheck()
        var pixels = [UInt8](repeating: 128, count: 720*576*2)
        func add() {
            pixels.withUnsafeBufferPointer { raster.add($0.baseAddress!, width: 720, height: 576) }
        }
        add()
        var limits = ImageLevels()
        pixels.withUnsafeBufferPointer { limits.add($0.baseAddress!, width: 720, height: 576) }
        precondition(limits.range == "128–128" && limits.limits == "0.00 / 0.00%")
        for value in [UInt8(1), UInt8(254)] {
            let flat = [UInt8](repeating: value, count: pixels.count)
            flat.withUnsafeBufferPointer { limits.add($0.baseAddress!, width: 720, height: 576) }
        }
        precondition(limits.range == "1–254" && limits.limits == "33.33 / 33.33%")
        precondition(raster.frames == 1 && raster.slanted == 0 && raster.delta == 0)
        for slope in [0, 1, -1] {
            for y in 0..<576 {
                for x in 0..<720 {
                    let i = (y*720+x)*2
                    pixels[i] = y/8 % 2 == 0 ? 110 : 146
                    pixels[i+1] = UInt8(((x + 576 + slope*y)/9) % 2 == 0 ? 64 : 192)
                }
            }
            add()
        }
        precondition(raster.frames == 4 && raster.slanted == 2 && raster.delta == 27)
        var check = IntervalCheck()
        for value in [true, false, nil] as [Bool?] {
            check.add(.stable(.pal), vertical: true, color: value)
        }
        precondition(check.colorPositive == 1 && check.colorReads == 2 && check.locked == 3)
        print("PASS blank, straight and slanted test pictures, alternating row colour and independent lock flags.")
    }

    static func recentInput() {
        func bin(_ elapsed: Int, _ level: Double, idle: Bool = true, errors: UInt64 = 0) -> MonitorSnapshot {
            var picture = PictureEvidence()
            var check = IntervalCheck()
            for _ in 0..<25 { picture.add(minY: 35, maxY: idle ? 35 : 200, chroma: 84) }
            for _ in 0..<4 { check.add(idle ? .absent : .stable(.pal), vertical: !idle, vcr: !idle) }
            return MonitorSnapshot(elapsed: elapsed, interval: 1, picture: picture, incomplete: 0,
                longestGapMS: 40, samples: 48000, audio: .left, leftRMS: level, rightRMS: -79,
                rails: 0, videoErrors: 0, audioErrors: errors, shortRuns: 0, longRuns: 0, check: check)
        }
        let rows = [bin(1, -53.4), bin(2, -53.7), bin(3, -53.5)]
        precondition(!RecentInput(rows: rows).faintSteadyLeft)
        let consistent = RecentInput(rows: rows + [bin(4, -53.8)])
        precondition(consistent.faintSteadyLeft && consistent.vcrReading == "0 of 4")
        for last in [bin(4, -30), bin(4, -50), bin(5, -53.5), bin(4, -53.5, idle: false),
                     bin(4, -53.5, errors: 1), bin(4, -.infinity)] {
            precondition(!RecentInput(rows: rows + [last]).faintSteadyLeft)
        }
        precondition(RecentInput(rows: [bin(1, -31, idle: false)]).vcrReading == "4 of 4")
        precondition(RecentInput(rows: []).vcrReading == "—")
        var bright = bin(1,-23,idle:false), darker = bin(2,-28,idle:false)
        bright.check.levels.count = 100
        bright.check.levels.y[254] = 4
        bright.check.peakDB = -1.3
        bright.check.whiteFullScale = 3
        darker.check.levels.count = 300
        darker.check.levels.y[1] = 2
        darker.check.peakDB = -10
        var off = bin(3,-75)
        off.check.levels.count = 600
        off.check.peakDB = -0.5
        off.check.whiteFullScale = 17
        let tape = RecentInput(rows:[bright,darker,off]).tapeLevels
        precondition(tape.limits == "0.50 / 1.00%" && tape.intervals == 2 && tape.hot == 1 && tape.peak == -1.3)
        precondition(tape.hits == 1 && tape.fullScale == 3 && tape.peakText.contains("1 s max"))
        precondition(IntervalCheck.peakText(-0.002) == ">−0.1 dB")
        precondition(IntervalCheck.peakText(0) == "0.0 dB")
        precondition(RecentInput(rows:[bright]+Array(repeating:darker,count:60)).tapeLevels.hits == 0)
        print("PASS one-minute picture limits use sample counts from tape intervals only. Peak excludes idle output.")
        var check = IntervalCheck()
        check.add(.unavailable, vertical: false)
        precondition(check.missing == 1 && check.vcrReads == 0)
        print("PASS faint left input on idle video, variable levels, discontinuities and VCR flag counts.")
    }

    static func timingAndLevels() {
        precondition(!streamStalled(now:6,started:1.1,video:nil,audio:nil))
        precondition(!streamStalled(now:20,started:1,video:4,audio:19.95))
        precondition(!streamStalled(now:20,started:1,video:19.7,audio:nil))
        precondition(streamStalled(now:25,started:1,video:20,audio:19.95))
        print("PASS a five-second stall needs both callback paths to be absent. One working track prevents restart.")
        var timing = FrameTiming()
        timing.complete(at: 0)
        precondition(timing.maxGapMS == nil)
        timing.complete(at: 40_000_000)
        precondition(timing.maxGapMS == 40)
        timing.nextInterval()
        precondition(timing.maxGapMS == nil)
        timing.complete(at: 160_000_000)
        timing.complete(at: 200_000_000)
        precondition(timing.maxGapMS == 120)
        let levels: [(Double, Double)] = [(-.infinity, 0), (.nan, 0), (-90, 0), (-40, 0.5), (0, 1), (2, 1)]
        for (db, fraction) in levels { precondition(MonitorSnapshot.levelFraction(db) == fraction) }
        print("PASS cross-interval complete frame timestamps and bounded audio level display.")
    }

    static func deliveryChecks() {
        var good = PictureEvidence()
        for _ in 0..<24 { good.add(minY: 20, maxY: 225, chroma: 30) }
        good.finish(interval: 1.01, standard: .pal)
        precondition(good.title(for: .stable(.pal)) == "Stable PAL sync")
        var sparse = PictureEvidence()
        for _ in 0..<15 { sparse.add(minY: 35, maxY: 120, chroma: 84) }
        sparse.finish(interval: 1, standard: .pal)
        precondition(sparse.title(for: .stable(.pal)).contains("too few"))
        precondition(sparse.title(for: .absent).contains("Unstable"))
        precondition(!PictureEvidence().showsIdlePattern(for: .absent))
        var tracker = SignalTracker(configured: .pal)
        var r = SignalReading(present: true, locked: true, code: 4, vertical: true)
        for t in [0.0, 0.25, 0.5] { _ = tracker.update(r, at: t) }
        r.vertical = false
        precondition(tracker.update(r, at: 0.75) == .unlocked)
        r.vertical = true
        precondition(tracker.update(r, at: 1) == .acquiring(.pal))
        precondition(tracker.update(r, at: 1.25) == .acquiring(.pal))
        precondition(tracker.update(r, at: 1.5) == .stable(.pal))
        print("PASS PAL cadence, sparse delivery, vertical lock loss and reacquisition.")
    }

    static func replayCadence() throws {
        let runs = [("16-hitachi-next", 36...47, 209, 2, 30),
                    ("17-hitachi-later", 104...120, 230, 0, 11)]
        let pattern = #/(\d+)\.0s (.+?) · activity on both channels .*frames=(\d+) incomplete=(\d+) .*idlePattern=(\d+)/#
        var misleadingSync = 0
        for (name, range, frames, bad, flat) in runs {
            let log = try String(contentsOfFile: "Validation/2026-12-24-\(name).txt", encoding: .utf8)
            var totals = (0, 0, 0, 0)
            for m in log.matches(of: pattern) where range.contains(Int(m.1)!) {
                let n = Int(m.3)!, incomplete = Int(m.4)!, idle = Int(m.5)!
                totals = (totals.0 + n, totals.1 + incomplete, totals.2 + idle, totals.3 + 1)
                // Replay counts only. The per-frame sample values are synthetic.
                var evidence = PictureEvidence()
                for i in 0..<(n - incomplete) {
                    evidence.add(minY: 35, maxY: i < idle ? 35 : 120, chroma: 84)
                }
                evidence.finish(interval: 1, standard: .pal)
                if m.2.hasPrefix("Stable PAL") {
                    precondition(evidence.title(for: .stable(.pal)).contains("too few"))
                    misleadingSync += 1
                }
                if m.2.hasPrefix("Detected NTSC") {
                    precondition(evidence.title(for: .mismatch(.ntsc)).contains("uncertain"))
                }
            }
            precondition(totals == (frames, bad, flat, range.count))
        }
        precondition(misleadingSync > 0)
        print("PASS 29 Hitachi playback intervals including PAL lock with low frame delivery.")
    }

    static func replaySocketChange() throws {
        let log = try String(contentsOfFile: "Validation/2026-12-24-24-hitachi-comparison.txt", encoding: .utf8)
        let pattern = #/(\d+)\.0s (.+?) · .*?frames=(\d+) incomplete=(\d+) .*?idlePattern=(\d+)/#
        var movie = 0, idle = 0, complete = 0, blue = 0
        for m in log.matches(of: pattern) {
            let second = Int(m.1)!
            guard (2...30).contains(second) || (98...300).contains(second) else { continue }
            let n = Int(m.3)! - Int(m.4)!, flat = Int(m.5)!
            var picture = PictureEvidence()
            // Recreate the counts. No actual movie pixels were retained.
            for i in 0..<n {
                picture.add(minY: 35, maxY: i < flat ? 35 : 120, chroma: 84)
            }
            picture.finish(interval: 1, standard: .pal)
            if second < 31 {
                movie += 1
                complete += n
                precondition(!picture.showsIdlePattern(for: .absent))
                precondition(picture.title(for: .absent).contains("Unstable"))
                precondition(picture.title(for: .stable(.pal)).contains("too few"))
            } else {
                idle += 1
                blue += n
                precondition(m.2.hasPrefix("No video signal"))
                precondition(picture.showsIdlePattern(for: .absent))
                precondition(!picture.showsIdlePattern(for: .stable(.pal)))
                precondition(!picture.showsIdlePattern(for: .unavailable))
            }
        }
        precondition((movie, complete, idle, blue) == (29, 458, 203, 5078))
        print("PASS SCART comparison replay. 29 irregular intervals and 203 idle intervals. Empty and locked inputs stay distinct.")
    }

    static func replayVerticalLock() throws {
        let log = try String(contentsOfFile: "Validation/2026-12-24-34-timed-check.txt", encoding: .utf8)
        let pattern = #/present=(\d) lock=(\d) code=(\d+) vlock=(\d)/#
        var lostVertical = 0, locked = 0
        for m in log.matches(of: pattern) {
            let reading = SignalReading(present: m.1 == "1", locked: m.2 == "1",
                                        code: Int(m.3)!, vertical: m.4 == "1")
            guard reading.present && reading.locked && reading.code == 4 else { continue }
            // Replay observed combinations for three synthetic polls. The
            // original log does not include every poll or exact button times.
            var tracker = SignalTracker(configured: .pal)
            for time in [0.0, 0.25, 0.5] {
                let state = tracker.update(reading, at: time)
                if reading.vertical == false { precondition(state == .unlocked) }
                if reading.vertical == true && time == 0.5 { precondition(state == .stable(.pal)) }
            }
            if reading.vertical == false { lostVertical += 1 } else { locked += 1 }
        }
        precondition(lostVertical > 0 && locked > 0)
        print("PASS observed vertical lock combinations with simulated polls.")
    }

    static func bin(_ t: Int, _ change: Double, _ across: Double, _ active: Bool,
                    _ locked: Bool, _ long: UInt64 = 0) -> MonitorSnapshot {
        var picture = PictureEvidence()
        for _ in 0..<25 { picture.add(minY: 1, maxY: 240, chroma: 84) }
        picture.finish(interval: 1, standard: .pal)
        var check = IntervalCheck()
        for _ in 0..<4 { check.add(locked ? .stable(.pal) : .absent, vertical: locked) }
        check.meanChange = change
        check.across = across
        return MonitorSnapshot(elapsed: t, interval: 1, picture: picture, incomplete: 0,
            longestGapMS: 40, samples: 48000, audio: active ? .both : .quiet,
            leftRMS: -24, rightRMS: -24, rails: 0, videoErrors: 0, audioErrors: 0,
            shortRuns: 0, longRuns: long, check: check)
    }

    static func timedCheck() {
        var s = PlaybackSummary()
        for t in 1...PlaybackSummary.duration {
            s.add(bin(t, 6, 8, true, true, t == 5 ? 2 : 0), menu: false)
        }
        precondition(s.windows == 12 && s.complete == 300 && s.steady == 11 && s.audio == 12 && s.audioWithLock == 12)
        var mixed = PlaybackSummary()
        mixed.add(bin(4, 6, 8, false, true), menu: false)
        mixed.add(bin(5, 6, 8, true, false), menu: false)
        var partial = bin(6, 6, 8, true, true)
        partial.check.add(.unavailable, vertical: false)
        mixed.add(partial, menu: false)
        precondition(mixed.locked == 1 && mixed.audio == 2 && mixed.audioWithLock == 0 && mixed.failedReads == 1)
        print("PASS timed windows, field exclusions and audio overlap.")
    }

    static func replayTimedCheck() throws {
        let pattern = #/(\d+)\.0s (.+?) · (.+?) \| frames=.*?meanΔY=(\S+).*?spatialY=([0-9.]+)\//#
        // The text logs give interval-end status. Simulate the polling cadence
        // for these static references only. The movie had mid-interval changes.
        for (slug, duration, stableReference, active) in [("31-decoder-wait", 90, false, 0),
                                                 ("33-decoder-long-menu", 150, true, 4),
                                                 ("36-stopped-check", 6, false, 6),
                                                 ("39-panasonic-movie", 128, true, 0)] {
            let log = try String(contentsOfFile: "Validation/2026-12-24-\(slug).txt", encoding: .utf8)
            var result = PlaybackSummary()
            for m in log.matches(of: pattern) {
                let locked = m.2.contains("Stable PAL sync") && m.2.contains("vlock=1")
                precondition(locked == stableReference)
                let sample = bin(Int(m.1)!, Double(m.4)!, Double(m.5)!, m.3.contains("activity"), locked)
                result.add(sample, menu: true)
            }
            precondition(result.windows == duration && result.steady == 0)
            precondition(result.audio == active && result.audioWithLock == (stableReference ? active : 0))
            if slug == "36-stopped-check" { precondition(result.changing == 6 && result.locked == 0) }
            if slug == "39-panasonic-movie" { precondition(result.changing == 0) }
        }
        print("PASS noise, menu, stopped input and Panasonic counter with simulated polling.")
    }

    // These runs include actual per-interval poll counts. Reconstruct the
    // measured totals for each nominal second without recreating any media.
    static func replayPanasonic() throws {
        let cases = [
            ("41-panasonic-rewind", 300, 7500, 0, 0, AudioState.quiet),
            ("42-panasonic-live-camera", 75, 1874, 48, 48, .quiet),
            ("43-panasonic-live-reopen", 45, 1124, 38, 37, .quiet),
            ("46-fuji-e180-play", 10, 248, 10, 9, .left),
            ("47-fuji-e180-stopped", 5, 123, 0, 0, .quiet)
        ]
        let video = #/frames=(\d+) incomplete=(\d+).*?idlePattern=(\d+) meanΔY=([0-9.]+)/#
        let audio = #/PCM=(\d+) L=([-.0-9]+)\/\S+ R=([-.0-9]+)\/\S+ rails=(\d+)/#
        let fields = #/short=(\d+) long=(\d+).*?spatialY=([0-9.]+)\/\S+ maxCompleteGapMS=([0-9.]+)/#
        let polls = #/stablePALPolls=(\d+)\/(\d+) failedReads=(\d+)/#
        for (slug, duration, complete, changing, steady, expectedAudio) in cases {
            let log = try String(contentsOfFile: "Validation/2026-12-24-\(slug).txt", encoding: .utf8)
            var result = PlaybackSummary()
            for line in log.split(separator: "\n") where line.contains(" | frames=") {
                guard let v = line.firstMatch(of: video), let a = line.firstMatch(of: audio),
                      let f = line.firstMatch(of: fields), let p = line.firstMatch(of: polls)
                else { preconditionFailure("Incomplete observation in \(slug)") }
                precondition(line.contains("packet errors V/A=0/0") && v.3 == "0")
                let bad = Int(v.2)!
                var picture = PictureEvidence()
                // Only complete non-idle counts feed the summary.
                for _ in 0..<(Int(v.1)! - bad) { picture.add(minY: 0, maxY: 1, chroma: 0) }
                let samples = Int(a.1)!, left = Double(a.2)!, right = Double(a.3)!
                let state = AudioState.assess(claimed: true, started: true, frames: samples,
                                              leftRMS: left, rightRMS: right)
                precondition(state == expectedAudio)
                let check = IntervalCheck(polls: Int(p.2)!, locked: Int(p.1)!, missing: Int(p.3)!,
                                          meanChange: Double(v.4), across: Double(f.3))
                let snapshot = MonitorSnapshot(elapsed: result.windows + 1, interval: 1, picture: picture,
                    incomplete: bad, longestGapMS: Double(f.4), samples: samples, audio: state,
                    leftRMS: left, rightRMS: right, rails: Int(a.4)!, videoErrors: 0, audioErrors: 0,
                    shortRuns: UInt64(f.1)!, longRuns: UInt64(f.2)!, check: check)
                result.add(snapshot, menu: true)
            }
            precondition(result.windows == duration && result.locked == duration - 1)
            precondition(result.complete == complete && result.incomplete == 1 && result.failedReads == 0)
            precondition(result.changing == changing && result.steady == steady)
            precondition(result.audio == (expectedAudio == .quiet ? 0 : duration))
            precondition(result.audioWithLock == (expectedAudio == .quiet ? 0 : result.locked))
        }
        print("PASS Panasonic counter and live camera. Fuji playback has 9 steady intervals with left activity, then quiet after Stop.")
    }

    static func replayPlayback() throws {
        let log = try String(contentsOfFile: "Validation/2026-12-24-14-hitachi-play.txt", encoding: .utf8)
        // The original file has per-interval extrema only. One nonuniform interval
        // is evidence of varying samples, not necessarily a recognizable picture.
        let pattern = #/No video signal .*activity on both channels .*frames=(\d+) incomplete=(\d+) Y=(\d+)…(\d+) UVΔ=(\d+)/#
        let windows = log.matches(of: pattern)
        // The last three bursts occurred *after* Stop, on a flat picture.
        precondition(windows.count == 9)
        var varied = 0
        for sample in windows {
            var evidence = PictureEvidence()
            evidence.add(minY: Int(sample.3)!, maxY: Int(sample.4)!, chroma: Int(sample.5)!)
            if evidence.title(for: .absent).hasPrefix("Unstable sync") {
                varied += 1
            } else {
                precondition(evidence.flat == 1 && sample.3 == "35" && sample.4 == "35")
            }
            precondition(evidence.title(for: .unavailable) == SignalState.unavailable.description)
            precondition(evidence.title(for: .stable(.pal)) == SignalState.stable(.pal).description)
        }
        precondition(varied == 6)
        print("PASS 6 varying Hitachi intervals despite absent video flags and 3 audio bursts over flat output.")
    }

    // Recorded measurements only, no pixels or sound. These original samples
    // were one second apart and cannot demonstrate acquisition at 4 Hz.
    static func replay() throws {
        let files = ["04-monitor", "05-stopped", "06-play-attempt", "07-pal-recheck"]
        var readings = 0
        var spuriousLock = 0
        var transient = 0
        let pattern = #/([0-9.]+)s .*present=(\d) lock=(\d) code=(\d+).*frames=(\d+).*PCM=(\d+) L=([-.0-9]+)\/([-.0-9]+) R=([-.0-9]+)\/([-.0-9]+)/#
        for file in files {
            let log = try String(contentsOfFile: "Validation/2026-12-24-\(file).txt", encoding: .utf8)
            var tracker = SignalTracker(configured: log.contains("720x480") ? .ntsc : .pal)
            for match in log.matches(of: pattern) {
                let r = SignalReading(present: match.2 == "1", locked: match.3 == "1", code: Int(match.4)!)
                precondition(tracker.update(r, at: Double(match.1)!) == .absent)
                precondition(Int(match.5)! > 0)
                let activity = AudioState.assess(claimed: true, started: true, frames: Int(match.6)!,
                                                 leftRMS: Double(match.7)!, rightRMS: Double(match.9)!)
                precondition(activity == .quiet)
                if r.locked { spuriousLock += 1 }
                if Double(match.8)! > -40 && Double(match.10)! > -40 { transient += 1 }
                readings += 1
            }
        }
        precondition(readings == 19 && spuriousLock == 5 && transient == 1)
        print("PASS replay of \(readings) no-signal observations, including \(spuriousLock) with horizontal lock and \(transient) with an audio transient.")
    }

    static func transitions() {
        let pal = SignalReading(present: true, locked: true, code: 4)
        let ntsc = SignalReading(present: true, locked: true, code: 1)
        let absent = SignalReading(present: false, locked: true, code: 4)
        let unstable = SignalReading(present: true, locked: false, code: 4)
        let unknown = SignalReading(present: true, locked: true, code: 12)
        var tracker = SignalTracker(configured: .pal)
        let steps: [(Double, SignalReading?, SignalState)] = [
            (0, absent, .absent), (0.25, pal, .acquiring(.pal)), (0.5, pal, .acquiring(.pal)),
            (0.75, pal, .stable(.pal)), (1, absent, .absent), (1.25, pal, .acquiring(.pal)),
            (1.5, unstable, .unlocked), (1.75, unknown, .unknown(12)), (2, pal, .acquiring(.pal)),
            (2.25, pal, .acquiring(.pal)), (2.5, pal, .stable(.pal)), (2.75, nil, .unavailable),
            (3, pal, .acquiring(.pal)), (3.25, pal, .acquiring(.pal)), (4.25, pal, .acquiring(.pal)),
            (4.5, ntsc, .acquiring(.ntsc)), (4.75, ntsc, .acquiring(.ntsc)), (5, ntsc, .mismatch(.ntsc)),
            (5.25, pal, .acquiring(.pal)), (5.5, pal, .acquiring(.pal)), (5.75, pal, .stable(.pal))
        ]
        for (time, input, expected) in steps {
            let actual = tracker.update(input, at: time)
            precondition(actual == expected, "at \(time) expected \(expected), got \(actual)")
        }
        print("PASS \(steps.count) simulated decoder checks including loss, recovery, failed read, stall and mode change.")
    }

    static func channels() {
        let quiet = -78.0
        let active = -23.0
        let cases: [(Bool, Bool, Int, Double, Double, AudioState)] = [
            (false, false, 0, quiet, quiet, .unclaimed), (true, false, 0, quiet, quiet, .notStarted),
            (true, true, 0, quiet, quiet, .missing), (true, true, 48000, -.infinity, -.infinity, .silence),
            (true, true, 48000, quiet, quiet, .quiet), (true, true, 48000, active, quiet, .left),
            (true, true, 48000, quiet, active, .right), (true, true, 48000, active, active, .both)
        ]
        for (claimed, started, frames, left, right, expected) in cases {
            let value = AudioState.assess(claimed: claimed, started: started, frames: frames, leftRMS: left, rightRMS: right)
            precondition(value == expected)
        }
        print("PASS \(cases.count) simulated audio states from missing interface to both channels active.")
    }
}
