// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

extension CameraMovieStatus {
    var title: String {
        switch phase {
        case .preparing: "Starting movie"
        case .recording: "Recording"
        case .finishing: "Checking movie"
        case .saved: "Movie saved"
        case .interrupted: "Movie interrupted"
        case .failed: "Movie failed"
        }
    }
}

struct CameraMovieControls: View {
    @ObservedObject var screen: Screen
    @ObservedObject var camera: CameraPreview
    @Environment(\.readingStyle) private var style
    @Environment(\.studioCommands) private var commands
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private func progress(_ movie: CameraMovieStatus) -> some View {
        let seconds = Int(movie.seconds)
        let clock = String(format:"%02d:%02d:%02d",seconds/3600,seconds/60%60,seconds%60)
        return VStack(alignment:.leading,spacing:4) {
            Label(movie.title,systemImage:movie.busy ? "record.circle" : movie.phase == .saved ? "checkmark.circle" : "exclamationmark.triangle")
                .font(style.label.bold()).foregroundStyle(movie.phase == .saved ? Enamel.mint : Enamel.gold)
            if let issue = movie.issue {
                Text(issue.rawValue).font(style.note).foregroundStyle(Enamel.type)
                    .fixedSize(horizontal:false,vertical:true)
            } else {
                Text(clock+" · "+Spoken.count(movie.frames,"frame")).monospacedDigit().font(style.note).foregroundStyle(Enamel.muted)
                    .accessibilityLabel(Spoken.time(seconds*1000)+", "+Spoken.count(movie.frames,"frame"))
            }
        }.accessibilityElement(children:.combine)
    }

    var body: some View {
        HStack(spacing:10) {
            if let movie = screen.movie {
                progress(movie)
                if movie.busy {
                    Button(action:commands { screen.finishMovie() }) {
                        Label("Stop",systemImage:"stop.fill")
                    }.buttonStyle(PaperKey()).fixedSize().disabled(movie.phase == .finishing)
                        .accessibilityLabel("Stop recording and save movie")
                } else {
                    if let file = movie.file {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                            Label("Show in Finder",systemImage:"folder").labelStyle(.iconOnly)
                        }.buttonStyle(InstrumentButton()).help("Show movie in Finder")
                    }
                    Button("Done") { screen.movie = nil }.buttonStyle(DeckButton(compact:true)).fixedSize()
                }
            } else {
                let reason = screen.movieBlocker
                RecordKey(title:"Record…",action:commands(screen.recordMovie)).fixedSize()
                    .disabled(reason != nil).keyboardShortcut("r",modifiers:.command)
                    .accessibilityLabel("Record a QuickTime movie")
                    .help(reason ?? "Choose a folder for a local test movie. Keep \(screen.storageReserveGB) GB free.  ⌘R")
                VStack(alignment:.leading,spacing:3) {
                    Text("Experimental · QuickTime").font(style.label.bold()).foregroundStyle(Enamel.gold)
                    Text(reason ?? (camera.audio == nil ? "Video only · Outside Archive" : "Video and audio · Outside Archive"))
                        .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
                }.accessibilityElement(children:.combine)
            }
        }
        .onChange(of:screen.movie?.phase) { _,_ in
            if voiceOver, NSApp.isActive, let movie = screen.movie {
                AccessibilityNotification.Announcement(movie.title+". "+(movie.issue?.rawValue ?? "")).post()
            }
        }
        .alert("Finish the movie before closing?",isPresented:$screen.confirmMovieStop) {
            Button("Finish Movie") { screen.finishMovie() }
            Button("Keep Recording",role:.cancel) {}
        } message: { Text("Tape Shelf will stay open while it saves and checks the file.") }
    }
}
