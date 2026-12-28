# Smart Trim and Chapters

Press **⌘2**, open a tape and select a recording. The timeline always uses the original recording’s clock. Choose **Smart Trim** (⌥⌘2) to review sections you might leave out, or **Chapters** (⌥⌘3) to make scenes easy to find. Both tools leave the original files intact.

[Read the timeline](#read-the-recording) · [Find chapters](#find-chapters) · [Review a cut](#review-a-cut) · [Choose an export](ARCHIVE.md#export-a-movie)

## Decide when to stop

During capture, leave **Alert only** selected for an unfamiliar tape. More scenes can follow a long blue screen. [End watch](RECORDING.md#blank-sections-and-logs) controls when the Mac stops recording. It leaves the player, chapter markers and Smart Trim decisions alone.

## Read the recording

| Track | What to look for |
|---|---|
| Picture | The strip shows samples. Pause or scrub to see the picture at the white playhead and its exact time. A sample can miss a brief flash or show blue while the player shows the scene just before it. |
| Motion | Relative change between pictures. Low activity can be a still shot, a stationary camera or a held frame. |
| Audio | Measured input level. Speech, music or room sound may matter even when the picture is dark. |
| Marked spans | Gold marks a section to inspect. Grey stripes indicate an interval without reliable evidence. Diagonal cut marks show what the reviewed export will skip. |

Click the timeline to seek. **Z** changes the scale. **⌥⌘←** and **⌥⌘→** visit the previous and next item in the selected tool. Use **←** and **→** to step one frame. The back and forward five-second buttons move the playhead independently of the selected item.

Stars mark moments. Hover over a flag or use the keyboard to focus it. You can read its time and action without moving the playhead. Click a solid flag or press **Return** to jump to that chapter. If a flag shows a number, choose a start from its menu. Press **Space** to play from the selected chapter. A hollow flag opens a possible start for review. Choose **Sampled pictures** for the timeline key.

## Review a cut

1. In **Smart Trim**, choose a section. Read why it was marked. **Original** plays near its start. **Preview Join** plays the short stretch before and after the proposed cut and returns to your position.
2. Choose **Keep** to protect that suggestion, or **Remove** to save a cut for export. The sliders button adjusts the boundaries by one frame or one second. **New Cut…** starts at the playhead. **Apply Cut** saves your boundaries.
3. **Select Likely Blanks** selects only the strongest remaining candidates. It leaves about a second of material at each inside edge. Review the shaded areas before exporting. Use **Undo** (⌘Z) for recent changes in this clip.
4. Choose **Export MP4…** (⌘E) to review the movie duration, removed ranges, chapter times, picture and sound before starting the export.

The project saves your decisions separately from the measurements. A valid, finished [signal log](CAPTURE-LOG.md) supplies the evidence. A missing or inconsistent log leaves manual trimming available. Long idle, dark, quiet camera and quiet still sections become visible for inspection after 8, 12, 20 and 30 seconds respectively. Batch selection requires at least 15 seconds of steady idle video with consistent low sound and evidence of recorded activity nearby. A marked moment or saved chapter within two seconds protects the section. The exception is an untouched automatic start at the return to recorded footage. A possible chapter never makes a section eligible for trimming. A cut cannot remove an existing moment or saved chapter.

## Check an interrupted take

A **Resumed after pause** marker points to the first saved packet after a deliberate pause on the Mac. Play across the join. A player paused on a still frame may leave a **Held picture** section. Scanning can produce **Unstable picture**. These hints are for inspection only. A steady scene can look like a pause and the capture device cannot tell which transport button you pressed.

If footage repeats, mark the repeated section with **New Cut…**. Compare **Original** and **Preview Join** before saving the cut. For a USB dropout or a fast-forward that skipped footage, move the tape back on the player and use **Capture Again…** to make another pass. A cut cannot recover pictures or sound the player skipped. Keep both originals while you compare them.

## Find chapters

Open **Chapters** (⌥⌘3) to review the starts Tape Shelf found while recording. The scan follows behind the live picture. It checks each verified part on your Mac, compares the scenes on both sides of a break and looks for the first complete frame of the new scene.

If the recording finished with **Partial scene scan**, or you want to check the whole tape again, choose **Find Scenes** or **Scan Again**. You can play chapters and preview transitions during the scan. Cancelling keeps your saved chapters.

**Chapter 1** starts at the beginning of the recording, or at the first available source time after recovery. If the tape opens on black or blue, the cover can show a later picture. If the list is empty, choose **Start chapters** to name the opening.

### Check a transition

**Preview transition** plays up to 2.4 seconds on either side of the chapter start, then returns to the time on the card. **Preview opening** plays the first few seconds of Chapter 1.

Choose **Play chapter** on the cover to watch from the start and keep playing into the next chapter. On smaller cards, click the play icon. You can also click a solid flag and press **Space**.

| What you see | What to do |
| --- | --- |
| A blue flash, then a different event | Sound can continue across the change. Open **Why here?** with the card’s info button. For a long gap, choose **Compare both ends**. To adjust the start, step to the first complete picture of the new event and choose **Move to Playhead**. |
| The same activity resumes after a dropout or a change of angle | Choose **Merge** to join a detected chapter to the preceding one. |
| A hollow flag | Choose **Check start**, then **Add chapter** or **Dismiss**. The suggestion stays out of the count, search and exports until you add it. |

Chapter flags never select cuts. A dropout can mark a new scene even when you keep every frame. [Review cuts separately in Smart Trim](#review-a-cut).

### Edit the list

- **Find or name a chapter.** Choose **At playhead** or **Playing** to reveal the current card. The chapter menu groups long lists by number. With large text, cards appear in one column. Click a title to rename it. **Tab** saves and advances, **Shift-Tab** goes back and **Return** takes you to the controls. Archive searches saved titles.
- **Add or move a start.** Drag the playhead to a scene and choose **Add at Playhead**. The sliders on a card offer **Move to Playhead** and **Adjust Time…** for frame steps.
- **Remove a start.** Click the bin. To clear automatic starts, open the count above the cards and choose **Remove 2 detected chapters** if there are two. Chapters you added, renamed or moved stay put.
- **Undo or restore.** **⌘Z** undoes typing while editing a title and one chapter edit at a time afterward. **Scan Again** respects removals. **Restore** or **Restore Removed Suggestions** brings back suggestions outside your cuts without another scan.

## Export the full recording as MKV

Choose **Export MKV** at the bottom of Chapters. The count matches the cards, including Chapter 1. An empty list produces a movie without chapters. The MKV keeps the full interlaced picture and original sound. Smart Trim cuts, a saved range and MP4 settings have no effect on it.

Keep the drive connected and allow space for another copy of the recording. Tape Shelf checks the parts, copies the tracks and verifies the result. A marker in a gap with no picture or sound needs to move. If a part has incompatible tracks, check the named part in the original folder. Your source files stay intact.

Choose **Show in Finder** when the checks finish. You’ll find `Recording.mkv` beside the project. Changing a title or a start time updates the status to **Chapters changed since export**. Editing recording notes leaves it current. To update the movie, export again and choose **Replace**. Tape Shelf checks the new movie before replacing the old one.

Compatible players can navigate the [Matroska chapters](https://www.rfc-editor.org/rfc/rfc9559.html#section-20). When a chapter has an intact frame, Tape Shelf embeds a 160 × 120 PNG as a [file attachment](https://www.rfc-editor.org/rfc/rfc9559.html#section-21). A custom `THUMBNAIL` tag on the chapter names that file. A player may show only the title. The MKV includes neither recording notes nor private project IDs.

## Check the exported movie

For a smaller movie, choose **Export MP4…** (⌘E) in Chapters. The reviewed MP4 removes the chosen time from both picture and sound. It keeps both tracks aligned across input gaps. Chapter times move with the edits. For example, cutting 0:22–0:41 from a 1:32 recording leaves 1:13. A chapter at 1:04 then starts at 0:45. If you cut the beginning, the movie starts at the first frame you kept. Check the chapter times before exporting. The accompanying JSON lists source cuts and mapped chapter positions. Keep it with the MP4.

A separately saved **In** and **Out** range belongs to **… → Export a Range…**. The reviewed export uses the full source with only the cuts you selected. Keep a backup of the complete capture folders and the [shelf index](ARCHIVE.md#move-or-back-up).

## Edit in Concat

After a verified export, drag the finished MP4 from the receipt, or choose **Show in Finder**. If [Concat](https://github.com/jub0t/Concat) is installed and registered with macOS, **Open Concat** launches it. Drop the MP4 into the editor and keep the file in place. Tape Shelf leaves the masters, shelf and log alone.

Concat’s [launcher](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat/src/launch.rs#L75-L130) accepts a project directory. Its [media drop handler](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat/src/lib.rs#L340-L365) supports a file handoff, and [the media store](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat-host/src/media.rs#L167-L190) can reference paths. Treat this as a rendered movie. Editable cuts, chapter import and project conversion are outside this handoff.

## How the evidence was chosen

[PyVHS](https://github.com/mddunlap924/PyVHS) illustrates sampling for a known blank screen over time. Tape Shelf measures the Elgato pattern, checks sync and compares both audio channels in Swift. The app has no PyVHS or Python runtime dependency. [FFmpeg’s black-frame](https://ffmpeg.org/ffmpeg-filters.html#blackdetect), [freeze](https://ffmpeg.org/ffmpeg-filters.html#freezedetect) and [silence](https://ffmpeg.org/ffmpeg-filters.html#silencedetect) detectors and [Auto-Editor](https://auto-editor.com/ref/edit) illustrate why those observations are useful separately. No one observation proves that a section is disposable.

[PySceneDetect](https://www.scenedetect.com/docs/latest/api/detectors.html) compares changes against surrounding motion. [TransNet V2](https://github.com/soCzech/TransNetV2) locates shot boundaries and [SceneSeg](https://github.com/AnyiRao/SceneSeg) explores grouping shots into scenes. Tape Shelf compares picture detail and colour on your Mac. A full scan also uses Apple’s Vision framework to compare the surroundings and subject matter across several shots. The recording stays on your Mac. Native digital DV can carry [additional timecode evidence](https://mipops.github.io/dvrescue/sections/packaging.html). This app receives analog PAL from the Elgato, even if a DV camcorder supplies that analog output.
