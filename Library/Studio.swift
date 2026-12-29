// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

@MainActor final class StudioWindow: NSWindow {
    weak var studio: StudioState?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // On Swedish keyboards the left bracket itself needs Option.
        // Match the character in the current layout, never a physical key.
        if event.modifierFlags.intersection([.command,.option,.control,.shift]) == [.command,.option],
           event.characters(byApplyingModifiers:.option) == "[",
           let studio, studio.canGoBack, !(firstResponder is NSTextView) {
            studio.goBack()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty,
           let key = event.specialKey, key == .leftArrow || key == .rightArrow,
           attachedSheet == nil, !(firstResponder is NSTextView),
           stepFrame(key == .rightArrow ? 1 : -1) { return }
        super.keyDown(with:event)
    }

    private func stepFrame(_ offset: Int) -> Bool {
        guard let studio else { return false }
        let model = studio.library
        switch studio.page {
        case .live:
            return model.screen.replay.stepFrame(offset)
        case .archive:
            guard model.inReview, let clip = model.take, model.player.link == clip.id,
                  !model.showingExport else { return false }
            return model.player.stepFrame(offset)
        case .guide:
            return false
        }
    }
}

enum StudioPage: String, CaseIterable {
    case live = "Viewfinder"
    case archive = "Archive"
    case guide = "Guide"
    var symbol: String {
        switch self {
        case .live: return "viewfinder"
        case .archive: return "books.vertical"
        case .guide: return "book"
        }
    }
    var number: String {
        switch self {
        case .live: return "1"
        case .archive: return "2"
        case .guide: return "3"
        }
    }
}

// One window, one screen and one player. Navigation never starts or stops
// a USB session. Visited pages keep their state, but inactive pages relinquish
// keyboard and accessibility focus.
@MainActor final class StudioState: ObservableObject {
    @Published private(set) var page = StudioPage.live
    @Published var fullScreen = false
    var instrument = InstrumentPage.video
    var expanded = false
    var chapter = TapeGuide.Page.play
    var camera = TapeGuide.Device.panasonic
    var priorTape: UUID?
    // Installed by the single active host. Keep a weak view reference so
    // leaving full screen and recreating the host cannot retain the old one.
    fileprivate weak var deck: StudioDeck.Holder?
    func prepareWhenIdle(_ destination: StudioPage) {
        guard page == .live, destination != .live, !fullScreen, !screen.hasCapture,
              !screen.archiveWindow, !library.fileBusy, !library.inReview,
              !screen.listening, !screen.airPreparing, !screen.airExternal,
              !screen.routing, !screen.switching, screen.scan == nil,
              screen.presentation.waiting else { return }
        deck?.prepare(destination)
    }
    let library: ShelfModel
    var screen: Screen { library.screen }

    init(library: ShelfModel) { self.library = library }

    // Only restore display and listening preferences. A recording, an
    // external route or an input change always requires a fresh action.
    private static let layoutKey = "TapeShelfStudioLayout"
    func saveLayout(to defaults: UserDefaults) {
        defaults.set(["instrument":instrument.rawValue,"expanded":expanded,"wide":screen.wide,
                      "chapter":chapter.rawValue,"camera":camera.rawValue,
                      "tvSound":screen.air.sound,"tvStereo":screen.air.stereo],forKey:Self.layoutKey)
    }

    func restoreLayout(from defaults: UserDefaults) {
        guard let values = defaults.dictionary(forKey:Self.layoutKey) else { return }
        instrument = InstrumentPage(rawValue:values["instrument"] as? String ?? "") ?? .video
        expanded = values["expanded"] as? Bool ?? false
        chapter = TapeGuide.Page(rawValue:values["chapter"] as? String ?? "") ?? .play
        camera = TapeGuide.Device(rawValue:values["camera"] as? String ?? "") ?? .panasonic
        screen.wide = values["wide"] as? Bool ?? false
        screen.air.sound = values["tvSound"] as? Bool ?? true
        screen.air.stereo = values["tvStereo"] as? Bool ?? false
    }

    @discardableResult func select(_ destination: StudioPage, resumeReview: Bool = true) -> Bool {
        guard destination != page else { return true }
        guard !screen.archiveWindow, screen.stopRequest == nil, library.trimReview == nil else { return false }
        if page == .live && screen.air.phase == .choose { screen.air.stop() }
        let leavingArchive = page == .archive
        if leavingArchive && library.inReview { deck?.releaseFocus() }
        page = destination
        if leavingArchive {
            library.leaveArchive()
        }
        if destination == .archive && resumeReview { library.resumeReview() }
        return true
    }

