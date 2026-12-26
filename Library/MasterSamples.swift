// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import CoreImage

// Each progressive field has its own presentation time. The first and last
// can be shorter than 20 ms when starting mid-frame or ending on sound.
struct MasterSample: @unchecked Sendable {
    let timeMS: Int
    let endMS: Int
    let sourceMS: Int
    let location: FrameLocation?
    let picture: CMSampleBuffer
    let sound: CMSampleBuffer?

    var stamp: Int { sourceMS/20*20 }

    func image(wide: Bool = false) throws -> CGImage {
        guard let buffer = picture.imageBuffer else { throw ArchiveError("Wait for a picture.") }
        let source = CIImage(cvPixelBuffer:buffer)
        let width: CGFloat = wide ? 1024 : 768
        let sized = source.transformed(by:CGAffineTransform(scaleX:width/720,y:1))
        guard let image = CIContext().createCGImage(sized,from:CGRect(x:0,y:0,width:width,height:576)) else {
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
    private let audioFormat = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:48_000,
                                            channels:2,interleaved:true)!.formatDescription
    private let failure = ArchiveError("Couldn’t prepare the recorded picture and sound.")

    init() throws {
        var pool: CVPixelBufferPool?
        let attrs: [CFString:Any] = [
            kCVPixelBufferWidthKey:720, kCVPixelBufferHeightKey:576,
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
            let stride = CVPixelBufferGetBytesPerRow(image)
            guard let base = CVPixelBufferGetBaseAddress(image), stride >= 1440,
                  pixels.count == PALTransport.videoSize else { throw failure }
            pixels.withUnsafeBytes { region in
                let source = region.baseAddress!
                if stride == 1440 { memcpy(base,source,PALTransport.videoSize) }
                else {
                    for row in 0..<576 { memcpy(base+row*stride,source+row*1440,1440) }
                }
            }
        }
        CVBufferSetAttachment(image,kCVImageBufferYCbCrMatrixKey,kCVImageBufferYCbCrMatrix_ITU_R_601_4,.shouldPropagate)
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
        let duration = CMTime(value:Int64(field.endMS-field.timeMS),timescale:1000)
        let timing = CMSampleTimingInfo(duration:duration,presentationTimeStamp:time,decodeTimeStamp:.invalid)
        let video = try picture(field.pixels,timing:timing)
        let pcm = try audio.map { try sound(field.sound,mode:$0,at:time) }
        return MasterSample(timeMS:field.timeMS,endMS:field.endMS,sourceMS:field.sourceMS,
                            location:field.location,picture:video,sound:pcm)
    }
}
