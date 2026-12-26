// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

extension MovieProgress {
    // Validation reserves its last step for writing and publishing the output.
    var savingFiles: Bool { stage == .validate && total > 0 && done == total-1 }
    var spokenProgress: String {
        if cancelling { return "Stopping the export. Originals stay unchanged." }
        if lossless {
            if stage == .published { return "MKV checked and saved" }
            if stage == .prepare { return "Preparing the lossless MKV" }
            return "Step \(pass) of 3, \(Int(fraction*100)) percent. " + detail
        }
        if stage == .prepare { return "Reading clips" }
        if stage == .published { return "File and timing notes saved" }
        if savingFiles { return "Step 3 of 3. Saving MP4 and timing notes." }
        let count = stage == .validate ? "\(done) of \(max(0,total-1)) original parts checked" :
            Spoken.time(done,precise:total < 1000) + " of " + Spoken.time(total,precise:total < 1000)
        return "Step \(pass) of 3, \(Int(fraction*100)) percent. " + detail + ". " + count
    }
}

// One stripe per pass. The head stops when the measurement stops and
// disappears on cancellation. Completed passes have a check at the end.
private struct PassLine: View {
    let value: MovieProgress
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    private func lane(_ n: Int) -> some View {
        let share = value.fill(n)
        let ink = [Sleeve.red,Enamel.gold,Sleeve.teal][n-1]
        let active = value.pass == n && !value.cancelling && value.stage != .published && value.total > 0
        let done = n < value.pass || value.stage == .published
        return GeometryReader { geo in
            let length = geo.size.width
            let x = share*length
            ZStack(alignment:.leading) {
                Capsule().fill(Paper.kraft)
                Capsule().fill(ink).frame(width:x)
                if style.strong {
                    Capsule().strokeBorder(Sleeve.ink,lineWidth:1)
                }
                if active && share > 0 {
                    Circle().fill(ink).frame(width:10,height:10)
                        .overlay(Circle().fill(.white).padding(3))
                        .offset(x:min(max(0,length-10),max(0,x-6)))
                }
                if done {
                    Image(systemName:"checkmark.circle.fill").font(.system(size:12,weight:.bold))
                        .foregroundStyle(ink).background(Circle().fill(Paper.sheet))
                        .offset(x:max(0,length-12))
                }
            }.frame(height:6).frame(maxHeight:.infinity)
                .animation(reduced || value.cancelling ? nil : .linear(duration:0.18),value:share)
        }.frame(height:12)
    }
    var body: some View {
        HStack(spacing:5) {
            ForEach(1...3,id:\.self) { n in lane(n) }
        }.accessibilityHidden(true)
    }
}

struct ExportMeter: View {
    let value: MovieProgress
    var unchanged = 0
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var stage: Int { value.pass }
    private var heading: String {
        if value.cancelling { return "Cancelling export…" }
        switch value.stage {
        case .prepare: return value.lossless ? "Preparing MKV" : "Preparing MP4"
        case .checkSource: return "Checking capture"
        case .copy: return "Copying original tracks"
        case .convert: return "Making MP4"
        case .decode: return "Checking playback"
        case .validate:
            if value.lossless { return value.savingFiles ? "Saving MKV" : "Checking MKV" }
            return value.savingFiles ? "Saving MP4 and timing notes" : "Verifying originals"
        case .published: return value.lossless ? "MKV ready" : "MP4 ready"
        }
    }
    private var amount: String {
        if value.lossless && value.stage != .copy { return "" }
        guard value.total > 0 else { return "Reading clips" }
        switch value.stage {
        case .convert,.copy,.decode:
            return ArchiveSession.time(value.done) + " / " + ArchiveSession.time(value.total)
        case .validate: return value.savingFiles ? "" : "\(value.done) of \(max(0,value.total-1)) checked"
        default: return value.detail
        }
    }
    private var label: String {
        if value.stage == .prepare || value.stage == .published { return heading }
        return "\(stage)/3  \(heading)"
    }
    private var percentage: String { "\(Int(value.fraction*100))%" }
    private var reading: String {
        value.spokenProgress + (unchanged >= 15 && !value.cancelling && value.stage != .published ? ". No change for \(unchanged) seconds." : "")
    }
    var body: some View {
        HStack(spacing:11) {
            DeckCartridge(progress:nil,exportTurn:value.reelShare*1080,exportShare:value.reelShare)
                .frame(width:84,height:43)
                .shadow(color:Paper.shade.opacity(0.17),radius:2,y:2)
            VStack(alignment:.leading,spacing:2) {
                HStack(spacing:4) {
                    Text(label).font(style.label.weight(.semibold))
                    Spacer(minLength:0)
                    if value.total > 0 && value.stage != .published && !value.cancelling {
                        Text(percentage).font(style.label.bold()).fixedSize()
                            .contentTransition(reduced ? .identity : .numericText(value:value.fraction))
                            .animation(reduced ? nil : TapeMotion.hover,value:percentage)
                    }
                }
                PassLine(value:value)
                HStack(spacing:6) {
                    if value.cancelling {
                        Text("Originals stay unchanged")
                    } else if unchanged >= 15 && value.stage != .published {
                        Text("No progress change for \(unchanged) s").foregroundStyle(Sleeve.red)
                    } else {
                        if value.stage != .prepare && value.stage != .published && !value.savingFiles {
                            Text(value.detail).truncationMode(.tail)
                        }
                        Spacer(minLength:0)
                        Text(amount).fixedSize().layoutPriority(1)
                    }
                }.font(style.note).foregroundStyle(Sleeve.muted)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.88).monospacedDigit()
        .reading(heading,reading,live:true)
        .help("\(label) · \(reading) The percentage shows progress for this step.")
    }
}

// Read actual progress only while the window can be seen. The export
// continues independently when the user hides the app.
struct ExportTimeline<Content: View>: View {
    let job: ReviewJob
    var showStallTime = false
    @ViewBuilder let content: (MovieProgress,Int) -> Content
    @State private var reading: (id:ObjectIdentifier,value:MovieProgress)?
    @State private var visible = false
    @State private var age = 0

