// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Snapshot only the immutable buffer which produced the displayed preview.
// Retain one neighbour for motion detection, never a reference to USB memory.
struct StillFrame: Sendable {
    let source: Data
    let previous: Data?
    let wide: Bool

    func image() throws -> CGImage {
        guard source.count == PALTransport.videoSize else { throw ArchiveError("Wait for a complete PAL frame.") }
        let w = 720, h = 576
        let rgb = CGColorSpace(name:CGColorSpace.sRGB)!
        let flags = CGImageAlphaInfo.noneSkipLast.rawValue
        guard let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                                  space:rgb,bitmapInfo:flags),
              let dst = ctx.data?.assumingMemoryBound(to:UInt8.self) else {
            throw ArchiveError("The Mac could not prepare the still.")
        }
        let prior = previous?.count == source.count ? previous! : Data()
        source.withUnsafeBytes { bytes in
            prior.withUnsafeBytes { old in
                let pixels = bytes.bindMemory(to:UInt8.self)
                let other = old.bindMemory(to:UInt8.self)
                // Keep both fields in still regions. For comb-like changes
                // around motion, interpolate from the field shown on the Mac.
                for row in 0..<h {
                    for x in stride(from:0,to:w,by:2) {
                        let i = (row*w+x)*2
                        let above = i-2*w, below = row == h-1 ? above : i+2*w
                        var moving = false
                        if row % 2 == 1 {
                            for n in 0..<4 {
                                let value = Int(pixels[i+n])
                                let a = Int(pixels[above+n]), b = Int(pixels[below+n])
                                let comb = max(value-max(a,b),min(a,b)-value)
                                if comb > 9 && (other.isEmpty || abs(value-Int(other[i+n])) > 9 ||
                                    abs(a-Int(other[above+n])) > 9 || abs(b-Int(other[below+n])) > 9) {
                                    moving = true
                                    break
                                }
                            }
                        }
                        func sample(_ n: Int) -> Int {
                            moving ? (Int(pixels[above+n])+Int(pixels[below+n])+1)/2 : Int(pixels[i+n])
                        }
                        let u = sample(0)-128, v = sample(2)-128
                        for j in 0...1 {
                            let y = 298*(sample(1+j*2)-16)+128
                            let k = (row*w+x+j)*4
                            dst[k] = UInt8(clamping:(y+409*v)>>8)
                            dst[k+1] = UInt8(clamping:(y-100*u-208*v)>>8)
                            dst[k+2] = UInt8(clamping:(y+516*u)>>8)
                            dst[k+3] = 255
                        }
                    }
                }
            }
        }
        let width = wide ? 1024 : 768
        guard let original = ctx.makeImage(), let result = CGContext(data:nil,width:width,height:h,
            bitsPerComponent:8,bytesPerRow:width*4,space:rgb,bitmapInfo:flags) else {
            throw ArchiveError("The Mac could not size the still.")
        }
        result.interpolationQuality = .high
        result.draw(original,in:CGRect(x:0,y:0,width:width,height:h))
        guard let image = result.makeImage() else { throw ArchiveError("No still available.") }
        return image
    }
}

enum StillSource: @unchecked Sendable {
    case live(StillFrame)
    case recording(@Sendable () throws -> CGImage)

    func image() async throws -> CGImage {
        switch self {
        case .live(let frame): return try frame.image()
        case .recording(let read): return try read()
        }
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else {
            throw ArchiveError("Cannot create a PNG file.")
        }
        CGImageDestinationAddImage(out,image,nil)
        guard CGImageDestinationFinalize(out) else { throw ArchiveError("Cannot encode this still.") }
        return data as Data
    }

    static func filename(title: String, ms: Int?, date: Date = Date()) -> String {
        let separators = CharacterSet(charactersIn:"/:\\").union(.controlCharacters)
        var name = title.components(separatedBy:separators).joined(separator:"-")
            .trimmingCharacters(in:.whitespacesAndNewlines.union(.init(charactersIn:".")))
        while name.utf8.count > 140 { name.removeLast() }
        if name.isEmpty { name = "VHS" }
        if let n = ms {
            return name + " " + ArchiveSession.time(n).replacingOccurrences(of:":",with:"-") +
                String(format:".%03d.png",n%1000)
        }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier:"en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH-mm-ss.SSS"
        return name + " " + stamp.string(from:date) + ".png"
    }

