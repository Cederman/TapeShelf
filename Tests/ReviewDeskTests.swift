// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// Rehearse a 92 s tape with one idle interval and a dark ending. Illustrations
// are restricted to this opt-in test process. Production uses master pixels.
@MainActor enum ReviewDeskTests {
    private static func still(_ artwork: ArchivePainting,_ phase: Int) -> [UInt8] {
        let c = CGContext(data:nil,width:160,height:120,bitsPerComponent:8,bytesPerRow:160*4,
                          space:CGColorSpace(name:CGColorSpace.sRGB)!,
                          bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        let image = artwork.image!.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        let width = max(160,Int(120*CGFloat(image.width)/CGFloat(image.height)))
        c.draw(image,in:CGRect(x:-(width-160)*phase/4,y:0,width:width,height:120))
        let p = c.data!.assumingMemoryBound(to:UInt8.self)
        var rgb = [UInt8]()
        for i in stride(from:0,to:160*120*4,by:4) { rgb += [p[i],p[i+1],p[i+2]] }
        return rgb
    }

    private static let tiles: [TapeThumbnail] = {
        let idle = Array(repeating:[UInt8]([12,32,139]),count:160*120).flatMap { $0 }
        let dark = [UInt8](repeating:9,count:160*120*3)
        let shots = [ArchivePainting.lake,.desk,.room].map { art in (0...4).map { still(art,$0) } }
        return (0..<92).map { i in
            let bytes: [UInt8]
            switch i {
            case 0..<21: bytes = shots[0][i/5]
            case 21..<42: bytes = idle
            case 42..<64: bytes = shots[1][(i-42)/5]
            case 64..<80: bytes = shots[2][(i-64)/4]
            default: bytes = dark
            }
            return TapeThumbnail(atMS:i*1000+480,rgb:bytes)
        }
    }()

    static func seed(_ desk: ReviewDesk, _ clip: TakeLink) {
        guard clip.title == "Sommar i skärgården 1" else { return }
        desk.fixture = true
        var rows = [TapeSample]()
        for i in 0..<92 {
            let kind: TapeSample.Kind = (21..<42).contains(i) ? .idle : i >= 80 ? .dark : (69..<74).contains(i) ? .unknown : .program
            let active = kind == .program
            let dB = active ? -12-Double((i*17)%30) : -61
            rows.append(TapeSample(startMS:i*1000,endMS:(i+1)*1000,kind:kind,rmsDB:dB-6,peakDB:dB,
                                   motion:active ? 3+Double((i*7)%16) : 0))
        }
        let activity = TapeActivity(durationMS:clip.duration,samples:rows,bookmarks:[14_160,48_800])
        desk.activity = activity
        desk.film = tiles
        desk.suggestions = TapeScenes.identify(frames:[],activity:activity,durationMS:clip.duration)
        desk.suggestions.append(TapeChapter(atMS:64_000,kind:.scene,strength:0.84,
                                           detail:"A sustained change in colour and framing."))
        desk.analyzed = true
    }

    static func run(_ model: ShelfModel) throws {
        let draft = model.reviewDraft
        let desk = draft.desk
        let prior = model.take!
        precondition(desk.fixture && desk.gaps(prior.edits).count == 2 && desk.suggestions.count == 2)
        precondition(desk.sceneSearchResult == "2 scene suggestions found")
        let scan = ReviewDesk()
        precondition(scan.sceneSearchResult == nil)
        scan.analyzed = true
        precondition(scan.sceneSearchResult == "No scene suggestions found")
        precondition(desk.currentSuggestions(for:prior).count == 1)
        precondition(!desk.trace(for:0..<92_000).bins.isEmpty)
        let first = desk.gaps(prior.edits)[0].candidate!
        model.player.seek(19_000)
        desk.page = .gaps
        try InterfaceTests.render(ArchiveView(model:model),as:"gaps",width:1060,height:784)
        try InterfaceTests.render(ArchiveView(model:model),as:"gaps-large",width:706,height:522,enhanced:true)
        precondition(desk.edit(model) { $0.keep(first) })
        precondition(desk.savedEdit(for:prior)?.title == "Section kept")
        precondition(desk.currentSuggestions(for:model.take!).isEmpty)
        desk.undo(model)
        precondition(desk.savedEdit(for:prior)?.title == "Change undone" && !desk.canUndo(prior))
        let proposed = desk.currentSuggestions(for:model.take!).first!
        precondition(proposed.cut.startMS == 22_000 && proposed.cut.endMS == 41_000)
        precondition(desk.edit(model) { $0.include(proposed) })
        let receipt = desk.savedEdit(for:prior)
        precondition(receipt?.page == .gaps && desk.canUndo(prior))
        precondition(SavedReviewEdit.omitted(by:model.take!.edits,duration:prior.duration) == 19_000)
        precondition(desk.edit(model) { $0.include(proposed) })
        precondition(desk.savedEdit(for:prior) == receipt && desk.changes.count == 1)
        let bad = TapeEdits.Omission(cut:ReviewedCut(startMS:48_000,endMS:49_000,reason:"manual"))
        precondition(!desk.edit(model) { $0.include(bad) })
        precondition(desk.savedEdit(for:prior) == receipt)
        precondition(desk.issue != nil && model.take?.edits.cuts.count == 1)
        desk.issue = nil
        try InterfaceTests.render(ArchiveView(model:model),as:"cut",width:1060,height:784)
        desk.page = .chapters
        desk.chapterID = "hint-64000"
        model.player.seek(64_000)
        try InterfaceTests.render(ArchiveView(model:model),as:"chapters",width:1060,height:784)
        try InterfaceTests.render(ArchiveView(model:model),as:"chapters-large",width:706,height:522,enhanced:true)
        let chapter = ApprovedChapter(atMS:64_000,title:"Kväll hemma",suggestedMS:64_000)
        precondition(Paper.clock(64_000) == "1:04" && Paper.clock(92_000) == "1:32")
        precondition(Paper.clock(7_231_560,precise:true) == "2:00:31.560")
        precondition(PositionRail.rounded(82.1,in:0...3_600_000,increment:40) == 80)
        precondition(PositionRail.rounded(60,in:0...3_600_000,increment:40) == 80)
        precondition(PositionRail.rounded(-20,in:0...200,increment:40) == 0)
        precondition(PositionRail.rounded(330,in:0...200,increment:40) == 200)
        precondition(PositionRail.rounded(-12.4,in:-128...127,increment:1) == -12)
        try InterfaceTests.render(ChapterEditor(desk:desk,model:model,clip:prior,chapter:chapter,playhead:0),
                                  as:"chapter-dialog",width:492,height:410)
        precondition(desk.edit(model) { try $0.approve(chapter) })
        precondition(desk.savedEdit(for:prior)?.page == .chapters)
        let plan = try MoviePreflight(model.take!,captured:[14_160,48_800])
        precondition(plan.length == 73_000 && plan.chapters.first?.movieMS == 45_000 && plan.opening)
        precondition((try? MoviePreflight(model.take!,captured:[30_000])) == nil)
        try InterfaceTests.render(ReviewedMovieSheet(model:model,clip:model.take!),as:"edited-export",width:530,height:530)
        desk.zoomed = true
        desk.centerMS = model.player.point
        try InterfaceTests.render(ArchiveView(model:model),as:"chapter-zoom",width:706,height:522,enhanced:true)
        desk.undo(model)
        precondition(model.take!.edits.chapters.isEmpty && model.take!.edits.cuts.count == 1)
        desk.undo(model)
        precondition(model.take?.edits == prior.edits && desk.changes.isEmpty)
        desk.page = .notes
        desk.zoomed = false
        draft.changing = true
        try InterfaceTests.render(ArchiveView(model:model),as:"range-large",width:706,height:522,enhanced:true)
        draft.changing = false
        print("PASS signal filmstrip, protected cuts, undo, selected chapters and 19 s trim mapped to 73 s output.")
    }
}
