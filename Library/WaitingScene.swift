// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// Three measured milestones. Motion invites the next connection and never
// implies that data has arrived before the driver actually reports it.
struct ConnectionTrail: View {
    let count: Int
    var dense = false
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let names = ["USB","Video","PAL"]
    private let symbols = ["cable.connector","play.rectangle","viewfinder"]
    var body: some View {
        HStack(spacing:dense ? 5 : 8) {
            ForEach(0..<3,id:\.self) { i in
                let arrived = count > i
                let active = count == i
                let color = arrived ? Enamel.mint : active ? Enamel.gold : Enamel.muted
                HStack(spacing:4) {
                    Image(systemName:arrived ? "checkmark.circle.fill" : symbols[i])
                        .font(.system(size:dense ? 12 : 14,weight:.semibold))
                        .frame(width:dense ? 14 : 17,height:dense ? 14 : 17)
                        .contentTransition(reduced ? .identity : .symbolEffect(.replace))
                    Text(names[i]).font((dense ? style.note : style.label).weight(.semibold))
                }.foregroundStyle(color)
                if i < 2 {
                    Capsule().fill(arrived ? Enamel.mint.opacity(0.65) : Enamel.muted.opacity(0.28))
                        .frame(width:dense ? 14 : 26,height:2)
                        .overlay {
                            if active {
                                MotionLayer(running:true,framesPerSecond:18) { t in
                                    Canvas { g,b in
                                        guard let t else { return }
                                        let x = t.truncatingRemainder(dividingBy:2.6)/2.6
                                        let weight = pow(sin(x * Double.pi),2)
                                        let point = CGPoint(x:3 + x*(b.width-6),y:b.height*0.5)
                                        let rect = CGRect(x:point.x-3,y:point.y-1,width:6,height:2)
                                        g.fill(Path(roundedRect:rect,cornerRadius:1),with:.color(Enamel.gold.opacity(weight)))
                                    }
                                }
                            }
                        }
                }
            }
        }.fixedSize()
        .animation(reduced ? nil : TapeMotion.settle,value:count)
        .accessibilityElement(children:.ignore).accessibilityLabel("Connection")
        .accessibilityValue(count == 0 ? "Waiting for USB" : count == 1 ? "USB connected. Waiting for video." :
                            count == 2 ? "Video arriving. Checking PAL sync." : "USB connected. PAL video locked.")
    }
}

