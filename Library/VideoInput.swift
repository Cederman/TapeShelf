// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

enum PALConnector: String, CaseIterable, Sendable {
    case composite = "Composite"
    case separate = "S-Video"
    var other: Self { self == .composite ? .separate : .composite }
    var driver: evc_input { self == .composite ? EVC_INPUT_COMPOSITE : EVC_INPUT_SVIDEO }
}

// A route is detected only from PAL sync plus real, non-flat frames. The
// audio inputs are shared. Sound, a decoder-generated blue field and a
// claimed USB interface alone cannot select a route.
struct PALScan {
    let origin: PALConnector
    private var checked = 0
    private var stable = 0
    enum Decision: Equatable { case wait, checkOther, found, restore }
    init(origin: PALConnector) { self.origin = origin }

    mutating func receive(_ sample: MonitorSnapshot, on current: PALConnector) -> Decision {
        checked += 1
        let stats = sample.check
        let detected = stats.polls >= 3 && stats.locked == stats.polls && stats.missing == 0 &&
            sample.picture.other > 0 && sample.picture.flat == 0 && sample.rate >= 20
        stable = detected ? stable+1 : 0
        if stable >= 2 { return .found }
        guard checked >= 4 else { return .wait }
        checked = 0
        stable = 0
        return current == origin ? .checkOther : .restore
    }
}

@MainActor extension Screen {
    var canChangeInput: Bool {
        !hasCapture && !archiveWindow && !reviewAudio && !unsafeRetry && readyForInput
    }
    func beginScan() {
        guard canChangeInput else { return }
        notice = nil
        scan = PALScan(origin:connector)
    }
    func observeInputScan(_ sample: MonitorSnapshot) {
        guard var current = scan, !routing, pendingRestore == nil, !changingLevels, !switching,
              !settling, !hasCapture else { return }
        let result = current.receive(sample,on:connector)
        scan = current
        switch result {
        case .wait: break
        case .found:
            scan = nil
            notice = "Found a PAL picture on \(connector.rawValue). Check that the tape is playing before recording."
        case .checkOther:
            route(to:connector.other)
        case .restore:
            scan = nil
            notice = "Neither socket has a steady PAL picture. Switching back to \(current.origin.rawValue)."
            if connector != current.origin { route(to:current.origin) }
        }
    }

    func chooseInput(_ input: PALConnector) {
        guard canChangeInput, input != connector else { return }
        notice = nil
        route(to:input)
    }

    private func route(to input: PALConnector) {
        guard !hasCapture, !routing, !archiveWindow else { return }
        let monitor = air.monitoringIntent
        air.stop(message:"AirPlay closed when you changed inputs.",restoreSound:false)
        if connector == .composite { compositeOptions = RestoreOptions(listen:false,adjusted:decoder.active,levels:levels) }
        var pending = (input == .composite ? compositeOptions : nil) ?? RestoreOptions(listen:false,adjusted:false,levels:nil)
        pending.listen = monitor
        pendingRestore = pending
        setSound(false)
        routing = true
        requestRoute(input)
    }

    func readyToReopen(code: Int32) -> Bool {
        let target = takeRequestedRoute()
        guard code == 4, routing, let target, !hasCapture else {
            if routing || scan != nil {
                if routing, connector == .composite { pendingRestore = RestoreOptions(listen:pendingRestore?.listen ?? false,adjusted:decoder.active,levels:levels) }
                if routing, connector == .separate { pendingRestore = RestoreOptions(listen:pendingRestore?.listen ?? false,adjusted:false,levels:nil) }
                routing = false
                scan = nil
                notice = "Couldn’t switch inputs. Check the capture device before recording."
            }
            return false
        }
        connector = target
        routing = false
        return true
    }

    func usePanasonic() {
        guard canChangeInput, connector == .composite, decoder.values != nil, levels != nil else { return }
        notice = "Panasonic comparison is on. Check motion and bright areas on this tape."
        pendingRestore = RestoreOptions(listen:listening,adjusted:true,levels:PictureValues(contrast:112))
        restoreMonitoring()
    }
}

struct InputMenu: View {
    @ObservedObject var screen: Screen
    var compact = false
    @Environment(\.readingStyle) private var style
    private var input: String { screen.connector.rawValue + (compact ? "" : "  ·  720 × 576") }
    private var detail: String {
        let model = screen.hardware.map { "\($0.name) · USB \($0.usbID)\n" } ?? ""
        return model + "Select the capture input. Both the Panasonic and Canon use the yellow Composite input."
    }
    private var inputBadge: some View {
        HStack(spacing:7) {
            if let device = screen.hardware {
                if !compact { Image(systemName:"cable.connector").foregroundStyle(Enamel.mint).accessibilityHidden(true) }
                VStack(alignment:.leading,spacing:1) {
                    Text(compact ? device.compactName : device.name).font(style.label.bold()).lineLimit(1)
                    Text(input).font(style.note).foregroundStyle(Enamel.muted)
                }
            } else {
                Image(systemName:"cable.connector").foregroundStyle(Enamel.muted).accessibilityHidden(true)
                Text(input).lineLimit(1)
            }
            if screen.canChangeInput { Image(systemName:"chevron.down").imageScale(.small).accessibilityHidden(true) }
        }.font(.callout.weight(.medium)).fixedSize().padding(.horizontal,11).frame(minHeight:screen.hardware == nil ? 34 : style.large ? 48 : 42)
            .foregroundStyle(Enamel.type)
            .background(Enamel.light,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(Enamel.rim))
    }

    var body: some View {
        if let model = screen.hardware, !screen.canChangeInput {
            inputBadge
                .reading("Connected capture device",model.name + ", PAL " + screen.connector.rawValue + ", 720 by 576")
                .help(model.name + " · USB " + model.usbID + "\n" + input)
        } else {
        Menu {
            if let device = screen.hardware {
                Text(device.name + " · USB " + device.usbID)
                Divider()
            }
            ForEach(PALConnector.allCases,id:\.self) { input in
                Button { screen.chooseInput(input) } label: {
                    if input == screen.connector { Label(input.rawValue,systemImage:"checkmark") }
                    else { Text(input.rawValue) }
                }
            }
            Divider()
            Button("Find PAL Input") { screen.beginScan() }
                .help("Check both sockets for a steady PAL picture, starting with this one. If neither works, switch back to the original.")
            if screen.connector == .composite {
                Button("Use Panasonic Comparison") { screen.usePanasonic() }
                    .disabled(screen.decoder.values == nil || screen.levels == nil)
                    .help("Use the temporary PAL timing test and contrast 112. Check each tape separately.")
            }
        } label: { inputBadge }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize().controlSize(.regular).disabled(!screen.canChangeInput).focusable(true)
            .accessibilityLabel("PAL input, \(screen.connector.rawValue), 720 by 576")
            .accessibilityValue(screen.hardware.map { $0.name + " connected" } ?? "No active capture device")
            .help(detail)
        }
    }
}
