// SPDX-License-Identifier: GPL-2.0-or-later
// Original, scalable artwork. No media or external artwork is read at build time.
import AppKit

func ink(_ r: Double,_ g: Double,_ b: Double,_ alpha:Double = 1) -> NSColor {
    NSColor(srgbRed:r/255,green:g/255,blue:b/255,alpha:alpha)
}

func draw(_ pixels: Int) throws -> Data {
    let count = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:pixels,pixelsHigh:pixels,bitsPerSample:8,
        samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
          let ctx = NSGraphicsContext(bitmapImageRep:rep) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx
    defer { NSGraphicsContext.restoreGraphicsState() }
    let g = ctx.cgContext
    g.scaleBy(x:count/1024,y:count/1024)
    // The three slanted stock stripes from the original sleeve, optically
    // centred on the tile. Deliberately no symbol, text or signal marks.
    let plate = NSBezierPath(roundedRect:NSRect(x:99,y:99,width:826,height:826),xRadius:181,yRadius:181)
    plate.addClip()
    ink(252,242,219).setFill()
    plate.fill()
    g.translateBy(x:512,y:512)
    g.rotate(by:-0.32)
    let stripe: CGFloat = pixels <= 32 ? 154 : 146
    // A small underlap keeps fractional scale factors from revealing seams.
    let bleed = 1024 / count
    for (i,c) in [ink(195,65,35),ink(239,162,50),ink(32,117,113)].enumerated() {
        c.setFill()
        NSRect(x:(CGFloat(i)-1.5)*stripe,y:-740,width:stripe+(i == 2 ? 0 : bleed),height:1480).fill()
    }
    guard let data = rep.representation(using:.png,properties:[:]) else { throw CocoaError(.fileWriteUnknown) }
    return data
}

let destination = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:true)
for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try draw(size*scale).write(to:destination.appendingPathComponent(name))
    }
}
