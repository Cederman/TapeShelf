![Watch the tapes you made. A camcorder and striped VHS cassette beside summer snapshots.](.github/readme-banner.webp)

# Tape Shelf

Record VHS and 8 mm tapes on your Mac. Replay a scene while recording continues, watch on an AirPlay TV, then save the full tape as a lossless MKV or share a smaller MP4. Both can carry your chapters.

[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf.dmg) · [Install](#install-on-a-mac) · [Watch the 28-second demo](https://cederman.github.io/tapeshelf-site/#demo) · [På svenska](https://cederman.github.io/tapeshelf-site/sv/)

## What to plug in

For a full transfer, use an **Apple silicon Mac running macOS 26 or later**, an **Elgato Video Capture V2** and a player with PAL composite output. Connect yellow to video out, white to left or mono audio and red to right audio for stereo. With SCART, select **OUT**.

[Check your hardware](docs/HARDWARE.md) · [Set up a player](docs/PLAYBACK.md) · [Try another adapter with a short QuickTime test](docs/HARDWARE.md#record-a-test-movie)

## Install on a Mac

### Install a release

If you already have Tape Shelf, let recording, file checks, recovery and exports finish before quitting. Install the disk image once to upgrade from 0.x.

1. Download [TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf.dmg) and [SHA256SUMS.txt](https://github.com/Cederman/TapeShelf/releases/latest/download/SHA256SUMS.txt) from the [latest release](https://github.com/Cederman/TapeShelf/releases/latest). In Terminal, run `shasum -a 256 ~/Downloads/TapeShelf.dmg`.
2. Compare the result with the value beside `TapeShelf.dmg`. **Stop if they differ.** To verify the publisher, compare with a checksum obtained through a separate trusted channel.
3. Double-click the disk image. Drag **Tape Shelf** to **Applications**, eject the disk image and open the app from Applications. If you can’t write there, use an **Applications** folder in your home folder (⇧⌘H).

### If macOS can’t verify the developer

Tape Shelf uses ad hoc signing without Apple Developer ID or notarization. If macOS reports damage or malware, **do not open the app**. [Apple explains the warnings](https://support.apple.com/en-us/102445).

If the warning is about an unverified developer and you trust the download, try opening the installed app once. Go to **System Settings → Privacy & Security**, scroll to **Security** and click **Open Anyway**. Confirm when prompted.

## Your first recording

1. Open **Viewfinder** (⌘1), select **Composite** and check the folder and free space in **Plan** (⇧⌘R). You can record to a local APFS or exFAT drive. Choose **Save Storage** if you changed the settings. The folder stays selected until you quit.
2. Try a short section. Press **Play** on the player, check the picture and meters, then press **Record** (⌘R) on the Mac. The recording clock should advance. **⇧⌘L** mutes the Mac. Both audio channels still record.
3. Choose **Stop… → Finish Recording**. Stop the player separately. Keep the drive connected through verification.
4. Choose **Review in Archive** and press **Space**. Check picture and sound. For a full pass, start recording on the Mac before pressing Play on the player.

For an unfamiliar tape, leave **End watch** on **Alert only**. More scenes can follow a long gap. To [finish automatically](docs/RECORDING.md#blank-sections-and-logs), choose an idle limit. The 10- and 20-minute settings also recognize players that switch from playback to a dark, noisy PAL picture with very little sound.

[Storage and recording](docs/RECORDING.md) · [Replay during capture](docs/RECORDING.md#watch-while-recording) · [Watch on TV](docs/ARCHIVE.md#watch-on-an-airplay-tv) · [Back up the whole folder](docs/ARCHIVE.md#move-or-back-up)

## Organize your tapes

Open a tape in **Archive** (⌘2). Click the title, type a new name and press Return. On the **Tape** tab, add a [description and separate notes](docs/ARCHIVE.md#label-a-tape) for the writing on the cassette and sleeve. Press **⌘F** in Archive to search the notes.

To clear a missing entry, Control-click the tape and choose [Remove from Archive…](docs/ARCHIVE.md#remove-a-tape-from-archive). All recording files stay on disk. Choose **Add → Removed Tapes… → Restore** to bring the entry back.

## Find a scene again

While you record, Tape Shelf uses Apple’s Vision framework on your Mac to look for scene changes in each verified part. Open **Archive** (⌘2), choose a recording and open **Chapters**. The first chapter covers the opening. Use **Find Scenes** or **Scan Again** to check the whole tape again.

Choose **Preview transition** to watch both sides of a change. The player returns to the chapter start. To keep watching from there, choose **Play chapter** on the cover or click a solid flag and press **Space**. A hollow flag opens a possible start for review.

## Edit without copying the recording

Open a recording in **Archive**. Drag the playhead, then choose **Add Chapter** and type a name. To skip a scene in a PAL recording, **Split** (⌘B) at each end, select the middle section under the pictures and choose **Exclude**. Drag the mint handles to trim the beginning or end.

After your first cut, choose **Edited** to watch the shorter version on your Mac. Tape Shelf saves the edits in the project and plays the original files directly. Excluding a scene from a 50 GB recording leaves the 50 GB on disk.

To [free up space without exporting](docs/SMART-TRIM.md#free-up-space-without-exporting), look above the timeline. **Delete Excluded Parts…** shows how much space you could free. Click it to review all the striped sections on the open clip. The final confirmation permanently deletes them from the original recording. This works on finished PAL projects on local APFS and exFAT drives. On exFAT, allow room for a temporary copy of the footage you keep.

To [keep one editable MKV](docs/SMART-TRIM.md#keep-one-editable-mkv), open the clip on a local APFS drive and choose **… → Consolidate Recording…**. Tape Shelf checks every part before replacing the numbered movies with one lossless `Capture/Recording.mkv`. Keep the whole recording folder together and open `Recording.tapeshelf` to edit.

Use **Export…** (⌘E) when you want a separate file. **Edited MP4** applies your cuts and moves chapters to match. **Excerpt MP4** takes a range from the original. **Full MKV** includes everything still in the recording, even sections marked **Excluded**, and needs space for another full-size movie.

[Review chapter starts](docs/SMART-TRIM.md#find-chapters) · [Check a cut](docs/SMART-TRIM.md#review-a-cut) · [Choose an export](docs/ARCHIVE.md#export-a-movie)

## Automatic updates

Choose **Tape Shelf → Check for Updates…** and click **Check Now**. No GitHub account is needed. Tape Shelf offers an update only when the build number increases.

<details>
<summary>Update settings, restart and privacy</summary>

**Enable Automatic Updates** selects **Update when I quit**. **Not Now** keeps manual checks. If you see **Local build ahead**, click it to compare versions. **Different local build** means your code differs from the release even though the build numbers match.

| Setting | What happens |
| --- | --- |
| Update when I quit | Tape Shelf downloads the update and shows **Update ready**. Keep working or choose **Update & Reopen**. |
| Notify me | **Update available** appears in the title bar. Click it to see the version and download size. |
| Check manually | Choose **Check for Updates…** whenever you want to check. |

**Update & Reopen** shows **Preparing to restart…** while Tape Shelf saves the archive and closes the input. If saving fails, Tape Shelf stays open and makes the update controls available again.

Automatic checks are due every 12 hours and wait while you record, export or review. You can check manually at any time. Downloads and installation wait until you finish.

Tape Shelf checks the update signature with the project’s public key, then verifies the downloaded ZIP before installing. This check is separate from Apple’s Developer ID system. GitHub receives ordinary web request information, including your IP address. Tape Shelf sends no recordings, archive entries or local commit history. For a manual update, [install the latest disk image](#install-on-a-mac).

</details>

## Build from source

Use [the build instructions](CONTRIBUTING.md#build-on-a-mac) for the release source bundle or a Git checkout. `make personal-app` stages a local copy. It leaves the installed app in place.

## How to contribute

Choose **Help → Report an Issue on GitHub** or [open an issue](https://github.com/Cederman/TapeShelf/issues/new). Include your app and macOS versions, steps, expected result and what happened. For playback problems include the player and adapter. Issues are public. Leave out personal footage, file paths and credentials.

[Contribute a fix](CONTRIBUTING.md) · [Try Interface Lab](docs/DEVELOPMENT.md#rehearse-in-interface-lab) · [Add an adapter](docs/HARDWARE.md#adding-a-capture-adapter)

## License

Tape Shelf’s own code, documentation, [artwork and sound effects](Artwork/README.md) are available under the [GNU General Public License, version 2](LICENSE) or any later version (`GPL-2.0-or-later`), to the extent the contributors hold rights. There is no warranty.

You may modify, share and sell copies under the GPL. Please distinguish independent builds from official releases. See the [name and logo policy](docs/BRANDING.md).

Third-party components retain their own licenses. See the [driver history](Vendor/libevc/UPSTREAM.md) and [component notices](Packaging/Notices.md). Each release includes `TapeShelf-sources.tar.gz` with the corresponding source and build scripts.
