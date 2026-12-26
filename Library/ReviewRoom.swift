// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Status for an export or an unavailable recording. Keep the illustration
// separate from the picture shown during playback.
struct ReviewRoom: View {
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let message: String?
    let height: CGFloat
    let job: ReviewJob?
    var picture = false
    @State private var power: TubeTransition?
    @Environment(\.studio) private var studio
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.readingStyle) private var style
    private var compact: Bool { height < 240 }
    private var state: TakeState { model.entry(for:clip)?.state ?? .missing }
    private var heading: String {
        switch state {
        case .missing: return "Locate the recording"
        case .changed: return "Find this recording"
        case .unfinished,.incomplete: return "Recover this clip"
        case .busy: return "Saving this clip"
        case .review,.ready: return "Check the recording"
        }
    }
    private var detail: String {
        switch state {
        case .missing: return model.alternate != nil ? "Choose the folder with this project and its original files." :
            "Connect the drive and choose Refresh. If you moved the recording, choose Locate Recording."
        case .changed: return "Choose the recording folder containing the matching originals."
        case .unfinished,.incomplete: return "Open the recovery tools or locate a complete recording folder."
        case .busy: return "Refresh Archive once the file checks finish."
        case .review,.ready: return message ?? "Connect the drive with the original files and try again."
        }
    }

    @ViewBuilder private var actions: some View {
        switch state {
        case .missing,.changed:
            if state == .missing && model.alternate == nil {
                Button("Refresh") { model.refresh() }
            }
            Button("Locate Recording…") { model.locate(clip) }
        case .unfinished,.incomplete:
            Button("Open in Viewfinder") { model.restore(clip) }
            Button("Locate Recording…") { model.locate(clip) }.buttonStyle(DeckButton(compact:true))
        case .busy: EmptyView()
        case .review,.ready:
            Button("Try Again") { model.refresh() }
            Button("Locate Recording…") { model.locate(clip) }
        }
    }

    var body: some View {
        let source = TubeSource(recording:clip.id,job:job,picture:picture,reduced:reduced)
        ZStack {
            // Keep the change observer mounted while the player owns the picture.
            Color.clear.allowsHitTesting(false)
            if !picture {
                if let job {
                    ExportTimeline(job:job) { value,_ in room(value) }
                } else { room(nil) }
            }
        }
        .onChange(of:source) { old,new in
            power = TubeTransition.change(from:old,to:new,during:power,at:Date.timeIntervalSinceReferenceDate)
            if let power, studio?.page == .archive, !model.player.running, !model.player.auditioning {
                model.screen.tubeSound.play(power.closing == nil ? .start : .stop,screen:model.screen)
            } else { model.screen.tubeSound.silence() }
        }
        .onDisappear { model.screen.tubeSound.silence() }
        .task(id:power?.start) {
            guard let power else { return }
            try? await Task.sleep(for:.seconds(power.duration))
            if !Task.isCancelled, self.power == power { self.power = nil }
        }
    }

    private func room(_ progress: MovieProgress?) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let narrow = w < 500 || style.large && w < 570
            let tall = height > w
            let caption = tall ? height - ReviewBackdrop.artHeight(geo.size)*0.78 : height
            let inset: CGFloat = compact ? 16 : 24
            let column = progress == nil ? max(200,w*(narrow ? 0.58 : 0.45)) : w*0.55-inset
            let width = tall ? w - 2*inset : min(column,320)
            ZStack(alignment:.topLeading) {
                ReviewBackdrop(progress:progress,transition:power)
                if !tall {
                    LinearGradient(stops:[
                        .init(color:Enamel.night.opacity(0.94),location:0),
                        .init(color:Enamel.night.opacity(0.82),location:narrow ? 0.47 : 0.33),
                        .init(color:Enamel.night.opacity(0.05),location:narrow && progress == nil ? 0.78 : 0.58)
                    ],startPoint:.leading,endPoint:.trailing)
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:compact ? 8 : 13) {
                        if let progress {
                            ExportLegend(value:progress,compact:compact || caption < 190 || width < 220)
                        } else {
                            Text(heading).font(Paper.title(compact ? 18 : style.large ? 25 : 23)).tapeHeading()
                            Text(detail).font(compact ? style.label : style.body).lineSpacing(2)
                                .foregroundStyle(Enamel.type.opacity(0.92)).fixedSize(horizontal:false,vertical:true)
                            VStack(alignment:.leading,spacing:7) { actions }
                                .buttonStyle(DeckButton(finish:.primary,compact:compact))
                                .disabled(model.fileBusy)
                        }
                    }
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

// The same reading drives the three colours and their labels. The
// window's ExportMeter already announces the current operation and amount.
private struct ExportLegend: View {
    let value: MovieProgress
    let compact: Bool
    @Environment(\.readingStyle) private var style

    var body: some View {
        let steps = value.lossless ? ["Prepare","Copy tracks","Verify MKV"] :
            ["Make MP4","Check playback","Verify originals"]
        let format = value.lossless ? "MKV" : "MP4"
        let title = value.stage == .published ? format + " ready" : "Exporting " + format
        Text(value.cancelling ? "Cancelling…" : title)
            .font(Paper.title(compact ? 18 : style.large ? 25 : 23)).tapeHeading()
        VStack(alignment:.leading,spacing:compact ? 5 : 8) {
            ForEach(steps.indices,id:\.self) { i in
                let finished = value.pass > i+1 || value.stage == .published
                let active = value.pass == i+1 && !finished
                let ink = Enamel.stripe[i]
                HStack(spacing:7) {
                    Image(systemName:finished ? "checkmark.circle.fill" : active ? "circle.inset.filled" : "circle")
                        .foregroundStyle(ink).frame(width:16)
                    Text(steps[i]).fontWeight(active ? .semibold : .regular)
                        .foregroundStyle(active ? Enamel.type : Enamel.muted)
                    if active && value.total > 0 && !value.cancelling {
                        Text("\(Int(value.fraction*100))%").monospacedDigit().foregroundStyle(Enamel.type)
                    }
                }
            }
        }
        .font(compact ? style.label : style.body)
        .fixedSize(horizontal:false,vertical:true)
        .accessibilityHidden(true)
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
