// SPDX-License-Identifier: GPL-2.0-or-later
import SwiftUI
import AppKit

// The Mac does not scale fixed labels or the sizes in our paper artwork.
// Apply one preference to all windows. Never rescale the video or a still.
struct ReadingStyle: Equatable {
    static let preference = "TapeShelfLargerText"
    let large: Bool
    let strong: Bool
    var body: Font { large ? .system(size:15) : .body }
    var title: Font { large ? .system(size:16,weight:.semibold) : .headline }
    var label: Font { large ? .system(size:14) : .callout }
    var note: Font { large ? .system(size:13) : .caption }
    var code: Font { .system(size:large ? 13 : 11,weight:.medium,design:.monospaced) }
    var edge: Color { strong ? Sleeve.ink : Enamel.rim }
    var pageTitle: Font { .system(size:large ? 26 : 24,weight:.semibold) }
    var stroke: CGFloat { strong ? 2 : 1 }
}
private enum ReadingStyleKey: EnvironmentKey {
    static let defaultValue = ReadingStyle(large:false,strong:false)
}
extension EnvironmentValues {
    var readingStyle: ReadingStyle {
        get { self[ReadingStyleKey.self] }
        set { self[ReadingStyleKey.self] = newValue }
    }
}

private struct ReadingPreferences: ViewModifier {
    @AppStorage(ReadingStyle.preference) private var enlarged = false
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.legibilityWeight) private var weight
    let override: ReadingStyle?
    func body(content: Content) -> some View {
        let style = override ?? ReadingStyle(large:enlarged || size >= .xxLarge,
                                             strong:contrast == .increased || weight == .bold)
        content.environment(\.readingStyle,style)
            .environment(\.font,style.body)
            .tint(Sleeve.teal)
            .environment(\.colorScheme,.dark)
            .onAppear { FocusCues.shared.start() }
    }
}
extension View {
    func tapeAppearance(_ override: ReadingStyle? = nil) -> some View {
        modifier(ReadingPreferences(override:override))
    }
}

@MainActor final class ReadingMenu: NSObject {
    func add(to menu: NSMenu) {
        let item = menu.addItem(withTitle:"Larger Text",action:#selector(toggle(_:)),keyEquivalent:"t")
        item.target = self
        item.keyEquivalentModifierMask = [.command,.option]
        item.state = UserDefaults.standard.bool(forKey:ReadingStyle.preference) ? .on : .off
    }
    @objc private func toggle(_ sender: NSMenuItem) {
        let next = sender.state != .on
        UserDefaults.standard.set(next,forKey:ReadingStyle.preference)
        sender.state = next ? .on : .off
    }
}

// One observer for all pages. Clicking hides the outline even when the
// same control keeps focus. AppKit still handles every event.
@MainActor @Observable final class FocusCues {
    static let shared = FocusCues()
    private(set) var keyboard = false
    private var observer: Any?
    func showKeyboardFocus() {
        if !keyboard { keyboard = true }
    }

    func start() {
        guard observer == nil else { return }
        observer = NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] event in
            self?.note(event.type, key:event.type == .keyDown ? event.specialKey : nil, window:event.window)
            return event
        }
    }

    func note(_ event: NSEvent.EventType, key: NSEvent.SpecialKey? = nil, window: NSWindow? = nil) {
        switch event {
        case .leftMouseDown,.rightMouseDown,.otherMouseDown:
            if keyboard { keyboard = false }
        case .keyDown:
            // AppKit can leave the sidebar in a loop after a page swap or
            // device change. Refresh the order only when the user tabs.
            if key == .tab || key == .backTab { window?.recalculateKeyViewLoop() }
            switch key {
            case .tab,.backTab,.leftArrow,.rightArrow,.upArrow,.downArrow,.home,.end,.pageUp,.pageDown:
                showKeyboardFocus()
            default: break
            }
        default: break
        }
    }

    static func visible(_ focused: Bool) -> Bool {
        focused && (shared.keyboard || NSWorkspace.shared.isVoiceOverEnabled)
    }
}

@MainActor @propertyWrapper struct KeyFocus: DynamicProperty {
    @Environment(\.isFocused) private var focused
    var wrappedValue: Bool { FocusCues.visible(focused) }
}

// SwiftUI gives a styled menu a separate Tab stop. Open the same choices
// from that control when it receives a key instead of a click.
struct TapeMenu<Items: View, Badge: View>: View {
    let name: String
    var value = ""
    var radius: CGFloat = Enamel.radius
    var focusRequest: UUID? = nil
    @ViewBuilder let items: () -> Items
    @ViewBuilder let label: () -> Badge
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool

