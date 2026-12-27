// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

struct UpdateNotice: View {
    let label: String
    let version: String
    let symbol: String
    let show: (() -> Void)?
    @Environment(\.readingStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focused: Bool
    @State private var hovered = false

    private var badge: some View {
        HStack(spacing:5) {
            Image(systemName:symbol)
                .accessibilityHidden(true)
            Text(label)
        }
        .font(.system(size:style.large ? 13 : 12,weight:.semibold))
        .foregroundStyle(hovered ? Enamel.type : Enamel.mint)
        .padding(.horizontal,10).frame(height:23)
        .background(Capsule().fill(Color(red:0.07,green:hovered ? 0.30 : 0.22,blue:0.22)))
        .overlay(Capsule().strokeBorder(Enamel.mint.opacity(style.strong ? 1 : 0.26)))
    }

    private func button(show: @escaping () -> Void) -> some View {
        let control = Button(action:show) { badge.contentShape(Capsule()) }
            .buttonStyle(TapeTabKey(radius:12))
            .focusable(true).focused($focused).tapeFocus(focused,radius:12)
            .onHover { hovered = $0 }
            .animation(reduced ? nil : .easeOut(duration:0.12),value:hovered)
        let name = version.isEmpty ? label : label + ", Tape Shelf " + version
        let help = version.isEmpty ? label : "Tape Shelf " + version
        return control.accessibilityLabel(name)
            .accessibilityHint("Show update options")
            .help(help + " · Show update options")
    }

    var body: some View {
        Group {
            if let show { button(show:show) }
            else { badge }
        }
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
    private var lastCheck: some View {
        HStack(spacing:12) {
            explanation(model.checkNote ?? model.checked)
            Spacer(minLength:0)
            Button("Check Now") { model.check() }
                .buttonStyle(PaperKey(compact:true,emphasized:model.emphasizeCheck)).fixedSize()
                .accessibilityHint("Check GitHub again without changing your update settings")
                .help("Check GitHub for a newer version now")
        }
    }
    @ViewBuilder private var status: some View {
        switch model.phase {
        case .installGuide:
            title("Finish installing Tape Shelf", "folder")
            explanation("Quit this copy, then drag the striped app icon onto Applications in the installer. Eject the disk and open Tape Shelf from Applications.")
            explanation("If you can’t save changes there, use the Applications folder in your home folder.")
        case .setup:
            title("Keep Tape Shelf up to date?", "arrow.triangle.2.circlepath")
            explanation("Tape Shelf can download signed updates in the background and install them when you quit. Your recordings stay on this Mac.")
            explanation("Use the GitHub account that accepted the invitation to TapeShelf.")
        case .idle,.checking:
            title("Checking GitHub…","arrow.triangle.2.circlepath")
            explanation("Looking for a new version of Tape Shelf.")
        case .current:
            title("Matches the latest GitHub release","checkmark.circle.fill")
            lastCheck
        case .local(let difference):
            let latest = "Latest on GitHub  ·  \(difference.version)  ·  Build \(difference.build)"
            switch difference.reason {
            case .higherBuild, .changes:
                title("Local build ahead","arrow.up.circle")
                explanation(latest)
                if difference.reason == .changes {
                    explanation("Same build number, with newer changes on this Mac.")
                }
            case .different:
                title("Different local build","arrow.triangle.branch")
                explanation(latest)
                explanation("The build numbers match, but the code differs.")
            case .unknown:
                title("Same build number","info.circle")
                explanation(latest)
                explanation("This copy has no source history to compare.")
            }
            lastCheck
        case .signIn:
            title("Sign in to get private updates","person.crop.circle")
            explanation("Use the account that accepted your invitation. GitHub CLI asks for access to private repositories, organisation membership and gists. You can also download updates from Releases in your browser.")
        case .authorizing(let code):
            if let code {
                title("Connect your GitHub account","key")
                Text(code).font(.system(size:style.large ? 26 : 23,weight:.semibold,design:.monospaced))
                    .tracking(2).foregroundStyle(Enamel.mint).textSelection(.enabled)
                explanation("Paste this code at github.com/login/device with ⌘V. Once you approve GitHub CLI, you can return here.")
            } else {
                title("Getting your sign-in code…","key")
                explanation("You’ll use the code in your browser.")
            }
        case .available(let version,let bytes):
            title("Tape Shelf \(version) is available","arrow.down.circle.fill")
            let size = ByteCountFormatter.string(fromByteCount:Int64(bytes),countStyle:.file)
            explanation(model.blocked ? busy : "The download is \(size). You can keep working and decide when to restart.")
            lastCheck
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
            lastCheck
        case .reconnect(let reason):
            title("Can’t reach the private release","person.crop.circle")
            explanation(reason)
        case .help(let reason):
            title("Update paused","info.circle")
            explanation(reason)
        }
    }
    private var busy: String {
        "You can keep working. When you finish recording, exporting or reviewing, click Check Now."
    }
    private var preferenceHelp: String {
        switch model.preference {
        case .manual: return "Choose Check for Updates from the Tape Shelf menu whenever you like."
        case .notify: return "Tape Shelf checks every 12 hours when idle. Look for Update available in the title bar."
        case .install: return "Tape Shelf checks every 12 hours when idle. It downloads updates in the background and installs them when you quit."
        }
    }
    @ViewBuilder private var actions: some View {
        HStack(spacing:9) {
            if !simplified {
                Button("Releases",action:model.openReleases)
                    .help("Open the private releases page on GitHub")
            }
            Spacer()
            Button(cancelTitle,action:model.dismiss).keyboardShortcut(.cancelAction)
            switch model.phase {
            case .installGuide:
                Button("Show in Finder",action:model.showInFinder).buttonStyle(PaperKey(emphasized:true))
            case .setup:
                Button("Enable Automatic Updates",action:model.enableAutomaticUpdates).buttonStyle(PaperKey(emphasized:true))
            case .authorizing(.some):
                Button("Copy Code & Open GitHub",action:model.openAuthorization).buttonStyle(PaperKey(emphasized:true))
            case .signIn:
                Button("Sign In with GitHub") { model.check(signIn:true) }.buttonStyle(PaperKey(emphasized:true))
            case .available:
                Button("Download Update",action:model.download).buttonStyle(PaperKey(emphasized:true)).disabled(model.blocked)
            case .ready:
                Button("Update & Reopen",action:model.installAndReopen).buttonStyle(PaperKey(emphasized:true)).disabled(model.blocked)
            case .reconnect:
                Button("Sign In",action:model.requestSignIn)
                Button("Try Again") { model.check() }.buttonStyle(PaperKey(emphasized:true))
            case .help:
                Button("Try Again") { model.check() }.buttonStyle(PaperKey(emphasized:true))
            default: EmptyView()
            }
        }.buttonStyle(PaperKey())
    }
    private var simplified: Bool {
        switch model.phase {
        case .setup, .installGuide, .authorizing: return true
        default: return false
        }
    }
    private var cancelTitle: String {
        switch model.phase {
        case .setup: return "Not Now"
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
                if !simplified {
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
                }
                actions.padding(.top,7)
            }.padding(.horizontal,24).padding(.top,5).padding(.bottom,22)
        }
        .frame(width:style.large ? 517 : 474)
        .foregroundStyle(Enamel.type).background(Paper.base)
    }
}
