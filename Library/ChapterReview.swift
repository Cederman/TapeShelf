// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Lazy rows request only visible pictures. Serialize the helper work and
// bound the cache independently of the length of the tape.
actor ChapterPictures {
    private var cache = [Range<Int>:TapeThumbnail]()
    private var source: (UUID,String?)?
    func picture(clip: TakeLink, session: ArchiveSession, span: Range<Int>) throws -> TapeThumbnail? {
        try Task.checkCancellation()
        if source?.0 != clip.id || source?.1 != clip.key {
            cache.removeAll()
            source = (clip.id,clip.key)
        }
        if let saved = cache[span] { return saved }
        let frame = try ChapterFrames.preview(in:span,folder:clip.folder,session:session,check:{ try Task.checkCancellation() })
        if cache.count >= 48, let first = cache.keys.first { cache.removeValue(forKey:first) }
        cache[span] = frame
        return frame
    }
}

private struct ChapterPicture: View {
    @ObservedObject var desk: ReviewDesk
    let clip: TakeLink
    let session: ArchiveSession?
    let time: Int
    let end: Int
    let single: Bool
    @Environment(\.readingStyle) private var style
    @State private var still: CGImage?
    @State private var loaded = false
    private var instant: Int { ChapterFrames.target(time) }
    private var sampled: CGImage? {
        guard desk.fixture || time != desk.originMS else { return nil }
        return desk.tiles.filter { $0.time >= time && $0.time < end && $0.time <= time+900 }
            .min { abs($0.time-instant) < abs($1.time-instant) }?.image
    }
    var body: some View {
        let sample = sampled
        // A completed scan can replace the filmstrip without moving the chapter.
        // Start a source request if the new filmstrip has no nearby sample.
        let span = sample == nil && session != nil && !desk.fixture && time < end ? time..<end : nil
        Color.black
            .frame(width:single ? 92 : nil,height:single ? 77 : 124)
            .overlay {
                if let picture = sample ?? still {
                    Image(decorative:picture,scale:1).resizable().aspectRatio(contentMode:.fit)
                } else {
                    Text(loaded || span == nil ? "No picture" : "Loading…")
                        .font(style.note).foregroundStyle(Enamel.muted)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:6))
            .task(id:span) {
                still = nil
                loaded = false
                guard let span, let session else { return }
                do {
                    try await Task.sleep(for:.milliseconds(100))
                    let frame = try await desk.chapterPictures.picture(clip:clip,session:session,span:span)
                    if !Task.isCancelled { still = frame?.image; loaded = true }
                } catch { if !Task.isCancelled { loaded = true; desk.scanIssue = error.localizedDescription } }
            }
    }
}

