// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Decimal units agree with the Mac's drive labels. All comparisons use raw
// bytes. Rounding is for the display only.
enum StorageText {
    static func size(_ bytes: Int64) -> String {
        let amount = max(0,bytes)
        let units = ["B","KB","MB","GB","TB","PB","EB"]
        var index = 0, number = Double(amount)
        while number >= 999.5 && index < units.count - 1 { index += 1; number /= 1000 }
        let digits = index == 0 || number >= 100 ? 0 : number >= 10 ? 1 : 2
        let formatted = number.formatted(.number.precision(.fractionLength(0...digits)))
        return formatted + " " + units[index]
    }

    static func perMinute(_ bytes: Int64) -> String { size(bytes) + "/min" }

    static func duration(_ seconds: Int) -> String {
        let seconds = max(0,seconds), minutes = seconds/60
        if seconds < 60 { return "\(seconds) s" }
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes/60) hr" + (minutes%60 == 0 ? "" : " \(minutes%60) min")
    }
}

// For planning, PAL UYVY + two channels of PCM = 20,928,000 B/s. Round
// up to 23.1 MB/s for indices and a margin. FFV1 sizes are content dependent.
// The recording volume must also hold the spool and the checked copy while
// parts close. A slow encoder increases this allowance as the backlog grows.
struct StorageBudget: Equatable, Sendable {
    static let minimumReserve: Int64 = 2_000_000_000
    static let baseWorkspace: Int64 = 1_000_000_000
    static let planningRate = RecordingFormat.elgatoPAL.planningRate
    static let reserveGB = [2,5,10,20,50,100]
    static let stopNote = "Stopped early to keep free space on the recording disk."
    let free: Int64
    let reserve: Int64
    let workspace: Int64
    let rate: Int64

    init(free: Int64, reserve: Int64 = minimumReserve, pendingRaw: Int64 = 0,
         media: RecordingFormat = .elgatoPAL) {
        rate = media.planningRate
        self.free = max(0,free)
        self.reserve = max(Self.minimumReserve,min(reserve,1_000_000_000_000))
        // Includes the bounded admission queue, two short packet windows,
        // one second until the next sample, metadata and encoder overhead.
        let pending = min(max(0,pendingRaw),Int64.max/4)
        workspace = max(Self.baseWorkspace,300_000_000 + pending + pending/2)
    }

    var threshold: Int64 { reserve + workspace }
    var available: Int64 { max(0,free-threshold) }
    var mayRecord: Bool { free > threshold }
    var seconds: Int { Int(available/rate) }
    static func mediaBytes(seconds: Int, rate: Int64 = planningRate) -> Int64 {
        Int64(min(max(0,seconds),86_400)) * rate
    }
    func requirement(seconds: Int) -> Int64 { threshold + Self.mediaBytes(seconds:seconds,rate:rate) }
    var refusal: String {
        "Recording needs more than " + StorageText.size(threshold) + " free. Choose another folder or free up space."
    }
}
