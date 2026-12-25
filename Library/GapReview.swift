// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct GapReview: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    @ObservedObject var player: FamilyPlayer
    let clip: TakeLink
    let compact: Bool
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var changing: TapeEdits.Omission?
    private var plan: TapeEdits { clip.edits }
    private var enabled: Bool { desk.fixture || (!model.fileBusy && model.ready?.state.canReview == true) }
    private var proposed: [TapeEdits.Omission] { desk.currentSuggestions(for:clip) }

    private func pick(_ gap: ReviewSlice) {
        desk.gapID = gap.id
        player.pause()
        player.seek(max(0,gap.start-2_000))
        desk.centerMS = gap.start
        desk.issue = nil
    }
    private func choice(_ row: ReviewSlice) -> TapeEdits.Omission? {
        if let prior = row.omission { return prior }
        if let check = row.playbackCheck {
            let start = (check.interval.lowerBound+39)/40*40
            let end = check.interval.upperBound/40*40
            guard start < end else { return nil }
            return TapeEdits.Omission(candidateMS:nil,cut:ReviewedCut(startMS:start,endMS:end,reason:"manual"))
        }
        guard let run = row.candidate, let range = TapeEdits.interval(run,duration:clip.duration) else { return nil }
        return TapeEdits.Omission(candidateMS:run.id,cut:range)
    }

    private func buttons(_ row: ReviewSlice, item: TapeEdits.Omission?) -> some View {
        let removed = row.omission != nil
        let kept = row.candidate.map { plan.kept.contains($0.id) } ?? false
        return HStack(spacing:6) {
            Button {
                player.pause()
                let _ = desk.edit(model) { value in
                    if let run = row.candidate { value.keep(run) }
                    else { value.removals.removeAll { $0.id == row.omission?.id } }
                }
            } label: {
                Label(kept ? "Kept" : "Keep",systemImage:kept ? "checkmark" : "plus")
            }
            .buttonStyle(PaperKey(compact:true,emphasized:kept))
            .disabled(kept)
            .help("Keep this section when you use Select Likely Blanks.")
            Button {
                if let item { player.pause(); desk.edit(model) { $0.include(item) } }
            } label: {
                Label(removed ? "Cut" : "Remove",systemImage:removed ? "checkmark" : "scissors")
            }
            .buttonStyle(DeckButton(finish:removed ? .warm : .glass,compact:true))
            .accessibilityLabel(removed ? "Marked to cut from export" : "Remove from reviewed export")
            .disabled(item == nil || removed || (row.candidate?.protected ?? false))
            .help("Remove this section from the exported movie. The original stays on the shelf.")
            Spacer(minLength:0)
            Button {
                player.pause()
                changing = item
            } label: { Image(systemName:"slider.horizontal.3").frame(width:14) }
            .buttonStyle(DeckButton(compact:true)).disabled(item == nil)
            .accessibilityLabel("Adjust cut edges").help("Adjust the start and end by one frame or one second.")
        }.disabled(!enabled)
    }

    @ViewBuilder private func review(_ list: [ReviewSlice], _ gap: ReviewSlice) -> some View {
        let item = choice(gap)
        let cut = item?.cut


        FindingPicker(noun:"section",list:list,selected:gap,description:{
            let state = $0.omission != nil ? "Cut" : plan.kept.contains($0.start) ? "Kept" : $0.title
            return Paper.clock($0.start)+"  ·  "+state
        },choose:pick)
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:6) {
                Text(gap.title).font(style.title).tapeHeading()
                Spacer()
                Text(Paper.length(gap.end-gap.start)).font(style.label.monospacedDigit()).foregroundStyle(Enamel.gold)
            }
            Button {
                pick(gap)
            } label: {
                Text(Paper.clock(gap.start,precise:true)+" – "+Paper.clock(gap.end,precise:true))
                    .font(style.code).foregroundStyle(Enamel.mint)
            }.buttonStyle(.plain)
                .accessibilityLabel("Jump to "+Spoken.time(gap.start,precise:true)+" through "+Spoken.time(gap.end,precise:true))
        }
        if player.url != nil || player.message != nil, let pair = desk.comparison(for:clip) {
            EvidencePair(desk:desk,model:model,clip:clip,before:pair.before,after:pair.after,compact:compact)
        }
        if let cut, player.available {
            HStack(spacing:7) {
                Button("Original") { player.preview(cut:cut,skip:false) }
                    .help("Play a short section around the start of the cut as it was recorded.")
                Button("Preview Join") { player.preview(cut:cut,skip:true) }
                    .help("Play the picture and sound on both sides of the cut as they’ll appear in the export.")
            }.buttonStyle(DeckButton(compact:true)).disabled(model.transferring)
        }
        if let check = gap.playbackCheck {
            Text(check.kind == .unstable ?
                 "Video sync varied between steady sections. Review the picture and sound before choosing a cut." :
                 "A quiet picture barely changed between moving sections. Play it back to check whether the still belongs in the scene.")
                .font(style.label).fixedSize(horizontal:false,vertical:true)
            Button("Review Cut…") {
                player.pause()
                changing = item
            }.buttonStyle(DeckButton(compact:true)).disabled(!enabled || item == nil)
                .help("Choose the exact edges of a cut for the exported copy.")
        } else {
            if let run = gap.candidate {
                Text(plan.protects(run) && !run.protected ? "A chapter is nearby. Review the edges before removing this section." : run.explanation)
                    .font(style.label).fixedSize(horizontal:false,vertical:true)
            }
            buttons(gap,item:item)
            if let cut {
                let edit = desk.savedEdit(for:clip)
                Text((gap.omission == nil ? "Suggested cut" : "Saved cut") + "  ·  "+Paper.clock(cut.endMS-cut.startMS,precise:true))
                    .font(style.note.monospacedDigit()).foregroundStyle(gap.omission == nil ? Enamel.muted : Enamel.gold)
                    .fixedSize(horizontal:false,vertical:true)
                    .contentTransition(reduced ? .identity : .opacity)
                    .animation(reduced || edit?.page != .gaps ? nil : TapeMotion.settle,value:edit?.id)
            } else {
                Text("No safe cut fits this section. Choose specific edges with New Cut.")
                    .font(style.note).foregroundStyle(Enamel.muted)
            }
        }
    }

    var body: some View {
        let list = desk.gaps(plan)
        let suggested = proposed
        VStack(alignment:.leading,spacing:compact ? 8 : 12) {
            if let gap = desk.selectedGap(list) {
                review(list,gap)
            } else {
                Label(desk.readingLog ? "Checking signal…" : desk.activity == nil ? "Manual trim" : "No sections flagged",
                      systemImage:"waveform").font(style.title).tapeHeading()
                Text(desk.loadIssue ?? "For a repeated passage, find the first frame to omit and choose New Cut. Use Out to select where the movie should pick up.")
                    .font(style.label).fixedSize(horizontal:false,vertical:true)
            }
            Divider()
            if !suggested.isEmpty {
                Button("Select Likely Blanks (\(suggested.count))") {
                    player.pause()
                    guard let latest = model.take, latest == clip else { return }
                    let current = desk.currentSuggestions(for:latest)
                    guard !current.isEmpty else { return }
                    let _ = desk.edit(model) { edits in
                        edits.removals.append(contentsOf:current)
                        edits.removals.sort { $0.cut.startMS < $1.cut.startMS }
                    }
                }.buttonStyle(PaperKey(compact:true,emphasized:true)).disabled(!enabled)
                Text("Selects steady idle video with low sound. Cuts leave one second at each edge inside the recording. You can review each cut.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
            Button {
                player.pause()
                let point = min(max(0,clip.duration-1),player.point)/40*40
                let cut = ReviewedCut(startMS:point,endMS:min(clip.duration,point+5000),reason:"manual")
                changing = .init(candidateMS:nil,cut:cut)
            } label: { Label("New Cut…",systemImage:"plus") }
                .buttonStyle(DeckButton(compact:true)).disabled(!enabled || clip.duration <= 40)
                .help("Start a manual cut at the playhead. For a repeated passage, set Out where playback should continue.")
            if !list.isEmpty {
                Text("All sections").font(style.label.bold()).foregroundStyle(Enamel.muted)
                LazyVStack(spacing:4) {
                    ForEach(list) { row in
                        let omit = row.omission != nil
                        let kept = row.candidate.map { plan.kept.contains($0.id) } ?? false
                        Button { pick(row) } label: {
                            HStack(spacing:7) {
                                Image(systemName:omit ? "scissors" : kept ? "checkmark" : row.playbackCheck != nil ? "waveform" : "circle.dotted")
                                    .foregroundStyle(omit ? Enamel.flame : kept ? Enamel.mint : Enamel.gold)
                                    .frame(width:16)
                                Text(Paper.clock(row.start)).font(style.code)
                                Text(row.title).lineLimit(1)
                                Spacer(minLength:0)
                            }.font(style.note).padding(.horizontal,7).frame(height:30)
                                .background(row.id == desk.selectedGap(list)?.id ? Enamel.raised : Color.clear,in:RoundedRectangle(cornerRadius:6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(row.title+", "+Spoken.time(row.start)+(omit ? ", cut" : kept ? ", kept" : ", unreviewed"))
                    }
                }
            }
            if let log = desk.activity, log.coveredMS < log.durationMS {
                Text("Grey stripes show unverified intervals. Use a manual cut to leave one out of the movie.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
        }
        .sheet(item:$changing) { value in
            CutEdges(desk:desk,model:model,clip:clip,item:value)
        }
    }
}

private struct CutEdges: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    @ObservedObject private var player: FamilyPlayer
    let clip: TakeLink
    let item: TapeEdits.Omission
    @State private var range: ClipRange
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readingStyle) private var style
    init(desk: ReviewDesk, model: ShelfModel, clip: TakeLink, item: TapeEdits.Omission) {
        self.desk = desk; self.model = model; self.clip = clip; self.item = item
        player = model.player
        _range = State(initialValue:ClipRange(start:item.cut.startMS,end:item.cut.endMS))
    }
    private var end: Int { range.end ?? clip.duration }
    private var cut: ReviewedCut { ReviewedCut(startMS:range.start,endMS:end,reason:item.cut.reason) }
    private func adjust(_ front: Bool,_ amount: Int) {
        if front { range.start = max(0,min((max(0,end-1)/40)*40,range.start+amount)) }
        else { range.end = min(clip.duration,max(range.start+40,(end+39)/40*40+amount)) }
    }
    private func coarse(_ front: Bool) -> some View {
        HStack(spacing:6) {
            Text(front ? "In" : "Out").font(style.label.weight(.semibold))
            ForEach([-1000,1000],id:\.self) { amount in
                Button(amount < 0 ? "−1 s" : "+1 s") { adjust(front,amount) }
                    .accessibilityLabel((front ? "Cut start" : "Cut end")+(amount < 0 ? " earlier" : " later")+" by one second")
            }
            Button("Playhead") {
                let t = player.point/40*40
                adjust(front,front ? t-range.start : t-(end+39)/40*40)
            }.accessibilityLabel("Use playhead as "+(front ? "cut start" : "cut end"))
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text("Adjust cut").font(style.pageTitle).tapeHeading()
            Text("Remove "+Paper.clock(max(0,end-range.start),precise:true)+" from the exported copy. The cut applies to both picture and sound.")
                .fixedSize(horizontal:false,vertical:true)
            RangeEditor(duration:clip.duration,trim:$range)
            HStack { coarse(true); Spacer(); coarse(false) }.buttonStyle(DeckButton(compact:true))
            Text("In is the first frame to remove. Out is the first frame to keep. Use the steppers to adjust either point one frame at a time.")
                .font(style.label).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            if player.available {
                HStack(spacing:7) {
                    Button("Original") { player.preview(cut:cut,skip:false) }
                        .disabled((try? ReviewedCut.retainedMS([cut],duration:clip.duration)) == nil)
                    Button("Preview Join") { player.preview(cut:cut,skip:true) }
                        .disabled((try? ReviewedCut.retainedMS([cut],duration:clip.duration)) == nil)
                    if player.auditioning { Button("Stop Preview") { player.pause() } }
                }.buttonStyle(DeckButton(compact:true))
                    .disabled(model.transferring)
            }
            if let issue = desk.issue { DecisionNotice(desk:desk,text:issue) }
            Divider()
            HStack {
                Button("Reset") { range = ClipRange(start:item.cut.startMS,end:item.cut.endMS); desk.issue = nil }
                Spacer()
                Button("Cancel") { desk.issue = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Cut") {
                    var updated = item
                    updated.cut = cut
                    if desk.edit(model,{ $0.include(updated) }) {
                        desk.gapID = desk.gaps(updatedPlan(updated)).first { $0.omission?.id == updated.id }?.id
                        player.pause()
                        player.seek(max(0,range.start-2000))
                        dismiss()
                    }
                }.buttonStyle(DeckButton(finish:.primary,compact:true)).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:520).background(Enamel.face).foregroundStyle(Enamel.type)
            .onDisappear { if player.auditioning { player.pause() } }
    }
    private func updatedPlan(_ item: TapeEdits.Omission) -> TapeEdits {
        var next = clip.edits; next.include(item); return next
    }
}
