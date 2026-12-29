// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

enum CatalogTests {
    private static func checkTapeDetails(_ session: ArchiveSession, folder: URL, root: URL) throws {
        let store = CatalogStore(directory:root.appendingPathComponent("Label shelf"))
        var book = FamilyCatalog()
        let id = try book.include(session,at:folder)
        let legacy = TapeLabel(name:"Summer",about:"Harbour",notes:"One old note\non two lines")
        let encoded = try JSONEncoder().encode(legacy)
        var label = try JSONDecoder().decode(TapeLabel.self,from:encoded)
        precondition(label.noteEntries == [legacy.notes])
        label.noteEntries += ["Söndag\nLighthouse", "Sailing lesson", "Sailing lesson"]
        book.tapes[0].label = label
        book.selected = id
        book.focused = session.id
        book = try store.commit(book)
        let first = try store.load()
        precondition(first.tapes[0].label == label)
        for word in ["Harbour","old note","lighthouse","sailing"] {
            precondition(first.visible(search:word,states:[:]).map(\.id) == [id])
        }
        var tooLong = label
        tooLong.noteEntries = [String(repeating:"A",count:32_000),"B"]
        do { try tooLong.validate(); fatalError("Ignored the combined notes limit.") } catch {}
        let live = first.tapes[0]
        var changed = live
        changed.label.name = "Another title"
        do { try book.removeTape(changed); fatalError("Accepted a stale selection.") } catch {}
        try book.removeTape(book.tapes[0])
        book = try store.commit(book)
        let reopened = try store.load()
        precondition(reopened.selected == nil && reopened.focused == nil && reopened.tapes.isEmpty)
        precondition(reopened.removed.first?.label == label && reopened.visible(search:"sailing",states:[:]).isEmpty)
        let visibleOnDisk = CatalogStore.refresh(FamilyCatalog(),roots:[root])
        precondition(visibleOnDisk.catalog.positions(session.id) != nil)
        let refreshed = CatalogStore.refresh(reopened,roots:[root])
        precondition(refreshed.catalog.positions(session.id) == nil)
        let background = CatalogStore.refresh(reopened,specific:[folder])
        precondition(background.catalog.positions(session.id) == nil)
        let added = CatalogStore.refresh(reopened,specific:[folder],restoreRemoved:true)
        precondition(added.catalog.tapes.first?.label == label && added.catalog.removed.isEmpty)
        try book.restoreTape(id)
        precondition(book.tapes[0].label == label && book.removed.isEmpty)
        let oldCode = book.tapes[0].code
        book.tapes[0].takes[0].path = root.appendingPathComponent("Unavailable/Capture").path
        book = try store.commit(book)
        let missing = book.tapes[0]
        try book.removeTape(missing)
        book = try store.commit(book)
        try book.restoreTape(id)
        book = try store.commit(book)
        precondition(book.tapes[0] == missing && book.tapes[0].code == oldCode)
        print("PASS old multiline notes, independent duplicate entries, search and restore, explicit re-add, stale removal and a missing recording.")

        var sibling = session
        sibling.id = UUID()
        try book.include(sibling,at:folder)
        let group = book.tapes[0]
        precondition(group.takes.count == 2)
        book.selected = group.id
        book.focused = sibling.id
        book.review = ReviewLocation(clip:sibling.id,key:"test",path:folder.path,time:0,page:"Tape",
            zoomed:false,center:0,chapter:nil,gap:nil,note:nil,notesExpanded:false,included:[],
            trimDraft:nil,muted:true,stereo:false)
        book.replay = book.review
        try book.removeTape(group)
        precondition(book.review == nil && book.replay == nil && book.focused == nil)
        var newPass = sibling
        newPass.id = UUID()
        let newID = try book.include(newPass,at:folder)
        precondition(newID != group.id && book.removed.count == 1)
        try book.restoreTape(group.id)
        try book.validate()
        precondition(book.tapes.count == 2 && book.tapes.last == group)
        var emptyCard = group
        emptyCard.takes = []
        book.tapes[1] = emptyCard
        try book.removeTape(emptyCard)
        try book.restoreTape(emptyCard.id)
        precondition(book.tapes.last == emptyCard)
        print("PASS grouped clips, a new pass while removed, stale review positions and an orphan label with no clips.")
    }

