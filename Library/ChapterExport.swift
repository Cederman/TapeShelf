// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct ChapterExport: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    @Environment(\.readingStyle) private var style
    @Environment(\.studioCommands) private var commands
    private struct Replacement {
        let request: MKVExport
        let existing: MKVExport.Existing
    }
    @State private var replacing: Replacement?
    @State private var present = false
    @State private var missing = false

    private func export() {
        guard desk.saveName(model), let current = model.take, current.id == clip.id,
              let session = model.ready?.session else { return }
        do {
            let request = try MKVExport(clip:current,session:session)
            if let existing = try request.existing() {
                replacing = Replacement(request:request,existing:existing)
                present = true
            } else { model.makeMKV(request,replacing:nil) }
        } catch { desk.issue = error.localizedDescription }
    }

    var body: some View {
        let origin = model.ready?.session?.segments.first?.startMS ?? clip.project?.originMS ?? 0
        let markers = try? MKVMarker.snapshot(clip.edits.chapters,origin:origin,end:clip.duration)
        let count = markers?.count ?? clip.edits.chapters.count
        let opening = count > clip.edits.chapters.count
        let title = count == 0 ? "Export MKV" : "Export MKV with " + Spoken.count(count,"chapter")
        let current = clip.lastExport?.chapters == markers
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:6) {
                Button(title,action:export)
                    .buttonStyle(DeckButton(finish:.primary,compact:true))
                    .disabled(model.fileBusy || desk.fixture || desk.findingScenes || model.ready?.state.canReview != true)
                    .help("Copy the full picture and sound to Recording.mkv. Smart Trim, clip range and MP4 settings do not apply.")
                Spacer(minLength:0)
                Button(action:commands { desk.undo(model) }) {
                    if style.large { Image(systemName:"arrow.uturn.backward") }
                    else { Label("Undo",systemImage:"arrow.uturn.backward") }
                }
                .buttonStyle(DeckButton(compact:true))
                .accessibilityLabel("Undo last trim or chapter change")
                .disabled(!desk.canUndo(clip) || (!desk.fixture && (model.fileBusy || model.ready?.state.canReview != true)))
                .help("Undo last trim or chapter change  ⌘Z")
            }.lineLimit(1).minimumScaleFactor(0.85)
            HStack(spacing:6) {
                if clip.lastExport != nil {
                    Text(missing ? "MKV unavailable" : current ? "MKV chapters up to date" : "Chapters changed since export")
                        .foregroundStyle(current && !missing ? Enamel.mint : Enamel.gold)
                    Spacer(minLength:0)
                    if !missing {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([clip.mkv]) } label: {
                            Image(systemName:"folder")
                        }.buttonStyle(.plain).accessibilityLabel("Show exported MKV in Finder").help("Show in Finder")
                    }
                } else {
                    Text("Full recording · " + Paper.clock(clip.duration-origin) + (opening ? " · Includes Opening" : ""))
                        .foregroundStyle(Enamel.muted)
                }
            }.font(style.note).fixedSize(horizontal:false,vertical:true)
            if !clip.edits.removals.isEmpty || clip.trim.trimmed {
                Text("Smart Trim cuts and saved ranges don’t apply to MKV.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
        }
        .task(id:clip.lastExport?.chapters) {
            missing = clip.lastExport != nil && !RecordingFolder.regular(clip.mkv)
        }
        .onChange(of:model.latest) { _,file in
            if file == clip.mkv { missing = false }
        }
        .alert("Replace Recording.mkv?",isPresented:$present,presenting:replacing) { choice in
            Button("Cancel",role:.cancel) {}
            Button("Replace",role:.destructive) { model.makeMKV(choice.request,replacing:choice.existing) }
        } message: { _ in
            Text("Tape Shelf will check the new movie before replacing the one in this recording folder. The capture stays intact.")
        }
    }
}
