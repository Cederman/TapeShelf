# Smart Trim and Chapters

Press **⌘2**, open a tape and select a recording. The timeline always uses the original recording’s clock. Choose **Smart Trim** (⌥⌘2) to review sections you might leave out, or **Chapters** (⌥⌘3) to make scenes easy to find. Both tools leave the original files intact.

## Decide when to stop

During a transfer, open **End watch** in the [viewfinder](RECORDING.md#blank-sections-and-logs). Leave **Alert only** selected when the cassette is unfamiliar. A player can output a steady blue picture between scenes, at the end of recorded material or when its input is disconnected. A stationary image with quiet audio can still be a meaningful recording.

Once Tape Shelf sees moving video with sound, it prompts you to check playback after 45 seconds of idle video and low sound. A quiet camera view can prompt a check after two minutes.

Both automatic timers wait for the adapter’s blue screen after playback. **Finish after … idle** also requires steady low sound. **No video** can stop the recording while sound continues. Your choice leaves Smart Trim’s rules for finding blanks unchanged. Choose 2, 5, 10 or 20 minutes. The final 30 seconds give you a chance to **Keep Recording**. Stop the player separately. More scenes can follow a long gap.

## Read the recording

| Track | What to look for |
|---|---|
| Picture | The strip shows samples. Pause or scrub to see the picture at the white playhead and its exact time. A sample can miss a brief flash or show blue while the player shows the scene just before it. |
| Motion | Relative change between pictures. Low activity can be a still shot, a stationary camera or a held frame. |
| Audio | Measured input level. Speech, music or room sound may matter even when the picture is dark. |
| Marked spans | Gold marks a section to inspect. Grey stripes indicate an interval without reliable evidence. Diagonal cut marks show what the reviewed export will skip. |

Click the timeline to seek. **Z** changes the scale. **⌥⌘←** and **⌥⌘→** visit the previous and next item in the selected tool. Use **←** and **→** to step one frame. The back and forward five-second buttons move the playhead independently of the selected item.

Stars mark moments. Hover over a flag or use the keyboard to focus it. You can read its time and action without moving the playhead. Click a solid flag or press **Return** to jump to that chapter. A hollow flag opens a possible start for review. A number on a group of flags opens a list of the starts. Choose **Sampled pictures** for the timeline key.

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

**Chapter 1** begins with the recording. On a recovered recording it starts at the first available source time. The cover can come from later in the chapter if the tape opens on black or blue. The time on the card tells you where playback starts. If there are no chapters, choose **Start chapters** to name the opening, or leave the list empty.

1. Open **Chapters** (⌥⌘3). To check an older recording or look for missed scenes, choose **Find Scenes** or **Scan Again**. This reads the originals on your Mac and can take a while. Cancelling keeps your saved chapters.
2. Each card shows the time it covers. Choose **At playhead** or **Playing** to find the current chapter. Click a title to rename it. **Tab** saves and moves to the next title. **Shift-Tab** goes back. **Return** saves and takes you to the controls.
3. Use **Preview** to watch up to 2.4 seconds before the chapter start and 2.4 seconds after it. Playback returns to the start shown on the card. For a detected chapter, the information button opens **Why here?** to compare the pictures before and after the change. You can step one frame at a time, compare both ends of a long interruption or **Merge** with the preceding chapter. For a hollow flag, choose **Check start**, then **Add chapter** or **Dismiss**. Possible chapters stay out of the count, search and exports until you add them. All these actions keep the footage. Choose any cuts separately in Smart Trim.
4. Drag the playhead to a scene and choose **Add at Playhead**. To move an existing chapter, open the sliders on its card and choose **Move to Playhead** or **Adjust Time…**. The latter lets you step one frame at a time.
5. Click the bin to remove a false break. **⌘Z** restores it. While typing, **⌘Z** undoes text changes. After you save, it undoes one edit at a time. The detected chapters are your starting point.
6. To clear the automatic chapters, open the count above the cards, for example **2 detected**, and choose **Remove 2 detected chapters**. Chapters you added, renamed or moved stay put. **⌘Z** undoes the removal. **Scan Again** respects removals. Choose **Restore** or **Restore Removed Suggestions** to bring back removed suggestions outside your cuts without another scan.

Archive search includes saved chapter titles. With large text the cards appear in one column. Use the chapter menu to jump to a distant scene. On long lists the menu groups chapters by number.

During capture Tape Shelf samples about once a second and skips work when the recorder is busy. A full scan can find changes the quick pass missed. It looks at the fields around a break, then compares the footage on both sides over seconds and minutes. A beach followed by a living room makes a good chapter. Several camera angles at the same gathering can belong together. A flash of blue can separate events even when the sound continues. Check short scenes, gradual transitions and similar settings yourself. Only you know which moments belong together.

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
