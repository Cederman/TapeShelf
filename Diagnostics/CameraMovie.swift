// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation

// Unqualified inputs can save a local QuickTime movie. Keep this out of
// the archival catalog and never feed a preview conversion to the writer.
struct CameraMovieStatus: Equatable, Sendable {
    enum Phase { case preparing, recording, finishing, saved, interrupted, failed }
    enum Issue: String, Sendable {
        case noSpace = "Recording stopped to keep space free on the disk."
        case volume = "Choose a writable folder on a local disk."
        case changed = "The input format changed."
        case timestamp = "The input clock stopped or jumped."
        case slow = "The Mac couldn’t save samples fast enough."
        case unsupported = "QuickTime couldn’t write this format. Copy the input report from Details."
        case incomplete = "Waiting for picture or sound. Check both inputs and try again."
        case disconnected = "The input disconnected."
        case interrupted = "The capture session was interrupted."
        case stopped = "The selected input stopped sending samples."
        case check = "The file check failed. Keep the movie and check it before recording again."
    }
    var phase = Phase.preparing
    var issue: Issue?
    var frames = 0
    var audioSamples = 0
    var seconds = 0.0
    var audioOffsetMS: Double?
    var file: URL?
    var busy: Bool { phase == .preparing || phase == .recording || phase == .finishing }
}

// Only the gate and the bounded handoff run on the sample callback.
// The queue owns AVAssetWriter, file operations and progress updates.
final class CameraMovie: @unchecked Sendable {
    typealias Issue = CameraMovieStatus.Issue
    struct Format: Equatable {
        var video, audio: CMFormatDescription?
    }
    private struct Packet: @unchecked Sendable {
        let sample: CMSampleBuffer
        let video: Bool
        let bytes: Int
    }
    private let queue = DispatchQueue(label:"capture.movie",qos:.userInitiated)
    private let gate = NSLock()
    private var ready = false
    private var stopped = false
    private var count = 0
    private var bytes = 0
    private let format: Format
    private let file: URL
    private let reserve: Int64
    private let update: @Sendable (CameraMovieStatus) -> Void
    private var status = CameraMovieStatus()
    private var writer: AVAssetWriter?
    private var video, audio: AVAssetWriterInput?
    private var start: CMTime?
    private var lastPicture, lastSound: CMTime?
    private var initial = [Packet]()
    private var lastUpdate = 0.0
    private var nextCheck = 0.0
    private var bytesSinceCheck = 0

    init(format: Format, file: URL, reserve: Int64, update: @escaping @Sendable (CameraMovieStatus) -> Void) {
        self.format = format
        self.file = file
        self.reserve = reserve
        self.update = update
    }

    private func checkSpace() -> Issue? {
        guard let free = try? LocalStore.free(file.deletingLastPathComponent()) else { return .volume }
        return free - 128_000_000 < reserve ? .noSpace : nil
    }

    // A native PCM buffer can carry separate planes or omit sample sizes.
    // Write explicit interleaved PCM at the same rate and precision.
    private func soundSettings(_ description: CMFormatDescription) -> [String:Any]? {
        guard let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              stream.mFormatID == kAudioFormatLinearPCM, stream.mSampleRate.isFinite, stream.mSampleRate > 0,
              (1...32).contains(stream.mChannelsPerFrame), [16,24,32].contains(stream.mBitsPerChannel) else { return nil }
        var settings: [String:Any] = [AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:stream.mSampleRate,
                AVNumberOfChannelsKey:Int(stream.mChannelsPerFrame),AVLinearPCMIsNonInterleaved:false,
                AVLinearPCMBitDepthKey:Int(stream.mBitsPerChannel),AVLinearPCMIsBigEndianKey:false,
                AVLinearPCMIsFloatKey:stream.mFormatFlags & kAudioFormatFlagIsFloat != 0]
        var size = 0
        if let layout = CMAudioFormatDescriptionGetChannelLayout(description,sizeOut:&size), size > 0 {
            settings[AVChannelLayoutKey] = Data(bytes:layout,count:size)
        } else if stream.mChannelsPerFrame > 2 { return nil }
        return settings
    }

