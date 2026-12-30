// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// The studio owns this working state while a clip is open. Changing pages
// must never commit a range or lose an in-progress edit.
@MainActor final class ReviewDraft: ObservableObject {
    let desk = ReviewDesk()
    @Published var movie: MovieChoices?
    var consolidationID: UUID?
    @Published var showNotes = false
    @Published var captureDetails = false
    @Published var trim = ClipRange()
    @Published var changing = false
    let note = NoteSelection()
    var selectedNote: String? {
        get { note.id }
        set { if note.id != newValue { note.id = newValue } }
    }

    // AppKit can retain the original command action. Resolve the latest
    // notes, but never let a retired draft move a different playhead.
    func jump(in model: ShelfModel,studio: StudioState?,next: Bool) {
        guard self === model.reviewDraft, model.inReview, !model.showingExport, desk.page == .notes,
              studio == nil || studio?.page == .archive, let clip = model.take,
              model.player.link == clip.id else { return }
        let notes = model.reviewNotes
        guard let i = RibbonNote.target(notes,at:model.player.point,id:selectedNote,next:next) else { return }
        model.player.pause()
        model.player.seek(notes[i].time)
        selectedNote = notes[i].id
    }
}

// A different check highlights the visible rows and changes the stepper.
// It does not change the movie, survey, cuts or inspector header.
@MainActor final class NoteSelection: ObservableObject {
    @Published var id: String?
}
private struct SelectableNote<Content: View>: View {
    @ObservedObject var selection: NoteSelection
    let id: String
    @ViewBuilder var content: (Bool) -> Content
    var body: some View { content(selection.id == id) }
}
struct TapeReview: View {
    @ObservedObject var model: ShelfModel
    let tape: TapeCard
    let editLabel: (LabelRequest.Field) -> Void
    let remove: (TapeCard) -> Void
    @ObservedObject var player: FamilyPlayer
    @ObservedObject private var desk: ReviewDesk
    @State private var bookmark = false
    @State private var bookmarkName = ""
    @State private var bookmarkAt = 0
    @State private var report = false
    @ObservedObject private var draft: ReviewDraft
    @Environment(\.readingStyle) private var style
    @Environment(\.studio) private var studio
    @Environment(\.studioCommands) private var commands
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusedValue(\.chapterTools) private var chapterTools
    // Build the sorted note list only on a change to the shelf or capture,
    // not on the 10 Hz player clock.
    private let marks: [RibbonNote]
    init(model: ShelfModel, tape: TapeCard, player: FamilyPlayer,
         editLabel: @escaping (LabelRequest.Field) -> Void, remove: @escaping (TapeCard) -> Void) {
        self.model = model
        draft = model.reviewDraft
        desk = model.reviewDraft.desk
        self.tape = tape
        self.editLabel = editLabel
        self.remove = remove
        self.player = player
        marks = model.reviewNotes
    }
    private var clip: TakeLink? { model.take }
    private var selected: [TakeLink] { tape.takes.filter { model.picks.contains($0.id) } }
    private var fromFile: Bool { model.ready?.state.canReview == true }
    private var duration: Int { clip?.duration ?? 0 }
    private var effectiveTrim: ClipRange { draft.changing ? draft.trim : clip?.trim ?? ClipRange() }
    private var canShow: Bool { model.canReviewOriginal }

    private func changeTrim(_ start: Bool) {
        let span = clip?.duration ?? 0
        guard model.canEditRange else { return }
        var range = effectiveTrim
        if start { range.start = max(0,min(max(0,(range.end ?? span)-1),player.point)/40*40) }
        else { range.end = min(span,max(range.start+40,(player.point/40+1)*40)) }
        desk.page = .notes
        draft.trim = range
        draft.changing = true
    }
    private func addMark() {
        guard duration > 0 && !model.busy else { return }
        player.pause()
        bookmarkName = ""
        bookmarkAt = player.editPoint
        bookmark = true
    }

