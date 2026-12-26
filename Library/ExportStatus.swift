// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

extension MovieProgress {
    // Validation reserves its last step for writing and publishing the output.
    var savingFiles: Bool { stage == .validate && total > 0 && done == total-1 }
    var spokenProgress: String {
        if cancelling { return "Stopping the export. Originals stay unchanged." }
        if lossless && stage != .copy {
            if stage == .published { return "MKV checked and saved" }
            if stage == .prepare { return "Preparing the lossless MKV" }
            return "\(percent) percent overall. Step \(pass) of 3. " + detail
        }
        if stage == .prepare { return "Reading clips" }
        if stage == .published { return "File and timing notes saved" }
        if savingFiles { return "Step 3 of 3. Saving MP4 and timing notes." }
        let count = stage == .validate ? "\(done) of \(max(0,total-1)) original parts checked" :
            Spoken.time(done,precise:total < 1000) + " of " + Spoken.time(total,precise:total < 1000)
        return "\(percent) percent overall. Step \(pass) of 3. " + detail + ". " + count
    }
}

// A single track with square joins. Masking the entire colour strip keeps
// the section boundaries fixed as the end of the fill moves across them.
struct PassLine: View {
    let value: MovieProgress
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment:.leading) {
                Paper.kraft
                HStack(spacing:0) {
                    Sleeve.red
                    Enamel.gold
                    Sleeve.teal
                }
                .mask(alignment:.leading) {
                    Rectangle().frame(width:geo.size.width*value.overall)
                }
            }
            .clipShape(Capsule())
            .overlay {
                if style.strong { Capsule().strokeBorder(Sleeve.ink,lineWidth:1) }
            }
            .animation(reduced || value.cancelling ? nil : .linear(duration:value.stage == .published ? 0.48 : 0.22),value:value.overall)
        }
        .frame(height:8)
        .accessibilityHidden(true)
    }
}

struct ExportMeter: View {
    let value: MovieProgress
    var unchanged = 0
    var stopped = false
    var wide = false
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var stage: Int { value.pass }
    private var heading: String {
        if stopped { return "Stopped at step \(stage) of 3" }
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
        case .published: return "Export complete"
        }
    }
    private var amount: String {
        if value.stage == .prepare || value.stage == .published || value.savingFiles { return "" }
        if value.lossless && value.stage != .copy { return "" }
        guard value.total > 0 else { return "Reading clips" }
        switch value.stage {
        case .convert,.copy,.decode:
            return ArchiveSession.time(value.done) + " / " + ArchiveSession.time(value.total)
        case .validate: return "\(value.done) of \(max(0,value.total-1)) checked"
        default: return value.detail
        }
    }
    private var label: String {
        if stopped || value.cancelling || value.stage == .prepare || value.stage == .published { return heading }
        return "\(stage)/3  \(heading)"
    }
    private var percentage: String { "\(value.percent)%" }
    private var reading: String {
        if stopped { return "The originals are unchanged." }
        return value.spokenProgress + (unchanged >= 15 && !value.cancelling && value.stage != .published ? ". No change for \(unchanged) seconds." : "")
    }
    var body: some View {
        HStack(spacing:11) {
            DeckCartridge(progress:nil,export:value)
                .frame(width:wide ? 116 : 84,height:wide ? 59 : 43)
                .shadow(color:Paper.shade.opacity(0.17),radius:2,y:2)
            VStack(alignment:.leading,spacing:wide ? 6 : 4) {
                HStack(spacing:4) {
                    Text(label).font(style.label.weight(.semibold))
                    Spacer(minLength:0)
                    if value.total > 0 && !stopped && !value.cancelling {
                        Text(percentage).font(style.label.bold()).fixedSize()
                            .contentTransition(reduced ? .identity : .numericText(value:Double(value.percent)))
                            .animation(reduced ? nil : TapeMotion.hover,value:percentage)
                    }
                }
                PassLine(value:value)
                HStack(spacing:6) {
                    if stopped || value.cancelling {
                        Text("Originals stay unchanged")
                    } else if value.stage == .published {
                        Text(value.lossless ? "Tracks and chapters checked" : "Playback and originals checked")
                    } else if unchanged >= 15 {
                        Text("No progress change for \(unchanged) s").foregroundStyle(Sleeve.red)
                    } else {
                        if value.savingFiles {
                            Text("Finishing file checks")
                        } else if value.stage != .prepare {
                            Text(value.detail).truncationMode(.tail)
                        } else {
                            Text("Reading the recording")
                        }
                        Spacer(minLength:0)
                        Text(amount).fixedSize().layoutPriority(1)
                    }
                }.font(style.note).foregroundStyle(Sleeve.muted)
            }
        }
        .lineLimit(1).minimumScaleFactor(0.88).monospacedDigit()
        .reading(heading,reading,live:true)
        .help("\(label) · \(reading) Each step fills a third of the bar.")
    }
}

