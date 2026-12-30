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
    @Environment(\.studioCommands) private var commands
    @Environment(\.openURL) private var openURL
    @State var page = Page.play
    @State var device = Device.panasonic
    @FocusState private var reportFocused: Bool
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
                step(1,"Canon and capture device","Turn off the equipment and trace each cable to its socket. The video cable may have a red plug, so check that it connects the two yellow sockets. Leave the red audio input free.")
                step(2,player,"Set OPERATE to PLAY. Look for the green playback light. The SP/LP recording setting can stay as it is.")
            } else {
                outputs
                step(1,"Capture device and Panasonic box","Turn off the player and box, then connect the two leads shown here. Keep the camera’s own adapter cable attached. Leave SCART unused for this setup.")
                step(2,"Black VW-AM5E box","Set POWER below the outputs to ON. At the end with the red light, slide both switches right to OPERATE and VTR.")
                step(3,player,"Keep the handle on top. Turn on OPERATE beside TRACKING. Slide the cover to expose VTR PLAY/REC. Set EDIT to OFF and centre TRACKING at FIX.")
            }
            step(canon ? 3 : 4,"Mac · ⌘1","Connect \(CaptureHardware.testedAdapterName) to your Mac. Choose Composite for the yellow socket. Find PAL Input checks the current socket first. A camera menu can confirm the connection. Press Play to check the tape.")
        case .play:
            if !canon { transport }
            step(1,canon ? "8 mm cassette" : "VHS cassette","Read the label on the cassette. Use playback to find where the recording starts. Set aside any tape with visible mould, an uneven wind or a loose loop.")
            if canon {
                step(2,player,"Set OPERATE to PLAY. With the green light on, press ▶ PLAY once. Use ■ STOP to finish the check.")
                step(3,"Mac · ⌘1","Choose Composite. The screen may be black until you press PLAY. You should hear the white input and see the left meter move. If muted, press ⇧⌘L.")
                step(4,"When searching","Fast-forwarding or rewinding can mute sound and interrupt picture sync. Return to normal PLAY before changing Mac settings.")
            } else {
                step(2,player,"For a short check, use PLAY. Avoid REC and AUDIO DUB. The long STOP button ends playback. Stop before rewinding and only rewind a cassette in good condition.")
                step(3,"Mac · ⌘1","Look for a moving picture and listen for sound from the white plug. Press ⇧⌘L to mute or listen again. The camera may show its lens while stopped. If you see blue or snow, check the connection and try PLAY.")
                step(4,"If playback fails","Stop the camera. Check the socket and tape position. This Panasonic is SP only. If you think it was recorded in LP, set it aside for a working PAL SP/LP deck.")
            }
            step(5,"Possible end of recording","After moving video with sound, Tape Shelf can flag a possible blank after 15 seconds of blue video with low, steady sound. At 45 seconds it flags a possible end. Ejecting the tape or losing the signal can look the same, and more scenes may follow.")
        case .protect:
            Text("How to spot a protected cassette").font(Paper.title(style.large ? 23 : 21)).tapeHeading()
            Text("Check the edge of the cassette before loading it. The drawings enlarge the opening. Leave tabs and switches alone.").fixedSize(horizontal:false,vertical:true)
            ForEach(TapeSize.allCases,id:\.self) { format in ProtectDetail(tape:format) }
            Label("Press PLAY on the camera and Record on the Mac. Use each device’s own controls.",systemImage:"lock.fill")
                .font(style.body.weight(.semibold)).foregroundStyle(Sleeve.teal).fixedSize(horizontal:false,vertical:true)
        case .keys:
            KeyReference()
        case .save:
            if canon {
                step(1,player,"Check the cassette’s SAVE marking. Finish scanning and press STOP. Keep OPERATE in PLAY.")
                step(2,"Mac · Composite","Check a short section for natural colour and clear mono sound on the left. Keep the settings that worked with this camera. Make adjustments before saving.")
            } else {
                step(1,player,"Check write protection. For a clean picture, hide the counter with MEMORY/DISPLAY. From plain digits press twice. From M press once. Leave RESET alone.")
                step(2,"Mac · Composite","Compare bright and dark scenes. If the picture leans or whites lose detail, choose Use Panasonic Comparison in the Composite menu. It applies Test timing and contrast 112. Make changes before recording.")
            }
            step(3,"Plan storage · ⇧⌘R","Choose a folder and how much space to keep free. “Plan for” estimates the size. Allow the larger disk budget for noisy tapes and file checks. Extra lossless compression can save space but takes longer. Use Limit to set a timer.")
            step(4,"Record · ⌘R","Rewind for the whole tape. Record starts immediately. Press PLAY on the camera if stopped. Choose Set tape length to estimate the time left from the label. The disk readout shows storage.")
            step(5,"Pause and resume","Choose Pause on the Mac, then pause the player separately. Choose Resume to join the next section. Use Smart Trim to review repeats or gaps.")
            step(6,"Stop · ⇧⌘Return","Choose Stop, then Finish Recording. Stop the player separately. Keep the drive connected during checks. Choose Review in Archive and press Space to watch the original.")
            step(7,"If USB disconnects","Stop the player. Reconnect the same adapter and check the picture. Choose Resume unless you enabled automatic resume for this recording. A manual pause always waits for you.")
            step(8,"After a gap","Leave End watch on Alert only for unfamiliar tapes. Idle looks for blue video with low sound. At 10 or 20 minutes it also checks for a switch to near-black noise with very low sound. No video ignores sound. Choose Keep Recording to cancel the countdown.")
            step(9,"Signal log","Choose Log while recording, or Show Log in the report afterward. CaptureLog.jsonl stores settings and readings beside the original files.")
        case .watch:
            step(1,"Full screen · ⌃⌘F","Double-click the picture or use the diagonal arrows. Move the pointer for controls. Press Esc to return. Window → Widescreen Preview is for 16∶9 sources.")
            step(2,"Save Still · ⇧⌘S","Click the camera in the viewfinder or Archive, then choose a folder for the PNG. The tape keeps playing. Tape Shelf reuses the folder until you quit. Control-click the camera to change it.")
            step(3,"Live AirPlay · ⇧⌘A","On trusted home Wi-Fi or Ethernet, click AirPlay and choose a TV. Check Show More for other TVs. Allow Local Network access if prompted. Control-click AirPlay for sound options or to stop.")
            step(4,"Replay while recording","Drag back on the Viewfinder timeline. Space plays or pauses. Press ← or → to step one frame. Mark Moment (⇧⌘M) and Save Still use the frame you see. Recording continues. The TV follows you, including Go Live.")
            step(5,"On the TV","Waiting for video appears while Live starts or the input looks idle. The TV runs a few seconds behind. Time marks and stills on the Mac. Stop AirPlay before switching to the camera lens. The stream can carry live microphone sound.")
            step(6,"Saved recordings","In Archive, click AirPlay beside the speaker and choose a TV. At the Tape Shelf logo, click Play on TV or press Space. A recording that’s already playing continues on the TV. Playing a recording ends live AirPlay.")
        case .review:
            step(1,"Archive · ⌘2","Use ⌘F to find a tape, note, moment or chapter. Press Return to select a match and again to open it. Click the title to rename it. On the Tape tab, use Add Note for each entry on the sleeve.")
            step(2,"Move around the tape · ⌥⌘1","Drag the ruler, handle or pictures. Scroll up or pinch to zoom at the pointer. Scroll sideways to pan. Space plays or pauses. Use ← and → for frames, J and L for five seconds. ⇧⌘M adds a bookmark.")
            step(3,"Cut a section","Split (⌘B) at each end. Click the middle section under the pictures and choose Exclude. Choose Edited to watch without saving a movie. Restore puts the section back. Drag the mint handles to trim the ends.")
            step(4,"Smart Trim · ⌥⌘2","Gold marks sections to check. Compare both sides and choose Keep or Exclude. Coral stripes show what Edited skips. Press ⌘Z to undo and ⇧⌘Z to redo.")
            step(5,"Chapters · ⌥⌘3","Choose Add Chapter at the playhead and type a name. Click a solid flag to jump there. A hollow flag opens a possible start for review. Preview transition plays both sides. Find Scenes looks for more starts.")
            step(6,"Delete Excluded Parts","Preview the cuts in Edited. Restore anything you want to keep. The button above the timeline estimates how much space you could free. Click it to review all exclusions on this clip. Confirming permanently deletes them from the original.")
            step(7,"Export · ⌘E","Edited MP4 skips cuts and moves chapters to match. Excerpt MP4 uses only In and Out on the original. Full MKV saves a separate copy with all footage, including excluded sections.")
            step(8,"Keep one editable MKV","Choose ••• → Consolidate Recording to combine the numbered movies without cutting any footage. Keep the whole folder and open Recording.tapeshelf to edit. Use Update MKV Chapters to save new chapters in the movie.")
            step(9,"Keep a backup","Choose ••• → Show Recording Folder. Back up the entire folder and Shelf.json from Add → Show Shelf Index. Double-click the .tapeshelf file after a move. Use Locate Recording to switch to a copy.")
            step(10,"Remove from Archive","Control-click a tape and choose Remove from Archive, even if its drive is missing. All files stay on disk. Choose Add → Removed Tapes to restore the label and its clips.")
            step(11,"Record another pass","Choose ••• → Capture Again to add a clip to this tape. Use New Tape for a different cassette.")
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
                TapeMenu(name:"Camera instructions",value:device.rawValue) {
                    Picker("Camera instructions",selection:$device) {
                        ForEach(Device.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.inline)
                } label: { ToolMenuLabel(name:device.rawValue,symbol:"video") }
                .help("Show instructions for the selected camera.")
            }
        }
        .padding(.horizontal,Enamel.gutter).padding(.top,tight ? 10 : 18)
        .frame(maxWidth:.infinity,alignment:.leading).frame(height:height,alignment:.topLeading)
        .background {
            StudioScene(painting:.desk)
        }
    }

    private var chapterBar: some View {
        let chapters = PaperChoices(name:"Guide chapter",options:Page.allCases,selection:$page)
            .frame(maxWidth:.infinity,alignment:.leading)
        let report = Link(destination:StudioMenu.newIssueURL) {
            Label(StudioMenu.reportIssueTitle,systemImage:StudioMenu.reportIssueSymbol)
                .font(style.label.weight(.medium)).padding(.horizontal,10)
        }
        .buttonStyle(InstrumentButton()).foregroundStyle(Enamel.type).fixedSize()
        .focusable(true).focused($reportFocused).tapeFocus(reportFocused)
        .onKeyPress(keys:[.space,.return],phases:.down) { key in
            guard reportFocused, commands.active,
                  key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else { return .ignored }
            openURL(StudioMenu.newIssueURL)
            return .handled
        }
        .help("Open a new GitHub issue with your Tape Shelf and macOS versions filled in.")

        return ViewThatFits(in:.horizontal) {
            HStack(spacing:12) { chapters; report }
            VStack(alignment:.trailing,spacing:8) { chapters; report }
        }
        .padding(.horizontal,Enamel.gutter).padding(.vertical,11)
    }

    var body: some View {
        GeometryReader { geo in
            VStack(spacing:0) {
                let h = geo.size.height
                banner(tight:h < 515,height:h < 515 ? 70 : h < 570 ? 96.0 : min(162,max(110,h*0.18)))
                chapterBar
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
