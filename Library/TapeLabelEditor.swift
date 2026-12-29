// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct LabelRequest: Identifiable {
    enum Field { case title, summary, add, note(Int) }
    let id: UUID
    let label: TapeLabel
    let field: Field

    init(_ tape: TapeCard, _ field: Field = .title) {
        id = tape.id
        label = tape.label
        self.field = field
    }
}

// Use the same title editor on the selected shelf row and above the player.
struct TapeTitle: View {
    @ObservedObject var model: ShelfModel
    let tape: TapeCard
    let compact: Bool
    @Environment(\.readingStyle) private var style

    private var font: Font { compact ? style.label.weight(.semibold) : Paper.title(style.large ? 23 : 21) }

    var body: some View {
        if let draft = model.renaming, draft.id == tape.id {
            TapeTitleField(model:model,draft:draft,font:font)
        } else {
            Button { model.beginRename(tape.id) } label: {
                HStack(spacing:6) {
                    Text(tape.label.name).font(font).lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                    Image(systemName:"pencil").font(style.label).foregroundStyle(Enamel.mint)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(model.alternate != nil || model.busy || model.showingExport)
            .accessibilityLabel("Rename tape").accessibilityValue(tape.label.name)
            .help(tape.label.name + "\nClick to rename this tape.")
        }
    }
}

private struct TapeTitleField: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject var draft: TapeTitleDraft
    let font: Font
    @FocusState private var focused: Bool

    private func finish() {
        if model.renaming === draft && !model.saveTapeTitle() { focused = true }
    }

    var body: some View {
        HStack(spacing:5) {
            TextField("Tape title",text:$draft.text)
                .textFieldStyle(.plain).font(font).focused($focused)
                .accessibilityLabel("Tape title")
                .accessibilityHint("Return saves the title. Escape cancels.")
                .onSubmit(finish)
                .onExitCommand { model.cancelRename(draft) }
                .onAppear {
                    // Let AppKit move focus off the button before selecting
                    // its replacement. A single click selects the whole title.
                    DispatchQueue.main.async {
                        if model.renaming === draft { focused = true }
                    }
                }
                .onChange(of:focused) { was,now in if was && !now { finish() } }
                .padding(.horizontal,5).padding(.vertical,1)
                .frame(minWidth:72)
                .background(Paper.sheet,in:RoundedRectangle(cornerRadius:5))
                .overlay(RoundedRectangle(cornerRadius:5).stroke(Sleeve.teal,lineWidth:1))
            Button(action:finish) { Image(systemName:"checkmark.circle.fill").foregroundStyle(Enamel.mint) }
                .buttonStyle(.plain).accessibilityLabel("Save tape title").help("Save title  ↩   Cancel  Esc")
        }
    }
}

struct TapeDescription: View {
    let tape: TapeCard
    @Binding var expanded: Bool
    let edit: (LabelRequest.Field) -> Void
    @Environment(\.readingStyle) private var style

    var body: some View {
        let label = tape.label, notes = label.noteEntries
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Button { edit(.summary) } label: {
                    HStack(spacing:5) {
                        Text("Description").font(style.title)
                        Image(systemName:"pencil").font(style.note).foregroundStyle(Enamel.mint)
                    }
                }
                .buttonStyle(.plain).accessibilityLabel("Edit tape description")
                .help("Edit the description and notes for this cassette")
                Spacer(minLength:4)
                Button { edit(.add) } label: {
                    Label("Add Note",systemImage:"plus")
                }
                .buttonStyle(PaperKey(compact:true)).fixedSize()
                .accessibilityLabel("Add tape note").help("Copy a line from the cassette or sleeve")
            }
            if !label.about.isEmpty {
                Button { edit(.summary) } label: {
                    Text(label.about).multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(.plain).font(style.label).help("Edit tape description")
            }
            ForEach(notes.indices.prefix(expanded ? notes.count : 3),id:\.self) { i in
                Button { edit(.note(i)) } label: {
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        Text(String(i+1)).monospacedDigit().foregroundStyle(Enamel.mint)
                        Text(notes[i]).lineLimit(expanded ? nil : 3).multilineTextAlignment(.leading)
                            .fixedSize(horizontal:false,vertical:true)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }.font(style.label).padding(8)
                        .background(Paper.sheet,in:RoundedRectangle(cornerRadius:7))
                }
                .buttonStyle(.plain).help("Edit tape note \(i+1)")
                .accessibilityLabel("Edit tape note \(i+1)").accessibilityValue(notes[i])
            }
            if notes.count > 3 || notes.contains(where:{ $0.split(separator:"\n").count > 3 || $0.count > 85 }) {
                Button(expanded ? "Show fewer notes" : "Show all notes (\(notes.count))") { expanded.toggle() }
                    .buttonStyle(.plain).font(style.label).foregroundStyle(Enamel.mint)
            }
        }
    }
}

struct LabelSheet: View {
    private struct Note: Identifiable {
        let id = UUID()
        var text: String
    }
    private enum Field: Hashable { case title, summary, note(UUID) }

