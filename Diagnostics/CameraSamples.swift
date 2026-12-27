// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import CoreImage
import ImageIO

private func fourCC(_ type: FourCharCode) -> String {
    let bytes = withUnsafeBytes(of:type.bigEndian) { Array($0) }
    guard bytes.allSatisfy({ (32...126).contains($0) }) else { return String(format:"0x%08X",type) }
    return String(decoding:bytes,as:UTF8.self)
}

extension DeliveredFormat.Ratio {
    static func rate(_ duration: CMTime) -> Self? {
        guard duration.isNumeric, duration.value > 0, duration.timescale > 0 else { return nil }
        let scale = Int(duration.timescale), ticks = Int(duration.value)
        var a = scale, b = ticks
        while b != 0 { (a,b) = (b,a%b) }
        return Self(scale/a,ticks/a)
    }
}

struct CameraConfiguration: Sendable {
    let requested: DeliveredFormat.Ratio?
    let video: String
    let minimum, maximum: CMTime
    let audio: DeliveredFormat.Audio?
    let audioUnavailable: Bool
    let hasClock: Bool

    init(request: CaptureRequest, video: AVCaptureDevice, audio: AVCaptureDevice?, clock: CMClock?) {
        let format = video.activeFormat.formatDescription
        let size = CMVideoFormatDescriptionGetDimensions(format)
        self.init(requested:request.frameDuration,
                  video:"\(size.width) × \(size.height) · \(fourCC(CMFormatDescriptionGetMediaSubType(format)))",
                  minimum:video.activeVideoMinFrameDuration,maximum:video.activeVideoMaxFrameDuration,
                  audio:audio.flatMap { CameraAudio.format($0.activeFormat.formatDescription) },
                  audioUnavailable:request.audio != .none && audio == nil,hasClock:clock != nil)
    }

    init(requested: DeliveredFormat.Ratio? = nil, video: String, minimum: CMTime, maximum: CMTime,
         audio: DeliveredFormat.Audio? = nil, audioUnavailable: Bool = false, hasClock: Bool) {
        self.requested = requested
        self.video = video
        self.minimum = minimum
        self.maximum = maximum
        self.audio = audio
        self.audioUnavailable = audioUnavailable
        self.hasClock = hasClock
    }

    static func validate(_ duration: DeliveredFormat.Ratio, ranges: [(CMTime,CMTime)]) -> CMTime? {
        guard duration.numerator > 0, duration.denominator > 0,
              let scale = Int32(exactly:duration.denominator) else { return nil }
        let interval = CMTime(value:Int64(duration.numerator),timescale:scale)
        return ranges.contains { low, high in
            low.isNumeric && high.isNumeric && low <= interval && interval <= high
        } ? interval : nil
    }
}

struct CameraTiming: Sendable {
    private(set) var pts = CMTime.invalid
    private(set) var duration = CMTime.invalid
    private(set) var delta = CMTime.invalid
    private(set) var gaps = 0
    private(set) var samples = 0

    mutating func record(_ time: CMTime, duration next: CMTime, fallback: CMTime = .invalid) {
        samples += 1
        delta = .invalid
        if time.isNumeric && pts.isNumeric {
            let expected = duration.isNumeric && duration > .zero ? duration : fallback
            if time.epoch != pts.epoch || time <= pts { gaps += 1 }
            else {
                delta = time-pts
                if expected.isNumeric, expected > .zero, delta.seconds > expected.seconds*1.5 { gaps += 1 }
            }
        }
        pts = time
        duration = next
    }
}

struct CameraReading: Sendable {
    var format = DeliveredFormat(clock:.sessionPresentation)
    var video = CameraTiming()
    var audio = CameraTiming()
    var videoArrival: Double?
    var audioArrival: Double?
    var layout = ""
    var conversion = ""
    var levels: [Double]?
    var lateDrops = 0
    var otherDrops = 0
    var queueDrops = 0
}

struct CameraDelivery: Sendable {
    var reading: CameraReading
    var video = false
    var image: CGImage?
    var audio = false
}

enum CameraAudio {
    static func format(_ description: CMFormatDescription) -> DeliveredFormat.Audio? {
        guard CMFormatDescriptionGetMediaType(description) == kCMMediaType_Audio,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { return nil }
        let flags = stream.mFormatFlags
        let layout: String?
        switch CMAudioFormatDescriptionGetChannelLayout(description,sizeOut:nil)?.pointee.mChannelLayoutTag {
        case kAudioChannelLayoutTag_Mono: layout = "Mono"
        case kAudioChannelLayoutTag_Stereo: layout = "Left, right"
        case let tag?: layout = String(format:"Layout 0x%08X",tag)
        case nil: layout = nil
        }
        var encoding = fourCC(stream.mFormatID)
        if stream.mFormatID == kAudioFormatLinearPCM {
            let kind = flags & kAudioFormatFlagIsFloat != 0 ? "float" : flags & kAudioFormatFlagIsSignedInteger != 0 ? "signed" : "unsigned"
            let order = flags & kAudioFormatFlagIsBigEndian == 0 ? "LE" : "BE"
            let packing = flags & kAudioFormatFlagIsNonInterleaved == 0 ? "interleaved" : "planar"
            encoding = "\(kind) \(stream.mBitsPerChannel)-bit \(order) PCM · \(packing)"
        }
        return .init(rate:stream.mSampleRate,channels:Int(stream.mChannelsPerFrame),layout:layout,encoding:encoding)
    }

