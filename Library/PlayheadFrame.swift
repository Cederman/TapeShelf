// SPDX-License-Identifier: GPL-2.0-or-later
import CoreImage
import SwiftUI

// Only scale the buffer the player has already presented. Do not start a
// second seek or fall back to the nearest intact picture in a dropout.
private actor PlayheadRenderer {
    static let shared = PlayheadRenderer()
    private let context = CIContext()

    func render(_ sample: MasterSample, wide: Bool) -> CGImage? {
        guard !Task.isCancelled, let buffer = sample.picture.imageBuffer else { return nil }
        let source = CIImage(cvPixelBuffer:buffer)
        let format = sample.media
        let ratio = wide ? 16.0/9 : CGFloat(format.width*format.aspectX)/CGFloat(format.height*format.aspectY)
        let width = (120*ratio).rounded()
        let sized = source.transformed(by:CGAffineTransform(scaleX:width/source.extent.width,y:120/source.extent.height))
        return context.createCGImage(sized,from:CGRect(x:0,y:0,width:width,height:120))
    }
}

struct PlayheadFrame: View {
    let sample: MasterSample
    let wide: Bool
    let band: CGFloat
    let x: CGFloat
    let width: CGFloat
    @State private var still: CGImage?
    @Environment(\.readingStyle) private var style
    var body: some View {
        let missing = sample.location == nil
        let size = missing ? min(width,176) : band*(wide ? 16/9 : 4/3)
        let left = x+2+size <= width ? x+2 : max(0,x-size-2)
        ZStack {
            if missing {
                Text("No picture at this time").font(style.note).foregroundStyle(Enamel.type)
            } else if let still {
                Image(decorative:still,scale:1).resizable().aspectRatio(contentMode:.fit)
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(width:size,height:band)
        .background(Color.black)
        .overlay(Rectangle().strokeBorder(Enamel.type,lineWidth:2))
        .offset(x:left)
        .accessibilityHidden(true).allowsHitTesting(false)
        .task {
            guard !missing else { return }
            let image = await PlayheadRenderer.shared.render(sample,wide:wide)
            if !Task.isCancelled { still = image }
        }
    }
}
