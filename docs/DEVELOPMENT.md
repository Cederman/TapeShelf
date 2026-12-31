# Engineering guide

Run commands from the repository root. Start with [the build instructions](../CONTRIBUTING.md#build-on-a-mac) and [test matrix](../CONTRIBUTING.md#choose-a-check-that-can-fail). The [Makefile](../Makefile) builds each Swift executable directly with `swiftc`. Plain `make` builds the command-line monitor. Run `make test` for the first checks or `make preview` to compile the app executable without opening the USB device.

## Where to start

| Symptom | Start here | Check the result |
| --- | --- | --- |
| The adapter appears but there’s no picture | [USB arrival](../Library/CaptureDeviceArrival.swift), [driver and callbacks](../Diagnostics/Monitor.swift), [signal state](../Library/ViewfinderSignal.swift) | [Hardware](HARDWARE.md) and [playback](PLAYBACK.md) |
| A macOS source is missing or delivers a different format | [Discovery and sessions](../Diagnostics/AVFoundationCapture.swift), [input state](../Diagnostics/CameraPreview.swift), [sample probe](../Diagnostics/CameraSamples.swift) | [Preview build](#try-a-macos-video-input) |
| The meters move but the Mac is silent | [Screen](../Diagnostics/Preview.swift), [monitor output](../Diagnostics/LiveAudio.swift), [connection tests](../Tests/ConnectionTests.swift) | [Interface Lab](#rehearse-in-interface-lab) |
| A tab lags or a shortcut fires twice | [Page hosts](../Library/Studio.swift), [focus and menus](../Library/ReadingStyle.swift), [interaction tests](../Tests/InteractionTests.swift) | `make test-interface test-responsiveness` |
| A control or announcement is hard to follow | [Accessibility](../Library/Accessibility.swift), [motion](../Library/Motion.swift), [record button](../Library/RecordKey.swift) | [UI comparisons](../CONTRIBUTING.md#show-the-same-scene-twice) |
| The illustrated TV shows the wrong state | [Setup](../Library/WaitingScene.swift), [export](../Library/ArchiveExport.swift), [bar](../Library/ExportStatus.swift), [reels](../Library/ExportReels.swift), [glass](../Library/TubeGlass.swift), [power](../Library/TubePower.swift), [sound](../Library/TubeSound.swift) | `make test-interface test-motion` |
| A recording pauses, drops frames or runs low on disk | [Intake](../Recorder/Writer.swift), [clock](../Recorder/Packets.swift), [space](../Recorder/Storage.swift), [recovery](../Recorder/Recovery.swift) | [Recording](RECORDING.md) and [log format](CAPTURE-LOG.md) |
| Plan predicts an unexpected file size | [Archive measurements](../Recorder/RecordingFootprint.swift), [estimate and budget](../Recorder/Storage.swift), [storage panel](../Library/RecordingSpace.swift) | [Plan storage](RECORDING.md#plan-storage-before-a-transfer) and `make test-recorder test-interface` |
| A label, note or removed tape is missing | [Title and notes](../Library/TapeLabelEditor.swift), [removal and restore](../Library/ArchiveRemoval.swift), [catalog](../Recorder/FamilyCatalog.swift), [refresh](../Recorder/CatalogStore.swift) | `make test-recorder test-editor test-interface` and the [playable lab](#playable-archive) |
| A blank warning or cut looks wrong | [Detector](../Diagnostics/Signal.swift), [end watch](../Recorder/EndWatch.swift), [activity](../Recorder/TapeActivity.swift), [edit decisions](../Recorder/TapeEdits.swift) | [Smart Trim and chapters](SMART-TRIM.md) |
| A chapter starts late or a scene change is missing | [Frame analysis](../Recorder/ChapterScan.swift), [scene comparison](../Recorder/TapeScenes.swift), [full scan](../Recorder/TapeScanner.swift) | [Chapter detection and review](#chapter-detection-and-review) and `make test-recorder test-review-export` |
| A click, drag, scroll or split misses | [Pointer](../Library/TimelineInput.swift), [ruler](../Library/ActivityTrack.swift), [section handles](../Library/SectionStrip.swift), [actions](../Library/TimelineActions.swift) | `make test-timeline` and the [playable lab](#playable-archive) |
| The edited movie differs from playback | [Sections](../Recorder/EditSections.swift), [time map](../Recorder/ReviewMap.swift), [player](../Library/FamilyPlayer.swift), [fields](../Library/MasterReader.swift) | `make test-preview test-review-export` |
| An editable MKV won’t consolidate, reopen or update | [Original checks](../Recorder/RecordingOriginal.swift), [storage change](../Recorder/Consolidation.swift), [packet maps](../Recorder/MasterSlice.swift), [reader](../Recorder/MasterInput.swift), [recovery](../Recorder/TrimTransaction.swift) | [Consolidate a recording](#consolidate-a-recording) |
| Delete Excluded Parts shows the wrong estimate or fails to finish | [Timeline button](../Library/TimelineTools.swift), [sizes](../Recorder/RecordingFootprint.swift), [review](../Library/TrimReview.swift), [plan](../Recorder/PermanentTrim.swift), [time map](../Recorder/PermanentTimeline.swift), [packets](../Recorder/TrimPackets.swift), [exFAT](../Recorder/CopyTrim.swift), [recovery](../Recorder/TrimTransaction.swift) | `make test-editor test-permanent-trim` |
| The estimated size or duration looks wrong | [Export choices](../Library/ExportPlan.swift), [sheet](../Library/ReviewedMovie.swift), [samples](../Recorder/MovieSize.swift) | `make test-interface test-projects test-mkv` |
| A flag or playhead picture is hard to follow | [Flags](../Library/ChapterFlags.swift), [comparison](../Library/ChapterInspection.swift), [paused picture](../Library/PlayheadFrame.swift) | [Interface Lab](#rehearse-in-interface-lab) and [snapshots](#snapshot-names) |
| A new recording opens without chapters | [Background scan](../Recorder/LiveChapterScan.swift), [PAL fallback](../Recorder/CaptureScenes.swift), [writer](../Recorder/Writer.swift), [project](../Recorder/RecordingProject.swift) | `make test-live-chapters test-review-export` |
| Undo changes the wrong chapter | [Title field](../Library/ChapterName.swift), [Edit menu](../Library/StudioMenu.swift), [history](../Library/ReviewDesk.swift), [chapter controls](../Library/ChapterReview.swift) | [Interface Lab](#rehearse-in-interface-lab) |
| A take is missing or a label won’t stick | [Catalog](../Recorder/CatalogStore.swift), [shelf state](../Library/ShelfModel.swift) | [Archive and backups](ARCHIVE.md) |
| The finish screen disappears | [Recording summary](../Library/RecordingSummary.swift), [writer updates](../Diagnostics/CapturePanel.swift), [Archive scan](../Library/ShelfModel.swift) | [Finish and watch](RECORDING.md#finish-and-watch) |
| An export or handoff to Concat fails | [Movie export](../Recorder/Review.swift), [editor handoff](../Library/EditorHandoff.swift) | [Export checks](SMART-TRIM.md#check-the-exported-movie) |
| A project opens the wrong recording | [Project format](../Recorder/RecordingProject.swift), [Finder and Archive](../Recorder/ProjectOpening.swift), [relocation tests](../Tests/ProjectTests.swift) | `make test-projects` |
| The MKV has missing chapters, pictures or sound | [Stream copy](../Recorder/LosslessExport.swift), [chapters](../Recorder/MatroskaChapters.swift), [thumbnails](../Recorder/ChapterPictures.swift) | `make test-mkv` |
| Scrubbing or playback stalls between parts | [Player](../Library/FamilyPlayer.swift), [reader](../Library/MasterReader.swift), [presentation clock](../Library/MasterPlayback.swift) | `make test-preview test-long-review test-responsiveness` |
| AirPlay takes several clicks or the TV stays black | [Player](../Library/AirPlayback.swift), [TV card](../Library/AirPlayCard.swift), [Archive route](../Library/ArchiveTV.swift), [stream](../Library/ArchiveStream.swift), [playback tests](../Tests/JoinPreviewTests.swift) | `make test-preview test-combined` simulates route changes. Check [Live and both Archive playback orders](ARCHIVE.md#watch-on-an-airplay-tv) on a TV. |
| Replay jumps or the TV loses the timeline | [Viewfinder controls](../Library/ViewfinderReplay.swift), [recorded packets](../Recorder/RecordedMedia.swift), [Replay tests](../Tests/ReplayTests.swift) | `make test-replay` uses generated input and a muted loopback receiver. |
| The TV sounds late | [Playback route](../Library/AirPlayback.swift), [timing](../Library/AirTiming.swift), [media](../Library/AirMedia.swift) | [TV playback](ARCHIVE.md#watch-on-an-airplay-tv) |
| Update or quit hangs | [Update checks](../Updates/TapeUpdates.swift), [installer](../Updates/UpdateInstall.swift), `StudioQuit` in [Preview](../Diagnostics/Preview.swift), [quit tests](../Tests/QuitTests.swift) | `make test-updates test-install test-quit` |

## Rehearse in Interface Lab

Run these commands on a logged-in Mac. Quit an older **Interface Lab** before rebuilding it.

```sh
make interface-lab
open ".build/Interface Lab.app"
```

Look for **Interface Lab · Studio** in the window title. This separate test app uses a temporary shelf, 125 sample tapes and silent audio output. It leaves the installed app, USB device and personal archive alone. Some actions are disabled. The shortcuts below simulate hardware only inside the lab.

| Check | Try this | Expected result |
| --- | --- | --- |
| Input | Press ⌘1, then ⌘5, ⌘6 and ⌘7 in turn. | Look for **Waiting for USB**, **Waiting for tape video** and finally **Stable PAL sync** above the test card. Record and Plan stay disabled in the lab. |
| AirPlay | Press ⌘6 or ⌘7, then click **AirPlay**. Press Esc. Repeat with ⇧⌘A. Control-click **AirPlay** for options. | The macOS device list opens directly. Esc leaves Viewfinder open. The lab uses a silent title over loopback and disables external playback. |
| Mute | With a simulated picture and **Mute** showing, press ⇧⌘L, then ⌘5 and ⌘7. | **Listen · Mono** returns. Press ⇧⌘L again to resume listening. The lab stays silent. |
| Focus | Visit Archive (⌘2), Guide (⌘3) and Viewfinder (⌘1). Use Tab and Shift-Tab to reach the input menu. Open it with Space and dismiss it with Escape. | Focus stays on the menu button. A gold outline follows keyboard focus. A click hides it unless VoiceOver is on. |
| Issue draft | Sign in to GitHub. Choose **Help → Report an Issue on GitHub**. Return to Guide (⌘3) and click **Report an Issue on GitHub**. Try the link with Tab and Space or Return, too. Close the drafts without submitting. | Each action opens one **Create new issue** page with the same title, **What happened?** prompt, privacy reminder and versions. Interface Lab uses the Tape Shelf version from `Diagnostics/Info.plist` and the running Mac’s system version. |
| Archive layouts | In Archive press ⌘F, ↓, then End (Fn–→). Switch to Sleeves with ⌥⌘2, press ←, switch to Catalog with ⌥⌘3 and press ↑. Repeat with Larger Text. | Tape 125 stays in view in Sleeves. The selection moves to 124, stays there in Catalog and moves to 123 with ↑. |
| Minimize | Press ⌘M, then restore Interface Lab from the Dock. | The window minimizes and returns to the same page. |
| Recording | With a picture, press ⌘4, ⌘6, ⌘7, then ⌘8. Restore the picture with ⌘7. Press ⌘4 twice more. | **Finding scenes** appears during the simulated recording. Video loss leaves it running. USB loss shows **Stop the player** and **Recording paused**. Reconnecting shows **Ready to resume**. The last two steps show **Files verified** and **Preview only**. No recording is written. |
| Search and range | In Archive press ⌘F, type “Båten kommer” and press Return twice. Press I, then Esc and ⌥⌘2. | The moment at 14.160 s opens beside a separate signal warning. The range stays open until you choose **Save Range** or **Cancel**. The lab keeps edits in memory. |
| Chapter titles | In Archive open the first sample, press ⌥⌘3 and choose **Find Scenes**. Click the second title, press ⌘A, Delete, then ⌘Z. | The text returns. The first card starts at zero. Two detected chapters and the opening give three cards. |
| Chapter controls | Tab to the third title, Shift-Tab back, then press Return, Space, Esc and Tab. | Return focuses **Move** because the lab has no player. Space opens its menu, Esc restores focus and Tab reaches **Remove**. |
| Saved edits | Rename the second chapter and press Return. Open **1 detected** and remove the remaining detected chapter. Press ⌘Z twice. | The first Undo restores the card. The second restores the original name. |
| Possible start | Focus a solid flag, press Return, then open a hollow flag and choose **Add chapter**. Undo. | Focus shows the time without a seek. Return selects the card and seeks. Adding the hollow flag changes the export count to four. Undo restores three. Smart Trim stays unchanged. |
| Export | Open the first sample, move the playhead, then press ⌘9 four times, one step at a time. Pause for 15 seconds after the second press. | The TV warms up before the bars appear. Progress holds at 51% with a stall message. The tape rewinds during checks. The TV switches off on completion. The summary stays open until **Back to Review** or Esc. No file is written. |
| Background and cancel | Try **Review While Exporting**, then **Show Export**. Choose **Cancel Export** and press ⌘9 once more. | The original stays at the same time. Cancellation freezes progress. The result offers no file actions. |
| Export from the shelf | Start another export. At 51% press Esc twice. Choose **Show Export**, then **Browse While Exporting**. Press ⌘9 twice and choose **Show Summary**. | The same job reaches 91% and completes. The summary shows the original chapter count including the opening. **Back to Archive** returns to the shelf. |

The [lab](../Tests/InterfaceLab.swift) keeps mute in memory for one session. `make test-interface` uses isolated preferences to check that a new session remembers mute. For repeatable screenshots follow [the comparison steps](../CONTRIBUTING.md#show-the-same-scene-twice). A motion proof checks the picture area during a transition. It can’t verify a real display, audible output or a spoken accessibility announcement.

### Snapshot names

| What to inspect | Set `TAPESHELF_SNAPSHOTS` to |
| --- | --- |
| File size, disk budget and measured totals | `ui-plan,ui-plan-short,ui-plan-history,ui-plan-extra,ui-plan-extra-large,ui-plan-details,ui-plan-details-large,ui-disk-details,ui-disk-details-large,ui-disk-checked` |
| Sound during video loss | `ui-plan-video-normal,ui-plan-video,ui-watch-sound,ui-watch-sound-large,ui-watch-video,ui-watch-video-large,ui-stop-video,ui-video-finished` |
| Record page in Guide | `ui-guide-Record,ui-guide-record-full,ui-guide-record-large` |
| Scene detection while recording | `ui-live,ui-live-small,ui-scene-wait,ui-scene-fallback,ui-scene-finish` |
| Recording finished | `ui-finished-manual,ui-finished-disconnected,ui-finished-small,ui-finished-full,ui-finished-guide,ui-finished-sidebar,ui-finished-quick,ui-finished-possible` |
| Video sources | `ui-inputs-missing,ui-inputs-missing-small,ui-camera-choose,ui-camera-choose-large,ui-camera-wait,ui-camera-wait-small,ui-camera-pal,ui-camera-pal-small,ui-camera-live,ui-camera-live-small,ui-camera-missing,ui-camera-denied,ui-camera-muted,ui-camera-unsupported,ui-camera-details` |
| Kept and excluded sections and the three export choices | `ui-sections,ui-sections-large,ui-edited-export,ui-edited-export-large,ui-range-export,ui-full-export` |
| Consolidation and chapter updates with `make test-editor` | `archive-full-mkv,archive-full-mkv-large,archive-consolidate,archive-consolidate-large,archive-consolidate-move-large,archive-consolidated,archive-full-mkv-stored,archive-full-mkv-stored-large,archive-full-mkv-changed,archive-full-mkv-changed-large,archive-update-mkv-large` |
| Playable project after reopening with `make test-editor` | `archive-editor-kept,archive-editor-kept-large` show the timeline and controls. Check the video picture in the [live window](#playable-archive) because the playback layer is separate from the offscreen render. |
| Frame rate and export limits in Archive | `ui-review-regular,ui-source-review,ui-review-large,ui-source-review-large,ui-source-trim,ui-source-trim-large,ui-chapter-dialog,ui-source-chapter-dialog,ui-source-chapter-dialog-large` |
| Missing recording folders and the last known location | `ui-folders,ui-folders-Shelf,ui-folders-Sleeves,ui-folders-Catalog,ui-folder-detail,ui-folder-detail-large` |
| Chapter titles and the detected count | `ui-chapters,ui-chapters-large,ui-chapter-detected-large,ui-chapter-medium,ui-chapter-long-large` |
| Review a possible chapter and the playhead picture | `ui-chapter-possible,ui-chapter-possible-large,ui-chapter-zoom` |
| A saved MKV, changed chapters or a missing original | `ui-chapter-mkv,ui-chapter-stale,ui-chapter-missing` |
| The three export passes and the TV at different widths | `ui-tv-1,ui-tv-2,ui-tv-3,ui-tv-detail,ui-tv-tall,ui-tv-wide` |
| Export, cancellation and return | `ui-flow-writing,ui-flow-checking,ui-flow-ready,ui-flow-mp4,ui-flow-cancelled,ui-flow-failed` and their `-small` variants |
| Cassette and top bar | `ui-reels-start,ui-reels-half,ui-reels-full,ui-reels-return,ui-reels-park,ui-pass-line` |
| Saved files from `make test-preview` | `archive-exported-real,archive-exported-real-small,archive-exported-mkv` |
| Power, progress and cancellation on the TV | `ui-tube-off,ui-tube-warm,ui-tube-first,ui-tube-stalled,ui-tube-cancel,ui-tube-published,ui-tube-line,ui-tube-spot,ui-tube-tail,ui-tube-end` |

See [the review fixtures](../Tests/ReviewDeskTests.swift). For other screens, find the relevant `as:` name in [the interface tests](../Tests/InterfaceTests.swift) and add the `ui-` prefix. The motion test writes `.build/Viewfinder-Motion.mp4`.

## Try a macOS video input

Viewfinder starts [discovery](../Diagnostics/CaptureDevices.swift) alongside the Elgato driver. AVFoundation supplies connected inputs. Core Media I/O and Core Audio can identify more endpoints, which must also resolve through AVFoundation. Device IDs stay in memory. Audio pairing uses a shared endpoint, [physical links](https://developer.apple.com/documentation/avfoundation/avcapturedevice/linkeddevices) in either direction or a driver’s linked audio ID. The app never pairs by name or by list position.

In the standard app, open **Video source** or click the Elgato name. Select a camera, then open **Video → Elgato Video Capture** to return. The [synthetic test](../Tests/CameraTests.swift) delays the first open and release, checks that the two drivers never overlap, simulates a failed release and copies an input report to a private pasteboard.

The standard app also offers [experimental QuickTime recording](HARDWARE.md#record-a-test-movie). Only the selected inputs feed the [movie writer](../Diagnostics/CameraMovie.swift). It receives the original sample buffers before RGB preview rendering. Video passes through to a local MOV. PCM is interleaved at the delivered rate and precision. A selected audio input needs live meters and a session clock. Choose **No audio selected** for a silent movie. There is no separate-device drift correction.

The [admission check](../Diagnostics/CameraRecording.swift) compares the generation and formats again after folder selection. The writer holds at most 48 buffers and 96 MB awaiting append. A format change, clock reset, missing input, queue overrun or low disk space ends the file. The app checks duration and reads each track before offering **Show in Finder**. These files stay outside the catalog and have no archive recovery journal.

Run `make test-camera` in a logged-in session with at least 3 GB free. The [movie checks](../Tests/CameraMovieTests.swift) write generated samples to a temporary directory, decode all pictures, verify timing and stereo levels and exercise Quit and input loss. For a matched comparison use

```sh
TAPESHELF_SNAPSHOTS=ui-camera-live,ui-movie-ready,ui-camera-live-small,ui-movie-ready-small,ui-movie-rolling-small,ui-movie-saved,ui-movie-problem make test-camera
```

To rehearse the preview without a device or a permission dialog, quit any older Interface Lab and run

```sh
make test-camera interface-lab
open ".build/Interface Lab.app" --args --inputs
```

In **Interface Lab · Video Sources**, the Elgato is absent. Choose **USB Video** in **Video source**, then press ⌘7. Check the picture and meters. Choose **Elgato Video Capture** to return to the original menu. Quit the lab. For the isolated preview, run `open ".build/Interface Lab.app" --args --camera`.

In **Interface Lab · Camera Preview**, press ⌘7 for a test card and synthetic meters. Try ⌘5 for a disconnect, ⌘6 for no frames, ⌘8 for an unsupported format and ⌘4 for denied access. The lab’s **Open System Settings** action simulates a grant. Tab to **Video**, press Space, then Esc. Focus should stay on the menu. Try ⌘D for details. With VoiceOver enabled, check that an interruption or a return to live video is announced once. Changes to meters should stay quiet. ⌘R and ⇧⌘R must never start a recording or open Plan.

The [synthetic checks](../Tests/CameraTests.swift) use generated Core Media buffers, including distinct markers on alternating lines. Use a logged-in Mac for Core Image and window checks. `make test-interface` includes the camera checks. `make test-replay` also checks an Archive still using a disposable recording. For [matched renders](../CONTRIBUTING.md#show-the-same-scene-twice), compare `ui-camera-pal` and `ui-camera-live`, then repeat with the `-small` suffix for large text in a narrow window. Both show the same card and audio levels before recording.

For an isolated permission check with a real device, build and launch the optional preview app

```sh
make capture-prototype
open "$(cat .build/capture-prototype-path)"
```

The target stages the shared executable under a separate bundle ID and checks its ad hoc signature, camera and audio input entitlements, usage descriptions and launch settings. The app creates a fresh temporary catalog and media folder on each launch. It has no document registration, update checks, installer or automatic USB claim.

Live preview needs no media helpers. Archive playback and stills use the [local FFmpeg and FFprobe installation](../CONTRIBUTING.md#build-on-a-mac). Use disposable files in Archive. Edits to a project you add yourself can still affect that project.

1. Start with **Choose source**. Connect a [test device](HARDWARE.md#preview-a-macos-video-source). The menus refresh on arrival and removal. Choose **Refresh** to retry. If macOS hides devices until you grant access, use **Allow Camera Access** in the Video menu.
2. Select a source and try denying camera access. Open System Settings from Viewfinder, grant access and return. Replay the check with microphone access denied. Video should continue. Tape Shelf prefers linked audio only when macOS identifies it. Otherwise choose **Audio** explicitly or leave it off.
3. Open **Details**. Compare active video with the actual sample layout and reported cadence with the last presentation timestamp (PTS) interval. The app requests [native video](https://developer.apple.com/documentation/avfoundation/avcapturevideodataoutput/videosettings) and [native audio](https://developer.apple.com/documentation/avfoundation/avcaptureaudiodataoutput/audiosettings). macOS lacks the preview sizing switches, so the probe reads each buffer’s dimensions. RGB conversion is for display only.
4. Both tracks use the [session clock](https://developer.apple.com/documentation/avfoundation/avcapturesession/synchronizationclock). Count [late frames](https://developer.apple.com/library/archive/technotes/tn2445/_index.html) separately from other driver drops, replacements in the one-picture preview queue and PTS gaps. A backward or repeated timestamp, a new epoch or a jump over 1½ expected intervals counts as one gap. These counts can overlap.
5. Unplug the source. Its name should stay visible while the picture and meters clear. Reconnect it and check for fresh frames. Disconnect the video source before leaving the test. Record hardware results separately from the synthetic checks.

## Check a source clock

Run `make test-source` with FFmpeg and FFprobe on a logged-in Mac. [The fixture](../Tests/SourceTests.swift) supplies Core Media buffers directly to the recorder. It opens no device. The separate preview app still has no recording route.

The generated format is 720 × 480 UYVY at 30000/1001 frames/s, bottom field first, with 8∶9 sample aspect and interleaved stereo PCM at 48 kHz. A moving bar marks each field. A flash coincides with a different pulse on each sound channel. The short recording includes a 250 ms gap. The checks cover the original packet times, decoded samples, field order, Archive seeks, Replay from an open part, a still, bookmarks, recovery from a torn index and a chaptered MKV.

The chapter editor uses millisecond steps for these recordings. The first picture after the gap starts at 1,752 ms on the MKV clock. Saving the project and exporting the MKV should keep that marker in place. MP4, Smart Trim and AirPlay still require PAL.

For a full-length check, run `make test-source-soak` with over 25 GB free. It sends 216,000 generated pictures and matching stereo PCM through Core Media and the writer as fast as verification allows. It seeks to six flash-and-click markers and verifies a chaptered MKV of the full recording. Allow about 151 GB of raw writes plus the compressed masters and export. The test removes each verified spool and deletes the temporary project when it finishes. The clock-only check in `make test-source` covers three hours without writing media.

### How timestamps survive recovery

Existing Elgato recordings use version 1 of `Capture.json` and the original seven-column packet index. They retain the USB arrival clock and oscillator correction. The editable `.tapeshelf` document stays at version 1 for both layouts.

For session timestamps, the recorder saves [the negotiated format](../Recorder/RecordingFormat.swift) in version 2 of `Capture.json` and the first line of each part’s CSV. It syncs the first header before accepting media. Each row keeps the source presentation timestamp, timescale, epoch, duration and position in the take. Three billion ticks per second represent nanoseconds, 48 kHz samples and 30000/1001 frames exactly. The packet index also records the rounded millisecond timestamps used by Matroska.

A manual pause joins the next packet to the previous end. A loss leaves a gap. Resume needs the same source pair, the same format and a fresh generation. A different layout or a clock reset after loss interrupts the take before that packet can enter. Local endpoint IDs stay in memory. Recovery writes a separate project and stops at the last complete, consistent packet.

A real recording mode still requires [hardware evidence](HARDWARE.md#preview-a-macos-video-source), including both fields, the associated audio and the session clock. Choose the mode from delivered samples before enabling it for a device.

## What the tests need to protect

[Input](#input-and-monitoring) · [Capture](#capture-and-storage) · [Updates](#updates-and-restart) · [Chapters](#chapter-detection-and-review) · [Playback](#playback-replay-and-airplay) · [End watch](#end-watch-and-recording-checks) · [Export](#projects-and-export) · [Interaction](#motion-and-interaction)

### Input and monitoring

**Input ownership.** Run `make monitor preview` to build the standalone diagnostic and the app without starting either. The app opens the selected socket through [CaptureCoordinator](../Diagnostics/CaptureBackend.swift). Each attempt gets its own output and stop signal. The output checks its generation under the same lock that admits packets or suspends and resumes the writer. Loss closes admission immediately. Only the completed stop releases ownership. A failed drain blocks retries.

Run `make test test-interface test-recorder test-reconnect test-capture-navigation test-quit` in a logged-in Mac session. [The connection fixture](../Tests/CaptureBackendTests.swift) replays callbacks from a previous socket and disconnects during Resume. The reconnect test checks three gaps and four verified parts of 50 frames and 96,000 PCM frames each. The navigation test keeps recording while switching pages. Quit must wait even if the driver is still opening or already stopping. For a physical check, use one [tested Elgato](HARDWARE.md), a temporary catalog and a disposable PAL source. Check an existing recording separately.

Let other builds finish before running `make test-capture-navigation`. During the 40-second test, Tape Shelf must save all 1,000 pictures and 1,920,000 stereo sample frames. Vision must also process pictures from a verified part before Stop. If the scan misses that deadline, repeat the test on its own. While it runs, check when the first `partVerified` event appears in the generated recording’s `CaptureLog.jsonl` under `.build/ui-load-*`. The test removes its folder on exit. Report both runs.

**Picture and sound.** USB arrival, an open stream, a stable signal and a recording on tape are separate observations. The tested decoder can send 25 blue frames per second with no recording visible. A menu or live lens view can be stable PAL. A stopped player can send black. A real colour picture can arrive while a colour flag is unset. Look for an identifiable scene and check both audio meters. Neither a sleeve nor a relative counter establishes the position or recording speed.

The Mac starts listening to the white input when audio arrives unless the user muted it. The button names the next action. Review and external playback can temporarily take over sound. Keep that separate from the saved mute choice and the stereo master. Test delayed output startup as well as a clean reconnect. An old callback must never re-enable a stale route.

For a pitch or drift report, run `make test-airplay-audio`. It compares ten windows of generated audio through the monitor at 44.1 and 48 kHz and checks the encoded sound at 0, ±20 and ±300 ms. The Archive check compares decoded sound across a fragment boundary and a cut. A constant offset points to a delay. A changing offset suggests a rate mismatch. The test can’t measure the player’s speed or a TV’s latency. Adjusting delay won’t correct pitch.

### Capture and storage

**Capture.** Keep driver callbacks short. Copy temporary buffers into bounded queues. Preserve both fields of the 720 × 576 PAL picture, the original 48 kHz stereo PCM and their shared monotonic timestamps. The [hardware contract](HARDWARE.md#adding-a-capture-adapter) covers field layout, clock and device limits. A verified file can still contain a bad incoming picture. The preview and the TV waiting screen use Accelerate for BT.601 conversion. The colour bar check in `make test-interface` also checks that the original bytes are unchanged.

**Storage.** Plan reuses file lengths from the Archive scan. Use the median rate for a file-size estimate only. Keep the free-space check, low-space warning and stop threshold independent of previous tapes.

Run the following on APFS and a disposable exFAT volume with at least 4 GB free. Substitute the direct path to the test folder. The pinned FFmpeg build supports the seekable `fd:` output used on exFAT.

```sh
make dependencies .build/recorder-tests
TAPESHELF_TEST_HELPERS="$PWD/.build/portable/bin" \
.build/recorder-tests --recording-volume "/Volumes/TestDrive"
```

The test creates a temporary folder, verifies three generated parts and checks recovery when another file occupies a master’s name. It also holds the writer while more than four seconds of PAL and PCM arrive. Expect all 140 pictures and 268,800 stereo sample frames. With the default 96 MiB queue, playback yields at 12 MiB and the viewfinder skips updates at 24 MiB. Compare the peak in [the capture log](CAPTURE-LOG.md) with the queue limit. Check input warnings separately.

On volumes with `RENAME_EXCL`, publish a checked part by exclusive rename. On exFAT, open the numbered file with `O_EXCL` and give the muxer that seekable descriptor. The name can appear before verification. Follow the part’s `verified` flag and keep the incoming spool until both indexes are durable. Create the project exclusively before marking the recording finished.

Run `make test-compression` with 12 GB free. It records the same minute of generated PAL fields and stereo PCM twice in real time. Each audio channel has a distinct signal. Picture noise increases at 30 and 45 seconds. Compare checked bytes, verification time and the largest queue. Each part must pass the timestamp, field order and decoded sample checks. The two passes must have matching picture and PCM hashes. The change in size depends on the input.

Each recording uses one FFV1 coder. Keep `Capture.json.ffv1Coder` optional for older recordings, which use Rice coding. The extra compression option uses `range_tab`. When recovery rebuilds a part, it needs the original coder so the FFV1 header matches the copied parts. `make test-recorder` checks recovery and a stream-copy export from both kinds of part.

An app pause closes the gap on the saved timeline and marks the join. A paused or searching player may send repeats or noise. USB loss interrupts the take. Resume is manual by default. Automatic resume requires opt-in, a matching input and qualifying playback. Keep confirmation for a user stop and protect the disk reserve. On Quit, ask before stopping an active, paused or armed take. Wait for file verification, pending archive writes and input shutdown. Keep the window open on save failure. The optional `review` entry in `Shelf.json` remembers local review state for the matching recording. Restore it paused when Archive opens. A second optional `replay` position preserves the newly recorded tape when a different tape is open for editing.

### Updates and restart

**Public updates.** `make test-updates` uses a local HTTP fixture to check anonymous requests, repository identity, signature verification, response sizes, cancellation and rollback. `make test-publisher` checks the owner and visibility rules with mock commands. A private repository has no anonymous release to install. See [the release guide](RELEASING.md) to verify a local candidate without publishing.

**Update & Reopen.** The restart case in `make test-quit` uses the real update sheet and a temporary 125-tape catalog. It blocks the first save, checks that the update controls return, then reopens the sheet and verifies that the retry saves the catalog before exit. Set `TAPESHELF_SNAPSHOTS=ui-update-restart` to capture the title bar after requesting a restart.

### Chapter detection and review

**Automatic chapters.** `CaptureWriter` offers each verified part to `LiveChapterScan` without waiting. One utility queue runs the same `TapeScanner.inspect` and `ChapterScan` as Find Scenes for PAL and source-timed 480i. Use one low-priority decoder thread during capture, or two with Extra lossless compression. Yield under recording pressure. After Stop, use FFmpeg’s normal priority and thread count. If a reader has more than a quarter of its part left, reopen the same checked master and skip the pictures already analyzed. Keep comparisons across file boundaries and reset them at pauses or reconnects. Score the changes with the finished signal log and write the project once.

**Keeping up.** Limit outstanding work to four part descriptions. If the queue fills, a check fails or analysis still needs time three seconds after verification, discard its results. The Elgato PAL writer also samples pictures after writing them. This fallback skips busy periods and holds at most two queued pictures. Both paths use `TapeScenes.Sampler` to choose the intact picture nearest the middle of each second, preferring the first in a tie. Save up to 254 automatic starts so the opening fits in a reviewed MP4. Source-timed recordings skip the PAL fallback. A partial scan can be repeated in Archive.

**Find Scenes.** The full scan verifies and streams the original parts at utility priority, off the writer queue. Inspect both fields for brief losses and mixed pictures. Compare clean views on each side with on-device Vision features. Check the surrounding activity over several shots. Once a new event holds, place the start on its first complete frame using the journal clock. Sound can help confirm a change. Missing readings stay unknown.

**Chapter review.** Derive one opening at the first available source time if a nonempty list lacks one. A reviewed MP4 starts at its first retained frame. The cover can come later. Preserve optional title provenance (`numbered`), the reason and preceding picture time (`evidence`) and tentative or dismissed starts (`possible`). The optional `automatic` flag identifies untouched starts that a rescan can refine. Older projects lack the flag, so removing a batch leaves their chapters alone. Check old projects, edits in progress and Undo. Only approved starts count in search and exports.

Chapter detection reads the measurements independently of Smart Trim. It never writes cuts or classifies a section as blank. A saved chapter can [protect nearby footage from batch trimming](SMART-TRIM.md#review-a-cut).

Run `make test-recorder test-review-export` with [the test dependencies](../CONTRIBUTING.md#run-the-first-tests). These cases use generated pictures and sound.

| Case | Expected result |
| --- | --- |
| [A blue field, a dropout and a damaged return](../Tests/TapeScenesTests.swift) | Detect only 20 s and 62 s. Keep the same scene together when it resumes at 42 s. A missing frame at 62.160 s leaves the 62 s start intact. The blue tail adds no chapter. |
| [Rescan shifted by one PAL frame](../Tests/TapeEditTests.swift) | Keep the moved chapter’s ID, title and time. A dismissed suggestion stays dismissed. |
| [Recording with Vision](../Tests/Endurance.swift) | Run `make test-live-chapters` on its own. Both one-minute runs must preserve all 1,500 pictures and 2,880,000 stereo PCM frames with identical decoded hashes. Check that Vision produced features before Stop. Run `make test-compression` to compare both FFV1 settings. For steady noise with Extra lossless compression, run `.build/endurance-tests 120 --extra` after that build. Repeat with `67 --extra` to stop partway through a scan. |
| [Automatic chapters](../Tests/FullReviewTests.swift) | The saved starts match Find Scenes at 42 s and 64 s. A stalled worker leaves the fallback project intact even when the worker resumes. |
| [Reviewed MP4](../Tests/FullReviewTests.swift) | Removing 22–41 s from 92 s leaves 73 s. The chapter at 64 s moves to 45 s. The original masters keep their hashes. |

Run `make test-preview` for [chapter covers during a scan](../Tests/ArchiveTests.swift) and [transition playback across recording parts](../Tests/JoinPreviewTests.swift).

Use [Interface Lab](#rehearse-in-interface-lab) for flag hints, keyboard focus and selection. Hovering leaves the playhead alone. For [transition previews](SMART-TRIM.md#check-a-transition), use the playable lab below. Pause and step across a break at full and close zoom. The inset and player must agree on the frame or gap even when the overview tile shows a different sample.

### Playable Archive

Quit the previous **Interface Lab** before building. Use local media helpers from an existing development setup. Adjust the helper directory if needed.

`make test-editor` exercises mounted mouse events, interrupted media, edited playback and the 92-second project below. It checks every capture file before and after the edit, verifies that sampling creates no files and inspects the MP4 tracks and chapter times. It runs without a recorder or USB input. For capture, scene detection and the full storage checks, also run `make test-preview test-recorder test-review-export` on a disk with room for staging and a 5 GB reserve.

```sh
TAPESHELF_TEST_HELPERS="$PWD/.build/portable/bin" make test-editor interface-lab
open --env "TAPESHELF_TEST_HELPERS=$PWD/.build/portable/bin" ".build/Interface Lab.app" --args --editor
```

**Interface Lab · Editor** generates [92 seconds of FFV1 and stereo PCM](../Tests/EditorFixture.swift) in seven parts. The counter shows seconds and frame number at 25 frames per second. It opens an isolated catalog with the normal player muted. Wait for verification and open **Timeline rehearsal**. Use **⌘0** to alternate window sizes. The lab removes the temporary project and its exports on quit. Leave the export destination inside that project.

1. Grab the playhead tip, centre and both corners. Reverse direction quickly. Zoom around the pointer and pan sideways. Check the last requested picture after release.
2. Split at 22 and 41 seconds. Click the middle section and exclude it. Switch to Edited and step from 21.960 to 41.000. The edited clock should read 22.000. Drag an end handle, undo once and try redo.
3. At 64 seconds on the original, choose Add Chapter. Type a title containing Q and W, press Return and reopen from Archive. Compare hashes of the files in `Capture/` and check for zero new media before export.
4. Choose Export. Check an edited MP4 of 73 seconds with the chapter at 45, an excerpt with no chapters, and an uncut MKV of 92 seconds with the chapter at 64. Use Sample Footage. Check for no new files until export. Cancel a replacement and compare the old MKV and project hashes.
5. With Storage open, try **Q**, **W** and **⌘B**. The project should stay unchanged. Set a new In point in Export, open Advanced and press Escape. Only Advanced should close. A second Escape cancels the sheet.

For the same test with the cut and title already saved, append `--edited` to `--editor`. To review a faint, flickering ending, use `--editor --dark`. Smart Trim should show **Dark and quiet** from 22 seconds with zero automatic cuts. At minimum size with Larger Text, try Original and Preview Join. Review Cut should propose 23–91 seconds. Cancel, seek to 25 seconds and press **W**. Expect 25.040 seconds of edited playback and one saved cut. Undo should restore the 92-second length and the suggestion.

### Rehearse labels and missing tapes

Launch the [playable lab](#playable-archive) with `--editor --edited --missing-tape`. This adds a second, offline entry to the temporary shelf.

1. Open **Timeline rehearsal**. Click its title once, type and press Return. Try another title and press Esc. The first change should remain.
2. In **Tape → Add Note**, enter two lines. Add a separate second note and save. Use ⌘F on the shelf to find the tape by the second note. Reopen it and check both entries.
3. Open **Offline rehearsal**. Its original multiline note should appear as one entry. Cancel **Remove from Archive…** once, then confirm. Choose **Undo**. The restored tape should still offer **Locate Recording…**.
4. Remove the playable tape. Choose **Add → Refresh** and verify it stays off the shelf. Restore it from **Add → Removed Tapes…**. Check both notes, the exclusion and the Lakeside chapter. `make test-editor` compares the project, recording and MP4 hashes across removal and restore.

### Rehearse Delete Excluded Parts

Use only the generated project in **Interface Lab · Editor** on APFS. Quit the lab between cases. Check **Delete Excluded Parts…** above the timeline at both text sizes. Restore a section and undo the change. The estimate should update each time. Restoring the last exclusion should disable the button and clear the estimate.

Open the review from the button and the **Trim** menu. The estimate should match the button and cover every exclusion on this clip. Check that Return cannot authorize deletion and Escape keeps the cuts. Cancel during verification and compare the project and media. Then confirm on the dummy project, return to Archive and reopen. Check playback across each join, the chapter flags and **Export… → Full MKV**.

| Arguments | Expected result after permanent deletion |
| --- | --- |
| `--editor --edited` | 73 seconds. The counter jumps from 21.24 to 41.00. Lakeside moves from 1:04 to 0:45. |
| `--editor --dark --trim-ending` | Three adjacent exclusions appear as one ending. Keep 22.040 seconds and the chapter at 0:14. |
| `--editor --trim-multiple` | Review three separate ranges. Keep 52 seconds and move Lakeside to 0:41. |

`make test-permanent-trim` checks generated FFV1 and stereo PCM, bookmarks, projects, signal logs and subsequent MKV export. Two clips on the same tape share a title and have different saved exclusions. Only the open clip should change. Child processes stop during preparation, after verification, after each file exchange and after the catalog update. A further case resumes a partially completed cleanup. The saved catalog chooses which complete version to reopen. Only the local application support folder can supply the recovery record.

Use the direct mount path of a disposable local exFAT volume with at least 4 GB free. The test keeps its catalog on the Mac and creates a unique folder on the test volume.

```sh
make dependencies .build/permanent-trim-tests
TAPESHELF_TEST_HELPERS="$PWD/.build/portable/bin" \
.build/permanent-trim-tests --trim-volume "/Volumes/TestDrive"
```

The 92-second recording should reopen at 73 seconds with identical retained picture and stereo samples. A second case keeps a short section and its chapter between two cuts, plus the ending. Check cancellation, insufficient space, a foreign folder in the vacant slot and recovery after each move.

To compare the confirmation at both text sizes, run the following in a logged-in Mac session. The editor test copies the generated recording to the test volume. The two reviews should show the same saving. The exFAT review also explains the space needed for a temporary copy.

```sh
TAPESHELF_TEST_HELPERS="$PWD/.build/portable/bin" \
TAPESHELF_TEST_TRIM_VOLUME="/Volumes/TestDrive" \
TAPESHELF_SNAPSHOTS=archive-trim,archive-trim-large,archive-trim-volume,archive-trim-volume-large \
make test-editor
```

APFS keeps its clone and atomic swap. On exFAT, Tape Shelf copies whole retained parts, rebuilds the boundaries and verifies the shorter recording. Before moving a directory, it syncs a copy of the project and records the file identities and checksums in the local journal. The old `Capture` moves to `Previous` inside the staging folder, the new `Capture` moves into place and the new project replaces the original. Until the catalog changes, recovery restores the old pair. Afterward it keeps the shorter pair. The app verifies the selected version again before releasing the other one.

The parent normally starts recovery as soon as the test child exits. To check a reconnect, pause the parent in [`crash`](../Tests/PermanentTrimTests.swift) just after `child.waitUntilExit()` for the `parked`, `project` or `catalog` case. Remount only the disposable image at the same path, then resume the parent. An empty exFAT lock file can change its inode across mounts. Recovery reacquires that lock and still checks its timestamps. All media and project identities must match.

For a simulated three-hour timeline with 540 chapters, use `--args --long`. The standard Studio lab and the long simulation both use a mock player.

### Playback, Replay and AirPlay

**Playback.** Read the verified FFV1 and PCM parts with the bundled decoder. PAL uses the same 40 ms grid as MP4 export. A timestamped recording uses each picture’s start and duration. Both paths present two fields per picture. The ruler, project and bookmarks use source time. Local Edited playback reads kept spans from the original parts and displays elapsed movie time. Skip a cadence hold at a cut boundary so a removed picture cannot reappear. TV playback uses Original. Only an explicit export should save another movie.

**Replay.** Publish written packet boundaries on the existing recorder progress callback. Read open parts through independent descriptors, then use the checked masters when the writer retires the temporary files. Playback has a separate playhead. Keep its controls separate from capture and confirm recorder changes during Replay. A bookmark must refer to the displayed part and frame. The tape label preference estimates remaining time from recorded duration and has no path to the limit timer.

**AirPlay.** Present the native device list immediately. Keep the player on a silent title until macOS confirms a route. Leave time for pairing if the list closes before the connection completes. Live uses the same player while the first HLS segments fill. Keep the adapter’s blue idle screen separate from **Playback looks paused**. The latter requires two consecutive PAL readings with nearly black video, quiet sound and no VCR flag. Viewfinder and AirPlay each check the current pixels so the first new picture gets through. Run `TAPESHELF_SNAPSHOTS=preview-paused,preview-paused-large,airplay-stream-waiting,airplay-stream-return make test-preview` to compare Viewfinder at both text sizes and the decoded TV frames.

The USB callback admits packets to the recorder first. Live playback can reuse the immutable payload on its own bounded queue. Yield to capture at 12 MiB or a quarter of the recorder queue limit, whichever comes first. Archive and Replay serve requested fragments from memory on a separate worker. A growing playlist uses 960 ms segments of 48 PAL fields and 45 AAC packets. Set the starting position in the playlist as well as seeking the player. A seek to zero can otherwise land near Live. Hold a paused frame on a fixed playlist while the latest footage enters the seekable range. Fixed playlists use 1.92 s segments to reduce encoder starts. Reuse the routed player on Go Live and let the growing stream play to its end on Finish. Test targets bind only to loopback and disable external playback.

### End watch and recording checks

**End watch.** After moving playback with sound, idle blue can prompt a hint at 15 seconds and a Dock alert at 45 seconds. The default is **Alert only**. Track continuous decoder blue separately from steady low sound. Only an explicit **No video** choice can finish while sound continues. Keep the warning detector and Smart Trim independent. See [the control events](CAPTURE-LOG.md#end-watch).

For **10 or 20 min idle**, a second timer can follow a switch from tape playback to dark PAL noise. [ImageLevels](../Diagnostics/Signal.swift) checks the active picture in both fields before preview delivery. [TapeSample](../Recorder/TapeActivity.swift) combines the result with signal polls, transport quality and both audio channels. [EndWatch](../Recorder/EndWatch.swift) requires recent tape playback, allows one uncounted switch interval and discards the transition on a failed check. The writer must still be accepting the same input when the latest reading expires the timer. Run `make test test-recorder test-preview` for field detail, last-second returns, queued readings and a checked finish.

**Recording finished.** Only a completed recording with all parts verified and no save failure can show this summary. Keep input warnings separate. Save only its UUID in the `TapeShelfPendingRecording` preference. On launch or refresh, use the normal Archive scan to match the ID and check the files. A missing drive, different recording or unfinished take must never open another clip in its place. Wait for the user to request playback.

**Review.** Never infer the physical end of a tape from silence. Protect a quiet still scene and a return to playback after a long gap in regression tests. Keep proposed cuts and chapter candidates reversible. Export to a new file. Recovery also writes a separate copy.

### Projects and export

**Recording folders.** The version 1 `.tapeshelf` JSON document owns the editable data for a new recording. Resolve managed paths relative to its folder. Keep the UUID and verified media identity in sync with `Capture/Capture.json`. The catalog tracks locations and grouping. It still owns edits for older captures. Test Finder opens in a disposable catalog with synthetic recordings. Check both a cold launch and an open window.

**Lossless export.** Use packet indexes on the original timeline. Rebase at the first part’s start and preserve gaps between parts. Compare the resulting packet times, decoded frames and PCM samples before publishing. Verify native chapter times in nanoseconds independently of player seeks. A compatible player may seek to a nearby frame. The TV displays the same three measured passes as the status bar.

### Consolidate a recording

Use a generated project on a local APFS volume. In the original review, choose **… → Consolidate Recording…** or open the same confirmation under **Export… → Full MKV**. Cancel first. Then confirm and check that only `Capture/Recording.mkv` remains as source media. Reopen, play across a join, undo an edit, change a chapter and use **Update MKV Chapters…**. **Export Copy** should create a separate movie beside the project.

`Capture.json` uses `projectLayout: 1` for numbered parts and `projectLayout: 2` for a single verified MKV. This is separate from the capture format and the version of `Recording.tapeshelf`. The latter stays byte-for-byte identical. The recording ID and media key still refer to the logical parts. Never guess a consolidated layout from a filename or pass a damaged master to numbered-part recovery.

The stream copy preserves the compressed picture and PCM packets. [SimpleBlock framing](https://www.rfc-editor.org/rfc/rfc9559.html#section-10.2) and packet order can change. A `.tsmap` holds each part’s original framing and the ranges of its packets in the MKV. Only the recorder’s two single-byte tracks and unlaced packets are accepted. Reconstruct and hash each part before the switch. Playback verifies the requested part in an unlinked temporary file with independent audio and video readers. A chapter update rebuilds every map because the offsets can change.

The local transaction journal records both directory identities before the atomic exchange of `Capture/`. Recovery checks which directory is live, verifies its files and the unchanged project, then retires only the recorded files on the other side. A matching export can move into `Capture/` only after a verified clone and explicit confirmation. Leave unrecognized or changed files in place.

Run `make test-consolidation test-mkv test-projects test-permanent-trim` for storage and interruption cases. Run `make test-editor test-source` in a logged-in Mac session for playback, Undo and native 480i clocks. For a three-hour generated recording and offsets beyond 4 GiB, allow 22 GB free and run `make test-consolidation-long`. It reuses one range-coded test card with fresh packet times for each part.

### Motion and interaction

**Illustrated TV.** Draw inside the glass on the original painting before cropping. When a job ends on the same recording, keep its last reading just long enough for the line and spot to fade. A picture takes over immediately. Changing recordings, reopening an active job and Reduce Motion skip the transition. A steady export needs no animation clock. Keep test builds silent and use the export status for VoiceOver.

**Interaction.** Keep a single dark window. Use the existing page hosts and disable hidden shortcuts before switching. Reuse `TapeMenu` and `tapeFocus` for keyboard access. Distinguish the selected page from the focused control. Keep signal animations off the picture and check Reduce Motion. The menu fill test uses an sRGB window because display profiles change sampled colours. The navigation budget measures layout, so check the live interaction as well.

## Local fixtures

- A clean checkout generates its own signal and log data. `make test-log-reader` uses the preview tests to generate `.build/test-log07` when the optional standalone example is absent. If `Examples/SignalLog.zip` exists, the reader also checks the packaged guide, schema, script and outputs.
- `make test-signal-replay` needs measurements under `Validation/`. Use it only where those logs are available. `make test-arrivals` and `make test-airplay-samples` read local captures. Use them only with permission for that material. The standard checks in [Contributing](../CONTRIBUTING.md#choose-a-check-that-can-fail) need none of those files.
- If a media test can’t find FFmpeg, check both executables in the same folder. [MediaTools.locate()](../Recorder/Media.swift) checks specific locations including `/opt/homebrew/bin` and `/usr/local/bin`. Shell `PATH` alone won’t select a helper.
- For a reproducible failure, record the commit, OS, command, input and first failing assertion. List what a real device still needs to confirm. Keep private media, paths, device logs and screenshots of personal footage on the original Mac.