    // Only borrow the AudioBufferList during this callback. The UI receives
    // RMS dBFS for at most two channels. Meter readings stay out of movies.
    static func levels(_ sample: CMSampleBuffer) -> [Double]? {
        guard let description = sample.formatDescription,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              stream.mFormatID == kAudioFormatLinearPCM, stream.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              (1...32).contains(stream.mChannelsPerFrame), (1...65_536).contains(sample.numSamples) else { return nil }
        let channels = Int(stream.mChannelsPerFrame), frames = sample.numSamples
        let planar = stream.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let floating = stream.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let stride = Int(stream.mBytesPerFrame)
        let bytes = Int(stream.mBitsPerChannel)/8
        guard floating ? stream.mBitsPerChannel == 32 :
                stream.mFormatFlags & kAudioFormatFlagIsSignedInteger != 0 && [16,24,32].contains(stream.mBitsPerChannel),
              stride == bytes*(planar ? 1 : channels) else { return nil }
        return try? sample.withAudioBufferList { buffers, _ -> [Double]? in
            guard buffers.count == (planar ? channels : 1) else { return nil }
            var levels = [Double]()
            for channel in 0..<min(2,channels) {
                let buffer = buffers[planar ? channel : 0]
                guard let data = buffer.mData, buffer.mNumberChannels == (planar ? 1 : channels),
                      Int(buffer.mDataByteSize) >= frames*stride else { return nil }
                let base = UnsafeRawPointer(data).advanced(by:planar ? 0 : channel*bytes)
                var power = 0.0
                for frame in 0..<frames {
                    let p = base.advanced(by:frame*stride)
                    let v: Double
                    if floating { v = Double(p.loadUnaligned(as:Float.self)) }
                    else if bytes == 2 { v = Double(p.loadUnaligned(as:Int16.self))/32768 }
                    else if bytes == 3 {
                        let top = Int32(p.load(fromByteOffset:2,as:Int8.self)) << 16
                        v = Double(top | Int32(p.loadUnaligned(as:UInt16.self)))/8388608
                    } else { v = Double(p.loadUnaligned(as:Int32.self))/2147483648 }
                    guard v.isFinite else { return nil }
                    power += v*v
                }
                levels.append(10*log10(power/Double(frames)))
            }
            return levels
        }
    }
}

private final class CameraRenderer {
    private lazy var context = CIContext(options:[.cacheIntermediates:false])

    func inspect(_ sample: CMSampleBuffer, reading: inout CameraReading) -> CGImage? {
        guard let description = sample.formatDescription else { return nil }
        let buffer = sample.imageBuffer
        let dimensions = CMVideoFormatDescriptionGetDimensions(description)
        let width = buffer.map(CVPixelBufferGetWidth) ?? Int(dimensions.width)
        let height = buffer.map(CVPixelBufferGetHeight) ?? Int(dimensions.height)
        let type = buffer.map(CVPixelBufferGetPixelFormatType) ?? CMFormatDescriptionGetMediaSubType(description)
        func attribute(_ key: CFString) -> Any? {
            if let buffer, let value = CVBufferCopyAttachment(buffer,key,nil) { return value }
            return CMFormatDescriptionGetExtension(description,extensionKey:key)
        }
        let detail = attribute(kCVImageBufferFieldDetailKey) as? String
        let count = (attribute(kCVImageBufferFieldCountKey) as? NSNumber)?.intValue
        let fields: DeliveredFormat.Video.Fields
        if detail == kCVImageBufferFieldDetailTemporalTopFirst as String { fields = .topFirst }
        else if detail == kCVImageBufferFieldDetailTemporalBottomFirst as String { fields = .bottomFirst }
        else if count == 1 { fields = .progressive }
        else if count == 2 { fields = .interlaced }
        else { fields = .unknown }
        var aspect: DeliveredFormat.Ratio?
        if let spacing = attribute(kCVImageBufferPixelAspectRatioKey) as? [String:NSNumber],
           let x = spacing[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String]?.intValue,
           let y = spacing[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String]?.intValue, x > 0, y > 0 {
            aspect = .init(x,y)
        }
        let colour = [("Matrix",kCVImageBufferYCbCrMatrixKey),("Primaries",kCVImageBufferColorPrimariesKey),
                      ("Transfer",kCVImageBufferTransferFunctionKey)].compactMap { name,key in
            (attribute(key) as? String).map { name+" "+$0 }
        }
        reading.format.video = .init(width:width,height:height,pixelFormat:fourCC(type),cadence:.rate(sample.duration),
                                      fields:fields,sampleAspect:aspect,colour:colour.isEmpty ? nil : colour.joined(separator:" · "))
        reading.conversion = "Unavailable"
        reading.layout = "No image buffer"
        guard width > 0, height > 0, width <= 8192, height <= 8192, width*height <= 35_389_440 else { return nil }
        if let buffer {
            let planes = CVPixelBufferGetPlaneCount(buffer)
            reading.layout = planes == 0 ? "Packed · \(CVPixelBufferGetBytesPerRow(buffer)) bytes/row" :
                "\(planes) planes · " + (0..<planes).map { String(CVPixelBufferGetBytesPerRowOfPlane(buffer,$0)) }
                    .joined(separator:" / ") + " bytes/row"
            switch type {
            case kCVPixelFormatType_32BGRA, kCVPixelFormatType_32ARGB, kCVPixelFormatType_422YpCbCr8,
                 kCVPixelFormatType_422YpCbCr8_yuvs, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                 kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
                let frame = CIImage(cvPixelBuffer:buffer)
                guard let image = context.createCGImage(frame,from:frame.extent) else { return nil }
                reading.conversion = "Core Image to RGB"
                return image
            default: return nil
            }
        }
        // Native MJPEG can arrive as compressed bytes with no CVPixelBuffer.
        // Bound both the compressed copy and the decoded preview dimensions.
        guard type == kCMVideoCodecType_JPEG || type == kCMVideoCodecType_JPEG_OpenDML || fourCC(type).lowercased() == "mjpg",
              let block = sample.dataBuffer, (1...16_777_216).contains(block.dataLength) else { return nil }
        var data = Data(count:block.dataLength)
        let status = data.withUnsafeMutableBytes {
            CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:$0.count,destination:$0.baseAddress!)
        }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceThumbnailMaxPixelSize:min(4096,max(width,height)),kCGImageSourceShouldCacheImmediately:true]
        guard status == noErr, let source = CGImageSourceCreateWithData(data as CFData,nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary) else { return nil }
        reading.conversion = "JPEG to RGB · \(image.width) × \(image.height)"
        return image
    }
}

