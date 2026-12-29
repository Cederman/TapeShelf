// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Only these bundled illustrations are used for scenery. The application
// never selects a personal video frame for decoration.
enum ArchivePainting: String, CaseIterable {
    case lake = "Summer"
    case desk = "Studio"
    case room = "Evening"
    private func load() -> NSImage? {
        var url = Bundle.main.url(forResource:rawValue,withExtension:"png")
        #if PREVIEW_TEST
        if url == nil {
            url = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Artwork/\(rawValue).png")
        }
        #endif
        guard let url else { return nil }
        return NSImage(contentsOf:url)
    }
    private static let artwork = Dictionary(uniqueKeysWithValues:allCases.map { ($0,$0.load()) })
    var image: NSImage? { Self.artwork[self] ?? nil }
}

struct Landscape: View {
    var painting: ArchivePainting = .lake
    var alignment = UnitPoint(x:0.68,y:0.54)
    var animate = true
    var tube: TubeChannel?
    var transition: TubeTransition?
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            if let image = painting.image {
                let ratio = image.size.width/max(image.size.height,1)
                let w = max(size.width,size.height*ratio)
                let h = w/ratio
                ZStack {
                    Image(nsImage:image).resizable().interpolation(.high)
                    if let tube, painting == .room {
                        TubeGlass(channel:tube,transition:transition).equatable()
                    }
                    if animate && !reduced && !style.strong {
                        Reflections(lake:painting == .lake)
                    }
                }
                .frame(width:w,height:h)
                .offset(x:(size.width-w)*alignment.x,y:(size.height-h)*alignment.y)
            }
        }
        .background(Enamel.night)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// Small light effects drawn on independent layers. Glints are confined to
// the sun's reflection. There is no camera motion and the painting is static.
private struct Reflections: View {
    let lake: Bool
    var body: some View {
        MotionLayer(running:true,framesPerSecond:18) { time in
            Canvas { g,bounds in
                guard let time else { return }
                let w = bounds.width, h = bounds.height
                let t = time.truncatingRemainder(dividingBy:120)
                g.blendMode = .screen
                if lake {
                    for i in 0..<18 {
                        let j = Double(i)
                        let x = w*(0.565+sin(93*j)*0.043)
                        let y = h*(0.616+Double((i*13)%19)*0.015)
                        let strength = pow(max(0,sin(t*(1.3+0.13*Double(i%5))+j*6.82)),3)
                        let rect = CGRect(x:x,y:y,width:(0.003+0.012*strength)*w,height:max(0.7,h*0.004))
                        g.fill(Path(roundedRect:rect,cornerRadius:1),with:.color(Color(red:1,green:0.89,blue:0.55).opacity(0.67*strength)))
                    }
                }
                for i in 0..<23 {
                    let j = Double(i)
                    let rise = (t/Double(9+i%9)+0.618*j).truncatingRemainder(dividingBy:1)
                    let x = (0.28+Double((i*7)%23)/33+0.012*sin(t*0.51+47*j))*w
                    let y = (0.86-0.65*rise)*h
                    let p = CGPoint(x:x,y:y)
                    let r = 0.6+0.35*Double(i%4)
                    let alpha = max(0,sin(.pi*rise))*(0.39+0.36*sin(t*1.25+j*1.6))
                    let glow = CGRect(x:x-4*r,y:y-4*r,width:8*r,height:8*r)
                    g.fill(Path(ellipseIn:glow),with:.radialGradient(Gradient(colors:[Enamel.gold.opacity(alpha*0.72),.clear]),center:p,startRadius:0,endRadius:4*r))
                    g.fill(Path(ellipseIn:glow.insetBy(dx:3.2*r,dy:3.2*r)),with:.color(Enamel.gold.opacity(alpha)))
                }
            }
        }
    }
}

struct ArchiveSummary: Equatable {
    let count: Int
    let duration: Int
    let marks: Int
    init(_ tapes: [TapeCard]) {
        count = tapes.count
        duration = tapes.reduce(0) { $0 + $1.length }
        marks = tapes.reduce(0) { $0 + $1.marks }
    }
    var tapes: String { count == 1 ? "1 tape" : "\(count) tapes" }
    var moments: String { marks == 1 ? "1 moment" : "\(marks) moments" }
}

