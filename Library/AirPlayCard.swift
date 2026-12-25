// SPDX-License-Identifier: GPL-2.0-or-later
import AVFoundation
import SwiftUI

// AirPlay sends the player's video to the TV. A label over the Mac's
// player layer would stay on the Mac.
final class AirPlayCard: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("TapeShelf-\(UUID()).mp4")
    private static let size = CVImageSize(width:1920,height:1080)

    deinit { try? FileManager.default.removeItem(at:url) }

    @MainActor private static func artwork() throws -> CGImage {
        guard let file = Bundle.main.url(forResource:"VHS",withExtension:"icns"),
              let icon = NSImage(contentsOf:file) else { throw ArchiveError("Missing Tape Shelf icon.") }
        let content = VStack(spacing:0) {
            Image(nsImage:icon).resizable().interpolation(.high).frame(width:268,height:268)
            Capsule().fill(Enamel.mint).frame(width:92,height:5).padding(.top,24)
            Text("Press Play in Tape Shelf")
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

    static func make() async throws -> AirPlayCard {
        let image = try await artwork()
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
        let writer = try AVAssetWriter(outputURL:card.url,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:size.width,AVVideoHeightKey:size.height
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
            guard writer.status == .completed else { throw ArchiveError("Couldn’t finish the AirPlay title card.") }
            return card
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }
}
