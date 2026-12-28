// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct ChapterInspection: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    @ObservedObject var player: FamilyPlayer
    let clip: TakeLink
    let time: Int
    let row: ChapterChoice?
    let item: TapeEdits.Possible?
    let compact: Bool
    @Environment(\.readingStyle) private var style

    private var evidence: ChapterEvidence? { item?.evidence ?? row?.approval.evidence }
    private var before: Int {
        let suggested = row?.approval.suggestedMS ?? time
        if let source = evidence?.beforeMS, suggested == time && source < time { return source }
        return max(desk.originMS,time-1_000)
    }
    private var beforeEnd: Int {
        let format = model.ready?.session?.media ?? .elgatoPAL
        return min(time,before + SourceTime.ms(format.frameTicks))
    }
    private var ready: Bool {
        !desk.findingScenes && (desk.fixture || (!model.fileBusy && model.ready?.state.canReview == true))
    }

    var body: some View {
        if row != nil || item != nil {
            VStack(alignment:.leading,spacing:compact ? 5 : 8) {
                HStack(spacing:6) {
                    Label(item == nil ? "Why here?" : "Possible chapter",systemImage:item == nil ? "flag.fill" : "flag")
                        .font(style.title).foregroundStyle(Enamel.mint).tapeHeading()
                    Spacer(minLength:0)
                    Button {
                        if player.auditioning { player.pause() }
                        desk.checkingStart = nil
                    } label: { Image(systemName:"xmark").frame(width:24,height:24) }
                        .buttonStyle(.plain).accessibilityLabel("Close comparison")
                }
                Text(Paper.time(time)).font(style.code)
                Text(reason).font(style.label).fixedSize(horizontal:false,vertical:true)
                EvidencePair(desk:desk,model:model,clip:clip,before:before,after:time,compact:compact)
                HStack(spacing:7) {
                    Button {
                        if player.auditioning { player.pause() }
                        else { player.previewChapter(atMS:time) }
                    } label: {
                        Label(player.auditioning ? "Stop" : "Play across",systemImage:player.auditioning ? "stop.fill" : "play.fill")
                    }
                    if compact && time-before > 2_400 {
                        Button { player.previewChapter(atMS:time,compareFrom:beforeEnd) } label: {
                            Image(systemName:"forward.end.alt")
                        }
                        .disabled(player.auditioning)
                        .accessibilityLabel("Compare both ends")
                        .help("Compare both ends without playing the whole break.")
                    }
                    Spacer(minLength:0)
                    step(-1)
                    step(1)
                }
                .buttonStyle(DeckButton(compact:true))
                .disabled(!player.available || !ready)
                if !compact && time-before > 2_400 {
                    Button("Compare both ends") { player.previewChapter(atMS:time,compareFrom:beforeEnd) }
                        .buttonStyle(DeckButton(compact:true))
                        .help("Play a few seconds on each side and return to the start.")
                        .disabled(!player.available || player.auditioning || !ready)
                }
                if !compact {
                    ChapterDecision(desk:desk,model:model,player:player,time:time,row:row,item:item)
                }
            }
            .padding(compact ? 7 : 10)
            .background(Enamel.raised,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Enamel.mint,lineWidth:style.stroke))
        }
    }

    private var reason: String {
        if let original = row?.approval.suggestedMS, original != time {
            return "You moved this start from " + Paper.clock(original,precise:true) + "."
        }
        if item != nil {
            return evidence?.kind == .resume ? "The picture changed after a signal break. Did the same event continue?" :
                "The shot changed. Check whether a new event began."
        }
        return evidence?.reason ?? "An earlier scan suggested this start. Compare the pictures on each side."
    }

    private func step(_ delta: Int) -> some View {
        let description = delta < 0 ? "Previous frame" : "Next frame"
        return Button { player.stepFrame(delta) } label: {
            Image(systemName:delta < 0 ? "backward.frame.fill" : "forward.frame.fill")
        }
        .accessibilityLabel(description).help(description)
    }
}

// At the minimum window size keep decisions visible while the comparison scrolls.
struct ChapterDecision: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    @ObservedObject var player: FamilyPlayer
    let time: Int
    let row: ChapterChoice?
    let item: TapeEdits.Possible?
    @Environment(\.readingStyle) private var style

    var body: some View {
        let ready = !desk.findingScenes && (desk.fixture || (!model.fileBusy && model.ready?.state.canReview == true))
        VStack(alignment:.leading,spacing:6) {
            AtPlayhead(position:player.position) { ms in
                let point = model.ready?.session?.media.clock == .sessionPTS ? ms : ms/40*40
                HStack(spacing:7) {
                    if let item {
                        Button("Add chapter") { desk.decide(item,at:time,in:model) }
                            .buttonStyle(DeckButton(finish:.primary,compact:true))
                            .help("Start a chapter at " + Paper.clock(time,precise:true))
                        Spacer(minLength:0)
                        Button("Dismiss") { desk.decide(item,at:nil,in:model) }
                            .buttonStyle(DeckButton(compact:true))
                    } else if let row {
                        Button("Move to Playhead") { desk.placeChapter(row,at:point,model:model) }
                            .buttonStyle(DeckButton(compact:true)).disabled(point == time || player.running)
                        Spacer(minLength:0)
                        Button("Merge") { desk.removeChapter(row,model:model) }
                            .buttonStyle(DeckButton(compact:true))
                            .help("Remove this start to merge with the previous chapter.")
                    }
                }
                if let item, point != time && !player.running && !player.auditioning {
                    Button("Add at " + Paper.clock(point,precise:true)) { desk.decide(item,at:point,in:model) }
                        .buttonStyle(DeckButton(compact:true))
                        .help("Use the playhead instead of the suggested time.")
                }
            }
            .disabled(!ready || player.auditioning)
            Text("Chapters keep the footage. Review cuts in Smart Trim.")
                .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
        }
    }
}
