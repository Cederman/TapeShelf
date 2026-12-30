// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CryptoKit
import Darwin

extension MKVMarker {
    // The first recovered part can begin well after session zero. Concat
    // starts that part at zero. All subsequent offsets use journal times.
    static func snapshot(_ chapters: [ApprovedChapter], origin: Int, end: Int) throws -> [Self] {
        guard ArchiveSession.times.contains(origin), ArchiveSession.times.contains(end), end > origin else {
            throw ArchiveError("Finish or recover this recording before exporting an MKV.")
        }
        var result = [Self]()
        var ids = Set<UUID>()
        for chapter in ApprovedChapter.numbered(chapters,origin:origin) {
            guard (origin..<end).contains(chapter.atMS) else {
                throw ArchiveError("Move “\(chapter.title)” inside the recorded picture or sound.")
            }
            let start = chapter.atMS-origin
            guard start > (result.last?.startMS ?? -1), ids.insert(chapter.id).inserted else {
                throw ArchiveError("Two chapters share a marker. Move or remove “\(chapter.title)”.")
            }
            result.append(Self(startMS:start,title:try ApprovedChapter.normalizedTitle(chapter.title)))
        }
        if let first = result.first, first.startMS > 0 {
            result.insert(Self(startMS:0,title:ApprovedChapter.openingTitle),at:0)
        }
        return result
    }
}

struct MKVExport: Sendable {
    let folder: URL
    let id: UUID
    let key: String
    let origin: Int
    let duration: Int
    let markers: [MKVMarker]
    let destination: URL
    private(set) var project: (file:URL, original:RecordingProject, saved:RecordingProject)?

    init(clip: TakeLink, session: ArchiveSession) throws {
        guard clip.matches(session), clip.key != nil else { throw ArchiveError("Reopen the verified recording.") }
        try self.init(folder:clip.folder,session:session,chapters:clip.edits.chapters,destination:clip.mkv)
        if clip.portable {
            guard let file = clip.document, let original = clip.project, original.matches(session),
                  original == clip.originalProject else { throw ArchiveError("Save the project before exporting.") }
            var saved = original
            saved.lastExport = RecordingProject.Export(chapters:markers)
            saved.revision = UUID()
            project = (file,original,saved)
        }
    }

    init(folder: URL, session: ArchiveSession, chapters: [ApprovedChapter], destination: URL) throws {
        guard session.finished, let first = session.segments.first else {
            throw ArchiveError("Finish or recover this recording before exporting an MKV.")
        }
        self.folder = folder
        self.id = session.id
        self.key = session.mediaKey
        self.origin = first.startMS
        self.duration = session.lengthMS-origin
        self.markers = try MKVMarker.snapshot(chapters,origin:origin,end:session.lengthMS)
        self.destination = destination
    }

    // The movie is built beside its destination and published by rename.
    // On replacement the existing file is still in use during verification.
    // Measure the on-disk masters, never the uncompressed staging counters.
    struct Space: Equatable, Sendable {
        private(set) var movie: Int64 = 0
        private(set) var required: Int64

        init(chapters: Int) { required = 32_000_000 + Int64(chapters)*200_000 }

        mutating func add(_ bytes: Int64, name: String) throws {
            guard bytes > 0, bytes < (Int64.max-required-4096)/2 else {
                throw ArchiveError("Check the original file for \(name).")
            }
            movie += bytes
            required += bytes + bytes/100 + 4096
        }
    }

    func space(for parts: [SegmentInfo], replacing prior: Existing?) throws -> Space {
        var result = Space(chapters:markers.count)
        for part in parts {
            if part.slice != nil, result.movie > 0 { continue }
            var file = stat()
            guard lstat(SegmentPaths(folder,part).master.path,&file) == 0, file.st_mode & S_IFMT == S_IFREG else {
                throw ArchiveError("Check the original file for \(part.stem).")
            }
            guard prior?.device != file.st_dev || prior?.inode != file.st_ino else {
                throw ArchiveError("Keep the MKV separate from the original capture parts.")
            }
            try result.add(file.st_size,name:part.stem)
        }
        return result
    }

