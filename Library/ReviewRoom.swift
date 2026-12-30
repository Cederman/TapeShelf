// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Help the user find or recover an unavailable recording.
struct ReviewRoom: View {
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let message: String?
    let height: CGFloat
    let editingRange: Bool
    var remove: ((TapeCard) -> Void)? = nil
    @Environment(\.readingStyle) private var style
    private var compact: Bool {
        height < 240 || (height < 330 && state == .missing && model.alternate == nil)
    }
    private var state: TakeState { model.entry(for:clip)?.state ?? .missing }
    private var singleMovie: Bool { model.entry(for:clip)?.session?.master != nil }
    private var heading: String {
        switch state {
        case .missing: return "Locate the recording"
        case .changed: return "Find this recording"
        case .unfinished,.incomplete: return singleMovie ? "Locate the complete recording" : "Recover this clip"
        case .busy: return "Saving this clip"
        case .review,.ready: return "Check the recording"
        }
    }
    private var detail: String {
        if editingRange && state == .missing && model.alternate == nil {
            return "Reconnect the drive and refresh. To locate another folder, cancel the range first."
        }
        switch state {
        case .missing: return model.alternate != nil ? "Choose the folder with this project and its original files." :
            "Reconnect the drive and refresh, or choose the folder you moved."
        case .changed: return "Choose the recording folder containing the matching originals."
        case .unfinished,.incomplete:
            if singleMovie { return "The recording MKV or its indexes are incomplete. Locate a backup of the whole recording folder." }
            if model.screen.previewBundle { return "Use Tape Shelf to recover this recording or locate a complete folder." }
            if model.screen.camera != nil { return "Choose Elgato Video Capture in Viewfinder to open recovery tools, or locate a complete folder." }
            return "Open the recovery tools or locate a complete recording folder."
        case .busy: return "Refresh Archive once the file checks finish."
        case .review,.ready: return message ?? "Connect the drive with the original files and try again."
        }
    }

    @ViewBuilder private var actions: some View {
        switch state {
        case .missing,.changed:
            if state == .missing && model.alternate == nil {
                Button("Refresh") { model.refresh() }.buttonStyle(DeckButton(finish:.glass,compact:compact))
            }
            Button("Locate Recording…") { model.locate(clip) }.disabled(editingRange)
            if let tape = model.current, model.alternate == nil, let remove {
                Button("Remove from Archive…") { remove(tape) }
                    .buttonStyle(DeckButton(finish:.glass,compact:compact))
                    .disabled(!model.canRemove(tape))
                    .help("Remove the entire tape from Archive. Its recording files stay on disk.")
            }
        case .unfinished,.incomplete:
            if !singleMovie && model.screen.camera == nil {
                Button("Open in Viewfinder") { model.restore(clip) }.disabled(editingRange)
            }
            Button("Locate Recording…") { model.locate(clip) }.buttonStyle(DeckButton(compact:true)).disabled(editingRange)
        case .busy: EmptyView()
        case .review,.ready:
            Button("Try Again") { model.refresh() }
            Button("Locate Recording…") { model.locate(clip) }.disabled(editingRange)
        }
    }

    private var explanation: some View {
        Text(detail).font(compact ? style.label : style.body).lineSpacing(2)
            .foregroundStyle(Enamel.type.opacity(0.92)).fixedSize(horizontal:false,vertical:true)
    }

    var body: some View {
        RoomCaption(progress:nil,transition:nil,preferCompact:compact) {
            Text(heading).font(Paper.title(compact ? 18 : style.large ? 25 : 23)).tapeHeading()
            let buttonsFirst = compact && (state == .missing || state == .changed)
            if !buttonsFirst { explanation }
            VStack(alignment:.leading,spacing:7) { actions }
                .buttonStyle(DeckButton(finish:.primary,compact:compact))
                .disabled(model.fileBusy)
            if buttonsFirst { explanation }
            if state == .missing && model.alternate == nil {
                VStack(alignment:.leading,spacing:2) {
                    Text("Last location").font(style.note.weight(.medium)).foregroundStyle(Enamel.gold)
                    Text(clip.savedFolderPath).font(style.note).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                }
            }
        }
    }
}

struct RoomCaption<Content: View>: View {
    let progress: MovieProgress?
    let transition: TubeTransition?
    var preferCompact = false
    @ViewBuilder let content: () -> Content
    @Environment(\.readingStyle) private var style

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let compact = preferCompact || h < 240
            let narrow = w < 500 || style.large && w < 570
            let tall = h > w
            let caption = tall ? h - ReviewBackdrop.artHeight(geo.size)*0.78 : h
            let inset: CGFloat = compact ? 16 : min(64,max(24,w*0.05))
            let column = max(174,w*(narrow ? 0.58 : 0.5)-inset)
            let width = tall ? w - 2*inset : min(column,410)
            ZStack(alignment:.topLeading) {
                ReviewBackdrop(progress:progress,transition:transition)
                if !tall {
                    LinearGradient(stops:[
                        .init(color:Enamel.night.opacity(0.96),location:0),
                        .init(color:Enamel.night.opacity(0.84),location:narrow ? 0.45 : 0.40),
                        .init(color:Enamel.night.opacity(0.57),location:narrow ? 0.54 : 0.50),
                        .init(color:.clear,location:narrow ? 0.72 : 0.58)
                    ],startPoint:.leading,endPoint:.trailing)
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:compact ? 8 : 15) { content() }
                        .frame(maxWidth:.infinity,minHeight:max(0,caption - (compact ? 24 : 38)),alignment:.leading)
                        .padding(.vertical,compact ? 12 : 19)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width:max(0,width),height:caption)
                .padding(.leading,inset)
            }
        }
        .foregroundStyle(Enamel.type)
    }
}

// With the chapter inspector open the picture can be taller than wide.
// Put the caption above the set before the screen would crop off the right.
struct ReviewBackdrop: View {
    let progress: MovieProgress?
    var transition: TubeTransition?

    static func artHeight(_ size: CGSize) -> CGFloat {
        size.height > size.width ? min(size.width,size.height*0.72) : size.height
    }

    var body: some View {
        GeometryReader { geo in
            let tall = geo.size.height > geo.size.width
            let anchor = UnitPoint(x:tall ? 1 : 0.45,y:0.44)
            let meter = progress ?? transition?.closing
            Landscape(painting:.room,alignment:anchor,animate:false,tube:meter.map(TubeChannel.meter),transition:transition)
                .overlay {
                    if tall {
                        LinearGradient(stops:[.init(color:Enamel.night,location:0),
                                              .init(color:.clear,location:0.32)],
                                       startPoint:.top,endPoint:.bottom)
                    }
                }
                .frame(height:Self.artHeight(geo.size))
                .frame(maxHeight:.infinity,alignment:.bottom)
        }
        .background(Enamel.night)
    }
}