struct ArchiveMasthead: View {
    @ObservedObject var model: ShelfModel
    @Environment(\.studio) private var studio
    @Binding var locations: Bool
    @Binding var showRemoved: Bool
    let height: CGFloat
    @Environment(\.readingStyle) private var style
    private var compact: Bool { height < 128 }
    private var detail: ArchiveSummary { model.summary }
    private func inventory(_ book: ArchiveSummary) -> some View {
        HStack(spacing:10) {
            if model.loading && book.count == 0 { Text("Opening the shelf…") }
            else if book.count == 0 { Text(model.index.removed.isEmpty ? "Ready for your first recording" : "No tapes on the shelf") }
            else {
                Text(book.tapes).fontWeight(.semibold)
                if book.duration > 0 {
                    Circle().frame(width:3,height:3).accessibilityHidden(true)
                    Text(Paper.length(book.duration)).monospacedDigit()
                        .accessibilityLabel(Spoken.time(book.duration) + " in recorded clips")
                }
                if book.marks > 0 {
                    Circle().frame(width:3,height:3).accessibilityHidden(true)
                    Image(systemName:"star.fill").foregroundStyle(Enamel.gold).imageScale(.small).accessibilityHidden(true)
                    Text(book.moments).padding(.leading,-5)
                }
            }
        }.font(style.label.weight(.medium)).lineLimit(1).foregroundStyle(Enamel.muted)
            .accessibilityElement(children:.combine)
    }

    private var add: some View {
        TapeMenu(name:"Add recordings or manage locations") {
            Button("Add Recording…") { model.importFolder(collection:false) }
            Button("Add Location…") { model.importFolder(collection:true) }
            if !model.index.removed.isEmpty {
                Button("Removed Tapes…") { showRemoved = true }
            }
            Button("Locations…") { locations = true }
            Button("Show Shelf Index") { model.revealIndex() }
            Divider()
            Button("Refresh") { model.refresh(fromDisk:model.notice != nil) }
                .keyboardShortcut("u",modifiers:[.command,.shift])
        } label: {
            HStack(spacing:6) {
                Image(systemName:"folder.badge.plus").accessibilityHidden(true)
                Text("Add")
                Image(systemName:"chevron.down").font(.caption.weight(.bold)).accessibilityHidden(true)
            }.font(style.label.weight(.semibold)).foregroundStyle(Enamel.type)
                .padding(.horizontal,10).frame(height:34)
                .background(Enamel.night.opacity(0.95),in:RoundedRectangle(cornerRadius:9))
                .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Enamel.muted.opacity(style.strong ? 1 : 0.48)))
                .accessibilityElement(children:.combine)
        }.disabled(model.fileBusy)
    }

    private var toolbar: some View {
        HStack(alignment:.center,spacing:8) {
            VStack(alignment:.leading,spacing:5) {
                Text("Archive").font(style.pageTitle)
                    .tracking(-0.45).foregroundStyle(Enamel.type).lineLimit(1).tapeHeading()
                inventory(detail)
            }
            Spacer(minLength:5)
            HStack(spacing:7) {
                if studio == nil {
                    Button { model.live() } label: {
                        HStack(spacing:6) {
                            Image(systemName:model.transferring ? "record.circle" : "viewfinder")
                            Text(model.transferring ? "Recording" : "Viewfinder")
                        }
                    }.buttonStyle(DeckButton(compact:compact))
                        .help("Show Viewfinder  ⌘1")
                }
                add
                if !model.index.tapes.isEmpty {
                    Button { model.capture(again:false) } label: {
                        HStack(spacing:6) { Image(systemName:"record.circle"); Text("New Tape…") }
                    }.buttonStyle(DeckButton(finish:.primary)).disabled(!model.canPlanRecording)
                     .help(model.canPlanRecording ? "Plan a new recording." :
                           model.screen.recordingBlocker ?? "Wait for the current task to finish.")
                }
            }
        }
    }

    var body: some View {
        let missing = model.results.allFoldersMissing
        VStack(alignment:.leading,spacing:height < 110 ? 3 : 9) {
            toolbar
            if missing {
                HStack(spacing:10) {
                    Label("Recording folders unavailable",systemImage:"questionmark.folder")
                        .font(style.label.weight(.semibold)).foregroundStyle(Enamel.gold)
                    Button("Refresh") { model.refresh(fromDisk:model.notice != nil) }
                        .buttonStyle(PaperKey(compact:true)).disabled(model.fileBusy)
                        .help("Reconnect the drive and check the saved folders again. Open a tape if its folder moved.")
                }
            }
        }
        .padding(.horizontal,Enamel.gutter)
        .padding(.top,missing && compact ? 6 : 18)
        .frame(maxWidth:.infinity,minHeight:height,maxHeight:height,alignment:.topLeading)
        .background {
            StudioScene(painting:.lake)
        }
    }
}
