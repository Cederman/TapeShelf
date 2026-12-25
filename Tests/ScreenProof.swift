// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit

// Rehearsals exercise rendering in memory. Persist only the exact synthetic
// views requested for a visual check, in one isolated build directory.
enum ScreenProof {
    private static let requested = Set((ProcessInfo.processInfo.environment["TAPESHELF_SNAPSHOTS"] ?? "")
        .split(separator:",").map { $0.trimmingCharacters(in:.whitespaces) })
    static func check(_ bitmap: NSBitmapImageRep, named name: String) throws {
        guard bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0 else { throw ArchiveError("Empty interface fixture.") }
        guard requested.contains(name), !name.contains("/"), !name.hasPrefix(".") else { return }
        guard let data = bitmap.representation(using:.png,properties:[:]) else { throw ArchiveError("Cannot render the interface fixture.") }
        let folder = URL(fileURLWithPath:".build/current-ui",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try data.write(to:folder.appendingPathComponent(name+".png"),options:.atomic)
    }
}
