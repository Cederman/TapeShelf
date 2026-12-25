// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation

// Compare the advancement of the player's sample timeline to monotonic Mac
// time. A stable 1x rules out a large local speed error. It cannot tell what
// speed the tape was recorded at, or identify the pitches of individual voices.
struct ListeningClock {
    private struct Observation {
        let host: Double
        let sample: Double
    }
    private var recent = [Observation]()
    mutating func add(host:Double,sample:Double) -> Double? {
        guard host.isFinite, sample.isFinite else { recent = []; return nil }
        if let prior = recent.last, host <= prior.host || sample < prior.sample || host-prior.host > 2.5 {
            recent = []
        }
        recent.append(Observation(host:host,sample:sample))
        while let first = recent.first, host-first.host > 12 || recent.count > 16 { recent.removeFirst() }
        guard let first = recent.first, host-first.host >= 2.5 else { return nil }
        return (sample-first.sample)/(host-first.host)
    }
}

protocol MonitorOutput: AnyObject, Sendable {
    func prepare() throws
    func submit(_ pcm: UnsafePointer<Int16>, _ count: Int)
    func finish()
    @MainActor func renderRate() -> Double?
}

// The driver's real-time callback sees just the currently attached output.
// Starting a system route and draining the previous engine may both block.
// Neither operation holds the input lock or runs on the window thread.
final class MonitorAudio: @unchecked Sendable {
    private let lifecycle = DispatchQueue(label:"TapeShelf.audio.lifecycle",qos:.userInitiated)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var active: (any MonitorOutput)?
    private let make: @Sendable () -> any MonitorOutput

    init(make: @escaping @Sendable () -> any MonitorOutput = { LiveAudio() }) { self.make = make }

    func submit(_ pcm: UnsafePointer<Int16>, _ count: Int) {
        lock.withLock { active?.submit(pcm,count) }
    }

    @MainActor func renderRate() -> Double? {
        let current = lock.withLock { active }
        return current?.renderRate()
    }

    @MainActor func change(to enabled: Bool, ready: @escaping @MainActor @Sendable (Bool) -> Void) {
        let (ticket,old) = lock.withLock {
            generation &+= 1
            let old = active
            active = nil
            return (generation,old)
        }
        guard old != nil || enabled else { return }
        lifecycle.async { [self] in
            old?.finish()
            guard enabled, lock.withLock({ generation == ticket }) else { return }
            let output = make()
            let succeeded: Bool
            do { try output.prepare(); succeeded = true }
            catch { succeeded = false }
            let attach = lock.withLock {
                guard generation == ticket, succeeded else { return false }
                active = output
                return true
            }
            if !attach { output.finish() }
            DispatchQueue.main.async { [self] in
                guard lock.withLock({ generation == ticket }) else { return }
                ready(succeeded)
            }
        }
    }
}

// Local mono monitoring from the white RCA input. Never reads the Mac microphone.
final class LiveAudio: MonitorOutput, @unchecked Sendable {
    let engine = AVAudioEngine()
    let player = AVAudioPlayerNode()
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
    let work = DispatchQueue(label: "sample.sound", qos: .userInitiated)
    let slots = DispatchSemaphore(value: 64)
    var queued = 0, dropped = 0
    @MainActor private var clock = ListeningClock()
    @MainActor func renderRate() -> Double? {
        guard let node = player.lastRenderTime, node.isHostTimeValid,
              let now = player.playerTime(forNodeTime:node), now.isSampleTimeValid, now.sampleRate > 0 else {
            clock = ListeningClock()
            return nil
        }
        return clock.add(host:AVAudioTime.seconds(forHostTime:node.hostTime),sample:Double(now.sampleTime)/now.sampleRate)
    }
    func prepare() throws {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.prepare()
        try engine.start()
        print("Audio ready. White input to mono via \(engine.outputNode.outputFormat(forBus: 0))")
    }
    func submit(_ pcm: UnsafePointer<Int16>, _ count: Int) {
        guard slots.wait(timeout: .now()) == .success else { dropped += 1; return }
        let data = Data(bytes: pcm, count: count * 4)
        work.async { [self] in
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                slots.signal(); return
            }
            buf.frameLength = AVAudioFrameCount(count)
            let dst = buf.floatChannelData![0]
            data.withUnsafeBytes { bytes in
                let src = bytes.bindMemory(to: Int16.self)
                for n in 0..<count { dst[n] = Float(src[n * 2]) / 32768 }
            }
            player.scheduleBuffer(buf) { [self] in slots.signal() }
            queued += count
            if queued >= 2304 && !player.isPlaying { player.play() }
        }
    }
    func finish() {
        work.sync {
            print("Monitor PCM frames=\(queued) dropped blocks=\(dropped) playing=\(player.isPlaying) engine=\(engine.isRunning)")
            player.stop()
            engine.stop()
        }
    }
}
