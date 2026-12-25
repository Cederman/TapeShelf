// SPDX-License-Identifier: GPL-2.0-or-later
import AppKit
import Darwin

enum EditorHandoff {
    static let concatIdentifier = "app.concat.editor"

    // A movie receipt is issued only after verification and publication.
    // Recheck the file at drag time in case it was moved or replaced.
    static func dragProvider(for movie: URL) -> NSItemProvider? {
        guard movie.isFileURL,
              movie.pathExtension.lowercased() == "mp4",
              !movie.lastPathComponent.lowercased().hasSuffix(".partial.mp4") else { return nil }
        var info = stat()
        guard movie.withUnsafeFileSystemRepresentation({ path in
            guard let path else { return false }
            return lstat(path, &info) == 0
        }), (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else { return nil }
        return NSItemProvider(object: movie as NSURL)
    }

    @MainActor static var concatApplication: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: concatIdentifier)
    }
}
