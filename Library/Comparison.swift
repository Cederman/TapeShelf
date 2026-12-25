// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct Comparison: Equatable {
    let title: String
    let before: Int
    let after: Int
}

extension ReviewDesk {
    func comparison(for clip: TakeLink) -> Comparison? {
        switch page {
        case .notes: return nil
        case .gaps:
            guard let gap = selectedGap(gaps(clip.edits)) else { return nil }
            let cut = gap.omission?.cut ?? gap.candidate.flatMap { TapeEdits.interval($0,duration:clip.duration) }
            let start = cut?.startMS ?? gap.start
            let end = cut?.endMS ?? gap.end
            return Comparison(title:gap.omission == nil ? "Either side of this section" : "Either side of the cut",
                              before:start == 0 ? -1 : max(0,start-1_500),
                              after:end >= clip.duration ? clip.duration : min(clip.duration-1,end+1_500))
        case .chapters:
            guard let chapter = selectedChapter(chapters(clip.edits)) else { return nil }
            let t = chapter.atMS
            return Comparison(title:"Chapter transition",
                              before:t == 0 ? -1 : max(0,t-2_000),
                              after:min(clip.duration-1,t+2_000))
        }
    }
}

// Show actual frames from the original while no viewing copy is available.
// The illustration in ReviewRoom must never be confused with evidence.
struct ComparisonStage: View {
    @ObservedObject var desk: ReviewDesk
    @ObservedObject var model: ShelfModel
    let clip: TakeLink
    let pair: Comparison
    let makeCopy: () -> Void
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geo in
            let tight = geo.size.width < 525 || geo.size.height < 330
            let inset: CGFloat = tight ? 10 : 18
            let w = geo.size.width - 2*inset
            let h = min((w-10)*0.375,max(54,geo.size.height-(tight ? 121 : 166)))
            VStack(alignment:.leading,spacing:tight ? 8 : 13) {
                HStack(spacing:8) {
                    Inlay(height:tight ? 12 : 16)
                    Text(pair.title).font(tight ? style.title : Paper.title(20)).tapeHeading()
                        .lineLimit(1).minimumScaleFactor(0.9)
                }
                EvidencePair(desk:desk,model:model,clip:clip,before:pair.before,after:pair.after,compact:tight,displayHeight:h)
                HStack(spacing:8) {
                    caption(pair.before,"Before")
                    caption(pair.after,"After")
                }
                Divider()
                HStack(spacing:8) {
                    if !tight {
                        Text(desk.page == .chapters ? "Select Preview to hear the chapter break." : "Make a full viewing copy to hear both sides of the transition.")
                            .foregroundStyle(Enamel.muted).font(style.label).fixedSize(horizontal:false,vertical:true)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }
                    Button(action:makeCopy) {
                        Label("Make Viewing Copy…",systemImage:"play.fill")
                    }
                    .buttonStyle(DeckButton(compact:true)).disabled(model.fileBusy || desk.fixture)
                    .help("Make a full MP4 to play or scrub through these edits with sound.")
                }
            }
            .padding(.horizontal,inset)
            .frame(width:geo.size.width,height:geo.size.height,alignment:.center)
            .background(LinearGradient(colors:[Enamel.light,Enamel.night],startPoint:.topLeading,endPoint:.bottomTrailing))
            .animation(reduced ? nil : TapeMotion.hover,value:pair)
        }
    }

    private func caption(_ t: Int,_ name: String) -> some View {
        HStack(spacing:6) {
            if (0..<clip.duration).contains(t) {
                Text(name).font(style.label.weight(.semibold))
                Text(Paper.clock(t,precise:true)).font(style.code).foregroundStyle(Enamel.muted)
            } else {
                Text(t < 0 ? "Start of recording" : "End of recording").font(style.label)
            }
        }.lineLimit(1).frame(maxWidth:.infinity,alignment:.leading).accessibilityHidden(true)
    }
}
