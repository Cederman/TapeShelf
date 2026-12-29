// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Darwin

struct OpenedProject {
    enum Location { case archive, copy, unavailable }
    var take: TakeLink
    var entry: ShelfEntry
    let location: Location
    let notice: String?

    var card: TapeCard {
        TapeCard(id:take.originalTape,label:TapeLabel(name:take.title),takes:[take])
    }
}

extension CatalogStore {
    // ENOENT alone can also mean a disconnected drive. Only reconnect
    // automatically when the old folder is gone on the same mounted volume.
    static func canReconnect(_ old: TakeLink) -> Bool {
        let folder = old.recordingFolder
        var info = stat()
        guard let volume = old.volumeID, lstat(folder.path,&info) != 0, errno == ENOENT else { return false }
        var parent = folder.deletingLastPathComponent()
        while lstat(parent.path,&info) != 0 {
            guard errno == ENOENT, parent.path != "/" else { return false }
            let next = parent.deletingLastPathComponent()
            if next.path == parent.path { return false }
            parent = next
        }
        guard info.st_mode & S_IFMT == S_IFDIR,
              let current = try? parent.resourceValues(forKeys:[.volumeUUIDStringKey]).volumeUUIDString else { return false }
        return current == volume
    }

    // Open a verified copy for editing without changing which folder Archive
    // uses. Only Locate Recording may override a live or disconnected link.
    static func openProject(_ file: URL, in catalog: inout FamilyCatalog, locate: Bool = false,
                            progress: @Sendable (String) -> Void = { _ in }) throws -> OpenedProject {
        guard file.isFileURL, file.pathExtension.lowercased() == "tapeshelf",
              !file.lastPathComponent.hasPrefix("."), RecordingFolder.directory(file.deletingLastPathComponent()) else {
            throw ArchiveError("Choose a .tapeshelf file in a recording folder.")
        }
        let project = try RecordingProject.load(file)
        let metadata = TakeLink(metadata:project,file:file)
        let prior = catalog.savedLink(metadata.id)
        let checked: TakeLink
        do {
            if let prior {
                guard prior.originalTape == metadata.originalTape, prior.key == nil || prior.key == metadata.key,
                      prior.portable else { throw ArchiveError("The Archive entry has different original files.") }
            }
            checked = try relink(metadata,at:metadata.folder,progress:progress)
            guard checked.project == project else { throw ArchiveError("The project changed. Reopen it.") }
        } catch {
            if locate { throw error }
            let state: TakeState = RecordingFolder.directory(metadata.folder) ? .changed : .missing
            let notice = state == .missing ?
                "The Capture folder is missing. You can still read the recording notes and chapter names." :
                "The project is open without media. " + error.localizedDescription
            return OpenedProject(take:metadata,entry:ShelfEntry(state:state),location:.unavailable,notice:notice)
        }
        let entry = inspect(checked)
        guard entry.state.canReview, let source = entry.session else {
            throw ArchiveError("The files changed during verification. Reopen the project.")
        }
        let same = prior?.folder.standardizedFileURL.path == checked.folder.standardizedFileURL.path
        if let prior, !same, !locate, !canReconnect(prior) {
            let notice = catalog.positions(metadata.id) == nil ?
                "You’re editing a copy. The tape stays in Removed Tapes. Restore it and choose Locate Recording… to switch folders." :
                "You’re editing a copy. Archive still points to the original. Choose Locate Recording… to switch folders."
            return OpenedProject(take:checked,entry:entry,location:.copy,
                notice:notice)
        }
        var updated = catalog
        let card = try updated.include(source,at:checked.folder,relink:true)
        try updated.edit(checked.id) { take in
            take.attach(project,named:file.lastPathComponent)
            if !same { take.viewingCopy = nil }
        }
        updated.selected = card
        updated.focused = checked.id
        try updated.validate()
        catalog = updated
        return OpenedProject(take:checked,entry:entry,location:.archive,notice:nil)
    }
}
