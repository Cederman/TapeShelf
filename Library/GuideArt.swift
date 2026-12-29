// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Show only the local opening. Edge locations vary by cassette maker.
// The pictures are passive, and the distinguishing detail is also written out.
struct ProtectDetail: View {
    let tape: TapeSize
    @Environment(\.readingStyle) private var style
    private var cover: Bool { tape == .video8 }
    private var explanation: String {
        switch tape {
        case .vhs: return "An open notch protects the tape. If the safety tab or tape covers the notch, the cassette can be recorded over."
        case .compact: return "Check the markings on your cassette. An open notch or an uncovered slider hole protects the tape."
        case .video8: return "On the Canon’s 8 mm cassette the red slider covers the hole at SAVE or ERASE OFF. An open hole allows recording."
        }
    }
    private var detail: some View {
        VStack(spacing:4) {
            ZStack {
                RoundedRectangle(cornerRadius:7).fill(Enamel.key)
                VStack(spacing:3) {
                    Rectangle().fill(.white.opacity(0.18)).frame(height:1)
                    HStack(spacing:3) {
                        ForEach(0..<4,id:\.self) { _ in
                            Capsule().fill(.white.opacity(0.22)).frame(width:1,height:14)
                        }
                        RoundedRectangle(cornerRadius:2).fill(.black)
                            .overlay(RoundedRectangle(cornerRadius:2).strokeBorder(Enamel.muted,lineWidth:1))
                            .overlay {
                                if cover {
                                    RoundedRectangle(cornerRadius:1).fill(Sleeve.red)
                                        .overlay {
                                            HStack(spacing:3) {
                                                ForEach(0..<3,id:\.self) { _ in
                                                    Capsule().fill(.white.opacity(0.7)).frame(width:1.6,height:10)
                                                }
                                            }
                                        }.padding(2)
                                }
                            }.frame(width:30,height:21)
                        if tape == .compact {
                            RoundedRectangle(cornerRadius:2).fill(Enamel.muted)
                                .overlay(Image(systemName:"line.3.horizontal").foregroundStyle(Enamel.night)
                                    .font(.system(size:11,weight:.heavy)).rotationEffect(.degrees(90)))
                                .frame(width:15,height:20)
                        }
                    }
                    Rectangle().fill(.black.opacity(0.28)).frame(height:2)
                }.padding(.horizontal,5)
            }.frame(width:84,height:44)
            Text(cover ? "Covered" : "Open").font(style.label.weight(.semibold))
        }.frame(width:86).accessibilityHidden(true)
    }
    var body: some View {
        HStack(alignment:.center,spacing:16) {
            detail
            VStack(alignment:.leading,spacing:5) {
                Text(tape.rawValue).font(style.title)
                Text(explanation).font(style.body).fixedSize(horizontal:false,vertical:true)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }
        .padding(12)
        .background(Paper.sheet,in:RoundedRectangle(cornerRadius:12))
        .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(style.edge.opacity(style.strong ? 1 : 0.35),lineWidth:style.stroke))
        .reading(tape.rawValue,explanation)
    }
}

// One socket per signal, traced by function and shape as well as color.
// The hand-me-down lead on the Canon has a red end carrying composite video.
struct CanonLeads: View {
    @Environment(\.readingStyle) private var style
    private func link(_ text: String, _ symbol: String, _ color: Color) -> some View {
        HStack(spacing:9) {
            port(color)
            Rectangle().fill(color).frame(height:2)
            Label(text,systemImage:symbol).font(style.label.bold()).fixedSize()
            Rectangle().fill(color).frame(height:2)
            port(color)
        }
    }
    private func port(_ color: Color) -> some View {
        Circle().fill(Enamel.muted)
            .overlay(Circle().fill(color).padding(2))
            .overlay(Circle().fill(.black).padding(7))
            .frame(width:22,height:22)
    }
    var body: some View {
        VStack(spacing:8) {
            HStack { Text("CANON  ·  OUT"); Spacer(); Text("CAPTURE  ·  IN") }
                .font(style.label.bold()).tracking(1.2).foregroundStyle(Enamel.muted)
            link("Composite video","video.fill",.yellow)
            link("Mono audio","speaker.wave.1.fill",.white)
        }
        .foregroundStyle(Enamel.type)
        .padding(14).background(Enamel.key,in:RoundedRectangle(cornerRadius:12))
        .reading("Canon to capture device","Yellow carries composite video. White carries mono sound.")
    }
}

