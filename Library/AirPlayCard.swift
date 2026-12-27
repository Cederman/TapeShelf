// SPDX-License-Identifier: GPL-2.0-or-later
import Accelerate
import AVFoundation
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

// Only the live AirPlay encoder uses this card. A stopped camera can
// maintain PAL lock and emit nearly black video with a quiet audio floor.
// Neither darkness alone nor a single observation is enough to replace it.
final class AirWaitingScreen: Sendable {
    private enum Input: Int, AtomicRepresentable { case picture, blue, black }
    private let input = Atomic<Input>(.picture)
    private let card: Data

    @MainActor init(wide: Bool) throws {
        card = try AirPlayCard.waitingFrame(wide:wide)
    }

    @MainActor func observe(_ screen: Screen) {
        let next: Input
        if screen.presentation.waitingForVideo { next = .blue }
        else if screen.state == .stable(.pal), screen.lastFrameAge == nil,
                let last = screen.recent.last, let prior = screen.recent.dropLast().last,
                last.elapsed == prior.elapsed+1, Self.quietBlack(prior), Self.quietBlack(last) {
            next = .black
        } else { next = .picture }
        input.store(next,ordering:.relaxed)
    }

    private static func quietBlack(_ sample: MonitorSnapshot) -> Bool {
        let check = sample.check
        return sample.quietCameraPossible && check.vcrReads == check.polls && check.missing == 0 &&
            (0.8...1.2).contains(sample.interval) && (23...27).contains(sample.rate) &&
            sample.incomplete == 0 && sample.videoErrors == 0 && sample.audioErrors == 0 &&
            sample.shortRuns == 0 && sample.longRuns == 0 &&
            (45_000...51_000).contains(Double(sample.samples)/sample.interval) &&
            (sample.audio == .quiet || sample.audio == .silence) &&
            (check.peakDB ?? -.infinity) < -42 && (check.rightPeakDB ?? -.infinity) < -42 &&
            check.levels.count > 0 && check.levels.quantile(0.99) <= 22
    }

    // Signal reports trail the current packet. Let the first new picture
    // through immediately, even while the last report still says idle.
    func picture(_ bytes: Data) -> Data {
        switch input.load(ordering:.relaxed) {
        case .picture: return bytes
        case .blue:
            return ViewfinderRaster.classify(bytes,width:720,height:576) == .decoderBlue ? card : bytes
        case .black:
            guard bytes.count == PALTransport.videoSize else { return bytes }
            let blank = bytes.withUnsafeBytes { raw in
                let p = raw.bindMemory(to:UInt8.self)
                // Exclude the noisy analogue borders. Check luma and both
                // chroma channels so a dark colour or caption stays visible.
                for row in 16..<560 {
                    var i = (row*720+24)*2
                    let end = (row*720+696)*2
                    while i < end {
                        if p[i+1] > 34 || p[i] < 108 || p[i] > 148 { return false }
                        i += 2
                    }
                }
                return true
            }
            return blank ? card : bytes
        }
    }
}

// Until Play, the only media the receiver can request is a silent title.
// Keep it in memory like the live and Archive streams.
final class AirPlayCard: NSObject, AVAssetWriterDelegate, AirResources, @unchecked Sendable {
    private static let size = CVImageSize(width:1920,height:1080)
    let entryPoint = "title.mp4"
    private let data = Mutex(Data())

    func assetWriter(_ writer: AVAssetWriter, didOutputSegmentData bytes: Data, segmentType: AVAssetSegmentType) {
        data.withLock { $0.append(bytes) }
    }

    func resource(_ name: String) -> AirResource? {
        guard name == entryPoint else { return nil }
        return data.withLock { $0.isEmpty ? nil : AirResource(type:"video/mp4",bytes:$0) }
    }

    func clear() { data.withLock { $0 = Data() } }

    @MainActor private static func artwork(waitingForVideo: Bool) throws -> CGImage {
        let icon = Bundle.main.url(forResource:"VHS",withExtension:"icns").flatMap(NSImage.init(contentsOf:))
        let content = VStack(spacing:0) {
            if let icon {
                Image(nsImage:icon).resizable().interpolation(.high).frame(width:268,height:268)
            } else {
                Image(systemName:"airplayvideo").font(.system(size:192)).foregroundStyle(Enamel.mint)
            }
            Capsule().fill(Enamel.mint).frame(width:92,height:5).padding(.top,24)
            Text(waitingForVideo ? "Waiting for video" : "Press Play in Tape Shelf")
                .font(.system(size:86,weight:.semibold))
                .foregroundStyle(Color(red:1,green:0.973,blue:0.922))
                .padding(.top,40)
        }
        .padding(.bottom,36)
        .frame(width:CGFloat(size.width),height:CGFloat(size.height))
        .background(Enamel.face)
        guard let image = ImageRenderer(content:content).cgImage else {
            throw ArchiveError("Couldn’t draw the AirPlay title card.")
        }
        return image
    }

