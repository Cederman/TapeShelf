// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

struct UpdateNotice: View {
    let label: String
    let version: String
    let ready: Bool
    let show: () -> Void
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focused: Bool
    @State private var hovered = false

    var body: some View {
        Button(action:show) {
            HStack(spacing:5) {
                Image(systemName:ready ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                    .accessibilityHidden(true)
                Text(label)
            }
            .font(.system(size:style.large ? 13 : 12,weight:.semibold))
            .foregroundStyle(hovered ? Enamel.type : Enamel.mint)
            .padding(.horizontal,10).frame(height:23)
            .background(Capsule().fill(Color(red:0.07,green:hovered ? 0.30 : 0.22,blue:0.22)))
            .overlay(Capsule().strokeBorder(Enamel.mint.opacity(style.strong ? 1 : 0.26)))
            .contentShape(Capsule())
        }
        .buttonStyle(TapeTabKey(radius:12))
        .focusable(true).focused($focused).tapeFocus(focused,radius:12)
        .onHover { hovered = $0 }
        .animation(reduced ? nil : .easeOut(duration:0.12),value:hovered)
        .accessibilityLabel(label + ", Tape Shelf " + version)
        .accessibilityHint("Show update options")
        .help("Tape Shelf " + version + " · Show update options")
        .fixedSize().padding(.horizontal,9).frame(height:28)
    }
}

struct UpdateSheet: View {
    @ObservedObject var model: TapeUpdates
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @ViewBuilder private func title(_ text: String, _ symbol: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName:symbol).symbolEffect(.rotate,options:.repeating,isActive:model.phase == .checking && !reduced)
        }
            .foregroundStyle(Enamel.type,Sleeve.teal).font(style.title)
            .fixedSize(horizontal:false,vertical:true)
            .accessibilityAddTraits(.isHeader)
    }
    private func explanation(_ text: String) -> some View {
        Text(text).font(style.label).foregroundStyle(Enamel.muted)
            .fixedSize(horizontal:false,vertical:true)
    }
    @ViewBuilder private var status: some View {
        switch model.phase {
        case .idle,.checking:
            title("Checking GitHub…","arrow.triangle.2.circlepath")
            explanation("Looking for a newer version in the private repository.")
        case .current:
            title("Tape Shelf is up to date","checkmark.circle.fill")
            explanation(model.checked)
        case .signIn:
            title("Sign in to get private updates","person.crop.circle")
            explanation("Use the account that accepted your invitation. GitHub CLI requests access to private repositories, organisation membership and gists. Prefer to skip this? Download the app from Releases.")
        case .authorizing(let code):
            if let code {
                title("Enter this code on GitHub","key")
                HStack(spacing:18) {
                    Text(code).font(.system(size:22,weight:.semibold,design:.monospaced)).textSelection(.enabled)
                    Link("Open GitHub",destination:TapeUpdates.authorize).font(style.label)
                }
                explanation("Confirm the code at github.com/login/device. This window updates when you finish.")
            } else {
                title("Getting your sign-in code…","key")
                explanation("GitHub will open in your browser.")
            }
        case .available(let version,let bytes):
            title("Tape Shelf \(version) is available","arrow.down.circle.fill")
            let size = ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file)
            explanation(model.blocked ? busy : "The download is \(size). You can keep working and decide when to restart.")
        case .downloading(let fraction):
            title(fraction >= 1 ? "Checking the download…" : "Downloading Tape Shelf","arrow.down.circle")
            HStack(spacing:12) {
                ProgressView(value:fraction).tint(Sleeve.teal)
                    .accessibilityLabel("Download progress")
                Text(fraction,format:.percent.precision(.fractionLength(0)))
                    .font(style.code).monospacedDigit().foregroundStyle(Sleeve.teal)
            }
        case .ready(let version):
            title("Tape Shelf \(version) is ready","checkmark.seal.fill")
            explanation(model.blocked ? busy : model.automatic ? "Restart now or keep working. Tape Shelf will install the update when you quit." : "Restart to use the new version. If you quit first, you’ll need to download it again.")
        case .reconnect(let reason):
            title("Can’t reach the private release","person.crop.circle")
            explanation(reason)
        case .help(let reason):
            title("Update paused","info.circle")
            explanation(reason)
        }
    }
    private var busy: String {
        "Finish recording or exporting and close any open review. Then click the update button in the title bar."
    }
    private var preferenceHelp: String {
        switch model.preference {
        case .manual: return "Choose Check for Updates from the Tape Shelf menu whenever you like."
        case .notify: return "Tape Shelf checks twice a day when idle. You’ll see a button in the title bar when there’s an update."
        case .install: return "Tape Shelf checks twice a day when idle and downloads updates in the background. Installation waits until you quit."
        }
    }
    @ViewBuilder private var actions: some View {
        HStack(spacing:9) {
            Button("Releases",action:model.openReleases)
                .help("Open the private releases page on GitHub")
            Spacer()
            Button(cancelTitle,action:model.dismiss).keyboardShortcut(.cancelAction)
            switch model.phase {
            case .signIn:
                Button("Sign In with GitHub") { model.check(signIn:true) }.buttonStyle(PaperKey(emphasized:true))
            case .available:
                Button("Download Update",action:model.download).buttonStyle(PaperKey(emphasized:true)).disabled(model.blocked)
            case .ready:
                Button("Update & Reopen",action:model.installAndReopen).buttonStyle(PaperKey(emphasized:true)).disabled(model.blocked)
            case .reconnect:
                Button("Sign In") { model.check(signIn:true) }
                Button("Try Again") { model.check() }.buttonStyle(PaperKey(emphasized:true))
            case .help:
                Button("Try Again") { model.check() }.buttonStyle(PaperKey(emphasized:true))
            default: EmptyView()
            }
        }.buttonStyle(PaperKey())
    }
    private var cancelTitle: String {
        switch model.phase {
        case .authorizing: return "Cancel"
        case .ready,.available: return "Later"
        case .downloading, .checking: return "Hide"
        default: return "Done"
        }
    }
    var body: some View {
        VStack(spacing:0) {
            ZStack(alignment:.leading) {
                Landscape(painting:.lake,alignment:.init(x:0.72,y:0.44),animate:false)
                    .overlay(LinearGradient(stops:[.init(color:Paper.base,location:0.24),
                                                   .init(color:Paper.base.opacity(0.82),location:0.46),
                                                   .init(color:.clear,location:0.83)],startPoint:.leading,endPoint:.trailing))
                VStack(alignment:.leading,spacing:6) {
                    Text("Tape Shelf").font(style.pageTitle).tapeHeading()
                    Text(model.version).font(style.label).foregroundStyle(Enamel.muted)
                }.padding(.leading,24)
            }.frame(height:104).clipped()
            VStack(alignment:.leading,spacing:12) {
                VStack(alignment:.leading,spacing:9) { status }
                    .frame(maxWidth:.infinity,minHeight:style.large ? 134 : 116,alignment:.leading)
                Divider()
                HStack {
                    Text("On this Mac").font(style.body.weight(.medium))
                    Spacer()
                    Picker("Updates on this Mac",selection:$model.preference) {
                        ForEach(TapeUpdates.Preference.allCases,id:\.self) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }.labelsHidden().pickerStyle(.menu).fixedSize()
                        .accessibilityHint(preferenceHelp)
                }
                explanation(preferenceHelp)
                    .frame(maxWidth:.infinity,minHeight:style.large ? 52 : 42,alignment:.topLeading)
                actions.padding(.top,7)
            }.padding(.horizontal,24).padding(.top,5).padding(.bottom,22)
        }
        .frame(width:style.large ? 517 : 474)
        .foregroundStyle(Enamel.type).background(Paper.base)
    }
}
