// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct FindingPicker<Item: Identifiable>: View where Item.ID == String {
    @Environment(\.studioCommands) private var commands
    let noun: String
    let list: [Item]
    let selected: Item
    var description: (Item) -> String
    var choose: (Item) -> Void
    @Environment(\.readingStyle) private var style
    var body: some View {
        let i = list.firstIndex(where:{ $0.id == selected.id }) ?? 0
        HStack(spacing:6) {
            Button { if commands.active, i > 0 { choose(list[i-1]) } } label: { Image(systemName:"chevron.left").frame(width:12) }
                .keyboardShortcut(.leftArrow,modifiers:[.option,.command])
                .disabled(i == 0).accessibilityLabel("Previous "+noun).help("Previous "+noun+"  ⌥⌘←")
            Menu {
                if list.count > 40 {
                    ForEach(Array(stride(from:0,to:list.count,by:30)),id:\.self) { start in
                        Menu("\(start+1) – \(min(start+30,list.count))") {
                            choices(Array(list[start..<min(list.count,start+30)]))
                        }
                    }
                } else { choices(list) }
            } label: {
                HStack {
                    Spacer()
                    Text("\(noun.capitalized) \(i+1) of \(list.count)").font(style.label.weight(.semibold))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.86)
                    Image(systemName:"chevron.down").font(.caption2)
                    Spacer()
                }.frame(height:29).background(Enamel.raised,in:RoundedRectangle(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(style.edge,lineWidth:style.stroke))
                    .contentShape(Rectangle())
            }.menuIndicator(.hidden).menuStyle(.borderlessButton)
                .accessibilityLabel("Choose "+noun).accessibilityValue("\(i+1) of \(list.count), "+description(selected))
            Button { if commands.active, i+1 < list.count { choose(list[i+1]) } } label: { Image(systemName:"chevron.right").frame(width:12) }
                .keyboardShortcut(.rightArrow,modifiers:[.option,.command])
                .disabled(i+1 >= list.count).accessibilityLabel("Next "+noun).help("Next "+noun+"  ⌥⌘→")
        }.buttonStyle(DeckButton(compact:true))
    }
    @ViewBuilder private func choices(_ items: [Item]) -> some View {
        ForEach(items) { entry in
            Button { choose(entry) } label: {
                if entry.id == selected.id { Label(description(entry),systemImage:"checkmark") }
                else { Text(description(entry)) }
            }
        }
    }
}

struct EvidencePair: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let before: Int
    let after: Int
    let compact: Bool
    var displayHeight: CGFloat? = nil
    @Environment(\.readingStyle) private var style
    private var times: [Int] {
        [before,after].filter { (0..<clip.duration).contains($0) }
    }
    private var readable: Bool { model.ready?.state.canReview == true && !model.fileBusy && !desk.findingScenes }
    var body: some View {
        HStack(spacing:8) {
            still("Before",at:before)
            still("After",at:after)
        }
        .task(id:times + [readable ? 1 : 0]) {
            if readable { await desk.loadPair(at:times,clip:clip,session:model.ready?.session) }
        }
    }
    private func still(_ name: String,at ms: Int) -> some View {
        let valid = (0..<clip.duration).contains(ms)
        let tile = !valid ? nil : desk.fixture ?
            desk.film.min { abs($0.atMS-ms) < abs($1.atMS-ms) } :
            desk.pair.last { $0.atMS <= ms && ms-$0.atMS < 40 }
        return Button {
            model.player.pause()
            model.player.seek(ms)
        } label: {
            ZStack(alignment:.bottomLeading) {
                Rectangle().fill(Enamel.light)
                if let picture = tile?.image {
                    Image(decorative:picture,scale:1).resizable().aspectRatio(contentMode:.fit)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    Image(systemName:valid ? "photo" : "arrow.right.to.line")
                        .foregroundStyle(Enamel.muted).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
                if displayHeight == nil {
                Text(valid ? name : ms < 0 ? "Start" : "End")
                    .font(style.note.bold()).foregroundStyle(.white).padding(.horizontal,6).padding(.vertical,2)
                    .background(Enamel.night.opacity(0.9),in:RoundedRectangle(cornerRadius:4))
                    .padding(4)
                }
            }.frame(maxWidth:.infinity).frame(height:displayHeight ?? (compact ? 62 : 87))
                .clipShape(RoundedRectangle(cornerRadius:7))
                .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(style.edge,lineWidth:style.stroke))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!valid)
            .accessibilityLabel(valid ? "Go to \(name.lowercased()), "+Spoken.time(ms,precise:true) : "Recording edge")
            .accessibilityHint(valid && tile == nil ? "Sample unavailable. The timeline is still accessible." : "")
            .help(valid ? "Jump to "+Paper.clock(ms,precise:true) : "The recording ends here.")
    }
}