// One outstanding delivery, independent of lifecycle notifications. Merge
// meter readings into the pending picture instead of queueing audio blocks.
// AVFoundation may discard a late video frame before the delegate sees it.
final class CameraSamples: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate,
                           AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label:"capture.samples",qos:.userInitiated)
    private let output: CaptureOutput
    private let renderer = CameraRenderer()
    private var reading = CameraReading()
    private var reported: DeliveredFormat?
    private var slowest = CMTime.invalid
    private var paused = false
    private let lock = NSLock()
    private var pending: CameraDelivery?
    private var generation = 0

    init(_ output: CaptureOutput) { self.output = output }

    func configure(_ info: CameraConfiguration) { slowest = info.maximum }

    func interrupt(_ value: Bool) {
        paused = value
        if value { output.stopMovie(.interrupted) }
        lock.withLock { generation += 1; pending = nil }
        DispatchQueue.main.async { [output] in output.withCamera { $0.interrupted(value) } }
    }

    func finish() {
        paused = true
        lock.withLock { generation += 1; pending = nil }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        consume(sampleBuffer)
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let reason = CMGetAttachment(sampleBuffer,key:kCMSampleBufferAttachmentKey_DroppedFrameReason,attachmentModeOut:nil)
        dropped(reason as? String)
    }

    func dropped(_ reason: String?) {
        guard !paused else { return }
        if reason == kCMSampleBufferDroppedFrameReason_FrameWasLate as String { reading.lateDrops += 1 }
        else { reading.otherDrops += 1 }
        enqueue()
    }

    func consume(_ sample: CMSampleBuffer) {
        guard !paused, sample.dataReadiness == .ready, let format = sample.formatDescription else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let time = sample.presentationTimeStamp
        switch CMFormatDescriptionGetMediaType(format) {
        case kCMMediaType_Video:
            output.delivered(sample,video:true,format:format)
            reading.video.record(time,duration:sample.duration,fallback:slowest)
            reading.videoArrival = now
            let image = renderer.inspect(sample,reading:&reading)
            enqueue(video:true,image:image)
        case kCMMediaType_Audio:
            guard case .endpoint = output.request.audio, let audio = CameraAudio.format(format) else { return }
            output.delivered(sample,video:false,format:format)
            reading.format.audio = audio
            reading.audio.record(time,duration:sample.duration)
            reading.audioArrival = now
            reading.levels = CameraAudio.levels(sample)
            enqueue(audio:true)
        default: break
        }
    }

    private func enqueue(video: Bool = false, image: CGImage? = nil, audio: Bool = false) {
        if reported != reading.format {
            output.report(reading.format)
            reported = reading.format
        }
        let ticket = lock.withLock {
            let first = pending == nil
            if video && pending?.video == true { reading.queueDrops += 1 }
            var update = pending ?? CameraDelivery(reading:reading)
            update.reading = reading
            if video { update.video = true; update.image = image }
            if audio { update.audio = true }
            pending = update
            return first ? generation : nil
        }
        if let ticket {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let delivery = self.lock.withLock { () -> CameraDelivery? in
                    guard self.generation == ticket else { return nil }
                    defer { self.pending = nil }
                    return self.pending
                }
                if let delivery { self.output.withCamera { $0.receive(delivery) } }
            }
        }
    }
}
