// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum ProjectTests {
    private static func reject(_ text: String, _ action: () throws -> Void) {
        do { try action(); preconditionFailure("An invalid project change succeeded.") }
        catch { precondition(error.localizedDescription.localizedCaseInsensitiveContains(text),error.localizedDescription) }
    }

    static func run() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Portable-\(UUID())",isDirectory:true)
        try LocalStore.directory(root)
        defer { try? fm.removeItem(at:root) }
        let store = CatalogStore(directory:root.appendingPathComponent("Catalog",isDirectory:true))
        let original = root.appendingPathComponent("VHS Original",isDirectory:true)
        let capture = try RecordingFolder.create(at:original)
        var source = try MKVTests.fixture(capture)
        source.projectLayout = 1
        let file = original.appendingPathComponent(RecordingFolder.projectName)
        let manifest = capture.appendingPathComponent(ArchiveSession.indexName)
        var pending = source
        pending.closed = nil
        pending.state = "Finishing"
        try pending.save(capture)
        let checkpoint = try LocalStore.hash(manifest)
        try Data("Keep this file".utf8).write(to:file,options:.withoutOverwriting)
        reject("publish") { try source.finishRecording(in:capture) }
        let current = try LocalStore.hash(manifest), contents = try String(contentsOf:file,encoding:.utf8)
        precondition(current == checkpoint && contents == "Keep this file")
        let unfinished = CatalogStore.refresh(FamilyCatalog(),specific:[original])
        precondition(unfinished.entries[source.id]?.state == .unfinished)
        try fm.removeItem(at:file)
        try source.finishRecording(in:capture)
        let finished = CatalogStore.refresh(unfinished.catalog,specific:[original])
        precondition(finished.entries[source.id]?.state.canReview == true && finished.catalog.tapes.count == 1)
        let initialHash = try LocalStore.hash(manifest)
        print("PASS a blocked project save kept the recovery checkpoint and existing file. Completion reused the same Archive entry.")
        let exports = original.appendingPathComponent("Exports",isDirectory:true)
        for url in [original,capture,exports] { reject("outside") { try RecordingFolder.checkDestination(url) } }
        var catalog = FamilyCatalog()
        for _ in 0..<2 {
            let opened = try CatalogStore.openProject(file,in:&catalog)
            precondition(opened.location == .archive && opened.entry.state.canReview)
            precondition(catalog.tapes.count == 1 && catalog.tapes[0].takes.count == 1 && catalog.focused == source.id)
        }
        let first = try RecordingProject.load(file)
        let chapter = ApprovedChapter(atMS:2_040,title:"Hemma hos Åsa",suggestedMS:2_000)
        try catalog.edit(source.id) {
            $0.project?.notes = "Personal note"
            $0.trim = ClipRange(start:40,end:1_240)
            $0.moments.append(try SavedMoment(name:"On the porch",at:480,in:source,folder:capture))
            var edits = $0.edits
            try edits.approve(chapter)
            edits.dismissed = [3_000]
            $0.decisions = edits
        }
        catalog = try store.commit(catalog)
        let plan = try MKVExport(clip:catalog.tapes[0].takes[0],session:source)
        precondition(plan.markers.map(\.startMS) == [0,2_040])
        let firstMovie = try ReviewJob().exportMKV(plan)
        try MatroskaChapters.verify(firstMovie,markers:plan.markers)
        let digest = try LocalStore.hash(firstMovie)
        catalog = try store.load()
        let text = try String(contentsOf:store.index,encoding:.utf8)
        let projectJSON = try String(contentsOf:file,encoding:.utf8)
        for label in ["Personal note","Hemma hos Åsa","On the porch","dismissed","decisions"] {
            precondition(!text.contains(label))
        }
        precondition(!projectJSON.contains(root.path) && projectJSON.contains("Hemma hos Åsa"))
        let edited = try RecordingProject.load(file)
        precondition(edited.edits.chapters == [chapter] && edited.snapshot == edited.lastExport?.chapters)
        var note = edited
        note.notes += " and more"
        let replacement = try MKVExport(clip:catalog.tapes[0].takes[0],session:source)
        let previousMovie = try replacement.existing()
        let cancel = ReviewJob()
        reject("cancel") {
            try cancel.exportMKV(replacement,replacing:previousMovie,beforePublish:{ cancel.cancel() })
        }
        let afterCancel = try RecordingProject.load(file)
        precondition(afterCancel == edited)
        reject("project changed") {
            try ReviewJob().exportMKV(replacement,replacing:previousMovie,beforePublish:{
                _ = try note.save(to:file,replacing:edited)
            })
        }
        let retainedMovie = try LocalStore.hash(firstMovie)
        let saved = try RecordingProject.load(file)
        precondition(retainedMovie == digest && saved.notes == note.notes && saved.snapshot == saved.lastExport?.chapters)
        print("PASS MKV and project commit together. Late cancellation and a competing notes edit preserved the previous export.")
        reject("changed") { _ = try first.save(to:file,replacing:first) }
        reject("changed") { _ = try edited.save(to:file,replacing:edited) }
        var changed = saved
        changed.edits.chapters[0].title = "New name"
        precondition(changed.snapshot != changed.lastExport?.chapters)
        let reloaded = try store.load()
        precondition(reloaded.tapes[0].takes[0].project == saved)
        let after = try LocalStore.hash(manifest)
        precondition(initialHash == after)
        print("PASS one project owns notes, range, moments and edits. The shelf stores no second copy. Stale saves failed.")

        let copy = root.appendingPathComponent("Copy",isDirectory:true)
        try fm.copyItem(at:original,to:copy)
        let duplicate = copy.appendingPathComponent("Family.tapeshelf")
        try fm.moveItem(at:copy.appendingPathComponent(RecordingFolder.projectName),to:duplicate)
        let unchanged = catalog
        let other = try CatalogStore.openProject(duplicate,in:&catalog)
        precondition(other.location == .copy && other.take.document == duplicate && catalog == unchanged)
        // The removed shelf must not silently switch to a backup that
        // shares the original recording ID. Reopen the original to restore.
        var removed = reloaded
        removed.tapes[0].label.noteEntries = ["Side label", "Box label"]
        let card = removed.tapes[0]
        try removed.removeTape(card)
        let hidden = removed
        let backup = try CatalogStore.openProject(duplicate,in:&removed)
        precondition(backup.location == .copy && removed == hidden)
        let reopened = try CatalogStore.openProject(file,in:&removed)
        precondition(reopened.location == .archive && removed.removed.isEmpty)
        precondition(removed.tapes[0].label == card.label && removed.tapes[0].takes[0].project == saved)
        print("PASS opening a backup kept the original off the shelf. Opening the original restored the label and current project.")
        let moved = root.appendingPathComponent("Moved family recording",isDirectory:true)
        try fm.moveItem(at:original,to:moved)
        let movedFile = moved.appendingPathComponent(RecordingFolder.projectName)
        var offline = catalog
        try offline.edit(source.id) { $0.volumeID = "unmounted-volume" }
        let originalOffline = offline
        let offlineCopy = try CatalogStore.openProject(duplicate,in:&offline)
        precondition(offlineCopy.location == .copy && offline == originalOffline)
        let connected = try CatalogStore.openProject(movedFile,in:&catalog)
        precondition(connected.location == .archive && catalog.tapes[0].takes[0].recordingFolder.path == moved.path)
        let switchCopy = try CatalogStore.openProject(duplicate,in:&catalog,locate:true)
        precondition(switchCopy.location == .archive && catalog.tapes[0].takes[0].document == duplicate)
        precondition(catalog.tapes[0].takes[0].previous.first == moved.appendingPathComponent("Capture").path)
        let copiedCapture = copy.appendingPathComponent("Capture",isDirectory:true)
        let part = SegmentPaths(copiedCapture,source.segments[1])
        let renamed = copiedCapture.appendingPathComponent("Åsa's part 2.mkv")
        try fm.moveItem(at:part.master,to:renamed)
        let located = try CatalogStore.openProject(duplicate,in:&catalog)
        precondition(located.location == .archive && located.entry.session?.segments[1].file == renamed.lastPathComponent)
        let renamedPlan = try MKVExport(clip:located.take,session:source)
        let movie = try ReviewJob().exportMKV(renamedPlan,replacing:renamedPlan.existing())
        let replaced = try RecordingProject.load(duplicate)
        precondition(replaced.lastExport?.chapters == renamedPlan.markers && replaced.revision != saved.revision)
        precondition(movie.deletingLastPathComponent().path == copy.path)
        let mp4 = try ReviewJob().export(folder:copiedCapture)
        precondition(mp4.deletingLastPathComponent().lastPathComponent == "Exports")
        let matched = CatalogStore.inspect(located.take)
        precondition(matched.copy?.standardizedFileURL.path == mp4.standardizedFileURL.path)
        print("PASS repeated opens, changed project name, copy, move, simulated offline disk, explicit relink and renamed master by hash.")

        let known = catalog
        try fm.removeItem(at:renamed)
        let missing = try CatalogStore.openProject(duplicate,in:&catalog)
        precondition(missing.location == .unavailable && missing.take.project == replaced && catalog == known)
        try Data("unrelated file".utf8).write(to:part.master)
        let altered = try CatalogStore.openProject(duplicate,in:&catalog)
        precondition(altered.location == .unavailable && catalog == known)
        reject("do not match") { _ = try CatalogStore.openProject(duplicate,in:&catalog,locate:true) }
        let disconnected = root.appendingPathComponent("Detached",isDirectory:true)
        try LocalStore.directory(disconnected)
        let alone = disconnected.appendingPathComponent(RecordingFolder.projectName)
        try fm.copyItem(at:duplicate,to:alone)
        var empty = FamilyCatalog()
        let metadata = try CatalogStore.openProject(alone,in:&empty)
        precondition(metadata.location == .unavailable && metadata.take.edits.chapters == [chapter] && empty.tapes.isEmpty)
        let wrong = try RecordingFolder.create(at:root.appendingPathComponent("Other"))
        try fm.copyItem(at:duplicate,to:wrong.deletingLastPathComponent().appendingPathComponent(RecordingFolder.projectName))
        var unrelated = source
        unrelated.id = UUID()
        try unrelated.save(wrong)
        let mismatch = try CatalogStore.openProject(wrong.deletingLastPathComponent().appendingPathComponent(RecordingFolder.projectName),in:&empty)
        precondition(mismatch.location == .unavailable && empty.tapes.isEmpty)
        for (contents,reason) in [("{\"version\":9}","version 9"),("{\"version\":","can’t read"),
            (projectJSON.replacingOccurrences(of:"\"Capture\"",with:"\"../Capture\""),"invalid")] {
            let bytes = Data(contents.utf8)
            try LocalStore.save(bytes,to:alone)
            reject(reason) { _ = try CatalogStore.openProject(alone,in:&empty) }
            let kept = try Data(contentsOf:alone)
            precondition(kept == bytes)
        }
        print("PASS missing, changed and mismatched media kept metadata accessible. Unreadable, escaping and newer projects stayed untouched.")
    }
}
