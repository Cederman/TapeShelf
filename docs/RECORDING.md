# Record from a tape on this Mac

[Supported hardware and inputs](HARDWARE.md) · [Player setup](PLAYBACK.md) · [Review and edit](SMART-TRIM.md)

These steps cover Elgato PAL recordings in Archive. For another camera or adapter, use **Video source** in the same Viewfinder and [record a short QuickTime test movie](HARDWARE.md#record-a-test-movie).

**Open Tape Shelf · Viewfinder**. The picture and sound can stay on between tapes. **Preview only** means nothing is being saved. **⌘H** hides Tape Shelf. Closing the idle window minimizes it. Click its Dock icon or use **Window → Show Viewfinder** (⌘1). **Window → Keep Tape Shelf in Front** keeps it above other windows. A Mac reboot or explicit Quit ends the app.

## Read the viewfinder

Choose **Viewfinder** (⌘1). The three lights track the USB connection, incoming frames and PAL sync. They say nothing about where the cassette is or what is on it.

| On the Mac | What to do |
|---|---|
| **Connect the USB adapter** | Plug Elgato Video Capture V2 into the Mac. Tape Shelf checks automatically. If it is already connected, close any other app using it and choose **Check now**. |
| **Waiting for tape video** | Check the selected socket and the cable from the player. **Show input** reveals what the adapter sends. **Back to connection help** restores the illustration. |
| **Stable PAL sync** | Check the actual scene and audio meters. A lens view or menu can also have stable sync. |
| **Waiting for video to return** or **Recording without video** | Check the player and cable. If the recording clock is running, the Mac is still saving the input. |
| **Playback looks paused** | Check the player. A quiet black scene can also trigger this message. Recording continues. |
| **Last live frame** | The image has stopped updating. Wait for fresh frames before judging the picture. |
| **Recording paused** after USB loss | Stop the player, reconnect the capture adapter and check the picture and settings. **Ready to resume** means the picture is back and the original settings match. Select **Resume** to continue unless you enabled automatic resumption. |
| **Different adapter**, **Different input** or **Restore settings** | Reconnect the original adapter on the same socket and restore the picture settings. To change inputs, finish this recording first. |

The illustration appears over a confirmed idle field. Fresh moving or weak pictures go straight to the display. Changes in the coloured border never enter the recording, a still or AirPlay.

## Plan storage before a transfer

Open **Plan** beside Record (⇧⌘R). In a narrow window look for the drive icon. The planner works before a USB device is connected. Select a local folder, set **Plan for** and choose **Keep free**. Changing the estimate never sets a timer. If you choose a time limit, the planner uses that duration.

**Save Storage** closes Plan and keeps just the folder and **Keep free** setting. The folder lasts until you quit. Tape Shelf remembers **Keep free** next time you open it. **Cancel** leaves both settings unchanged.

For an external drive, use a local APFS or exFAT volume. After reopening Tape Shelf, select the folder again in **Plan** and hover over **Record** to check the destination. Try at least 30 seconds before a long transfer. **Checked** should advance once the first part closes and passes verification. An MKV can appear in Finder before it passes that check.

To use a title, timer or **Capture Again** for this take, choose **Start Recording** or **Arm Recording** in Plan. Both actions also save your storage settings.

**Estimated size** is how much the checked parts might take up. Tape Shelf uses the median size per minute from the latest suitable PAL recording in Archive with the same compression. It needs at least four checked parts of ten seconds or longer with both picture and sound, evidence of playback and less than half the readings on the adapter’s blue screen. A short blank ending has little effect on the median.

**Example size** appears when there’s no matching recording. It uses a recent take with the other compression setting if available, or 450 MB/min as an illustration. Click the info button beside **Storage** to see where the number came from.

**Extra lossless compression** can make files smaller at the cost of more processing and longer file checks. Both settings preserve every incoming pixel and both audio channels. Savings depend on the picture. Choose this option in Plan for one take, then choose **Start Recording** or **Arm Recording**. The next take starts with standard compression. **Save Storage** only saves the folder and reserve.

**Disk budget** is how much free space to aim for. The adapter sends about 1.24 GB of uncompressed video and 11.52 MB of stereo audio per minute. Allowing for indexes and a safety margin brings that to **1.386 GB/min**. The budget also includes **Keep free** (2 GB by default) and at least 1 GB for file checks. Tape Shelf doesn’t set aside the whole amount on disk. It compresses the picture losslessly as it records.

| Planned length | Example at 450 MB/min | Disk budget with default settings |
|---|---:|---:|
| 30 minutes | 13.5 GB | 44.58 GB |
| 1 hour | 27 GB | 86.16 GB |
| 2 hours | 54 GB | 169.32 GB |
| 3 hours | 81 GB | 252.48 GB |

If the estimate fits but the budget doesn’t, you can still start above the safety threshold. A noisy tape could fill the available space early. **Conservative time** uses the full budget rate. Choose a larger local disk for a long unattended transfer.

**While recording**, click the disk readout to see the actual average per minute and how much of each checked total is video and MKV overhead, PCM audio and part indexes. The readout also shows pending input, free space and the finishing allowance. After enough parts verify, a second time estimate reflects recent compression. Allow extra room for the signal log, project and any exports.

**Low space** brings a warning around five minutes of conservative time left. Choose **Pause** to stop accepting new media while pending parts finish, or **Stop…** to finish the recording. Pause the physical player separately. If space runs low while paused, free up space on the recording drive or finish the recording. Tape Shelf checks again automatically. A manual pause lasts until you choose **Resume**.

During recording, Tape Shelf stops at the safety threshold and tries to finish saving what it received. The reserve applies to quick recordings too. The allowance for finishing grows with pending work. A sudden disconnect or competing large write can still prevent a clean finish. Keep the entire folder for recovery.

## Start a transfer

Check the tape’s current position. **Record** starts saving immediately. For a complete pass, cue the player to the beginning and start recording on the Mac before you press Play.

1. **On the Panasonic**, use the [playback checks](PLAYBACK.md) for your cassette. Check its write protection. Keep **REC** and **AUDIO DUB** untouched. Position the tape where you want it and hide the camera's counter.
2. **On the Mac**, press **Record** (⌘R). Saving starts immediately with a date and time for the title. No naming dialog opens. The default destination is **Movies**, or the local folder you selected in this session. Hover over Record to see the path. For a different disk or a timer, open Plan beside Record (⇧⌘R) first.
3. Check that **Recording** appears and the frame count advances. The app buffers the first incoming frames and sound while it checks the disk. If it reports a problem, fix that before starting the tape. A manual recording can include blank sections, camera text, the lens view and microphone sound. Keep the camera pointed away from private scenes.
4. **On the Panasonic**, if the tape is stopped and you are ready to play, press **▶ PLAY** once. If it is already playing, leave it running. Check for the expected scene, the white audio meter moving during sound and the **Checked** time advancing after the first part closes. Use **Mark Moment** (⇧⌘M) for a bookmark. **Mute** affects listening only. Both incoming audio channels are preserved.

Use the **camera** (⇧⌘S) for a [still picture](ARCHIVE.md#save-a-picture). Double-click the picture or press **⌃⌘F** for full screen. Move the pointer to bring back the controls. **Esc** returns to the window. The elapsed recording time stays visible. These controls don't change the master.

## Watch while recording

As soon as a picture arrives, you can [start AirPlay](ARCHIVE.md#watch-on-an-airplay-tv). The Viewfinder timeline appears when the recorder has saved its first pictures.

**Finding scenes** appears beside the count of verified parts. Hover over the flag to see how far the scan has reached. Tape Shelf uses Apple’s Vision framework on your Mac to compare scenes after each part passes its checks. **Scene scan on hold** means the recorder needs the extra time. The scan resumes automatically.

- Drag back to watch any part of the current recording. The **Replay** badge shows how far you are behind. The red **Recording** clock keeps counting the incoming tape.
- Press **Space** or use the button beside the timeline to pause or play what you’re watching. Dragging from Live or Play resumes playback when you let go. In Replay, press **←** or **→** to pause and step one frame. Press **←** from Live to start Replay one frame back.
- **Mark Moment** and **Save Still** use the recorded picture on the Mac. **Go Live** brings the Mac and TV back to the incoming signal. The TV can lag by a few seconds.
- **Pause Recording**, **Resume Recording** and **Stop Recording…** control capture. Tape Shelf asks before changing capture during Replay. If recording finishes while you watch, Replay continues from the same place. **Back to Live** then ends TV playback before showing the camera again.

If the drive falls behind, Tape Shelf gives recording priority. Replay can stop and the viewfinder can skip updates while the recorder catches up. A pause in the preview alone won’t tell you whether the recording lost a frame. Watch **Checked** and [review any input warnings](#finish-and-watch) when the take finishes. Other tapes are available in Archive once recording ends.

## Estimate tape time

Choose **Set tape length** beside **Diagnostics** before or during a recording. In a narrow window, look for the film icon. During Replay, use the timeline controls. Pick the printed label and the speed used to record the tape. Tape Shelf remembers the choice. Open it again to change it or choose **Clear**. You can always start recording without setting a length.

| Tape | Example label | SP | LP |
| --- | --- | ---: | ---: |
| PAL VHS | E-180 | 180 min | 360 min |
| VHS-C | EC-45 | 45 min | 90 min |
| PAL Video8 or Hi8 | P5-90 | 90 min | 180 min |
| MiniDV | 60 | 60 min | 90 min |

Use **Custom** for a different total in minutes. This estimate assumes you started at the beginning and subtracts recorded time, including blank sections. It cannot tell where the tape is, whether it contains a full recording or which speeds the player supports. **Past estimate** leaves the recorder running. **Disk** estimates available storage. Set an automatic stop separately under **Plan → Limit**.

## Recording Options

Use **Plan** (⇧⌘R) to choose a folder, enter a title if you know it or set automatic controls. Choose **Start Recording** or **Arm Recording** in that sheet to use those options. The red **Record** button in the main window always starts a new manual capture, without a timer or gap limit. The low-space safeguard remains active. It never assumes the previous cassette is still loaded.

Each setup starts in manual mode without a time limit. The Mac cannot operate the tape transport.

Before a long transfer, plug the Mac into power and check that the battery percentage holds steady or rises during a short preview. If it keeps falling, check the charger and cable first. Keep the recording disk connected. The [system activity](https://developer.apple.com/documentation/foundation/processinfo/activityoptions) runs from capture preparation through verification. Switching apps, a screen saver or the display going dark should leave recording running. Closing the laptop lid, forcing sleep, losing power or shutting down can interrupt it. After [system sleep](https://developer.apple.com/documentation/appkit/nsworkspace/willsleepnotification), check the player and picture before resuming manually.

| Choice | What happens |
|---|---|
| **Limit → 12 seconds** | Useful for checking a sample. Once saving begins the Mac closes the recording near the selected time. A partial final frame or sound block can change the exact duration. Press **STOP** on the Panasonic separately. |
| **Start → On playback** | Choose **Arm Recording** to wait for two consecutive qualifying one-second intervals. The app looks for the VCR signal, stable PAL, motion, detail and audio together. **Start Now** overrides the wait. **Disarm** cancels. Some quiet or damaged scenes will be missed. Use manual start to keep them. |
| **Include up to 3 seconds** | Only while armed. The buffer stays in memory until a start. It counts toward the time limit and can include the camera's lens view. Disarming discards it. |
| **Resume after USB loss when moving video and sound return** | Off by default. Applies only to this recording. The input and controls must match and two playback intervals must qualify. **Wait for Me** returns to manual resume. The report lists the interruption. A manual pause stays paused through a disconnect. Reopening the app never resumes recording. |
| **After a gap** | **Alert only** keeps recording and shows a Check badge in the Dock. To stop automatically, choose what counts as a gap and a length of 2, 5, 10 or 20 minutes. You can also change this in **End watch** after pressing Record. |

## Blank sections and logs

**End watch** appears alongside Mark Moment while recording. A likely blank can appear after 15 seconds of steady idle blue following playback. After 45 seconds the Dock can ask for attention. Check the screen for the elapsed gap and when moving picture and sound were last measured. If playback has never been observed, check the player, input and cable. A long quiet still, dark picture or stopped lens view can prompt a check after two minutes.

**Alert only** is the default. Dismiss Gap silences that check until moving picture and sound resume. Ejection, a pause and a disconnected cable can look like blank tape. Later recordings can follow a long gap.

**Automatic finish** waits for moving video with sound first. A new picture, an unreliable reading or a break in delivery interrupts the timer. Tape Shelf keeps the whole gap up to the stop. Stop the player separately.

- **Finish after … idle** looks for the adapter’s blue screen without PAL sync and steady low sound on both channels. A brief audio peak can restart this timer even if video never returns.
- **10 or 20 min idle** also works with players that keep sending PAL after playback. If the tape signal switches to near-black noise and both channels stay very quiet, End watch shows **Dark picture and low sound**. The full time must pass in that state. Time on blue and time on a dark picture never add together. A dark scene alone won’t start the timer. If the check fails, this rule waits for fresh playback before trying again.
- **No video for … · ignore sound** requires the adapter’s blue screen without PAL sync. It counts the gap even if sound continues. You could lose audio or later scenes. This choice leaves both audio channels in the recording and doesn’t change Smart Trim.

Changing the setting starts a fresh timer. **Timer remaining** shows how long until the Mac finishes. The final 30 seconds are included in the limit. **Keep Recording** (⇧⌘K) cancels the timer for this gap. It can start again after moving video with sound returns. A separate time limit or low disk space can still end the recording.

**Short test** limits of 35, 50 and 80 seconds also require a very quiet input and no VCR flag. They give you 15, 30 and 60 seconds respectively to cancel.

**Stop the player separately.** Tape Shelf cannot read the cassette position, see whether a second scene lies ahead or stop the motor.

Choose **Log** during capture or **Report → Show Log** afterward. Each new recording has a local [CaptureLog.jsonl](CAPTURE-LOG.md) containing one reading per second of connected input, recording events and frame references. Keep the whole recording folder. **Report → Log Guide** shows a field reference and a [Python reader](../Tools/read_capture_log.py) for checking or converting the data. A recording made before 0.7 keeps its original indexes.

The [JSON Schema](../Tools/CaptureLog-v1.schema.json) describes each log entry for other apps. Apply it line by line. Use the reader to check sequence numbers, checksums and frame references across files.

## Pause, resume and inspect a join

1. **On the Mac**, choose **Pause Recording**. Capture pauses and pending checks can finish. **On the player**, pause or stop separately if you want to keep your place.
2. Check the picture and input settings. Select **Resume Recording** on the Mac when the next section should begin. The recording clock excludes a deliberate pause. The original timestamps remain in the packet indexes.
3. **In Archive**, look for **Resumed after pause**. Press Space to play across the join. Use [Smart Trim](SMART-TRIM.md) to remove a repeat from an export or keep the original sequence.

Operating the player alone does not pause the Mac. It may keep saving a frozen scene, a blank signal or search noise. The log can suggest sections to check. It cannot determine the direction of a scan or retrieve footage the player skipped. If part of the recording is missing, use **Capture Again** to make another pass.

## Quit safely

During recording, **⌘Q** asks before stopping. Return or Escape dismisses the prompt. If the End watch countdown is visible, this also cancels it for the current gap. A manual pause stays paused. An armed or interrupted recording can still start or resume if you chose automatic playback detection. **Finish and Quit** saves and checks the recording, then saves the shelf before closing. **Disarm and Quit** discards the buffered lead-in. Stop the tape deck separately.

Finish any open dialog first. If a save fails, Tape Shelf stays open so you can correct the problem and try again. Wait for checks, recovery, stills and exports to finish before quitting.

## Finish and watch

1. **On the Mac**, click **Stop…** (**Stop Recording…** during Replay) or press ⇧⌘Return. Choose **Finish Recording** to end it. The Mac keeps recording while you decide if it was already running. Timers, a chosen gap limit and low disk space can still end the recording. **On the Panasonic**, press the long **STOP** below PLAY. If the mechanism strains, stop the player immediately.

   **Keep Recording** or Escape dismisses the prompt and cancels any active End watch countdown for this gap. A manual pause stays in effect. After a USB interruption, **Cancel** leaves automatic resume on if you chose it. Select **Wait for Me** to resume manually. Disarming requires confirmation too.

2. Keep the Mac awake and the recording drive connected through **Checking files**. Once all parts pass, **Recording finished** shows the title, finish time, duration, size and number of verified parts. Check any input warnings. A file can pass verification even if the adapter sent an incomplete picture.
3. Choose **Review in Archive** to open this take and press **Space** to play it. If you want to name it or read the report first, choose **Back to Viewfinder**. Just after a transfer, **Name…**, **Report** and **Show Files** are available under the live picture. You can also edit the label later in **Archive** (⌘2).

You can unplug the capture adapter once the recording finishes. Leave the recording drive connected. The summary stays in Viewfinder (⌘1) until you review the take, dismiss the summary or start another recording. During Replay it waits until you return to live view. After a restart, Tape Shelf looks for the same recording when it checks Archive. If the drive was offline, [reconnect it and refresh Archive](ARCHIVE.md#find-a-tape).

Keep the parts, indexes and report together. For a **Recovered copy**, check the ending and any gaps. Keep the original folder. For a separate movie, see [Export a movie](ARCHIVE.md#export-a-movie).

Every attempt gets a separate folder. Inside `Capture/`, Tape Shelf normally closes a part about every 15 seconds. It can check each part while the next one records. After an interruption, recovery can use the completed parts and check what survived in the last one. Keep the numbered FFV1/PCM files with their indexes.

When recording finishes, check the chapter count beside the saved date. If you see **Partial scene scan**, open **Archive → Chapters** and choose **Find Scenes** or **Scan Again** to check the whole recording.

Once checks finish, the folder also contains `Recording.tapeshelf`. Double-click it to review the recording. **Chapters** shows any [scene breaks](SMART-TRIM.md#find-chapters) found during capture. Check the names and positions before exporting. On APFS, choose [Consolidate Recording…](SMART-TRIM.md#keep-one-editable-mkv) in Archive to keep one lossless MKV as your editable original. **Export… → Full MKV** saves a separate movie beside the project. Both keep the interlaced picture and original sound. [Check the export destination](ARCHIVE.md#export-a-movie) and [back up the whole folder](ARCHIVE.md#move-or-back-up).

By default the MP4 uses 768 × 576 square pixels at 50 frames/s. The top field first assumption matched a short PAL test. Check motion and speech on other tapes before a long transfer. The timing report estimates the difference between the capture clocks. Only watching a recognizable movement with matching sound can establish whether it looks in sync.

**Press ⌘2** to open the [Archive](ARCHIVE.md). Use **Capture Again…** to make another pass of the same cassette, **New Tape…** for another cassette and **⌘1** to return to the viewfinder. The original title can be edited in the archive without renaming any recording files. Open [Smart Trim and Chapters](SMART-TRIM.md) to review blank stretches and organize scenes before export.

## If something goes wrong

- **Blue picture** means the adapter may be sending its own idle pattern. Check [playback](PLAYBACK.md) and stop the tape if necessary. A high frame count alone cannot identify recorded material.
- **Lost USB connection** → press **STOP** on the Panasonic. Keep the window open. The app retries a released USB connection and restores the previous controls when possible. Check the picture, then use **Resume** to continue an interrupted recording or **Stop… → Finish Recording** to end it. If the driver could not release USB, finish the capture before quitting and reopening. The tape cannot be paused by the Mac.
- **Storage or file warning** → stop the Panasonic, let checks finish and keep the original folder. Use the folder icon (**Open Capture…**) to choose the recording folder or its `Capture` subfolder. If offered, choose **Recover…** and select a local destination with room. Recovery works on a new copy. Review the report for the last readable packet and missing sections. Never discard the original on the strength of the status alone.
- **The capture queue filled** → stop the player. A drive can pause long enough to fill the buffer even when it copies large files quickly. Check **Report** for errors on individual parts. If the verified time is zero, keep the entire folder, including the `.incoming.mkv` files and their indexes. Choose **Recover…** and save the copy on the Mac’s internal drive. Before another long transfer, make a short test recording and watch for **Checked** to advance after the first part closes.

**Saved · check playback** means the files passed their checks but the app could not confirm tape playback. Check the actual scene before leaving a transfer running.

**Saved · check input** means the files verified and the incoming signal had a possible problem. Choose **Review…** to see where to look. **Check near** takes you up to two seconds before the first flagged picture. Press Space to watch it. The report lists other affected times.

**Validation limit.** Short physical transfers and synthetic recovery tests have passed. Full unattended playback, warnings on a known blank tail, hardware-triggered starts and long-term sync still need a physical check.
