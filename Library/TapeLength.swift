// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

// The digitizer sees PAL picture and sound, never the cassette counter.
// These are nominal label times. Changing a label cannot arm a stop timer.
struct TapeLength: Equatable, Codable {
    enum Format: String, CaseIterable, Codable {
        case vhs = "VHS", compact = "VHS-C", eight = "Video8 / Hi8", dv = "MiniDV", custom = "Custom"

        var lengths: [Int] {
            switch self {
            case .vhs: return [30,60,90,120,150,180,240,300]
            case .compact: return [30,45,60]
            case .eight: return [30,60,90,120]
            case .dv: return [30,60,80]
            case .custom: return []
            }
        }

        var common: Int {
            switch self {
            case .vhs: return 180
            case .compact: return 45
            case .eight: return 90
            case .dv, .custom: return 60
            }
        }

        func label(_ minutes: Int) -> String {
            switch self {
            case .vhs: return "E-\(minutes)"
            case .compact: return "EC-\(minutes)"
            case .eight: return "P5-\(minutes)"
            case .dv: return "MiniDV \(minutes)"
            case .custom: return "\(minutes) min"
            }
        }
    }

    var format = Format.vhs
    var minutes = 180
    var lp = false
    var valid: Bool {
        format == .custom ? !lp && (1...1440).contains(minutes) : format.lengths.contains(minutes)
    }
    var name: String { format.label(minutes) + (format == .custom ? "" : lp ? " LP" : " SP") }
    var duration: Int {
        guard valid else { return 0 }
        return minutes * (lp ? (format == .dv ? 90_000 : 120_000) : 60_000)
    }

    func remaining(after ms: Int) -> String {
        let left = max(0,duration-max(0,ms))
        if left == 0 { return "Past estimate" }
        if left < 60_000 { return "<1 min left" }
        let minutes = (left+59_999)/60_000
        return minutes < 60 ? "≈ \(minutes) min left" : String(format:"≈ %d h %02d min left",minutes/60,minutes%60)
    }

    static let preference = "TapeShelfTapeLength"
    static func saved(in defaults: UserDefaults?) -> Self? {
        guard let data = defaults?.data(forKey:preference),
              let value = try? JSONDecoder().decode(Self.self,from:data), value.valid else { return nil }
        return value
    }
}

struct TapeLengthButton: View {
    // All three hosts already observe the recorder. Give this button just
    // the label it needs, so packet updates don't redraw a minute estimate.
    let screen: Screen
    private let choice: TapeLength?
    private let remaining: String?
    @State private var open = false

    init(screen: Screen, elapsed: Int? = nil) {
        self.screen = screen
        let saved = screen.tapeLength
        choice = saved
        remaining = elapsed.flatMap { saved?.remaining(after:$0) }
    }

    var body: some View {
        let detail = remaining ?? choice?.name
        return Button { open = true } label: {
            HStack(spacing:5) {
                Image(systemName:"film")
                ViewThatFits(in:.horizontal) {
                    if let choice, let remaining {
                        Text("\(choice.name) · \(remaining)").fixedSize()
                    }
                    HStack(spacing:4) {
                        Text(detail ?? "Set tape length")
                        Image(systemName:"chevron.down").font(.caption2)
                    }.fixedSize()
                    Text(detail ?? "Tape").fixedSize()
                    Image(systemName:"chevron.down").font(.caption2)
                }
            }.font(.callout.weight(.medium)).monospacedDigit()
        }
        .buttonStyle(InstrumentButton(compact:true))
        .accessibilityLabel("Set tape length")
        .accessibilityValue([choice?.name,remaining].compactMap { $0 }.joined(separator:", "))
        .help((detail.map { $0 + ". " } ?? "") + "Set tape length to estimate the time left. This never stops recording.")
        .popover(isPresented:$open) {
            TapeLengthMenu(screen:screen,selection:choice ?? TapeLength())
        }
    }
}

struct TapeLengthMenu: View {
    @ObservedObject var screen: Screen
    @Environment(\.dismiss) private var dismiss
    @State var selection: TapeLength
    @State private var custom = ""
    var body: some View {
        var result = selection
        if result.format == .custom { result.minutes = Int(custom) ?? 0 }
        let estimate = result
        return VStack(alignment:.leading,spacing:13) {
            Text("Set tape length").font(Paper.title(20)).tapeHeading()
            Text("Match the label on the cassette and the speed it was recorded at.").fixedSize(horizontal:false,vertical:true)
            Picker("Tape",selection:Binding(get:{ selection.format },set:{ type in
                selection = TapeLength(format:type,minutes:type.common)
            })) {
                ForEach(TapeLength.Format.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }
            if selection.format == .custom {
                HStack {
                    Text("Total time")
                    TextField("Minutes",text:$custom).textFieldStyle(.roundedBorder)
                    Text("min")
                }
                if !estimate.valid { Text("Enter 1 to 1,440 minutes.").font(.callout).foregroundStyle(Enamel.gold) }
            } else {
                Picker("Label",selection:$selection.minutes) {
                    ForEach(selection.format.lengths,id:\.self) { m in
                        Text("\(selection.format.label(m))  ·  \(m) min").tag(m)
                    }
                }
                Picker("Speed",selection:$selection.lp) {
                    Text("SP · Standard").tag(false)
                    Text("LP · Long play").tag(true)
                }.pickerStyle(.segmented)
            }
            if estimate.valid {
                let elapsed = screen.hasCapture ? screen.capture?.receivedMS ?? 0 : 0
                Text("\(estimate.duration / 60_000) min total  ·  \(estimate.remaining(after:elapsed))")
                    .font(.headline).monospacedDigit().foregroundStyle(Enamel.mint)
            }
            Text("Assumes you started at the beginning. Blank tape counts too. This estimate never stops recording.")
                .font(.callout).foregroundStyle(Sleeve.muted).fixedSize(horizontal:false,vertical:true)
            HStack {
                if screen.tapeLength != nil {
                    Button("Clear") { screen.tapeLength = nil; dismiss() }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Estimate") { screen.tapeLength = estimate; dismiss() }
                    .keyboardShortcut(.defaultAction).buttonStyle(DeckButton(finish:.primary,compact:true))
                    .disabled(!estimate.valid)
            }
        }.frame(width:328).padding(18).background(Sleeve.paper).foregroundStyle(Sleeve.ink)
            .environment(\.colorScheme,.dark)
            .onAppear { if selection.format == .custom { custom = String(selection.minutes) } }
    }
}