struct DecisionNotice: View {
    @ObservedObject var desk: ReviewDesk
    let text: String
    @Environment(\.readingStyle) private var style
    var body: some View {
        HStack(alignment:.top,spacing:9) {
            Image(systemName:"exclamationmark.triangle").accessibilityHidden(true)
            Text(text).font(style.label).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            Button { desk.issue = nil } label: { Image(systemName:"xmark") }
                .buttonStyle(.plain).accessibilityLabel("Dismiss edit warning")
        }.foregroundStyle(Enamel.gold)
    }
}

struct EditFooter: View {
    @Environment(\.studioCommands) private var commands
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let plan = clip.edits
        let kept = (try? ReviewedCut.retainedMS(plan.cuts,duration:clip.duration)) ?? clip.duration
        let omitted = SavedReviewEdit.omitted(by:plan,duration:clip.duration)
        let latest = desk.savedEdit(for:clip)
        let receipt = latest?.page == desk.page ? latest : nil
        HStack(spacing:6) {
            VStack(alignment:.leading,spacing:3) {
                if desk.page == .gaps {
                    Text(Spoken.count(plan.removals.count,"cut") + " · " + Paper.clock(omitted,precise:true) + " omitted")
                        .accessibilityLabel(Spoken.count(plan.removals.count,"cut") + ", " + Spoken.time(omitted,precise:true) + " omitted")
                        .font(style.note.monospacedDigit()).foregroundStyle(Enamel.muted)
                } else {
                    Text(receipt?.title ?? (Spoken.count(plan.chapters.count,"chapter") + " saved"))
                        .font(style.note).foregroundStyle(Enamel.muted)
                }
                HStack(spacing:5) {
                    Text("Export").font(style.label.weight(.medium)).foregroundStyle(Enamel.muted)
                        .accessibilityHidden(true)
                    Text(Paper.clock(kept)).font(style.title.monospacedDigit())
                        .contentTransition(reduced ? .identity : .numericText(value:Double(kept)))
                        .animation(reduced ? nil : TapeMotion.settle,value:kept)
                        .accessibilityLabel("Estimated export length "+Spoken.time(kept,precise:true))
                    Image(systemName:desk.page == .chapters ? "flag.fill" : "checkmark.circle.fill")
                        .font(style.note.weight(.semibold)).foregroundStyle(Enamel.mint)
                        .symbolEffect(.bounce,value:reduced ? nil : receipt?.id)
                        .opacity(receipt == nil ? 0 : 1)
                        .accessibilityHidden(true)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength:0)
            Button(action:commands { desk.undo(model) }) { Label("Undo",systemImage:"arrow.uturn.backward") }
                .keyboardShortcut("z",modifiers:.command)
                .accessibilityLabel("Undo last trim or chapter change")
                .buttonStyle(DeckButton(compact:true))
                .disabled(!desk.canUndo(clip) || (model.fileBusy && !desk.fixture))
                .help("Undo last trim or chapter change  ⌘Z")
        }
        .help("Review export uses the full source apart from your chosen cuts. A separately saved In and Out range remains available from Tape.")
    }
}