    var canGoBack: Bool {
        page == .archive && (library.showingExport || (library.inReview && !library.reviewDraft.changing)) &&
            NSApp.keyWindow?.sheetParent == nil && NSApp.keyWindow?.attachedSheet == nil
    }
    func goBack() {
        guard canGoBack else { return }
        if let page = library.exportPage, !page.minimized { library.returnToReview(page.job) }
        else { library.back() }
    }

    var cinema: Bool { fullScreen && page == .live }
    static let minimum = CGSize(width:706,height:580)
    static func horizontal(width: CGFloat, large: Bool) -> Bool {
        width < (large ? 968 : 934)
    }
}

private struct StudioKey: EnvironmentKey {
    static let defaultValue: StudioState? = nil
}

// Two key equivalents may arrive before the first SwiftUI layout. AppKit
// can still invoke an outgoing button at that point. Check the current page
// at invocation, including during that gap. Standalone panels have no owner.
struct StudioCommands: EnvironmentKey {
    static let defaultValue = StudioCommands()
    private let owner: StudioState?
    private let page: StudioPage?
    private init() { owner = nil; page = nil }
    init(_ owner: StudioState,page: StudioPage) {
        self.owner = owner
        self.page = page
    }
    @MainActor var active: Bool {
        owner?.page == page && (page != .archive || owner?.library.showingExport != true)
    }
    @MainActor func callAsFunction(_ action: @escaping () -> Void) -> () -> Void {
        { if active { action() } }
    }
}

extension EnvironmentValues {
    var studio: StudioState? {
        get { self[StudioKey.self] }
        set { self[StudioKey.self] = newValue }
    }
    var studioCommands: StudioCommands {
        get { self[StudioCommands.self] }
        set { self[StudioCommands.self] = newValue }
    }
}

// Keep one active host. Park the two static pages in the window so that
// switching back does not lay out the entire shelf a second time. Remove
// a hidden viewfinder or review to release its media surfaces and tasks.
private struct StudioPageRoot: View {
    let state: StudioState
    let page: StudioPage
    let style: ReadingStyle
    let reconnect: () -> Void
    var parked = false
    @ViewBuilder private var content: some View {
        switch page {
        case .live:
            MonitorView(screen:state.screen,expanded:state.expanded,reconnect:reconnect,page:state.instrument)
        case .archive:
            ArchiveView(model:state.library)
        case .guide:
            TapeGuide(page:state.chapter,device:state.camera)
        }
    }
    var body: some View {
        content.frame(maxWidth:.infinity,maxHeight:.infinity)
            .environment(\.studio,state)
            .environment(\.studioCommands,StudioCommands(state,page:page))
            .tapeAppearance(style)
            .disabled(parked)
            .accessibilityHidden(parked)
    }
}

private struct StudioDeck: NSViewRepresentable {
    let page: StudioPage
    let state: StudioState
    let style: ReadingStyle
    let reconnect: () -> Void

