// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

@MainActor final class TrimReview: ObservableObject, Identifiable {
    enum Operation { case trim, consolidate, update }
    enum Phase {
        case checking
        case ready(PermanentTrim)
        case storage(Consolidation)
        case stored(URL)
        case working(ReviewJob,Int)
        case failed(String)
        case cancelled
        case finished(Int,Int64,String?)
    }
    let id = UUID()
    let operation: Operation
    @Published var progress = MovieProgress()
    let title: String
    let subtitle: String?
    @Published var phase = Phase.checking
    @Published var status = "Checking the original recording…"
    @Published var part = 0
    @Published var canCancel = true

    init(title: String, clip: TakeLink, multipleClips: Bool, operation: Operation = .trim) {
        self.operation = operation
        self.title = title
        subtitle = multipleClips ? "Only this clip · " + clip.recordingFolder.lastPathComponent : nil
    }
    var working: Bool {
        if case .working = phase { return true }
        return false
    }
    func report(_ value: PermanentTrim.Progress) {
        guard working, canCancel || value.committing else { return }
        if value.committing { canCancel = false }
        if let n = value.part { part = n }
        status = value.message
    }
    func cancel() {
        guard case let .working(job,_) = phase, canCancel else { return }
        job.cancel()
        canCancel = false
        if job.progress.cancelling { status = "Cancelling and removing temporary files…" }
    }
}

private struct TrimStrip: View {
    let timeline: PermanentTimeline
    var body: some View {
        Canvas { context,size in
            let scale = size.width/CGFloat(timeline.map.sourceLength)
            context.fill(Path(CGRect(origin:.zero,size:size)),with:.color(Enamel.mint))
            // Use the same diagonal lines as the editor. Keep even a
            // single-frame exclusion visible on a multi-hour recording.
            var start = 0
            for i in timeline.cuts.indices {
                let cut = timeline.cuts[i]
                if i == 0 || timeline.cuts[i-1].endMS != cut.startMS { start = cut.startMS }
                if i+1 < timeline.cuts.count, timeline.cuts[i+1].startMS == cut.endMS { continue }
                let x = min(size.width-2,CGFloat(start)*scale)
                let end = max(x+2,CGFloat(cut.endMS)*scale)
                let rect = Path(CGRect(x:x,y:0,width:end-x,height:size.height))
                var section = context
                section.clip(to:rect)
                section.fill(rect,with:.color(Enamel.night))
                section.fill(rect,with:.color(Enamel.flame.opacity(0.23)))
                var hatch = Path()
                for point in stride(from:x-size.height,through:end,by:7) {
                    hatch.move(to:CGPoint(x:point,y:size.height))
                    hatch.addLine(to:CGPoint(x:point+size.height,y:0))
                }
                section.stroke(hatch,with:.color(Enamel.flame),lineWidth:1.75)
            }
        }
        .frame(height:18).clipShape(RoundedRectangle(cornerRadius:4)).accessibilityHidden(true)
    }
}

