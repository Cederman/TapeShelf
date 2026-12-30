// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

extension ArchiveEvent {
    // Keep the source ID in the report. This line at zero is provenance,
    // not a signal failure or a reason to seek to the first picture.
    private static let recoveryPrefix = "Recovered copy of "
    private static let recoverySuffix = ". Check the ending."
    static func recovery(of id: UUID) -> Self {
        Self(atMS:0,track:"Session",reason:recoveryPrefix + id.uuidString + recoverySuffix)
    }
    var isRecoveryNote: Bool {
        guard atMS == 0, track == "Session", reason.hasPrefix(Self.recoveryPrefix),
              reason.hasSuffix(Self.recoverySuffix) else { return false }
        let id = reason.dropFirst(Self.recoveryPrefix.count).dropLast(Self.recoverySuffix.count)
        return UUID(uuidString:String(id)) != nil
    }
}

extension ArchiveSession {
    var recoveredCopy: Bool { events.contains(where:\.isRecoveryNote) }
}

// Recovery never resumes an old session or modifies the source media. Closed
// files are rechecked. Only whole journalled packets are copied from a spool.
enum ArchiveRecovery {
    static func sessions(in root: URL) throws -> [(URL,ArchiveSession)] {
        let contents = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey],options:[.skipsHiddenFiles])
        return contents.compactMap { folder -> (URL,ArchiveSession)? in
            guard folder.lastPathComponent.hasPrefix("VHS "),
                  let values = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let item = try? ArchiveSession.read(RecordingFolder.capture(in:folder)) else { return nil }
            return (RecordingFolder.capture(in:folder),item)
        }.sorted { $0.1.created > $1.1.created }
    }

    private static func regular(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { return false }
        return v.isRegularFile == true && v.isSymbolicLink != true
    }

    static func missingParts(_ session: ArchiveSession, in folder: URL) -> [Int] {
        if let movie = session.master,
           (try? MediaStamp(folder.appendingPathComponent(RecordingMaster.filename)).bytes) != movie.bytes {
            return session.segments.map(\.id)
        }
        return session.segments.compactMap { part in
            let files = SegmentPaths(folder,part)
            if part.slice != nil {
                let indexes = [files.packetMap,files.index,files.journal]
                return indexes.allSatisfy { (try? MediaStamp($0)) != nil } ? nil : part.id
            }
            return part.verified && (!regular(files.master) || !regular(files.journal)) ? part.id : nil
        }
    }

    private static func copyClosed(_ part: SegmentInfo, from old: SegmentPaths, to folder: URL, as id: Int,
                                   tools: MediaTools) throws -> SegmentInfo {
        guard regular(old.master), regular(old.journal) else { throw ArchiveError("Missing or unavailable master or index.") }
        if let expected = part.masterSHA256, try LocalStore.hash(old.master) != expected {
            throw ArchiveError("The closed master differs from its recorded checksum.")
        }
        var result = part
        result.id = id
        result.locatedMaster = nil
        let paths = SegmentPaths(folder,result)
        try FileManager.default.copyItem(at:old.master,to:paths.master)
        try FileManager.default.copyItem(at:old.journal,to:paths.journal)
        guard regular(paths.master), regular(paths.journal) else { throw ArchiveError("The copy is not a regular file.") }
        try tools.verify(result,movie:paths.master,journal:paths.journal)
        result.masterSHA256 = try LocalStore.hash(paths.master)
        if let expected = part.masterSHA256, expected != result.masterSHA256 {
            throw ArchiveError("The copy differs from the original master.")
        }
        guard chmod(paths.master.path,0o400) == 0 else { throw ArchiveError("Could not protect this copy.") }
        result.verified = true
        result.error = nil
        try LocalStore.json(result,at:paths.index)
        return result
    }

    // Only move failed files within our new, private destination. No touch to
    // the original. The next intact part can reuse the output number safely.
    private static func setAside(_ paths: SegmentPaths, sourceID: Int) throws {
        let leftovers = [paths.master,paths.journal,paths.index,paths.staging].filter {
            FileManager.default.fileExists(atPath:$0.path)
        }
        guard !leftovers.isEmpty else { return }
        let name = "Unchecked part \(sourceID) " + UUID().uuidString.prefix(8)
        let dir = paths.folder.appendingPathComponent(String(name),isDirectory:true)
        try LocalStore.directory(dir)
        for file in leftovers {
            try FileManager.default.moveItem(at:file,to:dir.appendingPathComponent(file.lastPathComponent))
        }
        try LocalStore.syncFolder(dir)
    }

    static func recover(_ selection: URL, to root: URL, tools: MediaTools) throws -> URL {
        let source = RecordingFolder.capture(in:selection)
        let lease = try DiskLease(source,inspecting:true)
        defer { withExtendedLifetime(lease) {} }
        let previous = try RecordingFolder.readMedia(source)
        guard previous.master == nil else {
            throw ArchiveError("This recording uses one MKV. Restore the complete project folder from a backup to recover missing files.")
        }
        let count = previous.segments.count + (previous.activePart == nil ? 0 : 1)
        guard count > 0 else { throw ArchiveError("There is no indexed media to recover.") }
        guard try LocalStore.free(root) > 2_500_000_000 else { throw ArchiveError("Choose a destination with more space.") }
        var tools = tools
        tools.ffv1Coder = previous.ffv1Coder ?? .rice
        try tools.ready()
        let recording = root.appendingPathComponent("VHS Recovery " + UUID().uuidString,isDirectory:true)
        let out = try RecordingFolder.create(at:recording)
        let lock = try DiskLease(out)
        defer { withExtendedLifetime(lock) {} }
        var copy = previous
        copy.id = UUID()
        copy.projectLayout = 1
        copy.captureLog = CaptureLog.carry(previous.captureLog,from:source,to:out)
        copy.title = String(previous.title.prefix(200)) + " (recovered)"
        copy.closed = nil
        copy.state = "Recovery in progress"
        copy.failure = nil
        copy.segments = []
        for i in copy.moments.indices {
            copy.moments[i].part = nil
            copy.moments[i].frame = nil
            copy.moments[i].uncertain = true
            copy.moments[i].estimated = true
        }
        copy.activePart = nil
        copy.events.append(.recovery(of:previous.id))
        if let message = previous.failure {
            copy.events.append(ArchiveEvent(atMS:previous.incomingMS,track:"Session",reason:message))
        }
        try copy.save(out)
        try LocalStore.syncFolder(root)
        var skipped = 0
        do {
            for id in 1...count {
                guard try LocalStore.free(out) > 1_000_000_000 else {
                    throw ArchiveError("Recovery stopped to preserve disk space. Choose a larger destination.")
                }
                let old = SegmentPaths(source,id <= previous.segments.count ? previous.segments[id-1] : SegmentInfo(id:id,startMS:0,endMS:0))
                let target = copy.segments.count+1
                let new = SegmentPaths(out,SegmentInfo(id:target,startMS:0,endMS:0))
                var known: SegmentInfo? = id <= previous.segments.count ? previous.segments[id-1] : nil
                // The sidecar may be newer than the top-level index after a
                // crash. Never replace known incoming hashes with others.
                if regular(old.index), let saved: SegmentInfo = try? LocalStore.load(old.index),
                   saved.slice == nil, saved.valid(id:id), saved.negotiated == previous.profile.negotiated, known == nil,
                   saved.startMS >= (copy.segments.last?.startMS ?? 0) { known = saved }
                copy.activePart = target
                try copy.save(out)
                var ready: SegmentInfo?
                var issue: String?
                if let part = known, regular(old.master) {
                    do { ready = try copyClosed(part,from:old,to:out,as:target,tools:tools) }
                    catch {
                        issue = error.localizedDescription
                        try setAside(new,sourceID:id)
                    }
                }
                if ready == nil && regular(old.staging) && regular(old.journal) {
                    do {
                        var stage = try salvage(old,into:out,id:target,known:known,media:previous.media)
                        guard stage.startMS >= (copy.segments.last?.startMS ?? 0), stage.valid(id:target) else {
                            throw ArchiveError("Invalid timeline in the incoming part.")
                        }
                        if let issue {
                            stage.events.append(ArchiveEvent(atMS:stage.startMS,track:"Session",reason:"Used the incoming file. " + issue))
                        }
                        ready = try tools.finalize(stage,folder:out)
                    } catch {
                        issue = error.localizedDescription
                        try setAside(new,sourceID:id)
                    }
                }
                if let part = ready {
                    let marked = previous.moments.indices.filter { previous.moments[$0].part == id }
                    if !marked.isEmpty {
                        let rows = try PacketInfo.checkedRows(new.journal,part:part).filter(\.video)
                        for i in marked {
                            let mark = previous.moments[i]
                            if let frame = mark.frame, frame > 0, frame <= rows.count,
                               rows[frame-1].sessionMS == mark.atMS, rows[frame-1].host == mark.hostNS {
                                copy.moments[i] = mark
                                copy.moments[i].part = target
                            }
                        }
                    }
                    copy.segments.append(part)
                    copy.incomingMS = max(copy.incomingMS,part.endMS)
                    if id != target {
                        copy.events.append(ArchiveEvent(atMS:part.startMS,track:"Session",
                            reason:"Original part \(id) is part \(target) in this copy. Times kept."))
                    }
                } else {
                    let start = known?.startMS ?? copy.segments.last?.endMS ?? 0
                    let end = known?.endMS ?? (previous.incomingMS > start ? previous.incomingMS : nil)
                    let detail = issue ?? "Missing or unreadable files."
                    copy.events.append(ArchiveEvent(atMS:start,throughMS:end,track:"Both",
                        reason:"Original part \(id) not recovered. " + detail))
                    skipped += 1
                }
                copy.activePart = nil
                try copy.save(out)
                if ready != nil, regular(new.staging) { try? FileManager.default.removeItem(at:new.staging) }
            }
            guard !copy.segments.isEmpty else { throw ArchiveError("No complete media was recoverable. Keep the original folder.") }
            if skipped > 0 { copy.failure = "Recovered \(copy.segments.count) of \(count) parts. See the report for gaps." }
        } catch {
            copy.failure = error.localizedDescription
            copy.state = "Partial recovery"
            try? copy.save(out)
            try? copy.saveReport(out)
            if copy.segments.isEmpty { throw error }
        }
        copy.closed = Date()
        copy.state = copy.failure == nil ? "Recovered copy · check ending" : "Partial recovery"
        try copy.finishRecording(in:out)
        return out
    }

    private static func salvage(_ old: SegmentPaths, into root: URL, id: Int, known: SegmentInfo?,
                                media: RecordingFormat) throws -> SegmentInfo {
        let spool = try FileHandle(forReadingFrom:old.staging)
        defer { try? spool.close() }
        let size = try spool.seekToEnd()
        try spool.seek(toOffset:0)
        guard try spool.read(upToCount:media.header.count) == media.header else { throw ArchiveError("Unrecognised incoming file.") }
        let header = try PacketInfo.header(for:media)
        let lines = try LocalStore.readIndex(old.journal,limit:8*1024*1024)
        guard let end = lines.lastIndex(of:10),
              let index = String(data:lines[...end],encoding:.utf8), index.hasPrefix(header) else {
            throw ArchiveError("Missing or unreadable packet index.")
        }
        var writer: SegmentWriter?
        var next = UInt64(media.header.count)
        var times = PacketTimes()
        var gaps = SourceGaps()
        var lastMS = -1, lastVideo = -1, lastAudio = -1
        for line in index.dropFirst(header.count).split(separator:"\n") {
            guard let p = PacketInfo(line,media:media), times.accept(p), p.end <= size, p.sessionMS >= lastMS,
                  p.sessionMS > (p.video ? lastVideo : lastAudio) else { break }
            if p.video { lastVideo = p.sessionMS } else { lastAudio = p.sessionMS }
            let prefix = PALTransport.prefix(video:p.video,ms:p.pts,bytes:p.length)
            guard p.offset == next+UInt64(prefix.count),
                  try spool.read(upToCount:prefix.count) == prefix,
                  let data = try spool.read(upToCount:p.length), data.count == p.length else { break }
            if writer == nil { writer = try SegmentWriter(folder:root,id:id,start:p.sessionMS-p.pts,media:media) }
            guard writer?.part.startMS == p.sessionMS-p.pts else { break }
            let b = IncomingBlock(video:p.video,hostNS:p.host,payload:data,intact:p.complete,presentation:p.presentation)
            var block = TimestampedBlock(source:b,ms:p.sessionMS,sessionTicks:p.sessionTicks)
            if let start = p.sessionTicks, let timing = p.presentation {
                block.event = gaps.observe(video:p.video,start:start,end:start+timing.duration.ticks)
            }
            try writer?.write(block)
            next = p.end
            lastMS = p.sessionMS
        }
        guard let writer else { throw ArchiveError("No complete incoming packets could be read.") }
        var segment = try writer.finish()
        if let known {
            guard segment.startMS == known.startMS, segment.endMS <= known.endMS,
                  segment.videoFrames <= known.videoFrames, segment.soundFrames <= known.soundFrames else {
                throw ArchiveError("The recovered timeline differs from the original index.")
            }
            if known.videoFrames == segment.videoFrames && known.soundFrames == segment.soundFrames {
                guard known.pictureSHA256 == segment.pictureSHA256, known.soundSHA256 == segment.soundSHA256,
                      known.indexSHA256 == segment.indexSHA256 else { throw ArchiveError("Recovered samples differ from the closed part.") }
                segment.events = known.events
            } else {
                segment.events.append(ArchiveEvent(atMS:segment.endMS,throughMS:known.endMS,track:"Both",
                    reason:"Truncated input. Whole-file comparison to the original is unavailable."))
            }
        }
        segment.events.append(ArchiveEvent(atMS:segment.endMS,track:"Both",
            reason:"Recovered through the last readable packet. Remaining incoming bytes " + String(size-next) + ". Original spool retained."))
        try LocalStore.json(segment,at:SegmentPaths(root,segment).index)
        return segment
    }
}
