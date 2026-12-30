// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// The last checked take stays available through input changes and Replay.
struct RecordingSummary {
    let id: UUID
    let folder: URL
    let title: String
    let closed: Date
    let duration: Int
    let parts: Int
    let bytes: Int64?
    let reason: String
    let warning: String?

    let sceneScan: LiveChapterScan.Progress?

    init?(_ item: ArchiveSession, folder: URL, bytes: Int64?, sceneScan: LiveChapterScan.Progress? = nil) {
        guard item.finished, item.failure == nil, let date = item.closed else { return nil }
        id = item.id
        self.folder = folder
        self.sceneScan = sceneScan
        title = item.title
        closed = date
        duration = item.lengthMS
        parts = item.segments.count
        self.bytes = bytes.flatMap { $0 > 0 ? $0 : nil }
        switch item.finishReason {
        case CaptureProgress.manualReason: reason = "Stopped manually."
        case CaptureProgress.timeLimitReason: reason = "Time limit reached."
        case StorageBudget.stopNote: reason = "Stopped to keep disk space free."
        case CaptureProgress.videoLossReason: reason = "Video loss timer expired. Check the tape for later scenes."
        case CaptureProgress.idleReason: reason = "Idle timer expired. Check the tape for later scenes."
        case CaptureProgress.darkReason: reason = "Idle timer expired after a dark picture and low sound. Check for later scenes."
        default: reason = ""
        }
        if let cue = ReviewCue(item) {
            warning = cue.message + " · Check near " + ArchiveSession.time(cue.atMS)
        } else if item.captureLog?.issue != nil {
            warning = "Check the signal log in the recording report."
        } else if item.playbackOnlyWarning {
            warning = "Check that the recording shows tape playback."
        } else {
            warning = item.hasIssues ? "Review the input warnings in Archive." : nil
        }
    }
}

@MainActor extension Screen {
    func showRecordingSummary(_ progress: CaptureProgress) {
        guard progress.phase == .verified || progress.phase == .review,
              let item = progress.completedSession, let folder = progress.folder else { return }
        recordingSummary = RecordingSummary(item,folder:folder,bytes:progress.checkedBytes,sceneScan:progress.sceneScan)
    }

    var visibleSummary: RecordingSummary? {
        // Keep the host of a Plan or Stop sheet mounted until it closes.
        guard !archiveWindow, !stopSheetVisible, !watchingReplay, !hasCapture,
              camera == nil, backgroundWork == nil, exportJob == nil, !unsafeRetry else { return nil }
        return recordingSummary
    }

    func reviewSummary(_ id: UUID) {
        guard let result = visibleSummary, result.id == id else { return }
        showShelf?(result.folder)
    }

    func dismissSummary(_ id: UUID) {
        guard recordingSummary?.id == id else { return }
        recordingSummary = nil
        acknowledgeFinish()
    }
}

@MainActor extension ShelfModel {
    // Restore only the exact, checked recording from the normal Archive scan.
    // No disk reads on the main thread and no guesses based on name or date.
    func restoreRecordingSummary() {
        guard screen.recordingSummary == nil, screen.capture == nil,
              let id = screen.pendingRecordingID, let (i,j) = index.positions(id),
              let entry = entries[id], entry.state.canReview,
              let session = entry.session, session.id == id else { return }
        screen.recordingSummary = RecordingSummary(session,folder:index.tapes[i].takes[j].folder,
                                                   bytes:entry.footprint?.bytes)
    }
}

struct RecordingFinishedView: View {
    @ObservedObject var screen: Screen
    let result: RecordingSummary
    @Environment(\.readingStyle) private var style
    @Environment(\.studioCommands) private var commands

    private func figure(_ label: String, _ value: String, spoken: String? = nil) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(style.label).foregroundStyle(Enamel.muted)
            Text(value).font(Paper.title(style.large ? 23 : 21)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.78)
                .accessibilityLabel(spoken ?? value)
        }.frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
    }

    var body: some View {
        let name = screen.titleOnShelf?(result.id,result.folder) ?? result.title
        GeometryReader { geo in
            let tight = geo.size.height < 545 || geo.size.width < 630
            let inset: CGFloat = tight ? 18 : 28
            VStack(alignment:.leading,spacing:tight ? 12 : 19) {
                HStack(spacing:11) {
                    Image(systemName:"checkmark.circle.fill").foregroundStyle(Enamel.mint).accessibilityHidden(true)
                    Text("Recording finished").tapeHeading()
                    Spacer(minLength:0)
                    TapeStripes(height:tight ? 18 : 24)
                }.font(Paper.title(tight ? 25 : 31))
                VStack(alignment:.leading,spacing:5) {
                    Text(name).font(Paper.title(tight ? 20 : 23)).lineLimit(1).truncationMode(.middle).help(name)
                    HStack {
                        Text("Saved " + result.closed.formatted(date:.abbreviated,time:.shortened))
                            .accessibilityLabel("Finished " + result.closed.formatted(date:.long,time:.shortened))
                        if let scan = result.sceneScan {
                            Spacer(minLength:0)
                            SceneScanLabel(scan:scan)
                        }
                    }.font(style.body).foregroundStyle(Enamel.muted)
                }
                HStack(spacing:12) {
                    figure("Duration",result.duration < 1_000 ? Paper.length(result.duration) : ArchiveSession.time(result.duration),
                           spoken:Spoken.time(result.duration,precise:result.duration < 1_000))
                    if let bytes = result.bytes { figure("Size",StorageText.size(bytes)) }
                    figure("Parts verified",String(result.parts))
                }.padding(14).background(Enamel.night,in:RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:7) {
                    if let warning = result.warning {
                        Label(warning,systemImage:"exclamationmark.triangle")
                            .foregroundStyle(Enamel.gold).lineLimit(2).help(warning)
                    }
                    Text((result.reason.isEmpty ? "" : result.reason + " ") + "Stop the tape player separately.")
                        .foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
                }.font(style.body)
                Divider()
                HStack(spacing:10) {
                    Button("Back to Viewfinder",action:commands { screen.dismissSummary(result.id) })
                        .buttonStyle(DeckButton(compact:tight))
                    Spacer(minLength:0)
                    if screen.showShelf != nil {
                        Button(action:commands { screen.reviewSummary(result.id) }) {
                            Label("Review in Archive",systemImage:"books.vertical")
                        }.buttonStyle(DeckButton(finish:.primary,compact:tight))
                        .help("Open this recording in Archive, paused and ready to play")
                    }
                }
            }
            .padding(inset).frame(maxWidth:620,alignment:.leading)
            .background(Enamel.light,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(style.edge,lineWidth:style.stroke))
            .padding(tight ? 12 : 28)
            .frame(width:geo.size.width,height:geo.size.height)
        }.background(Enamel.face).foregroundStyle(Enamel.type).environment(\.colorScheme,.dark)
    }
}
