// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import CoreMedia

private extension DeliveredFormat.Video {
    var summary: String { "\(width) × \(height) · \(pixelFormat)" }
    var order: String {
        switch fields {
        case .progressive: "Progressive"
        case .interlaced: "Interlaced · order unknown"
        case .topFirst: "Top field first"
        case .bottomFirst: "Bottom field first"
        case .unknown,.topFirstAssumed: "Field order unknown"
        }
    }
}

private extension DeliveredFormat.Audio {
    var summary: String { "\(rate.formatted(.number.grouping(.never))) Hz · \(channels) " + (channels == 1 ? "channel" : "channels") }
}

private extension DeliveredFormat.Ratio {
    var fps: String {
        denominator == 1 ? "\(numerator) fps" : "\(numerator)/\(denominator) fps"
    }
}

@MainActor extension CameraPreview {
    var heading: String {
        switch phase {
        case .choose: return videos.contains { !$0.builtIn } ? "Choose a video source" : "No external video source"
        case .permission: return "Camera access needed"
        case .denied: return cameraAccess == .restricted ? "Camera access restricted" : "Camera access denied"
        case .missing: return "Video source disconnected"
        case .starting: return "Opening video source"
        case .waiting: return "Waiting for frames"
        case .live: return "Receiving video"
        case .unsupported: return "Preview unavailable"
        case .interrupted: return "Preview interrupted"
        case .failed: return "Couldn’t open the source"
        case .unsafe: return "Restart "+appName
        }
    }

    var detail: String {
        switch phase {
        case .choose:
            if videos.contains(where:{ !$0.builtIn }) { return "Use the Video menu to start a preview. You can choose audio separately." }
            if cameraAccess == .unknown { return "Connect a device and choose Refresh. Some cameras only appear after you allow access." }
            return "Connect a device and choose Refresh, or select a camera in the Video menu."
        case .permission: return "Allow camera access to see video from this source."
        case .denied:
            return cameraAccess == .restricted ? "Check the camera restrictions on this Mac." :
                "Allow "+appName+" to use the camera in System Settings, then return here."
        case .missing: return "Reconnect the same device or choose another video source."
        case .starting: return "Checking the format supplied by the device."
        case .waiting: return "Check the video cable and make sure the source is playing."
        case .live: return "Check the picture for tape footage. Some adapters send a still image while idle."
        case .unsupported:
            return "Tape Shelf can’t display the delivered \(reading.format.video?.pixelFormat ?? "video") format. Try another source."
        case .interrupted: return "Wait for the camera to return or choose Refresh to try again."
        case .failed: return "Close other apps using the device and choose Refresh, or select another source."
        case .unsafe: return "The device didn’t stop. Quit and reopen the app before trying again."
        }
    }

    var soundStatus: String {
        switch sound {
        case .none: return "No audio selected"
        case .permission: return "Allow microphone access for meters"
        case .denied: return micAccess == .restricted ? "Microphone access restricted" : "Microphone access denied"
        case .missing: return "Audio source disconnected"
        case .waiting: return [.waiting,.live,.unsupported].contains(phase) ? "Waiting for audio" : "Audio inactive"
        case .live: return reading.format.audio?.summary ?? "Receiving audio"
        case .unsupported: return "No meter for this audio format"
        case .failed: return "Audio input unavailable"
        }
    }

    // Only announce actionable transitions. A new picture or meter value
    // must not interrupt someone reading the source menu.
    var announcement: String? {
        switch phase {
        case .denied,.missing,.unsupported,.interrupted,.failed,.unsafe: return heading + ". " + detail
        case .waiting: return heading + ". " + detail
        case .live:
            let audioWarning = [.denied,.missing,.unsupported,.failed].contains(sound)
            let message = previewOnly ? "Receiving video. Preview only." : "Receiving video."
            return message + (audioWarning ? " "+soundStatus+"." : "")
        default: return nil
        }
    }
}

