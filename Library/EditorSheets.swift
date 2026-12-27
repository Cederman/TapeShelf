// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

struct LabelSheet: View {
    @ObservedObject var model: ShelfModel
    let id: UUID
    @State var label: TapeLabel
    @Environment(\.dismiss) var dismiss
    @State private var fault: String?
    @FocusState private var naming: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                TapeStripes(height:18)
                Text("Tape label").font(Paper.title(23)).tapeHeading()
                Spacer()
                Text(String(id.uuidString.prefix(6))).font(.system(.body,design:.monospaced))
            }
            TextField("Title",text:$label.name).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Tape title").focused($naming)
                .onAppear { naming = true }
            HStack {
                Picker("Cassette",selection:$label.format) {
                    ForEach(TapeSize.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Sleeve",selection:$label.ink) {
                    ForEach(TapeInk.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Circle().fill(label.ink.paint).frame(width:17).accessibilityHidden(true)
            }
            Text("Filmed").font(.headline)
            TextField("Year, YYYY-MM or YYYY-MM-DD",text:$label.filmed).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Date filmed").accessibilityHint("Enter the year, year and month, or full date. Leave blank if unknown.")
            Text("Leave the filming date blank if you don’t know it. Each clip keeps its capture date.").foregroundStyle(Sleeve.muted).font(.callout)
            Text("Description").font(.headline)
            TextField("Places, people, events…",text:$label.about,axis:.vertical).lineLimit(1...3).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Tape description")
            Text("Notes").font(.headline)
            TextEditor(text:$label.notes).frame(height:78).scrollContentBackground(.hidden).padding(5)
                .background(Paper.sheet,in:RoundedRectangle(cornerRadius:5))
                .overlay(RoundedRectangle(cornerRadius:5).stroke(Sleeve.muted,lineWidth:0.8)).accessibilityLabel("Tape notes")
            if let fault { Text(fault).foregroundStyle(Sleeve.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Text("Master files stay unchanged.").font(.callout).foregroundStyle(Sleeve.muted)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Label") {
                    label.name = label.name.trimmingCharacters(in:.whitespacesAndNewlines)
                    label.filmed = label.filmed.trimmingCharacters(in:.whitespacesAndNewlines)
                    if model.change({ book in
                        try label.validate()
                        guard let idx = book.tapes.firstIndex(where:{ $0.id == id }) else { throw ArchiveError("Missing tape.") }
                        book.tapes[idx].label = label
                    }) { dismiss() } else { fault = model.notice }
                }.buttonStyle(DeckButton(finish:.primary,compact:true)).keyboardShortcut(.defaultAction)
            }
        }.frame(width:449,alignment:.leading).padding(23).background(Paper.base).foregroundStyle(Sleeve.ink)
    }
}

struct LocationSheet: View {
    @ObservedObject var model: ShelfModel
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text("Recording locations").font(Paper.title(22))
            Text("Archive checks these locations for folders whose names start with “VHS ”. It checks one level deep. Stop Scanning skips the location in future scans and keeps its clips on the shelf.").fixedSize(horizontal:false,vertical:true)
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    Label(model.movies.path,systemImage:"film").font(.headline)
                    ForEach(model.index.roots.filter { $0 != model.movies.path },id:\.self) { root in
                        HStack {
                            Text(root).lineLimit(2).truncationMode(.middle).help(root)
                            Spacer()
                            Button("Stop Scanning") { model.change { $0.roots.removeAll { $0 == root } } }.disabled(model.busy)
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:137)
            Text("Back up Shelf.json for tape labels, clip order, locations and older edits. New recordings keep notes and edits in their .tapeshelf project.")
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(Sleeve.muted)
            HStack {
                Button("Show Shelf File") { NSWorkspace.shared.activateFileViewerSelecting([CatalogStore.personal.index]) }.disabled(model.index.tapes.isEmpty)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.frame(width:460).padding(23).background(Paper.base).foregroundStyle(Sleeve.ink)
    }
}

struct RangeEditor: View {
    let duration: Int
    @Binding var trim: ClipRange
    @Environment(\.readingStyle) private var style