    var body: some View {
        Menu(content:items,label:label)
            .accessibilityLabel(name).accessibilityValue(value)
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .focusable(true).focused($focused).tapeFocus(focused,radius:radius)
            .onChange(of:focusRequest) { _,request in
                if enabled, request != nil { focused = true }
            }
            .onKeyPress(keys:[.space,.return,.downArrow],phases:.down) { key in
                guard enabled, focused, key.modifiers.isDisjoint(with:[.command,.option,.control,.shift]),
                      let control = NSApp.keyWindow?.firstResponder as? NSView else { return .ignored }
                let box = control.bounds
                let origin = NSPoint(x:box.minX,y:control.isFlipped ? box.maxY : box.minY)
                let menu = NSHostingMenu(rootView:items())
                menu.appearance = control.effectiveAppearance
                menu.popUp(positioning:nil,at:origin,in:control)
                return .handled
            }
    }
}

extension View {
    func tapeFocus(_ focused: Bool, radius: CGFloat = 7) -> some View {
        focusEffectDisabled().overlay {
            RoundedRectangle(cornerRadius:radius,style:.continuous)
                .strokeBorder(FocusCues.visible(focused) ? Enamel.gold : .clear,lineWidth:2)
                .allowsHitTesting(false).accessibilityHidden(true)
                .transaction { $0.animation = nil }
        }
    }
}

// A pressed tab acknowledges mouse-down. Selection and keyboard focus have
// fixed bounds and travel together on key repeat, even in an animated parent.
struct TapeTabKey: ButtonStyle {
    let radius: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                RoundedRectangle(cornerRadius:radius,style:.continuous)
                    .fill(.white.opacity(configuration.isPressed ? 0.12 : 0))
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
    }
}

struct PaperChoices<Item: Hashable & RawRepresentable>: View where Item.RawValue == String {
    @Environment(\.studioCommands) private var commands
    let name: String
    let options: [Item]
    @Binding var selection: Item
    var shortcuts = false
    @Environment(\.studio) private var studio
    @FocusState private var focused: Item?
    @State private var hovering: Item?
    @Environment(\.readingStyle) private var style

    private func move(_ step: Int) -> KeyPress.Result {
        guard commands.active, let focused, let i = options.firstIndex(of:focused) else { return .ignored }
        let target = options[max(0,min(i+step,options.count-1))]
        selection = target
        self.focused = target
        return .handled
    }
    private func segment(_ item: Item, index: Int) -> some View {
        let selected = item == selection
        let key = shortcuts && index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index+1))),modifiers:[.option,.command]) : nil
        let suffix = key == nil ? "" : "  ⌥⌘\(index + 1)"
        return Button {
            guard commands.active else { return }
            if focused != nil { focused = item }
            if selection != item { selection = item }
        } label: {
            Text(item.rawValue)
                .font(style.label.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal,style.large ? 8 : 10).frame(minHeight:style.large ? 31 : 29)
                .foregroundStyle(selected || hovering == item || style.strong ? Enamel.type : Enamel.muted)
                .background {
                    if selected {
                        let shape = RoundedRectangle(cornerRadius:7,style:.continuous)
                        shape.fill(Enamel.raised)
                            .overlay(shape.fill(Enamel.mint.opacity(0.10)))
                            .overlay(shape.strokeBorder(Enamel.mint.opacity(style.strong ? 0.9 : 0.18),lineWidth:1))
                            .shadow(color:.black.opacity(0.22),radius:2,y:1)
                    } else if item == hovering {
                        RoundedRectangle(cornerRadius:7).fill(.white.opacity(0.07))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(TapeTabKey(radius:7))
        .onHover { inside in
            if inside { hovering = item } else if hovering == item { hovering = nil }
        }
        .keyboardShortcut(studio == nil ? key : nil)
        .focusable(true).focused($focused,equals:item)
        .tapeFocus(focused == item)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(item.rawValue + suffix)
        .onKeyPress(keys:[.leftArrow,.rightArrow]) {
            guard $0.modifiers.isDisjoint(with:[.command,.option,.control,.shift]) else { return .ignored }
            return move($0.key == .leftArrow ? -1 : 1)
        }
    }
    var body: some View {
        HStack(spacing:1) {
            ForEach(Array(options.enumerated()),id:\.element) { index,item in
                segment(item,index:index)
            }
        }.fixedSize().padding(2).background(Enamel.night.opacity(0.97),in:RoundedRectangle(cornerRadius:9))
            .transaction { $0.animation = nil }
            .onChange(of:selection) { _,target in
                if focused != nil && focused != target { focused = target }
            }
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(style.edge,lineWidth:style.stroke).allowsHitTesting(false))
            .accessibilityElement(children:.contain)
            .accessibilityLabel(Text(name))
    }
}