    // Prepare and sync both files before the publishing boundary. During a
    // replacement the old movie stays at the staged path until the project
    // rename succeeds. A full disk cannot truncate either destination.
    func publish(_ temp: URL, replacing prior: Existing?, job: ReviewJob, keepStage: inout Bool) throws {
        let root = destination.deletingLastPathComponent()
        let prepared = temp.deletingLastPathComponent().appendingPathComponent("Project.tapeshelf")
        let lock = try project.map { _ in try DiskLease(root,inspecting:true) }
        defer { withExtendedLifetime(lock) {} }
        if let project {
            guard project.file.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path,
                  try RecordingProject.load(project.file) == project.original else {
                throw ArchiveError("The project changed. Reopen it and export the latest chapters.")
            }
            try LocalStore.save(project.saved.bytes(),to:prepared)
        }
        guard try existing() == prior else { throw ArchiveError("The destination changed. Check the existing MKV before replacing it.") }
        // Commit the two renames together and confirm the folder before reporting success.
        try job.publish(lossless:true) {
            let mode = UInt32(prior == nil ? RENAME_EXCL : RENAME_SWAP)
            guard renamex_np(temp.path,destination.path,mode) == 0 else {
                throw ArchiveError("Couldn’t save the verified MKV safely on this volume. The original files are unchanged.")
            }
            keepStage = prior != nil
            let changed = prior != nil && (try? Self.identity(temp)) != prior
            let projectFailed: Bool
            if !changed, let project { projectFailed = rename(prepared.path,project.file.path) != 0 }
            else { projectFailed = false }
            if changed || projectFailed {
                guard renamex_np(destination.path,temp.path,mode) == 0 else {
                    throw ArchiveError("Couldn’t restore the previous movie. Keep the staging folder \(temp.deletingLastPathComponent().lastPathComponent) and check the disk.")
                }
                keepStage = false
                if changed { throw ArchiveError("The destination changed during export. Check the existing movie.") }
                throw ArchiveError("Couldn’t save the project. Its previous movie and chapters are unchanged.")
            }
            try LocalStore.syncFolder(root)
        }
        keepStage = false
    }

    func metadata(_ pictures: [MKVPicture]) -> Data {
        ChapterTrack.metadata(markers.indices.map { i in
            (markers[i].startMS, i+1 < markers.count ? markers[i+1].startMS : duration, markers[i].title)
        },pictures:Dictionary(uniqueKeysWithValues:pictures.map { ($0.index,$0.name) }))
    }

    struct Existing: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: Int
        let nanos: Int
    }

    func existing() throws -> Existing? {
        guard destination.isFileURL, destination.pathExtension.lowercased() == "mkv",
              !destination.lastPathComponent.lowercased().hasPrefix("part-") else {
            throw ArchiveError("Choose a separate MKV file outside the numbered capture parts.")
        }
        return try Self.identity(destination)
    }

    private static func identity(_ file: URL) throws -> Existing? {
        var info = stat()
        if lstat(file.path,&info) != 0 {
            if errno == ENOENT { return nil }
            throw ArchiveError("Cannot check the MKV destination. Check access to the recording folder.")
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw ArchiveError("The MKV destination is a link or a special file. Choose a regular file.")
        }
        return Existing(device:info.st_dev,inode:info.st_ino,size:info.st_size,
                        modified:info.st_mtimespec.tv_sec,nanos:info.st_mtimespec.tv_nsec)
    }
}

struct MKVProbe: Decodable {
    struct Stream: Decodable, Equatable {
        struct Flags: Decodable, Equatable { let attached_pic: Int }
        let disposition: Flags?
        let tags: [String:String]?
        let codec_type, codec_name, time_base: String
        let field_order, sample_aspect_ratio, pix_fmt, color_range, color_space, extradata_hash, sample_rate: String?
        let color_primaries, color_transfer, avg_frame_rate: String?
        let width, height, channels: Int?
    }
    struct Chapter: Decodable {
        let time_base: String
        let start: Int
        let tags: [String:String]
    }
    let streams: [Stream]
    let chapters: [Chapter]?