struct TrimReviewSheet: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject var review: TrimReview
    @Environment(\.readingStyle) private var style
    @State private var details = false
    @FocusState private var cancelFocused: Bool

    private func time(_ ms: Int) -> String { Paper.clock(ms,precise:true) }

    private func heading(_ text: String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(text).font(style.pageTitle).tapeHeading()
            Text(review.title).font(style.title).lineLimit(2).truncationMode(.middle)
            if let clip = review.subtitle {
                Text(clip).font(style.label).lineLimit(2).truncationMode(.middle).foregroundStyle(Enamel.muted)
            }
        }
    }

    private func close(_ title: String) -> some View {
        Button(title) { if !review.working { model.trimReview = nil } }
            .keyboardShortcut(.cancelAction).focused($cancelFocused)
            .buttonStyle(DeckButton(compact:true))
    }

    private func range(_ cut: ReviewedCut) -> String {
        time(cut.startMS) + " – " + time(cut.endMS)
    }

    private func outcome(_ plan: PermanentTrim) -> String {
        let saved = plan.original.edits.chapters.count
        let opening = plan.original.edits.chapterList(origin:0).count > saved
        let bookmarks = Set(plan.original.moments.map(\.id) + plan.session.moments.map(\.id)).count
        var items = [String]()
        if saved > 0 { items.append(Spoken.count(saved,"saved chapter")) }
        if opening && plan.timeline.map.spans[0].source.lowerBound == 0 { items.append("the opening") }
        if bookmarks > 0 { items.append(Spoken.count(bookmarks,"bookmark")) }
        guard !items.isEmpty else { return "The kept picture and sound stay at their original quality." }
        return "Keeps " + items.formatted(.list(type:.and)) +
            (plan.timeline.ending ? ". Times stay the same." : ". Later times move with the footage.")
    }

    private func summary(_ plan: PermanentTrim) -> some View {
        let t = plan.timeline, removed = t.map.sourceLength-t.length
        let keep = t.ending ? "Keep first " : t.beginning ? "Keep last " : "Keep "
        let remove = t.ending ? "Delete last " : t.beginning ? "Delete first " : "Delete "
        let kept = Text(keep + time(t.length)).foregroundStyle(Enamel.mint)
        let deleted = Text(remove + time(removed)).foregroundStyle(Enamel.flame)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Original  " + time(t.map.sourceLength))
                Spacer()
                Text(StorageText.size(plan.before) + " on " + plan.volume).lineLimit(1).truncationMode(.middle)
            }.font(style.label).foregroundStyle(Enamel.muted)
            TrimStrip(timeline:t)
            HStack {
                if t.beginning {
                    deleted
                    Spacer()
                    kept
                } else {
                    kept
                    Spacer()
                    deleted
                }
            }.font(style.title)
            HStack(alignment:.firstTextBaseline,spacing:5) {
                Text("About " + StorageText.size(plan.estimatedSaving) + " smaller").font(style.title)
                Text("·  " + StorageText.size(plan.before-plan.estimatedSaving) + " remaining").foregroundStyle(Enamel.muted)
            }
        }
        .monospacedDigit().padding(15)
        .background(Enamel.night,in:RoundedRectangle(cornerRadius:Enamel.radius))
    }

    private func fileDetails(_ plan: PermanentTrim) -> String {
        var changes = [String]()
        if plan.wholeParts > 0 { changes.append("removes " + Spoken.count(plan.wholeParts,"whole part")) }
        if plan.mixedParts > 0 { changes.append("shortens " + Spoken.count(plan.mixedParts,"part")) }
        let files = changes.isEmpty ? "" : "Tape Shelf " + changes.joined(separator:" and ") + ". "
        return files + "Allow about " + StorageText.size(plan.workspace) + " for temporary files."
    }

    private func exclusions(_ plan: PermanentTrim) -> some View {
        let cuts = plan.timeline.cuts
        let label = cuts.count == 1 ? "Excluded section  " + range(cuts[0]) :
            "Review all " + Spoken.count(cuts.count,"excluded section")
        return DisclosureGroup(isExpanded:$details) {
            VStack(alignment:.leading,spacing:6) {
                if cuts.count > 1 {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:5) {
                            ForEach(cuts.indices,id:\.self) { i in
                                HStack {
                                    Text("\(i+1).   " + range(cuts[i]))
                                    Spacer()
                                    Text(time(cuts[i].endMS-cuts[i].startMS)).foregroundStyle(Enamel.flame)
                                }
                            }
                        }.padding(.trailing,14)
                    }.frame(height:min(90,CGFloat(cuts.count)*24))
                }
                Text(fileDetails(plan))
                    .foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }.padding(.top,5).font(style.label)
        } label: { Text(label).font(style.body.weight(.medium)) }
        .monospacedDigit()
    }

    @ViewBuilder private func confirm(_ plan: PermanentTrim) -> some View {
        let t = plan.timeline
        let title = t.ending ? "Delete the excluded ending?" : t.beginning ? "Delete the excluded beginning?" :
            t.cuts.count == 1 ? "Delete the excluded section?" : "Delete all \(t.cuts.count) excluded sections?"
        let action = t.ending ? "Delete Ending Permanently" : t.beginning ? "Delete Beginning Permanently" :
            t.cuts.count == 1 ? "Delete Section Permanently" : "Delete \(t.cuts.count) Sections Permanently"
        heading(title)
        summary(plan)
        exclusions(plan)
        VStack(alignment:.leading,spacing:6) {
            Text(outcome(plan))
            Group {
                if plan.source.copiesFiles {
                    Text("Keep the drive connected. Tape Shelf needs about \(StorageText.size(plan.workspace)) free to copy and verify the footage you keep. Earlier exports stay as they are.")
                } else if plan.session.master == nil {
                    Text("No export or full copy is needed. Earlier exports stay as they are. The space your drive frees may vary.")
                } else {
                    Text("The shorter recording will use numbered files again. Choose Consolidate Recording to combine them. Earlier exports stay as they are.")
                }
            }.foregroundStyle(Enamel.muted)
            if plan.original.trim.trimmed {
                Text("Your In and Out points only set the excerpt. They don’t select what gets deleted.")
            }
        }.fixedSize(horizontal:false,vertical:true)
        Label("This permanently changes the original recording. Undo and Restore can’t bring back the deleted footage.",systemImage:"exclamationmark.triangle.fill")
            .font(style.body.weight(.medium)).foregroundStyle(Enamel.flame)
            .fixedSize(horizontal:false,vertical:true)
        HStack {
            Spacer()
            close("Cancel")
            Button(action,role:.destructive) { model.deleteExclusions(review) }
                .buttonStyle(DeckButton(finish:.destructive))
        }.onAppear {
            cancelFocused = true
            if t.cuts.count > 1 && !t.beginning && !t.ending { details = true }
        }
    }

    @ViewBuilder private func storage(_ plan: Consolidation) -> some View {
        let enough = plan.free > plan.workspace
        let moving = plan.adopting != nil
        let title = plan.updating ? "Update chapters in the MKV?" : "Keep one editable recording?"
        let button = plan.updating ? "Update MKV Chapters" : moving ? "Move MKV & Consolidate" : "Consolidate Recording"
        heading(title)
        VStack(alignment:.leading,spacing:9) {
            HStack(alignment:.firstTextBaseline) {
                Label("Recording.mkv",systemImage:"film").font(style.title)
                Spacer()
                Text("About " + StorageText.size(plan.movieBytes)).font(style.body.weight(.semibold))
            }
            HStack {
                Text(time(plan.request.duration))
                Spacer()
                Text(Spoken.count(plan.request.markers.count,"chapter"))
            }.font(style.label).foregroundStyle(Enamel.mint)
            Text((plan.movie.path as NSString).abbreviatingWithTildeInPath).font(style.note).foregroundStyle(Enamel.muted)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(plan.movie.path)
        }
        .monospacedDigit().padding(14).background(Enamel.night,in:RoundedRectangle(cornerRadius:Enamel.radius))
        VStack(alignment:.leading,spacing:8) {
            if plan.updating {
                Text("Tape Shelf will verify a new MKV with your current chapter names, times and thumbnails before replacing the original. The picture and sound stay the same.")
            } else {
                if moving {
                    Text("Tape Shelf will verify the Full MKV beside this project and move it into Capture. It will remove the numbered recording files only after checking every part.")
                } else {
                    Text("Tape Shelf will combine the numbered recording files into one MKV in Capture. It will remove those files only after checking every part.")
                }
                Text("All footage stays, including excluded sections. Keep the whole folder and open Recording.tapeshelf to edit. Use Update MKV Chapters to put later chapter changes in the movie.")
            }
        }.fixedSize(horizontal:false,vertical:true)
        VStack(alignment:.leading,spacing:5) {
            Text("Temporary space on " + plan.source.volume).font(style.label).foregroundStyle(Enamel.muted)
            Text(StorageText.size(plan.workspace) + " needed · " + StorageText.size(plan.free) + " free")
                .monospacedDigit().foregroundStyle(enough ? Enamel.type : Enamel.flame)
            if !enough {
                Text("Free space on this drive, then reopen this sheet.").font(style.label)
            }
        }.fixedSize(horizontal:false,vertical:true)
        Label("This changes your original files. Keep a backup of the recording folder.",systemImage:"exclamationmark.triangle")
            .font(style.label.weight(.medium)).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
        HStack {
            Spacer()
            close("Cancel")
            Button(button) { model.consolidate(review) }
                .buttonStyle(DeckButton(finish:.primary,compact:true)).disabled(!enough)
        }.onAppear { cancelFocused = true }
    }

    private func checkingMovie(_ job: ReviewJob, parts: Int) -> some View {
        VStack(alignment:.leading,spacing:8) {
            if !review.canCancel {
                ProgressView()
                    .controlSize(.small)
                Text(review.status)
            } else if review.part > 0 {
                ProgressView(value:Double(review.part),total:Double(parts)).accessibilityLabel("Original parts checked")
                Text(review.status)
            } else {
                let progress = review.progress
                ProgressView(value:progress.total > 0 ? progress.fraction : nil)
                    .accessibilityLabel(review.status)
                Text(review.status)
                if !progress.detail.isEmpty {
                    Text(progress.detail).font(style.label).foregroundStyle(Enamel.muted)
                }
            }
        }
        .monospacedDigit()
        .task {
            for await progress in job.readings() {
                guard !Task.isCancelled, review.working else { break }
                review.progress = progress
            }
        }
    }

    private func message(_ title: String, _ detail: String) -> some View {
        VStack(alignment:.leading,spacing:15) {
            heading(title)
            Text(detail).fixedSize(horizontal:false,vertical:true)
            HStack { Spacer(); close("Done") }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            switch review.phase {
            case .checking:
                heading(review.operation == .trim ? "Checking the exclusions…" : "Checking the recording…")
                HStack { ProgressView().controlSize(.small); Spacer(); close("Cancel") }
            case .ready(let plan): confirm(plan)
            case .storage(let plan): storage(plan)
            case let .working(job,count):
                if review.operation == .trim {
                    heading("Shortening the recording…")
                    ProgressView(value:count > 1 && review.part > 0 && review.canCancel ? Double(review.part-1) : nil,
                                 total:Double(count))
                        .accessibilityLabel("Recording parts checked")
                    Text(review.status).monospacedDigit()
                } else {
                    heading(review.operation == .update ? "Updating MKV chapters…" : "Consolidating the recording…")
                    checkingMovie(job,parts:count)
                }
                HStack {
                    Text("Keep the recording drive connected.").foregroundStyle(Enamel.muted)
                    Spacer()
                    Button("Cancel",action:review.cancel).disabled(!review.canCancel)
                        .buttonStyle(DeckButton(compact:true)).keyboardShortcut(.cancelAction)
                }
            case .failed(let reason):
                message(review.operation == .trim ? "Couldn’t finish the trim" : "Couldn’t finish the MKV change",reason)
            case .cancelled:
                message(review.operation == .trim ? "Trim cancelled" : "Change cancelled",
                        "The original recording and your edits are unchanged.")
            case .stored(let file):
                heading(review.operation == .update ? "MKV chapters updated" : "Recording consolidated")
                Text("Recording.mkv is now the original in Capture. Keep the whole folder together and open Recording.tapeshelf to continue editing.")
                    .fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("Show MKV in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .buttonStyle(DeckButton(compact:true))
                    Spacer()
                    close("Done")
                }
            case let .finished(length,bytes,warning):
                message("Recording shortened","The recording now runs for " + time(length) + " and uses " + StorageText.size(bytes) +
                        " less space. " + (warning ?? "The shorter version is open in Archive."))
            }
        }
        .font(style.body).foregroundStyle(Enamel.type)
        .padding(24).frame(width:style.large ? 582 : 526,alignment:.leading).background(Enamel.face)
        .interactiveDismissDisabled(true)
    }
}
