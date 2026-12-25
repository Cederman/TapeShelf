// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Draw the exposed NV-M5 transport and its sliding cover as a single passive
// diagram. Only the two relevant hardware keys have callouts.
struct PanasonicControls: View {
    @Environment(\.readingStyle) private var style
    var body: some View {
        HStack(spacing:18) {
            Canvas { g,b in
                let s = min(b.width/300,b.height/120)
                g.translateBy(x:(b.width-300*s)/2,y:(b.height-120*s)/2)
                g.scaleBy(x:s,y:s)
                func rect(_ x: Double,_ y: Double,_ w: Double,_ h: Double,_ r: Double = 3) -> Path {
                    Path(roundedRect:.init(x:x,y:y,width:w,height:h),cornerRadius:r)
                }
                func text(_ t: String,x: Double,y: Double,ink: Color = Enamel.muted) {
                    g.draw(Text(t).font(.system(size:10.5,weight:.semibold,design:.monospaced))
                        .foregroundColor(ink),at:CGPoint(x:x,y:y))
                }
                func stroke(_ p: Path,_ ink: Color = Enamel.muted,_ width: Double = 1) {
                    g.stroke(p,with:.color(ink),lineWidth:width)
                }
                stroke(rect(4,3,226,114,10),Enamel.rim,2)
                stroke(rect(10,8,212,33,4))
                text("VTR PLAY/REC",x:92,y:19,ink:Enamel.type)
                text("CAMERA REC",x:92,y:31)
                for y in [20,24,28] { stroke(rect(169,Double(y),39,0.5),Enamel.rim) }
                for (i,word) in ["REC","DUB"].enumerated() {
                    let y = Double(58+34*i)
                    stroke(Path(ellipseIn:.init(x:20,y:y,width:12,height:12)))
                    text(word,x:26,y:y-8)
                }
                let keys: [(Double,Double,Double,String)] = [(50,57,51,"REW"),(109,57,48,"▶ PLAY"),
                                                              (165,57,48,"FF"),(50,90,107,"■ STOP"),(165,90,48,"PAUSE")]
                for (x,y,w,name) in keys {
                    let accent = name.contains("PLAY") ? Enamel.mint : name.contains("STOP") ? Enamel.gold : nil
                    stroke(rect(x,y,w,17),accent ?? Enamel.rim,accent == nil ? 1 : 1.65)
                    text(name,x:x+w/2,y:y+8.5,ink:accent ?? Enamel.muted)
                    if let accent {
                        var callout = Path()
                        callout.move(to:.init(x:x+w/2,y:y-2))
                        callout.addLine(to:.init(x:x+w/2,y:y-7))
                        callout.addLine(to:.init(x:256,y:y-7))
                        stroke(callout,accent,1.3)
                        g.fill(Path(ellipseIn:.init(x:252,y:y-10,width:6,height:6)),with:.color(accent))
                        text(y < 75 ? "A" : "B",x:269,y:y-7,ink:accent)
                    }
                }
            }
            .frame(width:style.large ? 300 : 282,height:style.large ? 120 : 113)
            .allowsHitTesting(false)
            VStack(alignment:.leading,spacing:9) {
                Text("On the Panasonic NV-M5").font(style.title)
                Text("A    PLAY starts the tape.").foregroundStyle(Enamel.mint)
                Text("B    STOP is the long key below.").foregroundStyle(Enamel.gold)
            }.font(style.label.weight(.medium)).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
        }
        .padding(.horizontal,15).padding(.vertical,9)
        .background(Enamel.night,in:RoundedRectangle(cornerRadius:12))
    }
}
