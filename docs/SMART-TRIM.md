# Smart Trim and Chapters

Press **⌘2**, open a tape and select a recording. The timeline shows the recording’s own clock. Choose **Add Chapter** to name a scene or **Chapters** (⌥⌘3) to browse scenes. For PAL recordings, use **Split** and **Trim** above the timeline or open **Smart Trim** (⌥⌘2) for suggestions. These edits are reversible until you [permanently delete excluded footage](#free-up-space-without-exporting).

[Read the timeline](#read-the-recording) · [Find chapters](#find-chapters) · [Review a cut](#review-a-cut) · [Choose an export](ARCHIVE.md#export-a-movie)

## Decide when to stop

During capture, leave **Alert only** selected for an unfamiliar tape. More scenes can follow a long blue or dark screen. [End watch](RECORDING.md#blank-sections-and-logs) controls when the Mac stops recording. It leaves the player, chapter markers and Smart Trim decisions alone.

## Read the recording

| Track | What to look for |
|---|---|
| Picture | The strip shows samples. Pause or scrub to see the picture at the white playhead and its exact time. A sample can miss a brief flash or show blue while the player shows the scene just before it. |
| Motion | Relative change between pictures. Low activity can be a still shot, a stationary camera or a held frame. |
| Audio | Measured input level. Speech, music or room sound may matter even when the picture is dark. |
| Marked spans | Gold marks a section to inspect. Grey stripes indicate an interval without reliable evidence. Diagonal cut marks show what Edited playback and the edited MP4 skip. |
| Sections | Click a section to select it without moving the playhead. For narrow sections, use the Sections menu or press the arrow keys while the row has focus. |

Click or drag on the time ruler, white handle or pictures to seek. Scroll vertically or pinch to zoom around the pointer, down to a one-second view. Scroll sideways or use the overview to pan without moving the playhead. **Z** toggles the closer view. **Fit** shows the entire tape. **⌥⌘←** and **⌥⌘→** visit the previous and next item in the selected tool. Use **←** and **→** to step one frame. The back and forward five-second buttons move the playhead independently of the selected item.

Stars mark moments. Hover over a flag or use the keyboard to focus it. You can read its time and action without moving the playhead. Click a solid flag or press **Return** to jump to that chapter. If a flag shows a number, choose a start from its menu. Press **Space** to play from the selected chapter. A hollow flag opens a possible start for review. Choose **Sampled pictures** for the timeline key.

## Cut by hand

1. Drag the playhead to the first unwanted frame. Choose **Split** (⌘B).
2. Move to the first frame you want to keep after the unwanted scene and split again.
3. Select the middle section under the pictures. Choose **Exclude**. To undo the cut later, select the striped section and choose **Restore**.
4. Choose **Edited** and press **Space**. Picture and sound skip the excluded sections. Switch to **Original** to see everything again. Return to Original before using AirPlay.

Splitting alone keeps every frame. Select a kept section and use **Trim → Join with Previous Section** or **Join with Next Section** to remove a split. For the beginning or end, drag a mint handle on the Sections row. Press **Esc** during the drag to cancel. **Trim Start to Here** (Q) and **Trim End to Here** (W) both keep the frame under the playhead.

**Undo** (⌘Z) and **Redo** (⇧⌘Z) work across review tools. One handle drag counts as one change. The project saves decisions as you go. You can reopen it and watch the edits without making a movie.

For numbered recordings, use Tape Shelf 1.2 or later on both Macs. A [consolidated recording](#keep-one-editable-mkv) needs 1.4 or later on both. An older version can drop the split points when it saves the project.

## Review a cut

1. In **Smart Trim**, choose a section. Read why it was marked. **Original** plays near its start. **Preview Join** plays the short stretch before and after the proposed cut and returns to your position.
2. Choose **Keep** to protect that suggestion, or **Exclude** to skip it in Edited playback and the edited MP4. Choose **Restore** to bring it back. The sliders button adjusts the boundaries by one frame or one second. **New Cut…** starts at the playhead. **Apply Cut** saves your boundaries.
3. **Select Likely Blanks** selects only the strongest remaining candidates. It leaves about a second of material at each inside edge. Review the shaded areas before exporting. Use **Undo** (⌘Z) for recent changes in this clip.
4. Choose **Export… → Edited MP4** (⌘E) to review the movie duration, removed ranges, chapter times, picture and sound before starting the export.

The project saves your decisions separately from the measurements. A valid, finished [signal log](CAPTURE-LOG.md) supplies the evidence. A missing or inconsistent log leaves manual trimming available. Long idle, dark, quiet camera and quiet still sections become visible for inspection after 8, 12, 20 and 30 seconds respectively. Batch selection requires at least 15 seconds of steady idle video with consistent low sound and evidence of recorded activity nearby. A marked moment or saved chapter within two seconds protects the section. The exception is an untouched automatic start at the return to recorded footage. A possible chapter never makes a section eligible for trimming. A cut cannot remove an existing moment or saved chapter.

### Check a black ending

On a noisy tape the picture can look black while the signal graph shows movement. **Dark and quiet** points to at least a minute of very dark, moving picture with low sound and no tape flag. A faulty reading or louder passage breaks the interval. Check what happens on both sides and look for a later return to picture. **Select Likely Blanks** always leaves these intervals alone. After a trim, Smart Trim checks the remaining dark stretches. Only stretches lasting at least a minute stay on this list.

For a long ending, find the last frame you want to keep. Leave a little room after the last sound and choose **Trim → Trim End to Here**. Watch the ending in **Edited**. This changes playback only. Keep the numbered parts and their indexes together, even if a part looks blank.

## Free up space without exporting

1. Open the original clip in **Archive**. Use **Q** to exclude everything before the current frame or **W** to exclude everything after it. For a scene in the middle, [split twice and exclude the section](#cut-by-hand). Repeat for other scenes.
2. Watch **Edited** and check the joins. Look at **all the coral stripes**. Select any section you want back and choose **Restore**. The playhead, the current selection, suggested cuts and excerpt In and Out points do not choose what gets deleted.
3. Check **Delete Excluded Parts…** above the timeline. The estimate updates when you exclude or restore a section. Click the button to review the recording and the length you’ll keep. Expand the details for exact times and temporary space. Adjacent exclusions at the end appear together as one ending. **Cancel** or **Esc** returns to the editor.
4. [Back up the whole folder](ARCHIVE.md#move-or-back-up) before confirming permanent deletion. Keep the drive connected. You can cancel until Tape Shelf starts updating Archive. After that, **Undo** and **Restore** cannot recover the deleted footage.

The same clip reopens with a shorter clock. A cut from 0:22 to 0:41 makes the old 0:41 frame appear at 0:22. A chapter at 1:04 moves to 0:45. Saved chapters and bookmarks inside an exclusion block the cut. Adjust the boundary or move the marker first. Earlier movies and other clips stay as they were. A future **Full MKV** contains only the footage left in this recording.

Use a finished, verified PAL project on a local drive. Temporary space depends on the drive format.

- **APFS** can share storage for intact numbered parts. Tape Shelf writes new media at the cuts.
- **exFAT** needs Tape Shelf 1.5 or later. Allow space on the same drive for a copy of the footage you keep, plus room to process the cuts. Tape Shelf checks the shorter recording again before releasing the old files. Even a small cut can take several minutes.

Trimming a [consolidated MKV](#keep-one-editable-mkv) needs temporary space for the retained footage on either drive. The shorter recording uses numbered files again. Consolidation still requires APFS. A cut across a signal gap may need a nearby frame. The size change measures recording files. Backups, disk snapshots and shared files can reduce the space the drive frees.

If work is interrupted, reconnect the same drive to the same Mac and choose **Add → Refresh** in Archive. Keep the project and its hidden temporary files together. The recording can briefly appear missing during a folder change. Let Tape Shelf check which version to keep before moving any files.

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
- **Add or move a start.** Drag the playhead to a scene and choose **Add Chapter**, then type a name. Choosing an existing start focuses its title. The sliders on a card offer **Move to Playhead** and **Adjust Time…** for frame steps.
- **Remove a start.** Click the bin. To clear automatic starts, open the count above the cards and choose **Remove 2 detected chapters** if there are two. Chapters you added, renamed or moved stay put.
- **Undo or restore.** **⌘Z** undoes typing while editing a title and one chapter edit at a time afterward. **Scan Again** respects removals. **Restore** or **Restore Removed Suggestions** brings back suggestions outside your cuts without another scan.

## Keep one editable MKV

Choose this when you want one playable movie and still want to edit the recording in Tape Shelf. The movie keeps every frame and sound sample, including footage marked **Excluded**. Consolidation saves the space a separate export would take. It doesn’t compress the recording further or remove scenes.

1. Back up the [whole recording folder](ARCHIVE.md#move-or-back-up). Open the finished original in **Archive** on a local APFS drive. Let any scans or previews finish.
2. Choose **… → Consolidate Recording…**. You can also find it under **Export… → Full MKV**. Check the duration, chapter count, location and temporary space. Normally you need room for another full movie while Tape Shelf verifies it.
3. If you already exported `Recording.mkv` beside this project with the same chapters, **Move MKV & Consolidate** can reuse that file. Tape Shelf checks the entire movie before moving it into `Capture/`. To keep your export separate, move it elsewhere first. A different or outdated export must also be moved aside.
4. Confirm and keep the drive connected. You can cancel until Tape Shelf starts updating the folder. Tape Shelf verifies the picture, sound, timing and every original part before removing the numbered movies. If interrupted, leave the files in place, reconnect the drive and choose **Add → Refresh**.

**Show Recording MKV** reveals `Capture/Recording.mkv`. Play that file in a compatible player. To edit, open `Recording.tapeshelf` in Tape Shelf 1.4 or later. Keep the whole folder together, including the small indexes in `Capture/`. Older versions can’t open a consolidated recording.

Chapters, cuts and notes still save in the project. Choose **Update MKV Chapters…** to put changed chapter names, times and pictures in the MKV for other players. The update verifies a replacement movie and needs temporary space again. Exclusions stay reversible. Choose **Edited MP4** for a copy with your cuts applied.

## Export the full recording as MKV

The export goes beside the project. If you recorded on exFAT, follow the [instructions for exporting from an external drive](ARCHIVE.md#export-a-movie) first.

Choose **Export… → Full MKV** and review the extra space required before choosing **Export MKV** or **Export Copy**. The count matches the cards, including Chapter 1. An empty list produces a movie without chapters. The MKV keeps the full interlaced picture and original sound. Smart Trim cuts, a saved range and MP4 settings have no effect on it.

Keep the drive connected and allow space for another copy of the recording. Tape Shelf checks the parts, copies the tracks and verifies the result. A marker in a gap with no picture or sound needs to move. If a part has incompatible tracks, check the named part in the original folder. Your source files stay intact.

Choose **Show in Finder** when the checks finish. You’ll find `Recording.mkv` beside the project. Changing a title or a start time updates the status to **Chapters changed since export**. Editing recording notes leaves it current. To update the movie, export again and choose **Replace**. Tape Shelf checks the new movie before replacing the old one.

Compatible players can navigate the [Matroska chapters](https://www.rfc-editor.org/rfc/rfc9559.html#section-20). When a chapter has an intact frame, Tape Shelf embeds a 160 × 120 PNG as a [file attachment](https://www.rfc-editor.org/rfc/rfc9559.html#section-21). A custom `THUMBNAIL` tag on the chapter names that file. A player may show only the title. The MKV includes neither recording notes nor private project IDs.

## Check the exported movie

For a smaller movie, choose **Export… → Edited MP4** (⌘E). The edited MP4 removes the chosen time from both picture and sound. It keeps both tracks aligned across input gaps. Chapter times move with the edits. For example, cutting 0:22–0:41 from a 1:32 recording leaves 1:13. A chapter at 1:04 then starts at 0:45. If you cut the beginning, the movie starts at the first frame you kept. Check the chapter times before exporting. The accompanying JSON lists source cuts and mapped chapter positions. Keep it with the MP4.

A separately saved **In** and **Out** range belongs to **Export… → Excerpt MP4**. The edited MP4 uses the full source with only the cuts you selected. Keep a backup of the complete capture folders and the [shelf index](ARCHIVE.md#move-or-back-up).

## Edit in Concat

After a verified export, drag the finished MP4 from the receipt, or choose **Show in Finder**. If [Concat](https://github.com/jub0t/Concat) is installed and registered with macOS, **Open Concat** launches it. Drop the MP4 into the editor and keep the file in place. Tape Shelf leaves the masters, shelf and log alone.

Concat’s [launcher](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat/src/launch.rs#L75-L130) accepts a project directory. Its [media drop handler](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat/src/lib.rs#L340-L365) supports a file handoff, and [the media store](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat-host/src/media.rs#L167-L190) can reference paths. Treat this as a rendered movie. Editable cuts, chapter import and project conversion are outside this handoff.

## How the evidence was chosen

[PyVHS](https://github.com/mddunlap924/PyVHS) illustrates sampling for a known blank screen over time. Tape Shelf measures the Elgato pattern, checks sync and compares both audio channels in Swift. The app has no PyVHS or Python runtime dependency. [FFmpeg’s black-frame](https://ffmpeg.org/ffmpeg-filters.html#blackdetect), [freeze](https://ffmpeg.org/ffmpeg-filters.html#freezedetect) and [silence](https://ffmpeg.org/ffmpeg-filters.html#silencedetect) detectors and [Auto-Editor](https://auto-editor.com/ref/edit) illustrate why those observations are useful separately. No one observation proves that a section is disposable.

[PySceneDetect](https://www.scenedetect.com/docs/latest/api/detectors.html) compares changes against surrounding motion. [TransNet V2](https://github.com/soCzech/TransNetV2) locates shot boundaries and [SceneSeg](https://github.com/AnyiRao/SceneSeg) explores grouping shots into scenes. Tape Shelf compares picture detail and colour on your Mac. A full scan also uses Apple’s Vision framework to compare the surroundings and subject matter across several shots. The recording stays on your Mac. Native digital DV can carry [additional timecode evidence](https://mipops.github.io/dvrescue/sections/packaging.html). This app receives analog PAL from the Elgato, even if a DV camcorder supplies that analog output.
