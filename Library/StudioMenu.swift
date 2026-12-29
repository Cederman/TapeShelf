// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

// Both the app and Interface Lab assemble their own menus. Keep AppKit's
// window commands available even while an inline title is being edited.
@MainActor final class StudioMenu: NSObject, NSMenuItemValidation {
    static let newIssueURL: URL = {
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "Local build"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let macOS = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let url = URL(string:"https://github.com/Cederman/TapeShelf/issues/new")!
        return url.appending(queryItems:[
            URLQueryItem(name:"title",value:"Tape Shelf issue"),
            URLQueryItem(name:"body",value:"""
                ### What happened?

                <!-- This report will be public. Leave out personal footage, file paths and credentials. -->
                <!-- What did you try, and what happened? -->

                ### Versions

                - Tape Shelf: \(version)
                - macOS: \(macOS)
                """)
        ])
    }()
    static let reportIssueTitle = "Report an Issue on GitHub"
    static let reportIssueSymbol = "arrow.up.right.square"

    private let studio: StudioState
    init(_ studio: StudioState) { self.studio = studio }

    static func windowMenu(in bar: NSMenu, for window: NSWindow) -> NSMenu {
        let menu = NSMenu(title:"Window")
        menu.addItem(withTitle:"Minimize",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m").target = window
        let item = NSMenuItem(title:"Window",action:nil,keyEquivalent:"")
        item.submenu = menu
        bar.addItem(item)
        return menu
    }

    func installHelp(in bar: NSMenu, guideTarget: AnyObject, guideAction: Selector) {
        let help = NSMenu(title:"Help")
        help.addItem(withTitle:"Tape Guide",action:guideAction,keyEquivalent:"?").target = guideTarget
        let issue = help.addItem(withTitle:Self.reportIssueTitle,action:#selector(openNewIssue),keyEquivalent:"")
        issue.target = self
        issue.image = NSImage(systemSymbolName:Self.reportIssueSymbol,accessibilityDescription:nil)
        let item = NSMenuItem(title:"Help",action:nil,keyEquivalent:"")
        item.submenu = help
        bar.addItem(item)
        NSApp.helpMenu = help
    }

    func install(in bar: NSMenu, application: NSMenu, name: String) {
        application.addItem(withTitle:"CRT Sound Effects",action:#selector(toggleSound),keyEquivalent:"").target = self
        application.addItem(.separator())
        application.addItem(withTitle:"Hide " + name,action:#selector(NSApplication.hide(_:)),keyEquivalent:"h").target = NSApp
        let edit = NSMenu(title:"Edit")
        edit.addItem(withTitle:"Undo",action:#selector(undoEdit),keyEquivalent:"z").target = self
        let redo = edit.addItem(withTitle:"Redo",action:#selector(redoEdit),keyEquivalent:"z")
        redo.keyEquivalentModifierMask = [.command,.shift]
        redo.target = self
        edit.addItem(.separator())
        for (name,sel,key) in [("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(sel),keyEquivalent:key)
        }
        let item = NSMenuItem(title:"Edit",action:nil,keyEquivalent:"")
        item.submenu = edit
        bar.addItem(item)

        // These keys belong to the visible Archive, even when macOS has
        // kept a shortcut from a different project or the shelf behind it.
        let archive = NSMenu(title:"Archive")
        for (index,style) in ShelfStyle.allCases.enumerated() {
            let option = archive.addItem(withTitle:style.rawValue,action:#selector(selectTool(_:)),
                                         keyEquivalent:String(index+1))
            option.tag = index
            option.keyEquivalentModifierMask = [.option,.command]
            option.target = self
        }
        archive.addItem(.separator())
        for (title,key) in [("Split at Playhead","b"),("Trim Start to Here","q"),("Trim End to Here","w")] {
            let item = archive.addItem(withTitle:title,action:#selector(timelineEdit(_:)),keyEquivalent:key)
            item.keyEquivalentModifierMask = key == "b" ? [.command] : []
            item.target = self
        }
        archive.addItem(.separator())
        archive.addItem(withTitle:"Back to Archive",action:#selector(back(_:)),keyEquivalent:"[").target = self
        let section = NSMenuItem(title:"Archive",action:nil,keyEquivalent:"")
        section.submenu = archive
        bar.addItem(section)
    }

    // Removing or moving a chapter can focus the next title. Until the
    // first keystroke, Undo still belongs to the last saved change.
    private var editor: NSTextView? {
        guard let view = NSApp.keyWindow?.firstResponder as? NSTextView else { return nil }
        let desk = studio.library.reviewDraft.desk
        if desk.titleField?.currentEditor() === view, desk.pendingName == nil { return nil }
        return view
    }
    private var review: ReviewDesk? {
        let model = studio.library, desk = model.reviewDraft.desk
        guard studio.page == .archive, model.inReview, !model.showingExport, !model.reviewDraft.changing,
              NSApp.keyWindow?.sheetParent == nil, NSApp.keyWindow?.attachedSheet == nil,
              model.take != nil, desk.canEdit(in:model) else { return nil }
        return desk
    }

    private var timeline: ReviewDesk? {
        guard !(NSApp.keyWindow?.firstResponder is NSTextView), let review,
              review.trimDrag.preview == nil, review.canCut(studio.library) else { return nil }
        return review
    }

    @objc private func timelineEdit(_ item: NSMenuItem) {
        guard let timeline, NSApp.currentEvent?.type != .keyDown || NSApp.currentEvent?.isARepeat == false else { return }
        switch item.keyEquivalent {
        case "b": timeline.split(studio.library)
        case "q": timeline.trimToPlayhead(.start,in:studio.library)
        case "w": timeline.trimToPlayhead(.end,in:studio.library)
        default: break
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(timelineEdit(_:)) { return timeline != nil }
        if menuItem.action == #selector(openNewIssue) { return true }
        if menuItem.action == #selector(toggleSound) {
            menuItem.state = studio.screen.tubeSound.enabled ? .on : .off
            return true
        }
        if menuItem.action == #selector(undoEdit) || menuItem.action == #selector(redoEdit) {
            let redo = menuItem.action == #selector(redoEdit)
            if let editor { return (redo ? editor.undoManager?.canRedo : editor.undoManager?.canUndo) == true }
            guard let review, let clip = studio.library.take else { return false }
            return redo ? review.canRedo(clip) : review.canUndo(clip)
        }
        let model = studio.library, draft = model.reviewDraft, i = menuItem.tag
        if menuItem.action == #selector(back(_:)) {
            menuItem.title = model.showingExport ? model.exportReturnTitle : "Back to Archive"
            return studio.canGoBack
        }
        guard ReviewPage.allCases.indices.contains(i), ShelfStyle.allCases.indices.contains(i) else { return false }
        let tool = ReviewPage.allCases[i], style = ShelfStyle.allCases[i]
        menuItem.title = model.inReview ? tool.rawValue : style.rawValue
        let selected = model.inReview ? draft.desk.page == tool : model.index.style == style
        menuItem.state = selected && studio.page == .archive ? .on : .off
        guard studio.page == .archive, !model.showingExport, NSApp.keyWindow?.sheetParent == nil,
              NSApp.keyWindow?.attachedSheet == nil else { return false }
        return model.inReview ? model.take != nil && !draft.changing : !model.loading
    }

    @objc private func back(_ item: NSMenuItem) {
        studio.goBack()
    }

    @objc private func toggleSound() { studio.screen.tubeSound.enabled.toggle() }

    @objc func openNewIssue() { NSWorkspace.shared.open(Self.newIssueURL) }

    @objc func selectTool(_ item: NSMenuItem) {
        guard validateMenuItem(item) else { return }
        let model = studio.library, desk = model.reviewDraft.desk
        if model.inReview {
            if desk.saveName(model) { desk.page = ReviewPage.allCases[item.tag] }
        } else { model.index.style = ShelfStyle.allCases[item.tag] }
    }

    @objc private func undoEdit() {
        if let editor {
            if let manager = editor.undoManager, manager.canUndo { manager.undo() }
            return
        }
        review?.undo(studio.library)
    }

    @objc private func redoEdit() {
        if let editor {
            if let manager = editor.undoManager, manager.canRedo { manager.redo() }
            return
        }
        review?.redo(studio.library)
    }
}