    private func endpoint(_ name: String, _ amount: Int, limits: ClosedRange<Int>, change: @escaping (Int) -> Void) -> some View {
        let value = Binding(get:{Double(amount)},set:{change(max(limits.lowerBound,min(limits.upperBound,Int($0.rounded()))))})
        let time = min(duration,amount)
        let text = Spoken.time(time,precise:true)
        return HStack(spacing:7) {
            Text(name).font(style.label.weight(.semibold)).frame(width:30,alignment:.leading).accessibilityHidden(true)
            PositionRail(name:name+" point",value:amount,limits:limits,set:change)
                .accessibilityValue(text)
            Text(Paper.time(time)).font(style.code).fixedSize().accessibilityHidden(true)
            Stepper(name+" point by one PAL frame",value:value,
                    in:Double(limits.lowerBound)...Double(limits.upperBound),step:40)
                .labelsHidden().accessibilityLabel(name+" point by one PAL frame").accessibilityValue(text)
                .help("Move the "+name.lowercased()+" point by one PAL frame, 40 milliseconds.")
        }
        .disabled(limits.lowerBound == limits.upperBound)
    }

    var body: some View {
        let span = max(40,((duration+39)/40)*40)
        let first = min(span-40,max(0,trim.start/40*40))
        let last = min(span,max(first+40,((trim.end ?? duration)+39)/40*40))
        VStack(spacing:8) {
            endpoint("In",first,limits:0...(last-40)) { trim.start = $0 }
            endpoint("Out",last,limits:(first+40)...span) { trim.end = $0 >= duration ? nil : $0 }
        }
    }
}
struct MovieChoices: Identifiable {
    let id = UUID()
    let sources: [TakeLink]
    var highlight: ClipRange?
    var reviewed = false
    var heading: String {
        if highlight != nil { return "Clip highlight" }
        return sources.count == 1 ? "Export range" : "Combined movie"
    }
    var omittedEdits: String? {
        guard !reviewed else { return nil }
        let cuts = sources.contains { !$0.edits.removals.isEmpty }
        let chapters = sources.contains { !$0.edits.chapters.isEmpty }
        guard cuts || chapters else { return nil }
        let edits = cuts && chapters ? "Smart Trim cuts and chapters" : cuts ? "Smart Trim cuts" : "chapters"
        let route = sources.count == 1 ? "export from" : "export each clip separately from"
        return "This MP4 leaves out \(edits). To include them, \(route) \(cuts ? "Smart Trim" : "Chapters")."
    }
}

struct MovieSheet: View {
    @ObservedObject var model: ShelfModel
    let choice: MovieChoices
    @State private var options = ReviewOptions()
    @State private var ranks = [TakeLink]()
    private var limit: String? { ranks.compactMap { model.entry(for:$0)?.session?.media.playbackLimit }.first }
    @State private var edits = true
    @State private var selection = ClipRange()
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Label(choice.heading,systemImage:"film.stack").font(Paper.title(21))
                Spacer()
                Text("MP4  ·  50p").font(.headline).foregroundStyle(Sleeve.teal)
            }
            if ranks.count > 1 {
                Text("The movie joins the clips in this order without pauses. Tape Shelf has no record of the gaps between them on the tape.")
                    .fixedSize(horizontal:false,vertical:true)
                ScrollView {
                    VStack(alignment:.leading,spacing:5) {
                        ForEach(Array(ranks.enumerated()),id:\.element.id) { n,r in
                            HStack {
                                Text("\(n+1)").monospacedDigit().frame(minWidth:20)
                                VStack(alignment:.leading) {
                                    Text(r.title).lineLimit(1).help(r.title)
                                    Text(String(r.id.uuidString.prefix(8))+"  ·  "+r.created.formatted(date:.abbreviated,time:.shortened))
                                        .font(.caption).foregroundStyle(Sleeve.muted)
                                }
                                Spacer()
                                Text(Paper.length(edits ? (r.trim.end ?? r.duration)-r.trim.start : r.duration)).monospacedDigit()
                                Button { if n > 0 { ranks.swapAt(n,n-1) } } label: { Image(systemName:"arrow.up") }
                                    .disabled(n==0).accessibilityLabel("Move clip \(n+1) earlier")
                                Button { if n+1 < ranks.count { ranks.swapAt(n,n+1) } } label: { Image(systemName:"arrow.down") }
                                    .disabled(n+1==ranks.count).accessibilityLabel("Move clip \(n+1) later")
                            }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:min(128,CGFloat(ranks.count)*43))
                Toggle("Use the saved in and out points",isOn:$edits)
            } else if let one = ranks.first {
                Text(one.title).font(.headline).lineLimit(1).help(one.title)
                RangeEditor(duration:one.duration,trim:$selection)
                HStack {
                    Text("Only the export uses the selected range.").font(.callout).foregroundStyle(Sleeve.muted)
                    Spacer()
                    Button("Full Clip") { selection = ClipRange() }
                }
            }
            if let message = choice.omittedEdits {
                Label(message,systemImage:"info.circle")
                    .font(.callout).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            HStack {
                Picker("Picture",selection:$options.shape) {
                    ForEach(ReviewOptions.Shape.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Motion",selection:$options.field) {
                    ForEach(ReviewOptions.Field.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
            }
            Picker("Sound",selection:$options.audio) {
                ForEach(ReviewOptions.Audio.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Gaps",selection:$options.gaps) {
                ForEach(ReviewOptions.Gaps.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            Text(options.gaps == .maintain ? "Black replaces missing picture and silence replaces missing sound. The other track keeps playing." : "The export skips any 40 ms interval missing picture or sound, including the other track for that interval.")
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(options.gaps == .maintain ? Sleeve.muted : Sleeve.red)
            Divider()
            HStack {
                Text(options.destination?.path ?? "Choose a destination").lineLimit(2).truncationMode(.middle)
                Spacer()
                Button("Change…") {
                    if let root = model.screen.chooseFolder("Save an MP4 and timing notes together",prompt:"Choose",initial:options.destination,create:true) {
                        options.destination = root
                    }
                }
            }
            Text(limit ?? "The export creates a new file and keeps the masters intact.")
                .font(.callout).foregroundStyle(Sleeve.muted).fixedSize(horizontal:false,vertical:true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Export MP4") {
                    var jobs = model.options(for:ranks,useEdits:edits)
                    if jobs.count == 1 { jobs[0].range = selection }
                    guard !jobs.isEmpty, jobs.count == ranks.count else { model.notice = "Locate all selected clips first."; dismiss(); return }
                    dismiss()
                    model.makeMovie(jobs,options:options)
                }.disabled(limit != nil || model.fileBusy || ranks.isEmpty || options.destination == nil)
                    .buttonStyle(DeckButton(finish:.primary,compact:true))
            }
        }.padding(22).frame(width:500).background(Paper.base).foregroundStyle(Sleeve.ink)
        .onAppear {
            ranks = choice.sources
            options.destination = choice.sources.count == 1 ? choice.sources.first?.exports : model.movies
            options.shape = model.screen.wide ? .wide : .standard
            selection = choice.highlight ?? choice.sources.first?.trim ?? ClipRange()
        }
    }
}

struct ProjectNotes: View {
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let notes: String
    @State private var draft = ""
    @State private var editing = false
    @State private var problem: String?
    @FocusState private var focused: Bool
    @Environment(\.readingStyle) private var style

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("Recording notes").font(style.title).tapeHeading()
                Spacer()
                Button(notes.isEmpty ? "Add…" : "Edit…") {
                    draft = notes
                    problem = nil
                    editing = true
                }
                .buttonStyle(PaperKey(compact:true))
                .disabled(model.fileBusy || model.ready?.state.canReview != true)
                .accessibilityLabel("Edit recording notes")
            }
            if !notes.isEmpty {
                Text(notes).font(style.label).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
        }
        .sheet(isPresented:$editing) {
            VStack(alignment:.leading,spacing:12) {
                Text("Recording notes").font(style.pageTitle).tapeHeading()
                Text("These notes stay in the project when you export a movie.").font(style.label)
                TextEditor(text:$draft).font(style.body).focused($focused)
                    .accessibilityLabel("Recording notes").frame(height:150)
                if let problem { Text(problem).foregroundStyle(Enamel.gold) }
                HStack {
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Save Notes") {
                        if model.changeRecording(clip.id,{ $0.project?.notes = draft }) { editing = false }
                        else { problem = model.notice }
                    }.keyboardShortcut(.defaultAction).disabled(draft.count > 32_000)
                }
            }.padding(20).frame(width:460).onAppear { focused = true }
        }
    }
}