    // Draw once, with the inverse of the live encoder's square-pixel
    // scaling. The output has exactly the same PAL packing as the input.
    @MainActor static func waitingFrame(wide: Bool) throws -> Data {
        let image = try artwork(waitingForVideo:true)
        let failure = ArchiveError("Couldn’t prepare the AirPlay waiting screen.")
        guard let context = CGContext(data:nil,width:720,height:576,bitsPerComponent:8,bytesPerRow:720*4,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipFirst.rawValue),
            let pixels = context.data else { throw failure }
        context.interpolationQuality = .high
        let width: CGFloat = wide ? 720 : 960
        context.draw(image,in:CGRect(x:(720-width)/2,y:0,width:width,height:576))

        var range = vImage_YpCbCrPixelRange(Yp_bias:16,CbCr_bias:128,YpRangeMax:235,CbCrRangeMax:240,
                                            YpMax:235,YpMin:16,CbCrMax:240,CbCrMin:16)
        var info = vImage_ARGBToYpCbCr()
        let flags = vImage_Flags(kvImageNoFlags)
        guard vImageConvert_ARGBToYpCbCr_GenerateConversion(kvImage_ARGBToYpCbCrMatrix_ITU_R_601_4,
            &range,&info,kvImageARGB8888,kvImage422CbYpCrYp8,flags) == kvImageNoError else { throw failure }
        var result = Data(count:PALTransport.videoSize)
        let status = result.withUnsafeMutableBytes { bytes in
            var source = vImage_Buffer(data:pixels,height:576,width:720,rowBytes:720*4)
            var output = vImage_Buffer(data:bytes.baseAddress,height:576,width:720,rowBytes:720*2)
            return vImageConvert_ARGB8888To422CbYpCrYp8(&source,&output,&info,[0,1,2,3],flags)
        }
        guard status == kvImageNoError else { throw failure }
        return result
    }

    static func make(waitingForVideo: Bool = false) async throws -> AirPlayCard {
        let image = try await artwork(waitingForVideo:waitingForVideo)
        try Task.checkCancellation()
        let attributes = CVPixelBufferCreationAttributes(pixelFormatType:.init(rawValue:kCVPixelFormatType_32BGRA),
                                                         size:size,compatibility:.cgBitmapContext)
        var buffer = try CVMutablePixelBuffer(attributes)
        try buffer.accessUnsafeMutableRawPlaneBytes { planes in
            let plane = planes[0]
            let format = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let context = CGContext(data:plane.bytes.baseAddress,width:size.width,height:size.height,
                bitsPerComponent:8,bytesPerRow:plane.properties.bytesPerRow,
                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:format) else {
                throw ArchiveError("Couldn’t prepare the AirPlay picture.")
            }
            context.draw(image,in:CGRect(origin:.zero,size:CGSize(size)))
        }
        let frame = CVReadOnlyPixelBuffer(buffer)
        let card = AirPlayCard()
        let writer = AVAssetWriter(contentType:.mpeg4Movie)
        writer.outputFileTypeProfile = .mpeg4AppleHLS
        writer.preferredOutputSegmentInterval = CMTime(value:6,timescale:1)
        writer.initialSegmentStartTime = .zero
        writer.delegate = card
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:size.width,AVVideoHeightKey:size.height,
            AVVideoCompressionPropertiesKey:[AVVideoMaxKeyFrameIntervalKey:6, AVVideoAllowFrameReorderingKey:false]
        ])
        let video = writer.inputPixelBufferReceiver(for:input,pixelBufferAttributes:attributes)
        let duration: Int64 = 90
        do {
            try writer.start()
            writer.startSession(atSourceTime:.zero)
            for second in 0..<duration {
                try Task.checkCancellation()
                try await video.append(frame,with:CMTime(value:second,timescale:1))
            }
            writer.endSession(atSourceTime:CMTime(value:duration,timescale:1))
            video.finish()
            await writer.finishWriting()
            guard writer.status == .completed, card.resource(card.entryPoint) != nil else { throw ArchiveError("Couldn’t finish the AirPlay title card.") }
            return card
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }
}
