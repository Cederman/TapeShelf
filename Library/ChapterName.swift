// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import SwiftUI

// A native field keeps normal text editing and VoiceOver behaviour. Within
// the contact sheet Tab skips the intervening thumbnail and action buttons.
// At either end AppKit resumes the window's normal key view loop.
struct ChapterName: NSViewRepresentable {
    let model: ShelfModel
    let desk: ReviewDesk
    let rows: [ChapterChoice]
    let index: Int
    let enabled: Bool
    var onCommit: (() -> Void)? = nil
    @Environment(\.readingStyle) private var style
    private var row: ChapterChoice { rows[index] }

    // AppKit sends controlTextDidBeginEditing only after the first edit.
    // Clicking or tabbing into the field already selects this chapter.
    private final class TitleField: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { (delegate as? Coordinator)?.owner.applyFocus(to:self) }
        }
        override func becomeFirstResponder() -> Bool {
            let accepted = super.becomeFirstResponder()
            if accepted { (delegate as? Coordinator)?.selectRow(self) }
            return accepted
        }
        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with:event)
            if currentEditor() != nil { (delegate as? Coordinator)?.selectRow(self) }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: ChapterName
        init(_ value: ChapterName) { owner = value }

        func selectRow(_ field: NSTextField) {
            owner.desk.titleField = field
            if owner.enabled && owner.desk.checkingStart != nil { owner.desk.checkingStart = nil }
            if owner.enabled && owner.desk.chapterID != owner.row.id { owner.desk.chapterID = owner.row.id }
        }
        func controlTextDidBeginEditing(_ note: Notification) {
            if let field = note.object as? NSTextField { selectRow(field) }
        }
        func controlTextDidChange(_ note: Notification) {
            guard owner.enabled, let field = note.object as? NSTextField else { return }
            owner.desk.pendingName = (owner.row.approval.id,field.stringValue)
        }
        func controlTextDidEndEditing(_ note: Notification) {
            let desk = owner.desk
            if desk.pendingName?.id == owner.row.approval.id { desk.saveName(owner.model) }
        }
        func control(_ control: NSControl,textView: NSTextView,doCommandBy command: Selector) -> Bool {
            let desk = owner.desk
            if command == #selector(NSResponder.cancelOperation(_:)) {
                desk.pendingName = nil
                desk.issue = nil
                textView.string = owner.row.title
                control.window?.makeFirstResponder(nil)
                return true
            }
            let delta: Int
            switch command {
            case #selector(NSResponder.insertTab(_:)): delta = 1
            case #selector(NSResponder.insertBacktab(_:)): delta = -1
            case #selector(NSResponder.insertNewline(_:)): delta = 0
            default: return false
            }
            guard desk.saveName(owner.model) else { return true }
            let next = owner.index+delta
            guard owner.rows.indices.contains(next) else { return false }
            if delta == 0 {
                if owner.enabled, control.window?.makeFirstResponder(nil) == true { owner.onCommit?() }
            } else { desk.focusChapter(owner.rows[next].id) }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = TitleField()
        field.delegate = context.coordinator
        field.cell?.allowsUndo = true
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.bezelStyle = .roundedBezel
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        field.setContentHuggingPriority(.defaultLow,for:.horizontal)
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.owner = self
        field.font = .systemFont(ofSize:style.large ? 15 : 13,weight:.medium)
        field.isEditable = enabled
        field.isEnabled = enabled
        field.toolTip = row.title
        field.setAccessibilityLabel("Chapter \(index+1) of \(rows.count), title at " + Spoken.time(row.atMS,precise:true))
        field.setAccessibilityHelp("Tab saves and moves to the next title. Return saves and moves to this chapter’s controls.")
        if field.currentEditor() == nil {
            field.stringValue = desk.pendingName?.id == row.approval.id ? desk.pendingName?.text ?? row.title : row.title
        }
        applyFocus(to:field)
    }
    private func applyFocus(to field: NSTextField) {
        guard enabled, let request = desk.focus, request.id == row.id, request.request != desk.consumedFocus else { return }
        DispatchQueue.main.async { [weak field,weak desk] in
            guard let desk, let field, field.isEnabled, field.isEditable, let window = field.window, desk.focus == request,
                  desk.consumedFocus != request.request, window.makeFirstResponder(field) else { return }
            desk.consumedFocus = request.request
            field.scrollToVisible(field.bounds.insetBy(dx:0,dy:-8))
            field.selectText(nil)
            if NSWorkspace.shared.isVoiceOverEnabled {
                field.setAccessibilityFocused(true)
                NSAccessibility.post(element:field,notification:.focusedUIElementChanged)
            }
        }
    }
}