struct CameraAnnouncements: View {
    @ObservedObject var camera: CameraPreview
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    var body: some View {
        Color.clear.frame(width:0,height:0).allowsHitTesting(false).accessibilityHidden(true)
            .onChange(of:camera.announcement) { _,message in
                if voiceOver, NSApp.isActive, let message { AccessibilityNotification.Announcement(message).post() }
            }
    }
}

struct CameraGlance: View {
    @ObservedObject var camera: CameraPreview
    let state: StudioState
    let compact: Bool
    @Environment(\.readingStyle) private var style
    private var status: String {
        if let movie = state.screen.movie { return movie.title }
        return state.screen.allowsMovies ? "Video source" : "Preview only"
    }
    var body: some View {
        Button { state.select(.live) } label: {
            VStack(alignment:.leading,spacing:4) {
                Label(status,systemImage:state.screen.savingMovie ? "record.circle" : "viewfinder")
                    .font(style.label.bold()).foregroundStyle(state.screen.savingMovie ? Enamel.gold : Enamel.mint)
                Text(camera.heading).font(style.note).foregroundStyle(Enamel.type)
                if !compact, let name = camera.video?.name { Text(name).font(style.note).foregroundStyle(Enamel.muted) }
            }.lineLimit(compact ? 1 : 2).padding(compact ? 0 : 9).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Show Viewfinder")
            .accessibilityValue(status+". "+camera.heading)
    }
}

private struct CameraPicture: View {
    @ObservedObject var frames: PreviewFrames
    let format: DeliveredFormat.Video?
    var body: some View {
        if let frame = frames.image {
            let ratio = format?.sampleAspect
            let aspect = CGFloat(frame.width)/CGFloat(frame.height) * CGFloat(ratio?.numerator ?? 1)/CGFloat(ratio?.denominator ?? 1)
            Image(frame,scale:1,label:Text("Live video preview")).resizable().aspectRatio(aspect,contentMode:.fit)
        }
    }
}

struct CameraSourceCount: View {
    @ObservedObject var camera: CameraPreview
    @Environment(\.readingStyle) private var style
    var body: some View {
        let video = Spoken.count(camera.videos.count,"video input")
        let audio = Spoken.count(camera.microphones.count,"audio input")
        Label(video+" · "+audio,systemImage:"video")
            .font(style.label).foregroundStyle(Enamel.muted).accessibilityElement(children:.combine)
    }
}

struct CameraSourceItems: View {
    @ObservedObject var screen: Screen
    @ObservedObject var camera: CameraPreview
    let media: CameraMedia

    var body: some View {
        let video = media == .video
        let selection = video ? camera.video : camera.audio
        let devices = video ? camera.videos : camera.microphones
        let access = video ? camera.cameraAccess : camera.micAccess
        if video && !screen.previewBundle && screen.camera != nil {
            Button(CaptureHardware.evc.name) { screen.input?.chooseElgato() }
            Divider()
        }
        if selection != nil {
            Button(video ? "Disconnect Video" : "No audio selected") {
                if video { camera.selectVideo(nil) } else { camera.selectAudio(nil) }
            }
            Divider()
        }
        if devices.isEmpty { Text("No devices listed") }
        ForEach(devices) { source in
            let label = camera.displayName(source,media:media)
            Button {
                if video { camera.selectVideo(source) } else { camera.selectAudio(source) }
            } label: {
                if source.id == selection?.id { Label(label,systemImage:"checkmark") }
                else { Text(label) }
            }
        }
        Divider()
        if access == .unknown {
            Button(video ? "Allow Camera Access…" : "Allow Microphone Access…") { camera.authorize(media) }
        } else if access == .denied {
            Button("Open System Settings…") { camera.backend.showSettings(media) }
        }
        Button("Refresh") { camera.refresh(retry:true) }
        if screen.camera == nil {
            Button("Copy Input Report") { camera.copyReport() }
        }
    }
}

struct CameraViewfinder: View {
    @ObservedObject var screen: Screen
    @ObservedObject var camera: CameraPreview
    @Environment(\.readingStyle) private var style
    @Environment(\.studioCommands) private var commands
    @State private var details = false
    @FocusState private var detailFocus: Bool

