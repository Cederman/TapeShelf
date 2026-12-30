// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Darwin
import Foundation

// Opt-in exercise of a three-hour tape. Encode one synthetic 15-second
// card, clone its compressed file and write fresh clocks for all 720 parts.
// This checks large offsets and the actual decoder, muxer and disk switch
// without writing hundreds of GB of uncompressed material.
extension ConsolidationTests {
    static func threeHours(_ root: URL) throws {
        setbuf(stdout,nil)
        let start = Date(), count = 720
        func report(_ text: String) { print("\(Int(-start.timeIntervalSinceNow))s   \(text)") }
        try check(try LocalStore.free(root) > 22_000_000_000,"Allow 22 GB free for this exercise.")
        let folder = try RecordingFolder.create(at:root.appendingPathComponent(name))
        var tools = try MediaTools.locate()
        tools.ffv1Coder = .range
        var session = ArchiveSession(projectLayout:1,ffv1Coder:.range,profile:CaptureProfile())
        session.title = name
        let writer = try SegmentWriter(folder:folder,id:1,start:0)
        var seed: UInt64 = 317
        for ms in stride(from:0,to:15_000,by:8) {
            for video in [true,false] where !video || ms%40 == 0 {
                var data = Data(repeating:video ? 128 : 0,count:video ? PALTransport.videoSize : 384*4)
                // A moving band of synthetic noise keeps the MKV over 4 GiB.
                if video {
                    data.withUnsafeMutableBytes { region in
                        let stripe = region.bindMemory(to:UInt64.self)
                        for i in 0..<1_600 {
                            seed = seed &* 6364136223846793005 &+ 1442695040888963407
                            stripe[i] = seed
                        }
                    }
                } else { data[3] = UInt8((ms/8)%120) }
                let block = IncomingBlock(video:video,hostNS:UInt64(ms)*1_000_000,payload:data,intact:true)
                try writer.write(TimestampedBlock(source:block,ms:ms))
            }
        }
        let first = try tools.finalize(writer.finish(),folder:folder)
        let template = SegmentPaths(folder,first)
        try fm.removeItem(at:template.staging)
        let rows = try PacketInfo.checkedRows(template.journal,part:first)
        let expected = try MediaStamp(template.master).bytes*Int64(count)
        report("Expected media bytes \(expected)")
        try check(expected > 1<<32 && expected < 10_000_000_000)
        session.segments = [first]
        for i in 1..<count {
            try autoreleasepool {
                var part = first
                part.id = i+1
                part.startMS = i*15_000
                part.endMS = part.startMS+15_000
                let paths = SegmentPaths(folder,part)
                try TrimFiles.clone(template.master,to:paths.master)
                var journal = Data(PacketInfo.header.utf8)
                for row in rows {
                    let kind = row.video ? "v" : "a"
                    let time = part.startMS+row.pts
                    journal.append(contentsOf:"\(kind),\(time*1_000_000),\(time),\(row.pts),\(row.length),1,\(row.offset)\n".utf8)
                }
                part.indexSHA256 = MasterMap.digest(journal)
                try LocalStore.save(journal,to:paths.journal)
                try LocalStore.json(part,at:paths.index)
                session.segments.append(part)
            }
        }
        session.closed = Date()
        session.state = "Verified"
        session.incomingMS = count*15_000
        try session.finishRecording(in:folder)
        let store = CatalogStore(directory:root.appendingPathComponent("Synthetic Shelf"))
        _ = try ArchiveSession.read(folder)
        let loaded = CatalogStore.refresh(FamilyCatalog(),specific:[folder])
        try check(loaded.catalog.tapes.count == 1,loaded.notes.joined())
        var shelf = loaded.catalog
        try shelf.edit(session.id) {
            var edits = TapeEdits()
            for n in 1...32 {
                try edits.approve(ApprovedChapter(atMS:320_000*n,title:"Chapter \(n+1)"))
            }
            edits.include(.init(cut:ReviewedCut(startMS:60_000,endMS:120_000,reason:"Excluded")))
            $0.decisions = edits
        }
        shelf = try store.commit(shelf)
        let clip = shelf.tapes[0].takes[0]
        let doc = try LocalStore.hash(clip.document!)
        let plan = try Consolidation(clip:clip)
        try check(plan.request.markers.count == 33 && plan.request.duration == 10_800_000)
        report("Beginning consolidation, \(plan.workspace) bytes of workspace")
        let job = ReviewJob()
        let entry = try plan.apply(to:shelf,store:store,job:job,status:{ value in
            if (value.part ?? 0)%120 == 0 && (!value.message.hasSuffix("%") || value.message.hasSuffix("0%")) {
                report(value.message)
            }
        })
        guard let current = entry.session, let master = current.master else { throw ArchiveError("Missing movie") }
        try check(current.segments.count == count && master.bytes > 1<<32 && master.chapters == plan.request.markers)
        try check(current.mediaKey == session.mediaKey && entry.footprint?.complete == true && !store.hasPendingTrim)
        try check(try LocalStore.hash(clip.document!) == doc)
        let files = fm.enumerator(atPath:clip.recordingFolder.path)!.allObjects.compactMap { $0 as? String }
        try check(files.filter { $0.hasSuffix(".mkv") } == ["Capture/Recording.mkv"])
        try check(files.filter { $0.hasSuffix(".tsmap") }.count == count)
        var fresh = FamilyCatalog()
        let opened = try CatalogStore.openProject(clip.document!,in:&fresh)
        try check(opened.take.project == clip.project && opened.entry.state.canReview)
        let reader = try MasterReader(folder:folder,session:current,check:{})
        for time in [0,59_960,60_000,5_400_000,10_785_000,10_799_960] {
            var fields = 0
            try reader.fields([time..<(time+40)],sound:true,check:{}) { field in
                try check(field.location != nil && !field.sound.isEmpty)
                fields += 1
            }
            try check(fields == 2)
        }
        // Decode the standalone movie without any .tsmap or Tape Shelf
        // reader. The repeated test card and stereo counters must match
        // the corresponding second in the first part after a large seek.
        func sample(_ second: Int, picture: Bool) throws -> String {
            var args = MediaTools.base + ["-ss",String(second),"-protocol_whitelist","file","-i",plan.movie.path,"-t","1"]
            args += picture ? ["-map","0:v:0","-pix_fmt","uyvy422","-f","rawvideo","pipe:1"]
                            : ["-map","0:a:0","-f","s16le","pipe:1"]
            var bytes = 0, hash = SHA256()
            try ReviewJob().stream(tools.ffmpeg,args,failure:"Standalone seek failed") { pipe in
                while let data = try pipe.read(upToCount:256*1024), !data.isEmpty {
                    hash.update(data:data)
                    bytes += data.count
                }
            }
            try check(bytes == (picture ? 25*PALTransport.videoSize : 48_000*4))
            return LocalStore.digest(hash)
        }
        for time in [5_400,10_240,10_797,10_799] {
            for video in [true,false] {
                try check(try sample(time,picture:video) == sample(time%15,picture:video))
            }
        }
        report("PASS independent MKV seeks including the final second of picture and stereo audio.")
        report("PASS one \(master.bytes)-byte MKV, 3 hours, 720 parts, 1,620,000 packets, 33 chapters, cold reopen and seeks through the final field.")
    }
}