    static func read(_ file: URL, tools: MediaTools, media: RecordingFormat, markers: [MKVMarker]? = nil,
                     pictures: [MKVPicture] = [], fromMaster: Bool = false, job: ReviewJob = ReviewJob()) throws -> [Stream] {
        var fields = "stream=codec_type,codec_name,time_base,field_order,sample_aspect_ratio,pix_fmt,color_range,color_space,color_primaries,color_transfer,extradata_hash,sample_rate,width,height,channels"
        if media.clock == .sessionPTS { fields += ",avg_frame_rate" }
        fields += ":stream_disposition=attached_pic:stream_tags=filename,mimetype"
        if markers != nil { fields += ":chapter=time_base,start:chapter_tags=title,THUMBNAIL" }
        var json = Data()
        let failure = "Couldn’t read the MKV tracks and chapters."
        try job.stream(tools.probe,["-v","error","-protocol_whitelist","file","-f","matroska",
            "-show_data_hash","sha256","-show_entries",fields,"-of","json",file.path],failure:failure) { pipe in
            while let block = try pipe.read(upToCount:65_536), !block.isEmpty {
                try job.check()
                guard json.count+block.count <= 8_388_608 else { throw ArchiveError(failure) }
                json.append(block)
            }
        }
        guard let probe = try? JSONDecoder().decode(Self.self,from:json), probe.streams.count >= 2,
              fromMaster ? probe.streams.dropFirst(2).allSatisfy({ $0.disposition?.attached_pic == 1 }) :
                probe.streams.count == 2+pictures.count else {
            throw ArchiveError("Stream copy needs one picture track and one stereo sound track.")
        }
        let video = probe.streams[0], sound = probe.streams[1]
        guard video.codec_type == "video", video.codec_name == "ffv1", video.time_base == "1/1000",
              video.field_order == media.order, video.sample_aspect_ratio == media.aspect, video.pix_fmt == "yuv422p",
              video.color_range == media.range, video.color_space == media.matrix, video.width == media.width, video.height == media.height,
              media.primaries == nil || media.primaries == video.color_primaries,
              media.transfer == nil || media.transfer == video.color_transfer,
              media.clock != .sessionPTS || video.avg_frame_rate == media.fps,
              video.extradata_hash != nil, sound.codec_type == "audio", sound.codec_name == media.audio,
              sound.time_base == "1/1000", sound.channels == media.channels.count, sound.sample_rate == String(media.sampleRate) else {
            throw ArchiveError("Check the FFV1 picture format and 48 kHz stereo PCM sound.")
        }
        if let markers {
            let actual = probe.chapters ?? []
            let names = Dictionary(uniqueKeysWithValues:pictures.map { ($0.index,$0.name) })
            guard markers.count == actual.count, markers.indices.allSatisfy({ i in
                let stored = actual[i], expected = markers[i]
                return stored.time_base == "1/1000000000" && stored.start == expected.startMS*1_000_000 &&
                    stored.tags["title"]?.utf8.elementsEqual(expected.title.utf8) == true &&
                    stored.tags["THUMBNAIL"] == names[i]
            }) else { throw ArchiveError("The MKV chapter names, positions or pictures changed during export.") }
            // FFprobe exposes PNG attachments as attached pictures. They
            // must never become additional timed video tracks.
            for (file,picture) in zip(probe.streams.dropFirst(2),pictures) {
                guard file.disposition?.attached_pic == 1, file.codec_name == "png", file.width == 160, file.height == 120,
                      file.tags?["filename"] == picture.name, file.tags?["mimetype"] == "image/png" else {
                    throw ArchiveError("The MKV chapter thumbnails failed verification.")
                }
            }
        }
        return Array(probe.streams.prefix(2))
    }
}

// Read at most one part per track. The muxer may interleave video and PCM
// differently where the last picture extends into the next part.
private struct PacketCursor {
    let video: Bool
    var index = 0
    var rows = ArraySlice<PacketInfo>()
    var complete: Int { index - (rows.isEmpty ? 0 : 1) }
    mutating func next(_ parts: [SegmentInfo], folder: URL) throws -> PacketInfo? {
        if rows.isEmpty {
            guard index < parts.count else { return nil }
            let part = parts[index]
            let url = SegmentPaths(folder,part).journal
            rows = try PacketInfo.checkedRows(url,part:part).filter { $0.video == video }[...]
            index += 1
        }
        return rows.popFirst()
    }
}

