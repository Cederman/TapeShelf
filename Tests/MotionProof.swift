// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Opt-in silent preview, drawn from the actual monitor, not screen capture.
// Paintings and a synthetic test card are the only images. No access to USB,
// the default shelf, media folders, audio devices, or the user's desktop.
@MainActor enum MotionProof {
    private static let width = 896, height = 672, rate = 24
    private static let duration = 10
    private static let rect = CGRect(x:0,y:0,width:width,height:height)
    static func run() throws {
        let media = try MediaTools.locate()
        let root = URL(fileURLWithPath:".build",isDirectory:true)
        let file = root.appendingPathComponent("Viewfinder-Motion.mp4")
        let temporary = root.appendingPathComponent("proof-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at:temporary) }
        let proc = Process(), pipe = Pipe()
        proc.executableURL = media.ffmpeg
        proc.arguments = MediaTools.base + ["-f","rawvideo","-pix_fmt","bgra","-s","\(width)x\(height)",
             "-framerate","\(rate)","-i","pipe:0","-an","-c:v","libx264","-preset","veryfast",
             "-crf","15","-pix_fmt","yuv420p","-movflags","+faststart",temporary.path]
        proc.standardInput = pipe
        try proc.run()
        defer {
            try? pipe.fileHandleForWriting.close()
            if proc.isRunning { proc.terminate() }
        }
        let window = NSWindow(contentRect:rect,styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named:.darkAqua)
        let screen = Screen()
        screen.showGuide = {}
        screen.handleDisconnect(1)
        func content(_ sample: TimeInterval) -> some View {
            MonitorView(screen:screen)
                .environment(\.illustrationTime,sample)
                .tapeAppearance(ReadingStyle(large:false,strong:false))
                .frame(width:CGFloat(width),height:CGFloat(height))
                .transaction { $0.disablesAnimations = true }
        }
        let host = NSHostingView(rootView:content(0))
        host.frame = rect
        window.contentView = host
        let color = CGColorSpace(name:CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let bitmap = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,
                                      bytesPerRow:4*width,space:color,bitmapInfo:info),
              let pixels = bitmap.data else { throw ArchiveError("Cannot create motion test surface.") }
        var lockedCenter = Data(), illuminated = Data(), holding = Data()
        var centerFrames = 0
        for i in 0..<(rate*duration) {
            try autoreleasepool {
                let t = Double(i)/Double(rate)
                switch i {
                case 2*rate: ConnectionTests.waitForVideo(screen)
                case 4*rate: ConnectionTests.showVideo(screen)
                case 5*rate,6*rate: screen.accept(ConnectionTests.sample(false,second:Int(t)-2,locked:true))
                case 7*rate,8*rate: ConnectionTests.waitForVideo(screen)
                    screen.accept(ConnectionTests.sample(true,second:Int(t)-2))
                case 9*rate: screen.handleDisconnect(2)
                default: break
                }
                let clock = t >= 7 ? t-7 : t >= 4 ? t-4 : t >= 2 ? t-2 : t
                host.rootView = content(clock)
                window.layoutIfNeeded()
                host.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
                guard let image = host.bitmapImageRepForCachingDisplay(in:rect) else { throw ArchiveError("No motion test image.") }
                host.cacheDisplay(in:rect,to:image)
                guard let frame = image.cgImage else { throw ArchiveError("No rendered image.") }
                bitmap.draw(frame,in:rect)
                let bytes = Data(bytesNoCopy:pixels,count:width*height*4,deallocator:.none)
                if i >= 4*rate && i < 7*rate {
                    // With a still source the center of the test card must be
                    // pixel-identical before, during and after the animation.
                    var center = Data(), bars = Data()
                    for row in 120..<420 {
                        let j = row*width*4
                        center.append(bytes[(j+280*4)..<(j+616*4)])
                        bars.append(bytes[(j+40*4)..<(j+130*4)])
                    }
                    if lockedCenter.isEmpty { lockedCenter = center }
                    guard center == lockedCenter else { throw ArchiveError("The live image changed during arrival at frame \(i).") }
                    centerFrames += 1
                    if i == 4*rate+14 { illuminated = bars }
                    if i == 6*rate { holding = bars }
                }
                try pipe.fileHandleForWriting.write(contentsOf:bytes)
            }
        }
        try pipe.fileHandleForWriting.close()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, centerFrames == 3*rate, !illuminated.isEmpty, illuminated != holding else {
            throw ArchiveError("No movement detected in the outside border.")
        }
        let result = try media.text(media.probe,["-v","error","-show_entries","stream=codec_type,nb_frames",
            "-of","csv=p=0",temporary.path]).trimmingCharacters(in:.whitespacesAndNewlines)
        guard result == "video,\(rate*duration)" else { throw ArchiveError("Unexpected proof streams \(result).") }
        if FileManager.default.fileExists(atPath:file.path) {
            _ = try FileManager.default.replaceItemAt(file,withItemAt:temporary)
        } else { try FileManager.default.moveItem(at:temporary,to:file) }
        print("PASS silent \(rate*duration)-frame viewfinder rehearsal, \(centerFrames) unchanged test-card centers and moving margins. \(file.path)")
    }
}
