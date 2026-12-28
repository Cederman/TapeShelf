**[Download TapeShelf.dmg](https://github.com/Cederman/TapeShelf/releases/download/v1.0/TapeShelf.dmg)** · [Installation and hardware](https://github.com/Cederman/TapeShelf/blob/v1.0/README.md#install-on-a-mac) · [Source and dependencies](https://github.com/Cederman/TapeShelf/releases/download/v1.0/TapeShelf-sources.tar.gz)

## Tape Shelf 1.0 · Build 35

Record PAL tapes on an Apple silicon Mac, replay a scene while recording continues and watch on an AirPlay TV.

## Find your way through a tape

Chapter 1 covers the opening. Use **Find Scenes** or **Scan Again** to look for changes in the recording. Tape Shelf uses Apple’s Vision framework on your Mac to compare scenes, even across a brief blue screen or a dropout.

Hover over a flag to see its time and what it does. Hollow flags mark possible starts for you to check. **Preview transition** plays both sides of a change and returns to the chapter start. Choose **Play chapter** on the cover or click a solid flag and press **Space** to watch from there. Pause to compare the frame at the white playhead with the player.

Chapter markers leave the footage intact. **Export MKV** keeps the full lossless recording with embedded chapters. For a smaller MP4, choose any cuts separately in **Smart Trim**. Chapter times follow the edits.

## During recording

A quiet black picture can look like a lost signal. Viewfinder and AirPlay now show **Playback looks paused** when the picture and sound suggest the player has paused. The next picture comes straight through. This message never pauses your recording.

## Installing

You need an Apple silicon Mac running macOS 26 or later. Check `TapeShelf.dmg` against `SHA256SUMS.txt`, then drag Tape Shelf into Applications. The app uses ad hoc signing without Apple Developer ID or notarization. If macOS blocks the first launch, follow the [installation guide](https://github.com/Cederman/TapeShelf/blob/v1.0/README.md#install-on-a-mac).

If you have a 0.x version, wait for any recording, verification, recovery or export to finish. Quit Tape Shelf and install the disk image once. Future update checks work without a GitHub account.

You can also [build from source](https://github.com/Cederman/TapeShelf/blob/v1.0/README.md#build-from-source) without an Apple developer account.