    // Consecutive removals must keep every Restore action, including
    // when several missing tapes have the same title as a playable one.
    private static func checkRemovedList(_ session: ArchiveSession, folder: URL, root: URL) throws {
        let store = CatalogStore(directory:root.appendingPathComponent("Removed shelf"))
        var book = FamilyCatalog()
        book.selected = try book.include(session,at:folder)
        book.focused = session.id
        for i in 1...5 {
            var offline = session
            offline.id = UUID()
            offline.tapeID = UUID()
            try book.include(offline,at:root.appendingPathComponent("Unavailable \(i)/Capture"))
            book.tapes[i].label.noteEntries = ["Same sleeve","Entry \(i)"]
        }
        _ = try store.commit(book)
        book = try store.load()
        let active = book.tapes[0], missing = Array(book.tapes.dropFirst())
        let snapshot = CatalogStore.refresh(book)
        precondition(snapshot.entries[session.id]?.state.canReview == true)
        for card in missing {
            precondition(snapshot.entries[card.takes[0].id]?.state == .missing)
            try book.removeTape(card)
            book = try store.commit(book)
        }
        book = try store.load()
        precondition(book.tapes == [active] && book.focused == session.id && book.selected == active.id)
        precondition(book.removed == Array(missing.reversed()))
        try book.restoreTape(missing[2].id)
        _ = try store.commit(book)
        let reopened = try store.load()
        precondition(reopened.tapes == [active,missing[2]])
        precondition(reopened.removed == book.removed && reopened.removed.count == 4)
        print("PASS five offline tapes removed, one restored by ID after reload, matching playable tape unchanged.")
    }