    private func jump(_ n: RibbonNote) {
        player.pause()
        player.seek(n.time)
        if !draft.changing && desk.page != .notes { desk.page = .notes }
        draft.selectedNote = n.id
    }
    private func jumpToNeighbor(_ next: Bool) {
        draft.jump(in:model,studio:studio,next:next)
    }
    @ViewBuilder private func matte(_ clip: TakeLink, height: CGFloat) -> some View {
        ZStack {
            Color.black
            let master = fromFile && player.message == nil ? player.master : nil
            let fixture = desk.fixture && !desk.tiles.isEmpty
            if master == nil && !fixture {
                ReviewRoom(model:model,clip:clip,message:player.message,height:height,editingRange:draft.changing,remove:remove)
            }
            if let master {
                if let message = player.tvMessage {
                    VStack(spacing:12) {
                        Image(systemName:"airplayvideo").font(.system(size:36)).foregroundStyle(Enamel.mint)
                            .accessibilityHidden(true)
                        Text(message).font(style.title).multilineTextAlignment(.center)
                    }
                    .padding().frame(maxWidth:.infinity,maxHeight:.infinity)
                    .background(Enamel.night)
                } else {
                    MasterCanvas(output:master.layer)
                        .aspectRatio(player.wide ? 16/9 : 4/3,contentMode:.fit)
                        .accessibilityLabel("Original recording of \(clip.title)")
                    if model.transferring {
                        VStack(spacing:10) {
                            Text("Play this tape when recording finishes.").foregroundStyle(.white)
                            if model.screen.canReplay {
                                Button("Replay the current recording in Viewfinder",action:model.live)
                                    .buttonStyle(DeckButton(finish:.primary,compact:true))
                            }
                        }.padding().background(.black.opacity(0.82),in:RoundedRectangle(cornerRadius:10))
                    } else if !player.available {
                        ProgressView("Opening recording…").foregroundStyle(.white).tint(.white)
                    }
                }
            } else {
                #if PREVIEW_TEST
                if fixture {
                    AtPlayhead(position:player.position) { ms in
                        if let tile = desk.tiles.min(by:{ abs($0.time-ms) < abs($1.time-ms) }) {
                            Image(decorative:tile.image,scale:1).resizable().aspectRatio(contentMode:.fit)
                        }
                    }
                }
                #endif
            }
        }.frame(maxWidth:.infinity).frame(height:height).background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Enamel.rim.opacity(0.64)))
            .overlay(alignment:.topTrailing) { StillReceipt(saver:model.screen.stills) }
            .overlay(alignment:.topLeading) {
                if let anchor = player.previewAnchor {
                    let title = desk.page == .chapters ? desk.chapterPreviewTitle(at:anchor) : "Preview"
                    Label(title,systemImage:"play.fill").font(style.label.weight(.semibold))
                        .foregroundStyle(.white).padding(.horizontal,10).padding(.vertical,5)
                        .background(.black.opacity(0.82),in:Capsule()).padding(10)
                        .transition(.opacity)
                }
            }
    }
    @ViewBuilder private func magnification(_ tape: TakeLink, tight: Bool) -> some View {
        if tape.duration > 1_000 {
            let span = desk.viewport(tape.duration)
            HStack(spacing:3) {
                Button {
                    desk.zoom(to:span.count*2,anchor:player.point,length:tape.duration)
                } label: { Image(systemName:"minus.magnifyingglass") }
                    .disabled(!desk.zoomed).accessibilityLabel("Zoom out").help("Zoom out")
                Button {
                    guard commands.active else { return }
                    desk.toggleDetail(at:player.point,length:tape.duration)
                } label: {
                    Text(desk.zoomed ? "Fit" : "Zoom").frame(minWidth:36)
                }
                .keyboardShortcut("z",modifiers:[])
                .accessibilityLabel(desk.zoomed ? "Show entire recording" : "Zoom to playhead")
                .help(desk.zoomed ? "Show entire recording  Z" : "Zoom to playhead  Z")
                Button {
                    desk.zoom(to:span.count/2,anchor:player.point,length:tape.duration)
                } label: { Image(systemName:"plus.magnifyingglass") }
                    .disabled(span.count <= 1000).accessibilityLabel("Zoom in").help("Zoom in. Scroll or pinch over the timeline to zoom at the pointer.")
            }.font(style.label.weight(.medium)).fixedSize()
        }
    }

    private func overview(_ clip: TakeLink) -> some View {
        let span = desk.viewport(clip.duration)
        return HStack(spacing:0) {
            Text("Pan").font(style.note.weight(.medium)).foregroundStyle(Enamel.muted)
                .frame(width:style.large ? 78 : 68,alignment:.leading)
            GeometryReader { geo in
                let full = TrackScale(span:0..<max(1,clip.duration),width:geo.size.width)
                let w = max(12,full.x(span.count))
                ZStack(alignment:.leading) {
                    Capsule().fill(Enamel.light).frame(height:5)
                    Capsule().fill(Enamel.mint.opacity(0.65)).frame(width:w,height:9)
                        .offset(x:min(geo.size.width-w,full.x(span.lowerBound)))
                    AtPlayhead(position:player.position) { ms in
                        Rectangle().fill(Enamel.type).frame(width:2,height:13).offset(x:full.x(ms))
                    }
                }
                .frame(width:geo.size.width,height:18).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged {
                    desk.pan(to:full.time($0.location.x)-span.count/2,length:clip.duration)
                })
            }.frame(height:18)
        }.padding(.trailing,4)
        .accessibilityElement(children:.ignore).accessibilityLabel("Pan timeline")
        .accessibilityValue(Spoken.time(span.lowerBound)+" through "+Spoken.time(span.upperBound))
        .accessibilityAdjustableAction { direction in
            desk.pan(to:span.lowerBound+(direction == .increment ? 1 : -1)*span.count/2,length:clip.duration)
        }
        .help("Drag to move the visible window without moving the playhead.")
    }
    @ViewBuilder private func playbackKeys() -> some View {
        Button(action:commands { player.skip(-5000) }) { Text("−5 s").padding(.horizontal,5) }
            .keyboardShortcut("j",modifiers:[]).accessibilityLabel("Back five seconds").help("Back five seconds  J")
        if player.available {
            Button { player.stepFrame(-1) } label: { Image(systemName:"backward.frame.fill") }
                .accessibilityLabel("Previous frame").help("Previous frame  ⌥←")
        }
        if player.available || player.auditioning {
            let playing = player.running || player.auditioning
            Button(action:commands { player.toggle() }) {
                HStack(spacing:4) {
                    Image(systemName:playing ? "pause.fill" : "play.fill").frame(width:17)
                    if player.waitingForTVPlay { Text("Play on TV") }
                }
            }
                // Leave Space with the focused Preview, Move or Remove control.
                .keyboardShortcut(chapterTools == true ? nil : KeyboardShortcut(.space,modifiers:[]))
                .buttonStyle(DeckButton(finish:.primary,compact:true))
                .accessibilityLabel(playing ? "Pause" : player.waitingForTVPlay ? "Play on TV" : "Play recording")
                .disabled(model.transferring && !playing).help("Play or pause  Space")
        }
        if player.available {
            Button { player.stepFrame(1) } label: { Image(systemName:"forward.frame.fill") }
                .accessibilityLabel("Next frame").help("Next frame  ⌥→")
        }
        Button(action:commands { player.skip(5000) }) { Text("+5 s").padding(.horizontal,5) }
            .keyboardShortcut("l",modifiers:[]).accessibilityLabel("Forward five seconds").help("Forward five seconds  L")
    }

    private func readout(_ tape: TakeLink, tight: Bool) -> some View {
        let length = player.movieLength
        let precise = length < 10_000
        return AtPlayhead(position:player.position) { ms in
            let source = player.position.frame?.stamp ?? ms
            let shown = player.movieTime(source)
            let label = player.edited == nil ? (player.running ? "Playing" : "At playhead") : "Edited"
            let missing = player.position.frame.map { $0.location == nil } ?? false
            HStack(alignment:.firstTextBaseline,spacing:6) {
                if !tight { Text(label).foregroundStyle(Enamel.muted) }
                Text(player.running && !precise ? Paper.clock(shown) : Paper.time(shown)).font(style.body.weight(.semibold))
                Text("of").foregroundStyle(Enamel.muted)
                Text(Paper.clock(length,precise:precise)).foregroundStyle(Enamel.muted)
            }.monospacedDigit().font(style.label).fixedSize()
                .reading(label,Spoken.time(shown,precise:true)+" of "+Spoken.time(length,precise:true)+(missing ? ", no picture at this time" : ""))
                .help(label + " · " + Paper.time(shown)+" of "+Paper.time(length)+" · Original " + Paper.time(source))
        }
    }

    private var playbackLimit: String? { model.ready?.session?.media.playbackLimit }

    @ViewBuilder private func outputKeys() -> some View {
        if player.available {
            Button { player.muted.toggle() } label: { Image(systemName:player.muted ? "speaker.slash" : "speaker.wave.2") }
                .accessibilityLabel(player.muteAction)
                .help(player.muteAction + (player.onTV || player.auditioning ? "" : ". Control-click to choose mono or stereo."))
                .contextMenu {
                    if !player.onTV && !player.auditioning {
                        Picker("Sound",selection:$player.audio) {
                            ForEach(ReviewOptions.Audio.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.inline)
                    }
                }
            if !model.transferring {
                AirDestination(options:$desk.showTV,active:player.onTV,prepare:player.chooseTV,
                               changed:player.pickerChanged,stop:player.stopTV) {
                    Image(systemName:"airplayvideo").foregroundStyle(player.onTV ? Enamel.mint : Enamel.type)
                }
                .accessibilityLabel("AirPlay recording")
                .help(player.edited != nil ? "Choose Original to use AirPlay." : playbackLimit ?? (player.onTV ? "Choose another TV  ⇧⌘A. Control-click to stop AirPlay." :
                    "Choose an AirPlay TV  ⇧⌘A. Control-click for options."))
                .disabled(player.edited != nil || playbackLimit != nil || (player.auditioning && !player.onTV))
                .popover(isPresented:$desk.showTV) { ArchiveAirPanel(player:player) }
                .onChange(of:player.onTV) { _,active in if active { desk.showTV = false } }
            }
        }
    }
    private func transport(_ tape: TakeLink, notes: [RibbonNote], compact: Bool, width: CGFloat) -> some View {
        let tight = width < (style.large ? 990 : 885)
        let showRange = desk.page == .notes && draft.changing
        let pieces = playbackLimit == nil && !draft.changing && tape.duration > 40 && (desk.fixture || canShow)
            ? tape.edits.sections(duration:tape.duration) : []
        return VStack(spacing:compact ? 5 : 8) {
            TimelineTools(model:model,desk:desk,player:player,draft:draft,clip:tape,pieces:pieces,
                          tight:width < (style.large ? 1_170 : 1_060))
            if desk.zoomed { overview(tape) }
            ActivityTrack(desk:desk,player:player,notes:notes,plan:tape.edits,
                          trim:showRange ? effectiveTrim : ClipRange(),compact:compact,canSwitchTools:!draft.changing) { flag in
                guard !draft.changing, desk.saveName(model) else { return }
                desk.page = .chapters
                switch flag {
                case .start(let row): desk.select(row,in:model,action:.seek)
                case .possible(let item): desk.check(item,in:model)
                }
            }
            if !pieces.isEmpty {
                SectionStrip(model:model,desk:desk,drag:desk.trimDrag,clip:tape,pieces:pieces)
            }
            HStack(spacing:tight ? 6 : 9) {
                HStack(spacing:3) {
                    playbackKeys()
                }.font(style.label.weight(.semibold)).fixedSize()
                Divider().frame(height:16).accessibilityHidden(true)
                readout(tape,tight:tight)
                outputKeys()
                Spacer(minLength:0)
                Button(action:desk.toggleSignals) {
                    HStack(spacing:4) {
                        Image(systemName:"waveform")
                        if !tight { Text("Signals").font(style.label.weight(.medium)) }
                    }
                    .foregroundStyle(desk.showsSignals ? Enamel.mint : Enamel.type)
                }
                .accessibilityLabel("Motion and audio signals")
                .accessibilityValue(desk.showsSignals ? "Shown" : "Hidden")
                .help(desk.showsSignals ? "Hide the motion and audio graphs" : "Show motion and peak audio from the signal log")
                magnification(tape,tight:tight)
                if player.available {
                    StillButton(saver:model.screen.stills,enabled:!player.auditioning && !model.transferring) { ask in
                        if let (picture,ms) = player.still() {
                            let name = StillSource.filename(title:self.tape.label.name,ms:ms)
                            model.screen.stills.save(picture,name:name,ask:ask,initial:tape.portable ? tape.exports : nil)
                        }
                    }
                }
                Button(action:commands { addMark() }) {
                    HStack(spacing:5) {
                        Image(systemName:"star")
                        if !tight { Text("Bookmark").font(style.label.weight(.medium)) }
                    }.padding(.horizontal,4)
                }
                    .keyboardShortcut("m",modifiers:[.command,.shift])
                    .accessibilityLabel("Add bookmark").help("Bookmark this moment for yourself  ⇧⌘M")
                    .disabled(!canShow || tape.duration == 0 || player.auditioning)
            }
            .lineLimit(1)
            .buttonStyle(InstrumentButton(compact:true))
            .background {
                HStack {
                    Button("",action:commands { player.pause() }).keyboardShortcut("k",modifiers:[])
                    Button("",action:commands { player.stepFrame(-1) }).keyboardShortcut(.leftArrow,modifiers:[.option])
                    Button("",action:commands { player.stepFrame(1) }).keyboardShortcut(.rightArrow,modifiers:[.option])
                }.frame(width:1,height:1).opacity(0).accessibilityHidden(true)
            }
        }
        .padding(.horizontal,Enamel.gutter).padding(.top,compact ? 5 : 10).padding(.bottom,compact ? 9 : 13)
        .background(Enamel.face)
    }
    private func trimPanel(_ clip: TakeLink) -> some View {
        VStack(alignment:.leading,spacing:9) {
            HStack(spacing:6) {
                if draft.changing || clip.trim.trimmed {
                    Text("Clip range").font(style.title)
                } else {
                    Button("Excerpt…") { draft.trim = clip.trim; draft.changing = true }
                        .help("Choose the In and Out points of a separate excerpt.")
                }
                Spacer(minLength:0)
                Button("Set In",action:commands { changeTrim(true) }).keyboardShortcut("i",modifiers:[])
                Button("Set Out",action:commands { changeTrim(false) }).keyboardShortcut("o",modifiers:[])
            }.disabled(!model.canEditRange)
            if draft.changing {
                RangeEditor(duration:clip.duration,trim:$draft.trim)
                    .disabled(!model.canEditRange)
                HStack(spacing:5) {
                    Button("Reset") { draft.trim = ClipRange() }.disabled(!model.canEditRange)
                    Spacer(minLength:0)
                    Button("Cancel") { model.cancelRange() }
                    Button("Save Range") { model.saveRange() }
                        .buttonStyle(DeckButton(finish:.primary,compact:true)).disabled(!model.canEditRange)
                }
            } else if clip.trim.trimmed {
                HStack(spacing:5) {
                    Button(Paper.time(clip.trim.start)) { player.setEdited(nil); player.seek(clip.trim.start) }
                    Text("to")
                    Button(Paper.time(clip.trim.end ?? clip.duration)) { player.setEdited(nil); player.seek(clip.trim.end ?? clip.duration) }
                }.font(style.code).monospacedDigit().disabled(!model.canEditRange)
                HStack {
                    Button("Edit Excerpt…") { draft.trim = clip.trim; draft.changing = true }
                        .disabled(!model.canEditRange)
                    Button("Export Excerpt…") {
                        player.pause()
                        draft.movie = MovieChoices(sources:[clip])
                    }
                        .disabled(playbackLimit != nil || !canShow || desk.fixture || clip.duration == 0)
                }
            }
            if draft.changing || clip.trim.trimmed {
                Text("An excerpt uses only the In and Out points. Choose Edited MP4 in Export to apply cuts and chapters instead.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
        }.buttonStyle(PaperKey(compact:true))
    }
    private func clipRow(_ take: TakeLink, number: Int) -> some View {
        let selected = take.id == clip?.id
        let state = model.entry(for:take)?.state ?? .missing
        return HStack(spacing:7) {
            if tape.takes.count > 1 {
                Toggle(isOn:Binding(get:{model.picks.contains(take.id)},set:{ pick in
                    if pick { model.picks.insert(take.id) } else { model.picks.remove(take.id) }
                })) { Text("Include clip \(number) in movie") }.toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel("Include clip \(number) in movie").disabled(!state.canReview)
            }
            Button { model.select(tape,take:take.id) } label: {
                VStack(alignment:.leading,spacing:4) {
                    Text("\(number).  \(take.title)").lineLimit(1).font(.headline).help(take.title)
                    Text(take.created.formatted(date:.abbreviated,time:.shortened)).font(.caption)
                    HStack {
                        Text(Paper.length(take.duration))
                        if take.trim.trimmed { Image(systemName:"scissors").accessibilityLabel("Saved range") }
                        Spacer()
                        TapeBadge(state:state,small:true)
                    }.font(.callout)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
             .accessibilityLabel("Clip \(number), \(take.title), \(take.created.formatted()), \(state.rawValue)")
             .disabled(model.busy || draft.changing || model.alternate != nil)
            Menu {
                Button("Move Earlier") { model.change { $0.reorder(take.id,by:-1) } }.disabled(number==1)
                Button("Move Later") { model.change { $0.reorder(take.id,by:1) } }.disabled(number==tape.takes.count)
                if tape.takes.count > 1 {
                    Button("Make Separate Tape") { model.associate(take.id,with:nil) }
                }
                if model.index.tapes.count > 1 && model.alternate == nil {
                    Menu("Move Clip to Tape") {
                        ForEach(model.index.tapes.filter { $0.id != tape.id }) { dest in
                            Button(dest.label.name + " · " + dest.code) { model.associate(take.id,with:dest.id) }
                        }
                    }
                }
                Divider()
                Button("Show Recording Folder") { NSWorkspace.shared.activateFileViewerSelecting([take.recordingFolder]) }
                    .disabled(state == .missing && model.alternate == nil)
                if let log = model.entry(for:take)?.session?.captureLog, log.entries > 0 {
                    Button("Show Log") {
                        NSWorkspace.shared.activateFileViewerSelecting([take.folder.appendingPathComponent(CaptureLogInfo.filename)])
                    }.disabled(state == .missing || state == .changed)
                }
                Button("Check Files") { model.check(take,at:take.folder) }.disabled(!state.canReview)
                Button("Locate Recording…") { model.locate(take) }
                if model.screen.camera == nil {
                    Button("Open in Viewfinder") { model.restore(take) }
                        .disabled(state == .changed || state == .missing || state == .busy || model.alternate != nil)
                }
            } label: { Image(systemName:"ellipsis.circle") }
                .fixedSize().menuIndicator(.hidden).menuStyle(.borderlessButton)
                .accessibilityLabel("Actions for clip \(number)").disabled(model.fileBusy || draft.changing)
        }.padding(9).background(selected ? Paper.sheet : Color.clear,in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(selected ? Sleeve.teal : Paper.kraft,lineWidth:selected ? 1.5 : 1))
    }

    private func sidebar(_ items: [RibbonNote]) -> some View {
        VStack(alignment:.leading,spacing:13) {
            let single = tape.takes.count == 1
            if model.alternate == nil {
                TapeDescription(tape:tape,expanded:$draft.showNotes,edit:editLabel)
                    .disabled(model.busy)
                Divider()
            }
            HStack {
                Button {
                    draft.captureDetails.toggle()
                } label: {
                    HStack(spacing:6) {
                        Image(systemName:draft.captureDetails ? "chevron.down" : "chevron.right")
                            .font(style.note.bold()).frame(width:11)
                        Text("Capture details").font(style.label.weight(.semibold))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityValue(draft.captureDetails ? "Expanded" : "Collapsed")
                .help("Show the capture date, recording information and file actions")
                Spacer(minLength:4)
                Button("Report") { report = true }.buttonStyle(PaperKey(compact:true)).disabled(model.ready?.session == nil)
            }
            if draft.captureDetails {
                if let original = model.ready?.session, fromFile { PreservationStamp(source:original) }
                Text([tape.label.format.rawValue,tape.code,tape.label.filmed.isEmpty ? "Undated" : tape.label.filmed].joined(separator:"   ·   "))
                    .font(style.code).foregroundStyle(Enamel.muted).lineLimit(2)
                if single, let clip { clipRow(clip,number:1) }
            }
            if let message = model.ready?.session?.evidence?.warning {
                Text(message).font(style.label).foregroundStyle(Sleeve.red)
                    .frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
            }
            if let status = model.ready?.state, status != .ready { TapeBadge(state:status) }
            if fromFile, model.ready?.session?.recoveredCopy == true {
                Text("Recovered copy. Check the ending and keep the original folder.")
                    .font(style.label).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            }
            if fromFile, let cue = model.ready?.session.flatMap(ReviewCue.init) {
                VStack(alignment:.leading,spacing:6) {
                    Text(cue.message).font(.callout.weight(.medium)).fixedSize(horizontal:false,vertical:true)
                    if player.available {
                        Button("Check near "+Paper.time(cue.atMS)) {
                            player.pause()
                            player.seek(cue.leadIn)
                        }.controlSize(.small)
                         .help("Jump up to two seconds before this point. Press Space to play.")
                    } else {
                        Text("Check near "+Paper.time(cue.atMS)).font(.callout.monospacedDigit())
                    }
                    Text("The files passed their checks. Play the recording to check the picture and sound.")
                        .font(.caption).foregroundStyle(Sleeve.muted).fixedSize(horizontal:false,vertical:true)
                }.padding(9).frame(maxWidth:.infinity,alignment:.leading)
                    .background(Paper.sheet,in:RoundedRectangle(cornerRadius:7))
            }
            if let clip, let project = clip.project {
                ProjectNotes(model:model,clip:clip,notes:project.notes)
            }
            if !single {
                HStack {
                    Text(Spoken.count(tape.takes.count,"capture")).font(Paper.title(17))
                    Spacer()
                    Button("All") { model.picks = Set(tape.takes.filter { model.entries[$0.id]?.state.canReview == true }.map(\.id)) }
                    Button("None") { model.picks = [] }
                }
                ForEach(Array(tape.takes.enumerated()),id:\.element.id) { index,take in
                    clipRow(take,number:index+1)
                }
                Button("Export Selected (\(selected.count))…") { draft.movie = MovieChoices(sources:selected) }
                    .disabled(selected.isEmpty || selected.contains(where:{
                        model.entries[$0.id]?.state.canReview != true || model.entries[$0.id]?.session?.media.playbackLimit != nil
                    }) || model.fileBusy || draft.changing)
                if playbackLimit == nil, let reason = selected.compactMap({ model.entry(for:$0)?.session?.media.playbackLimit }).first {
                    Text(reason).font(style.note).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
                }
            }
            if let clip, playbackLimit == nil { trimPanel(clip).id("range") }
            Divider()
            Text("Moments & checks").font(Paper.title(style.large ? 20 : 17)).tapeHeading()
            if items.isEmpty {
                Text(canShow && (clip?.duration ?? 0) > 0
                     ? "Use the star to mark a moment. Signal issues and missing sections will appear here."
                     : "No saved moments or checks.")
                    .fixedSize(horizontal:false,vertical:true).foregroundStyle(Sleeve.muted).font(style.label)
            } else {
                LazyVStack(alignment:.leading,spacing:13) {
                    ForEach(items) { n in
                        SelectableNote(selection:draft.note,id:n.id) { current in
                            noteRow(n,current:current)
                        }
                    }
                }
            }
        }
    }

    private func noteRow(_ n: RibbonNote,current: Bool) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Button { jump(n) } label: {
                VStack(alignment:.leading,spacing:5) {
                    HStack(alignment:.top,spacing:6) {
                        Image(systemName:n.symbol).foregroundStyle(n.kind == .moment ? Sleeve.teal : Sleeve.red)
                        Text(n.interval).font(style.code).fixedSize(horizontal:false,vertical:true)
                    }
                    Text(n.name).font(style.body.weight(.semibold)).fixedSize(horizontal:false,vertical:true)
                    if let hint = n.detail, !hint.isEmpty {
                        Text(hint).font(style.note).foregroundStyle(Sleeve.muted).fixedSize(horizontal:false,vertical:true)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel("Jump to "+n.spoken)
            .accessibilityHint(n.detail ?? "")
            .accessibilityAddTraits(current ? .isSelected : [])
            .help("Move to "+n.interval)
            if n.kind == .moment,let clip {
                HStack {
                    Button("Highlight…") {
                        draft.movie = MovieChoices(sources:[clip],highlight:.near(n.time,radius:15000,length:clip.duration))
                    }.disabled(playbackLimit != nil || !canShow || clip.duration == 0).help(playbackLimit ?? "Adjust the range before exporting")
                    if let id = n.savedID {
                        Button("Remove") {
                            model.changeRecording(clip.id) { $0.moments.removeAll { $0.id == id } }
                        }.disabled(!canShow).help("Remove this bookmark.")
                    }
                }.controlSize(.small)
            }
        }
        .padding(9)
        .frame(maxWidth:.infinity,alignment:.leading)
        .background(current ? Paper.sheet : Paper.base,in:RoundedRectangle(cornerRadius:8))
        .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(current ? Sleeve.teal : style.strong ? style.edge : Paper.kraft,
                                                               lineWidth:current ? 2 : style.stroke))
    }
    private func inspector(_ clip: TakeLink,compact: Bool,short: Bool,narrow: Bool) -> some View {
        VStack(spacing:0) {
            if desk.page == .chapters {
                ChapterNavigator(desk:desk,model:model,clip:clip,compact:compact)
                if desk.checkingStart == nil || desk.findingScenes {
                    VStack(alignment:.leading,spacing:5) {
                        ChapterActions(desk:desk,model:model,player:player,clip:clip)
                    }
                    .padding(.horizontal,compact ? 11 : 15).padding(.top,compact ? 6 : 9)
                }
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment:.leading,spacing:12) {
                        if let issue = desk.issue { DecisionNotice(desk:desk,text:issue) }
                        if let issue = player.auditionIssue ?? player.tvIssue ?? playbackLimit {
                            Text(issue).foregroundStyle(Enamel.gold).font(style.label).fixedSize(horizontal:false,vertical:true)
                        }
                        switch desk.page {
                        case .notes: sidebar(marks)
                        case .gaps:
                            if playbackLimit == nil {
                                GapReview(desk:desk,model:model,player:player,clip:clip,compact:compact)
                            } else {
                                Text("Smart Trim applies cuts to an MP4. An MKV keeps the full recording.")
                                    .font(style.label).fixedSize(horizontal:false,vertical:true)
                                Button("Show Chapters") { desk.page = .chapters }.buttonStyle(DeckButton(compact:true))
                            }
                        case .chapters:
                            ChapterReview(desk:desk,model:model,player:player,clip:clip,compact:compact,narrow:narrow)
                        }
                        if short && desk.page == .gaps && playbackLimit == nil {
                            Divider()
                            EditFooter(desk:desk,model:model,clip:clip)
                        }
                    }
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(compact ? 11 : 15).id("inspector")
                }
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for:CGSize.self) { $0.contentSize } action: { _,_ in
                    // With a lazy grid the target may only exist after layout.
                    guard desk.page == .chapters, let focus = desk.focus, focus.id == desk.chapterID,
                          focus.request != desk.consumedFocus else { return }
                    reader.scrollTo(focus.id,anchor:.center)
                }
                .onChange(of:desk.page,initial:true) { previous,page in
                    if previous != page {
                        player.pause()
                        desk.issue = nil
                    }
                    if page == .chapters, let time = desk.checkingStart { reader.scrollTo("check-\(time)",anchor:.top) }
                    else if page == .chapters, let id = desk.chapterID { reader.scrollTo(id) }
                    else if page == .notes, draft.changing { reader.scrollTo("range",anchor:.center) }
                    else if page == .notes, let id = draft.selectedNote { reader.scrollTo(id,anchor:.center) }
                    else { reader.scrollTo("inspector",anchor:.top) }
                }
                .onChange(of:desk.gapID) { _,_ in reader.scrollTo("inspector",anchor:.top) }
                .onChange(of:desk.chapterID) { _,id in
                    if desk.page == .chapters, let id, desk.checkingStart == nil { reader.scrollTo(id) }
                }
                .onChange(of:desk.checkingStart) { _,time in
                    if desk.page == .chapters, let time { reader.scrollTo("check-\(time)",anchor:.top) }
                }
                .onChange(of:desk.flagRequest) { _,_ in
                    guard desk.page == .chapters else { return }
                    if let time = desk.checkingStart { reader.scrollTo("check-\(time)",anchor:.top) }
                    else if let id = desk.chapterID { reader.scrollTo(id) }
                }
                .onChange(of:desk.focus) { _,focus in
                    if let focus, desk.page == .chapters { reader.scrollTo(focus.id,anchor:.center) }
                }
                .onChange(of:desk.issue) { _,issue in if issue != nil { reader.scrollTo("inspector",anchor:.top) } }
                .onChange(of:desk.scanIssue) { _,issue in
                    if desk.page == .chapters && issue != nil { reader.scrollTo("inspector",anchor:.top) }
                }
                .onChange(of:draft.changing) { _,opened in
                    if opened {
                        player.setEdited(nil)
                        reader.scrollTo("range",anchor:.center)
                    }
                }
                // Keep previous and next in the same place during a jump.
                // Their key commands also stay mounted above a long list.
                if desk.page == .notes && !marks.isEmpty {
                    Divider()
                    NoteStepper(notes:marks,position:player.position,selection:draft.note,action:jumpToNeighbor) { id in
                        reader.scrollTo(id,anchor:.center)
                    }
                    .padding(.horizontal,compact ? 11 : 15).padding(.vertical,compact ? 7 : 10)
                    .background(Enamel.face)
                }
            }
            if desk.page == .chapters {
                if compact, let time = desk.checkingStart, let decision = decision(at:time,clip:clip) {
                    Divider()
                    decision.padding(.horizontal,11).padding(.vertical,7).background(Enamel.face)
                } else if clip.lastExport != nil || model.recordingMKV != nil {
                    Divider()
                    ChapterExportStatus(model:model,clip:clip)
                        .padding(.horizontal,compact ? 11 : 15).padding(.vertical,7).background(Enamel.face)
                }
            } else if !short && desk.page == .gaps && playbackLimit == nil {
                Divider()
                EditFooter(desk:desk,model:model,clip:clip)
                    .padding(.horizontal,15).padding(.vertical,10).background(Enamel.face)
            }
        }
        .background(Paper.recess)
        .animation(reduced ? nil : TapeMotion.hover,value:desk.page)
    }

    private func decision(at time: Int,clip: TakeLink) -> ChapterDecision? {
        let row = desk.chapters(clip.edits).first { $0.atMS == time && !$0.derived }
        let item = clip.edits.pending.first { $0.atMS == time }
        guard row != nil || item != nil else { return nil }
        return ChapterDecision(desk:desk,model:model,player:player,clip:clip,time:time,row:row,item:item)
    }

    private func workstation(_ clip: TakeLink,size: CGSize) -> some View {
        let compact = size.height < 550 || size.width < 815
        let side = desk.page == .chapters ? min(style.large ? 438 : 655,max(320,size.width*0.46)) :
            min(352,max(style.large ? 304 : 278,size.width*0.32))
        let gutter: CGFloat = compact ? 10 : 16
        let source = DeskSource(clip:clip.id,path:clip.path,key:clip.key,
                                marks:clip.moments.map(\.atMS),ready:canShow)
        return VStack(spacing:0) {
            HStack(spacing:0) {
                GeometryReader { available in
                    matte(clip,height:max(1,available.size.height))
                }
                .padding(gutter)
                Divider()
                inspector(clip,compact:compact,short:size.height < 474,narrow:side < 460)
                    .frame(width:side)
            }
            Divider()
            transport(clip,notes:marks,compact:compact,width:size.width)
        }
        .task(id:source) { await desk.load(source,clip:clip,session:model.ready?.session) }
        .task(id:[desk.zoomed ? desk.centerMS : -1,desk.zoomMS,canShow ? 1 : 0,desk.findingScenes ? 1 : 0]) {
            if canShow && !desk.findingScenes { await desk.detail(clip:clip,session:model.ready?.session) }
        }
        .onChange(of:clip.edits.cuts) { _,cuts in
            if player.edited != nil, player.link == clip.id {
                player.setEdited(cuts.isEmpty ? nil : try? ReviewMap(cuts,duration:clip.duration))
            }
        }
        .onChange(of:desk.savedEdit(for:clip)) { _,receipt in
            if voiceOver, NSApp.isActive, let receipt {
                AccessibilityNotification.Announcement(receipt.announcement).post()
            }
        }
        .onChange(of:desk.sceneSearchResult) { _,result in
            if voiceOver, NSApp.isActive, let result {
                AccessibilityNotification.Announcement(result + ".").post()
            }
        }
        .onDisappear { desk.cancelIfNeeded() }
    }

    var body: some View {
        let notes = marks
        GeometryReader { geo in
            if let clip { workstation(clip,size:geo.size).id(ObjectIdentifier(draft)) }
            else {
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        TapeDescription(tape:tape,expanded:$draft.showNotes,edit:editLabel)
                        Text("This tape has no clips. Use Capture Again to add one.")
                        Button("Remove from Archive…") { remove(tape) }
                            .buttonStyle(PaperKey(compact:true)).disabled(!model.canRemove(tape))
                    }.padding()
                }
            }
        }
        .onReceive(player.position.$ms.dropFirst()) { ms in
            if let id = draft.selectedNote, let n = notes.first(where:{ $0.id == id }), ms != min(n.time,player.length) { draft.selectedNote = nil }
        }
        .onChange(of:notes.map(\.id)) { _,ids in
            if let prior = draft.selectedNote, !ids.contains(prior) { draft.selectedNote = nil }
        }
        .onChange(of:player.waitingForTVPlay) { _,waiting in
            if waiting, voiceOver, NSApp.isActive, let message = player.tvMessage {
                AccessibilityNotification.Announcement(message).post()
            }
        }
        .sheet(item:$draft.movie,onDismiss:{ model.exportSheetClosed(draft) }) { choices in
            if choices.sources.count == 1, choices.highlight == nil, let first = choices.sources.first {
                ExportSheet(model:model,clip:first,scope:choices.scope)
            } else { MovieSheet(model:model,choice:choices) }
        }
        .sheet(isPresented:$bookmark) {
            VStack(alignment:.leading,spacing:14) {
                Text("Add a bookmark").font(Paper.title(22))
                Text(Paper.time(bookmarkAt)).monospacedDigit()
                TextField("Moment name (optional)",text:$bookmarkName).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { bookmark = false }.keyboardShortcut(.cancelAction)
                    Button("Save Bookmark") { model.mark(name:bookmarkName,at:bookmarkAt); bookmark = false }
                        .buttonStyle(DeckButton(finish:.primary,compact:true)).keyboardShortcut(.defaultAction)
                }
            }.frame(width:335).padding(22).background(Paper.base)
        }
        .sheet(isPresented:$report) {
            if let clip,let original = model.ready?.session { CaptureReport(item:original,folder:clip.folder) }
        }
    }
}
