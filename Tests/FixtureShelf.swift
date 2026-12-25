// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// Exercise the monitor and its controls without opening the Mac's speakers.
final class SilentOutput: MonitorOutput {
    func prepare() throws {}
    func submit(_ pcm: UnsafePointer<Int16>, _ count: Int) {}
    func finish() {}
    @MainActor func renderRate() -> Double? { nil }
    static func screen(_ defaults: UserDefaults? = nil) -> Screen {
        Screen(monitorAudio:MonitorAudio { SilentOutput() },monitorDefaults:defaults)
    }
}

// Stable source catalog for the UI, navigation and simultaneous capture tests.
// No store boot or disk scan. The paths never point to a personal recording.
@MainActor enum FixtureShelf {
    static func populate(_ model: ShelfModel, root: URL) {
        for n in 0..<125 {
            var sample = ArchiveSession(profile:CaptureProfile())
            sample.created = Date(timeIntervalSince1970:1_611_000_000-Double(n)*7200)
            sample.title = ["Sommar i skärgården","Första skoldagen","長い夏休みの思い出","A long title with more than a dozen words for checking the selected label and keyboard focus","Зимние каникулы"][n%5] + " \(n+1)"
            if n == 0 {
                sample.moments = [ArchiveMark(atMS:48_800,name:"Glass på bryggan"),ArchiveMark(atMS:14_160,name:"Båten kommer")]
                sample.events = [ArchiveEvent(atMS:14_160,throughMS:15_040,track:"video",reason:"PAL sync interrupted"),
                                 ArchiveEvent(atMS:68_920,throughMS:75_280,track:"audio",reason:"Check this interval for silence or quiet speech")]
            }
            var take = TakeLink(sample,at:root.appendingPathComponent("Test \(n+1)"))
            take.duration = 92_000
            var label = TapeLabel(name:sample.title,ink:TapeInk.allCases[n%6],filmed:String(1982+n%21))
            if n%4 == 2 { label.format = .compact }
            else if n%7 == 4 { label.format = .video8 }
            model.index.tapes.append(TapeCard(id:sample.tapeID,label:label,takes:[take]))
            // A varied sample archive with a single moved folder per group.
            // The first tape also exercises the complete review workflow.
            let state: TakeState = n == 0 ? .review : n % 29 == 5 ? .missing : .ready
            model.entries[take.id] = ShelfEntry(state:state,session:state == .missing ? nil : sample)
        }
        model.index.selected = model.index.tapes[0].id
    }
}
