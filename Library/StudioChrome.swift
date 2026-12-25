// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// The title and trailing tools have an opaque, predictable reading surface.
// Position the illustration's subject in the space between them.
struct StudioScene: View {
    let painting: ArchivePainting
    @Environment(\.readingStyle) private var style
    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let end = max(width * 0.58, width - (style.large ? 201 : 187))
            let start = end - width * 0.85
            Landscape(painting:painting,alignment:.init(x:0.68,y:painting == .lake ? 0.54 : 0.48))
                .frame(width:end-start,height:geo.size.height)
                .offset(x:start)
                .frame(width:width,alignment:.leading)
                .overlay(LinearGradient(stops:[
                    .init(color:Enamel.face,location:0),
                    .init(color:Enamel.face.opacity(style.strong ? 0.97 : 0.88),location:0.29),
                    .init(color:.clear,location:0.46),
                    .init(color:.clear,location:max(0.45,end/max(1,width)-0.115)),
                    .init(color:Enamel.face,location:end/max(1,width))
                ],startPoint:.leading,endPoint:.trailing))
                .overlay(LinearGradient(colors:[.clear,Enamel.face],startPoint:.init(x:0.5,y:0.67),endPoint:.bottom))
        }
        .background(Enamel.face).clipped().allowsHitTesting(false)
    }
}

struct ToolMenuLabel: View {
    var name: String? = nil
    var symbol: String? = nil
    var width: CGFloat? = nil
    @Environment(\.readingStyle) private var style
    var body: some View {
        HStack(spacing:6) {
            if let symbol { Image(systemName:symbol).accessibilityHidden(name != nil) }
            if let name { Text(name).lineLimit(1) }
            if width != nil { Spacer(minLength:0) }
            Image(systemName:"chevron.down").font(.caption.weight(.bold)).accessibilityHidden(true)
        }
        .foregroundStyle(Enamel.type)
        .font(style.label.weight(.medium))
        .padding(.horizontal,10)
        .frame(width:width,height:style.large ? 35 : 33)
        .background(Enamel.raised,in:RoundedRectangle(cornerRadius:Enamel.radius))
        .overlay(RoundedRectangle(cornerRadius:Enamel.radius).strokeBorder(style.edge,lineWidth:style.stroke))
        .contentShape(Rectangle())
        .accessibilityElement(children:.combine)
    }
}
