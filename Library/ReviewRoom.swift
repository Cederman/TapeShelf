// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Only appears in the absence of a playable copy. This scene must never
// obscure actual media or stand in for a frame of the recording.
struct ReviewRoom: View {
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let message: String?
    let height: CGFloat
    let makeCopy: () -> Void
    @Environment(\.readingStyle) private var style
    private var compact: Bool { height < 240 }
    private var job: ReviewJob? {
        model.exportClips.contains(clip.id) ? model.screen.exportJob : nil
    }
    private var state: TakeState { model.entries[clip.id]?.state ?? .missing }
    private var heading: String {
        if job != nil { return "Making your movie" }
        switch state {
        case .missing: return "Locate the recording"
        case .changed: return "Find this recording"
        case .unfinished,.incomplete: return "Recover this clip"
        case .busy: return "Saving this clip"
        case .review,.ready: return message == nil ? "Watch this tape" : "Check the viewing copy"
        }
    }
    private var detail: String {
        if job != nil { return "Follow the three stages above. You can browse while the Mac works." }
        switch state {
        case .missing: return "Connect the drive and choose Refresh. If you moved the recording, choose Locate Folder."
        case .changed: return "Choose the original folder containing Capture.json."
        case .unfinished,.incomplete: return "Open the recovery tools or locate a complete recording."
        case .busy: return "Refresh the archive when the file checks finish."
        case .review,.ready: return message ?? (compact ? "Create a viewing copy to play, scrub and save stills." : "Make a full viewing copy to play, scrub and save stills. Your original stays intact.")
        }
    }

    @ViewBuilder private var actions: some View {
        switch state {
        case .missing,.changed:
            if state == .missing {
                Button("Refresh") { model.refresh() }
            }
            Button("Locate Folder…") { model.locate(clip) }
        case .unfinished,.incomplete:
            Button("Open in Viewfinder") { model.restore(clip) }
            Button("Locate Folder…") { model.locate(clip) }.buttonStyle(DeckButton(compact:true))
        case .busy: EmptyView()
        case .review,.ready:
            if job == nil {
                Button(action:makeCopy) {
                    Label(message == nil ? "Make Viewing Copy…" : "Make New Copy…",systemImage:"play.fill")
                }
                .help("Make a complete 50p MP4 from the saved master files")
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let narrow = w < 500 || style.large && w < 570
            ZStack(alignment:.leading) {
                Landscape(painting:.room,alignment:.init(x:0.35,y:0.44),animate:false,export:job)
                LinearGradient(stops:[
                    .init(color:Enamel.night.opacity(0.94),location:0),
                    .init(color:Enamel.night.opacity(0.82),location:narrow ? 0.47 : 0.33),
                    .init(color:Enamel.night.opacity(0.05),location:narrow ? 0.78 : 0.56)
                ],startPoint:.leading,endPoint:.trailing)
                ScrollView {
                    VStack(alignment:.leading,spacing:compact ? 8 : 13) {
                        Text(heading).font(Paper.title(compact ? 18 : style.large ? 25 : 23)).tapeHeading()
                        Text(detail).font(compact ? style.label : style.body).lineSpacing(2)
                            .foregroundStyle(Enamel.type.opacity(0.92)).fixedSize(horizontal:false,vertical:true)
                        VStack(alignment:.leading,spacing:7) { actions }
                            .buttonStyle(DeckButton(finish:.primary,compact:compact))
                            .disabled(model.fileBusy)
                    }
                    .frame(maxWidth:.infinity,minHeight:height - (compact ? 24 : 38),alignment:.leading)
                    .padding(.vertical,compact ? 12 : 19)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width:max(200,min(narrow ? w * 0.58 : w * 0.45,320)))
                .padding(.leading,compact ? 16 : 24)
            }
        }
        .foregroundStyle(Enamel.type)
    }
}

struct TelevisionProgress: View {
    let job: ReviewJob
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        TimelineView(.periodic(from:.now,by:0.4)) { _ in
            let value = job.progress
            Canvas { graphics,size in
                for i in 0..<3 {
                    let x = size.width*0.585
                    let y = size.height*(0.388 + Double(i)*0.03)
                    let w = size.width*0.146, h = size.height*0.016
                    let track = CGRect(x:x,y:y,width:w,height:h)
                    graphics.fill(Path(roundedRect:track,cornerRadius:h*0.3),with:.color(.black.opacity(0.5)))
                    let fill = value.fill(i+1)
                    if fill > 0 {
                        let ink = Enamel.stripe[i]
                        let p = Path(roundedRect:CGRect(x:x,y:y,width:w*fill,height:h),cornerRadius:h*0.3)
                        graphics.fill(p,with:.color(ink))
                        if !reduced {
                            graphics.addFilter(.blur(radius:h))
                            graphics.fill(p,with:.color(ink.opacity(0.42)))
                        }
                    }
                }
            }
        }.accessibilityHidden(true)
    }
}