    final class Holder: NSView {
        var hosts = [StudioPage:NSHostingView<StudioPageRoot>]()
        var current: StudioPage?
        var savedChapter: TapeGuide.Page?
        // Release SwiftUI button focus before removing the review host.
        // Leave text editors and the navigation bar in control of their own focus.
        func releaseFocus() {
            guard let current, let host = hosts[current], let window,
                  window.firstResponder === host else { return }
            window.makeFirstResponder(nil)
        }
        func prepare(_ destination: StudioPage) {
            guard destination != .live, current == .live, hosts[destination] == nil,
                  let active = hosts[.live]?.rootView, !bounds.isEmpty else { return }
            let root = StudioPageRoot(state:active.state,page:destination,style:active.style,
                                      reconnect:active.reconnect,parked:true)
            let host = host(for:root)
            host.frame = bounds
            host.isHidden = true
            // Measure in the actual window with controls and accessibility
            // disabled. A detached layout is discarded on attachment.
            addSubview(host,positioned:.below,relativeTo:hosts[.live])
            host.layoutSubtreeIfNeeded()
            if destination == .guide { savedChapter = active.state.chapter }
        }
        func host(for root: StudioPageRoot) -> NSHostingView<StudioPageRoot> {
            let host = NSHostingView(rootView:root)
            host.sizingOptions = []
            host.autoresizingMask = [.width,.height]
            hosts[root.page] = host
            return host
        }
        override func layout() {
            super.layout()
            if let current,let view = hosts[current],view.frame != bounds { view.frame = bounds }
        }
        override var isFlipped: Bool { true }
    }
    func makeNSView(context: Context) -> Holder {
        let view = Holder()
        view.setAccessibilityElement(false)
        state.deck = view
        return view
    }
    func updateNSView(_ view: Holder, context: Context) {
        let root = StudioPageRoot(state:state,page:page,style:style,reconnect:reconnect)
        if let old = view.current, old != page {
            if old == .guide { view.savedChapter = state.chapter }
            if let outgoing = view.hosts[old] {
                outgoing.rootView.parked = true
                outgoing.isHidden = true
                if old == .live || (old == .archive && (state.library.inReview || state.library.busy)) {
                    outgoing.removeFromSuperview()
                }
            }
        }
        if page == .guide && view.current != page && view.savedChapter != state.chapter {
            // The live Setup Guide button always opens Connect.
            view.hosts.removeValue(forKey:.guide)?.removeFromSuperview()
        }
        let host: NSHostingView<StudioPageRoot>
        if let cached = view.hosts[page], cached.rootView.state === state {
            host = cached
            if cached.rootView.parked || cached.rootView.style != style { cached.rootView = root }
        } else {
            host = view.host(for:root)
        }
        if host.frame != view.bounds { host.frame = view.bounds }
        if host.superview !== view { view.addSubview(host) }
        if host.isHidden { host.isHidden = false }
        view.current = page
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Holder, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by:.zero)
    }
}

