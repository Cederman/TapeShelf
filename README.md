![A striped VHS cassette, a camcorder and summer snapshots in the evening sun](Artwork/Studio.png)

# Tape Shelf

**Bring a tape back to the screen.** Watch a live PAL picture on your Mac, keep a lossless master and make a smaller movie to share. Scrub through the recording, mark chapters and preview quiet gaps before cutting anything. The original stays intact.

[**Download the Mac app**](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf-macOS-arm64.zip)  ·  [Install](#install-on-a-mac)  ·  [Hardware](#what-to-plug-in)  ·  [First recording](#your-first-recording)

## Install on a Mac

1. **Accept your GitHub invitation** and sign in to that account in your browser. This repository is private.
2. **Download the ZIP** above and double-click it if Safari hasn’t expanded it. In Finder press **⇧⌘H** to open your home folder. Drag **Tape Shelf.app** into **Applications** there. Create that folder if needed.
3. **Open Tape Shelf** from Applications. It includes the capture driver, video tools and GitHub helper. You can use the archive without a USB adapter.

This private build is locally signed. Apple hasn’t notarized it. If macOS says it can’t verify the developer, confirm the ZIP came from this release and compare its checksum with the publisher. After trying to open it, use **System Settings → Privacy & Security → Open Anyway** for this app only if you trust the copy. Stop if macOS reports damage or malware. [Apple’s guide](https://support.apple.com/en-us/102445)

## What to plug in

| You need | What works |
| --- | --- |
| Mac | **Apple silicon, macOS Tahoe 26 or later**. A 2021 M1 Pro meets the hardware requirement. Check  → About This Mac. |
| USB adapter | **Elgato Video Capture V2**. The tested unit reports `0fd9:0037`, revision `4002`. |
| Player | A player that can play your cassette and output **PAL composite**. Tested with the Panasonic NV-M5 and VW-AM5E for VHS, and Canon UC200 for 8 mm. |
| Leads | Player **VIDEO OUT** → yellow. Mono **AUDIO OUT** → white. For stereo, connect red for right too. Leave red free on a mono source. |

**Different player?** If it plays the tape and outputs PAL composite, try it with the same adapter. A SCART adapter must point **out** of the player. S-Video is selectable but still needs a physical test.

**Different USB adapter?** A developer needs to identify the device, implement video and audio delivery, handle disconnects and verify timing against a known recording. See [the driver checklist](HARDWARE.md#adding-a-capture-adapter). Direct FireWire DV, HDMI, NTSC and SECAM aren’t supported.

## Your first recording

1. **On the Mac**, open Viewfinder with **⌘1** and select **Composite**. Check the estimated space and recording folder.
2. **On the player**, press **Play**. Look for a moving scene and activity on the audio meters. Try a short recording first.
3. **On the Mac**, press **⌘R**. Choose **Stop** and confirm when you’re done. Stop the cassette separately on the player.
4. **Open Archive** with **⌘2** to check the recording, choose chapters and preview a trimmed MP4. **⌘3** opens the illustrated player guide.

[Player controls](PLAYBACK.md) · [Recording and storage](RECORDING.md) · [Archive and AirPlay](ARCHIVE.md) · [Smart Trim](SMART-TRIM.md)

## Updates on both Macs

Choose **Tape Shelf → Check for Updates…**. Sign in through GitHub if asked. Turn on **Update when I quit** to have this Mac check for signed releases and install them after a safe quit. It never needs a shared token or access to the other Mac’s files. Recordings and the archive stay on each Mac.

<details>
<summary><strong>Invite someone or publish a release</strong></summary>

**Owner** · Open [Settings → Collaborators](https://github.com/Cederman/TapeShelf/settings/access), click **Add people** and select their GitHub account. They accept the invitation, then follow the steps above. [Personal repositories give collaborators write access](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/repository-access-and-collaboration/permission-levels-for-a-personal-repository). Keep the release signing key on the publisher’s Mac.

**Publisher** · Follow the [release checklist](RELEASING.md) to build, sign and publish a private version from a clean checkout. Only a published release updates the app. A push to main does not.

</details>
