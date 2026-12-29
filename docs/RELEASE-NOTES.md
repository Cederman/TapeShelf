**[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/download/v1.3/TapeShelf.dmg)** · [Install on a Mac](https://github.com/Cederman/TapeShelf/blob/v1.3/README.md#install-on-a-mac) · [Source and dependencies](https://github.com/Cederman/TapeShelf/releases/download/v1.3/TapeShelf-sources.tar.gz)

## Tape Shelf 1.3 · Build 38

### Copy the writing on a cassette

Open a tape in **Archive** (⌘2). Click the title, type a new name and press Return. Press Esc to cancel. The recording folder keeps its name.

On the **Tape** tab, click **Description** for a summary. Use **Add Note** for each entry on the cassette or sleeve. Notes can span several lines. Choose **Save Label** and use **⌘F** in Archive to find a tape by any of its notes.

### Remove a missing tape from Archive

Control-click the tape and choose **Remove from Archive…**. You can do this with the drive disconnected. Check the tape code and the number of clips before confirming.

The entire tape disappears from Archive. Projects, recordings and exports stay on disk, so this frees no space. **Undo** brings the entry back. Later, choose **Add → Removed Tapes… → Restore**.

Back up `Shelf.json` with your recording folders. Use 1.3 or later to keep extra notes and the removed list when saving the Archive.

### Free up space without exporting

**Exclude** still lets you skip a scene and change your mind. To permanently shorten a finished, verified PAL recording on a local APFS drive, open the original clip and follow these steps.

1. Watch **Edited** and check every striped section on the timeline. Choose **Restore** on anything you want to keep.
2. Check the estimate on **Delete Excluded Parts…** above the timeline. Click it to review all exclusions on this clip, including cuts at the beginning, middle or end.
3. Confirm only if you’re ready to lose that footage permanently. **Undo can’t bring it back.** Keep the drive connected until the checks finish.

Tape Shelf checks the retained picture and sound and moves later chapters and bookmarks to their new times. If an exclusion contains a saved chapter start or bookmark, move the marker or adjust the cut first. Earlier exports stay on disk. A new **Full MKV** includes everything left in the recording.

Tape Shelf shares storage for intact parts. It needs temporary space to rebuild the parts that contain cuts. Check the estimate in the review window. Backups and disk snapshots can reduce the space you recover. [Read about cuts and recovery](https://github.com/Cederman/TapeShelf/blob/v1.3/docs/SMART-TRIM.md#free-up-space-without-exporting).

### Update or install

Use an Apple silicon Mac running macOS 26 or later. Let recording, verification, recovery and exports finish before you quit.

If you have 1.0 or later, choose **Tape Shelf → Check for Updates… → Check Now**. Tape Shelf verifies the update signature with the project’s public key. You don’t need a GitHub account.

For a first installation or an upgrade from 0.x, check the disk image against [SHA256SUMS.txt](https://github.com/Cederman/TapeShelf/releases/download/v1.3/SHA256SUMS.txt). Tape Shelf uses ad hoc signing without Apple Developer ID or notarization. Follow the [first-launch instructions](https://github.com/Cederman/TapeShelf/blob/v1.3/README.md#install-on-a-mac).

You can also [build from source](https://github.com/Cederman/TapeShelf/blob/v1.3/README.md#build-from-source) using the included dependency archives.
