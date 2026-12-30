// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// A read-only summary on the same clock the encoder uses. Never infer edits
// from the live list of suggestions or apply an unrelated saved range.
struct MoviePreflight {
    let length: Int
    let cuts: [ReviewedCut]
    let chapters: [MovieChapter]
    var opening: Bool { (chapters.first?.movieMS ?? 0) > 0 }
    let firstRetainedMS: Int

    init(_ clip: TakeLink, captured: [Int]) throws {
        let plan = clip.edits
        try plan.checked(duration:clip.duration,marks:captured+clip.moments.map(\.atMS))
        cuts = plan.cuts
        let timeline = try ReviewMap(cuts,duration:clip.duration)
        length = timeline.duration
        firstRetainedMS = timeline.retainedPoint(0)
        // A head cut can turn a subsequent marker into the movie opening.
        // Number that copy on the movie clock without editing the project.
        let named = ApprovedChapter.numbered(plan.chapters,origin:firstRetainedMS)
        chapters = try MovieChapter.mapped(named,duration:clip.duration,cuts:cuts)
    }

    static func verified(_ snapshot: TakeLink, current: TakeLink?, session: ArchiveSession?) throws -> ArchiveSession {
        guard let current, snapshot == current, let session, session.finished, current.key != nil,
              current.matches(session), current.duration == session.lengthMS else {
            throw ArchiveError("This capture changed. Reopen it and check the export settings.")
        }
        return session
    }

    static func request(_ snapshot: TakeLink, current: TakeLink?, session: ArchiveSession?,
                        excerpt: ClipRange? = nil) throws -> MovieSelection {
        let session = try verified(snapshot,current:current,session:session)
        if let reason = session.media.playbackLimit { throw ArchiveError(reason) }
        if let excerpt {
            _ = try excerpt.checked(snapshot.duration)
            return MovieSelection(snapshot.folder,session:session,range:excerpt)
        }
        let check = try MoviePreflight(snapshot,captured:session.moments.map(\.atMS))
        return MovieSelection(snapshot.folder,session:session,cuts:check.cuts,chapters:check.chapters.map(\.source))
    }
}

