**[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/download/v1.2/TapeShelf.dmg)** · [Install on a Mac](https://github.com/Cederman/TapeShelf/blob/v1.2/README.md#install-on-a-mac) · [Source and dependencies](https://github.com/Cederman/TapeShelf/releases/download/v1.2/TapeShelf-sources.tar.gz)

## Tape Shelf 1.2 · Build 37

Open a PAL recording in **Archive** (⌘2). Drag the playhead to find a scene. You can also drag anywhere on the ruler or pictures. Scroll or pinch to zoom around the pointer. To name the scene, choose **Add Chapter**, type a title and press Return.

### Cut a scene and watch the result

1. Choose **Split** (⌘B) at each end of the scene you want to skip.
2. Select the section under the pictures and choose **Exclude**.
3. Switch to **Edited** and press Space. Choose **Original** to see the whole recording or play it on an AirPlay TV.

For a long black ending, check **Smart Trim** for **Dark and quiet**. Listen for voices and look for the picture to return. **Select Likely Blanks** skips these suggestions. To trim the end, pause on the last frame you want to keep and press **W**. Use **Q** to trim the beginning. **⌘Z** undoes an edit.

Tape Shelf saves the edits in your project and plays the original files directly. Editing a 50 GB recording needs no second movie and frees no disk space. If you edit on more than one Mac, use 1.2 or later on each one. An older version can lose the split points when it saves.

### When you want a separate movie

Choose **Export…** (⌘E) to check the duration, chapters and space on the drive.

- **Edited MP4** skips excluded sections and moves chapters to match. If you cut 0:22–0:41, a chapter at 1:04 moves to 0:45.
- **Excerpt MP4** uses In and Out on the original, including any excluded footage in that range. It omits chapters.
- **Full MKV** keeps the whole recording with its original sound and chapter times. Allow room for another full-size movie.

### Update or install

Tape Shelf requires an Apple silicon Mac running macOS 26 or later. Let recording, verification, recovery and exports finish before you quit.

If you have 1.0 or 1.1, choose **Tape Shelf → Check for Updates…** and click **Check Now**. The app verifies the update signature with the project’s public key. You don’t need a GitHub account.

For a first installation or an upgrade from 0.x, check the disk image against [SHA256SUMS.txt](https://github.com/Cederman/TapeShelf/releases/download/v1.2/SHA256SUMS.txt), then drag Tape Shelf to Applications. The app uses ad hoc signing without Apple Developer ID or notarization. See the [first-launch instructions](https://github.com/Cederman/TapeShelf/blob/v1.2/README.md#install-on-a-mac).

You can also [build from source](https://github.com/Cederman/TapeShelf/blob/v1.2/README.md#build-from-source) using the included dependency archives.
