// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

// Finder owns both icons and their labels. The backing print is drawn at
// twice the window resolution, with space for Finder’s title bar at the foot.
let arguments = CommandLine.arguments
guard arguments.count == 3, let artwork = NSImage(contentsOfFile: arguments[1]) else { exit(1) }
let size = NSSize(width:720,height:474)
guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width)*2,pixelsHigh:Int(size.height)*2,
    bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)
    else { exit(1) }
bitmap.size = size
guard let context = NSGraphicsContext(bitmapImageRep:bitmap) else { exit(1) }
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high
let bounds = NSRect(origin:.zero,size:size)
func ink(_ rgb: Int, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed:CGFloat(rgb>>16)/255,green:CGFloat((rgb>>8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:alpha)
}
func rect(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat) -> NSRect {
    NSRect(x:x,y:size.height-y-h,width:w,height:h)
}
func point(_ x: CGFloat,_ y: CGFloat) -> NSPoint { NSPoint(x:x,y:size.height-y) }
func shadow(_ radius: CGFloat, _ drop: CGFloat, _ opacity: CGFloat) {
    let cast = NSShadow()
    cast.shadowBlurRadius = radius
    cast.shadowOffset = NSSize(width:0,height:-drop)
    cast.shadowColor = NSColor.black.withAlphaComponent(opacity)
    cast.set()
}
func label(_ message: String,_ x: CGFloat,_ y: CGFloat,_ scale: CGFloat,_ weight: NSFont.Weight,
           _ colour: NSColor,_ kern: CGFloat = 0) {
    let font = NSFont.systemFont(ofSize:scale,weight:weight)
    (message as NSString).draw(at:point(x,y+font.ascender-font.descender),withAttributes:[
        .font:font,.foregroundColor:colour,.kern:kern])
}
let stripes = [ink(0xea5526),ink(0xffaf32),ink(0x2cb6a6)]
ink(0x13181b).setFill()
bounds.fill()
let aspect = artwork.size.width / artwork.size.height
let width = max(bounds.width, bounds.height * aspect)
artwork.draw(in:NSRect(x:(bounds.width-width)*0.81,y:0,width:width,height:bounds.height),
             from:.zero,operation:.sourceOver,fraction:0.98)
let left = NSGradient(colors:[ink(0x0c1014,0.96),ink(0x11151c,0.79),ink(0x0f1416,0.08)])!
left.draw(in:bounds,angle:0)
let floor = NSGradient(colors:[ink(0x091014,1),ink(0x091013,0.84),ink(0x111315,0.28),ink(0x101316,0)])!
floor.draw(from:point(0,440),to:point(0,136),options:[.drawsBeforeStartingLocation])
let cream = ink(0xfff3d9)
for (i,colour) in stripes.enumerated() {
    let x = 54 + CGFloat(i)*12
    let shape = NSBezierPath()
    shape.move(to:point(x,43))
    shape.line(to:point(x+10,43))
    shape.line(to:point(x+2,61))
    shape.line(to:point(x-8,61))
    shape.close()
    colour.setFill()
    shape.fill()
}
label("TAPE SHELF",96,44,12,.bold,cream,2.1)
label("Install Tape Shelf",44,72,37,.bold,ink(0xfff9ea),-1.1)
label("Drag the striped icon into the Applications folder.",47,125,16,.medium,ink(0xfff7e6),-0.18)

// A printed ribbon guides the drag. Both photo mounts stay clear of the
// native icons, selection halos and labels at the default Finder zoom.
NSGraphicsContext.saveGraphicsState()
shadow(5,2,0.42)
for (i,colour) in stripes.enumerated() {
    let dy = CGFloat(i-1)*9
    let line = NSBezierPath()
    line.lineWidth = 9.5
    line.move(to:point(230,260+dy))
    line.curve(to:point(394,238+dy),controlPoint1:point(323,260+dy),controlPoint2:point(340,238+dy))
    line.line(to:point(410,238+dy))
    colour.setStroke()
    line.stroke()
}
let arrow = NSBezierPath()
arrow.move(to:point(391,214))
arrow.line(to:point(418,238))
arrow.line(to:point(391,262))
arrow.lineWidth = 7
arrow.lineJoinStyle = .round
arrow.lineCapStyle = .round
cream.setStroke()
arrow.stroke()
NSGraphicsContext.restoreGraphicsState()

for (i,x) in [CGFloat(196),524].enumerated() {
    let card = rect(x-90,176,180,176)
    NSGraphicsContext.saveGraphicsState()
    let turn = NSAffineTransform()
    turn.translateX(by:x,yBy:card.midY)
    turn.rotate(byDegrees:i == 0 ? 2.3 : -2.3)
    turn.translateX(by:-x,yBy:-card.midY)
    turn.concat()
    let paper = NSBezierPath(roundedRect:card,xRadius:6,yRadius:6)
    NSGraphicsContext.saveGraphicsState()
    shadow(16,7,0.68)
    ink(0xfff8e9).setFill()
    paper.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting:ink(0xeee4d0),ending:ink(0xfffdf3))!.draw(in:paper,angle:69)
    let inset = NSBezierPath(roundedRect:rect(x-80,186,160,124),xRadius:3,yRadius:3)
    let top = i == 0 ? ink(0x374846) : ink(0x384343)
    NSGradient(starting:ink(0x152122),ending:top)!.draw(in:inset,angle:85)
    NSGraphicsContext.restoreGraphicsState()
}
let eject = NSBezierPath()
eject.move(to:point(50,400))
eject.line(to:point(57,392))
eject.line(to:point(64,400))
eject.close()
eject.appendRoundedRect(rect(50,402,14,2.3),xRadius:0.8,yRadius:0.8)
ink(0x83ddc1).setFill()
eject.fill()
label("Once it’s copied, eject this disk and open Tape Shelf from Applications.",75,390,14,.medium,ink(0xfff7e9))
NSGraphicsContext.restoreGraphicsState()
guard let data = bitmap.representation(using:.png,properties:[:]),
      let printImage = NSBitmapImageRep(data:data),
      printImage.pixelsWide == 1440, printImage.pixelsHigh == 948,
      printImage.size == size else { exit(1) }
// Sample the rendered file at the actual Finder label and icon positions.
// Creating the graphics context before setting the point size breaks these
// checks even though the resulting PNG still has the right dimensions.
func brightness(_ x: Int,_ y: Int) -> CGFloat {
    guard let colour = printImage.colorAt(x:2*x,y:2*y)?.usingColorSpace(.sRGB),
          colour.alphaComponent > 0.99 else { exit(1) }
    return 0.2126*colour.redComponent + 0.7152*colour.greenComponent + 0.0722*colour.blueComponent
}
for center in [196,524] {
    for x in stride(from:center-64,through:center+64,by:8) {
        guard brightness(x,251) < 0.38, brightness(x,319) > 0.85,
              brightness(x,326) > 0.85, brightness(x,335) > 0.85 else {
            fatalError("Check the icon position and the backing paper under the Finder label.")
        }
    }
}
try data.write(to:URL(fileURLWithPath:arguments[2]),options:.atomic)