// Keep navigation and batch actions in reach on a long contact sheet.
struct ChapterNavigator: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let compact: Bool
    @Environment(\.readingStyle) private var style

    var body: some View {
        let list = desk.chapters(clip.edits)
        let count = list.filter { $0.approval.isAutomatic }.count
        let removed = clip.edits.hasDismissed
        let pending = clip.edits.pending
        if !list.isEmpty || removed || !pending.isEmpty {
            HStack(spacing:6) {
                if let active = desk.selectedChapter(list) {
                    FindingPicker(noun:"chapter",list:list,selected:active,
                                  description:{ Paper.clock($0.atMS,precise:true)+"  ·  "+$0.label },
                                  choose:{ desk.select($0,in:model) },step:{ desk.step($0,in:model) },
                                  concise:list.count > 9 && count > 0 && (compact || style.large))
                        .layoutPriority(1)
                    Spacer(minLength:0)
                    if !compact && !style.large {
                        ViewThatFits(in:.horizontal) {
                            Text("Tab for titles · Return for controls").font(style.note).foregroundStyle(Enamel.muted).fixedSize()
                            Text("Return for controls").font(style.note).foregroundStyle(Enamel.muted).fixedSize()
                            Color.clear.frame(width:0,height:0)
                        }
                    }
                }
                Group {
                    if count > 0 {
                        Menu {
                            Button("Remove " + Spoken.count(count,"detected chapter")) {
                                desk.removeDetected(model)
                            }
                            if removed { restore }
                        } label: {
                            Text("\(count) detected").font(style.label).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("Remove detected chapters. Chapters you added, renamed or moved stay in place.")
                    } else if removed {
                        restore.buttonStyle(DeckButton(compact:true))
                    }
                }
                .disabled(desk.findingScenes || model.player.auditioning ||
                          (!desk.fixture && (model.fileBusy || model.ready?.state.canReview != true)))
            }
            .padding(.horizontal,compact ? 11 : 15).padding(.top,compact ? 7 : 12)
            HStack(spacing:6) {
                AtPlayhead(position:model.player.position) { ms in
                    if let here = ChapterChoice.current(list,at:ms) {
                        Button {
                            guard desk.saveName(model) else { return }
                            desk.checkingStart = nil
                            desk.focusChapter(here.id)
                        } label: {
                            Label((model.player.running ? "Playing" : "At playhead") + " · \(here.number)",systemImage:"scope")
                        }
                        .buttonStyle(.plain).foregroundStyle(Enamel.mint)
                        .accessibilityLabel("Show current chapter, " + here.label)
                        .help("Show current chapter · " + here.label)
                    }
                }
                Spacer(minLength:0)
                if !pending.isEmpty {
                    Menu {
                        ForEach(pending) { item in
                            Button("Check " + Paper.clock(item.atMS,precise:true)) { desk.check(item,in:model) }
                        }
                    } label: {
                        Label("\(pending.count) to check",systemImage:"flag")
                    }.menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel(Spoken.count(pending.count,"possible chapter"))
                    .help("Hollow flags are possible chapter starts. Only added chapters appear in exports.")
                }
            }
            .font(style.label.weight(.medium)).lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal,compact ? 11 : 15).padding(.top,5)
        }
    }

    private var restore: some View {
        Button(clip.edits.chapters.isEmpty ? "Restore Removed Suggestions" : "Restore") {
            guard desk.saveName(model) else { return }
            desk.edit(model) {
                $0.restoreScenes(origin:model.ready?.session?.segments.first?.startMS ?? 0)
            }
        }
        .accessibilityLabel("Restore removed chapter suggestions")
        .help("Bring back removed suggestions at their original times without scanning again.")
    }
}

extension FocusedValues {
    private struct ChapterTools: FocusedValueKey { typealias Value = Bool }
    var chapterTools: Bool? {
        get { self[ChapterTools.self] }
        set { self[ChapterTools.self] = newValue }
    }
}

// Keep scan, cancellation and insertion in reach on a long recording.
struct ChapterActions: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    @ObservedObject var player: FamilyPlayer
    let clip: TakeLink
    @Environment(\.readingStyle) private var style
    private var enabled: Bool { desk.fixture || (!model.fileBusy && model.ready?.state.canReview == true) }
    private var point: Int {
        let t = min(max(0,clip.duration-1),player.point)
        return model.ready?.session?.media.clock == .sessionPTS ? t : t/40*40
    }

    @ViewBuilder var body: some View {
        let scanned = desk.analyzed || clip.edits.hasDismissed || clip.edits.possible != nil || clip.edits.chapters.contains { $0.suggestedMS != nil }
        if let progress = desk.scanProgress {
            HStack {
                Text("Finding scenes").font(style.title)
                Spacer()
                Text("\(Int(progress*100))%").font(style.code)
                Button { desk.stopScan() } label: { Image(systemName:"xmark") }
                    .buttonStyle(DeckButton(compact:true)).accessibilityLabel("Cancel scene scan")
            }
            ProgressView(value:progress).tint(Enamel.mint).accessibilityLabel("Finding scenes")
            Text("Checking both sides of each change. Cancel to keep your current list.").font(style.note).foregroundStyle(Enamel.muted)
        } else {
            HStack(spacing:6) {
                Button {
                    guard desk.saveName(model) else { return }
                    if desk.fixture { desk.applyScenes(desk.suggestions,model:model) }
                    else if let session = model.ready?.session { desk.scan(clip:clip,session:session,model:model) }
                } label: {
                    Label(scanned ? "Scan Again" : "Find Scenes",systemImage:"viewfinder")
                }.buttonStyle(DeckButton(finish:scanned ? .glass : .primary,compact:true))
                 .disabled(!enabled || desk.loadingFilm || desk.readingLog || player.auditioning)
                 .help("Check the full recording. This can refine detected starts and find changes missed during recording. Your names, moves and dismissals stay in place.")
                Spacer(minLength:0)
                Button { desk.placeChapter(nil,at:point,model:model) } label: {
                    Label("Add at Playhead",systemImage:"plus")
                }
                .buttonStyle(DeckButton(compact:true))
                .disabled(!enabled || clip.duration <= 0 || player.auditioning)
                .help("Start a chapter at the current position.")
            }
            .lineLimit(1).minimumScaleFactor(0.88)
        }
    }
}