    private func picker(_ media: CameraMedia, width: CGFloat) -> some View {
        let video = media == .video
        let name = video ? "Video" : "Audio"
        let selection = video ? camera.video : camera.audio
        let title = selection.map { camera.displayName($0,media:media,includeKind:false) } ?? (video ? "Choose source" : "No audio selected")
        return TapeMenu(name:name+" source",value:title,radius:8) {
            CameraSourceItems(screen:screen,camera:camera,media:media)
        } label: {
            HStack(spacing:5) {
                VStack(alignment:.leading,spacing:2) {
                    Text(name).font(style.note.weight(.medium)).foregroundStyle(Enamel.muted)
                    if selection == nil {
                        ViewThatFits(in:.horizontal) {
                            Text(title).fixedSize()
                            Text(video ? "Choose" : "No audio")
                        }.font(style.label.bold()).lineLimit(1)
                    } else {
                        Text(title).font(style.label.bold()).lineLimit(1).truncationMode(.middle)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:"chevron.down").font(style.note.bold()).accessibilityHidden(true)
            }.padding(.horizontal,11).frame(width:width,height:style.large ? 51 : 46)
                .foregroundStyle(Enamel.type).background(Enamel.light,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(style.edge,lineWidth:style.stroke))
                .accessibilityElement(children:.combine)
        }
        .disabled(!screen.canChooseSource || (!video && camera.video == nil))
        .help(name + " source · " + title)
    }

    private func header(_ width: CGFloat) -> some View {
        let narrow = width < 654
        let button = min(245,(width-(narrow ? 215 : 280))/2)
        return HStack(spacing:8) {
            VStack(alignment:.leading,spacing:3) {
                Text("Viewfinder").font(narrow ? Paper.title(20) : style.pageTitle).tracking(-0.45).tapeHeading()
                Text(camera.phase == .live ? "Live video" : "AVFoundation")
                    .font(style.label.weight(.medium)).foregroundStyle(camera.phase == .live ? Enamel.mint : Enamel.muted)
                    .lineLimit(1)
            }
            Spacer(minLength:0)
            picker(.video,width:button)
            picker(.audio,width:button)
            Button { camera.refresh(retry:true) } label: {
                Label("Refresh",systemImage:"arrow.clockwise").labelStyle(.iconOnly)
            }.buttonStyle(InstrumentButton()).help("Refresh sources and retry the selected input")
                .disabled(!screen.canChooseSource)
            Button { screen.toggleFullScreen?() } label: {
                Image(systemName:screen.fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }.buttonStyle(InstrumentButton()).accessibilityLabel(screen.fullScreen ? "Exit Full Screen" : "Enter Full Screen")
        }
    }

    private var waiting: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 620 || geo.size.height < 270
            let inset: CGFloat = compact ? 20 : min(54,geo.size.width*0.055)
            ZStack(alignment:.leading) {
                Landscape(painting:camera.phase == .waiting ? .room : .desk,alignment:.init(x:0.36,y:0.48),animate:false)
                LinearGradient(stops:[.init(color:Enamel.night.opacity(0.98),location:0),
                                      .init(color:Enamel.night.opacity(0.89),location:0.4),
                                      .init(color:Enamel.night.opacity(0.05),location:0.76)],startPoint:.leading,endPoint:.trailing)
                VStack(alignment:.leading,spacing:compact ? 8 : 13) {
                    Inlay(height:compact ? 18 : 24)
                    Text(camera.heading).font(Paper.title(compact ? 21 : 31)).tracking(-0.5).tapeHeading()
                    Text(camera.detail).font(compact ? style.label : .system(size:style.large ? 18 : 16))
                        .lineSpacing(2).fixedSize(horizontal:false,vertical:true)
                    if camera.phase == .denied, camera.cameraAccess == .denied {
                        Button("Open System Settings…") { camera.backend.showSettings(.video) }
                            .buttonStyle(DeckButton(finish:.primary,compact:compact))
                    } else if camera.cameraAccess == .unknown && camera.videos.isEmpty {
                        Button("Allow Camera Access…") { camera.authorize(.video) }
                            .buttonStyle(DeckButton(finish:.primary,compact:compact))
                    }
                }.frame(width:min(430,geo.size.width*0.51),alignment:.leading).padding(.leading,inset)
            }
        }
    }

