// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// The job and its result belong to Archive. They can outlive the review
// that started them, including when returning to the shelf.
struct ArchiveExport {
    enum Outcome: Equatable {
        case saved(ExportSummary)
        case cancelled
        case failed(String)

        var feedback: ExportFeedback {
            switch self {
            case .saved(let summary): return summary.lossless ? .mkv : .mp4
            case .cancelled: return .cancelled
            case .failed: return .failed
            }
        }

        var stopped: String? {
            switch self {
            case .saved: return nil
            case .cancelled: return "Export cancelled"
            case .failed: return "Export failed"
            }
        }
    }

    let job: ReviewJob
    let title: String
    var rehearsal = false
    var minimized = false
    private(set) var outcome: Outcome?
    private(set) var power = TubeTransition(start:Date.timeIntervalSinceReferenceDate,closing:nil)

    func transition(at now: TimeInterval, reduced: Bool) -> TubeTransition? {
        guard !reduced, now < power.start+power.duration else { return nil }
        return power
    }

    mutating func finish(_ result: Outcome, at now: TimeInterval = Date.timeIntervalSinceReferenceDate) {
        guard outcome == nil else { return }
        outcome = result
        power = power.switchOff(job.progress,at:now)
    }
}

struct ArchiveExportView: View {
    @ObservedObject var model: ShelfModel
    let page: ArchiveExport
    @Environment(\.studio) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.readingStyle) private var style
    @State private var retired: TimeInterval?

    private var transition: TubeTransition? {
        guard retired != page.power.start else { return nil }
        return page.transition(at:Date.timeIntervalSinceReferenceDate,reduced:reduced)
    }

    private func review() {
        guard studio == nil || studio?.page == .archive else { return }
        model.returnToReview(page.job)
    }

    var body: some View {
        ExportTimeline(job:page.job,showStallTime:true,finished:page.power.closing) { value,age in
            VStack(spacing:0) {
                HStack(spacing:18) {
                    ExportMeter(value:value,unchanged:age,stopped:page.outcome?.stopped != nil,wide:true)
                    Group {
                        if page.outcome == nil {
                            Button("Cancel Export") { page.job.cancel() }
                                .disabled(value.cancelling || value.stage == .published)
                                .help("Stop this export. The originals stay unchanged.")
                        } else {
                            Button(model.exportReturnTitle,action:review).keyboardShortcut(.cancelAction)
                                .help(model.inReview ? "Return to the paused recording  Esc" : "Return to your tapes  Esc")
                        }
                    }
                    .fixedSize().frame(width:style.large ? 134 : 116,alignment:.trailing)
                }
                .buttonStyle(PaperKey(compact:true))
                .foregroundStyle(Enamel.type)
                .padding(.horizontal,Enamel.gutter).padding(.vertical,14)
                .background(Paper.recess)
                Divider()
                RoomCaption(progress:page.outcome == nil ? value : nil,transition:transition) {
                    Text(page.title).font(style.title).foregroundStyle(Enamel.muted)
                        .lineLimit(2).truncationMode(.middle).help(page.title)
                    switch page.outcome {
                    case .saved(let summary):
                        MovieReceipt(file:summary.file,summary:summary,rehearsal:page.rehearsal)
                    case .cancelled:
                        Text("Export cancelled").font(style.pageTitle).tapeHeading()
                        Text("No new movie was saved.")
                    case .failed(let reason):
                        Text("Export failed").font(style.pageTitle).tapeHeading()
                        Text(reason).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    case nil:
                        ExportLegend(value:value)
                        Button(model.exportReturnTitle,action:review).keyboardShortcut(.cancelAction)
                            .buttonStyle(DeckButton(finish:.glass,compact:true))
                            .help("Keep exporting in the background  Esc")
                    }
                    if let notice = model.notice {
                        Text(notice).font(style.label).foregroundStyle(Enamel.gold)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
            }
        }
        .task(id:page.power.start) {
            guard let power = transition else { return }
            let elapsed = Date.timeIntervalSinceReferenceDate-power.start
            if elapsed < 0.2, studio?.page == .archive, !model.player.running, !model.player.auditioning {
                model.screen.tubeSound.play(power.closing == nil ? .start : .stop,screen:model.screen)
            }
            do {
                try await Task.sleep(for:.seconds(max(0,power.duration-elapsed)))
                retired = power.start
            } catch {}
        }
        .onDisappear { model.screen.tubeSound.silence() }
    }
}

struct ExportLegend: View {
    let value: MovieProgress
    @Environment(\.readingStyle) private var style

    var body: some View {
        let steps = value.lossless ? ["Prepare","Copy tracks","Verify MKV"] :
            ["Make MP4","Check playback","Verify originals"]
        let format = value.lossless ? "MKV" : "MP4"
        Text(value.cancelling ? "Cancelling…" : "Exporting " + format)
            .font(style.pageTitle).tapeHeading()
        VStack(alignment:.leading,spacing:10) {
            ForEach(steps.indices,id:\.self) { i in
                let finished = value.pass > i+1 || value.stage == .published
                let active = value.pass == i+1 && !finished
                HStack(spacing:9) {
                    Image(systemName:finished ? "checkmark.circle.fill" : active ? "circle.inset.filled" : "circle")
                        .foregroundStyle(finished || active ? Enamel.stripe[i] : Enamel.muted).frame(width:16)
                    Text(steps[i]).fontWeight(active ? .semibold : .regular)
                        .foregroundStyle(active ? Enamel.type : Enamel.muted)
                }
            }
        }
        .font(style.body)
        .fixedSize(horizontal:false,vertical:true)
        .accessibilityHidden(true)
    }
}
