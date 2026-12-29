// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// A drag lives only in the open window. No project write or history entry
// until mouse-up. Keep pointer updates isolated from the editor layout.
@MainActor final class TrimDrag: ObservableObject {
    struct Draft {
        let edge: TrimEdge
        let clip: TakeLink
        let point: Int
        var boundary: Int
    }
    @Published var preview: Draft?
}

extension ReviewDesk {
    func canCut(_ model: ShelfModel) -> Bool {
        guard self === model.reviewDraft.desk, model.inReview, !model.reviewDraft.changing,
              !model.showingExport, !findingScenes, !model.player.auditioning,
              canEdit(in:model), let clip = model.take, model.player.link == clip.id,
              clip.duration > 40, model.ready?.session?.media.playbackLimit == nil else { return false }
        return true
    }

    private func beforeCut(_ model: ShelfModel) -> TakeLink? {
        guard canCut(model), trimDrag.preview == nil, saveName(model) else { return nil }
        model.player.pause()
        return model.take
    }

    func split(_ model: ShelfModel) {
        guard let clip = beforeCut(model) else { return }
        let point = model.chapterPoint(model.player.editPoint,in:clip)
        guard edit(model,{ try $0.split(at:point,duration:clip.duration) }) else { return }
        guard let pieces = model.take?.edits.sections(duration:clip.duration) else { return }
        // Prefer the newly bounded middle, in either splitting direction.
        let left = pieces.first { $0.range.upperBound == point }
        let right = pieces.first { $0.id == point }
        sectionRange = left?.id == 0 && right?.range.upperBound != clip.duration ? right?.range : left?.range
        model.player.seek(point)
    }

    func toggleSection(_ section: EditSection, in model: ShelfModel) {
        guard let clip = beforeCut(model),
              edit(model,{ try $0.toggle(section,duration:clip.duration) }) else { return }
        sectionRange = model.take?.edits.sections(duration:clip.duration).first { $0.range.contains(section.id) }?.range
    }

    func join(at ms: Int, in model: ShelfModel) {
        guard let clip = beforeCut(model), clip.edits.splits?.contains(ms) == true else { return }
        let pieces = clip.edits.sections(duration:clip.duration)
        guard pieces.contains(where:{ !$0.excluded && $0.id == ms }),
              pieces.contains(where:{ !$0.excluded && $0.range.upperBound == ms }),
              edit(model,{ $0.join(at:ms) }) else { return }
        sectionRange = model.take?.edits.sections(duration:clip.duration).first { $0.range.contains(ms) }?.range
    }

    func trimToPlayhead(_ edge: TrimEdge, in model: ShelfModel) {
        guard let clip = beforeCut(model) else { return }
        let point = model.chapterPoint(model.player.editPoint,in:clip)
        let boundary = edge == .start ? point : min(clip.duration,point+40)
        _ = trim(edge,to:boundary,clip:clip,in:model)
    }

    private func trim(_ edge: TrimEdge, to ms: Int, clip: TakeLink, in model: ShelfModel) -> Bool {
        guard model.take == clip, canCut(model),
              edit(model,{ try $0.trim(edge,to:ms,duration:clip.duration) }) else { return false }
        sectionRange = nil
        return true
    }

    func beginTrim(_ edge: TrimEdge, in model: ShelfModel, from ms: Int) {
        guard let clip = beforeCut(model) else { return }
        trimDrag.preview = .init(edge:edge,clip:clip,point:model.player.point,boundary:ms)
    }

    func moveTrim(to ms: Int, in model: ShelfModel) {
        guard let drag = trimDrag.preview else { return }
        let length = drag.clip.duration
        let boundary = min(length,max(0,ms >= length ? length : (ms+20)/40*40))
        guard boundary != drag.boundary else { return }
        trimDrag.preview?.boundary = boundary
        if model.player.edited == nil {
            let frame = drag.edge == .start ? boundary : max(0,boundary-1)/40*40
            model.player.seek(frame)
        }
    }

    @discardableResult
    func finishTrim(_ model: ShelfModel, commit: Bool) -> Bool {
        guard let drag = trimDrag.preview else { return false }
        trimDrag.preview = nil
        guard self === model.reviewDraft.desk, model.player.link == drag.clip.id else { return true }
        if !commit || !trim(drag.edge,to:drag.boundary,clip:drag.clip,in:model) {
            model.player.seek(drag.point)
        }
        return true
    }
}
