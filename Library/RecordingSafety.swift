// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// The action belongs to one open sheet, not a row, window or shortcut.
// A Disarm confirmation must never finish a recording that started meanwhile.
struct StopRequest: Identifiable, Equatable {
    let id = UUID()
    let disarm: Bool
    init?(_ value: CaptureProgress) {
        guard !value.done, value.phase != .finishing, !value.stoppedForSpace else { return nil }
        disarm = value.phase == .armed
    }
    func applies(to value: CaptureProgress) -> Bool {
        guard let current = Self(value) else { return false }
        return disarm == current.disarm
    }
}

@MainActor extension Screen {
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
        return paused ? "Keep Paused" : "Keep Recording"
    }
    private var explanation: String {
        if request.disarm { return "Disarming clears the lead-in from memory. Nothing has been saved yet." }
        if paused { return "Recording is paused. Choose Finish Recording to check the saved parts and close the recording. Stop the player separately." }
        return "Tape Shelf keeps recording while this window is open. Choose Finish Recording to save and check the files. Stop the player separately."
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:11) {
                if let p = screen.capture { LiveRecordLamp(progress:p) }
                Text(request.disarm ? "Disarm recorder?" : "Finish recording?")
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
            if let p = screen.capture, p.lowSpace && p.phase == .writing {
                Text("Tape Shelf can still stop when disk space is low.").font(style.label)
                    .foregroundStyle(Enamel.gold)
            }
            if let remaining = screen.endRemaining {
                Text("Idle timer · \(remaining) s left").font(style.label.monospacedDigit()).foregroundStyle(Enamel.gold)
            }
            HStack(spacing:10) {
                Spacer()
                Button(keepTitle) { screen.stopRequest = nil }
                    .buttonStyle(DeckButton(finish:.primary,compact:true))
                    .keyboardShortcut(.cancelAction)
                Button(request.disarm ? "Disarm" : "Finish Recording",role:.destructive) {
                    screen.confirmStop(request)
                }.buttonStyle(DeckButton(compact:true))
                    .disabled(screen.stopRequest != request)
            }.fixedSize(horizontal:false,vertical:true)
        }.padding(22).frame(width:446).background(Enamel.face)
            .foregroundStyle(Enamel.type).environment(\.colorScheme,.dark)
    }
}