struct ChapterReview: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    @ObservedObject var player: FamilyPlayer
    let clip: TakeLink
    let compact: Bool
    let narrow: Bool
    @Environment(\.readingStyle) private var style
    @Environment(\.studioCommands) private var commands
    @State private var changing: ApprovedChapter?
    @FocusState private var focusedPlay: String?
    @FocusState private var focusedPreview: String?
    @FocusState private var focusedCover: String?
    @FocusState private var focusedRemove: String?
    @State private var moveFocus: ReviewDesk.ChapterFocus?
    private var enabled: Bool { desk.fixture || (!model.fileBusy && model.ready?.state.canReview == true) }
    private var timed: Bool { model.ready?.session?.media.clock == .sessionPTS }
    private var point: Int {
        let time = min(max(0,clip.duration-1),player.point)
        return timed ? time : time/40*40
    }
    private var single: Bool { compact || narrow || style.large }

    private var canPlay: Bool { enabled && player.available && player.link == clip.id && !model.transferring }

    private func preview(_ row: ChapterChoice) {
        // Keep keyboard focus for Return → Space. A mouse click should
        // leave Space available to play from the boundary after preview.
        if !FocusCues.visible(true) { focusedPreview = nil }
        if player.previewAnchor == row.atMS { player.pause() }
        else { desk.select(row,in:model,action:.preview) }
    }

    // Let AppKit end the text edit before moving focus. The same Return
    // must not play, move or remove anything.
    private func focusTools(_ row: ChapterChoice) {
        // Naming a derived opening gives it a saved ID on the same keystroke.
        let id = row.derived ? desk.chapterID ?? row.id : row.id
        DispatchQueue.main.async {
            guard commands.active, model.inReview, !model.showingExport, model.take?.id == clip.id,
                  desk === model.reviewDraft.desk, desk.page == .chapters, desk.chapterID == id, enabled else { return }
            FocusCues.shared.showKeyboardFocus()
            if canPlay { focusedPreview = id }
            else if row.derived && row.id == id { focusedCover = id }
            else if !player.auditioning { moveFocus = ReviewDesk.ChapterFocus(id:id) }
        }
    }

    private func tools(_ row: ChapterChoice) -> some View {
        let playing = player.previewAnchor == row.atMS
        let opening = row.atMS == desk.originMS
        let title = desk.chapterPreviewTitle(at:row.atMS)
        return HStack(spacing:4) {
            Button { preview(row) } label: {
                // Keep the hit area and row height stable while previewing.
                ZStack {
                    Text(title).hidden()
                    Text(playing ? "Stop preview" : title)
                }
                .font(style.label.weight(.semibold))
                .multilineTextAlignment(.center).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                .padding(.horizontal,6).padding(.vertical,4).frame(minHeight:29)
                .background(Enamel.light,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(style.edge,lineWidth:style.stroke))
            }.buttonStyle(.plain)
                .focusable(true).focused($focusedPreview,equals:row.id)
                .tapeFocus(focusedPreview == row.id,radius:8)
                .disabled(!canPlay)
                .accessibilityLabel(playing ? "Stop preview" : title + " for " + row.title)
                .help(playing ? "Stop and return to the chapter start." :
                      opening ? "Play the first few seconds, then return to the start." :
                      "Play both sides of the transition, then return to the chapter start.")
            Spacer(minLength:0)
            if row.approval.suggestedMS != nil {
                Button {
                    desk.select(row,in:model,action:.seek)
                    if desk.issue == nil { desk.checkingStart = row.atMS }
                } label: { Image(systemName:"info.circle").frame(width:23,height:25) }
                .buttonStyle(.plain)
                .help("Why here? Compare the pictures on both sides.")
                .accessibilityLabel("Why here? Check the start of " + row.label)
                .disabled(player.auditioning)
            }
            if !row.derived {
                TapeMenu(name:"Move " + row.title,radius:6,focusRequest:moveFocus?.id == row.id ? moveFocus?.request : nil) {
                    Button("Move to Playhead") { desk.placeChapter(row,at:point,model:model) }
                    Button("Adjust Time…") {
                        guard desk.saveName(model) else { return }
                        player.pause()
                        desk.checkingStart = nil
                        desk.chapterID = row.id
                        changing = model.take?.edits.chapters.first { $0.id == row.approval.id }
                    }
                } label: { Image(systemName:"slider.horizontal.3").frame(width:28,height:28).contentShape(Rectangle()) }
                    .disabled(!enabled || player.auditioning)
                    .help(timed ? "Move to the playhead or adjust the start time." : "Move to the playhead or adjust the start by frame.")
                Button { desk.removeChapter(row,model:model) } label: {
                    Image(systemName:"trash").frame(width:28,height:28).contentShape(Rectangle())
                }.buttonStyle(.plain).focusable(true).focused($focusedRemove,equals:row.id)
                 .tapeFocus(focusedRemove == row.id,radius:6)
                 .disabled(player.auditioning)
                 .accessibilityLabel("Remove " + row.title)
                 .help("Remove this start to merge the chapters. Undo restores it.")
            }
        }.disabled(!enabled)
         .focusedValue(\.chapterTools,true)
         .onKeyPress(keys:[.space],phases:.down) { key in
             guard key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]),
                   commands.active, enabled, desk === model.reviewDraft.desk,
                   desk.page == .chapters, model.take?.id == clip.id else { return .ignored }
             if focusedPreview == row.id, canPlay { preview(row) }
             else if focusedRemove == row.id, !player.auditioning { desk.removeChapter(row,model:model) }
             else { return .ignored }
             return .handled
         }
    }

    private func cover(_ row: ChapterChoice, end: Int, selected: Bool) -> some View {
        let session = enabled ? model.ready?.session : nil
        let label = "Go to " + row.label + ", " + Spoken.time(row.atMS,precise:true) + " through " + Spoken.time(end,precise:true)
        return Button { desk.select(row,in:model) } label: {
            ChapterPicture(desk:desk,clip:clip,session:session,time:row.atMS,end:end,single:single)
                .overlay(alignment:.topLeading) {
                    Text(String(row.number)).font(style.label.bold()).foregroundStyle(Color.white)
                        .padding(.horizontal,6).padding(.vertical,2)
                        .background(Color.black.opacity(0.82),in:RoundedRectangle(cornerRadius:4)).padding(4)
                }
        }
        .buttonStyle(.plain)
        .focused($focusedCover,equals:row.id).tapeFocus(focusedCover == row.id,radius:6)
        .accessibilityLabel(label)
        .help("Jump to " + row.label + " · " + Paper.clock(row.atMS,precise:true))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!enabled)
    }

    private func playButton(_ row: ChapterChoice) -> some View {
        func play() {
            // After activation, hand Space back to the transport for pause and resume.
            focusedPlay = nil
            desk.select(row,in:model,action:.play)
        }
        return Button(action:play) {
            HStack(spacing:4) {
                Image(systemName:"play.fill")
                if !single { Text("Play chapter") }
            }
            .font(style.label).fixedSize()
            .padding(6).background(.black.opacity(0.82),in:Capsule())
        }
        .buttonStyle(.plain)
        .focusable(true).focused($focusedPlay,equals:row.id)
        .tapeFocus(focusedPlay == row.id,radius:14)
        .focusedValue(\.chapterTools,true)
        .onKeyPress(keys:[.space,.return],phases:.down) { key in
            guard key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]),
                  commands.active, canPlay else { return .ignored }
            play()
            return .handled
        }
        .disabled(!canPlay)
        .accessibilityLabel("Play " + row.label + " from the start")
        .help("Play from the start of this chapter.")
    }

    private func card(_ row: ChapterChoice, index: Int, list: [ChapterChoice], selected: Bool) -> some View {
        let layout = single ? AnyLayout(HStackLayout(spacing:8)) : AnyLayout(VStackLayout(spacing:7))
        let end = index+1 < list.count ? list[index+1].atMS : clip.duration
        let range = Paper.clock(row.atMS,precise:true) + " – " + Paper.clock(end,precise:true)
        return VStack(alignment:.leading,spacing:5) {
            layout {
                cover(row,end:end,selected:selected)
                    .overlay(alignment:.bottomTrailing) { playButton(row).padding(4) }
                VStack(alignment:.leading,spacing:5) {
                    Text(range).font(style.code).foregroundStyle(Enamel.muted)
                        .lineLimit(1).minimumScaleFactor(0.72).help(range)
                    if model.ready?.state.canReview == true || desk.fixture {
                        ChapterName(model:model,desk:desk,rows:list,index:index,enabled:enabled,onCommit:{ focusTools(row) })
                            .frame(height:style.large ? 30 : 25).disabled(!enabled)
                    } else {
                        Text(row.title).font(style.title).textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .accessibilityLabel("Chapter \(index+1) of \(list.count), " + row.title)
                    }
                }
            }
            tools(row)
        }
        .padding(8)
        .background(selected ? Enamel.raised : Enamel.face,in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(selected ? Enamel.mint : style.edge,
                                                               lineWidth:selected ? 2 : style.stroke))
        .accessibilityElement(children:.contain)
        .id(row.id)
    }

    var body: some View {
        let list = desk.chapters(clip.edits)
        let active = desk.selectedChapter(list)
        VStack(alignment:.leading,spacing:compact ? 8 : 12) {
            if list.isEmpty && !desk.findingScenes && clip.edits.dismissed.isEmpty {
                Text(desk.analyzed ? "No chapters yet" : "Find chapter breaks").font(style.title).tapeHeading()
                Text("Start at the beginning or look for changes in the full recording. You can also export without chapters.")
                    .fixedSize(horizontal:false,vertical:true).font(style.label)
                Button("Start chapters") { desk.placeChapter(nil,at:desk.originMS,model:model) }
                    .buttonStyle(DeckButton(compact:true)).disabled(!enabled || player.auditioning)
            }
            if let error = desk.scanIssue {
                Text(error).font(style.label).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            } else if !desk.analyzed && !desk.findingScenes && !list.isEmpty && desk.checkingStart == nil {
                Text("Scan Again checks every frame for changes missed during recording.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
            if let time = desk.checkingStart {
                ChapterInspection(desk:desk,model:model,player:player,clip:clip,time:time,
                                  row:list.first(where:{ $0.atMS == time }),
                                  item:clip.edits.pending.first(where:{ $0.atMS == time }),compact:compact)
                    .id("check-\(time)")
            }
            if !clip.edits.pending.isEmpty {
                DisclosureGroup {
                    LazyVStack(alignment:.leading,spacing:8) {
                        Text("Check a hollow flag before adding it. These starts stay out of exports.")
                            .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
                        ForEach(clip.edits.pending) { item in
                            HStack {
                                Label(Paper.clock(item.atMS,precise:true),systemImage:"flag").font(style.code)
                                Spacer()
                                Button("Check start") { desk.check(item,in:model) }.buttonStyle(DeckButton(compact:true))
                            }
                            .disabled(!enabled)
                        }
                    }.padding(.top,6)
                } label: {
                    Text(Spoken.count(clip.edits.pending.count,"possible chapter")).font(style.title)
                }
            }
            if let active {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:10),count:single ? 1 : 2),spacing:10) {
                    ForEach(Array(list.enumerated()),id:\.element.id) { index,row in
                        card(row,index:index,list:list,selected:active.id == row.id)
                    }
                }
            }
        }
        .sheet(item:$changing) { value in ChapterEditor(desk:desk,model:model,clip:clip,chapter:value,playhead:point) }
    }
}

