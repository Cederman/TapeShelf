![Watch the tapes you made. A camcorder and striped VHS cassette beside summer snapshots.](.github/readme-banner.webp)

# Tape Shelf

Tape Shelf records VHS and 8 mm tapes on your Mac. Drag back to replay a scene while the tape keeps recording, or watch on your TV with AirPlay. Find and name chapters in Archive, then save the full recording as a lossless MKV or share a smaller MP4. Both can carry your chapters.

[Watch the 28-second demo](https://cederman.github.io/tapeshelf-site/#demo) · [På svenska](https://cederman.github.io/tapeshelf-site/sv/)

[Install a release](#install-on-a-mac) · [Build from source](#build-from-source) · [Hardware](#what-to-plug-in) · [First recording](#your-first-recording) · [Updates](#automatic-updates) · [Contribute](#how-to-contribute)

## Install on a Mac

You need an **Apple silicon Mac running macOS 26 or later**. You can install a release or [build the app yourself](#build-from-source). Both include the capture driver and video tools. Neither requires an Apple developer account.

Already have Tape Shelf? Wait until recording, file checks, recovery and exports are complete, then quit the app before replacing it. If you have a 0.x version, install the disk image once to switch to public updates.

### Install a release

Download [TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf.dmg) and [SHA256SUMS.txt](https://github.com/Cederman/TapeShelf/releases/latest/download/SHA256SUMS.txt) from the [latest release](https://github.com/Cederman/TapeShelf/releases/latest). In Terminal, check the disk image.

```sh
shasum -a 256 ~/Downloads/TapeShelf.dmg
```

Compare the first value with the one beside `TapeShelf.dmg` in `SHA256SUMS.txt`. **Stop if the checksums differ.** A match checks the download for damage. To verify the publisher, compare the checksum with one you obtained through a separate trusted channel.

1. Double-click `TapeShelf.dmg`.
2. Drag **Tape Shelf** onto **Applications**. If you can’t write there, press **⇧⌘H** in Finder and create an **Applications** folder in your home folder if needed. Drag the app there instead.
3. Eject the disk image and open **Tape Shelf** from Applications.

### If macOS can’t verify the developer

Tape Shelf is signed locally (ad hoc), without an Apple Developer ID certificate or Apple notarization. macOS may block the first launch.

If macOS reports damage or malware, **do not open the app**. [Apple explains the different warnings.](https://support.apple.com/en-us/102445)

If the warning is about an unverified developer and you trust the download, try opening the installed app once. Then go to **System Settings → Privacy & Security**, scroll to **Security** and click **Open Anyway** for Tape Shelf. Confirm when prompted.

## Build from source

On an Apple silicon Mac running macOS 26 or later, check these two requirements in Terminal.

- Run `xcode-select --install` if you need the [Xcode Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools). Wait for installation to finish.
- Run `python3 --version` and check for **Python 3.11 or later**. You can [download Python for macOS](https://www.python.org/downloads/macos/) or run `brew install python` if you use Homebrew.

### Choose the source

**For a specific release**, download `TapeShelf-sources.tar.gz` from its [release assets](https://github.com/Cederman/TapeShelf/releases). This package includes the dependency sources so you can build offline. Extract it into a new folder.

```sh
mkdir TapeShelf-source && cd TapeShelf-source && tar -xzf ~/Downloads/TapeShelf-sources.tar.gz
```

**For the latest code**, clone the repository in Terminal. A Git checkout and GitHub’s automatic **Source code** downloads fetch dependencies on the first build.

```sh
git clone https://github.com/Cederman/TapeShelf.git
cd TapeShelf
```

### Build the app

In the folder containing `Makefile`, build the app and reveal it in Finder.

```sh
make personal-app && open -R "$(cat .build/prepared-path)"
```

The first build takes several minutes. It builds FFmpeg, FFprobe, x264 and libusb, signs the app locally and checks the bundle. It leaves any installed copy alone.

If you already have Tape Shelf, finish any recording, file checks, recovery and exports before quitting it. In Finder, copy **Tape Shelf.app** to Applications and open it there.

Keep the name **Tape Shelf.app** for [in-app updates](#automatic-updates). If you want to keep building your own copy, choose **Not Now** at first launch and rebuild when you want to update. See [Contributing](CONTRIBUTING.md#build-on-a-mac) for the test suite.

## What to plug in

| You need | What works |
| --- | --- |
| Mac | Apple silicon running **macOS Tahoe 26 or later**. A 2021 M1 Pro qualifies. Check  → About This Mac. |
| USB adapter | **Elgato Video Capture V2**. The tested unit reports `0fd9:0037`, revision `4002`. |
| Player | A VHS deck or camcorder with **PAL composite output**. We’ve tested the Panasonic NV-M5 with its VW-AM5E adapter for VHS and the Canon UC200 for 8 mm. |
| Leads | Yellow goes to VIDEO OUT and white to AUDIO OUT. Use red for the right channel on a stereo player. Leave it unplugged for mono. |

Other players can work with the same adapter if they play your cassette and output PAL composite. For SCART, set the adapter to **OUT**. The Elgato opened the S-Video socket in an idle check. A transfer from an S-Video player still needs testing.

**Trying another device?** Open **Video source** in Viewfinder or click the Elgato name. Tape Shelf automatically lists the cameras and adapters macOS makes available. Choose one and check **Audio**. Use **Record…** to save a short experimental QuickTime movie outside Archive. [Check the movie and share a report](HARDWARE.md#record-a-test-movie) in [issue #5](https://github.com/Cederman/TapeShelf/issues/5). The PAL recording steps below apply to Elgato.

## Your first recording

1. Open **Viewfinder** (⌘1). Select **Composite** for the yellow video plug. Use **Plan** (⇧⌘R) to check the folder and how much will fit. Choose **Save Storage** if you changed the folder or free space setting. Otherwise, close Plan with **Cancel**.
2. Try a short section first. Press **Play** on the player. Check the picture and the audio meters. You’ll hear the white input in mono by default. **⇧⌘L** mutes the Mac. Tape Shelf remembers your choice and records both channels.
3. Press **Record** (⌘R) on the Mac. Check that the recording clock advances. Choose **Stop…** and **Finish Recording**. Stop the player separately.
4. Keep the drive connected through the file checks. Choose **Review in Archive**, then press **Space** to watch the original. Check the picture and sound before recording a whole tape.

If Viewfinder or AirPlay says **Playback looks paused**, check the player. A quiet black scene can also trigger the message. Recording continues until you pause or stop it on the Mac.

For a full pass, cue the player and start recording on the Mac before you press Play. You can [drag back to replay](RECORDING.md#watch-while-recording) while recording continues. To [watch on TV](ARCHIVE.md#watch-on-an-airplay-tv), click **AirPlay** in Viewfinder once you see a picture and choose your TV. **⌘3** opens the illustrated player guide.

## Find a scene again

Open **Archive** (⌘2) and choose **Chapters**. Name the scenes Tape Shelf found during recording. For a closer look, choose **Find Scenes** or **Scan Again**. The full scan uses Apple’s Vision framework on your Mac to compare footage on both sides of a break. A swim at the dock and supper indoors can become separate chapters even if the blue screen between them lasts only a moment.

Choose **Preview** to watch the transition. A solid flag jumps to a chapter. A hollow flag marks a possible start for you to check. When you have chapters, Chapter 1 covers the opening of the recording.

Adding a chapter keeps all the footage. Choose **Export MKV** for the full recording. To shorten an MP4, review cuts separately in **Smart Trim**. Tape Shelf adjusts the chapter times to match the footage you keep.

The little TV in the illustration shows export progress. To hear it switch on and off, choose **Tape Shelf → CRT Sound Effects**. The sounds are off by default and stay out of recordings and exports.

[Player controls](PLAYBACK.md) · [Recording and storage](RECORDING.md) · [Archive and AirPlay](ARCHIVE.md) · [Smart Trim and Chapters](SMART-TRIM.md)

## Automatic updates

You don’t need a GitHub account. On each Mac, choose **Enable Automatic Updates** the first time you open Tape Shelf, or pick a setting later.

Choose **Tape Shelf → Check for Updates…** to see how your copy compares with the latest release on GitHub. Click **Check Now** to refresh the result. The time beside the button shows the last successful check.

If you see **Local build ahead** in the title bar, click it to compare the versions and build numbers. A local build can include changes since the last release even if both numbers match. Tape Shelf only offers to install a higher build number.

| Setting | What happens |
| --- | --- |
| Update when I quit | Tape Shelf downloads the update and shows **Update ready**. Keep working or choose **Update & Reopen**. |
| Notify me | **Update available** appears in the title bar. Click it to see the version and download size. |
| Check manually | Choose **Check for Updates…** whenever you want to check. |

**Update & Reopen** shows **Preparing to restart…** while Tape Shelf saves the archive and closes the input. If saving fails, Tape Shelf stays open and makes the update controls available again.

With either automatic option, the next check is due 12 hours after the last successful one. Tape Shelf checks whether it’s due about 20 seconds after opening, then every 15 minutes. Automatic checks wait while you record, export or review. You can still check by hand. Downloads and installation wait until you finish.

Tape Shelf checks the update signature with the project’s public key, then verifies the downloaded ZIP before installing. This check is separate from Apple’s Developer ID system. GitHub receives ordinary web request information, including your IP address. Tape Shelf sends no recordings, archive entries or local commit history. For a manual update, [install the latest disk image](#install-on-a-mac).

## How to contribute

Found a bug? Choose **Help → Report an Issue on GitHub** or click **Report an Issue on GitHub** in **Guide**. Sign in to GitHub to submit the issue. The draft includes your Tape Shelf and macOS versions. Describe what you were doing and what happened, then click **Create**. Issues are public. Leave out personal footage, file paths and credentials.

For playback problems, include your Mac model, player and adapter. If you can’t open Tape Shelf, [open an issue in your browser](https://github.com/Cederman/TapeShelf/issues/new) and include both versions if you know them.

For a pull request, pick **one change a reviewer can verify**. Show matching before-and-after screenshots for UI changes. For a bug fix, include a failing example, the command you ran and the result after the fix. Say what still needs a real device.

You can try the interface without a player. [Interface Lab](DEVELOPMENT.md#rehearse-in-interface-lab) gives you 125 sample tapes and shortcuts to simulate a missing adapter, a returning picture and an interrupted recording.

[Build and test locally](CONTRIBUTING.md) · [PR template](.github/pull_request_template.md) · [Agent instructions](AGENTS.md) · [Add a capture adapter](HARDWARE.md#adding-a-capture-adapter)

[Release checklist](RELEASING.md) · [How builds use third-party code](Packaging/Notices.md)

## License

Tape Shelf’s own code, documentation, [artwork and sound effects](Artwork/README.md) are available under the [GNU General Public License, version 2](LICENSE) or any later version (`GPL-2.0-or-later`), to the extent the contributors hold rights. There is no warranty.

You may modify, share and sell copies under the GPL. Please distinguish independent builds from official releases. See the [name and logo policy](BRANDING.md).

Third-party components retain their own licenses. See the [driver history](Vendor/libevc/UPSTREAM.md) and [component notices](Packaging/Notices.md). Each release includes `TapeShelf-sources.tar.gz` with the corresponding source and build scripts.
