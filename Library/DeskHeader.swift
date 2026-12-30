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
    var remove: (TapeCard) -> Void
    @Environment(\.readingStyle) private var style

    private var name: String {
        let title = model.current?.label.name ?? "Tape"
        return model.alternate?.location == .copy ? "Copy · " + title : title
    }
    private var storageRate: Int64? {
        guard let entry = model.ready, let footprint = entry.footprint, footprint.complete,
              let bytes = footprint.bytes, let ms = entry.session?.verifiedMS, ms > 0 else { return nil }
        return Int64(exactly:(Double(bytes)*60_000/Double(ms)).rounded())
    }
    private var disabled: Bool {
        model.showingExport || draft.changing || desk.findingScenes || desk.popoverOpen ||
          desk.trimDrag.preview != nil || model.take == nil ||
          (!desk.fixture && !model.canReviewOriginal)
    }
    private func export() {
        guard desk.saveName(model), let clip = model.take, !disabled else { return }
        model.player.pause()
        let scope: ExportScope = model.ready?.session?.media.playbackLimit != nil ? .full : .edited
        draft.movie = MovieChoices(sources:[clip],scope:scope)
    }

    private func storage(_ tape: TapeCard) -> some View {
        let total = model.footprint(for:tape)
        return Button { desk.showStorage.toggle() } label: {
            Label(total.bytes == nil ? "Size unavailable" : total.shortSize,systemImage:"internaldrive")
                .font(style.note.monospacedDigit()).foregroundStyle(Enamel.muted)
                .lineLimit(1).minimumScaleFactor(0.82)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tape storage")
        .accessibilityValue(total.sizeDescription)
        .accessibilityHint("Show storage details")
        .help(total.sizeDescription + ". Show storage details.")
        .popover(isPresented:$desk.showStorage,arrowEdge:.bottom) {
            VStack(alignment:.leading,spacing:9) {
                HStack {
                    Text("Tape storage").font(style.title).tapeHeading()
                    Spacer()
                    Button("Done") { desk.showStorage = false }
                        .controlSize(.small).keyboardShortcut(.cancelAction)
                }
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
                Text("Exclude skips footage in edited playback and the edited MP4. To remove it from this recording, choose Delete Excluded Parts above the timeline.")
                    .font(style.label).fixedSize(horizontal:false,vertical:true)
                Text(total.bytes == nil ? "Refresh Archive when the recording drive is available." :
                    total.complete ? "This total covers the recording and its logs. Exports are separate. The drive may report different disk usage." :
                    "This total covers the files Archive could read. Refresh after reconnecting a drive or finishing a recording.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
            .font(style.label).monospacedDigit().foregroundStyle(Enamel.type)
            .frame(width:286,alignment:.leading).padding(16).background(Enamel.face)
        }
    }

    var body: some View {
        HStack(spacing:10) {
            Button(action:commands {
                if desk.showStorage { desk.showStorage = false; return }
                if desk.showTV { desk.showTV = false; return }
                if !model.screen.airPickerOpen && !desk.finishTrim(model,commit:false) { back() }
            }) {
                Image(systemName:"chevron.left").font(.body.weight(.semibold)).frame(width:13)
            }.keyboardShortcut(desk.popoverOpen || model.renaming != nil ? nil : .cancelAction).buttonStyle(DeckButton(compact:true))
                .disabled(draft.changing)
                .help(draft.changing ? "Save or cancel the range first." : "Back to the selected tape  Esc")
                .accessibilityLabel("Back to Archive")
            VStack(alignment:.leading,spacing:1) {
                if let tape = model.current, model.alternate == nil {
                    TapeTitle(model:model,tape:tape,compact:false).id(tape.id)
                } else {
                    Text(name).font(Paper.title(style.large ? 23 : 21)).tapeHeading()
                        .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle).help(name)
                }
                if let tape = model.current { storage(tape) }
            }
            Spacer(minLength:0)
            PaperChoices(name:"Review tools",options:ReviewPage.allCases,selection:$desk.page,shortcuts:true)
                .fixedSize(horizontal:true,vertical:false).disabled(model.take == nil || draft.changing)
            Menu {
                Button("Edit Tape Label…",action:commands(label)).disabled(model.busy || model.alternate != nil)
                Button("Capture Again…") { model.capture(again:true) }.disabled(!model.canPlanRecording)
                if standalone { Button("Show Viewfinder") { model.live() } }
                Divider()
                if let clip = model.take {
                    Button("Show Recording Folder") { NSWorkspace.shared.activateFileViewerSelecting([clip.recordingFolder]) }
                        .disabled((model.ready?.state == .missing && model.alternate == nil) || desk.fixture)
                    Button("Locate Recording…") { model.locate(clip) }.disabled(model.fileBusy || desk.fixture || draft.changing)
                    if let movie = model.recordingMKV {
                        Button("Show Recording MKV") { NSWorkspace.shared.activateFileViewerSelecting([movie]) }
                            .disabled(desk.fixture || model.fileBusy)
                    }
                    if clip.portable, model.alternate == nil, model.recordingMKV == nil || model.needsChapterUpdate {
                        Button(model.consolidationAction,action:commands { model.reviewConsolidation() })
                            .disabled(!model.canConsolidate())
                    }
                }
                if let tape = model.current, model.alternate == nil {
                    Divider()
                    Button("Remove from Archive…",role:.destructive) { remove(tape) }
                        .disabled(!model.canRemove(tape))
                }
            } label: { Image(systemName:"ellipsis.circle").font(.title3).frame(width:24,height:28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More tape actions").help("Edit the tape label, find its files or consolidate the recording")
                .background {
                    // Keep the shortcut live before the menu is first opened.
                    Button("",action:commands(label)).keyboardShortcut("i",modifiers:.command)
                        .disabled(model.busy || model.alternate != nil)
                        .frame(width:1,height:1).opacity(0).accessibilityHidden(true)
                }
            Button("Export…",action:commands(export))
                .buttonStyle(DeckButton(finish:.primary,compact:true))
                .keyboardShortcut("e",modifiers:.command)
                .disabled(disabled).help("Review an edited MP4, an excerpt or a full lossless MKV  ⌘E")
                .fixedSize()
        }
        .foregroundStyle(Enamel.type).padding(.horizontal,Enamel.gutter).padding(.vertical,11)
        .background(LinearGradient(colors:[Enamel.face,Enamel.night],startPoint:.leading,endPoint:.trailing))
    }
}
