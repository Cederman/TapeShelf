// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum TapeEditTests {
    static func run() throws {
        var longTape = TapeEdits()
        let scenes = (1...539).map { TapeChapter(atMS:$0*20_000,kind:.scene,strength:0.91,detail:"Test scene") }
        let manual = ApprovedChapter(atMS:40_000,title:"Åsa öppnar dörren")
        try longTape.approve(manual)
        longTape.addScenes(scenes.reversed())
        precondition(longTape.chapters.count == 539 && longTape.chapters[1].id == manual.id)
        var moved = longTape.chapters[1]
        moved.atMS += 400
        try longTape.approve(moved)
        longTape.dismissed.insert(longTape.chapters.remove(at:3).suggestedMS!)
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