    private var videoSummary: some View {
        VStack(alignment:.leading,spacing:4) {
            if let video = camera.reading.format.video {
                Text(video.summary).font(style.title.monospacedDigit())
                Text([video.cadence?.fps,video.order].compactMap { $0 }.joined(separator:" · ")).font(style.note)
                    .foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            } else {
                Label("Video format",systemImage:"video").font(style.title)
                Text("No frames received").font(style.label).foregroundStyle(Enamel.muted)
            }
        }.accessibilityElement(children:.combine).help("Delivered picture format. See Details for observed timing.")
    }

    private var audioSummary: some View {
        VStack(alignment:.leading,spacing:4) {
            if camera.sound == .live, let levels = camera.reading.levels {
                let leftRight = camera.reading.format.audio?.layout == "Left, right"
                ForEach(levels.indices,id:\.self) { i in
                    let name = levels.count == 1 ? "Mono" : leftRight ? (i == 0 ? "Left" : "Right") : String(i+1)
                    ChannelMeter(name:name,level:levels[i],hasSamples:true)
                }
                Text(camera.soundStatus+" · dBFS").font(style.note.monospacedDigit()).foregroundStyle(Enamel.muted)
            } else {
                Label(camera.soundStatus,systemImage:"waveform").font(style.label.weight(.semibold))
                    .foregroundStyle(camera.sound == .none ? Enamel.muted : Enamel.gold)
                    .accessibilityElement(children:.ignore).accessibilityLabel(camera.soundStatus)
                if camera.sound == .denied && camera.micAccess == .denied {
                    Button("Open System Settings…") { camera.backend.showSettings(.audio) }
                        .buttonStyle(DeckButton(compact:true))
                } else if camera.sound == .unsupported, let audio = camera.reading.format.audio {
                    Text(audio.summary).font(style.note)
                } else if camera.video != nil && camera.sound == .none {
                    Text(screen.allowsMovies ? "Choose an input to include sound." : "Choose an input for meters.")
                        .font(style.note).foregroundStyle(Enamel.muted)
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    var body: some View {
        GeometryReader { geo in
            let tight = geo.size.height < 550
            let gutter: CGFloat = tight ? 14 : Enamel.gutter
            let width = geo.size.width-gutter*2
            let outline = RoundedRectangle(cornerRadius:tight ? 7 : 10)
            VStack(spacing:tight ? 9 : 14) {
                header(width)
                ZStack {
                    Color.black
                    if camera.phase == .live {
                        CameraPicture(frames:camera.frames,format:camera.reading.format.video).help(camera.detail)
                    } else { waiting }
                }.frame(maxWidth:.infinity,maxHeight:.infinity).clipShape(outline)
                    .overlay(outline.strokeBorder(Enamel.rim,lineWidth:style.stroke))
                HStack(spacing:16) {
                    videoSummary.frame(width:width*0.47,alignment:.leading)
                    audioSummary
                }.frame(minHeight:style.large ? 62 : 54).layoutPriority(1)
                Divider()
                HStack(spacing:12) {
                    if screen.allowsMovies {
                        CameraMovieControls(screen:screen,camera:camera)
                    } else { CapturePanel(screen:screen) }
                    Spacer(minLength:0)
                    Button(action:commands { details = true }) {
                        Label("Details…",systemImage:"slider.horizontal.3")
                    }.buttonStyle(DeckButton(compact:true)).keyboardShortcut("d",modifiers:.command)
                        .accessibilityLabel("Show input details").focused($detailFocus)
                        .popover(isPresented:$details) { CameraDetails(camera:camera) }
                        .onChange(of:details) { _,open in if !open { detailFocus = true } }
                }.layoutPriority(1)
            }.padding(.horizontal,gutter).padding(.vertical,tight ? 10 : 16)
                .foregroundStyle(Enamel.type).background(Enamel.face)
        }.environment(\.colorScheme,.dark)
    }
}

struct CameraDetails: View {
    @ObservedObject var camera: CameraPreview
    @Environment(\.readingStyle) private var style
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private func line(_ name: String,_ value: String?) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:12) {
            Text(name).foregroundStyle(Enamel.muted).frame(width:133,alignment:.leading)
            Text(value ?? "Unknown").monospacedDigit().fixedSize(horizontal:false,vertical:true)
        }.font(style.label).accessibilityElement(children:.combine)
    }

    private func time(_ t: CMTime) -> String {
        guard t.isNumeric else { return "unknown" }
        return "\(t.value)/\(t.timescale) s"
    }

    private func timing(_ timing: CameraTiming) -> String {
        time(timing.pts)+" · "+time(timing.duration)
    }

    var body: some View {
        let r = camera.reading
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Input details").font(style.pageTitle).tapeHeading()
                Spacer()
                Button { dismiss() } label: { Image(systemName:"xmark.circle") }
                    .buttonStyle(InstrumentButton(compact:true)).accessibilityLabel("Close details")
                    .keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:7) {
                    line("Requested",camera.video == nil ? "No source selected" :
                        camera.active?.requested.map { "Native · \($0.numerator)/\($0.denominator) s per frame" } ?? "Native · automatic cadence")
                    line("Active video",camera.active?.video)
                    if let active = camera.active {
                        line("Frame duration",active.minimum == active.maximum ? time(active.minimum) : time(active.minimum)+" to "+time(active.maximum))
                        line("Active audio",active.audio?.summary ?? "No active audio")
                        line("Clock",active.hasClock ? "Capture session synchronization clock" : "Unavailable")
                    }
                    Divider()
                    Text("Delivered video").font(style.title).tapeHeading()
                    line("Picture",r.format.video?.summary)
                    line("Buffer layout",r.layout.isEmpty ? nil : r.layout)
                    line("Fields",r.format.video?.order)
                    line("Pixel aspect",r.format.video?.sampleAspect.map { "\($0.numerator)∶\($0.denominator)" })
                    line("Colour",r.format.video?.colour)
                    line("Preview",r.conversion.isEmpty ? nil : r.conversion)
                    line("Reported rate",r.format.video?.cadence?.fps)
                    line("Last PTS delta",time(r.video.delta) + (DeliveredFormat.Ratio.rate(r.video.delta).map { " · "+$0.fps } ?? ""))
                    line("PTS · duration",timing(r.video))
                    line("Received",Spoken.count(r.video.samples,"video buffer")+" · "+Spoken.count(r.video.gaps,"timestamp gap"))
                    line("Dropped","\(r.lateDrops) late · \(r.otherDrops) other AVFoundation · \(r.queueDrops) preview queue")
                    Divider()
                    Text("Delivered audio").font(style.title).tapeHeading()
                    line("Sound",r.format.audio?.summary ?? camera.soundStatus)
                    if let audio = r.format.audio {
                        line("Encoding",audio.encoding)
                        line("Channels",audio.layout)
                        line("PTS · duration",timing(r.audio))
                        line("Received",Spoken.count(r.audio.samples,"audio buffer")+" · "+Spoken.count(r.audio.gaps,"timestamp gap"))
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            Divider()
            HStack(spacing:12) {
                Button(copied ? "Copied" : "Copy Report") { copied = camera.copyReport() }
                    .buttonStyle(DeckButton(compact:true))
                    .accessibilityLabel(copied ? "Input report copied" : "Copy input report")
                Text("Includes formats and drop counts. Add the adapter model and connector when you share it.")
                    .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
        }.padding(18).frame(width:514,height:style.large ? 550 : 498)
            .foregroundStyle(Enamel.type).background(Enamel.face).environment(\.colorScheme,.dark)
    }
}
