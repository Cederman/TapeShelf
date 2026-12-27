// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

enum StoragePreferences {
    private static let key = "TapeShelfFreeSpaceGB"
    static var savedGB: Int {
        #if PREVIEW_TEST
        return 2
        #else
        let value = UserDefaults.standard.integer(forKey:key)
        return StorageBudget.reserveGB.contains(value) ? value : 2
        #endif
    }
    static func save(_ value: Int) {
        #if !PREVIEW_TEST
        if StorageBudget.reserveGB.contains(value) { UserDefaults.standard.set(value,forKey:key) }
        #endif
    }
}

@MainActor extension Screen {
    // Keep an unconfirmed folder and reserve out of the one-click recording path.
    var plannedFolder: URL? { choice.folder ?? destination }
    var plannedReserveGB: Int {
        get { choice.reserveGB ?? storageReserveGB }
        set { choice.reserveGB = newValue }
    }
    var storageChanged: Bool { plannedFolder != destination || plannedReserveGB != storageReserveGB }
    private func reserveBytes(_ gb: Int) -> Int64 {
        Int64(StorageBudget.reserveGB.contains(gb) ? gb : 2) * 1_000_000_000
    }
    var spaceToKeep: Int64 { reserveBytes(storageReserveGB) }
    var recordingBudget: StorageBudget? { capacity.map { StorageBudget(free:$0,reserve:reserveBytes(plannedReserveGB)) } }
    var plannedSeconds: Int { choice.seconds > 0 ? choice.seconds : max(1,min(1440,choice.planMinutes))*60 }
    var canPlan: Bool {
        allowsNewRecordings && !hasCapture && !archiveWindow && !routing && scan == nil && backgroundWork == nil && exportJob == nil
    }

    func applyStorage() {
        if let folder = choice.folder { destination = folder }
        if let reserve = choice.reserveGB { storageReserveGB = reserve }
    }

    func saveStorage() {
        guard archiveWindow, !hasCapture, storageChanged, plannedFolder != nil, recordingBudget != nil else { return }
        applyStorage()
        cancelSetup()
    }

    // A removable disk can take seconds to answer. Show the planner now,
    // ignore stale results and let only one periodic probe run at a time.
    func refreshCapacity(periodic: Bool = false,
                         probe: @escaping @Sendable (URL) throws -> Int64 = { try LocalStore.free($0) }) {
        guard !periodic || !capacityPending else { return }
        capacityTicket &+= 1
        let token = capacityTicket
        if !periodic { capacity = nil }
        guard let folder = plannedFolder else { capacityPending = false; return }
        capacityPending = true
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority:.utility) { Result { try probe(folder) } }.value
            guard let self, self.capacityTicket == token else { return }
            self.capacityPending = false
            guard self.archiveWindow, self.plannedFolder == folder else { return }
            switch result {
            case .success(let bytes):
                if self.capacity == nil { self.notice = nil }
                if self.capacity != bytes { self.capacity = bytes }
            case .failure(let error):
                self.capacity = nil
                self.notice = error.localizedDescription
            }
        }
    }

    func pollSetupSpace() async {
        while archiveWindow && !Task.isCancelled {
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            guard archiveWindow, !Task.isCancelled else { return }
            refreshCapacity(periodic:true)
        }
    }
}

struct StoragePlanner: View {
    @ObservedObject var screen: Screen
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var seconds: Int { screen.plannedSeconds }
    private var need: Int64 { StorageBudget.mediaBytes(seconds:seconds) }
    private var expected: String { StorageText.size(need) }
    @ViewBuilder private var selectors: some View {
        HStack(spacing:8) {
            if screen.choice.seconds == 0 {
                Picker("Plan for",selection:$screen.choice.planMinutes) {
                    ForEach([5,10,15,20,30,45,60,90,120,150,180,210,240,300,360,480,720],id:\.self) { m in
                        Text(StorageText.duration(m*60)).tag(m)
                    }
                }.fixedSize().help("Estimate disk space. Choose Limit to set a timer.")
            } else {
                Label("Limit · " + StorageText.duration(seconds),systemImage:"timer").font(style.label.bold()).fixedSize()
            }
            Spacer(minLength:0)
            Picker("Keep free",selection:$screen.plannedReserveGB) {
                ForEach(StorageBudget.reserveGB,id:\.self) { value in Text("\(value) GB").tag(value) }
            }.fixedSize().help("Applies to future recordings, including Record Now. Tape Shelf sets aside extra space to finish checking files.")
        }
    }

