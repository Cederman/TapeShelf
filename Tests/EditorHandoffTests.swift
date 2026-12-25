// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import UniformTypeIdentifiers

@MainActor enum EditorHandoffTests {
    static func run() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("EditorHandoff-\(UUID().uuidString)")
        try files.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? files.removeItem(at:root) }

        let movie = root.appendingPathComponent("Å tape 1.mp4")
        let partial = root.appendingPathComponent(".staged.partial.MP4")
        let master = root.appendingPathComponent("Archive master.mkv")
        let link = root.appendingPathComponent("Alias.mp4")
        let folder = root.appendingPathComponent("Folder.mp4")
        let empty = root.appendingPathComponent("Empty.mp4")
        // The receipt's caller has already checked playback. These bytes test
        // eligibility at the handoff boundary, independently of the encoder.
        let payload = Data([1,2,3])
        for file in [movie,partial,master] { try payload.write(to:file) }
        try Data().write(to:empty)
        try files.createDirectory(at:folder,withIntermediateDirectories:false)
        try files.createSymbolicLink(at:link,withDestinationURL:movie)

        let provider = EditorHandoff.dragProvider(for:movie)
        precondition(provider?.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) == true)
        for rejected in [partial,master,link,folder,empty,URL(string:"https://example.test/clip.mp4")!] {
            precondition(EditorHandoff.dragProvider(for:rejected) == nil,"Unexpected drag URL: \(rejected)")
        }
        try files.removeItem(at:movie)
        precondition(EditorHandoff.dragProvider(for:movie) == nil)
        print("PASS completed MP4 file URL handoff and rejection of missing, partial and non-regular files.")
    }
}
