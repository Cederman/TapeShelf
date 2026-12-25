// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct ChapterReview: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    @ObservedObject var player: FamilyPlayer
    let clip: TakeLink
    let compact: Bool
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var changing: ApprovedChapter?
    private var plan: TapeEdits { clip.edits }
    private var enabled: Bool { desk.fixture || (!model.fileBusy && model.ready?.state.canReview == true) }
    private var point: Int { min(max(0,clip.duration-1),player.point)/40*40 }

    private func pick(_ row: ChapterChoice) {
        desk.chapterID = row.id
        desk.issue = nil
        player.pause()
        player.seek(row.atMS)
        desk.centerMS = row.atMS
    }

    private func newChapter(_ row: ChapterChoice? = nil) {
        player.pause()
        desk.issue = nil
        if let prior = row?.approval { changing = prior }
        else {
            let time = row?.atMS ?? point
            let entry = ApprovedChapter(atMS:time,title:"",suggestedMS:row?.suggestion?.atMS)
            changing = entry
        }
    }

    @ViewBuilder private var scanControls: some View {
        if let progress = desk.scanProgress {
            HStack {
                Text("Finding scenes").font(style.title)
                Spacer()
                Text("\(Int(progress*100))%").font(style.code)
                Button { desk.stopScan() } label: { Image(systemName:"xmark") }
                    .buttonStyle(DeckButton(compact:true)).accessibilityLabel("Cancel scene scan")
            }
            ProgressView(value:progress).tint(Enamel.mint).accessibilityLabel("Finding scenes")
            Text("Checking original pictures on this Mac. You can cancel without losing saved chapters.")
                .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
        } else {
            if !desk.analyzed {
                Button {
                    if let session = model.ready?.session { desk.scan(clip:clip,session:session) }
                } label: {
                    Label(desk.loadingFilm ? "Loading Pictures…" : "Find Scenes",systemImage:"viewfinder")
                }.buttonStyle(DeckButton(finish:.primary,compact:true))
                 .disabled(!enabled || desk.loadingFilm || desk.readingLog || desk.fixture)
                 .help("Compare a picture per second from the original parts on this Mac. Long recordings take several minutes.")
            }
            if let error = desk.scanIssue {
                Text(error).font(style.label).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            }
        }
    }
    private func dismiss(_ row: ChapterChoice) {
        player.pause()
        if desk.edit(model,{ edits in
            if let prior = row.approval { edits.chapters.removeAll { $0.id == prior.id } }
            if let at = row.suggestion?.atMS ?? row.approval?.suggestedMS { edits.dismissed.insert(at) }
        }) {
            let rest = desk.chapters(model.take?.edits ?? plan)
            if let next = rest.first(where:{ $0.atMS > row.atMS }) ?? rest.last { pick(next) }
            else { desk.chapterID = nil }
        }
    }

    @ViewBuilder private func candidate(_ row: ChapterChoice, in list: [ChapterChoice]) -> some View {
        let saved = row.approval != nil
        FindingPicker(noun:"chapter",list:list,selected:row,description:{ Paper.clock($0.atMS)+"  ·  "+$0.title },choose:pick)
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:6) {
                Image(systemName:saved ? "flag.fill" : "flag").foregroundStyle(saved ? Enamel.mint : Enamel.gold)
                Text(row.title).font(style.title).lineLimit(2).help(row.title).tapeHeading()
            }
            Button { pick(row) } label: {
                Text(Paper.clock(row.atMS,precise:true)+"  ·  "+(saved ? "Saved" : "Suggested"))
                    .font(style.code).foregroundStyle(Enamel.mint)
            }.buttonStyle(.plain)
             .accessibilityLabel("Go to "+Spoken.time(row.atMS,precise:true)+(saved ? ", saved chapter" : ", suggested chapter"))
        }
        if player.url != nil || player.message != nil, let pair = desk.comparison(for:clip) {
            EvidencePair(desk:desk,model:model,clip:clip,before:pair.before,after:pair.after,compact:compact)
        }
        if let hint = row.suggestion, !saved {
            Text(hint.detail).font(style.label).fixedSize(horizontal:false,vertical:true)
        }
        if player.available {
            Button { player.previewChange(atMS:row.atMS) } label: { Label("Play Transition",systemImage:"play.fill") }
                .buttonStyle(DeckButton(compact:true)).disabled(model.transferring)
                .help("Play both sides of this point, then return to the original position.")
        }
        HStack(spacing:6) {
            Button(saved ? "Edit…" : "Accept…") { newChapter(row) }
                .buttonStyle(DeckButton(finish:saved ? .glass : .primary,compact:true))
                .accessibilityLabel(saved ? "Rename or move chapter" : "Name and accept suggested chapter")
            Button(saved ? "Remove" : "Dismiss") { dismiss(row) }
                .buttonStyle(DeckButton(compact:true))
                .accessibilityLabel(saved ? "Remove chapter marker" : "Dismiss this chapter suggestion")
            Spacer(minLength:0)
        }.disabled(!enabled)
    }

    var body: some View {
        let list = desk.chapters(plan)
        VStack(alignment:.leading,spacing:compact ? 8 : 12) {
            if list.isEmpty && !desk.findingScenes {
                Text(desk.analyzed ? "No suggestions left to review" : "Find chapter breaks")
                    .font(style.title).tapeHeading()
                Text(desk.analyzed ? "Add a chapter at the playhead for any scene you want to find again." :
                    "Compare colour and framing across nearby shots. A return after an idle gap is marked separately. Suggestions stay out of the movie until you accept them.")
                    .fixedSize(horizontal:false,vertical:true).font(style.label)
            }
            scanControls
            if let row = desk.selectedChapter(list) { candidate(row,in:list) }
            if !list.isEmpty { Divider() }
            Button { newChapter() } label: { Label("Add at Playhead…",systemImage:"plus") }
                .disabled(!enabled || clip.duration <= 0)
                .buttonStyle(DeckButton(compact:true))
                .help("Add a named chapter at the current position. This never cuts the movie.")
            if !list.isEmpty || desk.analyzed {
                let pending = list.count-plan.chapters.count
                Text("\(plan.chapters.count) saved  ·  \(pending) suggested")
                    .font(style.label.weight(.semibold)).foregroundStyle(Enamel.muted)
                    .monospacedDigit()
                    .contentTransition(reduced ? .identity : .numericText())
                    .animation(reduced ? nil : TapeMotion.settle,value:pending)
                    .accessibilityLabel(Spoken.count(plan.chapters.count,"chapter") + " saved, " +
                                        Spoken.count(pending,"suggestion") + " to review")
                    .help(desk.sceneSearchResult ?? "Suggestions awaiting review")
            }
            if !list.isEmpty {
                LazyVStack(spacing:4) {
                    ForEach(list) { item in
                        Button { pick(item) } label: {
                            HStack(spacing:7) {
                                Image(systemName:item.approval == nil ? "flag" : "flag.fill")
                                    .foregroundStyle(item.approval == nil ? Enamel.gold : Enamel.mint)
                                Text(Paper.clock(item.atMS)).font(style.code)
                                Text(item.title).font(style.note).lineLimit(1)
                                Spacer(minLength:0)
                            }.padding(.horizontal,7).frame(height:30)
                                .background(item.id == desk.selectedChapter(list)?.id ? Enamel.raised : Color.clear,in:RoundedRectangle(cornerRadius:6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                         .accessibilityLabel(item.title+", "+Spoken.time(item.atMS)+(item.approval == nil ? ", suggested" : ", saved"))
                         .help(item.title)
                    }
                }
            }
            if !plan.dismissed.isEmpty {
                Button("Restore Dismissed Suggestions") { desk.edit(model) { $0.dismissed.removeAll() } }
                    .disabled(!enabled).buttonStyle(DeckButton(compact:true))
            }
            Text("Scene times are approximate. Check each start and give it a name. The scan runs locally. Only your decisions are saved.")
                .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
        }
        .sheet(item:$changing) { value in ChapterEditor(desk:desk,model:model,clip:clip,chapter:value,playhead:point) }
    }
}

struct ChapterEditor: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    @State var chapter: ApprovedChapter
    let playhead: Int
    @FocusState private var focused: Bool
    @Environment(\.readingStyle) private var style
    @Environment(\.dismiss) private var dismiss
    private var maximum: Int { max(0,clip.duration-1)/40*40 }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Text(clip.edits.chapters.contains { $0.id == chapter.id } ? "Edit chapter" : "Name this chapter")
                .font(style.pageTitle).tapeHeading()
            VStack(alignment:.leading,spacing:5) {
                Text("Chapter title").font(style.label.bold())
                TextField("Beach, 1989",text:$chapter.title)
                    .focused($focused).textFieldStyle(.roundedBorder).accessibilityLabel("Chapter title")
            }
            VStack(alignment:.leading,spacing:9) {
                HStack(spacing:8) {
                    Text("Chapter starts at").font(style.label.weight(.semibold))
                    Text(Paper.clock(chapter.atMS,precise:true)).font(.system(size:15,weight:.semibold,design:.monospaced))
                        .foregroundStyle(Enamel.mint).monospacedDigit()
                        .accessibilityLabel(Spoken.time(chapter.atMS,precise:true))
                    Spacer(minLength:0)
                    Button("Use Playhead") { chapter.atMS = playhead }
                        .buttonStyle(DeckButton(compact:true)).disabled(chapter.atMS == playhead)
                        .help("Move chapter to "+Paper.clock(playhead,precise:true))
                }
                if maximum > 0 {
                    PositionRail(name:"Chapter start",value:chapter.atMS,limits:0...maximum) { chapter.atMS = $0 }
                        .help("Drag to place the chapter, or use the arrow keys to move one frame.")
                    HStack {
                        Text("0:00")
                        Spacer()
                        Text(Paper.clock(clip.duration,precise:true))
                    }.font(style.code).foregroundStyle(Enamel.muted).accessibilityHidden(true)
                    HStack {
                        Button("−1 frame") { chapter.atMS = max(0,chapter.atMS-40) }
                            .disabled(chapter.atMS == 0).accessibilityLabel("Move chapter one frame earlier")
                        Button("+1 frame") { chapter.atMS = min(maximum,chapter.atMS+40) }
                            .disabled(chapter.atMS >= maximum).accessibilityLabel("Move chapter one frame later")
                        Spacer()
                        Text("1 frame = 0.04 s").font(style.note).foregroundStyle(Enamel.muted)
                    }.buttonStyle(DeckButton(compact:true))
                }
            }.padding(13).background(Enamel.night,in:RoundedRectangle(cornerRadius:10))
            if let issue = desk.issue { DecisionNotice(desk:desk,text:issue) }
            Text("This adds a searchable chapter to the tape and the exported movie. Your footage stays intact.")
                .font(style.label).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                if let original = chapter.suggestedMS {
                    Button("Suggested Time") { chapter.atMS = original }
                }
                Spacer()
                Button("Cancel") { desk.issue = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Chapter") {
                    if desk.edit(model,{ try $0.approve(chapter) }) {
                        desk.chapterID = ChapterChoice(suggestion:nil,approval:chapter).id
                        model.player.seek(chapter.atMS)
                        dismiss()
                    }
                }.buttonStyle(DeckButton(finish:.primary,compact:true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(chapter.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width:492).background(Enamel.face).foregroundStyle(Enamel.type)
            .onAppear { focused = true }
    }
}