extension ReviewJob {
    private func verifyPackets(_ movie: URL, request: MKVExport, parts: [SegmentInfo], tools: MediaTools,
                               pictures: [MKVPicture]) throws {
        let args = ["-v","error","-protocol_whitelist","file","-f","matroska","-show_entries",
                    "packet=stream_index,pts,size","-of","csv=p=0",movie.path]
        let failure = "The MKV packet times or PCM lengths differ from the recording."
        try stream(tools.probe,args,failure:failure) { pipe in
            var video = PacketCursor(video:true), audio = PacketCursor(video:false)
            var attachments = Set(pictures.indices)
            var complete = 0
            var pending = Data()
            while true {
                try check()
                let bytes = pipe.availableData
                if bytes.isEmpty { break }
                pending.append(bytes)
                while let end = pending.firstIndex(of:10) {
                    let line = String(decoding:pending[..<end],as:UTF8.self).split(separator:",")
                    pending.removeSubrange(...end)
                    guard line.count == 3, let stream = Int(line[0]), stream >= 0 else { throw ArchiveError(failure) }
                    if stream >= 2 {
                        guard attachments.remove(stream-2) != nil, line[1] == "N/A",
                              Int(line[2]) == pictures[stream-2].size else { throw ArchiveError(failure) }
                        continue
                    }
                    let row = try line[0] == "0" ? video.next(parts,folder:request.folder) : audio.next(parts,folder:request.folder)
                    guard let row, Int(line[1]) == row.sessionMS-request.origin, row.video || Int(line[2]) == row.length else {
                        throw ArchiveError(failure)
                    }
                }
                guard pending.count < 128 else { throw ArchiveError(failure) }
                let done = min(video.complete,audio.complete)
                if done > complete {
                    complete = done
                    checked(complete,of:parts.count,detail:"Checking packet times")
                }
            }
            guard pending.isEmpty, attachments.isEmpty, try video.next(parts,folder:request.folder) == nil,
                  try audio.next(parts,folder:request.folder) == nil else { throw ArchiveError(failure) }
        }
    }

    // One header check, then four checks per part (timestamps, picture,
    // sound, original files). The last unit belongs to publication.
    private func checked(_ count: Int, of parts: Int, detail: String) {
        update(.validate,1+count,parts*4+2,detail,lossless:true)
    }

