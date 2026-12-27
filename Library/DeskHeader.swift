// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct DeskHeader: View {
    @Environment(\.studioCommands) private var commands
    @ObservedObject var model: ShelfModel
    @ObservedObject var draft: ReviewDraft
    @ObservedObject var desk: ReviewDesk
    let standalone: Bool
    var back: () -> Void
    var label: () -> Void
    @Environment(\.readingStyle) private var style
    @State private var showStorage = false

    private var name: String {
        let title = model.current?.label.name ?? "Tape"
        return model.alternate?.location == .copy ? "Copy · " + title : title
    }
    private var storageRate: Int64? {
        guard let entry = model.ready, let footprint = entry.footprint, footprint.complete,
              let bytes = footprint.bytes, let ms = entry.session?.verifiedMS, ms > 0 else { return nil }
        return Int64(exactly:(Double(bytes)*60_000/Double(ms)).rounded())
    }
    private var limit: String? { model.ready?.session?.media.playbackLimit }
    private var disabled: Bool {
        limit != nil || model.showingExport || draft.changing || model.take == nil ||
          (!desk.fixture && (model.fileBusy || model.ready?.state.canReview != true))
    }
    private var reviewed: Bool { desk.fixture || desk.page != .notes || model.take?.edits.custom == true }
    private var rangeOnly: Bool { !reviewed && model.take?.trim.trimmed == true }
    private func export(reviewed: Bool) {
        guard desk.saveName(model), let clip = model.take, !disabled else { return }
        model.player.pause()
        draft.movie = MovieChoices(sources:[clip],reviewed:reviewed)
    }

    private func storage(_ tape: TapeCard) -> some View {
        let total = model.footprint(for:tape)
        return Button { showStorage.toggle() } label: {
            Label(total.bytes == nil ? "Size unavailable" : total.shortSize,systemImage:"internaldrive")
                .font(style.note.monospacedDigit()).foregroundStyle(Enamel.muted)
                .lineLimit(1).minimumScaleFactor(0.82)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tape storage")
        .accessibilityValue(total.sizeDescription)
        .accessibilityHint("Show storage details")
        .help(total.sizeDescription + ". Show storage details.")
        .popover(isPresented:$showStorage,arrowEdge:.bottom) {
            VStack(alignment:.leading,spacing:9) {
                Text("Tape storage").font(style.title).tapeHeading()
                LabeledContent("Recording files",value:total.shortSize)
                    .accessibilityValue(total.sizeDescription)
                if tape.takes.count > 1, let clip = model.take {
                    let size = model.entries[clip.id]?.footprint
                    LabeledContent("Selected clip",value:size?.shortSize ?? "—")
                        .accessibilityValue(size?.sizeDescription ?? "Recording size unavailable")
                }
                if let rate = storageRate {
                    LabeledContent("Measured per minute",value:StorageText.perMinute(rate))
                        .help("Average for the selected recording. New tapes can compress differently.")
                }
                if let entry = model.ready, entry.copy != nil {
                    LabeledContent("Exported MP4",value:entry.viewingCopyBytes.map(StorageText.size) ?? "—")
                        .help("Stored separately from the recording files.")
                }
                Text(total.bytes == nil ? "Refresh Archive when the recording drive is available." :
                    total.complete ? "This total covers the recording parts and their logs. Exports are separate. The drive may report different disk usage." :
                    "This total covers the files Archive could read. Refresh after reconnecting a drive or finishing a recording.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
            .font(style.label).monospacedDigit().foregroundStyle(Enamel.type)
            .frame(width:286,alignment:.leading).padding(16).background(Enamel.face)
        }
    }

    var body: some View {
        HStack(spacing:10) {
            Button(action:commands { if !model.screen.airPickerOpen { back() } }) {
                Image(systemName:"chevron.left").font(.body.weight(.semibold)).frame(width:13)
            }.keyboardShortcut(.cancelAction).buttonStyle(DeckButton(compact:true))
                .disabled(draft.changing)
                .help(draft.changing ? "Save or cancel the range first." : "Back to the selected tape  Esc")
                .accessibilityLabel("Back to Archive")
            VStack(alignment:.leading,spacing:1) {
                Text(name).font(Paper.title(style.large ? 23 : 21)).tapeHeading()
                    .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle).help(name)
                if let tape = model.current { storage(tape) }
            }
            Spacer(minLength:0)
            PaperChoices(name:"Review tools",options:ReviewPage.allCases,selection:$desk.page,shortcuts:true)
                .fixedSize(horizontal:true,vertical:false).disabled(model.take == nil || draft.changing)
            Menu {
                Button("Edit Tape Label…",action:commands(label)).keyboardShortcut("i",modifiers:.command).disabled(model.busy || model.alternate != nil)
                Button("Capture Again…") { model.capture(again:true) }.disabled(!model.canPlanRecording)
                if standalone { Button("Show Viewfinder") { model.live() } }
                Divider()
                if let clip = model.take {
                    Button("Export a Range…") { export(reviewed:false) }
                        .disabled(disabled || desk.fixture)
                    Button("Show Recording Folder") { NSWorkspace.shared.activateFileViewerSelecting([clip.recordingFolder]) }
                        .disabled((model.ready?.state == .missing && model.alternate == nil) || desk.fixture)
                    Button("Locate Recording…") { model.locate(clip) }.disabled(model.fileBusy || desk.fixture || draft.changing)
                }
            } label: { Image(systemName:"ellipsis.circle").font(.title3).frame(width:24,height:28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More tape actions").help("Show Recording Folder, locate a recording or export a range")
            Button {
                guard commands.active else { return }
                export(reviewed:reviewed)
            } label: { Text(rangeOnly ? "Export Range…" : "Export MP4…") }
                .buttonStyle(DeckButton(finish:.primary,compact:true))
                .accessibilityLabel(rangeOnly ? "Export range as MP4" : "Review MP4 export").keyboardShortcut("e",modifiers:.command)
                .disabled(disabled).help(limit ?? (reviewed ? "Review the full recording with Smart Trim cuts and chapters  ⌘E" :
                    "Choose the range to export as MP4  ⌘E"))
                .fixedSize()
        }
        .foregroundStyle(Enamel.type).padding(.horizontal,Enamel.gutter).padding(.vertical,11)
        .background(LinearGradient(colors:[Enamel.face,Enamel.night],startPoint:.leading,endPoint:.trailing))
    }
}
