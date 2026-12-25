![A striped VHS cassette, a camcorder and summer snapshots in the evening sun](Artwork/Studio.png)

# Tape Shelf

Tape Shelf records VHS and 8 mm tapes on your Mac. Watch the tape as it plays, then skim the recording to find the scene you remember. Add chapters and trim gaps for a smaller MP4. The full lossless recording stays on your Mac.

[**Download the Mac app**](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf-macOS-arm64.zip)  ·  [Install](#install-on-a-mac)  ·  [Hardware](#what-to-plug-in)  ·  [First recording](#your-first-recording)  ·  [Updates](#updates-on-both-macs)

## Install on a Mac

1. Accept the invitation to this private repository. Sign in to the same GitHub account in your browser.
2. Download the ZIP above. If you still see a ZIP in Downloads, double-click it.
3. In Finder, press **⇧⌘H** to open your home folder. Drag `Tape Shelf.app` into the Applications folder there. If you don’t have one, create it.
4. Open Tape Shelf from that folder. The USB driver, video tools and GitHub helper are included. You can browse the archive with nothing plugged in.

<details>
<summary>Mac says it can’t verify the developer?</summary>

Apple hasn’t notarized this locally signed app. Ask the publisher for the ZIP’s SHA-256 checksum. If Safari opened the ZIP automatically, keep a copy of the ZIP for this check. In Terminal, run the following command and compare the first string of characters with the checksum you received.

```sh
shasum -a 256 ~/Downloads/TapeShelf-macOS-arm64.zip
```

If the checksums match and you trust this copy, try opening it once, then go to **System Settings → Privacy & Security → Open Anyway**. That exception applies to this app alone.

If macOS reports damage or malware, stop. [Apple’s guide](https://support.apple.com/en-us/102445)

</details>

## What to plug in

| You need | What works |
| --- | --- |
| Mac | Apple silicon running **macOS Tahoe 26 or later**. A 2021 M1 Pro qualifies. Check  → About This Mac. |
| USB adapter | **Elgato Video Capture V2**. The tested unit reports `0fd9:0037`, revision `4002`. |
| Player | A VHS deck or camcorder with **PAL composite output**. We’ve tested the Panasonic NV-M5 with its VW-AM5E adapter for VHS and the Canon UC200 for 8 mm. |
| Leads | Yellow goes to VIDEO OUT and white to AUDIO OUT. Use red for the right channel on a stereo player. Leave it unplugged for mono. |

Other players can work with the same adapter if they play your cassette and output PAL composite. For SCART, set the adapter to **OUT**. You can select S-Video in the app, but we haven’t tested that socket yet.

A different USB adapter needs a driver. The [driver checklist](HARDWARE.md#adding-a-capture-adapter) explains how to recognise a new device, read picture and sound, recover from a disconnect and check timing against a known recording. Tape Shelf doesn’t support direct FireWire DV, HDMI, NTSC or SECAM.

## Your first recording

1. Open Viewfinder on the Mac with **⌘1** and select **Composite**. Check the recording folder and the estimate for how much will fit.
2. Press **Play** on the player. Look for a moving picture and watch the audio meters.
3. Press **⌘R** on the Mac. Try a short recording first. Choose **Stop** and confirm. Stop the tape on the player too.
4. Press **⌘2** to check the recording in Archive. You can add chapters and preview cuts before exporting an MP4. **⌘3** opens the illustrated player guide.

[Player controls](PLAYBACK.md) · [Recording and storage](RECORDING.md) · [Archive and AirPlay](ARCHIVE.md) · [Smart Trim](SMART-TRIM.md)

## Updates on both Macs

On each Mac, choose **Tape Shelf → Check for Updates…**. Sign in with the GitHub account that accepted the invitation. Under **On this Mac**, pick how you want to get updates.

| Setting | What happens |
| --- | --- |
| Check manually | The default. Choose **Check for Updates…** when you want to check. |
| Notify me | **Update available** appears in the title bar. Click it to see the version and download size. |
| Update when I quit | Tape Shelf downloads the update and shows **Update ready**. Keep working or choose **Update & Reopen**. |

Automatic checks run twice a day while the app is open and idle. Tape Shelf verifies the publisher’s signature and waits for your work to finish before installing. Each Mac keeps its own recordings and archive.

The included GitHub CLI asks for access to private repositories, organisation membership and gists. If you’d rather skip that, use [Releases](https://github.com/Cederman/TapeShelf/releases/latest) in your browser and replace the app after quitting.

<details>
<summary><strong>Invite someone or publish a release</strong></summary>

To invite someone, open [Settings → Collaborators](https://github.com/Cederman/TapeShelf/settings/access) and click **Add people**. They’ll need to accept the invitation before the download link works. [Collaborators can also change the code](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/repository-access-and-collaboration/permission-levels-for-a-personal-repository). Keep the release signing key on the publisher’s Mac.

The [release checklist](RELEASING.md) covers version numbers, signing and publishing. Only published releases reach the app. A push to `main` leaves installed copies alone.

</details>