    private static func checkFootprints(_ session: ArchiveSession, under root: URL) throws {
        let a = root.appendingPathComponent("Sizes A",isDirectory:true)
        let b = root.appendingPathComponent("Sizes B",isDirectory:true)
        try LocalStore.directory(a)
        try LocalStore.directory(b)
        var fixture = session
        fixture.segments = Array(session.segments.prefix(1))
        fixture.captureLog = nil
        try fixture.save(a)
        try fixture.save(b)
        let partA = SegmentPaths(a,fixture.segments[0])
        let partB = SegmentPaths(b,fixture.segments[0])
        try Data(repeating:1,count:210).write(to:partA.master)
        try Data(repeating:2,count:30).write(to:partA.journal)
        try Data(repeating:3,count:20).write(to:partA.index)
        try Data(repeating:4,count:40).write(to:partA.staging)
        try FileManager.default.linkItem(at:partA.master,to:partB.master)
        try FileManager.default.linkItem(at:partA.journal,to:partA.folder.appendingPathComponent("Capture report.md"))
        try FileManager.default.createSymbolicLink(at:partB.journal,withDestinationURL:partA.journal)
        try Data(repeating:5,count:4096).write(to:a.appendingPathComponent("Unrelated.mp4"))
        let alias = root.appendingPathComponent("Folder link",isDirectory:true)
        try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:a)
        let manifestA = try Data(contentsOf:a.appendingPathComponent(ArchiveSession.indexName)).count
        let manifestB = try Data(contentsOf:b.appendingPathComponent(ArchiveSession.indexName)).count
        let first = RecordingFootprint.measure(fixture,in:a)
        let second = RecordingFootprint.measure(fixture,in:b)
        precondition(first?.complete == true && first?.bytes == Int64(manifestA+300))
        precondition(second?.complete == false && second?.bytes == Int64(manifestB+210))
        precondition(RecordingFootprint.measure(fixture,in:alias) == nil)
        precondition(RecordingFootprint.viewingCopyBytes(partB.journal) == nil)
        let total = RecordingFootprint.total([first,second,nil])
        precondition(!total.complete && total.bytes == Int64(manifestA+manifestB+300))
        precondition(RecordingFootprint.total([nil]).bytes == nil)
    }

    static func run(_ session: ArchiveSession, folder: URL, copy: URL, trim: URL, root: URL) throws {
        let local = root.appendingPathComponent("Standalone tests",isDirectory:true)
        try LocalStore.directory(local)
        try checkFootprints(session,under:local)
        try checkTapeDetails(session,folder:folder,root:root)
        try checkRemovedList(session,folder:folder,root:local)
        let store = CatalogStore(directory:local.appendingPathComponent("Library",isDirectory:true))
        let empty = try store.load()
        precondition(empty.tapes.isEmpty)
        let found = CatalogStore.refresh(empty,roots:[root])
        let loc = found.catalog.positions(session.id)!
        var shelf = found.catalog
        let first = shelf.tapes[loc.0].takes[loc.1]
        precondition(first.id == session.id && found.entries[first.id]?.state == .ready)
        precondition(found.entries[first.id]?.copy?.path == copy.path)
        let mp4Bytes = try FileManager.default.attributesOfItem(atPath:copy.path)[.size] as? NSNumber
        precondition(found.entries[first.id]?.viewingCopyBytes == mp4Bytes?.int64Value)
        precondition(found.entries[first.id]?.footprint?.bytes != nil)
        precondition(CatalogStore.playbackLog(trim,for:session) == nil)
        let full = CatalogStore.playbackLog(copy,for:session)!
        precondition(full.sourceMS(at:399)==399 && full.movieMS(at:400)==400 && full.sourceMS(at:1000)==nil)
        let mark = try SavedMoment(name:"Ögonblick",at:415,in:session,folder:folder)
        precondition(mark.part == 2 && mark.frame == 1 && !mark.uncertain)
        let selection = ClipRange.near(mark.atMS,radius:180,length:session.lengthMS)
        let range = try selection.checked(session.lengthMS)
        precondition(range == 200..<600)
        try shelf.edit(first.id) {
            $0.moments.append(mark)
            $0.trim = selection
        }
        let idx = loc.0
        shelf.tapes[idx].label = TapeLabel(name:"E-180",format:.compact,ink:.denim,filmed:"1989",about:"Avslutning")
        shelf.selected = session.tapeID
        shelf.focused = session.id
        shelf = try store.commit(shelf)
        let saved = try store.load()
        let savedIndex = try store.load(projects:false)
        precondition(savedIndex.tapes[idx].takes[loc.1].moments.isEmpty)
        precondition(saved == shelf && saved.tapes[idx].takes[loc.1].moments.first?.frame == 1)
        precondition(saved.visible(search:"ögonblick",states:found.entries).map(\.id) == [session.tapeID])
        precondition(saved.visible(filter:.undated,states:found.entries).allSatisfy { $0.id != session.tapeID })
        var different = session
        different.id = UUID()
        different.tapeID = UUID()
        different.title = "E-180"
        let secondFolder = local.appendingPathComponent("VHS Second",isDirectory:true)
        try FileManager.default.copyItem(at:folder,to:secondFolder)
        try different.save(secondFolder)
        try shelf.include(different,at:secondFolder)
        precondition(shelf.tapes.count == saved.tapes.count+1)
        precondition(shelf.visible(search:"E-180",states:[:]).count == 2)
        do {
            _ = try CatalogStore.relink(first,at:secondFolder)
            fatalError("Different capture with the same title passed")
        } catch { }
        try shelf.move(different.id,to:session.tapeID)
        shelf.reorder(different.id,by:-1)
        precondition(shelf.tapes[idx].takes.map(\.id) == [different.id,session.id])
        try shelf.move(different.id,to:nil)
        precondition(shelf.tapes.count == saved.tapes.count+1)
        var again = session
        again.id = UUID()
        let thirdFolder = local.appendingPathComponent("VHS Third",isDirectory:true)
        try LocalStore.directory(thirdFolder)
        try again.save(thirdFolder)
        try shelf.include(again,at:thirdFolder)
        try shelf.include(again,at:thirdFolder)
        precondition(shelf.tapes[idx].takes.count == 2)
        let missing = CatalogStore.refresh(shelf)
        precondition(missing.entries[again.id]?.state == .incomplete)
        precondition(missing.entries[again.id]?.footprint?.complete == false)
        precondition(missing.catalog.visible(filter:.needs,states:missing.entries).contains { $0.id == session.tapeID })
        let moved = local.appendingPathComponent("renamed by a family member",isDirectory:true)
        try FileManager.default.moveItem(at:secondFolder,to:moved)
        let offline = CatalogStore.refresh(shelf)
        precondition(offline.entries[different.id]?.state == .missing)
        precondition(offline.entries[different.id]?.footprint == nil)
        precondition(!TakeState.missing.needsAttention && !TakeState.missing.canReview)
        precondition(TakeState.missing.rawValue == "Locate folder")
        precondition(offline.catalog.visible(filter:.missing,states:offline.entries).contains { $0.takes.contains { $0.id == different.id } })
        let (x,y) = shelf.positions(different.id)!
        let unavailable = shelf.tapes[x].takes[y]
        let restored = try CatalogStore.relink(unavailable,at:moved)
        precondition(restored.previous == [secondFolder.path] && restored.folder.path == moved.path)
        try shelf.edit(restored.id) { $0 = restored }
        let movedState = CatalogStore.refresh(shelf)
        precondition(movedState.entries[different.id]?.state == .ready)
        let journal = SegmentPaths(moved,different.segments[0]).journal
        try LocalStore.save(Data("changed".utf8),to:journal)
        do {
            _ = try CatalogStore.relink(unavailable,at:moved)
            fatalError("Rejected checksum mismatch was expected.")
        } catch { }
        shelf = try store.commit(shelf)
        let prior: FamilyCatalog = try LocalStore.load(store.backup)
        precondition(prior == savedIndex)
        do { _ = try store.commit(saved); fatalError("Lost edits to a stale save.") } catch { }
        let current = try store.load()
        precondition(current == shelf)
        do {
            _ = try store.restorePrevious(matching:saved.revision)
            fatalError("Replaced a readable index")
        } catch { }
        let broken = Data("{partial".utf8)
        try LocalStore.save(broken,to:store.index)
        do { _ = try store.commit(current); fatalError("Overwrote damaged index") } catch { }
        do { _ = try store.restorePrevious(matching:UUID()); fatalError("Stale backup accepted") } catch { }
        let rescue = try store.restorePrevious(matching:saved.revision)
        let repaired = try store.load()
        let preserved = try Data(contentsOf:rescue)
        let previous = try store.previous()
        precondition(repaired.tapes == saved.tapes && repaired.revision != saved.revision && preserved == broken && previous == savedIndex)
        print("PASS restore only an unreadable catalog, preserve the damaged file and backup, reject stale restore.")
        for date in ["0000","1989-13","1989-02-29","not a date","1993-9"] {
            do { try TapeLabel(name:"Familj",filmed:date).validate(); fatalError("Bad date") } catch { }
        }
        for date in ["1989","1989-06","1992-02-29"] { try TapeLabel(name:"Familj",filmed:date).validate() }
        var many = FamilyCatalog()
        for i in 0..<137 {
            different.id = UUID()
            different.tapeID = UUID()
            different.title = "Årets minne №\(i) · 家族 家庭"
            try many.include(different,at:folder)
            if i%2 == 0 { many.tapes[i].label.filmed = "199\(i%10)" }
        }
        many.groupEras = true
        for mode in ShelfStyle.allCases {
            many.style = mode
            for sort in ShelfSort.allCases {
                many.sort = sort
                let visible = many.visible(search:"家族",states:[:])
                precondition(visible.count==137 && visible.first?.label.era=="1990s" && visible.last?.label.era=="Undated")
            }
        }
        try many.validate()
        let unchanged = try ArchiveSession.read(folder)
        precondition(unchanged.mediaKey == session.mediaKey && unchanged.moments.count == session.moments.count)
        print("PASS 137 multilingual tapes, era/sort/filter, duplicate sleeve labels, grouping, take order, offline move, relink with hashes, local edits, backup and stale-write guard.")
        print("PASS exact review mark across the part boundary, highlighted range, full-copy mapping and trim rejection. Original manifest unchanged.")
    }
}
