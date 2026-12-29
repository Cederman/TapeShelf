// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct RemoveTapeSheet: View {
    @ObservedObject var model: ShelfModel
    let tape: TapeCard
    let removed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readingStyle) private var style
    @State private var fault: String?

    private var clips: String {
        let count = tape.takes.count
        let missing = tape.takes.filter { model.entries[$0.id]?.state == .missing }.count
        if count == 0 { return "This tape has no clips." }
        if missing == count {
            return count == 1 ? "The recording folder is missing. You can remove this tape without locating it." :
                "All \(count) recording folders are missing. You can remove this tape without locating them."
        }
        let text = count == 1 ? "This removes the tape and its clip from Archive." :
            "This removes the whole tape and all \(count) clips from Archive."
        return missing == 0 ? text : text + " \(missing) of \(count) clips can’t be located."
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Remove from Archive?").font(style.pageTitle).tapeHeading()
            VStack(alignment:.leading,spacing:4) {
                Text(tape.label.name).font(style.title).lineLimit(3).truncationMode(.middle)
                Text([tape.label.format.rawValue,tape.code,Spoken.count(tape.takes.count,"clip")].joined(separator:"   ·   "))
                    .font(style.code).foregroundStyle(Enamel.muted)
            }
            .padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(Paper.sheet,in:RoundedRectangle(cornerRadius:8))
            Text(clips).fixedSize(horizontal:false,vertical:true)
            Text("Recording files and exports stay on disk. This frees no space. You can restore the tape and its notes from Add → Removed Tapes.")
                .fixedSize(horizontal:false,vertical:true).foregroundStyle(Enamel.muted)
            if let fault { Text(fault).foregroundStyle(Enamel.flame).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(DeckButton(compact:true))
                Button("Remove from Archive",role:.destructive) {
                    if model.removeFromArchive(tape) { removed(); dismiss() }
                    else { fault = model.notice ?? "Finish any other work and try again." }
                }
                .disabled(!model.canRemove(tape))
                .buttonStyle(DeckButton(finish:.destructive,compact:true))
            }
        }
        .frame(width:420,alignment:.leading).padding(22).background(Paper.base).foregroundStyle(Enamel.type)
    }
}

struct RemovedTapesSheet: View {
    @ObservedObject var model: ShelfModel
    let restored: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readingStyle) private var style
    @State private var fault: String?

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Removed Tapes").font(style.pageTitle).tapeHeading()
            Text("Restore a tape with its label, notes and clip locations. You can reconnect a missing drive later.")
                .font(style.label).fixedSize(horizontal:false,vertical:true).foregroundStyle(Enamel.muted)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:6) {
                    ForEach(model.index.removed) { tape in
                        HStack(spacing:12) {
                            RoundedRectangle(cornerRadius:2).fill(tape.label.ink.paint).frame(width:5)
                            VStack(alignment:.leading,spacing:3) {
                                Text(tape.label.name).font(style.title).lineLimit(2).truncationMode(.middle)
                                Text([tape.label.format.rawValue,tape.code,Spoken.count(tape.takes.count,"clip")].joined(separator:"  ·  "))
                                    .font(style.code).foregroundStyle(Enamel.muted)
                            }
                            Spacer(minLength:0)
                            Button("Restore") {
                                if model.restoreToArchive(tape.id) { restored(tape.id); dismiss() }
                                else { fault = model.notice ?? "Finish any other work and try again." }
                            }.buttonStyle(PaperKey(compact:true)).disabled(!model.canManageTapes)
                                .accessibilityLabel("Restore " + tape.label.name + ", " + tape.code)
                        }
                        .padding(10).background(Paper.sheet,in:RoundedRectangle(cornerRadius:8))
                    }
                }
            }.frame(height:240)
            if let fault { Text(fault).foregroundStyle(Enamel.flame).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(DeckButton(compact:true))
            }
        }
        .frame(width:455,alignment:.leading).padding(22).background(Paper.base).foregroundStyle(Enamel.type)
    }
}
