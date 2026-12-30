// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct ChapterExportStatus: View {
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    @Environment(\.readingStyle) private var style
    @State private var missing = false

    var body: some View {
        let origin = model.ready?.session?.segments.first?.startMS ?? clip.project?.originMS ?? 0
        let markers = try? MKVMarker.snapshot(clip.edits.chapters,origin:origin,end:clip.duration)
        let master = model.ready?.session?.master
        let url = master == nil ? clip.mkv : clip.folder.appendingPathComponent(RecordingMaster.filename)
        let unavailable = missing || (master != nil && model.recordingMKV == nil)
        let current = (master?.chapters ?? clip.lastExport?.chapters) == markers
        let detail = master == nil ? (current ? "MKV chapters up to date" : "Chapters changed since export") :
            (current ? "Recording MKV up to date" : "Recording MKV has earlier chapters")
        HStack(spacing:6) {
            Text(unavailable ? "MKV unavailable" : detail)
                .foregroundStyle(current && !unavailable ? Enamel.mint : Enamel.gold)
                .fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            if !unavailable {
                if master != nil && !current {
                    Button("Update…") { model.reviewConsolidation() }.disabled(!model.canConsolidate())
                        .accessibilityLabel("Update chapters in the recording MKV")
                }
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Image(systemName:"folder")
                }.buttonStyle(.plain).accessibilityLabel(master == nil ? "Show exported MKV in Finder" : "Show recording MKV in Finder").help("Show in Finder")
                    .disabled(model.reviewDraft.desk.fixture)
            }
        }.font(style.note)
        .task(id:url) {
            guard !model.reviewDraft.desk.fixture else { return }
            missing = !RecordingFolder.regular(url)
        }
        .onChange(of:model.latest) { _,file in
            if file == url { missing = false }
        }
    }
}