    // Decode the entire output. Split at the original frame and sample counts
    // and compare each part with its pre-encoding digest, including at joins.
    private func verifySamples(_ movie: URL, video: Bool, parts: [SegmentInfo], tools: MediaTools) throws {
        var args = MediaTools.base + ["-protocol_whitelist","file","-f","matroska","-i",movie.path]
        args += video ? ["-map","0:v:0","-fps_mode","passthrough","-pix_fmt","uyvy422","-f","rawvideo","pipe:1"]
                      : ["-map","0:a:0","-c:a","pcm_s16le","-f","s16le","pipe:1"]
        let failure = video ? "The decoded picture differs from the original." : "The decoded stereo sound differs from the original."
        try stream(tools.ffmpeg,args,failure:failure) { pipe in
            var buffer = [UInt8](repeating:0,count:1<<20)
            let base = parts.count * (video ? 1 : 2)
            let detail = video ? "Checking picture" : "Checking sound"
            for (index,part) in parts.enumerated() {
                checked(base+index,of:parts.count,detail:detail)
                var hash = SHA256()
                var remaining = video ? part.videoFrames*part.media.videoSize : part.soundFrames*part.media.audioStride
                while remaining > 0 {
                    try check()
                    let count = buffer.withUnsafeMutableBytes { region -> Int in
                        let n = Darwin.read(pipe.fileDescriptor,region.baseAddress,min(remaining,region.count))
                        if n > 0 { hash.update(bufferPointer:UnsafeRawBufferPointer(rebasing:region[..<n])) }
                        return n
                    }
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw ArchiveError(part.stem + ". " + failure) }
                    remaining -= count
                }
                guard LocalStore.digest(hash) == (video ? part.pictureSHA256 : part.soundSHA256) else {
                    throw ArchiveError(part.stem + ". " + failure)
                }
                checked(base+index+1,of:parts.count,detail:detail)
            }
        }
    }

    @discardableResult
    func exportMKV(_ request: MKVExport, replacing: MKVExport.Existing? = nil,
                   space: (URL) throws -> Int64 = LocalStore.free,
                   beforePublish: () throws -> Void = {},
                   status: @Sendable (String) -> Void = { _ in }) throws -> URL {
        try check()
        let folder = request.folder, destination = request.destination, root = destination.deletingLastPathComponent()
        let lease = try DiskLease(folder,inspecting:true)
        defer { withExtendedLifetime(lease) {} }
        let session = try RecordingFolder.readMedia(folder,check:check)
        guard session.finished, session.id == request.id, session.mediaKey == request.key else {
            throw ArchiveError("Locate the verified recording before exporting an MKV.")
        }
        guard try request.existing() == replacing else { throw ArchiveError("Check the existing MKV and choose Replace to export again.") }
        let parts = session.segments
        let needed = try request.space(for:parts,replacing:replacing).required
        func checkSpace() throws {
            guard try space(root) > needed else {
                throw ArchiveError("Free up space in the recording folder. The MKV needs \(StorageText.size(needed)) while Tape Shelf checks it.")
            }
        }
        try checkSpace()
        let stage = root.appendingPathComponent(".MKV-\(UUID().uuidString)",isDirectory:true)
        try LocalStore.directory(stage)
        var keepStage = false
        defer { if !keepStage { try? FileManager.default.removeItem(at:stage) } }
        let temp = stage.appendingPathComponent("Movie.mkv")
        let verified = try buildMKV(request,session:session,stage:stage,temp:temp,checkSpace:checkSpace,status:status)
        try beforePublish()
        let current = try ArchiveSession.read(folder)
        guard current.finished, current.id == request.id, current.mediaKey == request.key,
              try MediaStamp(temp) == verified else {
            throw ArchiveError("The recording changed. Check the original files before exporting again.")
        }
        try request.publish(temp,replacing:replacing,job:self,keepStage:&keepStage)
        return destination
    }

    // Both workflows verify the same output. Only an ordinary export
    // publishes here. Consolidation already owns the source lease and
    // must keep cancellation open until the editable indexes are safe.
    func buildMKV(_ request: MKVExport, session: ArchiveSession, stage: URL, temp: URL,
                  adopting: URL? = nil, protect: Bool = false, checkSpace: () throws -> Void,
                  status: (String) -> Void) throws -> MediaStamp {
        let folder = request.folder, parts = session.segments
        let tools = try MediaTools.locate()
        if let master = session.master {
            status("Checking the original MKV…")
            try master.verify(in:folder,progress:{ done in
                update(.checkSource,done,100,"Reading the original MKV · \(done)%",lossless:true)
            },check:check)
        }
        var list = "ffconcat version 1.0\n"
        var format: [MKVProbe.Stream]?
        var covered = Set<Int>()
        var frames = ChapterFrames(request)
        var lastPicture = -1, lastSound = -1
        var next = 0
        let preparation = parts.count + request.markers.count
        update(.checkSource,0,preparation,"Reading capture",lossless:true)
        status("Checking capture parts…")
        for (i,part) in parts.enumerated() {
            try check()
            update(.checkSource,i,preparation,"Checking part \(i+1) of \(parts.count)",lossless:true)
            let files = SegmentPaths(folder,part)
            do {
                try ensureIntegrity(files,part)
                if session.master == nil || i == 0 {
                    let streams = try MKVProbe.read(files.master,tools:tools,media:part.media,fromMaster:session.master != nil,job:self)
                    guard format == nil || streams == format else { throw ArchiveError("The track settings differ from the first part.") }
                    format = streams
                }
                let rows = try PacketInfo.checkedRows(files.journal,part:part)
                guard rows.contains(where:{ $0.pts == 0 }) else { throw ArchiveError("The first packet has no matching start time.") }
                // Compare marker times with the union of actual sound and
                // picture intervals. A hole in both tracks has no seek target.
                for row in rows.sorted(by:{ $0.sessionMS < $1.sessionMS }) {
                    guard row.sessionMS > (row.video ? lastPicture : lastSound) else {
                        throw ArchiveError("The packet times overlap the preceding part.")
                    }
                    if row.video { lastPicture = row.sessionMS } else { lastSound = row.sessionMS }
                    frames.consider(row,part:part.id)
                    let start = row.sessionMS-request.origin
                    let end = row.coverageEndMS-request.origin
                    while next < request.markers.count && request.markers[next].startMS < end {
                        if request.markers[next].startMS >= start { covered.insert(next) }
                        next += 1
                    }
                }
                if session.master != nil { continue }
                let path = files.master.path
                guard !path.contains("\n"), !path.contains("\r") else { throw ArchiveError("Remove line breaks from the recording folder name.") }
                list += "file 'file:" + path.replacingOccurrences(of:"'",with:"'\\''") + "'\n"
                if i+1 < parts.count {
                    let delta = parts[i+1].startMS-part.startMS
                    guard delta > 0 else { throw ArchiveError("The next part starts at the same time.") }
                    list += "duration \(delta*1000)us\n"
                }
            } catch {
                try check()
                throw ArchiveError("Cannot join \(part.stem). " + error.localizedDescription)
            }
        }
        if let missing = request.markers.indices.first(where:{ !covered.contains($0) }) {
            throw ArchiveError("Move “\(request.markers[missing].title)” out of the gap in the recording.")
        }
        try checkSpace()
        var args = MediaTools.base + ["-stats_period","0.2","-progress","pipe:1","-copyts","-protocol_whitelist","file"]
        if session.master != nil {
            args += ["-f","matroska","-i",folder.appendingPathComponent(RecordingMaster.filename).path]
        } else if adopting == nil {
            let playlist = stage.appendingPathComponent("Parts.ffconcat")
            try LocalStore.stage(Data(list.utf8),at:playlist)
            args += ["-f","concat","-safe","0","-i",playlist.path]
        }
        var pictures = [MKVPicture]()
        if request.markers.isEmpty { args += ["-map_metadata","-1","-map_chapters","-1"] }
        else {
            update(.checkSource,parts.count,preparation,"Making thumbnails",lossless:true)
            status("Making chapter thumbnails…")
            pictures = try frames.write(session,folder:folder,stage:stage,tools:tools,check:check) { count in
                update(.checkSource,parts.count+count,preparation,"Making thumbnails · \(count) saved",lossless:true)
            }
            let metadata = stage.appendingPathComponent("Chapters.ffmetadata")
            try LocalStore.stage(request.metadata(pictures),at:metadata)
            args += ["-protocol_whitelist","file","-f","ffmetadata","-i",metadata.path,"-map_metadata","1","-map_chapters","1"]
        }
        for picture in pictures { args += ["-attach",picture.name] }
        if !pictures.isEmpty { args += ["-metadata:s:t","mimetype=image/png"] }
        args += ["-map_metadata:s","-1","-map","0:v:0","-map","0:a:0","-c","copy","-field_order:v",session.media.order,
                 "-avoid_negative_ts","disabled","-f","matroska",temp.path]
        if let adopting {
            status("Checking the existing Full MKV…")
            try TrimFiles.clone(adopting,to:temp)
        } else {
            update(.copy,0,request.duration,"Picture & sound",lossless:true)
            status("Copying the full picture and sound…")
            try stream(tools.ffmpeg,args,directory:stage,failure:"Couldn’t write the MKV. Check free space and the capture parts.") {
                readProgress($0,stage:.copy,total:request.duration,detail:"Picture & sound")
            }
        }
        try check()
        let handle = try MasterMap.open(temp)
        guard try MediaStamp(temp,handle:handle).exclusive, fchmod(handle.fileDescriptor,protect ? 0o400 : 0o600) == 0 else {
            throw ArchiveError("Couldn’t protect the verified MKV.")
        }
        try handle.synchronize()
        let stamp = try MediaStamp(temp,handle:handle)
        try handle.close()
        update(.validate,0,parts.count*4+2,"Checking tracks and chapters",lossless:true)
        status("Checking the MKV…")
        try MatroskaChapters.verify(temp,markers:request.markers,pictures:pictures,duration:request.duration,check:check)
        guard try MKVProbe.read(temp,tools:tools,media:session.media,markers:request.markers,pictures:pictures,job:self) == format else {
            throw ArchiveError("The MKV tracks differ from the capture.")
        }
        checked(0,of:parts.count,detail:"Checking packet times")
        try verifyPackets(temp,request:request,parts:parts,tools:tools,pictures:pictures)
        try verifySamples(temp,video:true,parts:parts,tools:tools)
        try verifySamples(temp,video:false,parts:parts,tools:tools)
        for (i,part) in parts.enumerated() {
            try check()
            checked(3*parts.count+i,of:parts.count,detail:"Verifying part \(i+1) of \(parts.count)")
            try ensureIntegrity(SegmentPaths(folder,part),part)
        }
        checked(4*parts.count,of:parts.count,detail:"Saving MKV")
        guard try MediaStamp(temp) == stamp else { throw ArchiveError("The MKV changed during verification.") }
        return stamp
    }
}