    var body: some View {
        let id = ObjectIdentifier(job)
        let value = visible && reading?.id == id ? reading?.value ?? job.progress : job.progress
        content(value,age)
            .background(WindowObserver(visible:$visible))
            .task(id:visible ? id : nil) {
                guard visible else { return }
                for await next in job.readings() {
                    guard !Task.isCancelled else { break }
                    if reading?.id != id || reading?.value != next {
                        age = 0
                        reading = (id,next)
                    }
                    if next.cancelling || next.stage == .published { break }
                }
            }
            .task(id:visible && showStallTime ? value : nil) {
                guard visible, showStallTime, !value.cancelling, value.stage != .published else { return }
                let start = ProcessInfo.processInfo.systemUptime
                do {
                    try await Task.sleep(for:.seconds(15))
                    while !Task.isCancelled {
                        age = Int(ProcessInfo.processInfo.systemUptime-start)
                        try await Task.sleep(for:.seconds(1))
                    }
                } catch {}
            }
    }
}

struct ExportStatus: View {
    let job: ReviewJob
    var body: some View {
        ExportTimeline(job:job,showStallTime:true) { value,age in
            HStack(spacing:12) {
                ExportMeter(value:value,unchanged:age)
                Button("Cancel Export") { job.cancel() }.fixedSize()
                    .buttonStyle(PaperKey(compact:true))
                    .help("Stop this export. The originals stay unchanged.")
                    .disabled(value.cancelling || value.stage == .published)
            }
        }
    }
}

// Only created by the successful publication branches in both windows.
struct MovieReceipt: View {
    let file: URL
    var dismiss: () -> Void
    @Environment(\.readingStyle) private var style
    @State private var concat: URL?
    @State private var handoffNotice: String?

    private var dropInstruction: String {
        "Drag the MP4 into your editor and keep it in this folder so the editor can find it later."
    }

    private func openConcat() {
        guard let app = EditorHandoff.concatApplication else {
            concat = nil
            handoffNotice = "Concat is unavailable. Use Show in Finder to locate the MP4."
            return
        }
        handoffNotice = nil
        NSWorkspace.shared.openApplication(at:app,configuration:NSWorkspace.OpenConfiguration()) { _,error in
            if error != nil {
                Task { @MainActor in
                    handoffNotice = "Concat couldn’t open. Use Show in Finder to locate the MP4."
                }
            }
        }
    }

    var body: some View {
        if file.pathExtension.lowercased() == "mkv" {
            HStack(spacing:12) {
                Label("MKV checked and saved",systemImage:"checkmark.circle.fill")
                    .font(style.title).foregroundStyle(Sleeve.teal).tapeHeading()
                Text(file.lastPathComponent).font(style.label).lineLimit(1).help(file.path)
                Spacer(minLength:0)
                actions(compact:false)
            }
        } else { mp4 }
    }

    private var mp4: some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:12) {
                SleeveArrival(confirmed:true,small:true)
                    .scaleEffect(0.56).frame(width:58,height:43)
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text("MP4 checked and ready").font(style.title).foregroundStyle(Sleeve.teal).tapeHeading()
                    Label(file.lastPathComponent,systemImage:"hand.draw")
                        .font(style.label).lineLimit(1).truncationMode(.middle).foregroundStyle(Sleeve.muted)
                        .contentShape(Rectangle())
                        .onDrag {
                            if let provider = EditorHandoff.dragProvider(for:file) {
                                handoffNotice = nil
                                return provider
                            }
                            handoffNotice = "Couldn’t find the MP4 at its saved location."
                            return NSItemProvider()
                        }
                        .accessibilityLabel("Exported MP4, \(file.lastPathComponent)")
                        .accessibilityHint("Drag into an editor or use Show in Finder to locate the file.")
                        .help(file.path)
                }
                Spacer(minLength:0)
                ViewThatFits(in:.horizontal) {
                    actions(compact:false).fixedSize()
                    actions(compact:true).fixedSize()
                }
            }
            Text(handoffNotice ?? dropInstruction)
                .font(style.note).foregroundStyle(handoffNotice == nil ? Sleeve.muted : Sleeve.red)
                .fixedSize(horizontal:false,vertical:true)
                .accessibilityAddTraits(handoffNotice == nil ? [] : .updatesFrequently)
        }
        .task(id:file) {
            handoffNotice = nil
            concat = EditorHandoff.concatApplication
        }
        .id(file)
    }

    private func actions(compact: Bool) -> some View {
        HStack(spacing:compact ? 5 : 12) {
            if file.pathExtension == "mp4" && concat != nil {
                Button(action:openConcat) {
                    if compact { Image(systemName:"arrow.up.right.square") }
                    else { Text("Open Concat") }
                }
                .buttonStyle(PaperKey(compact:true))
                .accessibilityLabel("Open Concat")
                .help("Open Concat, then drag the MP4 into its window.")
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                if compact { Image(systemName:"folder") }
                else { Text("Show in Finder") }
            }
            .buttonStyle(PaperKey(compact:true,emphasized:true))
            .accessibilityLabel(file.pathExtension == "mkv" ? "Show exported MKV in Finder" : "Show exported MP4 in Finder")
            .help("Show in Finder")
            Button("Done",action:dismiss).buttonStyle(PaperKey(compact:true))
                .accessibilityLabel("Dismiss export confirmation")
        }
    }
}
