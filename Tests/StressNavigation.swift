// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Exercise actual navigation and capture in the same process, in a hidden
// window. No injected keyboard events, capture driver or personal data.
@MainActor final class StressNavigation {
    private let window: NSWindow
    private let state: StudioState
    private let host: NSView
    private let pages: [StudioPage] = [.archive,.guide,.live,.guide,.archive,.live]
    private var count = 0
    private var next: UInt64 = 0
    private(set) var latencies = [Double]()
    private(set) var times = [StudioPage:[Double]]()

    init(screen: Screen, root: URL) {
        _ = NSApplication.shared
        let box = NSRect(x:0,y:0,width:1110,height:760)
        let model = ShelfModel(screen:screen,store:CatalogStore(directory:root),movies:root)
        FixtureShelf.populate(model,root:root)
        state = StudioState(library:model)
        window = NSWindow(contentRect:box,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named:.darkAqua)
        host = NSHostingView(rootView:TapeStudio(state:state)
            .tapeAppearance(ReadingStyle(large:false,strong:false)).frame(width:box.width,height:box.height))
        host.frame = box
        window.contentView = host
        layout()
        state.prepareWhenIdle(.archive)
        state.prepareWhenIdle(.guide)
    }
    private func layout() {
        host.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    func tick(_ now: UInt64, recording: Bool = true) throws {
        guard now >= next else { return }
        next = now + 100_000_000
        try autoreleasepool {
            guard state.screen.activeWriter?.recording == recording, state.library.transferring,
                  state.screen.activity != nil, state.screen.stopRequest == nil else {
                throw ArchiveError("Lost recording during navigation.")
            }
            // Cycle all three archive layouts without changing user defaults.
            if count % 36 == 0 { state.library.index.style = ShelfStyle.allCases[count / 36 % 3] }
            let target = pages[count % pages.count]
            let start = DispatchTime.now().uptimeNanoseconds
            guard state.page != target, state.select(target) else { throw ArchiveError("Page did not change.") }
            layout()
            let ms = Double(DispatchTime.now().uptimeNanoseconds-start)/1_000_000
            guard state.page == target, state.screen.activeWriter?.recording == recording else {
                throw ArchiveError("Transition changed capture state.")
            }
            latencies.append(ms)
            times[target,default:[]].append(ms)
            count += 1
        }
    }

    func close() {
        window.close()
    }
}
