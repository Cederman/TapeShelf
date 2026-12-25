// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// Local reference for the hardware checked on this Mac. The two illustrations
// reflect the user's VW-AM5E output panel and the NV-M5 transport photograph.
// They are labels, never remote controls.
struct TapeGuide: View {
    enum Page: String, CaseIterable {
        case connect = "Connect", play = "Play", protect = "Protect", save = "Record"
        case watch = "Watch", review = "Review", keys = "Keys"
        var player: Bool { self == .connect || self == .play || self == .save }
    }
    enum Device: String, CaseIterable {
        case panasonic = "Panasonic NV-M5"
        case canon = "Canon UC200"
    }
    @Environment(\.studio) private var studio
    @State var page = Page.play
    @State var device = Device.panasonic
    @Environment(\.readingStyle) private var style
    private var canon: Bool { device == .canon }
    private var player: String { canon ? "Canon camera" : "Panasonic camera" }
    private func step(_ n: Int, _ device: String, _ detail: String) -> some View {
        HStack(alignment:.top,spacing:12) {
            Text(String(n)).font(.headline.monospacedDigit()).foregroundStyle(Enamel.night)
                .frame(width:24,height:24).background(Sleeve.teal,in:Circle())
            VStack(alignment:.leading,spacing:4) {
                Text(device).font(style.title)
                Text(detail).font(style.body).foregroundStyle(Enamel.muted).lineSpacing(2).fixedSize(horizontal:false,vertical:true)
            }
        }.reading("Step \(n). \(device)",detail).frame(maxWidth:.infinity,alignment:.leading)
    }
    private var transport: some View {
        PanasonicControls()
            .reading("Panasonic camera controls","Slide the cover to expose VTR PLAY/REC. Play is between rewind and fast forward. The long Stop button is below Play.")
    }
    private var outputs: some View {
        HStack(spacing:24) {
            VStack(alignment:.leading,spacing:6) {
                ForEach([true,false],id:\.self) { video in
                    HStack(spacing:12) {
                        ZStack {
                            Circle().fill(.gray).stroke(.white.opacity(0.6))
                            Circle().fill(video ? .yellow : .white).padding(4)
                            Circle().fill(.black).padding(9)
                        }.frame(width:28,height:28)
                        Text(video ? "VIDEO  OUT" : "AUDIO  OUT").font(.headline.monospaced())
                    }
                }
            }.foregroundStyle(.white).padding(14).background(Paper.charcoal,in:RoundedRectangle(cornerRadius:9))
            VStack(alignment:.leading,spacing:10) {
                Text("Black VW-AM5E box").font(style.title)
                Text("Yellow → upper silver adapter\nWhite → lower audio socket\nLeave the red plug free.").lineSpacing(4)
            }
        }.padding(12).frame(maxWidth:.infinity).background(Paper.recess,in:RoundedRectangle(cornerRadius:12))
            .reading("Black Panasonic box","Yellow goes into the upper video adapter, white into the lower audio socket. Leave red disconnected.")
    }
    @ViewBuilder private var topic: some View {
        switch page {
        case .connect:
            if canon {
                CanonLeads()
                step(1,"Canon and capture device","With power off, trace each lead from socket to socket. The plug on the video cable may be red. Follow the yellow sockets at both ends. Leave the red audio input free.")
                step(2,player,"Set OPERATE to PLAY. Look for the green playback light. The SP/LP recording setting can stay as it is.")
            } else {
                outputs
                step(1,"Capture device and Panasonic box","With the player and box off, connect the two leads as shown. Keep the camera’s own adapter cable attached. This setup bypasses SCART.")
                step(2,"Black VW-AM5E box","Set POWER below the outputs to ON. At the end with the red light, slide both switches right to OPERATE and VTR.")
                step(3,player,"Keep the handle on top. Turn on OPERATE beside TRACKING. Slide the cover to expose VTR PLAY/REC. Set EDIT to OFF and centre TRACKING at FIX.")
            }
            step(canon ? 3 : 4,"Mac · ⌘1","Choose Composite for the yellow socket. Find PAL Input checks the current socket first. A menu or live picture can confirm a connection even when a cassette cannot play.")
        case .play:
            if !canon { transport }
            step(1,canon ? "8 mm cassette" : "VHS cassette","Use the cassette label. A sleeve and counter cannot tell you where a recording starts. Set aside any tape with visible mould, an uneven wind or a loose loop.")
            if canon {
                step(2,player,"Set OPERATE to PLAY. With the green light on, press ▶ PLAY once. Use ■ STOP to finish the check.")
                step(3,"Mac · ⌘1","Choose Composite and Listen · Mono. The camera can show black while stopped. Look for a moving picture and sound on the left during normal playback.")
                step(4,"When searching","Scanning can mute sound and interrupt picture sync. Return to normal PLAY before changing any Mac settings.")
            } else {
                step(2,player,"For a short check, use PLAY. Avoid REC and AUDIO DUB. The long STOP button ends playback. Stop before rewinding and only rewind a cassette in good condition.")
                step(3,"Mac · ⌘1","Look for a moving picture. Listen · Mono monitors the white plug. The camera can show its lens while stopped. Blue or snow alone cannot prove a tape is blank.")
                step(4,"If playback fails","Stop the camera. Check the socket and tape position. This Panasonic is SP only. For suspected LP, set the cassette aside for a known working PAL SP/LP deck.")
            }
            step(5,"Possible end of recording","After moving video with sound, 15 seconds of idle blue with low, steady audio can flag a blank section. At 45 seconds the app suggests a possible end. An ejection or lost signal can look similar. More scenes may follow.")
        case .protect:
            Text("How to spot a protected cassette").font(Paper.title(style.large ? 23 : 21)).tapeHeading()
            Text("Inspect the edge of a loose tape. The drawings show the opening enlarged. Leave tabs and switches alone.").fixedSize(horizontal:false,vertical:true)
            ForEach(TapeSize.allCases,id:\.self) { format in ProtectDetail(tape:format) }
            Label("Use PLAY on the camera. Only press Record on the Mac. The two devices operate independently.",systemImage:"lock.fill")
                .font(style.body.weight(.semibold)).foregroundStyle(Sleeve.teal).fixedSize(horizontal:false,vertical:true)
        case .keys:
            KeyReference()
        case .save:
            if canon {
                step(1,player,"Check the cassette’s SAVE marking. Finish scanning and press STOP. Keep OPERATE in PLAY.")
                step(2,"Mac · Composite","Check a short section for natural colour and clear mono sound on the left. Keep the settings that worked with this camera. Make adjustments before saving.")
            } else {
                step(1,player,"Check write protection. For a clean picture, hide the counter with MEMORY/DISPLAY. From plain digits press twice. From M press once. Leave RESET alone.")
                step(2,"Mac · Composite","Compare bright and dark scenes. If the picture leans or whites lose detail, try Use Panasonic Comparison in the Composite menu. It applies Test timing and contrast 112. Adjust before saving.")
            }
            step(3,"Plan storage · ⇧⌘R","Choose a local folder and how much space to keep free. Plan for estimates the size. Limit sets a timer. Starting on playback can miss quiet scenes.")
            step(4,"Record · ⌘R","Record starts immediately. Press PLAY on the camera if stopped. Add a bookmark with ⇧⌘M. Click the disk readout for size per minute and time remaining.")
            step(5,"Pause and resume","Pause on the Mac and stop the player separately. Resume joins the next section. Use Smart Trim to check repeats or a gap.")
            step(6,"Stop · ⇧⌘Return","Choose Stop, then Finish Recording. Stop the player separately. Keep the disk connected during checks. Name the recording afterward.")
            step(7,"If USB disconnects","Stop the camera. Check the restored viewfinder before Resume. Automatic resume is optional for this recording only. The report keeps a note of the interruption.")
            step(8,"After a gap","The default alert keeps recording. In Plan you can set an idle limit of 2, 5, 10 or 20 minutes. If more scenes may follow, choose Keep Recording during the countdown. Stop the player separately.")
            step(9,"Signal log","Choose Log while saving or Report → Show Log afterward. CaptureLog.jsonl keeps settings and readings beside the original files.")
        case .watch:
            step(1,"Full screen · ⌃⌘F","Double-click the picture or use the diagonal arrows. Move the pointer for controls. Press Esc to return. Window → Widescreen Preview is for 16∶9 sources.")
            step(2,"Save Still · ⇧⌘S","Click the camera in the viewfinder or a playing or paused viewing copy. Choose where to save the PNG. The live tape keeps running. For more shots you can reuse that folder until you quit. Control-click the camera to change it.")
            step(3,"Live AirPlay","Use trusted home Wi-Fi or Ethernet. Click AirPlay, choose white mono or stereo, then Prepare AirPlay. When ready, click the TV picker and choose a video receiver. Allow Local Network access if prompted.")
            step(4,"On the TV","The TV receives picture and sound together a few seconds behind the Mac. Use the Mac to time marks and stills. Stop AirPlay before switching to the camera lens. The stream can include live microphone sound.")
            step(5,"Saved movies","Choose the AirPlay button in Archive next to a verified viewing copy. Starting a movie ends live AirPlay.")
        case .review:
            step(1,"Archive · ⌘2","Open a tape and press ⌘I to edit its label. In the ••• menu, Capture Again adds another pass to that tape. Use New Tape for a different cassette.")
            step(2,"Tape · ⌥⌘1","Make a viewing copy for playback with sound. Space plays or pauses. J and L skip five seconds. Option and the arrow keys move one original frame. ⇧⌘M adds a moment.")
            step(3,"Read the timeline","Drag to seek. Stars mark moments and flags mark chapters. The two rows under the pictures show movement and sound. Press Z to see one minute in detail.")
            step(4,"Smart Trim · ⌥⌘2","Gold marks sections to check. Compare both sides and choose Keep or Remove. Coral stripes show cuts in your export. Select Likely Blanks can choose several cuts at once. Check each one before exporting.")
            step(5,"Chapters · ⌥⌘3","Find Scenes looks for lasting changes in the picture. Review each suggestion and name the ones you want. Or drag to a new scene and choose Add at Playhead. Saved chapters are searchable.")
            step(6,"Check the export · ⌘E","Review the length, cuts and chapters before saving an MP4. For a separate excerpt, choose Export a Range in the ••• menu. Each export leaves your originals intact.")
            step(7,"Keep a backup","Copy the complete recording folders and the Shelf.json file from Add → Show Shelf Index. After moving a folder, use Locate Folder. After reconnecting a drive, choose Add → Refresh.")
        }
    }