struct ChapterEditor: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    @State var chapter: ApprovedChapter
    let playhead: Int
    @FocusState private var focused: Bool
    @Environment(\.readingStyle) private var style
    @Environment(\.dismiss) private var dismiss
    private var timed: Bool { model.ready?.session?.media.clock == .sessionPTS }
    private var step: Int { timed ? 1 : 40 }
    private var maximum: Int { max(0,clip.duration-1)/step*step }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text(clip.edits.chapters.contains { $0.id == chapter.id } ? "Edit chapter" : "Name this chapter")
                .font(style.pageTitle).tapeHeading()
            VStack(alignment:.leading,spacing:5) {
                Text("Chapter title").font(style.label.bold())
                TextField("Beach, 1989",text:$chapter.title)
                    .focused($focused).textFieldStyle(.roundedBorder).accessibilityLabel("Chapter title")
            }
            VStack(alignment:.leading,spacing:9) {
                HStack(spacing:8) {
                    Text("Chapter starts at").font(style.label.weight(.semibold))
                    Text(Paper.clock(chapter.atMS,precise:true)).font(.system(size:15,weight:.semibold,design:.monospaced))
                        .foregroundStyle(Enamel.mint).monospacedDigit()
                        .accessibilityLabel(Spoken.time(chapter.atMS,precise:true))
                    Spacer(minLength:0)
                    Button("Use Playhead") { chapter.atMS = playhead }
                        .buttonStyle(DeckButton(compact:true)).disabled(chapter.atMS == playhead)
                        .help("Move chapter to "+Paper.clock(playhead,precise:true))
                }
                if maximum > 0 {
                    PositionRail(name:"Chapter start",value:chapter.atMS,limits:0...maximum,increment:step) { chapter.atMS = $0 }
                        .help(timed ? "Drag to place the chapter, or use the arrow keys to move one millisecond." :
                            "Drag to place the chapter, or use the arrow keys to move one frame.")
                    HStack {
                        Text("0:00")
                        Spacer()
                        Text(Paper.clock(clip.duration,precise:true))
                    }.font(style.code).foregroundStyle(Enamel.muted).accessibilityHidden(true)
                    HStack {
                        Button(timed ? "−1 ms" : "−1 frame") { chapter.atMS = max(0,chapter.atMS-step) }
                            .disabled(chapter.atMS == 0)
                            .accessibilityLabel(timed ? "Move chapter one millisecond earlier" : "Move chapter one frame earlier")
                        Button(timed ? "+1 ms" : "+1 frame") { chapter.atMS = min(maximum,chapter.atMS+step) }
                            .disabled(chapter.atMS >= maximum)
                            .accessibilityLabel(timed ? "Move chapter one millisecond later" : "Move chapter one frame later")
                        Spacer()
                        Text(timed ? "Source time" : "1 frame = 0.04 s").font(style.note).foregroundStyle(Enamel.muted)
                    }.buttonStyle(DeckButton(compact:true))
                }
            }.padding(13).background(Enamel.night,in:RoundedRectangle(cornerRadius:10))
            if let issue = desk.issue { DecisionNotice(desk:desk,text:issue) }
            Text(timed ? "This chapter appears in Archive and the full MKV." :
                "You can find this chapter in Archive. It appears in the reviewed MP4 and the full MKV.")
                .font(style.label).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                if let original = chapter.suggestedMS {
                    Button("Suggested Time") { chapter.atMS = original }
                }
                Spacer()
                Button("Cancel") { desk.issue = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Chapter") {
                    if desk.edit(model,{ try $0.approve(chapter,origin:desk.originMS) }) {
                        desk.focusChapter(ChapterChoice(approval:chapter).id)
                        model.player.seek(chapter.atMS)
                        dismiss()
                    }
                }.buttonStyle(DeckButton(finish:.primary,compact:true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(chapter.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width:492).background(Enamel.face).foregroundStyle(Enamel.type)
            .onAppear { focused = true }
    }
}
