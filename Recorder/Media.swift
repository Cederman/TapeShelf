// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

// The media helper is launched directly with an argument vector. There is no
// shell, network access, user script or device access in the command line.
struct MediaTools: Sendable {
    let ffmpeg: URL
    let probe: URL
    var ffv1Coder = FFV1Coder.rice
    init(folder: URL) {
        ffmpeg = folder.appendingPathComponent("ffmpeg")
        probe = folder.appendingPathComponent("ffprobe")
    }
    static func locate() throws -> Self {
        #if PREVIEW_TEST || RECORDER_TEST || AIR_TEST
        if let path = ProcessInfo.processInfo.environment["TAPESHELF_TEST_HELPERS"] {
            return Self(folder: URL(fileURLWithPath: path, isDirectory: true))
        }
        #endif
        let local = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers"),
                     Bundle.main.resourceURL?.appendingPathComponent("MediaTools"),
                     URL(fileURLWithPath:"/Applications/Ether.app/Contents/Resources"),
                     URL(fileURLWithPath:"/opt/homebrew/bin"), URL(fileURLWithPath:"/usr/local/bin")]
        for dir in local.compactMap({$0}) {
            let tools = Self(folder:dir)
            if [tools.ffmpeg,tools.probe].allSatisfy({ FileManager.default.isExecutableFile(atPath:$0.path) }) { return tools }
        }
        throw ArchiveError("FFmpeg and FFprobe are missing. Live preview is available.")
    }
    static let base = ["-nostdin","-hide_banner","-loglevel","error","-xerror","-n"]

    // Commands returning text are bounded to short, self-generated segments.
    // Avoid a second pipe that can deadlock on a long diagnostic.
    func text(_ binary: URL, _ args: [String], timeout: Int = 150) throws -> String {
        let proc = Process(), pipe = Pipe()
        proc.executableURL = binary
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let err = try LocalStore.writer(log)
        defer { try? err.close(); try? FileManager.default.removeItem(at:log) }
        proc.standardError = err
        try proc.run()
        let deadline = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+Double(timeout),execute:deadline)
        defer { deadline.cancel() }
        let bytes = try pipe.fileHandleForReading.readToEnd() ?? Data()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            let reason = (try? String(contentsOf:log,encoding:.utf8)) ?? ""
            throw ArchiveError(binary.lastPathComponent + " could not complete its check. " + String(reason.prefix(260)))
        }
        return String(decoding:bytes,as:UTF8.self)
    }

    func ready() throws {
        let list = try text(ffmpeg,Self.base+["-encoders"],timeout:10)
        guard list.contains(" ffv1 "), list.contains(" pcm_s16le ") else {
            throw ArchiveError("The installed encoder is missing FFV1 or PCM.")
        }
        if ffv1Coder == .range {
            let options = try text(ffmpeg,Self.base+["-h","encoder=ffv1"],timeout:10)
            guard options.contains(ffv1Coder.rawValue) else {
                throw ArchiveError("This FFmpeg build doesn’t support extra lossless compression.")
            }
        }
        _ = try text(probe,["-v","error","-version"],timeout:10)
    }

    private func commands(_ part: SegmentInfo, _ paths: SegmentPaths) -> ([String],[String]) {
        let media = part.media
        var encode = Self.base+["-copyts","-protocol_whitelist","file","-f","matroska","-i",paths.staging.path]
        if part.videoFrames > 0 {
            var filter = "setfield=\(media.parity),setsar=\(media.aspectX)/\(media.aspectY),format=yuv422p"
            if let primaries = media.primaries, let transfer = media.transfer {
                // FFV1 needs these properties on the frames. Encoder options
                // alone can leave both Matroska tags unknown.
                filter += ",setparams=color_primaries=\(primaries):color_trc=\(transfer):colorspace=\(media.matrix)"
            }
            encode += ["-map","0:v:0","-vf",filter,
                       "-fps_mode:v","passthrough","-enc_time_base:v","1/1000",
                       "-c:v","ffv1","-level","3","-slices","8","-slicecrc","1",
                       "-threads:v","4","-color_range",media.range,"-colorspace",media.matrix]
            if ffv1Coder == .range { encode += ["-coder",ffv1Coder.rawValue] }
        }
        if part.soundFrames > 0 { encode += ["-map","0:a:0","-c:a","copy"] }
        encode += ["-avoid_negative_ts","disabled","-f","matroska","pipe:1"]
        // A copy-only second mux keeps the container's display-order tag in
        // agreement with FFV1 frames, including on FFmpeg 8.1.3.
        var remux = Self.base+["-copyts","-f","matroska","-i","pipe:0","-map","0","-c","copy"]
        if part.videoFrames > 0 { remux += ["-field_order:v",media.order] }
        // Keep the seekable file we opened exclusively, including its MKV cues.
        remux += ["-avoid_negative_ts","disabled","-f","matroska","fd:"]
        return (encode,remux)
    }

    @discardableResult
    func encode(_ part: SegmentInfo, paths: SegmentPaths, temp: URL, keepingFree: Int64? = nil) throws -> MediaStamp {
        let (encArgs,outputArgs) = commands(part,paths)
        var muxArgs = outputArgs
        if let floor = keepingFree {
            // Recheck on the encoder lane, including when a queue of parts
            // finishes after Stop. Only the checked spool can be retired.
            let room = try LocalStore.free(paths.folder) - floor
            guard room > Int64(clamping:part.bytes) && room > 32_000_000 else {
                throw ArchiveError("Too little space to finish this part. Its original spool is available for recovery.")
            }
            // Also bound the mux in case of extraordinary expansion. A
            // short output cannot pass packet counts and read-back hashes.
            muxArgs.insert(contentsOf:["-fs",String(room-16_000_000)],at:muxArgs.count-1)
        }
        let handle = try LocalStore.writer(temp)
        defer { try? handle.close() }
        let enc = Process(), mux = Process(), bridge = Pipe()
        let log = paths.folder.appendingPathComponent("." + UUID().uuidString + ".log")
        let err = try LocalStore.writer(log)
        defer { try? err.close() }
        for process in [enc,mux] {
            process.executableURL = ffmpeg
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
        }
        enc.arguments = encArgs; mux.arguments = muxArgs
        enc.standardOutput = bridge
        mux.standardInput = bridge
        mux.standardOutput = handle
        try mux.run()
        do { try enc.run() } catch {
            try? bridge.fileHandleForWriting.close()
            if mux.isRunning { mux.terminate() }
            mux.waitUntilExit()
            throw error
        }
        let deadline = DispatchWorkItem {
            for proc in [enc,mux] where proc.isRunning { proc.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline:.now()+180,execute:deadline)
        defer { deadline.cancel() }
        enc.waitUntilExit()
        mux.waitUntilExit()
        guard enc.terminationStatus == 0 && mux.terminationStatus == 0 else {
            let reason = (try? String(contentsOf:log,encoding:.utf8)) ?? ""
            throw ArchiveError("Encoding stopped. Incoming data was kept. " + String(reason.prefix(260)))
        }
        try? FileManager.default.removeItem(at:log)
        try handle.synchronize()
        let stamp = try MediaStamp(temp,handle:handle)
        try handle.close()
        return stamp
    }

    func verify(_ part: SegmentInfo, movie: URL, journal: URL) throws {
        let media = part.media
        let originals = try PacketInfo.checkedRows(journal,part:part)
        var expectedVideo = originals.filter(\.video).makeIterator()
        var expectedAudio = originals.filter { !$0.video }.makeIterator()
        let query = "stream=codec_type,codec_name,pix_fmt,field_order,sample_aspect_ratio,width,height,time_base,avg_frame_rate,sample_rate,channels,color_space,color_range,color_primaries,color_transfer:packet=codec_type,pts,size"
        let index = try text(probe,["-v","error","-protocol_whitelist","file","-f","matroska","-show_entries",query,
                                   "-of","compact=p=0:nk=0",movie.path])
        var video = 0, audio = 0, vMetadata = false, aMetadata = false
        for line in index.split(separator:"\n") {
            if line.hasPrefix("codec_name=") {
                let fields = Set(line.split(separator:"|").map(String.init))
                guard fields.contains("time_base=1/1000") else { throw ArchiveError("Unexpected archive clock.") }
                if fields.contains("codec_type=video") {
                    let keys = ["codec_name=ffv1","field_order=\(media.order)","sample_aspect_ratio=\(media.aspect)",
                                "width=\(media.width)","height=\(media.height)","pix_fmt=yuv422p",
                                "color_range=\(media.range)","color_space=\(media.matrix)"]
                    guard !vMetadata else { throw ArchiveError("Unexpected duplicate video track.") }
                    vMetadata = keys.allSatisfy { fields.contains($0) } &&
                        (media.clock != .sessionPTS || fields.contains("avg_frame_rate=\(media.fps)")) &&
                        (media.primaries.map { fields.contains("color_primaries=\($0)") } ?? true) &&
                        (media.transfer.map { fields.contains("color_transfer=\($0)") } ?? true)
                } else {
                    guard !aMetadata, fields.contains("codec_type=audio") else { throw ArchiveError("Unexpected track.") }
                    aMetadata = fields.contains("codec_name=\(media.audio)") && fields.contains("channels=\(media.channels.count)") &&
                        fields.contains("sample_rate=\(media.sampleRate)")
                }
                continue
            }
            let fields = line.split(separator:"|")
            guard let first = fields.first, first == "codec_type=video" || first == "codec_type=audio" else { continue }
            let isVideo = first == "codec_type=video"
            let expected = isVideo ? expectedVideo.next() : expectedAudio.next()
            guard let expected, fields.contains(Substring("pts=" + String(expected.pts))) else {
                throw ArchiveError("A packet timestamp differs from the capture index.")
            }
            if isVideo { video += 1 }
            else {
                guard fields.contains(Substring("size=" + String(expected.length))) else {
                    throw ArchiveError("PCM packet length changed.")
                }
                audio += expected.length / media.audioStride
            }
        }
        guard video == part.videoFrames, audio == part.soundFrames, vMetadata == (video>0), aMetadata == (audio>0),
              expectedAudio.next() == nil, expectedVideo.next() == nil else {
            throw ArchiveError("Media format or packet count differs from the capture index.")
        }
        var args = Self.base+["-protocol_whitelist","file","-f","matroska","-i",movie.path]
        if video > 0 { args += ["-map","0:v:0","-fps_mode:v","passthrough","-pix_fmt","uyvy422","-c:v","rawvideo"] }
        if audio > 0 { args += ["-map","0:a:0","-c:a","pcm_s16le"] }
        let hashes = try text(ffmpeg,args+["-f","streamhash","-hash","sha256","pipe:1"])
        guard (video == 0 || hashes.contains(",v,SHA256=" + part.pictureSHA256)),
              (audio == 0 || hashes.contains(",a,SHA256=" + part.soundSHA256)) else {
            throw ArchiveError("Decoded samples differ from the incoming video or PCM.")
        }
    }

    func finalize(_ part: SegmentInfo, folder: URL, keepingFree: Int64? = nil) throws -> SegmentInfo {
        let paths = SegmentPaths(folder,part)
        // On volumes without exclusive rename, the part index commits the
        // file. Replay and recovery can still use the spool until then.
        let staged = LocalStore.supportsExclusiveRename(in:folder)
        let output = staged ? folder.appendingPathComponent("." + part.stem + "-" + UUID().uuidString + ".pending.mkv")
                            : paths.master
        var result = part
        let stamp = try encode(part,paths:paths,temp:output,keepingFree:keepingFree)
        try verify(part,movie:output,journal:paths.journal)
        result.masterSHA256 = try LocalStore.hash(output)
        guard try MediaStamp(output) == stamp else { throw ArchiveError("The part changed during verification.") }
        result.verified = true
        result.error = nil
        guard chmod(output.path,0o400) == 0 else { throw ArchiveError("Could not protect the checked master.") }
        if staged { try LocalStore.publish(output,to:paths.master) }
        else { try LocalStore.syncFolder(folder) }
        try LocalStore.json(result,at:paths.index)
        return result
    }
}