    @ObservedObject var model: ShelfModel
    let request: LabelRequest
    @State private var label: TapeLabel
    @State private var notes: [Note]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readingStyle) private var style
    @State private var fault: String?
    @FocusState private var field: Field?
    @State private var removing: Note?

    init(model: ShelfModel, request: LabelRequest) {
        self.model = model
        self.request = request
        _label = State(initialValue:request.label)
        var entries = request.label.noteEntries.map { Note(text:$0) }
        if case .add = request.field { entries.append(Note(text:"")) }
        _notes = State(initialValue:entries)
    }

    private func add() {
        if let empty = notes.last, empty.text.isEmpty { field = .note(empty.id); return }
        let note = Note(text:"")
        notes.append(note)
        field = .note(note.id)
    }

    private func save() {
        var next = label
        next.name = next.name.trimmingCharacters(in:.whitespacesAndNewlines)
        next.filmed = next.filmed.trimmingCharacters(in:.whitespacesAndNewlines)
        next.noteEntries = notes.map(\.text).filter { !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
        if model.saveLabel(next,for:request.id,replacing:request.label) { dismiss() }
        else { fault = model.notice ?? "Couldn’t save the tape label." }
    }

    private var details: some View {
        VStack(alignment:.leading,spacing:10) {
            TextField("Title",text:$label.name).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Tape title").focused($field,equals:.title)
            HStack {
                Picker("Cassette",selection:$label.format) {
                    ForEach(TapeSize.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Sleeve",selection:$label.ink) {
                    ForEach(TapeInk.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                Circle().fill(label.ink.paint).frame(width:17,height:17).accessibilityHidden(true)
            }
            HStack {
                Text("Filmed").font(style.label.weight(.semibold))
                TextField("Year, YYYY-MM or YYYY-MM-DD",text:$label.filmed).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Date filmed").help("Leave blank if unknown. Each clip keeps its capture date.")
            }
            Divider()
            HStack {
                Text("Description").font(style.title)
                Spacer()
                Button(action:add) { Label("Add Note",systemImage:"plus") }
                    .buttonStyle(PaperKey(compact:true)).help("Add another note to this tape")
            }
            TextField("Short description of the tape",text:$label.about,axis:.vertical)
                .lineLimit(1...3).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Tape description").focused($field,equals:.summary)
        }
    }

    private var noteList: some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment:.leading,spacing:9) {
                    if notes.isEmpty {
                        Button(action:add) {
                            Label("Add a note from the cassette or sleeve",systemImage:"note.text.badge.plus")
                                .font(style.label).foregroundStyle(Enamel.muted)
                                .frame(maxWidth:.infinity,minHeight:65)
                                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(Sleeve.muted.opacity(0.5),
                                    style:StrokeStyle(lineWidth:1,dash:[4,3])))
                        }.buttonStyle(.plain)
                    }
                    let numbers = Dictionary(uniqueKeysWithValues:notes.enumerated().map { ($1.id,$0+1) })
                    ForEach($notes) { $note in
                        let id = note.id
                        let number = numbers[id] ?? 1
                        HStack(alignment:.top,spacing:9) {
                            Text(String(number)).font(style.label.monospacedDigit()).foregroundStyle(Enamel.mint)
                                .frame(minWidth:16).padding(.top,6)
                            TextEditor(text:$note.text)
                                .font(style.body).scrollContentBackground(.hidden).frame(height:58).padding(5)
                                .background(Paper.sheet,in:RoundedRectangle(cornerRadius:6))
                                .overlay(RoundedRectangle(cornerRadius:6)
                                    .strokeBorder(field == .note(id) ? Sleeve.teal : Sleeve.muted.opacity(0.55)))
                                .focused($field,equals:.note(id))
                                .accessibilityLabel("Tape note \(number)")
                            Button {
                                if note.text.isEmpty { notes.removeAll { $0.id == id } }
                                else { removing = note }
                            } label: { Image(systemName:"minus.circle").font(.title3) }
                            .buttonStyle(.plain).padding(.top,5)
                            .accessibilityLabel("Remove tape note \(number)").help("Remove note \(number)")
                        }.id(id)
                    }
                }.padding(.trailing,10).padding(.vertical,2)
            }
            .frame(height:notes.isEmpty ? 72 : 166)
            .onChange(of:field) { _,focus in
                if case let .note(id) = focus { reader.scrollTo(id,anchor:.center) }
            }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                TapeStripes(height:18)
                Text("Tape label").font(Paper.title(23)).tapeHeading()
                Spacer()
                Text(String(request.id.uuidString.prefix(6))).font(style.code)
            }
            details
            noteList
            if let fault { Text(fault).font(style.label).foregroundStyle(Sleeve.red).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Text("Saved in Archive for this tape.").font(style.note).foregroundStyle(Sleeve.muted)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Label",action:save).buttonStyle(DeckButton(finish:.primary,compact:true))
                    .keyboardShortcut(.defaultAction).disabled(model.busy)
            }
        }
        .frame(width:454,alignment:.leading).padding(20).background(Paper.base).foregroundStyle(Sleeve.ink)
        .onAppear {
            switch request.field {
            case .title: field = .title
            case .summary: field = .summary
            case .add: if let note = notes.last { field = .note(note.id) }
            case .note(let i): if notes.indices.contains(i) { field = .note(notes[i].id) }
            }
        }
        .alert(item:$removing) { note in
            Alert(title:Text("Remove this note?"),message:Text("Save the label to apply this change."),
                  primaryButton:.destructive(Text("Remove Note")) { notes.removeAll { $0.id == note.id } },
                  secondaryButton:.cancel())
        }
    }
}
