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
        let current = clip.lastExport?.chapters == markers
        HStack(spacing:6) {
            Text(missing ? "MKV unavailable" : current ? "MKV chapters up to date" : "Chapters changed since export")
                .foregroundStyle(current && !missing ? Enamel.mint : Enamel.gold)
                .fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            if !missing {
                Button { NSWorkspace.shared.activateFileViewerSelecting([clip.mkv]) } label: {
                    Image(systemName:"folder")
                }.buttonStyle(.plain).accessibilityLabel("Show exported MKV in Finder").help("Show in Finder")
                    .disabled(model.reviewDraft.desk.fixture)
            }
        }.font(style.note)
        .task(id:clip.mkv) {
            guard !model.reviewDraft.desk.fixture else { return }
            missing = !RecordingFolder.regular(clip.mkv)
        }
        .onChange(of:model.latest) { _,file in
            if file == clip.mkv { missing = false }
        }
    }
}