    private func comparison(_ b: StorageBudget) -> some View {
        let fits = b.requirement(seconds:seconds) <= b.free
        let color = fits ? Enamel.mint : Enamel.gold
        let fraction = min(1,Double(need)/Double(max(1,b.available)))
        let message = !b.mayRecord ? b.refusal : fits ?
            "Fits with " + StorageText.size(b.available-need) + " to spare." :
            "Free up " + StorageText.size(b.requirement(seconds:seconds)-b.free) + " more or plan a shorter recording."
        return VStack(alignment:.leading,spacing:9) {
            HStack(alignment:.firstTextBaseline,spacing:8) {
                Text("≈ " + expected).font(Paper.title(20))
                Text("for " + StorageText.duration(seconds)).font(style.label).foregroundStyle(Enamel.muted)
                Spacer(minLength:3)
                Text(StorageText.perMinute(StorageBudget.planningRate*60)).font(style.label.bold())
            }.monospacedDigit().fixedSize(horizontal:false,vertical:true)
            GeometryReader { geo in
                Capsule().fill(Enamel.rim).overlay(alignment:.leading) {
                    Capsule().fill(LinearGradient(colors:[color.opacity(0.65),color],startPoint:.leading,endPoint:.trailing))
                        .frame(width:max(0,geo.size.width*fraction))
                }
            }.frame(height:7).accessibilityHidden(true)
                .animation(reduced ? nil : .easeInOut(duration:0.26),value:fraction)
            HStack {
                Label(message,systemImage:fits ? "checkmark.circle.fill" : "internaldrive")
                    .foregroundStyle(color).font(style.label.weight(.semibold))
                    .fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
                if b.mayRecord {
                    Text("≈ " + StorageText.duration(b.seconds) + " available")
                        .foregroundStyle(Enamel.muted).font(style.note).monospacedDigit().fixedSize()
                }
            }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Label("Storage",systemImage:"internaldrive").font(style.title).tapeHeading()
                Spacer()
                if let b = screen.recordingBudget {
                    Text(StorageText.size(b.free) + " free").font(style.label).monospacedDigit().foregroundStyle(Enamel.muted)
                }
                Button { screen.refreshCapacity() } label: { Image(systemName:"arrow.clockwise") }
                    .buttonStyle(InstrumentButton(compact:true)).accessibilityLabel("Refresh disk space")
                    .disabled(screen.capacityPending)
                    .help("Check the selected disk again")
            }
            selectors
            if let b = screen.recordingBudget { comparison(b) }
            else if screen.capacityPending {
                Text("≈ \(expected) for \(StorageText.duration(seconds)). Checking free space…")
                    .foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
            }
            else {
                Text("≈ \(expected) for \(StorageText.duration(seconds)). Choose a local folder to check free space.")
                    .foregroundStyle(Enamel.gold).fixedSize(horizontal:false,vertical:true)
            }
            Text((screen.choice.seconds == 0 ? "The estimate won’t stop recording. Use Limit to set a timer. " : "This estimate uses your time limit. ") + "Recordings stop early to leave \(screen.plannedReserveGB) GB free plus at least 1 GB for file checks.")
                .font(style.note).foregroundStyle(Enamel.muted).lineSpacing(1.5)
                .fixedSize(horizontal:false,vertical:true)
        }.padding(14).background(Enamel.light,in:RoundedRectangle(cornerRadius:12))
            .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(style.edge,lineWidth:style.stroke))
    }
}

struct SpaceReadout: View {
    let progress: CaptureProgress
    @Environment(\.readingStyle) private var style
    @State private var details = false
    private var measured: String { progress.checkedBytesPerMinute.map(StorageText.perMinute) ?? "Measuring…" }
    private var checked: String { StorageText.size(progress.checkedBytes) }
    private var eta: String? {
        guard let safe = progress.remainingSeconds else { return nil }
        return StorageText.duration(progress.lowSpace ? safe : progress.estimatedSeconds ?? safe)
    }
    private var summary: String {
        if progress.stoppedForSpace { return "Disk limit reached" }
        if progress.done || progress.phase == .finishing { return checked + " checked" }
        return eta.map { "Disk · ≈ " + $0 + " left" } ?? "Storage"
    }
    private var explanation: String {
        var lines = [checked + " in checked parts",measured]
        if let b = progress.storage {
            lines.append(StorageText.size(b.free) + " free on the recording disk")
            lines.append("Keeping " + StorageText.size(b.reserve) + " free, plus " + StorageText.size(b.workspace) + " for closing files")
            if !progress.done { lines.append("Conservative estimate " + StorageText.duration(b.seconds)) }
        }
        return lines.joined(separator:"\n")
    }

    var body: some View {
        Button { details.toggle() } label: {
            ViewThatFits(in:.horizontal) {
                Label(summary,systemImage:"internaldrive").fixedSize()
                Text(summary).fixedSize()
                Image(systemName:"internaldrive")
            }
            .font(style.label.weight(.medium).monospacedDigit())
            .foregroundStyle(progress.lowSpace && !progress.done ? Enamel.gold : Enamel.muted)
        }.buttonStyle(InstrumentButton(compact:true))
            .accessibilityLabel("Recording storage").accessibilityValue(summary + ". " + explanation)
            .help(explanation)
            .popover(isPresented:$details) {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        Text("Recording storage").font(Paper.title(19)).tapeHeading()
                        Spacer()
                        Button { details = false } label: { Image(systemName:"xmark.circle") }
                            .buttonStyle(InstrumentButton(compact:true)).accessibilityLabel("Close storage details")
                            .keyboardShortcut(.cancelAction)
                    }
                    LabeledContent("Checked parts",value:checked)
                    LabeledContent("Average per minute",value:measured)
                    if !progress.done { LabeledContent("Input awaiting checks",value:StorageText.size(progress.stagingBytes)) }
                    if let b = progress.storage {
                        Divider()
                        LabeledContent("Free at last check",value:StorageText.size(b.free))
                        LabeledContent("Keep free",value:StorageText.size(b.reserve))
                        LabeledContent("Finishing allowance",value:StorageText.size(b.workspace))
                        if !progress.done && progress.phase != .finishing {
                            LabeledContent("Conservative time left",value:StorageText.duration(b.seconds))
                            if let estimate = progress.estimatedSeconds {
                                LabeledContent("At recent sizes",value:"≈ " + StorageText.duration(estimate))
                            }
                        }
                    }
                    Text("The average includes checked video, audio and part indexes. Recent estimates add 25% for larger files. Free space can change as other apps write to the disk.")
                        .font(style.note).foregroundStyle(Enamel.muted).fixedSize(horizontal:false,vertical:true)
                }.monospacedDigit().frame(width:330).padding(18).background(Enamel.face)
                    .foregroundStyle(Enamel.type).environment(\.colorScheme,.dark)
            }
    }
}