struct TapeStudio: View {
    @ObservedObject var state: StudioState
    var reconnect: () -> Void = {}
    @Environment(\.readingStyle) private var style
    var body: some View {
        GeometryReader { geo in
            let top = StudioState.horizontal(width:geo.size.width,large:style.large)
            let layout = top ? AnyLayout(VStackLayout(spacing:0)) : AnyLayout(HStackLayout(spacing:0))
            layout {
                if !state.cinema {
                    StudioNavigation(state:state,horizontal:top)
                        .frame(width:top ? nil : (style.large ? 221 : 204),height:top ? 58 : nil)
                }
                StudioDeck(page:state.page,state:state,style:style,reconnect:reconnect)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
        .background(Enamel.night)
        .background { InputAnnouncements(screen:state.screen) }
    }
}

private struct InputAnnouncements: View {
    @ObservedObject var screen: Screen
    var body: some View {
        if let camera = screen.camera { CameraAnnouncements(camera:camera) }
        else { CaptureAnnouncements(screen:screen) }
    }
}

private struct StudioNavigation: View {
    @ObservedObject var state: StudioState
    let horizontal: Bool
    @FocusState private var focused: StudioPage?
    @Environment(\.readingStyle) private var style
    @State private var hovered: StudioPage?

    private func tab(_ item: StudioPage) -> some View {
        let active = state.page == item
        let box = RoundedRectangle(cornerRadius:10,style:.continuous)
        return Button {
            if state.select(item), focused != nil { focused = item }
        } label: {
            HStack(spacing:horizontal ? 7 : 11) {
                Image(systemName:item.symbol)
                    .font(.system(size:horizontal ? 15 : 17,weight:.medium))
                    .frame(width:20).accessibilityHidden(true)
                Text(item.rawValue)
                    .font(.system(size:style.large ? 16 : 14,weight:.semibold))
                if !horizontal {
                    Spacer(minLength:0)
                    Text("⌘"+item.number).font(style.note.monospacedDigit())
                        .foregroundStyle(active ? Enamel.type : Enamel.muted)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(active ? Enamel.mint : hovered == item || style.strong ? Enamel.type : Enamel.muted)
            .padding(.horizontal,horizontal ? 10 : 13)
            .frame(height:horizontal ? 37 : 44)
            .background(box.fill(active ? Color(red:0.11,green:0.26,blue:0.26) :
                                    Color.white.opacity(hovered == item ? 0.07 : 0)))
            .overlay(box.strokeBorder(active && style.strong ? Enamel.type : .clear,lineWidth:1))
            .contentShape(Rectangle())
        }
        .buttonStyle(TapeTabKey(radius:10))
        .focusable(true).focused($focused,equals:item).tapeFocus(focused == item,radius:10)
        .onHover { inside in
            if inside { hovered = item } else if hovered == item { hovered = nil }
        }
        .onKeyPress(keys:horizontal ? [.leftArrow,.rightArrow] : [.upArrow,.downArrow]) { press in
            guard press.modifiers.isDisjoint(with:[.shift,.option,.command,.control]),
                  let focused,let i = StudioPage.allCases.firstIndex(of:focused) else { return .ignored }
            let step = press.key == .upArrow || press.key == .leftArrow ? -1 : 1
            let destination = StudioPage.allCases[max(0,min(i+step,StudioPage.allCases.count-1))]
            if state.select(destination) { self.focused = destination }
            return .handled
        }
        .accessibilityLabel(item.rawValue)
        .accessibilityAddTraits(active ? .isSelected : [])
        .help(item.rawValue+"  ⌘"+item.number)
    }

    private var tabs: some View {
        let layout = horizontal ? AnyLayout(HStackLayout(spacing:3)) : AnyLayout(VStackLayout(spacing:5))
        return layout {
            ForEach(StudioPage.allCases,id:\.self) { item in tab(item) }
        }
        .lineLimit(1)
        .transaction { $0.animation = nil }
        .onChange(of:state.page) { _,target in
            if focused != nil && focused != target { focused = target }
        }
        .accessibilityElement(children:.contain).accessibilityLabel("Main navigation")
    }

    private var brand: some View {
        HStack(spacing:10) {
            Inlay(height:horizontal ? 22 : 28)
            Text("Tape Shelf").font(.system(size:horizontal ? 17 : 21,weight:.bold,design:.rounded))
                .tracking(-0.4).fixedSize()
        }
        .foregroundStyle(Enamel.type).accessibilityElement(children:.combine)
    }
    var body: some View {
        Group {
            if horizontal {
                HStack(spacing:14) {
                    brand
                    tabs
                    Spacer(minLength:0)
                    if state.page != .live { InputGlance(screen:state.screen,state:state,compact:true) }
                }.padding(.horizontal,16)
            } else {
                VStack(alignment:.leading,spacing:0) {
                    brand.padding(.leading,8).padding(.top,20).padding(.bottom,29)
                    tabs
                    Spacer(minLength:14)
                    if state.page == .live {
                        ShelfGlance(model:state.library,state:state)
                    } else {
                        InputGlance(screen:state.screen,state:state,compact:false)
                    }
                }
                .padding(.horizontal,13).padding(.bottom,16)
            }
        }
        .frame(maxWidth:horizontal ? .infinity : nil,maxHeight:horizontal ? nil : .infinity)
        .background(LinearGradient(colors:[Enamel.night,Color(red:0.065,green:0.082,blue:0.098)],
                                   startPoint:.topLeading,endPoint:.bottomTrailing))
        .overlay(alignment:horizontal ? .bottom : .trailing) {
            Rectangle().fill(.white.opacity(0.13)).frame(width:horizontal ? nil : 1,height:horizontal ? 1 : nil)
        }
    }
}

private struct ShelfGlance: View {
    @ObservedObject var model: ShelfModel
    let state: StudioState
    @Environment(\.readingStyle) private var style
    var body: some View {
        let inventory = model.summary
        Button { state.select(.archive) } label: {
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text("Archive").font(style.title)
                    Spacer(minLength:0)
                    Image(systemName:"arrow.up.right").font(style.note.bold())
                }.foregroundStyle(Enamel.type)
                Text(inventory.tapes+(inventory.duration == 0 ? "" : "  ·  "+Paper.length(inventory.duration)))
                    .font(style.label.monospacedDigit()).foregroundStyle(Enamel.muted)
            }.padding(9).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Open Archive")
        .accessibilityValue(inventory.tapes+", "+Spoken.time(inventory.duration))
        .help("Open Archive  ⌘2")
    }
}

// One small live picture when browsing the archive or reading a chapter.
// Frame delivery is confined to LivePicture just like the main viewfinder.
private struct InputGlance: View {
    @ObservedObject var screen: Screen
    @ObservedObject var state: StudioState
    let compact: Bool
    @Environment(\.readingStyle) private var style

    private var status: String {
        if let n = screen.endRemaining { return "Finishing in \(n) s" }
        if screen.capture?.phase == .writing && screen.watch.alert { return screen.watchTitle }
        if let p = screen.capture, !p.done { return screen.captureHeading(p.phase) }
        if screen.automaticFinish { return "Stop the player" }
        if screen.visibleSummary != nil { return "Recording finished" }
        if screen.presentation.waiting { return screen.presentation.shortLabel }
        if screen.lastFrameAge != nil { return "Last live frame" }
        if screen.snapshot == nil { return "Connecting" }
        if let headline = screen.visibleHint?.headline { return headline }
        if screen.watchingReplay { return screen.airExternal ? "Replay on TV" : "Replay" }
        if screen.airExternal { return "Live AirPlay" }
        return screen.state == .stable(.pal) ? "PAL preview" : "Check signal"
    }
    private var subtitle: String {
        if let p = screen.capture, !p.done {
            if screen.storageHold != nil { return "Check the recording drive" }
            if p.phase == .paused { return "Pause the player separately" }
            if p.phase == .interrupted {
                if screen.readyToResume { return "Picture restored" }
                return screen.presentation.waitingForDevice ? "Stop the player" : "Recording paused"
            }
            if (p.remainingSeconds ?? 600) < 300 { return "Low disk space" }
            if p.phase == .writing && screen.presentation.waitingForVideo { return "No video signal" }
            if screen.watch.alert { return "Recording · " + ArchiveSession.time(p.receivedMS) }
            if screen.savingQuietView { return "Check playback" }
            if screen.lastFrameAge != nil { return "Last live frame" }
            return ArchiveSession.time(p.receivedMS)
        }
        if let result = screen.visibleSummary { return "Saved · " + ArchiveSession.time(result.duration) }
        if let model = screen.hardware { return compact ? model.compactName : model.name }
        return screen.connector.rawValue
    }

    @ViewBuilder private var image: some View {
        if !screen.presentation.waiting {
            ZStack {
                Color.black
                LivePicture(frames:screen.frames,wide:screen.wide,stale:screen.lastFrameAge != nil)
            }
            .aspectRatio(4/3,contentMode:.fit)
            .frame(width:compact ? 50 : nil)
            .clipShape(RoundedRectangle(cornerRadius:compact ? 4 : 7))
            .overlay(RoundedRectangle(cornerRadius:compact ? 4 : 7).strokeBorder(Enamel.muted.opacity(0.54)))
            .accessibilityHidden(true)
        }
    }

    private var labels: some View {
        VStack(alignment:.leading,spacing:3) {
            Text(status).font(style.label.bold()).foregroundStyle(screen.endRemaining != nil || screen.watch.alert ? Enamel.gold : screen.hasCapture ? screen.capture?.phase.tint ?? Enamel.type : Enamel.type)
            Text(subtitle).font(style.note.monospacedDigit()).foregroundStyle(Enamel.muted)
        }.lineLimit(compact ? 1 : 2)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            if let seconds = screen.endRemaining, state.page != .live {
                Button(compact ? "Keep Recording · \(seconds)s" : "Keep Recording") { screen.cancelCountdown() }
                    .buttonStyle(DeckButton(finish:.warm,compact:true))
                    .keyboardShortcut("k",modifiers:[.command,.shift])
            }
            if let camera = screen.camera {
                CameraGlance(camera:camera,state:state,compact:compact)
            } else if compact && state.page == .live {
                labels.accessibilityElement(children:.combine)
            } else if !compact || screen.endRemaining == nil {
                toLive
            }
        }
    }

    private var toLive: some View {
        Button { state.select(.live) } label: {
            if compact {
                HStack(spacing:9) {
                    if state.page != .live { image }
                    labels
                }.contentShape(Rectangle())
            } else {
                VStack(alignment:.leading,spacing:10) {
                    HStack(spacing:7) {
                        Image(systemName:"viewfinder")
                        Text(screen.presentation.waiting ? "Viewfinder" : "Live input").font(style.label.bold())
                        Spacer(minLength:0)
                        Image(systemName:"arrow.up.right").font(style.note)
                    }.foregroundStyle(Enamel.mint)
                    image
                    labels
                }.padding(10).contentShape(Rectangle())
                    .background(.white.opacity(0.05),in:RoundedRectangle(cornerRadius:14))
                    .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(Enamel.muted.opacity(0.28)))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show viewfinder")
        .accessibilityValue(status+", "+subtitle)
        .help(status+" · "+subtitle+"\nShow Viewfinder  ⌘1")
    }
}
