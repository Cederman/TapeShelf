// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import CoreImage

// Each progressive field has its own presentation time. A seek or a cut
// can shorten the first and last fields.
struct MasterSample: @unchecked Sendable {
    let timeMS: Int
    let endMS: Int
    let sourceMS: Int
    let location: FrameLocation?
    let picture: CMSampleBuffer
    let sound: CMSampleBuffer?

    let media: RecordingFormat
    var stamp: Int { media.clock == .sessionPTS ? sourceMS : sourceMS/20*20 }

    func image(wide: Bool = false) throws -> CGImage {
        guard let buffer = picture.imageBuffer else { throw ArchiveError("Wait for a picture.") }
        let source = CIImage(cvPixelBuffer:buffer)
        let width = CGFloat(wide ? (media.height*16+4)/9 : media.width*media.aspectX/media.aspectY)
        let sized = source.transformed(by:CGAffineTransform(scaleX:width/CGFloat(media.width),y:1))
        guard let image = CIContext().createCGImage(sized,from:CGRect(x:0,y:0,width:width,height:CGFloat(media.height))) else {
            throw ArchiveError("Couldn’t read this picture.")
        }
        return image
    }
}

// Create renderer-ready buffers on the decode queue. Keep 4:2:2 chroma and
// let the display layer handle scaling and conversion to the screen profile.
final class MasterSamples {
    private let pool: CVPixelBufferPool
    private var videoFormat: CMVideoFormatDescription?
    private let media: RecordingFormat
    private let audioFormat: CMAudioFormatDescription
    private let failure = ArchiveError("Couldn’t prepare the recorded picture and sound.")

    init(media: RecordingFormat = .elgatoPAL) throws {
        guard media == .elgatoPAL || media == .interlaced480,
              let format = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:Double(media.sampleRate),
                                         channels:AVAudioChannelCount(media.channels.count),interleaved:true) else { throw failure }
        self.media = media
        audioFormat = format.formatDescription
        var pool: CVPixelBufferPool?
        let attrs: [CFString:Any] = [
            kCVPixelBufferWidthKey:media.width, kCVPixelBufferHeightKey:media.height,
            kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_422YpCbCr8,
            kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]
        ]
        guard CVPixelBufferPoolCreate(nil,nil,attrs as CFDictionary,&pool) == kCVReturnSuccess, let pool else {
            throw failure
        }
        self.pool = pool
    }

    private func picture(_ pixels: Data, timing: CMSampleTimingInfo) throws -> CMSampleBuffer {
        var image: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&image) == kCVReturnSuccess, let image,
              CVPixelBufferLockBaseAddress(image,[]) == kCVReturnSuccess else { throw failure }
        do {
            defer { CVPixelBufferUnlockBaseAddress(image,[]) }
            let stride = CVPixelBufferGetBytesPerRow(image), width = media.width*2
            guard let base = CVPixelBufferGetBaseAddress(image), stride >= width,
                  pixels.count == media.videoSize else { throw failure }
            pixels.withUnsafeBytes { region in
                let source = region.baseAddress!
                if stride == width { memcpy(base,source,media.videoSize) }
                else {
                    for row in 0..<media.height { memcpy(base+row*stride,source+row*width,width) }
                }
            }
        }
        CVBufferSetAttachment(image,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_601_4,.shouldPropagate)
        if media == .interlaced480 {
            CVBufferSetAttachment(image,kCVImageBufferColorPrimariesKey,kCVImageBufferColorPrimaries_SMPTE_C,.shouldPropagate)
            CVBufferSetAttachment(image,kCVImageBufferTransferFunctionKey,kCVImageBufferTransferFunction_ITU_R_709_2,.shouldPropagate)
        }
        if videoFormat == nil { videoFormat = try CMVideoFormatDescription(imageBuffer:image) }
        return try CMSampleBuffer(imageBuffer:image,formatDescription:videoFormat!,sampleTiming:timing)
    }

    private func sound(_ pcm: Data, mode: ReviewOptions.Audio, at time: CMTime) throws -> CMSampleBuffer {
        let size = pcm.count
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator:nil,memoryBlock:nil,blockLength:size,
            blockAllocator:nil,customBlockSource:nil,offsetToData:0,dataLength:size,
            flags:kCMBlockBufferAssureMemoryNowFlag,blockBufferOut:&block) == noErr, let block else { throw failure }
        var data: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block,atOffset:0,lengthAtOffsetOut:nil,totalLengthOut:nil,
                                         dataPointerOut:&data) == noErr, let data else { throw failure }
        pcm.withUnsafeBytes { region in
            let start = region.baseAddress!
            if mode == .stereo { memcpy(data,start,size) }
            else {
                let input = start.assumingMemoryBound(to:Int16.self)
                let output = UnsafeMutableRawPointer(data).assumingMemoryBound(to:Int16.self)
                for i in 0..<(size/4) {
                    output[2*i] = input[2*i]
                    output[2*i+1] = input[2*i]
                }
            }
        }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator:nil,dataBuffer:block,
            formatDescription:audioFormat,sampleCount:size/4,presentationTimeStamp:time,
            packetDescriptions:nil,sampleBufferOut:&sample) == noErr, let sample else { throw failure }
        return sample
    }

    func make(_ field: MasterField, audio: ReviewOptions.Audio?) throws -> MasterSample {
        let time = CMTime(value:Int64(field.timeMS),timescale:1000)
        let timing: CMSampleTimingInfo
        if let span = field.presentation {
            let start = CMTime(value:(span.lowerBound+1)/3,timescale:1_000_000_000)
            let end = CMTime(value:(span.upperBound+1)/3,timescale:1_000_000_000)
            timing = CMSampleTimingInfo(duration:end-start,presentationTimeStamp:start,decodeTimeStamp:.invalid)
        } else {
            let duration = CMTime(value:Int64(field.endMS-field.timeMS),timescale:1000)
            timing = CMSampleTimingInfo(duration:duration,presentationTimeStamp:time,decodeTimeStamp:.invalid)
        }
        let video = try picture(field.pixels,timing:timing)
        let pcm = try audio.map { try sound(field.sound,mode:$0,at:time) }
        return MasterSample(timeMS:field.timeMS,endMS:field.endMS,sourceMS:field.sourceMS,
                            location:field.location,picture:video,sound:pcm,media:media)
    }
}