    func begin() {
        queue.async { [self] in
            if let issue = checkSpace() { fail(issue); return }
            guard let picture = format.video, CMFormatDescriptionGetMediaType(picture) == kCMMediaType_Video
            else { fail(.unsupported); return }
            guard FileManager.default.isWritableFile(atPath:file.deletingLastPathComponent().path),
                  !FileManager.default.fileExists(atPath:file.path),
                  let writer = try? AVAssetWriter(outputURL:file,fileType:.mov) else { fail(.volume); return }
            writer.movieTimeScale = 60_000
            writer.movieFragmentInterval = CMTime(value:2,timescale:1)
            let v = AVAssetWriterInput(mediaType:.video,outputSettings:nil,sourceFormatHint:picture)
            v.expectsMediaDataInRealTime = true
            v.mediaTimeScale = 3_000_000
            guard writer.canAdd(v) else { fail(.unsupported); return }
            writer.add(v)
            video = v
            if let sound = format.audio {
                guard CMFormatDescriptionGetMediaType(sound) == kCMMediaType_Audio else { fail(.unsupported); return }
                guard let settings = soundSettings(sound),
                      writer.canApply(outputSettings:settings,forMediaType:.audio) else { fail(.unsupported); return }
                let a = AVAssetWriterInput(mediaType:.audio,outputSettings:settings,sourceFormatHint:sound)
                a.expectsMediaDataInRealTime = true
                guard writer.canAdd(a) else { fail(.unsupported); return }
                writer.add(a)
                audio = a
            }
            guard writer.startWriting() else { fail(.unsupported); return }
            self.writer = writer
            guard gate.withLock({ ready = !stopped; return ready }) else { return }
            status.phase = .recording
            update(status)
        }
    }

    // Each copy owns a reference to the immutable media until append
    // returns. Count held buffers at startup against the same hard limit.
    func admit(_ sample: CMSampleBuffer, video: Bool) {
        gate.withLock {
            guard ready, !stopped, video || format.audio != nil else { return }
            let size = sample.imageBuffer.map(CVPixelBufferGetDataSize) ?? sample.dataBuffer?.dataLength ?? sample.totalSampleSize
            guard size > 0 else { close(.unsupported); return }
            guard count < 48, size <= 96_000_000-bytes else { close(.slow); return }
            var copy: CMSampleBuffer?
            guard CMSampleBufferCreateCopy(allocator:nil,sampleBuffer:sample,sampleBufferOut:&copy) == noErr,
                  let copy else { close(.unsupported); return }
            let packet = Packet(sample:copy,video:video,bytes:size)
            count += 1
            bytes += size
            queue.async { [self] in receive(packet) }
        }
    }

    func stop(_ issue: Issue? = nil) {
        gate.withLock { close(issue) }
    }

    private func close(_ issue: Issue?) {
        guard !stopped else { return }
        stopped = true
        queue.async { [self] in finish(issue) }
    }

    private func fail(_ issue: Issue) {
        if status.issue == nil { status.issue = issue }
        stop(issue)
    }

    private func receive(_ packet: Packet) {
        guard status.issue == nil, let writer else { return }
        let sample = packet.sample
        guard let expected = packet.video ? format.video : format.audio,
              let actual = sample.formatDescription, CMFormatDescriptionEqual(expected,otherFormatDescription:actual)
        else { fail(.changed); return }
        let pts = sample.presentationTimeStamp
        let previous = packet.video ? lastPicture : lastSound
        guard pts.isNumeric, pts.seconds.isFinite, pts.epoch == 0,
              previous.map({ $0 < pts && (pts-$0).seconds <= 30 }) ?? true,
              !sample.duration.isNumeric || (0...30).contains(sample.duration.seconds) else { fail(.timestamp); return }
        if packet.video { lastPicture = pts } else { lastSound = pts }
        if start == nil {
            initial.append(packet)
            guard let picture = lastPicture, audio == nil || lastSound != nil else {
                if initial.count >= 32 { fail(.incomplete) }
                return
            }
            // Audio can be delivered before the picture it belongs to,
            // or vice versa. Preserve that offset on the shared clock.
            let origin = initial.map { $0.sample.presentationTimeStamp }.min() ?? picture
            guard initial.allSatisfy({ (0...2).contains(($0.sample.presentationTimeStamp-origin).seconds) })
            else { fail(.timestamp); return }
            if let sound = initial.first(where:{ !$0.video }), let video = initial.first(where:{ $0.video }) {
                status.audioOffsetMS = (sound.sample.presentationTimeStamp-video.sample.presentationTimeStamp).seconds*1000
            }
            writer.startSession(atSourceTime:origin)
            start = origin
            for first in initial where status.issue == nil { append(first) }
            initial.removeAll()
        } else { append(packet) }
    }

