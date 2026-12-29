// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

extension TakeLink {
    var savedFolderPath: String {
        (recordingFolder.path as NSString).abbreviatingWithTildeInPath
    }
}

extension RecordingFootprint {
    var shortSize: String {
        guard let bytes else { return "—" }
        return (complete ? "" : "≥ ") + StorageText.size(bytes)
    }
    var sizeDescription: String {
        guard let bytes else { return "Recording size unavailable" }
        return (complete ? "" : "At least ") + StorageText.size(bytes) + " of recording files"
    }
}

struct TapeBadge: View {
    let state: TakeState
    var small = false
    var symbol: String {
        switch state {
        case .ready: return "checkmark.circle"
        case .missing: return "questionmark.folder"
        case .review: return "flag"
        case .busy: return "clock"
        case .unfinished: return "wrench.and.screwdriver"
        default: return "exclamationmark.triangle"
        }
    }
    var ink: Color {
        switch state {
        case .busy: return Enamel.muted
        case .ready: return Enamel.mint
        case .missing,.review,.changed: return Enamel.gold
        case .unfinished,.incomplete: return Enamel.flame
        }
    }
    var body: some View {
        HStack(spacing:4) {
            Image(systemName:symbol)
            if !small { Text(state.rawValue).lineLimit(1) }
        }.font(.callout.weight(.medium)).fixedSize()
        .foregroundStyle(ink)
        .accessibilityElement(children:.ignore).accessibilityLabel(state.rawValue)
        .accessibilityAddTraits(.isStaticText).accessibilityHint(state.explanation).help(state.explanation)
    }
}

struct ArchiveView: View {
    @Environment(\.studioCommands) private var commands
    @ObservedObject var model: ShelfModel
    @Environment(\.studio) private var studio
    @State private var edit: LabelRequest?
    @State private var removing: TapeCard?
    @State private var justRemoved: UUID?
    @State private var showRemoved = false
    @State private var locations = false
    @State private var confirmRecovery = false
    // The field and a tape share one responder. Clearing a separate field
    // binding can otherwise undo the move to a newly mounted tape.
    private enum Control: Hashable { case search, tape(UUID) }
    @FocusState private var control: Control?
    private var searching: Bool { control == .search }
    private var focused: UUID? {
        if case .tape(let id) = control { return id }
        return nil
    }
    @Environment(\.readingStyle) private var style
    @State private var resumeFocus: UUID?
    @State private var placedSelection = false
    @State private var rowIdentity = false
    @State private var position = ScrollPosition()

    @Environment(\.accessibilityReduceMotion) private var reduced
    private func returnToShelf() {
        guard model.inReview, !model.showingExport, !model.reviewDraft.changing,
              edit == nil, removing == nil, !locations, !confirmRecovery, model.reviewDraft.desk.saveName(model) else { return }
        resumeFocus = model.index.selected
        model.back()
    }

    private func badge(_ tape: TapeCard) -> TakeState {
        let states = tape.takes.map { model.entries[$0.id]?.state ?? .missing }
        for state in [TakeState.changed,.incomplete,.unfinished,.missing,.busy,.review] where states.contains(state) { return state }
        return states.isEmpty ? .missing : .ready
    }

    private func editLabel(_ field: LabelRequest.Field, for id: UUID? = nil) {
        guard !model.busy, model.alternate == nil, model.reviewDraft.desk.saveName(model),
              let tape = model.index.tapes.first(where:{ $0.id == (id ?? model.index.selected) }) else { return }
        model.player.pause()
        edit = LabelRequest(tape,field)
    }

    private func askToRemove(_ tape: TapeCard) {
        guard model.canRemove(tape), model.reviewDraft.desk.saveName(model),
              let current = model.index.tapes.first(where:{ $0.id == tape.id }) else { return }
        model.player.pause()
        removing = current
    }

