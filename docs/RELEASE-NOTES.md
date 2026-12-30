**[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/download/v1.4/TapeShelf.dmg)** · [Install on a Mac](https://github.com/Cederman/TapeShelf/blob/v1.4/README.md#install-on-a-mac) · [Source and dependencies](https://github.com/Cederman/TapeShelf/releases/download/v1.4/TapeShelf-sources.tar.gz)

## Tape Shelf 1.4 · Build 39

### Stop recording when the player keeps sending a dark picture

Some PAL players keep sending a video signal after playback ends. Earlier versions could keep recording for hours because the idle timer never started.

Choose **Finish after 10 min idle** or **Finish after 20 min idle** in **End watch**. After moving video with sound, Tape Shelf can now recognize a switch to near-black noise with very little sound on either channel. Look for **Dark picture and low sound**. The full interval has to pass in that state. A dark scene alone won’t start the timer.

The final 30 seconds give you time to choose **Keep Recording** (⇧⌘K). If you don’t know what comes after a long gap, leave **Alert only** selected. Tape Shelf stops recording on the Mac. Stop the player separately. [How End watch works](https://github.com/Cederman/TapeShelf/blob/v1.4/docs/RECORDING.md#blank-sections-and-logs)

### Keep one MKV and continue editing

Back up the recording folder. Open a finished recording on a local APFS drive in **Archive** and choose **… → Consolidate Recording…**. You can also find it under **Export… → Full MKV**.

Tape Shelf combines the numbered movies without re-encoding. It checks the picture, sound and timing and verifies every original part before removing the numbered movies automatically. All footage stays, including excluded sections.

- **Check free space first.** You normally need room for a second full-size movie during verification. If you already exported a matching `Recording.mkv` beside the project, **Move MKV & Consolidate** can reuse it.
- **Keep the folder together.** Play `Capture/Recording.mkv` in a compatible player. Open `Recording.tapeshelf` in Tape Shelf 1.4 or later to edit. The project still needs the small indexes in `Capture/`.
- **Update MKV Chapters…** puts later chapter changes in the movie. Ordinary edits stay in the project. **Export Copy** makes a separate movie.

If you permanently delete excluded footage later, the shorter recording uses numbered files again. You can [consolidate it again](https://github.com/Cederman/TapeShelf/blob/v1.4/docs/SMART-TRIM.md#keep-one-editable-mkv).

### Update or install

Use an Apple silicon Mac running macOS 26 or later. Let recording, verification, recovery and exports finish before you quit.

If you have 1.0 or later, choose **Tape Shelf → Check for Updates… → Check Now**. Tape Shelf verifies the update signature with the project’s public key. You don’t need a GitHub account.

For a first installation or an upgrade from 0.x, check the disk image against [SHA256SUMS.txt](https://github.com/Cederman/TapeShelf/releases/download/v1.4/SHA256SUMS.txt). Tape Shelf uses ad hoc signing without Apple Developer ID or notarization. Follow the [first-launch instructions](https://github.com/Cederman/TapeShelf/blob/v1.4/README.md#install-on-a-mac).

You can also [build from source](https://github.com/Cederman/TapeShelf/blob/v1.4/README.md#build-from-source) using the included dependency archives.
