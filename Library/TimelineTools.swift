// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// These commands always operate on the open project, regardless of which
// inspector is visible. The ruler itself never commits an edit.
struct TimelineTools: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var player: FamilyPlayer
    @ObservedObject var draft: ReviewDraft
    let clip: TakeLink
    let pieces: [EditSection]
    let tight: Bool
    @Environment(\.studioCommands) private var commands
    @Environment(\.readingStyle) private var style

    private enum Playback: String, CaseIterable {
        case original = "Original", edited = "Edited"
    }

    private func version(_ timeline: ReviewMap) -> some View {
        let selection = Binding<Playback>(get:{ player.edited == nil ? .original : .edited },set:{ value in
            guard player.link == clip.id, model.take?.edits.cuts == clip.edits.cuts, desk.saveName(model) else { return }
            player.setEdited(value == .edited ? timeline : nil)
        })
        return PaperChoices(name:"Playback",options:Playback.allCases,selection:selection)
            .disabled(!player.available || player.onTV || player.auditioning || model.screen.airPickerOpen)
            .help(player.onTV ? "Stop AirPlay to preview your edits here." : "Edited playback skips excluded sections on this Mac. The timeline shows original time.")
    }

    // Both entry points review the same saved clip, even if a menu is
    // still shutting down when the selection changes.
    private var review: () -> Void {
        commands { [model, id = clip.id, draft] in
            guard model.take?.id == id, model.reviewDraft === draft else { return }
            model.reviewExclusions()
        }
    }

    @ViewBuilder private func editing() -> some View {
        let index = pieces.firstIndex { $0.range == desk.sectionRange }
        let selected = index.map { pieces[$0] }
        let restore = selected?.excluded == true
        Button(action:commands { desk.split(model) }) {
            if tight { Text("Split") } else { Label("Split",systemImage:"scissors") }
        }
        .help("Split at the playhead without removing any footage  ⌘B")
        Button(action:commands { if let selected { desk.toggleSection(selected,in:model) } }) {
            let title = restore ? "Restore" : "Exclude"
            if tight { Text(title) } else { Label(title,systemImage:restore ? "plus.circle" : "minus.circle") }
        }
        .disabled(selected == nil || pieces.count == 1)
        .help(restore ? "Return this section to edited playback." : "Choose a section below the pictures to skip it in playback and the edited MP4.")
        Menu {
            Button("Trim Start to Here") { desk.trimToPlayhead(.start,in:model) }
                .keyboardShortcut("q",modifiers:[])
            Button("Trim End to Here") { desk.trimToPlayhead(.end,in:model) }
                .keyboardShortcut("w",modifiers:[])
            if let index, !restore {
                if index > 0 && !pieces[index-1].excluded {
                    Button("Join with Previous Section") { desk.join(at:pieces[index].id,in:model) }
                }
                if index+1 < pieces.count && !pieces[index+1].excluded {
                    Button("Join with Next Section") { desk.join(at:pieces[index+1].id,in:model) }
                }
            }
            Divider()
            Button("Delete Excluded Parts…") { [review] in
                // Present the sheet only once AppKit leaves menu tracking.
                RunLoop.main.perform(inModes:[.default]) { review() }
            }.disabled(!model.canFreeSpace).help(model.trimHelp)
        } label: {
            HStack(spacing:4) {
                Text("Trim")
                Image(systemName:"chevron.down").imageScale(.small)
            }
        }
        .menuStyle(.button).menuIndicator(.hidden).fixedSize()
        .help("Keep the current frame and trim before it (Q) or after it (W). Join adjacent sections here.")
    }

    private func deletion(_ timeline: ReviewMap?) -> some View {
        let estimate = timeline.flatMap { model.entry(for:clip)?.footprint?.trimEstimate(for:$0) }
        let amount = estimate.map { StorageText.size($0.saving) }
        let saving = amount.map { "Free about " + $0 } ?? "Estimate unavailable"
        let count = Spoken.count(clip.edits.removals.count,"excluded section")
        return Button(action:review) {
            HStack(spacing:8) {
                Image(systemName:"trash")
                Text("Delete Excluded Parts…")
                if timeline != nil {
                    Rectangle().frame(width:1,height:15).opacity(0.35)
                    Text(saving).monospacedDigit()
                }
            }
        }
        .buttonStyle(DeckButton(finish:.destructive,compact:true))
        .fixedSize()
        .disabled(!model.canFreeSpace)
        .accessibilityLabel("Delete Excluded Parts…")
        .accessibilityValue(timeline == nil ? "No excluded sections" : count + ". " + saving)
        .accessibilityHint(model.trimHelp)
        .help(model.trimHelp)
    }

    private func actions(withCuts: Bool) -> some View {
        HStack(spacing:tight ? 6 : 9) {
            Button(action:commands { desk.addChapter(model) }) {
                Label("Add Chapter",systemImage:"flag.fill")
            }
            .help("Start a chapter at the playhead and name it. Select an existing start to rename it.")
            .disabled(clip.duration <= 0 || player.auditioning || desk.findingScenes)
            if !pieces.isEmpty {
                editing().disabled(!desk.canCut(model))
            }
            if tight || !withCuts { Spacer(minLength:0) }
            if draft.changing {
                Text("Save or cancel the excerpt first.").font(style.note).foregroundStyle(Enamel.gold)
            }
            Button(action:commands { desk.undo(model) }) {
                if tight || withCuts { Image(systemName:"arrow.uturn.backward") }
                else { Label("Undo",systemImage:"arrow.uturn.backward") }
            }
            .disabled(!desk.canUndo(clip))
            .accessibilityLabel("Undo edit").help("Undo the last saved change  ⌘Z")
            Button(action:commands { desk.redo(model) }) {
                if tight || withCuts { Image(systemName:"arrow.uturn.forward") }
                else { Label("Redo",systemImage:"arrow.uturn.forward") }
            }
            .disabled(!desk.canRedo(clip))
            .accessibilityLabel("Redo edit").help("Redo the last undone change  ⇧⌘Z")
        }
    }

    var body: some View {
        let cuts = clip.edits.cuts
        let timeline = !cuts.isEmpty && !draft.changing && model.ready?.session?.media.playbackLimit == nil
            ? try? ReviewMap(cuts,duration:clip.duration) : nil
        let showDelete = !pieces.isEmpty && clip.portable && model.alternate == nil
        let stacked = tight && timeline != nil && showDelete
        let layout = stacked ? AnyLayout(VStackLayout(spacing:6)) : AnyLayout(HStackLayout(spacing:12))
        layout {
            actions(withCuts:timeline != nil)
            if let timeline {
                HStack(spacing:8) {
                    if !stacked { Spacer(minLength:0) }
                    version(timeline).fixedSize()
                    if !tight || stacked {
                        Text(Paper.clock(timeline.duration,precise:true)).monospacedDigit().foregroundStyle(Enamel.mint)
                            .accessibilityLabel("Edited length " + Spoken.time(timeline.duration,precise:true))
                    }
                    if showDelete {
                        Spacer(minLength:0)
                        deletion(timeline)
                    }
                }
            } else if showDelete {
                deletion(nil)
            }
        }
        .lineLimit(1)
        .buttonStyle(DeckButton(compact:true))
        .disabled(!desk.canEdit(in:model) || draft.changing)
    }
}
