# Archive on this Mac

Open **Tape Shelf** and press **⌘2** to browse the archive. **⌘1** returns to the viewfinder. **⌘3** opens the illustrated guide for the Panasonic and Canon. All three share one window. You can browse during a transfer and see its status without leaving Archive.

## Find a tape

**Shelf**, **Sleeves** and **Catalog** show the same collection. Use **⌘F** for a title, description, note, named moment or saved chapter. Press **Return** to focus the first match. A new search starts at the top. Filter for **To review**, **Locate folder**, **Undated** or **With moments**. Choose **Group by decade** from the sort menu to group by filming date. Focus a tape, use the arrows to browse and press Return to open it. **Esc** goes back.

**Review notes** points to a recording with something to check. **Locate folder** means the saved path can’t be reached. A disconnected drive or moved folder can explain that. Reconnect the drive and choose **Refresh** first. **Check folder** means something about the contents needs attention.

- **Record** (⌘R in the viewfinder) starts a separate recording immediately, with a date and time for a label. After the file checks, click **Name…** or rename the tape here with **… → Edit Tape Label…** (⌘I). The shelf stores your label, so keep its index with your backup.
- **New Tape…** opens the recording setup with a fresh identity. Use it for a different cassette even when the sleeve matches a previous one.
- **Capture Again…** adds another recording to the current tape. It never rewrites an earlier pass. Check which cassette is in the Panasonic yourself. The Mac cannot read a physical label or know the tape position.
- Use **Edit Tape Label…** to label a tape, set VHS, VHS-C or Video8, choose a sleeve colour and add notes. Film dates accept a year, year and month, or full date such as `1989-06-12`. Leave uncertain dates blank. The date the Mac recorded the tape is kept separately.
- The **…** beside a clip lets you reorder it, move it to another tape or separate it. This changes the index only. An emptied label with notes, a description or a film date is retained.

## Recording sizes

See the size beside each tape in **Shelf**, **Sleeves** or **Catalog**. If you have captured the same tape several times, the total includes all its clips. Open a tape and select a clip to see its size, the average per minute when duration is known, and the size of a linked MP4 export separately.

