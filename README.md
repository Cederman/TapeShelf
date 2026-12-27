![Watch the tapes you made. A camcorder and striped VHS cassette beside summer snapshots.](.github/readme-banner.webp)

# Tape Shelf

Tape Shelf records VHS and 8 mm tapes on your Mac. Drag back to replay a scene while the tape keeps recording, or watch on your TV with AirPlay. Play the original in Archive whenever you like. Export a lossless MKV with chapters or trim gaps for a smaller MP4.

[**Download TapeShelf.dmg**](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf.dmg)  ·  [Install](#install-on-a-mac)  ·  [Hardware](#what-to-plug-in)  ·  [First recording](#your-first-recording)  ·  [Updates](#automatic-updates)  ·  [How to contribute](#how-to-contribute)

## Install on a Mac

You need an **Apple silicon Mac running macOS 26 or later**. The app includes the capture driver and video tools. You can explore Archive before you plug in a player.

1. [Accept your GitHub invitation](https://github.com/Cederman/TapeShelf/invitations). Stay signed in to that account in your browser.
2. [Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf.dmg). It’s the only file you need. Check the download as described below, then double-click it.
3. Drag the striped **Tape Shelf** icon onto the **Applications** folder. When the copy finishes, eject the disk and open Tape Shelf from Applications.
4. Choose **Enable Automatic Updates** to have Tape Shelf install updates when you quit. You can also choose **Not Now** and [set it up later](#automatic-updates).

<details>
<summary><strong>Check your download and open Tape Shelf the first time</strong></summary>

Apple hasn’t notarized this locally signed app. Ask the person who sent you the invitation for the DMG’s SHA-256 checksum. In Terminal, run this command and compare the result with the checksum they sent you.

```sh
shasum -a 256 ~/Downloads/TapeShelf.dmg
```

If they differ, stop. If they match and you trust the publisher, open the disk image and install the app. If macOS can’t verify the developer, try opening the installed app once, then choose **System Settings → Privacy & Security → Open Anyway** for Tape Shelf.

If macOS reports damage or malware, stop. [Apple’s guide to opening apps](https://support.apple.com/en-us/102445)

</details>

<details>
<summary><strong>Can’t save changes in Applications?</strong></summary>

In Finder, press **⇧⌘H** to open your home folder. Create an **Applications** folder there if you need one. Drag Tape Shelf from the disk image into that folder and open it from there. Keep the name **Tape Shelf.app** so it can update itself.

</details>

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

For a full pass, cue the player and start recording on the Mac before you press Play. You can [drag back to replay](RECORDING.md#watch-while-recording) while recording continues. To [watch on TV](ARCHIVE.md#watch-on-an-airplay-tv), click **AirPlay** in Viewfinder once you see a picture and choose your TV. **⌘3** opens the illustrated player guide.

In **Archive** (⌘2), open **Chapters** to name the breaks Tape Shelf found while recording. Try **Find Scenes** on an older tape. Choose **Export MKV** for the full recording or use **Smart Trim** to preview cuts for an MP4.

The little TV in the illustration lights up during setup and shows export progress. To hear it switch on and off, choose **Tape Shelf → CRT Sound Effects**. The sounds are off by default and stay out of recordings and exports.

[Player controls](PLAYBACK.md) · [Recording and storage](RECORDING.md) · [Archive and AirPlay](ARCHIVE.md) · [Smart Trim and Chapters](SMART-TRIM.md)

## Automatic updates

**Coming from 0.21 or 0.22?** Choose **Update when I quit**. Once you see **Update ready**, click **Later** and quit with **⌘Q**. Wait a few seconds, then reopen Tape Shelf from Applications. Those two versions can stall if you click **Update & Reopen**. Version 0.22.1 fixes that button for future updates.

On each Mac, choose **Enable Automatic Updates** the first time you open Tape Shelf. If you see **Sign In with GitHub**, click it, then choose **Copy Code & Open GitHub**. Paste the code with **⌘V** and approve GitHub CLI using the account that accepted the invitation. Return to Tape Shelf to see the result.

Choose **Tape Shelf → Check for Updates…** to see how your copy compares with the latest release on GitHub. Click **Check Now** to refresh the result. The time beside the button shows the last successful check.

If you see **Local build ahead** in the title bar, click it to compare the versions and build numbers. A local build can include changes since the last release even if both numbers match. Tape Shelf only offers to install a higher build number.

| Setting | What happens |
| --- | --- |
| Update when I quit | Tape Shelf downloads the update and shows **Update ready**. Keep working or choose **Update & Reopen**. |
| Notify me | **Update available** appears in the title bar. Click it to see the version and download size. |
| Check manually | Choose **Check for Updates…** whenever you want to check. |

**Update & Reopen** shows **Preparing to restart…** while Tape Shelf saves the archive and closes the input. If saving fails, Tape Shelf stays open and makes the update controls available again.

With either automatic option, the next check is due 12 hours after the last successful one. Tape Shelf checks whether it’s due about 20 seconds after opening, then every 15 minutes. Automatic checks wait while you record, export or review. You can still check by hand. Downloads and installation wait until you finish.

Tape Shelf verifies the publisher’s signature before installing. Each Mac keeps its own recordings and archive.

GitHub CLI asks for access to private repositories, organisation membership and gists. To skip that step, choose **Check manually**, quit the app and use the latest [disk image](https://github.com/Cederman/TapeShelf/releases/latest/download/TapeShelf.dmg) to replace your copy.

## How to contribute

Found a bug? Choose **Help → Report an Issue on GitHub** or click **Report an Issue on GitHub** in **Guide**. Sign in with the account that has access to Tape Shelf. The draft includes your Tape Shelf and macOS versions. Describe what you were doing and what happened, then click **Create**. Leave out personal footage and private filenames.

For playback problems, include your Mac model, player and adapter. If you can’t open Tape Shelf, [open an issue in your browser](https://github.com/Cederman/TapeShelf/issues/new) and include both versions if you know them.

For a pull request, pick **one change a reviewer can verify**. Show matching before-and-after screenshots for UI changes. For a bug fix, include a failing example, the command you ran and the result after the fix. Say what still needs a real device.

You can try the interface without a player. [Interface Lab](DEVELOPMENT.md#rehearse-in-interface-lab) gives you 125 sample tapes and shortcuts to simulate a missing adapter, a returning picture and an interrupted recording.

[Build and test locally](CONTRIBUTING.md) · [PR template](.github/pull_request_template.md) · [Agent instructions](AGENTS.md) · [Add a capture adapter](HARDWARE.md#adding-a-capture-adapter)

<details>
<summary><strong>Invite someone or publish a release</strong></summary>

Open [Settings → Collaborators](https://github.com/Cederman/TapeShelf/settings/access) and click **Add people**. The download link works once the recipient accepts the invitation. [GitHub gives collaborators write access](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/repository-access-and-collaboration/permission-levels-for-a-personal-account-repository), including the ability to change code and releases. Keep the release signing key on the publisher’s Mac.

The [release checklist](RELEASING.md) covers version numbers, signing and publishing. Only published releases reach the app. A push to `main` leaves installed copies alone.

</details>
