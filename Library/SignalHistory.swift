// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI

struct SignalHistoryPanel: View {
    @ObservedObject var screen: Screen
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HistoryCard(history:DeliveryHistory(screen.recent),blank:screen.visibleHint) { dismiss() }
    }
}

struct HistoryCard: View {
    let history: DeliveryHistory
    var blank: BlankReading? = nil
    var close: () -> Void
    private func lane(_ label: String, _ detail: String, _ alternative: String,
                      _ level: @escaping (MonitorSnapshot) -> Double?) -> some View {
        HStack(spacing:10) {
            Text(label).font(.callout.weight(.medium)).frame(width:88,alignment:.leading)
            Canvas { context,size in
                let pitch = size.width/60
                let first = 60-history.rows.count
                for index in 0..<60 {
                    let x = CGFloat(index)*pitch
                    let value = index < first ? nil : level(history.rows[index-first])
                    let amount = CGFloat(min(1,max(0,value ?? 0)))
                    let h = value == nil ? 1 : 3 + amount*(size.height-3)
                    let ink: Color = value == nil ? Sleeve.muted.opacity(0.5) : amount == 0 ? Sleeve.red : Sleeve.teal
                    let bar = CGRect(x:x,y:size.height-h,width:max(1,pitch-1.25),height:h)
                    context.fill(Path(bar),with:.color(ink))
                }
            }.frame(height:18)
            Text(detail).font(.callout.monospacedDigit()).frame(width:98,alignment:.trailing)
        }
        .reading(label,alternative)
    }
    var body: some View {
        let s = history.summary
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Text("Signal history").font(Paper.title(20)).tapeHeading()
                Spacer()
                Text(String(format:"Last %.1f s",s.seconds)).monospacedDigit().foregroundStyle(Sleeve.muted)
                Button("Done", action:close).controlSize(.small).keyboardShortcut(.cancelAction)
            }
            Divider()
            HStack {
                Text("EARLIER").tracking(1.1)
                Spacer()
                Text("LATEST").tracking(1.1)
            }.font(.caption.weight(.semibold)).foregroundStyle(Sleeve.muted).padding(.leading,98).padding(.trailing,108)
                .accessibilityHidden(true)
            lane("PAL sync","\(history.lockedPolls) of \(history.polls)","\(history.lockedPolls) stable polls out of \(history.polls)") {
                $0.check.polls == 0 ? nil : Double($0.check.locked)/Double($0.check.polls)
            }
            lane("Video",String(format:"%.1f fps",s.seconds > 0 ? Double(s.complete)/s.seconds : 0),"\(s.complete) complete frames including \(history.idleFrames) idle frames") { $0.rate / 25 }
            lane("Audio data","\(s.windows-history.silentInput) of \(s.windows)","Audio packets in \(s.windows-history.silentInput) of \(s.windows) readings, \(history.soundFrames) sample frames") {
                $0.interval > 0 ? Double($0.samples) / ($0.interval * 48_000) : nil
            }
            lane("Audio level","\(s.audio) active","Activity above minus 55 dBFS in \(s.audio) of \(s.windows) readings") {
                $0.samples == 0 ? nil : MonitorSnapshot.levelFraction(max($0.leftRMS,$0.rightRMS))
            }
            Text("Each column covers about a second. Shorter bars show less stable sync, fewer frames or samples, or quieter sound. A dash means no reading.")
                .font(.callout).foregroundStyle(Sleeve.muted).fixedSize(horizontal:false,vertical:true)
            Divider()
            HStack {
                Text("\(s.incomplete) incomplete frame\(s.incomplete == 1 ? "" : "s")")
                Spacer()
                Text("\(history.idleFrames) idle frame\(history.idleFrames == 1 ? "" : "s")")
                Spacer()
                Text("\(s.usbErrors) USB error\(s.usbErrors == 1 ? "" : "s")")
            }.font(.callout.weight(.semibold)).monospacedDigit()
            Text(blank.flatMap { reading in reading.headline.map { $0 + ". " + reading.detail } } ?? history.message).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,minHeight:52,alignment:.topLeading)
            Text("Changing the input or picture settings clears this history.").font(.caption).foregroundStyle(Sleeve.muted)
        }
        .padding(18).frame(width:454).foregroundStyle(Sleeve.ink).background(Sleeve.paper)
        .environment(\.colorScheme,.dark)
    }
}
