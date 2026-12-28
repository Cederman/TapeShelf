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
        length = try ReviewedCut.retainedMS(cuts,duration:clip.duration)
        var start = 0
        for cut in cuts {
            guard cut.startMS == start else { break }
            start = cut.endMS
        }
        firstRetainedMS = start
        // A head cut can turn a subsequent marker into the movie opening.
        // Number that copy on the movie clock without editing the project.
        let named = ApprovedChapter.numbered(plan.chapters,origin:start)
        chapters = try MovieChapter.mapped(named,duration:clip.duration,cuts:cuts)
    }

    static func request(_ snapshot: TakeLink, current: TakeLink?, session: ArchiveSession?) throws -> MovieSelection {
        guard let current, snapshot == current, let session, session.finished, current.key != nil,
              current.matches(session), current.duration == session.lengthMS else {
            throw ArchiveError("This capture changed. Reopen it and check the export settings.")
        }
        if let reason = session.media.playbackLimit { throw ArchiveError(reason) }
        let check = try MoviePreflight(current,captured:session.moments.map(\.atMS))
        return MovieSelection(current.folder,session:session,cuts:check.cuts,chapters:check.chapters.map(\.source))
    }
}

struct ReviewedMovieSheet: View {
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    @State private var options = ReviewOptions()
    @State private var fault: String?
    @State private var advanced = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.readingStyle) private var style

    private func export() {
        do {
            guard !model.fileBusy, model.ready?.state.canReview == true, !model.reviewDraft.desk.fixture else {
                throw ArchiveError("Wait until this capture is available and try again.")
            }
            let job = try MoviePreflight.request(clip,current:model.take,session:model.ready?.session)
            var settings = options
            settings.gaps = .maintain
            dismiss()
            model.makeMovie([job],options:settings)
        } catch { fault = error.localizedDescription }
    }

    private func comparison(_ result: MoviePreflight) -> some View {
        HStack(spacing:16) {
            duration("Source",clip.duration,Enamel.type)
            Image(systemName:"arrow.right").foregroundStyle(Enamel.muted).accessibilityHidden(true)
            duration("Movie",result.length,Enamel.mint)
            Spacer(minLength:0)
            VStack(alignment:.trailing,spacing:4) {
                Text(Spoken.count(result.cuts.count,"cut"))
                Text(Spoken.count(result.chapters.count + (result.opening ? 1 : 0),"chapter"))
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

    private func decisions(_ result: MoviePreflight) -> some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:9) {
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
                if !clip.edits.custom {
                    Text("The export includes the full recording. Go back to review if you want to add chapters or make cuts.")
                        .font(style.body).fixedSize(horizontal:false,vertical:true)
                }
                Text(clip.trim.trimmed ? "This export applies the edits above to the whole recording. Use Export a Range for your saved excerpt." :
                     "The original stays intact. The MP4 and its timing notes are saved together.")
                    .font(style.label).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }.padding(.trailing,7)
        }.frame(height:clip.edits.custom ? 149 : 90).scrollBounceBehavior(.basedOnSize)
    }

    private var settings: some View {
        let destination = options.destination ?? (clip.portable ? clip.exports : model.movies)
        return VStack(alignment:.leading,spacing:9) {
            HStack(spacing:8) {
                Image(systemName:"folder").foregroundStyle(Enamel.mint)
                VStack(alignment:.leading,spacing:2) {
                    Text("Save in").foregroundStyle(Enamel.muted).font(style.note)
                    Text(model.reviewDraft.desk.fixture ? "Movies" : destination.lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).font(style.body.weight(.semibold))
                        .help(destination.path)
                }
                Spacer()
                Button("Change…") {
                    if let root = model.screen.chooseFolder("Save an MP4 and timing notes together",prompt:"Choose",initial:options.destination,create:true) {
                        options.destination = root
                    }
                }.disabled(model.reviewDraft.desk.fixture)
            }
            DisclosureGroup(isExpanded:$advanced) {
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
                    Text("The export uses black frames for missing picture and silence for missing sound to keep both tracks in sync.")
                        .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
                }.padding(.top,6)
            } label: {
                HStack {
                    Text("Advanced").font(style.label.weight(.semibold))
                    Spacer()
                    Text(options.shape.rawValue+"   ·   "+options.field.rawValue+"   ·   "+options.audio.rawValue)
                        .font(style.note).foregroundStyle(Enamel.muted)
                }
            }
        }
    }
    var body: some View {
        let plan = Result { try MoviePreflight(clip,captured:model.ready?.session?.moments.map(\.atMS) ?? []) }
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Review export").font(Paper.title(22)).tapeHeading()
                Spacer()
                Text("MP4  ·  50p").font(style.title).foregroundStyle(Enamel.mint)
            }
            Text(clip.title).font(style.body).lineLimit(1).help(clip.title)
            switch plan {
            case let .success(result):
                comparison(result)
                decisions(result)
                Divider()
                settings
                if model.reviewDraft.desk.fixture {
                    Text("Interface rehearsal. Saving is disabled.").font(style.note).foregroundStyle(Enamel.muted)
                } else if model.fileBusy {
                    Text("Wait for the current file operation to finish.").font(style.note).foregroundStyle(Enamel.gold)
                }
            case let .failure(error):
                Text(error.localizedDescription).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            }
            if let fault { Text(fault).foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true) }
            HStack {
                Button("Back to Review") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Export MP4",action:export)
                    .buttonStyle(DeckButton(finish:.primary,compact:true))
                    .disabled(model.fileBusy || model.reviewDraft.desk.fixture || options.destination == nil || (try? plan.get()) == nil)
            }
        }
        .padding(20).frame(width:530).background(Enamel.face).foregroundStyle(Enamel.type)
        .onAppear {
            options.destination = clip.portable ? clip.exports : model.movies
            options.shape = model.screen.wide ? .wide : .standard
        }
    }
}
