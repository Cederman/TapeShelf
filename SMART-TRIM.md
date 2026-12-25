# Smart Trim and Chapters

Press **⌘2**, open a tape and select a recording. The timeline always uses the original recording’s clock. Choose **Smart Trim** (⌥⌘2) to review sections you might leave out, or **Chapters** (⌥⌘3) to make scenes easy to find. Both tools leave the original files intact.

## Decide when to stop

During a transfer, open **End watch** in the [viewfinder](RECORDING.md#blank-sections-and-logs). Leave **Alert only** selected when the cassette is unfamiliar. A player can output a steady blue picture between scenes, at the end of recorded material or when its input is disconnected. A stationary image with quiet audio can still be a meaningful recording.

After evidence of moving video and sound, a steady idle signal with low sound for 45 seconds prompts a check. A long quiet camera view can prompt a check after two minutes. Only the stricter idle pattern qualifies for the optional automatic finish. Choose 2, 5, 10 or 20 minutes. The final 30 seconds give you a chance to **Keep Recording**. The app cannot stop the tape player. A signal gap of any length can be followed by another recording.

## Read the recording

| Track | What to look for |
|---|---|
| Picture | Sampled images in source order. The white playhead marks your current position. Stars are moments. Flags are chapter points. |
| Motion | Relative change between pictures. Low activity can be a still shot, a stationary camera or a held frame. |
| Audio | Measured input level. Speech, music or room sound may matter even when the picture is dark. |
| Marked spans | Gold marks a section to inspect. Grey stripes indicate an interval without reliable evidence. Diagonal cut marks show what the reviewed export will skip. |

Click the timeline to seek. **Z** changes the scale. **⌥⌘←** and **⌥⌘→** visit the previous and next item in the selected tool. Use **⌥←** and **⌥→** for 40 ms steps. The back and forward five-second buttons move the playhead independently of the selected item.

For a recording without a full viewing copy, Tape Shelf can show pictures from either side. Use **… → Make Full Viewing Copy…** to audition video with sound. Short excerpts and previously trimmed movies have their own timelines, so the player uses a full copy for source review.

## Review a cut

1. In **Smart Trim**, choose a section. Read why it was marked. **Original** plays near its start. **Preview Join** plays the short stretch before and after the proposed cut and returns to your position.
2. Choose **Keep** to protect that suggestion, or **Remove** to save a cut for export. The sliders button adjusts the boundaries by one frame or one second. **New Cut…** starts at the playhead. **Apply Cut** saves your boundaries.
3. **Select Likely Blanks** selects only the strongest remaining candidates. It leaves about a second of material at each inside edge. Review the shaded areas before exporting. Use **Undo** (⌘Z) for recent changes in this clip.
4. Check **Export** in the review panel for the remaining movie duration. **Export…** (⌘E) opens a summary of the proposed movie. Check the duration, removed ranges, chapter times, picture and sound before starting the export.

The recording index separates manual decisions from measurements. A valid, finished [signal log](CAPTURE-LOG.md) supplies the evidence. A missing or inconsistent log leaves manual trimming available. Long idle, dark, quiet camera and quiet still sections become visible for inspection after 8, 12, 20 and 30 seconds respectively. Batch selection requires at least 15 seconds of steady idle video with consistent low sound and evidence of recorded activity nearby. A marked moment or saved chapter within two seconds of the section protects it. A cut cannot remove an existing moment or chapter.

## Check an interrupted take

A **Resumed after pause** marker points to the first saved packet after a deliberate pause on the Mac. Play across the join. A player paused on a still frame may leave a **Held picture** section. Scanning can produce **Unstable picture**. These hints are for inspection only. A steady scene can look like a pause and the capture device cannot tell which transport button you pressed.

If footage repeats, mark the repeated section with **New Cut…**. Compare **Original** and **Preview Join** before saving the cut. For a USB dropout or a fast-forward that skipped footage, move the tape back on the player and use **Capture Again…** to make another pass. A cut cannot recover pictures or sound the player skipped. Keep both originals while you compare them.

## Find chapters

**Possible restart** marks a return of moving video with sound after an idle gap of at least 15 seconds. There must be activity on both sides. A scene can change without such a gap. Choose **Find Scenes** to look for those changes locally in the original parts. You can cancel the scan.

A beach followed by a living room is a good candidate. A quick pan, flash or return to the same shot is a poor one. The scan samples roughly one picture per second, compares colour and composition over about ten seconds on each side and groups nearby suggestions. It can miss short scenes, gradual transitions and similar-looking settings. The camera’s original record button events and location are unknown.

Use **Play Transition** with a full copy, then **Accept…**, give the chapter a name and fine-tune its time. **Save Chapter** makes it searchable in Archive. **Dismiss** leaves the movie untouched. **Add at Playhead…** places a chapter anywhere in the retained footage. You can adjust accepted chapter positions and restore dismissed suggestions.

## Check the exported movie

The reviewed movie removes the chosen time from both picture and sound. It keeps both tracks aligned across input gaps. Chapter times move with the edits. For example, cutting 0:22–0:41 from a 1:32 recording leaves 1:13. A chapter at 1:04 then starts at 0:45. When needed, the MP4 starts with an **Opening** chapter. The accompanying JSON lists source cuts and mapped chapter positions. Keep it with the MP4.

A separately saved **In** and **Out** range belongs to **… → Export a Range…**. The reviewed export uses the full source with only the cuts you selected. Keep a backup of the complete capture folders and the [shelf index](ARCHIVE.md#move-or-back-up).

## Edit in Concat

After a verified export, drag the finished MP4 from the receipt, or choose **Show in Finder**. If [Concat](https://github.com/jub0t/Concat) is installed and registered with macOS, **Open Concat** launches it. Drop the MP4 into the editor and keep the file in place. Tape Shelf leaves the masters, shelf and log alone.

Concat’s [launcher](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat/src/launch.rs#L75-L130) accepts a project directory. Its [media drop handler](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat/src/lib.rs#L340-L365) supports a file handoff, and [the media store](https://github.com/jub0t/Concat/blob/v0.2.14/src/crates/concat-host/src/media.rs#L167-L190) can reference paths. Treat this as a rendered movie. Editable cuts, chapter import and project conversion are outside this handoff.

## How the evidence was chosen

[PyVHS](https://github.com/mddunlap924/PyVHS) illustrates sampling for a known blank screen over time. Tape Shelf measures the Elgato pattern, checks sync and compares both audio channels in Swift. The app has no PyVHS or Python runtime dependency. [FFmpeg’s black-frame](https://ffmpeg.org/ffmpeg-filters.html#blackdetect), [freeze](https://ffmpeg.org/ffmpeg-filters.html#freezedetect) and [silence](https://ffmpeg.org/ffmpeg-filters.html#silencedetect) detectors and [Auto-Editor](https://auto-editor.com/ref/edit) illustrate why those observations are useful separately. No one observation proves that a section is disposable.

[PySceneDetect](https://www.scenedetect.com/docs/latest/api/detectors.html) compares changes against surrounding motion. [TransNet V2](https://github.com/soCzech/TransNetV2) locates shot boundaries and [SceneSeg](https://github.com/AnyiRao/SceneSeg) explores grouping shots into scenes. Tape Shelf uses a small local comparison and your judgement. It downloads no models. Native digital DV can carry [additional timecode evidence](https://mipops.github.io/dvrescue/sections/packaging.html). This app receives analog PAL from the Elgato, even if a DV camcorder supplies that analog output.
