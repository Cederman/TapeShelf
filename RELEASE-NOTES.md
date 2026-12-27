**[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/download/v0.29/TapeShelf.dmg)** · [Installation and hardware](https://github.com/Cederman/TapeShelf/blob/v0.29/README.md#install-on-a-mac)

### Try another camera or capture adapter

Tape Shelf now automatically lists cameras and capture adapters that work with AVFoundation. In Viewfinder, open **Video source** or click the Elgato name, then choose your device. macOS may ask for camera or microphone access.

Tape Shelf selects the adapter’s own audio or a single linked external input when it can identify one. Check **Audio** and the meters. Choose another input if needed, or **No audio selected** for a silent movie.

### Record a short test and send feedback

1. Try a test pattern with motion and a sound cue. Press **Record…** (⌘R), choose a local folder and click **Record**. Start with five seconds. Uncompressed HD can use more than 1 GB in that time.
2. Click **Stop** and wait for **Movie saved**. Use the folder button to find the movie and open it in QuickTime Player. Check motion, sound and sync.
3. Before clicking **Done**, choose **Details → Copy Report**. If the device never appeared, choose **Copy Input Report** from the source menu.

Tape Shelf copies the report to your clipboard. Review it and paste it into [issue #5](https://github.com/Cederman/TapeShelf/issues/5). Include your Mac model, adapter model and revision, connector and what worked or failed. Leave out personal footage, paths and serial numbers.

[QuickTime recording](https://github.com/Cederman/TapeShelf/blob/v0.29/HARDWARE.md#record-a-test-movie) is experimental. These movies stay outside Archive. Keep your originals. **Elgato Video Capture V2** still uses the PAL recorder with verification, pause and recovery. To switch back, choose **Video → Elgato Video Capture**.

### Install the update

- **From 0.22.1 through 0.28**, choose **Tape Shelf → Check for Updates…**. Click **Download Update** if prompted. Once the update is ready and you’ve finished recording, exporting or reviewing, choose **Update & Reopen**. Check for **Version 0.29 · Build 32** when Tape Shelf reopens.
- **From 0.21 or 0.22**, choose **Update when I quit**. Wait for **Update ready**, click **Later** and quit with **⌘Q**. Give the app a few seconds to install, then reopen it from Applications. **Update & Reopen** can stall in those two versions.
- **Installing for the first time?** You’ll need an Apple silicon Mac with macOS 26 or later. Apple hasn’t notarized this app. Check the disk image’s SHA-256 checksum with the publisher, then drag Tape Shelf onto Applications and open the installed copy. Choose **Enable Automatic Updates** and sign in to GitHub if prompted.
