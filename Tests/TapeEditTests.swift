// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum TapeEditTests {
    private static func rescan() throws {
        var plan = TapeEdits()
        func marker(_ time: Int, possible: Bool = false) -> TapeChapter {
            TapeChapter(atMS:time,kind:.resume,strength:0.7,detail:"",possible:possible,beforeMS:time-2_000)
        }
        let found = [marker(14_000),marker(32_000),marker(55_000,possible:true)]
        plan.addScenes(found,origin:2_000,replacing:true)
        let list = plan.chapterList(origin:2_000)
        precondition(list.map(\.atMS) == [2_000,14_000,32_000])
        precondition(list.map(\.title) == ["Chapter 1","Chapter 2","Chapter 3"])
        precondition(plan.pending.count == 1 && plan.chapters.count == 2)
        let markers = try MKVMarker.snapshot(plan.chapters,origin:2_000,end:70_000)
        precondition(markers.map(\.startMS) == [0,12_000,30_000] && markers.map(\.title) == list.map(\.title))
        var moved = list[1]
        moved.title = "Chapter 7"
        moved.atMS += 400
        try plan.approve(moved,origin:2_000)
        plan.removeAutomaticChapters()
        plan.dismiss(plan.pending[0])
        let stored = try JSONEncoder().encode(plan)
        var next = try JSONDecoder().decode(TapeEdits.self,from:stored)
        next.addScenes([marker(14_040),marker(32_040),marker(55_040)],origin:2_000,replacing:true)
        precondition(next == plan && next.chapters.map(\.id) == [moved.id] && next.chapters[0].atMS == 14_400)
        precondition(next.chapters[0].title == "Chapter 7" && next.pending.isEmpty)
        next.restoreScenes(origin:2_000)
        precondition(next.pending.count == 1 && next.chapters.map(\.title) == ["Chapter 7","Chapter 3"])
        try next.approve(ApprovedChapter(atMS:2_000,title:"Opening titles"),origin:2_000)
        try next.approve(ApprovedChapter(atMS:12_000,title:"Dinner"),origin:2_000)
        precondition(next.chapterList(origin:2_000).map(\.title) == ["Opening titles","Dinner","Chapter 7","Chapter 4"])
        try next.checked(duration:70_000)
        var cut = TapeEdits()
        cut.include(.init(cut:ReviewedCut(startMS:0,endMS:4_000,reason:"Chosen")))
        cut.addScenes([marker(3_000),marker(14_000),marker(55_000,possible:true)],replacing:true)
        try cut.checked(duration:70_000)
        precondition(cut.chapterList(origin:0).map(\.atMS) == [0,14_000])
        let movie = try MovieChapter.mapped(cut.chapters,duration:70_000,cuts:cut.cuts)
        precondition(movie.map(\.movieMS) == [10_000] && movie.first?.source.title == "Chapter 2")
        // An older app may have moved or named a marker without removing
        // the newer possible start. Never put two controls at one time.
        var legacy = TapeEdits()
        legacy.addScenes([marker(32_000,possible:true)])
        legacy.chapters = [ApprovedChapter(atMS:32_000,title:"Chapter 1",suggestedMS:32_000,automatic:true)]
        precondition(legacy.pending.isEmpty)
        var movedDefault = legacy.chapters[0]
        movedDefault.atMS += 400
        try legacy.approve(movedDefault)
        try legacy.approve(ApprovedChapter(atMS:16_000,title:"Chapter 8"))
        precondition(legacy.pending.isEmpty && legacy.chapters.map(\.title) == ["Chapter 8","Chapter 3"])
        precondition(!legacy.chapters[1].isAutomatic)
        print("PASS chronological opening, recovered source, head cut, optional flags and moved or dismissed decisions after rescan.")
    }

    static func sections() throws {
        var plan = TapeEdits()
        let duration = 92_000
        let legacy = try JSONEncoder().encode(plan)
        let old = try JSONDecoder().decode(TapeEdits.self,from:legacy)
        precondition(old.splits == nil)
        try plan.split(at:22_000,duration:duration)
        try plan.split(at:41_000,duration:duration)
        try plan.checked(duration:duration)
        precondition(!plan.custom && plan.cuts.isEmpty)
        let pieces = plan.sections(duration:duration)
        precondition(pieces.map(\.range) == [0..<22_000,22_000..<41_000,41_000..<duration])
        try plan.toggle(pieces[1],duration:duration)
        let excluded = plan.sections(duration:duration)[1]
        precondition(excluded.excluded && excluded.range == pieces[1].range)
        precondition((try? plan.split(at:32_000,duration:duration)) == nil)
        precondition((try? plan.toggle(pieces[1],duration:duration)) == nil)
        precondition((try? plan.checked(duration:duration,marks:[32_000])) == nil)
        try plan.checked(duration:duration,marks:[41_000])
        var conflict = plan
        conflict.chapters = [ApprovedChapter(atMS:22_000,title:"Protected")]
        precondition((try? conflict.checked(duration:duration)) == nil)
        var reopened = try JSONDecoder().decode(TapeEdits.self,from:JSONEncoder().encode(plan))
        precondition(reopened == plan)
        try reopened.toggle(excluded,duration:duration)
        precondition(reopened.sections(duration:duration) == pieces)
        reopened.join(at:22_000)
        reopened.join(at:41_000)
        precondition(reopened == old)
        let middleID = excluded.omission!.id
        try plan.trim(.start,to:8_000,duration:duration)
        try plan.trim(.end,to:90_000,duration:duration)
        try plan.trim(.start,to:1_000,duration:duration)
        try plan.trim(.end,to:91_000,duration:duration)
        try plan.checked(duration:duration)
        precondition(plan.cuts.map(\.startMS) == [0,22_000,91_000] && plan.cuts.map(\.endMS) == [1000,41_000,92_000])
        precondition(plan.removals[1].id == middleID)
        try plan.trim(.start,to:44_000,duration:duration)
        try plan.checked(duration:duration)
        precondition(plan.removals.contains { $0.id == middleID })
        try plan.trim(.start,to:0,duration:duration)
        try plan.trim(.end,to:duration,duration:duration)
        precondition(plan.sections(duration:duration) == pieces)
        precondition((try? plan.trim(.start,to:duration,duration:duration)) == nil)
        precondition((try? plan.trim(.end,to:0,duration:duration)) == nil)
        for points in [[0],[1],[duration],[80,40],[40,40]] {
            var invalid = plan
            invalid.splits = points
            precondition((try? invalid.checked(duration:duration)) == nil)
        }
        print("PASS reversible splits, exclusions, trim edges, protected markers, stale selection and legacy project decoding.")
    }

    static func run() throws {
        try sections()
        try rescan()
        var longTape = TapeEdits()
        let scenes = (1...539).map { TapeChapter(atMS:$0*20_000,kind:.scene,strength:0.91,detail:"Test scene") }
        let manual = ApprovedChapter(atMS:40_000,title:"Åsa öppnar dörren")
        try longTape.approve(manual)
        longTape.addScenes(scenes.reversed())
        precondition(longTape.chapters.count == 539 && longTape.chapters[1].id == manual.id)
        var moved = longTape.chapters[1]
        moved.atMS += 400
        try longTape.approve(moved)
        longTape.removeChapter(longTape.chapters[3].id,origin:0)
        precondition(longTape.chapters[3].title == "Chapter 5" && longTape.dismissed == [80_000])
        let saved = try JSONEncoder().encode(longTape)
        var rescanned = try JSONDecoder().decode(TapeEdits.self,from:saved)
        rescanned.addScenes(scenes)
        precondition(rescanned == longTape && rescanned.chapters[1] == moved)
        var batch = rescanned
        var changed = batch.chapters[0]
        changed.title = "Evening"
        try batch.approve(changed)
        var shifted = batch.chapters[2]
        shifted.atMS += 40
        try batch.approve(shifted)
        batch.removeAutomaticChapters()
        precondition(batch.chapters.map(\.id) == [changed.id,manual.id,shifted.id])
        batch.addScenes(scenes)
        precondition(batch.chapters.count == 3)
        batch.restoreScenes(origin:0)
        precondition(batch.chapters.count == 539 && batch.dismissed.isEmpty)
        precondition(batch.chapters[0].title == "Evening" && batch.chapters[2].atMS == shifted.atMS)
        let legacy = Data(#"{"atMS":8000,"id":"00000000-0000-0000-0000-000000000001","title":"Chapter 1","suggestedMS":8000}"#.utf8)
        let original = try JSONDecoder().decode(ApprovedChapter.self,from:legacy)
        precondition(!original.isAutomatic)
        let duration = 10_800_000
        try rescanned.checked(duration:duration)
        let snapshot = try MKVMarker.snapshot(rescanned.chapters,origin:0,end:duration)
        precondition(snapshot.count == 539 && snapshot[2].startMS == 40_400 && snapshot[2].title == manual.title)
        precondition((try? MovieChapter.mapped(rescanned.chapters,duration:duration)) == nil)
        print("PASS 3 h of chapter positions, manual name, move and removal across save and rescan. MP4 retains its chapter limit.")
        let span = 180_034
        let observations = [
            TapeSample(startMS:0,endMS:20_000,kind:.idle),
            TapeSample(startMS:20_000,endMS:43_013,kind:.program),
            TapeSample(startMS:43_013,endMS:70_009,kind:.idle),
            TapeSample(startMS:70_009,endMS:90_000,kind:.program),
            TapeSample(startMS:90_000,endMS:148_000,kind:.dark),
            TapeSample(startMS:148_000,endMS:span,kind:.idle)
        ]
        let runs = TapeActivity(durationMS:span,samples:observations,bookmarks:[149_000]).runs
        precondition(runs.count == 4 && runs[3].protected)
        var edits = TapeEdits()
        let proposed = edits.suggestions(runs,duration:span)
        precondition(proposed.count == 2 && edits.cuts.isEmpty)
        precondition(proposed[0].cut.startMS == 0 && proposed[0].cut.endMS == 19_000)
        precondition(proposed[1].cut.startMS == 44_040 && proposed[1].cut.endMS == 69_000)
        // The measured return at 70,009 ms rounds to the previous PAL frame.
        var returned = edits
        returned.addScenes([TapeChapter(atMS:70_000,kind:.resume,strength:1,detail:"Return")])
        precondition(returned.suggestions(runs,duration:span).map(\.cut) == proposed.map(\.cut))
        var later = edits
        later.addScenes([TapeChapter(atMS:71_040,kind:.resume,strength:1,detail:"Return",beforeMS:42_960),
                         TapeChapter(atMS:52_000,kind:.scene,strength:0.2,detail:"Check",possible:true)])
        precondition(later.suggestions(runs,duration:span).map(\.cut) == proposed.map(\.cut) && later.cuts.isEmpty)
        later.include(proposed[1])
        precondition(later.pending.isEmpty && later.cuts == [proposed[1].cut])
        later.keep(runs[1])
        precondition(later.pending.count == 1 && later.cuts.isEmpty)
        var manualReturn = later.chapters[0]
        manualReturn.title = "Return"
        try later.approve(manualReturn)
        precondition(later.protects(runs[1]))
        var named = returned.chapters[0]
        named.title = "Evening"
        try returned.approve(named)
        precondition(returned.protects(runs[1]))
        edits.keep(runs[0])
        precondition(edits.suggestions(runs,duration:span).count == 1)
        edits.include(proposed[1])
        precondition(edits.suggestions(runs,duration:span).isEmpty)
        try edits.approve(ApprovedChapter(atMS:80_000,title:" Hemma igen   på gården ",suggestedMS:79_000))
        try edits.checked(duration:span)
        let mapped = try MovieChapter.mapped(edits.chapters,duration:span,cuts:edits.cuts)
        precondition(mapped.first?.movieMS == 55_040 && mapped.first?.source.title == "Hemma igen på gården")
        do { try edits.checked(duration:span,marks:[46_010]); preconditionFailure("Accepted a hidden bookmark") }
        catch is ArchiveError {}
        var conflict = edits
        try conflict.approve(ApprovedChapter(atMS:52_000,title:"Dinner"))
        do { try conflict.checked(duration:span); preconditionFailure("Accepted a hidden chapter") }
        catch is ArchiveError {}
        conflict.keep(runs[1])
        try conflict.checked(duration:span)
        precondition(conflict.protects(runs[1]) && conflict.removals.isEmpty)
        let data = try JSONEncoder().encode(edits)
        let copied = try JSONDecoder().decode(TapeEdits.self,from:data)
        precondition(copied == edits)
        let source = ArchiveSession(profile:CaptureProfile())
        var clip = TakeLink(source,at:URL(fileURLWithPath:"/example"))
        clip.decisions = edits
        try clip.update(source,at:URL(fileURLWithPath:"/relocated"))
        precondition(clip.edits == edits)
        let tape = TapeCard(id:UUID(),label:TapeLabel(name:"1989"),takes:[clip])
        precondition(tape.searchable.contains("Hemma igen"))
        print("PASS trim decisions, explicit Keep, 1 s handles, protected moments and chapter conflicts, persisted relocation and searchable chapter names.")
    }
}
