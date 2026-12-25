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

See the size beside each tape in **Shelf**, **Sleeves** or **Catalog**. If you have captured the same tape several times, the total includes all its clips. Open a tape and select a clip to see its size, the average per minute when duration is known, and any linked viewing copy separately.

- **—** means the size is unavailable. **≥** marks a partial total, for example when one clip is on a disconnected drive. Reconnect it and use **Refresh**.
- Totals count the logical lengths of known recording files, including indexes, logs and retained work files. Hard links within a tape count once. Unrelated files and separate MP4 exports are excluded. Cloned files and filesystem overhead can change how much space the volume actually uses.
- For a new recording, use [Plan storage](RECORDING.md#plan-storage-before-a-transfer) in the viewfinder. An earlier tape's compression rate may be very different.

## Watch and check

Select a tape and choose a clip. Play uses a full MP4 viewing copy that belongs to this recording. If needed, choose **… → Make Full Viewing Copy…** and **Export MP4**. Allow time for the master checks and encoding. Select **White input · mono** for the Panasonic or Canon. Live listening pauses while the movie plays and returns on Pause. The tape deck continues to operate independently.

| Key | While reviewing a clip |
|---|---|
| Space | Play or pause |
| K | Pause |
| J and L | Back or forward five seconds |
| ⌥← and ⌥→ | Step 40 ms, one original PAL frame interval |
| ⇧⌘M | Name a moment at this position |
| ⇧⌘S | Save the current picture as a PNG |
| I and O | Set in and out points for a shorter copy |
| ⌥⌘1, ⌥⌘2, ⌥⌘3 | Switch between Tape, Smart Trim and Chapters |
| ⌥⌘← and ⌥⌘→ | Previous or next note, section or chapter in the active tool |
| Z | Switch between the full recording and a closer view of the timeline |
| ⌘Z | Undo a trim or chapter change in the current clip |
| Tab and Shift-Tab | Save a chapter name and move to the next or previous title |
| ⌘E | Review MP4 export settings |
| ⌘H | Hide Tape Shelf |

**Tape** groups notes by time. Use **Previous** and **Next** at the bottom of the inspector to visit moments, signal checks, joins and audio peaks. These controls stay in place as the list scrolls. A mint outline marks the selected row. Two notes at the same time remain separate stops.

The time under the picture is the playhead position in the original recording. Use **−5 s** and **+5 s** to move by time. Select a star, warning or audio peak to jump there. A stale preview or a gap can make a mark uncertain. A full-scale audio sample is a reason to listen at that point.

**[Smart Trim and Chapters](SMART-TRIM.md)** let you look for gaps, compare both sides of a cut and place chapter names at the start of new scenes. Suggested cuts stay in the movie until you select them. You can inspect the resulting duration, cuts and chapter times before exporting. New recordings keep those decisions in the project. Use **Tape → Recording notes** to add details that should travel with that recording. The tape label and its notes belong to your shelf.

If you see **Saved · check input**, the master files passed verification but a picture or its timing needs review. **Check near** shows the first affected time, prioritizing an incomplete picture. With a full viewing copy, select that time to cue up to two seconds earlier, then press Space.

**Show Log** in the clip menu or **Report → Show Log** reveals `CaptureLog.jsonl` for captures made in 0.7 and later. The [signal log guide](CAPTURE-LOG.md) covers timestamps, settings, per-second audio and image measurements, warning ranges and exact frame references. **Report → Log Guide** reveals a copy and a local reader inside the app. A recovered folder retains the original recording’s log identity. Keep both folders.

**Verified** covers the files that were checked. It says nothing about whether the original recording looks good, whether the lens was showing instead of playback, or how much tape is left. For another integrity pass use **… → Check Files**.

## Save a picture

In the viewfinder, click the **camera** (⇧⌘S) during preview or recording. You get the frame on the Mac at that moment. Saving the PNG does not pause the tape or the recording. The master has both interlaced fields. The still combines them in static areas and uses one field around motion. The picture is 768 × 576 for 4∶3 or 1024 × 576 for 16∶9.

In Archive, open a full viewing copy. Pause or seek to a moment if you like, then click the **camera** next to the player. The app uses that movie's frame and suggests a name with the tape label and time. Any text already in the video, including the Panasonic counter, stays in the picture. The Mac controls are excluded.

The first save shows a preview. Select **Save more stills here without asking until I quit** if you want to collect several. Control-click the camera for **Save Still As…** or **Ask Where to Save Each Time**. Automatic saves add a number if the filename is already taken.

## Watch on an AirPlay TV

For a saved film, open its full viewing copy in Archive. Click AirPlay beside the speaker and choose one TV for video. If the film is paused, the TV shows the Tape Shelf logo and **Press Play in Tape Shelf**. Click **Play on TV** or press **Space** on the Mac. The film starts at the playhead.

If the film is already playing or you press Play while AirPlay connects, playback continues on the TV. Pausing later holds the current frame. To switch back, choose your Mac in the AirPlay menu.

For the live Panasonic picture, use these steps.

1. Connect the Mac and TV to the same trusted home network. Choose **AirPlay** in the Mac viewfinder. Leave **White input · mono** selected for this camera. Select **Both inputs · stereo** only for a stereo source. Set **Sound on TV** as you like.
2. Select **Prepare AirPlay**. This starts a temporary, unencrypted stream on the selected private network. macOS may request Local Network access. The stream can include the camera's live lens and microphone when the tape stops.
3. When **Choose an AirPlay TV** appears, use the button to its left. Without a selection the stream closes after 90 seconds. The Mac distinguishes connecting, playing, buffering and paused playback from the player’s status. Audio and video travel together with synchronized timestamps. The TV can be several seconds behind. Use the Mac to time marks and stills.
4. Choose **AirPlay → Stop AirPlay** before switching back to the camera lens. Closing the popover leaves an active stream running. The app pauses local listening when external playback begins, then restores it on disconnect. The master keeps both audio channels throughout.

**If the TV sounds out of sync**, open AirPlay during live playback. Watch an identifiable action with a sound, such as a door closing. Choose **Earlier** if the sound comes late or **Later** if it comes first. Each step moves TV sound by 20 ms, up to 300 ms each way. Wait for the change to reach the TV. **Reset** returns to the original timing. These adjustments apply only to the current stream.

**Compare on Mac for 10 s** lets you hear the white input locally while the TV continues. Expect the TV to be behind the live camera. The delay estimate measures the stream up to the player when it reports a time. The physical screen and speakers can add more delay. Adjusting the timing leaves pitch unchanged.

The live stream uses a short memory buffer and a new private link each time. It needs IPv4 on the same local subnet. A guest network that isolates clients can prevent playback.

## Export a movie

For a single lossless file, choose **Chapters → Export MKV**. The count includes any opening chapter. The red bar on the illustrated TV follows checks and thumbnail creation, gold follows the tracks being copied and green follows verification and saving. Each percentage describes the current step. The bars hold still when there’s no new progress. See [chapters and thumbnails](SMART-TRIM.md#export-the-full-recording-as-mkv).

For an MP4 you can play in Archive or edit in another app, follow these steps.

1. For a favourite scene, choose **Highlight…** beside a star. Adjust its boundaries. For a longer excerpt use **Set In**, **Set Out** or **Edit…**. Under **Edit…** you can **Reset Range** and **Save Range** at any time. Edits leave all source media intact.
2. Use **Export…** for the clip you’re reviewing. For an independent excerpt, use **… → Export a Range…**. To keep every original scene for review, choose **… → Make Full Viewing Copy…**. For multiple recordings of the same tape, tick the clips, choose **Export Selected…** and use the arrows to set the order. Choose whether to use the saved ranges. The movie joins them directly. The elapsed time between separate recordings is unknown.
3. Start with **4∶3**, **Top field first**, **White input · mono** and **Keep elapsed time** for the tested Panasonic setup. Use **16∶9** only for an anamorphic wide recording. Compare the other field order on a short moving scene if motion judders. These choices affect the viewing copy.
4. **Keep elapsed time** uses black or silence only on the missing track. **Cut missing sections** removes both tracks in each affected 40 ms interval, so valid sound or picture may be lost. Actual blue video or snow received from the player can remain in either version.
5. Choose a destination and **Export MP4**. **Show in Finder** reveals the result. The app builds from the checked masters and saves a timing summary next to the movie. Keep the matching JSON if you want to review the full copy inside the app. A trimmed or joined file is for separate viewing. Cancellation leaves previous copies and masters intact.

The reels and coloured bars follow the work in three stages. **Making MP4** counts source time, **Checking playback** measures decoded movie time and **Verifying originals** counts the original file groups and the finished movie. Each stage has its own percentage. With Reduce Motion on, progress stays visible without the moving hubs.

**Editing in Concat** is optional. When macOS can find Concat, use **Open Concat** after export. Drag the verified MP4 into the editor and keep the file in place. The [handoff notes](SMART-TRIM.md#edit-in-concat) explain what stays with Tape Shelf.

The viewing copy uses a regular frame rate. When the source clocks differ slightly, the copy can briefly repeat a picture or put two pictures in the same time slot and keep the later one. The JSON lists these adjustments separately from missing input. The original packets stay in the master.

## Move or back up

Choose **… → Show Recording Folder**. Once recording, checks and exports finish, copy the **whole folder**, including any hidden files. Keep a second copy on another drive.

| In a new recording folder | What to keep |
| --- | --- |
| `Recording.tapeshelf` | Chapters, recording notes, saved moments, edits, viewing copy link and the last exported chapter list |
| `Capture/` | Numbered original parts, packet indexes, `Capture.json` and the signal log |
| `Exports/` | Default location for MP4s, their timing summaries and stills from the viewing copy |
| `Recording.mkv` | The full recording with chapters, once exported |

Double-click the project in Finder. Tape Shelf checks the recording and opens **Chapters**. A new recording gets one Archive entry. If you moved the folder and the original drive is available, Archive can reconnect it. If both folders exist or the old drive is offline, **Copy** appears beside the title. Edits go to the opened copy. Use **… → Locate Recording…** to switch Archive to that folder.

If the media is missing, you can still read the project’s notes and chapters. Choose **Locate Recording…** and select the complete recording folder. Tape Shelf checks that the original files match before changing the link.

Back up the index too. Choose **Add → Show Shelf Index** to find `Shelf.json` in `~/Library/Application Support/local.vhscapture.signalmonitor/`. It holds labels, grouping, locations and edits for older recordings. Older folders still work in place.

- By default it checks directly inside **Movies** for app folders beginning with `VHS `. **Add → Add Location…** remembers a local parent folder. **Add Recording…** selects one recording folder. Older folders have `Capture.json` at the top level. **Locations…** lets you stop scanning a parent without deleting files. A standalone MP4 has no native recording manifest.
- If the drive is disconnected, reconnect it and use **Add → Refresh**. When files have moved, choose **… → Locate Recording…** and select the new recording folder. The app checks recording identity and the previously checked masters and indexes before switching. Keep the old copy until the checks pass.
- For an interrupted capture, choose **Open in Viewfinder** and use [Recover…](RECORDING.md#if-something-goes-wrong) when offered. Recovery makes a new copy. Keep the original.
- If the shelf index is unreadable, **Restore Index…** is offered only when a valid previous revision exists. The app saves the damaged index separately. Recording folders can rebuild the initial labels and recording list. Restore your backed-up index for labels, grouping and edits to older captures.