- **—** means the size is unavailable. **≥** marks a partial total, for example when one clip is on a disconnected drive. Reconnect it and use **Refresh**.
- Totals count the logical lengths of known recording files, including indexes, logs and retained work files. Hard links within a tape count once. Unrelated files and separate MP4 exports are excluded. Cloned files and filesystem overhead can change how much space the volume actually uses.
- For a new recording, use [Plan storage](RECORDING.md#plan-storage-before-a-transfer) in the viewfinder. An earlier tape's compression rate may be very different.

## Watch and check

Open a tape and choose a clip. Press **Space** to play or pause. Drag on the timeline to scrub. Archive reads the original parts in `Capture/` and checks each part the first time you use it. Keep the drive connected. Playback, Smart Trim and chapter previews leave the originals in place. Tape Shelf saves a separate movie only when you export.

Control-click the speaker to choose **White input · mono** for the Panasonic or Canon, or **Both inputs · stereo** for a stereo source. Live listening pauses during playback and returns on Pause. The tape deck continues to run independently.

Tape Shelf opens in Viewfinder with your previous display settings. It remembers your Guide page, camera model, AirPlay sound settings, Archive search and filter. Starting a recording or connecting to a TV always takes a separate action.

If you quit while watching a finished Replay, open Archive to continue. If you also had a different tape open for editing, Archive reopens that tape first. Choose the new recording to resume Replay there.

If you quit during review, open Archive again to pick up where you paused. Tape Shelf remembers the tool, zoom, selected note, included clips, sound settings and unfinished range on this Mac. Choose **Save Range** to apply that range. If you were editing a separate Finder copy, reopen its project to return to your place. Going back to the shelf before quitting leaves the review closed.

| Key | While reviewing a clip |
|---|---|
| Space | Play or pause |
| K | Pause |
| J and L | Back or forward five seconds |
| ← and → | Pause and step back or forward one PAL frame (40 ms). Option-arrow also works. |
| ⇧⌘M | Name a moment at this position |
| ⇧⌘S | Save the current picture as a PNG |
| I and O | Set in and out points for a shorter copy |
| ⌥⌘1, ⌥⌘2, ⌥⌘3 | Switch between Tape, Smart Trim and Chapters |
| ⌥⌘← and ⌥⌘→ | Previous or next note, section or chapter in the active tool |
| Z | Switch between the full recording and a closer view of the timeline |
| ⌘Z | Undo typing in a title, or undo the last saved trim or chapter edit |
| Tab and Shift-Tab | Save a chapter name and move to the next or previous title |
| ⌘E | Review MP4 export settings |
| ⌘H | Hide Tape Shelf |
| Esc or ⌘[ | Go back one screen. On a Swedish keyboard, use ⌘⌥8 for ⌘[. |
| ⌘M | Minimize the window |

On **Tape**, open **Capture details** for the tape code and the verification date. For a single capture, the clip menu is here too. If the tape has several captures, their menus and selection boxes stay visible. **Report** opens the recording log and checks.

**Signals** beside the timeline shows or hides motion and peak audio. Smart Trim shows the graphs by default. You can change them separately in Tape, Smart Trim and Chapters.

**Tape** groups notes by time. Use **Previous** and **Next** at the bottom of the inspector to visit moments, signal checks, joins and audio peaks. These controls stay in place as the list scrolls. A mint outline marks the selected row. Two notes at the same time remain separate stops.

The time under the picture is the playhead position in the original recording. Use **−5 s** and **+5 s** to move by time. Select a star, warning or audio peak to jump there. A stale preview or a gap can make a mark uncertain. A full-scale audio sample is a reason to listen at that point.

**[Smart Trim and Chapters](SMART-TRIM.md)** let you look for gaps, compare both sides of a cut and place chapter names at the start of new scenes. Suggested cuts stay in the movie until you select them. You can inspect the resulting duration, cuts and chapter times before exporting. New recordings keep those decisions in the project. Use **Tape → Recording notes** to add details that should travel with that recording. The tape label and its notes belong to your shelf.

If you see **Saved · check input**, the master files passed verification. Check the picture and timing at the flagged position. **Check near** shows the first affected time, prioritizing an incomplete picture. Select that time to cue up to two seconds earlier, then press Space.

**Show Log** in the clip menu or **Report → Show Log** reveals `CaptureLog.jsonl` for captures made in 0.7 and later. The [signal log guide](CAPTURE-LOG.md) covers timestamps, settings, per-second audio and image measurements, warning ranges and exact frame references. **Report → Log Guide** reveals a copy and a local reader inside the app. A recovered folder retains the original recording’s log identity. Keep both folders.

**Verified** covers the files that were checked. It says nothing about whether the original recording looks good, whether the lens was showing instead of playback, or how much tape is left. To check the files again, choose **… → Check Files** in the clip menu under **Capture details** or next to a clip.

## Save a picture

In the viewfinder, click the **camera** (⇧⌘S) during preview or recording. You get the frame on the Mac at that moment. Saving the PNG does not pause the tape or the recording. The master has both interlaced fields. The still combines them in static areas and uses one field around motion. The picture is 768 × 576 for 4∶3 or 1024 × 576 for 16∶9.

In Archive, pause or seek to a moment and click the **camera** next to the player. The app uses the original picture at the playhead and suggests a name with the tape label and time. Any text already in the video, including the Panasonic counter, stays in the picture. The Mac controls are excluded.

The first save shows a preview. Select **Save more stills here without asking until I quit** if you want to collect several. Control-click the camera for **Save Still As…** or **Ask Where to Save Each Time**. Automatic saves add a number if the filename is already taken.

## Watch on an AirPlay TV

Connect the Mac and TV to the same trusted home network. Press ⇧⌘A, or choose **AirPlay** next to the camera in Viewfinder or the speaker in Archive. Select **Start AirPlay**. Use the system picker to choose one TV for video. If a code appears on the TV, enter it on the Mac. macOS may ask for Local Network access.

**From Viewfinder** you can start as soon as the picture arrives, before or during recording. Select the input and **Sound on TV** before you start. The TV needs a few seconds to buffer. Use the Mac picture for marks and stills. Starting or stopping a recording leaves live AirPlay running. If the Mac falls behind, Tape Shelf stops AirPlay to protect the recording.

**During [Replay](RECORDING.md#watch-while-recording)** the TV follows the Mac. Drag to preview on the Mac. Release to send the selected position to the TV. Pause, Play and Go Live work on both. Near Live, the TV can hold your chosen frame for a few seconds while it buffers. You can also start AirPlay while already watching Replay. When recording finishes, you can keep watching on both screens even after unplugging the capture device. You can use AirPlay without an export.

**From Archive** you can stream the original without exporting. If paused, the TV shows **Press Play in Tape Shelf**. Click **Play on TV** or press **Space** on the Mac to start at the playhead. If the recording is already playing, it continues on the TV. Pause holds the current frame. During a new recording, use Viewfinder to watch Live or Replay.

**Stop AirPlay** ends the stream. Closing the popover leaves it running. Stop streaming before switching back to a live camera lens or microphone. Local listening pauses while the TV plays and returns on disconnect.

Both modes use a short memory buffer and a temporary, unencrypted link on the selected network. The Mac and TV need IPv4 on the same local subnet. A guest network that isolates clients can prevent playback.

**If the TV sounds out of sync**, open AirPlay during live playback. Watch an identifiable action with a sound, such as a door closing. Choose **Earlier** if the sound comes late or **Later** if it comes first. Each step moves TV sound by 20 ms, up to 300 ms each way. Wait for the change to reach the TV. **Reset** returns to the original timing. These adjustments apply only to the current stream.

**Compare on Mac for 10 s** lets you hear the white input locally while the TV continues. Expect the TV to be behind the live camera. The delay estimate measures the stream up to the player when it reports a time. The physical screen and speakers can add more delay. Adjusting the timing leaves pitch unchanged.

## Export a movie

For a single lossless file, choose **Chapters → Export MKV**. The count includes any opening chapter. The three steps cover the source and thumbnails, copying the tracks, then checking and saving the movie. See [chapters and thumbnails](SMART-TRIM.md#export-the-full-recording-as-mkv).

To share an MP4 or edit it in another app, follow these steps.

1. For a favourite scene, choose **Highlight…** beside a star. Adjust its boundaries. For a longer excerpt use **Set In**, **Set Out** or **Edit Range…**. Choose **Reset** to start over or **Save Range** to keep your In and Out points. Edits leave all source media intact.
2. Use **Export…** for the clip you’re reviewing. For an independent excerpt, use **… → Export a Range…**. For multiple recordings of the same tape, tick the clips, choose **Export Selected…** and use the arrows to set the order. Choose whether to use the saved ranges. The movie joins them directly. The elapsed time between separate recordings is unknown.
3. Start with **4∶3**, **Top field first**, **White input · mono** and **Keep elapsed time** for the tested Panasonic setup. Use **16∶9** only for an anamorphic wide recording. Compare the other field order on a short moving scene if motion judders. These choices affect the exported movie.
4. **Keep elapsed time** uses black or silence only on the missing track. **Cut missing sections** removes both tracks in each affected 40 ms interval, so valid sound or picture may be lost. Actual blue video or snow received from the player can remain in either version.
5. Choose a destination and **Export MP4**. **Show in Finder** reveals the result. The app builds from the checked masters and saves a timing summary next to the movie. Keep the JSON with the export for its timing details. Archive continues to play the original. Cancellation leaves previous copies and masters intact.

The top bar shows overall progress. Each of the three steps fills a third of the bar. They may take different amounts of time. For an MP4, Tape Shelf measures the source time, checks playback, then verifies the original parts and saves the movie with its timing notes.

The illustrated TV warms up before it shows the three steps. The cassette winds forward, then rewinds during the checks. The graphics follow the digital export and pause when it stalls. A connected player runs independently. Reduce Motion keeps the progress bar and skips the winding and power effects.

When the TV switches off, the summary stays open. Check the movie name, folder, duration and chapter count. **Show in Finder** selects the file. **Back to Review** or **Esc** returns to the paused recording. If you choose **Review While Exporting**, you can reopen the progress screen with **Show Export** or read the result with **Show Summary**.

**Editing in Concat** is optional. When macOS can find Concat, use **Open Concat** after export. Drag the verified MP4 into the editor and keep the file in place. The [handoff notes](SMART-TRIM.md#edit-in-concat) explain what stays with Tape Shelf.

The MP4 uses a regular frame rate. When the source clocks differ slightly, the copy can briefly repeat a picture or put two pictures in the same time slot and keep the later one. The JSON lists these adjustments separately from missing input. The original packets stay in the master.

## Move or back up

Choose **… → Show Recording Folder**. Once recording, checks and exports finish, copy the **whole folder**, including any hidden files. Keep a second copy on another drive.

| In a new recording folder | What to keep |
| --- | --- |
| `Recording.tapeshelf` | Chapters, recording notes, saved moments, edits, MP4 export link and the last exported chapter list |
| `Capture/` | Numbered original parts, packet indexes, `Capture.json` and the signal log |
| `Exports/` | Default location for MP4s, their timing summaries and stills from the recording |
| `Recording.mkv` | The full recording with chapters, once exported |

Double-click the project in Finder. Tape Shelf checks the recording and opens **Chapters** or resumes your previous review of that project. A new recording gets one Archive entry. If you moved the folder and the original drive is available, Archive can reconnect it. If both folders exist or the old drive is offline, **Copy** appears beside the title. Edits go to the opened copy. Use **… → Locate Recording…** to switch Archive to that folder.

If the media is missing, you can still read the project’s notes and chapters. Choose **Locate Recording…** and select the complete recording folder. Tape Shelf checks that the original files match before changing the link.

Back up the index too. Choose **Add → Show Shelf Index** to find `Shelf.json` in `~/Library/Application Support/local.vhscapture.signalmonitor/`. It holds labels, grouping, locations and edits for older recordings. Older folders still work in place.

- By default it checks directly inside **Movies** for app folders beginning with `VHS `. **Add → Add Location…** remembers a local parent folder. **Add Recording…** selects one recording folder. Older folders have `Capture.json` at the top level. **Locations…** lets you stop scanning a parent without deleting files. A standalone MP4 has no native recording manifest.
- If the drive is disconnected, reconnect it and use **Add → Refresh**. When files have moved, choose **… → Locate Recording…** and select the new recording folder. The app checks recording identity and the previously checked masters and indexes before switching. Keep the old copy until the checks pass.
- For an interrupted capture, choose **Open in Viewfinder** and use [Recover…](RECORDING.md#if-something-goes-wrong) when offered. Recovery makes a new copy. Keep the original.
- If the shelf index is unreadable, **Restore Index…** is offered only when a valid previous revision exists. The app saves the damaged index separately. Recording folders can rebuild the initial labels and recording list. Restore your backed-up index for labels, grouping and edits to older captures.