struct WaitingScene: View {
    @ObservedObject var screen: Screen
    let stage: ViewfinderSignal
    let paused: Bool
    let reconnect: () -> Void
    let inspect: () -> Void
    @Environment(\.studio) private var studio
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.illustrationTime) private var sample
    @State private var entered = false
    @State private var checks = 0
    private var checkingFiles: Bool { screen.capture?.phase == .finishing }
    private var interrupted: Bool {
        screen.capture?.phase == .interrupted || screen.capture?.phase == .paused ||
        (screen.capture?.phase == .writing && stage.waitingForDevice)
    }

    private var heading: String {
        if checkingFiles { return "Checking the recording" }
        if stage == .restart { return "Restart Tape Shelf" }
        if interrupted { return stage.waitingForDevice ? "Stop the player" : "Recording paused" }
        if paused { return "Playback looks paused" }
        if screen.releasingInput { return "USB disconnected" }
        if stage == .needsDevice && screen.devices != nil && screen.probe != .checking { return "Choose a video source" }
        if stage.waitingForDevice && screen.probe == .checking { return "Checking USB" }
        if stage.waitingForDevice && screen.probe == .waiting { return "Waiting for USB" }
        switch stage {
        case .needsDevice: return "Connect the USB adapter"
        case .deviceLeft: return "Reconnect your device"
        case .starting: return "Checking USB"
        case .switching: return "Switching input"
        case .acquiring: return "Waiting for a picture"
        case .videoLeft: return "Waiting for video to return"
        default: return screen.capture?.phase == .writing ? "Recording without video" : "Waiting for tape video"
        }
    }

    private func detail(short: Bool) -> String {
        if checkingFiles { return "Stop the player. Keep the recording drive connected until the checks finish." }
        if stage == .restart { return "Stop the player, finish any capture, then quit and reopen Tape Shelf." }
        if screen.releasingInput {
            return interrupted ? "Recording paused. Releasing the USB connection before retrying." :
                "Tape Shelf is releasing the USB connection and will check again."
        }
        if interrupted {
            if stage.waitingForDevice { return "Recording paused. Reconnect the device and check the picture before resuming." }
            if screen.storageHold != nil { return "Keep the player stopped while you check the recording drive." }
            if let mismatch = screen.resumeMismatch { return mismatch.detail }
            return screen.capture?.phase == .interrupted && screen.choice.resumeOnPlayback ? "Check the player and cable. Recording resumes when moving video and sound return." :
                "The capture device is connected. Check the player and video cable before choosing Resume."
        }
        if paused {
            return screen.capture?.phase == .writing ? "Your Mac is still recording. Press Play on your player to continue." :
                "Press Play on your player to continue."
        }
        if stage == .needsDevice && screen.devices != nil {
            return short ? "Open the menu above or connect your Elgato." :
                "Use the menu above for a camera or capture adapter. Tape Shelf checks for Elgato automatically."
        }
        if stage.waitingForDevice && screen.probe == .waiting {
            return short ? "Check the \(CaptureHardware.evc.compactName) USB plug and close other capture apps." :
                "Check the \(CaptureHardware.testedAdapterName) connection and close any other app using it. Tape Shelf will keep looking."
        }
        switch stage {
        case .needsDevice:
            return short ? "Plug \(CaptureHardware.testedAdapterName) into this Mac." :
                "Plug \(CaptureHardware.testedAdapterName) into this Mac. If it’s already connected, close any other app using it."
        case .deviceLeft:
            return "Stop the player and plug the capture device back in."
        case .starting: return "Connect the capture device to this Mac."
        case .switching: return "Checking the selected video connection."
        case .acquiring: return "The capture device is connected. Waiting for video."
        case .videoLeft:
            if screen.capture?.phase == .writing { return "Video dropped out. Your Mac is still recording." }
            return "The capture device is connected. Check the player and video cable."
        default:
            if screen.capture?.phase == .writing { return "Check the player and video cable. The Mac is saving the input." }
            let plug = screen.connector == .composite ? "yellow video plug" : "S-Video cable"
            return "Check the "+plug+" and press Play on your player."
        }
    }

    @ViewBuilder private func actions(tight: Bool) -> some View {
        HStack(spacing:10) {
            if stage.waitingForDevice {
                Button {
                    checks += 1
                    reconnect()
                } label: {
                    Label(screen.probe == .checking ? "Checking…" : "Check now",systemImage:"arrow.clockwise")
                        .symbolEffect(.bounce,value:reduced ? 0 : checks)
                }.buttonStyle(DeckButton(finish:.primary,compact:tight))
                .disabled(screen.probe == .checking)
                .accessibilityLabel("Check for a capture device")
                .accessibilityValue(screen.probe == .checking ? "Checking" : screen.probe == .waiting ? "Still waiting for USB" : "")
                .help("Check the USB connection now.")
            } else if stage.waitingForVideo || paused {
                Button(action:inspect) {
                    Label("Show input",systemImage:"eye")
                }.buttonStyle(DeckButton(compact:tight))
                    .help("See what the capture device is sending.")
            }
            if !tight && !interrupted && (stage.waitingForDevice || stage.waitingForVideo) && screen.showGuide != nil {
                Button {
                    studio?.chapter = .connect
                    screen.showGuide?()
                } label: { Label("Setup guide",systemImage:"book") }
                .buttonStyle(DeckButton(finish:.plain,compact:true))
                .help("Open the connection guide")
            }
        }.fixedSize()
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let cinema = screen.fullScreen && h > 490
            let free = max(68,h-(cinema ? min(260,h*0.33) : 0))
            let tight = free < (style.large ? 245 : 210) || w < 560
            let tiny = free < (style.large ? 145 : 126)
            let wide = w > 800 && free > 280
            let inset: CGFloat = tiny ? 14 : tight ? 20 : wide ? min(62,w*0.054) : 29
            let tv = paused || stage.waitingForVideo || stage == .acquiring || stage == .switching
            let settle = !reduced && !entered && sample == nil && (stage == .videoLeft || stage == .deviceLeft)
            let column = min(w-inset*2,tiny ? w-inset*2 : max(254,min(w*0.47,442)))
            ZStack(alignment:.leading) {
                SignalArtwork(television:tv)
                    .onAppear {
                        if tv, !reduced, sample == nil, !screen.hadPicture, studio?.page == .live,
                           stage == .acquiring || stage == .needsVideo {
                            screen.tubeSound.play(.start,screen:screen)
                        }
                    }
                    .id(tv)
                    .transition(reduced ? .identity : .opacity)
                    .scaleEffect(settle ? 1.032 : 1,anchor:UnitPoint(x:0.67,y:0.48))
                    .opacity(settle ? 0.30 : 1)
                LinearGradient(stops:[
                    .init(color:Enamel.night.opacity(0.96),location:0),
                    .init(color:Enamel.night.opacity(tight || style.strong ? 0.90 : 0.78),location:0.35),
                    .init(color:Enamel.night.opacity(tiny ? 0.77 : 0.07),location:0.64),
                    .init(color:Enamel.night.opacity(tiny ? 0.66 : 0.02),location:1)
                ],startPoint:.leading,endPoint:.trailing)
                VStack(alignment:.leading,spacing:tiny ? 4 : tight ? 8 : wide ? 17 : 12) {
                    if !tiny && stage != .restart && (stage != .needsDevice || screen.devices == nil) {
                        if paused {
                            Image(systemName:"pause.fill").font(.title).foregroundStyle(Enamel.mint)
                                .accessibilityHidden(true)
                        } else {
                            ConnectionTrail(count:stage.connectionCount,dense:tight)
                                .padding(.bottom,tight ? 1 : 5)
                        }
                    }
                    VStack(alignment:.leading,spacing:tight ? 5 : 9) {
                        Text(heading)
                            .font(tiny ? style.title : Paper.title(tight ? 20 : wide ? (cinema ? 42 : 34) : style.large ? 27 : 25))
                            .tracking(tight ? -0.3 : -0.65)
                            .foregroundStyle(Enamel.type).tapeHeading()
                            .lineLimit(2).minimumScaleFactor(0.82)
                        if !tiny || interrupted || checkingFiles || stage == .restart {
                            Text(detail(short:tight)).font(tiny ? style.note : tight ? style.label : wide ? .system(size:style.large ? 18 : 16) : style.body)
                                .lineSpacing(tiny ? 0 : tight ? 1 : 3)
                                .foregroundStyle(Enamel.type.opacity(style.strong ? 1 : 0.88))
                                .fixedSize(horizontal:false,vertical:true)
                        }
                    }
                    if !checkingFiles && (paused || stage.waitingForDevice || stage.waitingForVideo) {
                        if !tiny || (!interrupted && free >= 79) { actions(tight:tight).padding(.top,tight ? 0 : 4) }
                    }
                }
                .frame(width:column,alignment:.leading)
                .padding(.leading,inset).padding(.bottom,cinema ? min(260,h*0.33) : 0)
            }.frame(width:w,height:h).clipped()
            .animation(reduced ? nil : .easeInOut(duration:0.38),value:tv)
            .onDisappear { screen.tubeSound.silence() }
            .onAppear {
                if settle { withAnimation(.easeOut(duration:0.48)) { entered = true } }
                else { entered = true }
            }
        }
    }
}