    private func banner(tight: Bool, height: CGFloat) -> some View {
        HStack(alignment:.center,spacing:12) {
            VStack(alignment:.leading,spacing:5) {
                Text("Tape guide").font(style.pageTitle).tracking(-0.45).foregroundStyle(Enamel.type).tapeHeading()
                Text(page.player ? "Camera instructions" : page == .protect ? "Protect your recordings" : "Tape Shelf on Mac")
                    .lineLimit(1).font(style.label.weight(.medium)).foregroundStyle(Enamel.muted)
            }
            Spacer(minLength:0)
            if page.player {
                Menu {
                    Picker("Camera instructions",selection:$device) {
                        ForEach(Device.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                } label: { ToolMenuLabel(name:device.rawValue,symbol:"video") }
                .buttonStyle(.plain).menuStyle(.button).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Camera instructions").accessibilityValue(device.rawValue)
                .help("Choose the guide for this camera. The video input stays the same.")
            }
        }
        .padding(.horizontal,Enamel.gutter).padding(.top,tight ? 10 : 18)
        .frame(maxWidth:.infinity,alignment:.leading).frame(height:height,alignment:.topLeading)
        .background {
            StudioScene(painting:.desk)
        }
    }
    var body: some View {
        GeometryReader { geo in
            VStack(spacing:0) {
                let h = geo.size.height
                banner(tight:h < 515,height:h < 515 ? 70 : h < 570 ? 96.0 : min(162,max(110,h*0.18)))
                PaperChoices(name:"Guide chapter",options:Page.allCases,selection:$page).padding(.vertical,11)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,Enamel.gutter)
                Divider()
                ScrollView {
                    VStack(alignment:.leading,spacing:17) { topic }
                        .frame(maxWidth:730,alignment:.leading)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.horizontal,Enamel.gutter).padding(.vertical,16)
                }.id(page.rawValue + (page.player ? device.rawValue : "")).scrollBounceBehavior(.basedOnSize)
                if page.player {
                    Divider()
                    Label("If the camera strains, squeals or clicks repeatedly, press STOP. Never pull a snagged cassette.",systemImage:"exclamationmark.triangle")
                        .foregroundStyle(Sleeve.red).font(style.label.weight(.semibold))
                        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.horizontal,Enamel.gutter).padding(.vertical,11).background(Paper.sheet)
                }
            }
            .onChange(of:page) { _,page in studio?.chapter = page }
            .onChange(of:device) { _,device in studio?.camera = device }
        }.frame(minWidth:480,minHeight:420)
            .background(Paper.base).foregroundStyle(Sleeve.ink).environment(\.colorScheme,.dark)
    }
}