struct KeyReference: View {
    @Environment(\.readingStyle) private var style
    private func group(_ title: String, _ items: [(String,String,String)]) -> some View {
        VStack(alignment:.leading,spacing:7) {
            Text(title).font(Paper.title(style.large ? 21 : 18)).tapeHeading()
            ForEach(items,id:\.0) { key,words,detail in
                HStack(spacing:8) {
                    Text(detail).font(style.body).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Text(key).font(style.code.bold()).fixedSize().padding(.horizontal,8).padding(.vertical,4)
                        .background(Paper.sheet,in:RoundedRectangle(cornerRadius:5))
                        .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(style.edge,lineWidth:style.stroke))
                }.reading(detail,words)
            }
        }
        .padding(.bottom,5)
    }
    var body: some View {
        group("Windows",[
            ("⌘1","Command 1","Show the viewfinder"),
            ("⌘2","Command 2","Open Archive"),
            ("⌘3","Command 3","Show the guide"),
            ("⌘H","Command H","Hide Tape Shelf"),
            ("⌘M","Command M","Minimize the window"),
            ("⌥⌘T","Option Command T","Toggle Larger Text"),
            ("⌃⌘F","Control Command F","Toggle full screen"),
            ("⇧⌘P","Shift Command P","Pin full-screen controls")
        ])
        group("Viewfinder",[
            ("⌘R","Command R","Start recording immediately"),
            ("⇧⌘R","Shift Command R","Plan storage and options"),
            ("Space","Space","Pause or play Replay during recording"),
            ("←  →","Left or Right arrow","Step one frame in Replay"),
            ("⇧⌘M","Shift Command M","Mark the picture you’re watching"),
            ("⇧⌘K","Shift Command K","Keep recording during countdown"),
            ("⇧⌘↩","Shift Command Return","Ask to finish recording"),
            ("⌘O","Command O","Open a capture"),
            ("⇧⌘L","Shift Command L","Listen or mute on the Mac"),
            ("⇧⌘S","Shift Command S","Save the current picture"),
            ("⇧⌘A","Shift Command A","Live or Replay AirPlay options"),
            ("⌘D","Command D","Show or hide diagnostics"),
            ("⇧⌘H","Shift Command H","Signal history")
        ])
        group("Archive",[
            ("⌘F","Command F","Search titles and moments"),
            ("⇧⌘U","Shift Command U","Refresh the archive"),
            ("↓","Down arrow","Move from search to the first match"),
            ("← ↑ ↓ →","Arrow keys","Select a tape"),
            ("↩","Return","Open the selected tape"),
            ("⌥⌘1–3","Option Command 1, 2 or 3","Shelf, Sleeves or Catalog"),
            ("⌘I","Command I","Edit the open tape’s label"),
            ("Esc","Escape","Return to the selected tape")
        ])
        group("Tape review",[
            ("⌥⌘1–3","Option Command 1, 2 or 3","Tape, Smart Trim or Chapters"),
            ("Z","Z","Zoom to the playhead or show the full tape"),
            ("⌘B","Command B","Split at the playhead"),
            ("Q  W","Q or W","Trim the start or end to this frame"),
            ("Tab  ⇧Tab","Tab or Shift Tab","Next or previous chapter title"),
            ("⌘Z  ⇧⌘Z","Command Z or Shift Command Z","Undo or redo an edit"),
            ("⌘E","Command E","Choose an MP4 or full MKV export"),
            ("Space","Space","Play or pause"),
            ("J  K  L","J, K, L","Back 5 seconds, pause, forward 5 seconds"),
            ("←  →","Left or Right arrow","Step one frame"),
            ("⌥⌘←  ⌥⌘→","Option Command Left or Right arrow","Previous or next item in the active tool"),
            ("I  O","I or O","Set In or Out for an excerpt"),
            ("⇧⌘M","Shift Command M","Add a bookmark"),
            ("⇧⌘S","Shift Command S","Save a still"),
            ("⇧⌘A","Shift Command A","Open AirPlay options")
        ])
    }
}
