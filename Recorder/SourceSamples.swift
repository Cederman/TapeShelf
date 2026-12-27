// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import CoreMedia
import CoreVideo
import AudioToolbox

// This reader accepts one generated layout for qualification. Preview uses
// its own renderer and never receives a recorder or opens this path.
enum SourceSamples {
    static func copy(_ sample: CMSampleBuffer, video: Bool, hostNS: UInt64,
                     format: RecordingFormat) -> IncomingBlock? {
        guard format == .interlaced480, sample.isValid, sample.dataReadiness == .ready,
              let description = sample.formatDescription else { return nil }
        let start = sample.presentationTimeStamp, span = sample.duration
        guard start.isNumeric, span.isNumeric, let pts = SourceTime(start.value,start.timescale,epoch:start.epoch),
              let duration = SourceTime(span.value,span.timescale,epoch:span.epoch) else { return nil }
        let timing = SourceTiming(pts:pts,duration:duration)
        let bytes: Data?
        if video {
            guard sample.numSamples == 1, timing.valid(format,video:true,length:format.videoSize),
                  let image = sample.imageBuffer else { return nil }
            bytes = picture(image,description,format)
        } else {
            guard (1...format.sampleRate).contains(sample.numSamples),
                  timing.valid(format,video:false,length:sample.numSamples*format.audioStride) else { return nil }
            bytes = sound(sample,description,format)
        }
        guard let bytes else { return nil }
        return IncomingBlock(video:video,hostNS:hostNS,payload:bytes,intact:true,presentation:timing)
    }

    private static func picture(_ image: CVPixelBuffer, _ desc: CMFormatDescription,
                                _ format: RecordingFormat) -> Data? {
        guard CMFormatDescriptionGetMediaType(desc) == kCMMediaType_Video,
              CMVideoFormatDescriptionMatchesImageBuffer(desc,imageBuffer:image),
              CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_422YpCbCr8,
              CVPixelBufferGetWidth(image) == format.width, CVPixelBufferGetHeight(image) == format.height,
              !CVPixelBufferIsPlanar(image),
              CMFormatDescriptionGetExtension(desc,extensionKey:kCMFormatDescriptionExtension_FullRangeVideo) as? Bool != true
        else { return nil }
        func metadata(_ key: CFString) -> Any? {
            CVBufferCopyAttachment(image,key,nil) ?? CMFormatDescriptionGetExtension(desc,extensionKey:key)
        }
        guard metadata(kCVImageBufferFieldCountKey) as? Int == 2,
              metadata(kCVImageBufferFieldDetailKey) as? String == kCVImageBufferFieldDetailTemporalBottomFirst as String,
              metadata(kCVImageBufferYCbCrMatrixKey) as? String == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String,
              metadata(kCVImageBufferColorPrimariesKey) as? String == kCVImageBufferColorPrimaries_SMPTE_C as String,
              metadata(kCVImageBufferTransferFunctionKey) as? String == kCVImageBufferTransferFunction_ITU_R_709_2 as String,
              let spacing = metadata(kCVImageBufferPixelAspectRatioKey) as? [String:Int],
              spacing[kCVImageBufferPixelAspectRatioHorizontalSpacingKey as String] == format.aspectX,
              spacing[kCVImageBufferPixelAspectRatioVerticalSpacingKey as String] == format.aspectY,
              CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        let stride = CVPixelBufferGetBytesPerRow(image), width = format.width*2
        guard let base = CVPixelBufferGetBaseAddress(image), stride >= width,
              stride <= CVPixelBufferGetDataSize(image)/format.height else { return nil }
        var pixels = Data(count:format.videoSize)
        pixels.withUnsafeMutableBytes { region in
            for y in 0..<format.height { memcpy(region.baseAddress!+width*y,base+stride*y,width) }
        }
        return pixels
    }

    private static func sound(_ sample: CMSampleBuffer, _ desc: CMFormatDescription,
                              _ format: RecordingFormat) -> Data? {
        guard CMFormatDescriptionGetMediaType(desc) == kCMMediaType_Audio,
              let audio = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee,
              audio.mFormatID == kAudioFormatLinearPCM,
              audio.mFormatFlags == kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
              audio.mSampleRate == Double(format.sampleRate), audio.mChannelsPerFrame == 2,
              audio.mBitsPerChannel == 16, audio.mBytesPerFrame == format.audioStride,
              audio.mFramesPerPacket == 1, audio.mBytesPerPacket == format.audioStride,
              CMAudioFormatDescriptionGetChannelLayout(desc,sizeOut:nil)?.pointee.mChannelLayoutTag == kAudioChannelLayoutTag_Stereo
        else { return nil }
        let size = sample.numSamples * format.audioStride
        return try? sample.withAudioBufferList { buffers, _ -> Data? in
            guard buffers.count == 1, buffers[0].mNumberChannels == 2,
                  buffers[0].mDataByteSize == size, let bytes = buffers[0].mData else { return nil }
            return Data(bytes:bytes,count:size)
        }
    }
}

extension CaptureWriter {
    @discardableResult
    func admit(_ sample: CMSampleBuffer, video: Bool, hostNS: UInt64,
               from source: RecordingSource, generation: UInt64) -> Admission {
        guard recording else { return .idle }
        guard let packet = SourceSamples.copy(sample,video:video,hostNS:hostNS,format:source.format) else {
            interrupt(generation:generation,reason:"The delivered sample changed. Check the picture and sound before resuming.")
            return .idle
        }
        return admit(packet,from:source,generation:generation)
    }
}