    private func append(_ packet: Packet) {
        defer { gate.withLock { count -= 1; bytes -= packet.bytes } }
        guard let input = packet.video ? video : audio, let start else { fail(.unsupported); return }
        let now = ProcessInfo.processInfo.systemUptime
        if now >= nextCheck || bytesSinceCheck >= 64_000_000 {
            if let issue = checkSpace() { fail(issue); return }
            nextCheck = now+0.5
            bytesSinceCheck = 0
        }
        let sample = packet.sample
        guard input.isReadyForMoreMediaData else { fail(.slow); return }
        guard input.append(sample) else { fail(.unsupported); return }
        bytesSinceCheck += packet.bytes
        if packet.video { status.frames += sample.numSamples } else { status.audioSamples += sample.numSamples }
        let span = sample.duration.isNumeric ? max(0,sample.duration.seconds) : 0
        status.seconds = max(status.seconds,(sample.presentationTimeStamp-start).seconds+span)
        if now-lastUpdate >= 0.25 { lastUpdate = now; update(status) }
    }

    private func finish(_ issue: Issue?) {
        initial.removeAll()
        status.issue = status.issue ?? issue
        status.phase = .finishing
        update(status)
        guard let writer, writer.status == .writing, status.frames > 0 else {
            if writer?.status == .writing { writer?.cancelWriting() }
            if writer != nil, FileManager.default.fileExists(atPath:file.path) { status.file = file }
            status.issue = status.issue ?? .incomplete
            status.phase = .failed
            update(status)
            return
        }
        video?.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { [self] in
            let snapshot = status
            Task {
                var final = snapshot
                if FileManager.default.fileExists(atPath:file.path) { final.file = file }
                if writer.status == .completed, await validTracks(snapshot) {
                    final.phase = final.issue == nil ? .saved : .interrupted
                } else {
                    final.phase = .failed
                    final.issue = .check
                }
                update(final)
            }
        }
    }

    // Check the duration and read a sample from every requested track.
    // This is a quick file check. Only the archival path verifies every packet.
    private func validTracks(_ result: CameraMovieStatus) async -> Bool {
        let asset = AVURLAsset(url:file)
        do {
            let video = try await asset.loadTracks(withMediaType:.video)
            let audio = try await asset.loadTracks(withMediaType:.audio)
            let duration = try await asset.load(.duration)
            guard video.count == 1, audio.count == (format.audio == nil ? 0 : 1), try await asset.load(.isPlayable),
                  format.audio == nil || result.audioSamples > 0, duration.isNumeric, duration > .zero,
                  duration.seconds + 0.001 >= result.seconds else { return false }
            let reader = try AVAssetReader(asset:asset)
            let picture = AVAssetReaderTrackOutput(track:video[0],outputSettings:[
                kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
            let outputs = [picture]+audio.map { AVAssetReaderTrackOutput(track:$0,outputSettings:nil) }
            for output in outputs {
                guard reader.canAdd(output) else { return false }
                reader.add(output)
            }
            guard reader.startReading() else { return false }
            defer { reader.cancelReading() }
            // Timing edits can precede the first sample on either track.
            return outputs.allSatisfy { output in
                while let sample = output.copyNextSampleBuffer() {
                    if sample.numSamples > 0 {
                        return output === picture ? sample.imageBuffer != nil : sample.dataBuffer != nil
                    }
                }
                return false
            }
        } catch { return false }
    }
}