// Read actual progress only while the window can be seen. The export
// continues independently when the user hides the app.
struct ExportTimeline<Content: View>: View {
    let job: ReviewJob
    var showStallTime = false
    var finished: MovieProgress?
    @ViewBuilder let content: (MovieProgress,Int) -> Content
    @State private var reading: (id:ObjectIdentifier,value:MovieProgress)?
    @State private var visible = false
    @State private var age = 0

    var body: some View {
        let id = ObjectIdentifier(job)
        let active = visible && finished == nil
        let value = finished ?? (active && reading?.id == id ? reading?.value ?? job.progress : job.progress)
        content(value,active ? age : 0)
            .background(WindowObserver(visible:$visible))
            .task(id:active ? id : nil) {
                guard active else { return }
                for await next in job.readings() {
                    guard !Task.isCancelled else { break }
                    if reading?.id != id || reading?.value != next {
                        age = max(0,Int(ProcessInfo.processInfo.systemUptime-job.lastProgressTime))
                        reading = (id,next)
                    }
                    if next.cancelling || next.stage == .published { break }
                }
            }
            .task(id:active && showStallTime ? value : nil) {
                guard active, showStallTime, !value.cancelling, value.stage != .published else { return }
                let start = job.lastProgressTime
                do {
                    let delay = 15-(ProcessInfo.processInfo.systemUptime-start)
                    if delay > 0 { try await Task.sleep(for:.seconds(delay)) }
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
    var summary: ExportSummary?
    var rehearsal = false
    var dismiss: (() -> Void)?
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
        if let summary { details(summary) }
        else if file.pathExtension.lowercased() == "mkv" {
            HStack(spacing:12) {
                Label("MKV checked and saved",systemImage:"checkmark.circle.fill")
                    .font(style.title).foregroundStyle(Sleeve.teal).tapeHeading()
                Text(file.lastPathComponent).font(style.label).lineLimit(1).help(file.path)
                Spacer(minLength:0)
                actions(compact:false)
            }
        } else { mp4 }
    }

    private func details(_ summary: ExportSummary) -> some View {
        let folder = file.deletingLastPathComponent()
        let stats = [Paper.clock(summary.durationMS,precise:summary.durationMS < 60_000),
                     summary.bytes.map(StorageText.size),Spoken.count(summary.chapters,"chapter")]
        let edits = [summary.clips > 1 ? Spoken.count(summary.clips,"clip") : nil,
                     summary.excerpt ? "Selected range" : nil,
                     summary.cuts > 0 ? Spoken.count(summary.cuts,"cut") : nil].compactMap { $0 }
        return VStack(alignment:.leading,spacing:15) {
            Text(summary.lossless ? "MKV saved" : "MP4 saved").font(style.pageTitle).tapeHeading()
            VStack(alignment:.leading,spacing:5) {
                if summary.lossless {
                    Text(file.lastPathComponent).font(style.title).help(file.path)
                } else { movieLabel }
                Label(folder.lastPathComponent,systemImage:"folder")
                    .font(style.label).lineLimit(2).truncationMode(.middle)
                    .foregroundStyle(Enamel.muted).help(folder.path)
                    .accessibilityLabel("Folder, " + folder.path)
            }
            VStack(alignment:.leading,spacing:4) {
                Text(stats.compactMap { $0 }.joined(separator:"   ·   ")).monospacedDigit()
                    .help("Duration " + Paper.clock(summary.durationMS,precise:true))
                if !edits.isEmpty { Text(edits.joined(separator:"   ·   ")).foregroundStyle(Enamel.muted) }
            }
            ViewThatFits(in:.horizontal) {
                actions(compact:false).fixedSize()
                actions(compact:true).fixedSize()
            }
            .disabled(rehearsal)
            if let handoffNotice {
                Text(handoffNotice).foregroundStyle(Enamel.gold)
            } else if !summary.lossless {
                Text("Drag the MP4 name into an editor. The timing notes are in the same folder.")
                    .font(style.label).foregroundStyle(Enamel.muted)
            }
        }
        .fixedSize(horizontal:false,vertical:true)
        .task(id:file) {
            if !summary.lossless && !rehearsal { concat = EditorHandoff.concatApplication }
        }
    }

    private var movieLabel: some View {
        Label(file.lastPathComponent,systemImage:"hand.draw")
            .font(summary == nil ? style.label : style.title)
            .lineLimit(summary == nil ? 1 : 2).truncationMode(.middle)
            .foregroundStyle(summary == nil ? Sleeve.muted : Enamel.type)
            .contentShape(Rectangle())
            .onDrag {
                guard !rehearsal else { return NSItemProvider() }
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

    private var mp4: some View {
        VStack(alignment:.leading,spacing:3) {
            HStack(spacing:12) {
                SleeveArrival(confirmed:true,small:true)
                    .scaleEffect(0.56).frame(width:58,height:43)
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3) {
                    Text("MP4 checked and ready").font(style.title).foregroundStyle(Sleeve.teal).tapeHeading()
                    movieLabel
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
            if let dismiss {
                Button("Done",action:dismiss).buttonStyle(PaperKey(compact:true))
                    .accessibilityLabel("Dismiss export confirmation")
            }
        }
    }
}
