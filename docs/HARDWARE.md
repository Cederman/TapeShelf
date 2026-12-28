# Which hardware works with Tape Shelf?

Tape Shelf records PAL through **Elgato Video Capture V2**. Viewfinder also [lists cameras and adapters that work with AVFoundation](#preview-a-macos-video-source). The player supplies an analogue picture and sound. The USB adapter converts them for the Mac.

| Component | Support today |
|---|---|
| Mac | Apple silicon. The app and USB library require macOS 26.0 or later. A 2021 M1 Pro meets the CPU requirement. Test on the intended Mac before a long transfer. |
| Capture adapter | Elgato Video Capture, USB vendor and product `0fd9:0037`, device revision `4002` (hex). Verified on Apple silicon, macOS 26.6, at 480 Mb/s through a hub. Other revisions of that pair can match the driver but are unverified. |
| Picture | Yellow composite, PAL 625/50. Tested with the Panasonic NV-M5 and VW-AM5E adapter, and the Canon UC200. The S-Video socket can be selected in the app. A real S-Video transfer is still to be checked. |
| Sound | The white input carries left or mono. Leave red disconnected for a mono source. Both incoming channels are preserved. Listening in mono sends the white input to both ears. True stereo separation remains to be verified with a two-channel source. |
| Cassette and player | A matching player is essential. The Panasonic takes full-size PAL VHS and plays SP. The Canon is an 8 mm machine. A Hitachi menu reached the Mac through SCART, but that alone does not establish tape playback. |
| Other macOS video inputs | Experimental preview, meters and QuickTime test movies for compatible AVFoundation inputs. Try a short test pattern before relying on any device. |
| Outside the current archival support | USB webcams, other USB capture products, HDMI, direct DV/FireWire, NTSC and SECAM. A player with a compatible PAL analogue output can be tried independently of its tape format. This would be an analogue transfer. |

## Capture checks by connector

The December 27, 2026 check used one Elgato Video Capture V2 (`0fd9:0037`, revision `0x4002`) on Apple silicon with macOS 26.6 (25G72).

| Connector and driver | Observed mode | What passed |
| --- | --- | --- |
| Composite through libevc | 720 × 576 UYVY, 25 frames/s, 48 kHz stereo PCM | The adapter’s blue idle output and quiet sound produced three verified parts after a pause and a simulated interruption. The driver closed and reopened. Earlier checks with the players above covered PAL pictures. |
| S-Video through libevc | PAL socket selected, idle output | The driver opened this socket and switched back to Composite. A picture and sound from an S-Video source still need a check. |
| Same adapter through AVFoundation | No video or audio endpoint | Use the standard app for this model. |

The [fractional-rate tests](DEVELOPMENT.md#check-a-source-clock) use generated pictures and sound. Only Elgato PAL has an archival recording path in the app.

## Check the connection

1. **On the player**, use the video and audio **outputs**. With SCART, check the adapter points out of the player. Follow the [player-specific guide](PLAYBACK.md) for the controls.
2. **On the Mac**, open Viewfinder with ⌘1. Close any other app using the same USB device. Choose the input you actually wired. For the yellow lead, use **Composite**.
3. **Check the device name** in the input control. The app shows it once the driver starts streaming. A smaller window may shorten the name. The input menu and accessibility description give the full model. The adapter can be active while waiting for video.
4. **Check a moving scene and the audio meters** before recording. Use **Show input** to see a confirmed idle field. A blue field, a player menu and the camera lens can all arrive through a working cable. No signal reading identifies the tape, its position or whether more scenes follow.
5. If USB drops during capture, stop the player, reconnect and inspect the scene before resuming. Keep the disk attached. If the device disconnects during Resume, the app discards that request. Check the input again before continuing. [Recording and recovery](RECORDING.md) explains how to continue a take and check the join.

Connect **one Elgato at a time**. The app checks for a single matching USB device before opening the driver. Two units with the same model and revision look alike, even if you swap them during a disconnect. Reconnect the original adapter and check the picture before resuming.

The connection name describes the **USB adapter**. Composite and S-Video carry no reliable player model or tape identity. Changing the camera instructions in Guide never changes the hardware. Capture profiles include the adapter name, USB ID and revision when available. They omit the serial number. Older recordings remain readable.

## Check responsiveness without a cassette

Use the camera's live picture or a player's menu. Leave the tape out and confirm that no recording, export or still save is in progress.

1. **On the Mac**, switch between Viewfinder, Archive and Guide with ⌘1, ⌘2 and ⌘3. The selected tab should change immediately. Tab to the navigation and use the arrow keys to move the gold keyboard focus along with it.
2. **On the camera or player**, turn off the source while leaving the USB adapter attached. The device name should stay visible. A decoder idle field can lead to the waiting scene. A real blue or black picture may still be valid video.
3. **At the Mac**, to check USB recovery, unplug only the capture adapter. Leave the hub, disk and power connected. The viewfinder should clear its last frame, remove the device name and prevent a new recording. You can still open **Plan**. Switch pages while it waits.
4. **Reconnect the adapter** and turn on the source. Wait for the device name, then look for a fresh moving picture. Confirm the meters react if the source supplies sound. Reconnecting a device alone should never start a new recording.

The `make test-reconnect-soak` and `make test-capture-navigation` tests exercise delayed release and repeated recovery. A physical check also includes the time the USB controller and driver take to report the change. To test interruption during a recording, use a replaceable test source in a separate session.

## Preview a macOS video source

Open **Video source** in Viewfinder. If an Elgato is sending a picture, click its name instead. The standard app lists macOS video inputs automatically. Connecting a camera adds it to the menu. Choosing one opens it and can prompt for camera access.

Check the **Audio** menu. Tape Shelf uses the same device or one linked audio input when macOS can identify it. Choose an input yourself if none appears beside the picture. Built-in inputs always require a choice. Use **No audio selected** to close the sound input.

A disconnected source keeps its name in Viewfinder. Plugging it back in can reopen the same device. Choose **Disconnect Video** to release it, or **Elgato Video Capture** to return to the PAL sockets. Tape Shelf waits for the old input to close before opening the next one.

The tested Elgato Video Capture V2 uses vendor-specific USB interfaces. On macOS 26.6 it did not appear as an AVFoundation video or audio input. Use the standard app for that adapter.

The preview can display common RGB and YUV image buffers and individual JPEG frames. The meters read the first two channels of supported uncompressed audio. **Details** shows the actual dimensions, cadence, field information and audio format. A device can supply progressive frames even when its analogue input is interlaced. Missing field order or colour information stays unknown.

### Record a test movie

1. Use the standard **Tape Shelf** app. Pick a disposable test source with clear motion and a sound cue. Check the selected picture and meters. A connected adapter may be sending its own idle screen. If you want silent video, choose **Audio → No audio selected**.
2. Press **Record…** (⌘R). Choose a local folder and click **Record**. Start with five seconds. Video can be uncompressed. For example, 1920 × 1080 BGRA at 30 fps takes about 250 MB per second. Keep an eye on free space.
3. Press **Stop** and wait for **Movie saved**. Click the folder icon, then open the movie in QuickTime Player. Other players may have trouble with the native video format. Check the picture, sound, channel order and sync. The app checks that the requested tracks are readable. The movie stays outside Archive. Plan, Pause, Resume, live stills and live AirPlay are unavailable for this source.
4. If the input disappears, changes format or stops sending data, Tape Shelf ends the movie. Keep any partial file and check it. Reconnecting can restore the preview. Press **Record…** again for a new file.
5. Before pressing **Done**, choose **Details → Copy Report**. If the device never appeared, choose **Copy Input Report** from the video source menu. Review the text and paste it into [issue #5](https://github.com/Cederman/TapeShelf/issues/5). Add your Mac model, adapter model and revision, connector, expected signal and what you saw and heard. The app leaves out device names, IDs, paths and media. It sends nothing automatically.

The report includes the first audio timestamp relative to the first picture. A positive value means the first audio sample starts later. Use a visible and audible cue to check sync and repeat it near the end to check for drift.

The optional developer app **Tape Shelf Preview** and Interface Lab remain read-only for live inputs.

No AVFoundation mode has passed an archival recording test. To evaluate one, use a known test pattern with different markers on alternate lines, separate left and right cues and an audio and video sync point. Check an external UVC source first, then an analogue USB adapter. Record the Mac and OS, model, revision, connector, delivered layout, cadence, sound, timestamps and drops. Omit endpoint IDs, serial numbers, paths and media. Release the device before testing a disposable PAL take in the standard app.

## Adding a capture adapter

The [capture coordinator](../Diagnostics/CaptureBackend.swift) switches between Elgato and AVFoundation in the standard app. A new backend requires code and hardware validation.

1. **Recognize and claim the device.** Implement [CaptureBackend](../Diagnostics/CaptureBackend.swift) with a selection ID scoped to the backend. Enumerate without opening a stream. The [USB watcher](../Library/CaptureDeviceArrival.swift) counts Elgato matches without claiming them. The app uses libevc and libusb for that family. The driver reports the revision after opening the stream. Never send its control transfers to another device.
2. **Separate arrival, connection and picture.** Arrival can wake a pending retry. Announce `MonitorDisplay.connected` only after a successful stream start. Pass settings, loss, recording status and fresh frames through the current session. Discard late replies after a route change. Drain transfers before releasing ownership or reopening. A failed drain must inhibit retries. Preserve the difference between no device, no picture, weak picture and a valid lock in [ViewfinderSignal.swift](../Library/ViewfinderSignal.swift).
3. **Meet the media contract or extend it explicitly.** [The callbacks](../Diagnostics/Monitor.swift) supply packed UYVY, 720 × 576, 829,440 bytes per complete frame at 25 frames/s with both fields intact. PAL 4∶3 uses a 16∶15 sample aspect ratio. Audio is signed little-endian 16-bit interleaved stereo PCM, 48,000 sample frames/s, four bytes per sample frame. Use a shared monotonic nanosecond clock and document when each block was timestamped. Report incomplete frames, discontinuities and audio errors. Copy temporary buffers into bounded queues. Keep display work, storage, decoding and compression off the driver callback.
4. **Gate device-specific features.** Define the available sockets, pixel format, field order, audio mapping, lock readings and controls. The tested decoder's uniform blue field, timing comparison and grouped picture writes are specific to it. The optional control writes require revision `0x4002`, PAL and composite. See [the driver notes](../Vendor/libevc/UPSTREAM.md) and [input routing](../Library/VideoInput.swift). Do not apply a blue or silence rule to another device without calibration.
5. **Protect the master.** Extend [the capture profile](../Recorder/Session.swift) and [signal log](CAPTURE-LOG.md) if needed. Refuse an incompatible mid-take resume. A new standard needs matching timestamps, geometry, levels, field order, audio timing, storage forecasts, stills, activity classification, export and AirPlay tests. Start with [packets](../Recorder/Packets.swift), [storage](../Recorder/Storage.swift) and [media verification](../Recorder/Media.swift). Changing a USB ID alone is insufficient.
6. **Test in stages.** Run `make test test-interface test-recorder test-reconnect` with synthetic inputs, then `make test-combined` for local loopback. With suitable hardware, use a replaceable test source of known duration, motion, colour, separate left and right cues and an audio/visual sync reference. Check the beginning and end, genuine blanks, quiet scenes, pause, search, power loss, USB return and incompatible-device refusal. Compare the input with the saved parts, log, Archive playback, export and TV output. Record the exact hardware, OS, limits and results in your change notes before advertising support.
