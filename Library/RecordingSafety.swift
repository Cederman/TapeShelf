// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// The action belongs to one open sheet, not a row, window or shortcut.
// A Disarm confirmation must never finish a recording that started meanwhile.
struct StopRequest: Identifiable, Equatable {
    let id = UUID()
    let disarm: Bool
    let quitting: Bool
    enum Change { case pause, resume }
    let change: Change?
    init?(_ value: CaptureProgress, quitting: Bool = false, change: Change? = nil) {
        guard !value.done, value.phase != .finishing, !value.stoppedForSpace else { return nil }
        if change == .pause && value.phase != .writing { return nil }
        if change == .resume && value.phase != .paused && value.phase != .interrupted { return nil }
        self.change = change
        disarm = value.phase == .armed
        self.quitting = quitting
    }
    func applies(to value: CaptureProgress) -> Bool {
        guard let current = Self(value,change:change) else { return false }
        return disarm == current.disarm
    }
}

@MainActor extension Screen {
    var finishReminder: String {
        if capture?.stoppedForSpace == true { return "Stopped to keep disk space free. Stop the player separately." }
        if capture?.stoppedForTime == true { return "Time limit reached. Stop the player separately." }
        if capture?.stoppedForVideoLoss == true { return "Video loss timer reached. Stop the player separately." }
        if capture?.stopReason == CaptureProgress.darkReason { return "Dark picture and low sound. Stop the player separately." }
        return "Idle limit reached. Stop the player separately."
    }

    func declineStop(_ request: StopRequest) {
        guard stopRequest == request else { return }
        stopRequest = nil
        if !request.disarm, capture?.phase == .writing, endRemaining != nil { cancelCountdown() }
    }

    // Let the display sleep. The recorder, its file checks and USB delivery
    // must continue even when the window is covered, minimised or off Space.
    static var recordingActivity: ProcessInfo.ActivityOptions {
        [.userInitiated,.idleSystemSleepDisabled,.suddenTerminationDisabled,.automaticTerminationDisabled]
    }

    // Only actual system sleep takes this path. Display sleep and a locked
    // screen don't send willSleep. Never resume a forced sleep on a stale frame.
    func systemWillSleep() {
        guard hasCapture else { return }
        guard let p = capture, p.phase != .finishing else { return }
        guard p.phase != .paused else { return }
        stopRequest = nil
        resetEndWatch()
        choice.resumeOnPlayback = false
        activeWriter?.suspend(forSleep:true)
        notice = "The Mac went to sleep and interrupted recording. Check playback before resuming."
        resetBlankReading()
    }

    #if PREVIEW_TEST
    func finishCapture() {
        requestStop()
        guard let request = stopRequest else { preconditionFailure("Missing stop confirmation") }
        confirmStop(request)
    }
    #endif
}

struct StopConfirmation: View {
    @ObservedObject var screen: Screen
    let request: StopRequest
    @Environment(\.readingStyle) private var style
    private var paused: Bool { screen.capture?.phase == .paused || screen.capture?.phase == .interrupted }
    private var keepTitle: String {
        if request.disarm { return "Stay Armed" }
        if screen.capture?.phase == .interrupted && screen.choice.resumeOnPlayback { return "Cancel" }
        return paused ? "Keep Paused" : "Keep Recording"
    }
    private var action: String {
        if let change = request.change { return change == .pause ? "Pause Recording" : "Resume Recording" }
        if request.quitting { return request.disarm ? "Disarm and Quit" : "Finish and Quit" }
        return request.disarm ? "Disarm" : "Finish Recording"
    }
    private var heading: String {
        if let change = request.change { return change == .pause ? "Pause recording?" : "Resume recording?" }
        if request.quitting { return request.disarm ? "Disarm and quit?" : "Finish recording and quit?" }
        return request.disarm ? "Disarm recorder?" : "Finish recording?"
    }
    private var explanation: String {
        if request.change == .pause {
            return "You’re watching Replay. Pausing the recording will leave out anything the tape plays until you resume. To pause only what you’re watching, use Pause beside the timeline."
        }
        if request.change == .resume {
            return "Tape Shelf will add the live input to this recording. You can keep watching Replay."
        }
        if request.quitting && !request.disarm {
            let state = paused ? "Recording is paused." : "Tape Shelf keeps recording while you decide."
            return state + " If you quit, Tape Shelf saves and checks the recording first. Stop the tape player separately."
        }
        if request.disarm { return "Disarming clears the lead-in from memory. Nothing has been saved yet." }
        if screen.watchingReplay {
            let state = paused ? "Recording is paused." : "Recording continues while you decide."
            return state + " Finish Recording saves and checks the files. You can keep watching Replay from the same place. Stop the tape player separately."
        }
        if paused { return "Recording is paused. Choose Finish Recording to check the saved parts and close the recording. Stop the player separately." }
        return "Recording continues while you decide. Choose Finish Recording to save and check the files. Stop the player separately."
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:11) {
                if let p = screen.capture { LiveRecordLamp(progress:p) }
                Text(heading)
                    .font(Paper.title(21)).tapeHeading()
                Spacer()
                if let p = screen.capture, !request.disarm {
                    Text(ArchiveSession.time(p.receivedMS)).font(style.label.bold().monospacedDigit())
                        .foregroundStyle(Enamel.muted)
                        .accessibilityLabel("Recorded " + Spoken.time(p.receivedMS))
                }
            }
            Text(explanation).font(style.body).foregroundStyle(Enamel.muted)
                .lineSpacing(2).fixedSize(horizontal:false,vertical:true)
            if screen.choice.seconds > 0, !request.disarm,
               screen.capture?.phase == .writing || screen.capture?.phase == .interrupted {
                Text("The \(StorageText.duration(screen.choice.seconds)) recording limit still applies.")
                    .font(style.label).foregroundStyle(Enamel.gold)
            }
            if screen.capture?.phase == .interrupted, screen.choice.resumeOnPlayback {
                Text("If you cancel, recording can resume when moving video and sound return.")
                    .font(style.label).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            }
            if let p = screen.capture, p.lowSpace && p.phase == .writing {
                Text("Tape Shelf can still stop when disk space is low.").font(style.label)
                    .foregroundStyle(Enamel.gold)
            }
            if let remaining = screen.endRemaining {
                Text("End watch · \(remaining) s left").font(style.label.monospacedDigit()).foregroundStyle(Enamel.gold)
            }
            HStack(spacing:10) {
                Spacer()
                Button(keepTitle) { screen.declineStop(request) }
                    .buttonStyle(DeckButton(finish:.primary,compact:true))
                    .keyboardShortcut(.defaultAction)
                Button(action,role:.destructive) {
                    screen.confirmStop(request)
                }.buttonStyle(DeckButton(compact:true))
                    .disabled(screen.stopRequest != request)
            }.fixedSize(horizontal:false,vertical:true)
        }.padding(22).frame(width:446).background(Enamel.face)
            .foregroundStyle(Enamel.type).environment(\.colorScheme,.dark)
            .onExitCommand { screen.declineStop(request) }
    }
}