    static func save(_ bytes: Data, to url: URL, automatic: Bool) throws -> URL {
        guard url.isFileURL, url.pathExtension.lowercased() == "png" else { throw ArchiveError("Choose a local PNG file.") }
        if !automatic {
            // NSSavePanel takes care of explicit replacement consent.
            try bytes.write(to:url,options:.atomic)
            return url
        }
        for i in 1...999 {
            let path = i == 1 ? url : url.deletingLastPathComponent()
                .appendingPathComponent(url.deletingPathExtension().lastPathComponent+" \(i).png")
            do {
                try bytes.write(to:path,options:.withoutOverwriting)
                return path
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw ArchiveError("Choose another name for the still.")
    }
}

@MainActor final class StillSaver: ObservableObject {
    enum Phase: String {
        case idle = ""
        case preparing = "Preparing still"
        case choosing = "Choosing a folder"
        case saving = "Saving still"
        case failed = "Still not saved"
    }
    @Published private(set) var phase = Phase.idle
    @Published private(set) var savedCount = 0
    var busy: Bool { phase != .idle }
    @Published private(set) var recent: URL?
    @Published private(set) var folder: URL?
    func askEachTime() { folder = nil }
    func save(_ source: StillSource, name: String, ask: Bool = false, initial: URL? = nil) {
        guard !busy, let window = NSApp.keyWindow, window.attachedSheet == nil else { return }
        phase = .preparing
        recent = nil
        let quick = ask ? nil : folder
        Task {
            defer { phase = .idle }
            do {
                let (picture,bytes) = try await Task.detached(priority:.userInitiated) {
                    let picture = try await source.image()
                    return (picture,try StillSource.png(picture))
                }.value
                let url: URL
                var remember = false
                if let quick {
                    url = quick.appendingPathComponent(name)
                } else {
                    guard window.isVisible, window.attachedSheet == nil else {
                        throw ArchiveError("Return to the video window and try again.")
                    }
                    let panel = NSSavePanel()
                    panel.title = "Save Still"
                    panel.allowedContentTypes = [.png]
                    panel.canCreateDirectories = true
                    panel.nameFieldStringValue = name
                    panel.directoryURL = folder ?? initial ?? FileManager.default.urls(for:.picturesDirectory,in:.userDomainMask).first
                    let check = NSButton(checkboxWithTitle:"Save more stills in this folder until I quit",target:nil,action:nil)
                    check.state = folder == nil ? .off : .on
                    let thumb = NSImageView()
                    thumb.image = NSImage(cgImage:picture,size:.zero)
                    thumb.imageScaling = .scaleProportionallyUpOrDown
                    thumb.widthAnchor.constraint(equalToConstant:220).isActive = true
                    thumb.heightAnchor.constraint(equalToConstant:126).isActive = true
                    let label = NSTextField(labelWithString:"PNG  ·  \(picture.width) × \(picture.height)")
                    let stack = NSStackView(views:[thumb,label,check])
                    stack.orientation = .vertical
                    stack.spacing = 8
                    stack.edgeInsets = NSEdgeInsets(top:6,left:8,bottom:10,right:8)
                    stack.setFrameSize(stack.fittingSize)
                    panel.accessoryView = stack
                    phase = .choosing
                    guard await panel.beginSheetModal(for:window) == .OK, let chosen = panel.url else { return }
                    remember = check.state == .on
                    url = chosen
                }
                phase = .saving
                let result = try await Task.detached(priority:.userInitiated) {
                    try StillSource.save(bytes,to:url,automatic:quick != nil)
                }.value
                if quick == nil { folder = remember ? result.deletingLastPathComponent() : nil }
                recent = result
                savedCount += 1
                let receipt = savedCount
                if NSWorkspace.shared.isVoiceOverEnabled && NSApp.isActive {
                    AccessibilityNotification.Announcement("Still saved. Use Show in Finder to locate the file.").post()
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+4) { [weak self] in
                    if self?.savedCount == receipt { self?.recent = nil }
                }
            } catch {
                phase = .failed
                folder = nil
                let alert = NSAlert(error:error)
                alert.messageText = "Couldn’t save the still"
                alert.informativeText = error.localizedDescription
                if window.isVisible { await alert.beginSheetModal(for:window) }
                else { alert.runModal() }
            }
        }
    }
}

struct StillButton: View {
    @Environment(\.studioCommands) private var commands
    @ObservedObject var saver: StillSaver
    let enabled: Bool
    var capture: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Button(action:commands { capture(false) }) {
            Image(systemName:saver.busy ? "camera.aperture" : "camera").font(.title3).frame(width:24,height:22)
                .symbolEffect(.bounce,value:reduced ? 0 : saver.savedCount)
        }
        .buttonStyle(InstrumentButton())
        .accessibilityLabel("Save Still")
        .accessibilityValue(saver.busy ? saver.phase.rawValue : saver.recent == nil ? "" : "Still saved")
        .keyboardShortcut("s",modifiers:[.command,.shift])
        .disabled(!enabled || saver.busy)
        .help(saver.folder.map { "Save a PNG to \($0.lastPathComponent)  ⇧⌘S\nControl-click for more options." }
            ?? "Save the current picture as a PNG  ⇧⌘S")
        .accessibilityAction(named:"Save Still As…") { if enabled && !saver.busy { capture(true) } }
        .contextMenu {
            Button("Save Still As…") { capture(true) }
            if saver.folder != nil { Button("Ask Where to Save Each Time") { saver.askEachTime() } }
        }
    }
}

struct StillReceipt: View {
    @ObservedObject var saver: StillSaver
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack(alignment:.topTrailing) {
            if let url = saver.recent {
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                    Label {
                        Text("Still saved · Show in Finder")
                    } icon: { Image(systemName:"checkmark.circle.fill").foregroundStyle(Enamel.mint) }
                    .padding(.horizontal,12).padding(.vertical,8)
                    .background(Enamel.night.opacity(0.93),in:Capsule())
                }.buttonStyle(.plain).focused($focused).tapeFocus(focused,radius:20)
                    .help(url.lastPathComponent)
                    .transition(reduced ? .identity : .opacity.combined(with:.offset(y:-5)))
            } else if saver.phase == .preparing || saver.phase == .saving {
                Label(saver.phase.rawValue + "…",systemImage:"camera.aperture")
                    .padding(.horizontal,12).padding(.vertical,8)
                    .background(Enamel.night.opacity(0.93),in:Capsule())
                    .allowsHitTesting(false)
                    .transition(.identity)
            }
        }.font(.callout.weight(.medium)).foregroundStyle(Enamel.type).padding(10)
            .animation(reduced ? nil : TapeMotion.select,value:saver.recent)
    }
}

@MainActor extension Screen {
    var canTakeStill: Bool {
        if watchingReplay { return replay.visible?.location != nil }
        return liveCapabilities.contains(.liveStills) && !routing && interruption == nil && picture != nil && lastFrameAge == nil &&
        displayedPAL != nil && Date().timeIntervalSince(lastPicture) < 1
    }
    func freezeStill() -> StillFrame? {
        guard !watchingReplay, canTakeStill, let displayedPAL else { return nil }
        return StillFrame(source:displayedPAL,previous:precedingPAL,wide:wide)
    }
    func takeStill(_ ask: Bool) {
        if watchingReplay {
            guard let field = replay.visible, field.location != nil else { return }
            let name = StillSource.filename(title:captureTitle,ms:field.stamp)
            stills.save(.recording { [wide] in try field.image(wide:wide) },name:name,ask:ask)
            return
        }
        guard let still = freezeStill() else { return }
        let name = StillSource.filename(title:hasCapture ? captureTitle : "VHS",ms:nil)
        stills.save(.live(still),name:name,ask:ask)
    }
}