    private var reviewHeader: some View {
        DeskHeader(model:model,draft:model.reviewDraft,desk:model.reviewDraft.desk,
                   standalone:studio == nil,back:returnToShelf,label:{ editLabel(.title) },remove:askToRemove)
    }
    private var filters: some View {
        HStack(spacing:10) {
            HStack(spacing:5) {
                Button(action:commands { control = .search }) { Image(systemName:"magnifyingglass").foregroundStyle(Sleeve.muted) }
                    .buttonStyle(.plain).keyboardShortcut("f",modifiers:.command)
                    .help("Find tapes, moments and chapters  ⌘F").accessibilityLabel("Find tapes, moments and chapters")
                TextField("Search Archive",text:$model.search)
                .textFieldStyle(.plain).focused($control,equals:.search).focusEffectDisabled().accessibilityLabel("Search tapes, moments and chapters")
                    .help("Find tapes, moments and chapters  ⌘F")
                    .accessibilityHint("Press Return to focus the first match.")
                    .onSubmit { focusFirstMatch() }
                    .onKeyPress(.downArrow) {
                        guard searching, !model.visible.isEmpty else { return .ignored }
                        focusFirstMatch()
                        return .handled
                    }
                    .onExitCommand { model.search = ""; control = nil }
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(.horizontal,8).frame(minWidth:105,maxWidth:285,minHeight:style.large ? 35 : 33)
                .background(Enamel.night,in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(searching ? Enamel.gold : style.edge,lineWidth:searching ? 2 : style.stroke))
            TapeMenu(name:"Filter tapes",value:model.filter.rawValue) {
                Picker("Show",selection:$model.filter) {
                    ForEach(ShelfFilter.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
            } label: {
                ToolMenuLabel(name:model.filter.rawValue,width:style.large ? 144 : 130)
            }
            TapeMenu(name:"Sort or group tapes") {
                Picker("Sort",selection:$model.index.sort) {
                    ForEach(ShelfSort.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Divider()
                Toggle("Group by decade",isOn:$model.index.groupEras)
            } label: { ToolMenuLabel(symbol:"arrow.up.arrow.down") }
                .help(model.index.sort.rawValue)
            Spacer(minLength:0)
            PaperChoices(name:"Archive layout",options:ShelfStyle.allCases,selection:$model.index.style,shortcuts:true)
        }.padding(.horizontal,20).padding(.vertical,11).disabled(model.loading)
            .background(Paper.sheet)
    }

    private func catalogRow(_ tape: TapeCard, status: TakeState, footprint: RecordingFootprint, width: CGFloat) -> some View {
        let noun = tape.takes.count == 1 ? "clip" : "clips"
        let identifier = "\(tape.label.format.rawValue)  ·  \(tape.code)  ·  \(tape.takes.count) \(noun)"
        return HStack(spacing:11) {
            RoundedRectangle(cornerRadius:2).fill(tape.label.ink.paint).frame(width:6,height:38)
            VStack(alignment:.leading,spacing:4) {
                Text(tape.label.name).font(style.title).lineLimit(1).truncationMode(.middle)
                Text(width > (style.large ? 940 : 820) ? identifier : footprint.shortSize + "  ·  " + identifier)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(Sleeve.muted).font(style.code)
            }
            Spacer(minLength:4)
            if width > (style.large ? 940 : 820) {
                if tape.marks > 0 { Label(String(tape.marks),systemImage:"star.fill").foregroundStyle(Sleeve.muted) }
                Text(tape.last == .distantPast ? "—" : tape.last.formatted(date:.abbreviated,time:.omitted))
                    .frame(width:121,alignment:.leading).foregroundStyle(Sleeve.muted)
            }
            Text(tape.label.filmed.isEmpty ? "Undated" : tape.label.filmed).frame(width:94,alignment:.leading)
            Text(Paper.length(tape.length)).frame(width:78,alignment:.trailing).monospacedDigit()
            if width > (style.large ? 940 : 820) {
                Text(footprint.shortSize).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(width:style.large ? 104 : 86,alignment:.trailing)
                    .foregroundStyle(Sleeve.muted).monospacedDigit()
            }
            TapeBadge(state:status).frame(width:136,alignment:.leading)
            Image(systemName:selected(tape) ? "checkmark.circle.fill" : "chevron.right")
                .foregroundStyle(selected(tape) ? Sleeve.teal : Sleeve.muted).frame(width:16)
        }.font(style.label).padding(.horizontal,12).padding(.vertical,9)
        .background(selected(tape) ? Enamel.mint.opacity(0.11) : Paper.sheet)
        .overlay(alignment:.bottom) { Rectangle().fill(style.strong ? Sleeve.muted : Paper.kraft).frame(height:1) }
    }

    private func selected(_ tape: TapeCard) -> Bool { tape.id == (focused ?? model.index.selected) }
    private var footerTape: TapeCard? {
        let visible = model.visible
        if !model.search.isEmpty && visible.count == 1 { return visible.first }
        guard let id = focused ?? model.index.selected else { return nil }
        return visible.first { $0.id == id }
    }
    private func focusTape(_ tape: TapeCard, edge: Edge? = nil) {
        guard commands.active, !model.busy, !model.inReview else { return }
        model.select(tape,show:false)
        control = .tape(tape.id)
        if let edge {
            position.scrollTo(edge:edge)
            resumeFocus = tape.id
        } else {
            resumeFocus = nil
        }
    }

    private func focusFirstMatch() {
        guard let tape = model.visible.first else { return }
        // Selection might already be the first tape, so waiting for a
        // selection change can leave the focus ring outside the viewport.
        focusTape(tape,edge:.top)
    }

    private func reveal(_ id: UUID, in layout: ShelfNavigation, with reader: ScrollViewProxy, anchor: UnitPoint? = nil) {
        if id == layout.ids.first { position.scrollTo(edge:.top) }
        else if id == layout.ids.last { position.scrollTo(edge:.bottom) }
        else { reader.scrollTo(id,anchor:anchor) }
    }

    private func move(_ key: KeyPress, _ tape: TapeCard, _ layout: ShelfNavigation) -> KeyPress.Result {
        guard !searching, model.renaming == nil, !model.busy, edit == nil, removing == nil, !showRemoved, !locations, !confirmRecovery,
              key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else { return .ignored }
        if key.key == .return { model.openResult(tape); return .handled }
        let direction: ShelfNavigation.Direction
        switch key.key {
        case .leftArrow: direction = .left
        case .rightArrow: direction = .right
        case .upArrow: direction = .up
        case .downArrow: direction = .down
        case .home: direction = .first
        case .end: direction = .last
        default: return .ignored
        }
        guard let target = layout.target(from:tape.id,direction),
              let next = model.index.tapes.first(where:{ $0.id == target }) else { return .ignored }
        focusTape(next,edge:key.key == .home ? .top : key.key == .end ? .bottom : nil)
        return .handled
    }
    @ViewBuilder private func tapeArt(_ tape: TapeCard, width: CGFloat, state: TakeState, selected: Bool, footprint: RecordingFootprint) -> some View {
                switch model.index.style {
                case .shelf:
                    TapeSpine(tape:tape,selected:selected)
                        .overlay(alignment:.top) {
                            HStack(spacing:1) {
                                if selected {
                                    Image(systemName:"arrowtriangle.down.fill").font(.body)
                                        .foregroundStyle(Sleeve.teal)
                                }
                                if state != .ready {
                                    TapeBadge(state:state,small:true).padding(4).background(Paper.sheet,in:Circle())
                                }
                            }.frame(height:22).offset(y:-20)
                        }
                case .grid:
                    VStack(alignment:.leading,spacing:8) {
                        TapeFace(tape:tape)
                        Text(tape.label.name).font(style.title).lineLimit(1)
                        HStack(spacing:4) {
                            let showLocation = state == .missing && tape.takes.count == 1
                            TapeBadge(state:state,small:!showLocation)
                            if !showLocation {
                                Text(Spoken.count(tape.takes.count,"clip")).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            Spacer(minLength:0)
                            Text(Paper.length(tape.length))
                                .lineLimit(1).minimumScaleFactor(0.8)
                            if !showLocation {
                                Text(footprint.shortSize).lineLimit(1).minimumScaleFactor(0.8)
                                    .layoutPriority(1)
                            }
                        }.foregroundStyle(Sleeve.muted).font(style.label).monospacedDigit()
                    }.padding(7).background(Paper.sheet.opacity(selected ? 1 : 0))
                case .list:
                    catalogRow(tape,status:state,footprint:footprint,width:width)
                }
    }

    private func tapeButton(_ tape: TapeCard, width: CGFloat, layout: ShelfNavigation) -> some View {
        let state = badge(tape)
        let selected = selected(tape)
        let title = [tape.label.name,tape.label.format.rawValue,tape.code].joined(separator:", ")
        let clips = tape.takes.count == 1 ? "1 clip" : "\(tape.takes.count) clips"
        let stars = tape.marks == 1 ? "1 moment" : "\(tape.marks) moments"
        let duration = tape.length == 0 ? "Duration unknown" : Spoken.time(tape.length)
        let year = tape.label.filmed.isEmpty ? "Undated" : "Filmed \(tape.label.filmed)"
        let footprint = model.footprint(for:tape)
        let hit = model.results.positions[tape.id]
        let reading = "\(year), \(state.rawValue), \(clips), \(duration), \(stars). " + footprint.sizeDescription
        let hint = [tape.label.name,tape.code,state.rawValue].joined(separator:" · ") + "\n" +
            footprint.sizeDescription + ". " + state.explanation
        let keys: Set<KeyEquivalent> = [.leftArrow,.rightArrow,.upArrow,.downArrow,.return,.home,.end]
        let basic = Button { model.openResult(tape) } label: {
            tapeArt(tape,width:width,state:state,selected:selected,footprint:footprint).contentShape(Rectangle())
                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(selected && model.index.style == .grid && !FocusCues.visible(focused == tape.id) ? Sleeve.teal : .clear,lineWidth:style.stroke))
                .overlay(alignment:.topTrailing) {
                    if selected && model.index.style == .grid {
                        Image(systemName:"checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(Sleeve.teal,Enamel.night).font(.title2).offset(x:3,y:-5)
                    }
                }
                .accessibilityHidden(true)
        }.buttonStyle(TapeSlot(presentation:model.index.style,selected:selected))
            .id(tape.id).focusable(true)
            .focused($control,equals:.tape(tape.id)).tapeFocus(focused == tape.id,radius:6)
            .help(hit?.hint ?? hint)
            .accessibilityLabel(Text(title))
            .accessibilityAddTraits(selected ? [.isButton,.isSelected] : .isButton)
            .accessibilityValue(Text(reading))
            .accessibilityHint(hit?.hint ?? (state == .missing ? state.explanation : "Open recording details"))
        return basic.onKeyPress(keys:keys) { key in
                move(key,tape,layout)
            }
            .onDeleteCommand {
                guard focused == tape.id, model.renaming == nil, edit == nil, removing == nil, !showRemoved,
                      !locations, !confirmRecovery else { return }
                askToRemove(tape)
            }
            // A lazy button can be absent until the scroll completes. Let
            // the destination request focus as soon as it actually exists.
            .onChange(of:resumeFocus == tape.id,initial:true) { _,pending in
                guard pending else { return }
                let id = tape.id
                DispatchQueue.main.async {
                    guard resumeFocus == id else { return }
                    resumeFocus = nil
                    if commands.active, !searching, !model.inReview, model.index.selected == id {
                        control = .tape(id)
                    }
                }
            }
            .contextMenu {
                Button(hit?.action ?? "Review") { model.openResult(tape) }
                Button("Edit Tape Label…") { editLabel(.title,for:tape.id) }.disabled(model.busy)
                Button("Capture Again…") {
                    guard model.canPlanRecording else { return }
                    model.select(tape,show:false)
                    if model.current?.id == tape.id { model.capture(again:true) }
                }.disabled(!model.canPlanRecording)
                Divider()
                Button("Remove from Archive…",role:.destructive) { askToRemove(tape) }
                    .disabled(!model.canRemove(tape))
            }
    }

    @ViewBuilder private func group(_ tapes: [TapeCard], layout: ShelfNavigation, columns: Int, width: CGFloat) -> some View {
        switch model.index.style {
        case .shelf:
            let rows = max(1,(tapes.count+columns-1)/columns)
            ForEach(0..<rows,id:\.self) { row in
                VStack(spacing:0) {
                    HStack(alignment:.bottom,spacing:2) {
                        ForEach(Array(tapes.dropFirst(row*columns).prefix(columns))) { tape in
                            tapeButton(tape,width:width,layout:layout)
                        }
                        if row == rows-1 && tapes.count%columns != 0 {
                            Button { model.capture(again:false) } label: {
                                VStack(spacing:12) {
                                    Image(systemName:"plus").font(.title2)
                                    Text("New").font(.caption.weight(.medium))
                                }.frame(width:45,height:217)
                                    .overlay(RoundedRectangle(cornerRadius:4).stroke(Sleeve.muted,style:StrokeStyle(lineWidth:1,dash:[4,4])))
                            }.buttonStyle(.plain).disabled(!model.canPlanRecording)
                                .foregroundStyle(Sleeve.muted).padding(.horizontal,4).padding(.bottom,4)
                                .accessibilityLabel("Record a new tape")
                        }
                        Spacer(minLength:0)
                    }.padding(.horizontal,14).padding(.top,32).frame(minHeight:240,alignment:.bottom)
                    BirchEdge().offset(y:-3)
                }.background(ShelfBacking())
                    .clipShape(RoundedRectangle(cornerRadius:8))
                    .shadow(color:Paper.shade.opacity(0.13),radius:3,x:0,y:3)
            }
        case .grid:
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:14),count:columns),spacing:16) {
                ForEach(tapes) { tape in tapeButton(tape,width:width,layout:layout) }
            }
        case .list:
            VStack(spacing:0) {
                HStack(spacing:11) {
                    Text("Label").frame(maxWidth:.infinity,alignment:.leading)
                    if width > (style.large ? 940 : 820) { Text("Captured").frame(width:121,alignment:.leading) }
                    Text("Filmed").frame(width:94,alignment:.leading)
                    Text("Time").frame(width:78,alignment:.trailing)
                    if width > (style.large ? 940 : 820) {
                        Text("Size").frame(width:style.large ? 104 : 86,alignment:.trailing)
                    }
                    Text("Status").frame(width:136,alignment:.leading)
                    Color.clear.frame(width:16,height:1)
                }.font(style.note.weight(.semibold)).foregroundStyle(Sleeve.muted)
                    .padding(.horizontal,12).frame(height:style.large ? 34 : 29).background(Paper.recess)
                LazyVStack(spacing:0) {
                    ForEach(tapes) { tape in tapeButton(tape,width:width,layout:layout) }
                }
            }.clipShape(RoundedRectangle(cornerRadius:6))
        }
    }

    private func empty(_ width: CGFloat) -> some View {
        VStack {
            Spacer(minLength:12)
            if model.index.tapes.isEmpty {
                HStack(spacing:width < 790 ? 24 : 45) {
                    SleeveArrival()
                    VStack(alignment:.leading,spacing:12) {
                        if model.index.removed.isEmpty {
                            Text("A place for your tapes").font(Paper.title(width < 790 ? 25 : 30)).tapeHeading()
                            Text("Start a recording or add an existing folder. You can group several captures under one tape label.")
                                .foregroundStyle(Sleeve.muted).frame(maxWidth:355,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                        } else {
                            Text("No tapes in Archive").font(Paper.title(width < 790 ? 25 : 30)).tapeHeading()
                            Button("Removed Tapes…") { showRemoved = true }.buttonStyle(PaperKey())
                        }
                        HStack(spacing:10) {
                            Button("Add Recording…") { model.importFolder(collection:false) }.buttonStyle(PaperKey())
                            Button("Record a Tape…") { model.capture(again:false) }.buttonStyle(ActionKey(ink:Sleeve.red))
                                .disabled(!model.canPlanRecording)
                        }.disabled(model.fileBusy).padding(.top,4)
                    }
                }.padding(.horizontal,22).padding(.vertical,24)
                .background(Paper.sheet,in:RoundedRectangle(cornerRadius:18))
                .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(Paper.kraft))
                .shadow(color:Paper.shade.opacity(0.12),radius:8,y:4)
            } else {
                Image(systemName:"magnifyingglass").font(.largeTitle).accessibilityHidden(true)
                Text("No matching tapes").font(Paper.title(23)).tapeHeading()
                Button("Show All Tapes") { model.search = ""; model.filter = .all }
                    .buttonStyle(PaperKey()).padding(.top,9)
            }
            Spacer(minLength:12)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private var collection: some View {
        let results = model.results
        let visible = results.cards
        let grouped = results.sections
        return GeometryReader { geo in
            if model.loading && visible.isEmpty {
                ProgressView("Opening your archive…").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if visible.isEmpty { empty(geo.size.width) }
            else {
                let width = geo.size.width - 52
                let unit: CGFloat = style.large ? 66 : 56
                let cell: CGFloat = style.large ? 216 : 191
                let columns = max(1,model.index.style == .shelf ? Int((width-28)/unit) : model.index.style == .grid ? Int((width+14)/cell) : 1)
                let layout = results.layout(columns:columns)
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:15) {
                            ForEach(grouped.keys.sorted(),id:\.self) { title in
                                if !title.isEmpty { Text(title).font(Paper.title(19)).tapeHeading().padding(.top,3) }
                                group(grouped[title] ?? [],layout:layout,columns:columns,width:width)
                            }
                        }.id(rowIdentity).padding(.horizontal,20).padding(.vertical,14)
                    }
                    .scrollPosition($position)
                    .onChange(of:focused ?? model.index.selected) { _,id in
                        if let id, !searching, resumeFocus == nil { reveal(id,in:layout,with:reader) }
                    }
                    .onChange(of:focused) { _,id in
                        if let id, !searching { studio?.priorTape = id }
                    }
                    .onChange(of:model.index.style) { _,_ in
                        // Keep the first screen cheap. After scrolling, old
                        // rows can leave a blank list or handle arrow keys
                        // with the previous layout's column count.
                        if position.isPositionedByUser || position.edge == .bottom ||
                           (focused ?? model.index.selected) != layout.ids.first {
                            rowIdentity.toggle()
                        }
                        if !searching, let focused { resumeFocus = focused }
                    }
                    .onChange(of:columns) { _,_ in
                        if let id = focused ?? model.index.selected, !searching { reveal(id,in:layout,with:reader,anchor:.center) }
                    }
                    .onChange(of:layout.ids) { _,ids in
                        guard !searching else { return }
                        if let id = model.index.selected, ids.contains(id) { reveal(id,in:layout,with:reader,anchor:.center) }
                        else { position.scrollTo(edge:.top) }
                    }
                    .onAppear {
                        guard !placedSelection else { return }
                        placedSelection = true
                        guard !searching, resumeFocus == nil, let id = model.index.selected, layout.ids.contains(id) else { return }
                        reveal(id,in:layout,with:reader,anchor:.center)
                    }
                    .onChange(of:resumeFocus, initial:true) { _,target in
                        guard let id = target else { return }
                        guard !searching, !model.inReview, layout.ids.contains(id) else { resumeFocus = nil; return }
                        reveal(id,in:layout,with:reader,anchor:.center)
                    }
                }
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let cover = h < 570 ? 96.0 : min(162,max(110,h*0.18))
            Group {
                if let page = model.exportPage, !page.minimized {
                    ArchiveExportView(model:model,page:page)
                        .id(ObjectIdentifier(page.job))
                } else {
                    archive(coverHeight:cover)
                }
            }
                .onChange(of:model.search) { _,_ in
                    resumeFocus = nil
                    position.scrollTo(edge:.top)
                }
                .onAppear {
                    if !model.inReview, let id = studio?.priorTape, model.visible.contains(where:{ $0.id == id }) {
                        resumeFocus = id
                    }
                }
        }
    }
    private func archive(coverHeight: CGFloat) -> some View {
        VStack(spacing:0) {
            if model.inReview { reviewHeader }
            else {
                ArchiveMasthead(model:model,locations:$locations,showRemoved:$showRemoved,height:coverHeight)
                if !model.index.tapes.isEmpty { filters }
            }
            Divider()
            if let page = model.exportPage {
                HStack(spacing:12) {
                    if let outcome = page.outcome {
                        Text(outcome.stopped ?? "Export complete").font(style.title)
                        Text(page.title).font(style.label).lineLimit(1).truncationMode(.middle).help(page.title)
                        Spacer(minLength:0)
                        Button("Show Summary") { model.showExport(page.job) }
                        Button("Done") { model.returnToReview(page.job) }
                    } else {
                        ExportStatus(job:page.job)
                        Button("Show Export") { model.showExport(page.job) }
                    }
                }
                .buttonStyle(PaperKey(compact:true))
                .padding(.horizontal,20).padding(.vertical,10).background(Paper.recess)
            }
            if let progress = model.progress, model.exportPage == nil || model.exportPage?.outcome != nil {
                Group {
                    if let job = model.screen.exportJob {
                        ExportStatus(job:job)
                    } else {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(progress)
                            Spacer()
                        }
                    }
                }.padding(.horizontal,20).padding(.vertical,10).background(Paper.recess)
            } else if let text = model.notice {
                HStack {
                    Image(systemName:"exclamationmark.circle").foregroundStyle(Sleeve.red)
                    Text(text).lineLimit(3).help(text)
                    Spacer()
                    if model.previousIndex != nil {
                        Button("Show Files") { model.revealIndex() }
                        Button("Restore Index…") { confirmRecovery = true }.disabled(model.fileBusy)
                    } else { Button("Dismiss") { model.notice = nil } }
                }.padding(.horizontal,20).padding(.vertical,9).background(Paper.recess)
            } else if model.exportPage == nil, let url = model.latest {
                MovieReceipt(file:url) { model.latest = nil }
                    .padding(.horizontal,18).padding(.vertical,8).background(Paper.recess)
            }
            if !model.inReview, let id = justRemoved, let card = model.index.removed.first(where:{ $0.id == id }) {
                HStack(spacing:10) {
                    Text("Removed “\(card.label.name)” from Archive").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:4)
                    Button("Undo") {
                        if model.restoreToArchive(id) { justRemoved = nil; resumeFocus = id }
                    }.buttonStyle(PaperKey(compact:true)).disabled(!model.canManageTapes)
                        .accessibilityLabel("Undo removal")
                    Button { justRemoved = nil } label: { Image(systemName:"xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss removal notice")
                }.font(style.label).padding(.horizontal,20).padding(.vertical,8).background(Paper.recess)
            }
            if model.inReview, let tape = model.current {
                TapeReview(model:model,tape:tape,player:model.player,editLabel:{ editLabel($0) },remove:askToRemove)
            } else { collection }
            if !model.inReview && !model.index.tapes.isEmpty {
                Divider()
                HStack(spacing:10) {
                    if model.loading { ProgressView().controlSize(.mini) }
                    if let tape = footerTape {
                        let isSelected = selected(tape)
                        // With multiple clips, let the user choose the missing one in Review.
                        let missing = tape.takes.count == 1 ? tape.takes.first(where: { model.entries[$0.id]?.state == .missing }) : nil
                        let hit = model.results.positions[tape.id]
                        Image(systemName:isSelected ? "checkmark.circle.fill" : "hand.point.up.left")
                            .foregroundStyle(Sleeve.teal).accessibilityHidden(true)
                        VStack(alignment:.leading,spacing:2) {
                            TapeTitle(model:model,tape:tape,compact:true)
                                .foregroundStyle(Sleeve.ink).id(tape.id)
                            if let missing {
                                let path = missing.savedFolderPath
                                Label(path,systemImage:"folder").font(style.note)
                                    .lineLimit(1).truncationMode(.middle).help("Last location\n" + path)
                                    .accessibilityLabel("Last location, " + path)
                            } else if let hit {
                                Label(Paper.time(hit.time) + "  ·  " + hit.name,systemImage:hit.isMoment ? "star.fill" : "bookmark.fill")
                                    .font(style.note.monospacedDigit()).foregroundStyle(Sleeve.teal)
                                    .lineLimit(1).help(hit.hint).accessibilityLabel(hit.hint)
                            } else {
                                let footprint = model.footprint(for:tape)
                                Text([footprint.bytes == nil ? "Size unavailable" : footprint.shortSize,
                                      tape.label.format.rawValue, tape.code, tape.label.filmed.isEmpty ? "Undated" : tape.label.filmed,
                                      Spoken.count(tape.takes.count,"clip"),Paper.length(tape.length)].joined(separator:"   ·   "))
                                    .font(style.note.monospacedDigit()).lineLimit(1)
                                    .help(footprint.sizeDescription)
                            }
                        }
                        Spacer(minLength:0)
                        if let missing, !searching {
                            Button("Locate Recording…") { model.locate(missing) }
                                .buttonStyle(PaperKey(compact:true,emphasized:true)).disabled(model.fileBusy)
                                .fixedSize().help("Choose the folder for " + tape.label.name + ". Tape Shelf checks the files before reconnecting.")
                        } else { TapeBadge(state:badge(tape)) }
                        if !searching {
                            Button("Remove…") { askToRemove(tape) }
                                .buttonStyle(PaperKey(compact:true)).fixedSize()
                                .disabled(!model.canRemove(tape))
                                .accessibilityLabel("Remove from Archive…")
                                .help("Remove this tape from Archive and keep the recording files")
                        }
                        if (isSelected && !searching) || (hit != nil && model.visible.count == 1) {
                            Button { model.openResult(tape) } label: {
                                HStack(spacing:6) {
                                    Text(hit?.action ?? (missing == nil ? "Review" : "Details"))
                                    if isSelected && !searching { Image(systemName:"return").imageScale(.small) }
                                }
                            }.buttonStyle(PaperKey(compact:true,emphasized:missing == nil)).disabled(model.busy)
                                .fixedSize().help(hit?.hint ?? "Press Return to open the focused tape.")
                        }
                    } else {
                        Text(model.visible.count == 1 ? "1 tape" : "\(model.visible.count) tapes")
                        Spacer(minLength:0)
                        if !model.transferring { Text("On this Mac and connected drives").lineLimit(1) }
                    }
                    if model.transferring && studio == nil { Label("Capture active",systemImage:"record.circle").foregroundStyle(Sleeve.red) }
                }.foregroundStyle(Sleeve.muted).font(style.label).padding(.horizontal,20)
                 .frame(height:style.large ? 59 : 53)
                 .background(Paper.sheet)
            }
        }.background(Paper.base).foregroundStyle(Sleeve.ink).environment(\.colorScheme,.dark)
            .sheet(item:$edit) { request in
                LabelSheet(model:model,request:request)
            }.sheet(isPresented:$locations) { LocationSheet(model:model) }
            .sheet(item:$removing) { tape in
                RemoveTapeSheet(model:model,tape:tape) {
                    control = nil
                    resumeFocus = nil
                    justRemoved = tape.id
                }
            }
            .sheet(isPresented:$showRemoved) {
                RemovedTapesSheet(model:model) { id in
                    justRemoved = nil
                    resumeFocus = id
                }
            }
            .sheet(item:$model.trimReview,onDismiss:model.trimDismissed) { review in
                TrimReviewSheet(model:model,review:review)
            }
            .alert("Restore the previous shelf index?",isPresented:$confirmRecovery) {
                Button("Cancel",role:.cancel) {}
                Button("Restore Index") { model.restoreIndex() }
            } message: {
                Text("The previous index may be missing recent label or trim changes. Tape Shelf keeps both index files. Your recordings stay intact.")
            }
    }
}
