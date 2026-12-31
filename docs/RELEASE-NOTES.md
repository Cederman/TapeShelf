**[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/download/v1.5/TapeShelf.dmg)** · [Install on a Mac](https://github.com/Cederman/TapeShelf/blob/v1.5/README.md#install-on-a-mac) · [Source and dependencies](https://github.com/Cederman/TapeShelf/releases/download/v1.5/TapeShelf-sources.tar.gz)

## Tape Shelf 1.5 · Build 40

### Record directly to an exFAT drive

Earlier versions could show a running recording clock while **Checked** stayed at zero. Tape Shelf could write the incoming picture and sound, but exFAT didn’t support the last step that gave each checked part its final name. Tape Shelf 1.5 creates each part directly and keeps the incoming data until the file and its indexes pass their checks.

Open **Plan** (⇧⌘R), choose the drive and click **Save Storage**. The folder stays selected until you quit. Try recording for at least 30 seconds. The first part usually closes about 15 seconds in. **Checked** advances once that part passes verification.

The recording buffer now holds about 4.8 seconds of PAL video and stereo sound. The viewfinder can skip updates while a slow drive catches up. Keep the drive connected until checking finishes. If an earlier take stopped, keep the whole folder and [recover to a new folder](https://github.com/Cederman/TapeShelf/blob/v1.5/docs/RECORDING.md#if-something-goes-wrong).

### Delete excluded sections on exFAT

Back up the recording folder. Open a finished PAL recording in **Archive**, watch the joins in **Edited** and choose **Delete Excluded Parts…**. Review every striped section before confirming. Permanent deletion can’t be undone.

On exFAT, the review shows how much space Tape Shelf needs to copy and verify the footage you keep. Even a short cut can take several minutes. If interrupted, leave the files together, reconnect the drive to the same Mac and choose **Add → Refresh** in Archive.

**Consolidate Recording…** still requires APFS. For a separate movie, see [exporting from an external drive](https://github.com/Cederman/TapeShelf/blob/v1.5/docs/ARCHIVE.md#export-a-movie).

### Update or install

Use an Apple silicon Mac running macOS 26 or later. Let recording, verification, recovery and exports finish before you quit.

With Tape Shelf 1.0 or later, choose **Tape Shelf → Check for Updates… → Check Now**. The app verifies the update signature with the project’s public key. You don’t need a GitHub account.

For a first installation or an upgrade from 0.x, check the disk image against [SHA256SUMS.txt](https://github.com/Cederman/TapeShelf/releases/download/v1.5/SHA256SUMS.txt). Tape Shelf uses ad hoc signing without Apple Developer ID or notarization. Follow the [first-launch instructions](https://github.com/Cederman/TapeShelf/blob/v1.5/README.md#install-on-a-mac).

You can also [build from source](https://github.com/Cederman/TapeShelf/blob/v1.5/README.md#build-from-source) using the included dependency archives.