struct ExportSheet: View {
    @ObservedObject var model: ShelfModel
    @ObservedObject private var desk: ReviewDesk
    let clip: TakeLink
    @State private var scope: ExportScope
    @State private var range: ClipRange
    @State private var options: ReviewOptions
    @State private var fault: String?
    @State private var advanced = false
    @State private var estimateJob: ReviewJob?
    @State private var sampledBytes: Int64?
    @State private var sampleFailed = false
    @State private var replacing = false
    @State private var result: Result<ExportSpace,Error>?
    @State private var checked: Destination?
    @State private var refresh = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readingStyle) private var style

    init(model: ShelfModel, clip: TakeLink, scope: ExportScope) {
        self.model = model
        self.desk = model.reviewDraft.desk
        self.clip = clip
        _scope = State(initialValue:scope)
        _range = State(initialValue:clip.trim)
        _options = State(initialValue:ReviewOptions(shape:model.screen.wide ? .wide : .standard,
                                                    destination:clip.portable ? clip.exports : model.movies))
    }

    private struct Destination: Equatable {
        let folder: URL
        let lossless: Bool
        let refresh: Int
    }

    private var destination: Destination {
        let folder = scope == .full ? clip.recordingFolder : options.destination ?? clip.exports
        return Destination(folder:folder,lossless:scope == .full,refresh:refresh)
    }
    private var fixture: Bool { desk.fixture }
    private var space: ExportSpace? { checked == destination ? try? result?.get() : nil }
    private var canStart: Bool {
        !fixture && model.canReviewOriginal && space?.enough == true && model.take == clip
    }

    private func measure(_ target: Destination) async {
        guard !fixture, let session = model.ready?.session else { return }
        let clip = clip
        let measured = await Task.detached(priority:.utility) {
            Result { try ExportSpace.check(clip,session:session,folder:target.folder,lossless:target.lossless) }
        }.value
        guard !Task.isCancelled, target == destination else { return }
        result = measured
        checked = target
    }

    private func resetEstimate() {
        estimateJob?.cancel()
        estimateJob = nil
        sampledBytes = nil
        sampleFailed = false
    }

    private func measureMovie() {
        resetEstimate()
        guard !fixture, scope != .full, let session = model.ready?.session,
              let request = try? MoviePreflight.request(clip,current:model.take,session:session,
                                                        excerpt:scope == .excerpt ? range : nil) else { return }
        let job = ReviewJob(), settings = options
        estimateJob = job
        Task {
            let bytes = await Task.detached(priority:.utility) {
                try? MovieSize.estimate(request,session:session,options:settings,job:job)
            }.value
            guard estimateJob === job else { return }
            estimateJob = nil
            sampledBytes = bytes
            sampleFailed = bytes == nil
        }
    }

    private func export(confirmed: Bool = false) {
        do {
            guard canStart else { throw ArchiveError("Reopen the verified recording and check the destination.") }
            let session = try MoviePreflight.verified(clip,current:model.take,session:model.ready?.session)
            if scope == .full {
                let request = try MKVExport(clip:clip,session:session)
                let prior = space?.existing
                if prior != nil && !confirmed { replacing = true; return }
                // The worker checks this exact file identity again at publish.
                dismiss()
                model.makeMKV(request,replacing:prior)
            } else {
                let job = try MoviePreflight.request(clip,current:model.take,session:session,
                                                     excerpt:scope == .excerpt ? range : nil)
                var settings = options
                if scope == .edited { settings.gaps = .maintain }
                dismiss()
                model.makeMovie([job],options:settings)
            }
        } catch { fault = error.localizedDescription }
    }

    private func comparison(_ result: ExportPlan) -> some View {
        let shorter = scope == .excerpt && options.gaps == .remove
        return HStack(spacing:16) {
            duration("Original",clip.duration,Enamel.type)
            Image(systemName:"arrow.right").foregroundStyle(Enamel.muted).accessibilityHidden(true)
            duration(shorter ? "Up to" : "Movie",result.length,Enamel.mint)
            Spacer(minLength:0)
            VStack(alignment:.trailing,spacing:4) {
                switch scope {
                case .edited: Text(Spoken.count(result.movie?.cuts.count ?? 0,"cut"))
                case .excerpt: Text("In to Out")
                case .full: Text("Uncut")
                }
                Text(Spoken.count(result.count,"chapter"))
            }.font(style.label.weight(.medium))
        }.padding(12).background(Enamel.night,in:RoundedRectangle(cornerRadius:10))
    }
    private func duration(_ name: String,_ value: Int,_ color: Color) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(name).font(style.label).foregroundStyle(Enamel.muted)
            Text(Paper.time(value)).font(.system(size:16,weight:.semibold,design:.monospaced))
                .foregroundStyle(color)
        }.reading(name,Spoken.time(value,precise:true))
    }

    @ViewBuilder private func decisions(_ result: MoviePreflight) -> some View {
        if !result.cuts.isEmpty {
            Label("Cuts on the source",systemImage:"scissors").font(style.title)
            ForEach(result.cuts,id:\.startMS) { cut in
                HStack(spacing:8) {
                    Text(Paper.time(cut.startMS)+"  –  "+Paper.time(cut.endMS))
                    Spacer()
                    Text("−"+Paper.time(cut.endMS-cut.startMS)).foregroundStyle(Enamel.gold)
                }.font(style.code)
                    .reading("Cut",Spoken.time(cut.startMS,precise:true)+" through "+Spoken.time(cut.endMS,precise:true))
            }
        }
        if !result.chapters.isEmpty {
            if !result.cuts.isEmpty { Divider() }
            HStack {
                Label("Chapters",systemImage:"flag").font(style.title)
                Spacer()
                Text("Source   →   Movie").font(style.note).foregroundStyle(Enamel.muted)
            }
            if result.opening {
                HStack {
                    Text(ApprovedChapter.openingTitle).font(style.label)
                    Spacer()
                    Text(Paper.time(result.firstRetainedMS)+"  →").font(style.code).foregroundStyle(Enamel.muted)
                    Text(Paper.time(0)).font(style.code).foregroundStyle(Enamel.mint)
                }
            }
            ForEach(result.chapters,id:\.source.id) { row in
                HStack(spacing:6) {
                    Text(row.source.title).font(style.label).lineLimit(2).help(row.source.title)
                    Spacer(minLength:0)
                    Text(Paper.time(row.source.atMS)+"  →").font(style.code).foregroundStyle(Enamel.muted)
                    Text(Paper.time(row.movieMS)).font(style.code).foregroundStyle(Enamel.mint)
                }.reading(row.source.title,"Source "+Spoken.time(row.source.atMS,precise:true)+", movie "+Spoken.time(row.movieMS,precise:true))
            }
        }
    }

    @ViewBuilder private func details(_ plan: ExportPlan) -> some View {
        switch scope {
        case .edited:
            if let movie = plan.movie {
                Text(clip.edits.custom
                     ? "Applies cuts and chapters across the recording. Excerpt points are ignored."
                     : "Exports the whole recording. You can add chapters or exclude sections before exporting.")
                    .font(style.label).fixedSize(horizontal:false,vertical:true)
                decisions(movie)
            }
        case .excerpt:
            Text("Uses the original between In and Out, including excluded footage. No chapters. Your saved points stay unchanged.")
                .font(style.label).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            RangeEditor(duration:clip.duration,trim:$range)
            Button("Full Clip") { range = ClipRange() }.disabled(!range.trimmed)
        case .full:
            Text(model.recordingMKV == nil
                 ? "Export MKV saves a separate full-size movie with the original picture, sound and chapter times."
                 : "Your recording already uses one MKV. Export saves a separate full-size copy.")
                .font(style.body.weight(.medium)).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            if clip.portable && model.alternate == nil {
                if desk.readingLog || desk.loadingFilm || desk.findingScenes {
                    Text("Recording options will be available when Tape Shelf finishes reading the tape.")
                        .font(style.label).fixedSize(horizontal:false,vertical:true)
                } else if model.recordingMKV == nil {
                    Text("To keep one MKV and continue editing, choose Consolidate Recording.")
                        .font(style.label).fixedSize(horizontal:false,vertical:true)
                } else if model.needsChapterUpdate {
                    Text("Choose Update MKV Chapters to save the current chapters in the recording itself.")
                        .font(style.label).fixedSize(horizontal:false,vertical:true)
                }
            }
            if !clip.edits.removals.isEmpty {
                Text("The full movie includes all excluded sections. Choose Edited MP4 to apply your cuts.")
                    .font(style.label).fixedSize(horizontal:false,vertical:true)
            }
            ForEach(plan.markers,id:\.startMS) { marker in
                HStack {
                    Text(marker.title).lineLimit(2).help(marker.title)
                    Spacer(minLength:0)
                    Text(Paper.time(marker.startMS)).font(style.code).foregroundStyle(Enamel.mint)
                }.font(style.label)
            }
        }
    }

    private var folder: some View {
        let target = destination.folder
        return HStack(spacing:8) {
            Image(systemName:"folder").foregroundStyle(Enamel.mint)
            Text(scope == .full ? "Recording.mkv in" : "Save in").foregroundStyle(Enamel.muted).font(style.label)
            Text(fixture ? "Rehearsal" : target.lastPathComponent)
                .lineLimit(1).truncationMode(.middle).font(style.body.weight(.semibold))
                .help(target.path).accessibilityLabel(fixture ? "Rehearsal" : target.path)
            Spacer(minLength:0)
            if scope != .full {
                Button("Change…") {
                    if let root = model.screen.chooseFolder("Save an MP4 and timing notes together",prompt:"Choose",initial:target,create:true) {
                        do {
                            options.destination = try RecordingFolder.proposedExport(root,capture:clip.folder,portable:clip.portable)
                            fault = nil
                        } catch { fault = error.localizedDescription }
                    }
                }.disabled(fixture)
            }
        }
    }

    private var settings: some View {
        HStack {
            Button("Advanced…") { advanced = true }
                .help("Picture, motion, sound and missing footage")
            Spacer()
            Text(options.shape.rawValue+"   ·   "+options.field.rawValue+"   ·   "+options.audio.rawValue)
                .font(style.note).foregroundStyle(Enamel.muted)
        }
        .popover(isPresented:$advanced) {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Picker("Picture",selection:$options.shape) {
                        ForEach(ReviewOptions.Shape.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Motion",selection:$options.field) {
                        ForEach(ReviewOptions.Field.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Picker("Sound",selection:$options.audio) {
                    ForEach(ReviewOptions.Audio.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                if scope == .excerpt {
                    Picker("Gaps",selection:$options.gaps) {
                        ForEach(ReviewOptions.Gaps.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }
                }
                Text(scope == .excerpt && options.gaps == .remove
                     ? "Skips both tracks wherever picture or sound is missing. The excerpt may be shorter."
                     : "Black fills missing picture and silence fills missing sound to keep both tracks in sync.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Spacer()
                    Button("Done") { advanced = false }.keyboardShortcut(.cancelAction)
                }
            }.frame(width:390).padding(16).background(Enamel.face).foregroundStyle(Enamel.type)
        }
    }

    @ViewBuilder private func storage(_ plan: ExportPlan) -> some View {
        if let space {
            let estimate = plan.mp4Size(originalMS:clip.duration,previousBytes:model.ready?.viewingCopyBytes)
            let size = space.mkv?.movie ?? sampledBytes ?? estimate.bytes
            let basis = sampledBytes == nil ? estimate.basis : "Based on sampled footage"
            VStack(alignment:.leading,spacing:4) {
                HStack {
                    Text("Estimated size  " + StorageText.size(size)).font(style.label.weight(.semibold))
                    if scope != .full && sampledBytes == nil {
                        if estimateJob != nil {
                            Button("Stop Estimate") { resetEstimate() }
                        } else {
                            Button("Sample Footage",action:measureMovie)
                                .help("Estimate the file size using up to nine seconds of the selected footage. No files are saved.")
                        }
                    }
                    Spacer()
                    Text(StorageText.size(space.available)+" free")
                        .foregroundStyle(space.enough && space.available > size ? Enamel.muted : Enamel.gold)
                }
                if !space.enough {
                    HStack {
                        Text("Free more than " + StorageText.size(space.minimum) + " to start this export.")
                            .foregroundStyle(Enamel.gold)
                        Button("Check Again") { refresh += 1 }
                    }
                } else if let mkv = space.mkv {
                    Text("Allow " + StorageText.size(mkv.required) + " of free space while Tape Shelf verifies the movie.")
                        .foregroundStyle(Enamel.muted)
                } else {
                    let message = estimateJob != nil ? "Estimating from short samples in memory…" :
                        sampleFailed ? "Sample unavailable. " + basis + ". Actual size varies." :
                        basis + ". Actual size varies with the footage."
                    Text(message + (space.available <= size ? " This movie may not fit." : ""))
                        .foregroundStyle(space.available <= size || sampleFailed ? Enamel.gold : Enamel.muted)
                }
            }.font(style.note).monospacedDigit().fixedSize(horizontal:false,vertical:true)
        } else if fixture {
            Text("Interface rehearsal. Saving is disabled.").font(style.note).foregroundStyle(Enamel.muted)
        } else if checked == destination, case let .failure(error) = result {
            HStack {
                Text(error.localizedDescription).font(style.label).foregroundStyle(Enamel.gold)
                    .fixedSize(horizontal:false,vertical:true)
                Button("Check Again") { refresh += 1 }
            }
        } else {
            Text("Checking available space…").font(style.label).foregroundStyle(Enamel.muted)
        }
    }

    private var action: String {
        if scope == .full {
            if model.recordingMKV != nil { return space?.existing == nil ? "Export Copy" : "Replace Export…" }
            return space?.existing == nil ? "Export MKV" : "Replace MKV…"
        }
        return scope == .edited ? "Export Edited MP4" : "Export Excerpt"
    }

    var body: some View {
        let plan = Result { try ExportPlan(clip,scope:scope,session:model.ready?.session,range:range) }
        let target = destination
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Export").font(Paper.title(22)).tapeHeading()
                Spacer()
                Text(clip.title).font(style.body).lineLimit(1).help(clip.title)
            }
            Picker("Movie",selection:$scope) {
                ForEach(ExportScope.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("Movie format and edits")
            switch plan {
            case let .success(summary):
                comparison(summary)
                if scope == .excerpt {
                    details(summary)
                    Spacer(minLength:0)
                } else {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:9) {
                            details(summary)
                        }.padding(.trailing,8)
                    }.scrollBounceBehavior(.basedOnSize).id(scope)
                }
                Divider()
                if scope != .full { settings }
                folder
                storage(summary)
            case let .failure(error):
                Text(error.localizedDescription).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
                Spacer()
            }
            if let fault { Text(fault).font(style.label).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Button("Cancel") {
                    if advanced { advanced = false } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                if scope == .full && clip.portable && model.alternate == nil {
                    if let movie = model.recordingMKV, !model.needsChapterUpdate {
                        Button("Show Recording MKV") { NSWorkspace.shared.activateFileViewerSelecting([movie]) }
                            .buttonStyle(DeckButton(compact:true)).disabled(fixture)
                    } else {
                        Button(model.consolidationAction) {
                            model.reviewDraft.consolidationID = clip.id
                            dismiss()
                        }
                        .buttonStyle(DeckButton(compact:true))
                        .disabled(!model.canConsolidate(fromExport:true) || model.take != clip)
                        .help("Review the change first. The full recording and your editable project stay together.")
                    }
                }
                Button(action) { export() }
                    .buttonStyle(DeckButton(finish:.primary,compact:true))
                    .disabled(!canStart || (try? plan.get()) == nil)
            }
        }
        .padding(18).frame(width:548,height:style.large ? 510 : 492)
        // The popover owns Escape while editing the picture and sound preferences.
        .interactiveDismissDisabled(advanced)
        .background(Enamel.face).foregroundStyle(Enamel.type)
        .task(id:target) { await measure(target) }
        .onChange(of:scope) { _,_ in advanced = false; fault = nil; resetEstimate() }
        .onChange(of:range) { _,_ in resetEstimate() }
        .onChange(of:options) { _,_ in resetEstimate() }
        .onDisappear { resetEstimate() }
        .alert("Replace Recording.mkv?",isPresented:$replacing) {
            Button("Cancel",role:.cancel) {}
            Button("Replace",role:.destructive) { export(confirmed:true) }
        } message: {
            Text("Tape Shelf will verify the new full movie before replacing the one in this recording folder. The original recording stays intact.")
        }
    }
}
