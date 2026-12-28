**[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/download/v1.1/TapeShelf.dmg)** · [Installation and hardware](https://github.com/Cederman/TapeShelf/blob/v1.1/README.md#install-on-a-mac) · [Source and dependencies](https://github.com/Cederman/TapeShelf/releases/download/v1.1/TapeShelf-sources.tar.gz)

## Tape Shelf 1.1 · Build 36

Tape Shelf now looks for chapters in the background while you record a PAL tape. After each part passes verification, Tape Shelf uses Apple’s Vision framework on your Mac to compare scenes, just as it does when you choose **Find Scenes**.

Hover over **Finding scenes** in Viewfinder to check progress. Recording takes priority. If you see **Partial scene scan** when you finish, open the recording in **Archive → Chapters** and choose **Find Scenes** or **Scan Again**.

## Check a transition or watch a chapter

- **Preview transition** plays the end of one scene and the beginning of the next, then pauses at the new chapter’s start. For Chapter 1, use **Preview opening**.
- **Play chapter** starts at the time on the card and keeps playing. Click the play icon on the cover, or click a solid timeline flag and press **Space**.

Chapter thumbnails stay visible during a rescan. This release also fixes a playback stall that could occur when the Mac fell behind while displaying a transition.

## Update or install

Tape Shelf requires an Apple silicon Mac running macOS 26 or later. Let recording, verification, recovery and exports finish before you quit.

If you have 1.0, choose **Tape Shelf → Check for Updates…** and click **Check Now**. The app checks the update signature with the project’s public key. You don’t need a GitHub account.

For a first installation or an upgrade from 0.x, check the disk image against [SHA256SUMS.txt](https://github.com/Cederman/TapeShelf/releases/download/v1.1/SHA256SUMS.txt), then drag Tape Shelf to Applications. The app uses ad hoc signing without Apple Developer ID or notarization. See the [first-launch instructions](https://github.com/Cederman/TapeShelf/blob/v1.1/README.md#install-on-a-mac).

You can also [build from source](https://github.com/Cederman/TapeShelf/blob/v1.1/README.md#build-from-source) using the included dependency archives.
