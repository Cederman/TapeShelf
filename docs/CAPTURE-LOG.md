# VHS recording log · version 1

**Find the file** in the Mac viewfinder with **Log** during capture or **Report → Show Log** afterward. In Archive, choose **Show Log** from a clip’s ••• menu. New recordings keep `CaptureLog.jsonl` inside `Capture/` with `Capture.json`, `Capture report.md` and every `Part-*.csv` and `Part-*.mkv`. Move the whole recording folder together. Older recordings may keep these files at the top level or have no signal log.

**For a transfer you want to keep in full**, leave **After a gap → Alert only · keep recording** selected. A warning can help you find sections to review. It does not operate the Panasonic, cut frames, or prove what remains on the tape.

After you permanently delete excluded parts, the sealed log and its source timestamps stay unchanged. `Capture report.md` lists the original time intervals that remain. The Archive timeline uses the shorter clock. It skips measurements that cross a cut. The command-line reader still shows the original measurements.

## Read the warning

| What appears | What the capture device measured |
|---|---|
| No recorded picture detected here | The input has looked idle for at least 15 seconds without enough prior evidence of playback. |
| Likely blank section | After moving PAL video with sound, the input has shown the decoder’s idle blue pattern and faint, steady sound for at least 15 seconds. |
| Possible end of recording | The same pattern has continued for at least 45 seconds. The Mac keeps saving. Check later for more scenes. |
| Saved · check playback | The files verified but the recording lacks evidence of tape playback. A stopped or empty Panasonic can send its lens view with quiet sound. |

The capture device cannot read the cassette compartment or transport position. Ejection, a lost signal, a bad section and blank tape can look alike. A clear return cancels the alert. A dropout or an unreliable measurement also ends the streak. [End watch](#end-watch) has separate timers. The optional **No video** timer can continue through sound that clears a blank warning.

## Use the local reader

The optional `Tools/read_capture_log.py` reader uses the Python 3 standard library. In the app, run these commands from the `Recording Log` folder that contains this guide. In a source checkout, run them from the folder containing `Makefile`. Pass the recording folder, its `Capture/` subfolder or the log itself. Each command reads metadata only and prints to the terminal. Use a new destination if redirecting the output.

```sh
python3 Tools/read_capture_log.py "/path/to/VHS recording"
python3 Tools/read_capture_log.py "/path/to/VHS recording" --verify --check-frames
python3 Tools/read_capture_log.py "/path/to/VHS recording" --csv
python3 Tools/read_capture_log.py "/path/to/VHS recording" --events
```

- The default JSON summary lists warning ranges, the next reading when available, the capture settings, event counts and log status. Treat a return to `movingWithAudio` as evidence that more material followed. A `blankCleared` event by itself only means the detector stopped qualifying.
- For a size check, look at `latestStorage`. It shows storage figures from the last complete `sample` or `closed` entry with checked bytes. Check its time and sequence before using it. Divide `measuredBytesPerMinute` by 1,000,000 for MB/min. This average includes blank sections. It can differ from the estimate in Plan. Older logs can lack storage readings.
- `--verify` requires a closed log matching the SHA-256, recording and tape IDs, sequence and counts in `Capture.json`. `--check-frames` additionally checks referenced CSV hashes, frame times and host timestamps in the **original** folder. Neither command decodes the movie. Use **Check Files** on the Mac to recheck the masters.
- `--csv` prints one row per sample. Columns beginning with `reading.` contain interval measurements. The root `videoFrames` and `pcmFrames` columns count data written so far. The last three columns report `workingSpaceBytes`, `verifiedBytes` and `measuredBytesPerMinute`. Missing values stay empty. `--events` prints the other rows in JSON Lines format. Each option works with a folder or the log itself.
- On a live, unsealed log the reader reports a snapshot of complete lines. A crash can leave counts behind the file or a partial last line. A malformed complete line, changed hash, sequence gap or mismatched ID is an error. Re-run the reader when capture finishes.

## Match a reading to a frame

1. Read UTF-8 lines terminated by LF. Each is a JSON object. Use `sessionID` to join `Capture.json.id` and `tapeID` for the tape group at capture time. For new recordings, `Recording.tapeshelf` stores moments, notes, cuts and chapters. The Archive index `Shelf.json` tracks locations and grouping. It also stores edits for older recordings. For a recovered take, see `captureLog.sourceSessionID` in the recovered manifest.
2. Use `atMS` and `throughMS` as the start and end of an approximate interval on the **recording** timeline, in milliseconds. Use half-open ranges for samples. A poll can overlap the start or end of the saved media. Clamp to available packet times. For exact data use the packet indexes. The elapsed time refers to this capture, independent of the VCR counter.
3. When available, `part` and `frame` are one-based. For part 2 and frame 5, open `Part-00002.csv` and take the fifth row with `track=v`. Match `frameHostNS` to `host_ns` as an integer string, and `frameMS` to `session_ms`. This is a real, already-written reference frame near the measurement. Writer look-ahead means the reference usually precedes the poll. Use all rows in the interval when processing a section.
4. The packet CSV also gives `part_ms`, `bytes`, `complete` and `payload_offset`. Track `a` stores stereo PCM blocks with `bytes/4` sample frames. The byte offset belongs to the initial uncompressed spool. Seek in the final Matroska master by part time and frame order. Retain the source indexes even after export.
5. For a viewing MP4 use its adjacent JSON map. Match `session`, `masters` and `mp4SHA256`. Follow `originMS`, `spans`, held or dropped picture times and any removed intervals. A joined movie has a map for each clip. Optional trimming and conversion to 50p change frame numbering. Keep suggested corrections in a new sidecar keyed by the original recording ID, part and frame.

## Record structure

Every entry carries `schemaVersion` (1), `seq` (starts at 1), `kind`, `sessionID`, `tapeID`, `loggedUTC` and `atMS`. Read in sequence order. Earlier range times may arrive later as a diagnostic is confirmed or a part finishes checking. `loggedUTC` is ISO 8601 UTC at log write, with milliseconds. `originHostNS`, `frameHostNS` and `reading.endHostNS` are decimal strings on the Mac’s monotonic clock. Keep all digits. Host times are local to the boot session. Fields can be absent until known. Ignore additional keys when reading version 1.

| Event | Important fields |
|---|---|
| `opened` | `appVersion`, `build` when bundled, `os`, `profile`, `format`, `segmentMS`, `requestedLimitMS`, `requestedLeadInMS`, `bufferedMS`, `startMode`, `endCountdownSeconds`, `smartEndSeconds` (total gap limit including the countdown), `resumeOnPlayback`, `queueLimitBytes`, `diskReserveBytes`, `freeBytes` and `detectionRule`. A missing limit or countdown means it was off at the start. |
| `sample` | Approximately every second of connected input. `reading` holds the measurements below. `observationOverlapsStart` flags a window reaching before the start. `queueBytes`, `encodingParts`, `uncompressedThroughMS`, `verifiedMS`, `freeBytes`, `videoFrames`, `pcmFrames` and `clock` describe progress. `verifiedMS` is accumulated checked duration. |
| `blankHint` | `reason` is `noPicture`, `likelyBlank` or `possibleEnd`. `atMS` refers back to the estimated start of the idle run. Two warning levels may describe the same section. `uncertain` is true. |
| `blankCleared` | The first subsequent nonqualifying interval and its classification. The manifest’s `events` array merges successive warnings into review ranges. |
| `mark` and `markFrame` | Match by `markID`. The first is estimated. A later exact reference can still have `uncertain` set for a stale preview or incomplete picture. An unresolved mark remains approximate. |
| `control` | `reason` includes `endCountdownStarted`, `endCountdownReset`, `endCountdownCancelled` or `endCountdownFinished`. End watch can also log `possibleEnd`, `checkPlayback`, `inputCheckCleared` and changes to the timer. |
| `disconnected`, `resumeRefused`, `resumeRequested` and `usbGap` | Input interruption, settings check, request and measured gap once input returns. A resume request alone does not establish that playback returned. |
| `timing` | Track timing evidence in `reason` and a time or range. `clock` on samples and close reports `audioOffsetMS`, `largestOffsetMS`, `videoOffsetMS`, `videoSteps`, `batchedAudio` and optional `firstStepMS`. The original packets stay intact. |
| `partOpened`, `partClosed`, `partVerified` and `partFailed` | Part number, range, counts, `damagedFrames`, `indexSHA256` or `masterSHA256` as available. Check the part and recording manifests for error details. |
| `writerError`, `finishing` and `closed` | See `reason`, final counters and verification duration. The `closed` entry gives the largest queued payload in `queueBytes`. Older versions sampled it at progress updates and could miss a peak. A closed log may accompany an incomplete recording. Always check `Capture.json` and the report. |

### End watch

Read `control` events in order. When **No video** is selected before recording, a `videoLossAfterNs` event follows `opened` at zero. For example, `videoLossAfter600s` sets a ten-minute timer that ignores sound levels. Otherwise an initial `smartEndSeconds` uses the quiet rule. During recording, `smartEndAfterNs` selects the quiet rule, `videoLossAfterNs` selects video loss alone and `smartEndWatchOnly` disables automatic finish. N includes the countdown.

The timer starts over when the setting changes. Both rules require prior motion with sound and valid picture and audio delivery. The adapter’s blue pattern without PAL lock counts toward **No video**. For **Idle**, it also needs steady low sound on both channels.

The 10- and 20-minute **Idle** settings also recognize a switch from tape playback to near-black noise with PAL sync. Look for an uninterrupted run of audible, tape-flagged picture with recent motion, then a loss of the VCR flag. One mixed VCR reading can mark the switch. It contributes no time. Each following interval needs complete signal checks, steady PAL, no VCR flag, a dark picture with little detail and very quiet stereo. Both channels must have measured levels at or below −68 dBFS RMS and peaks at or below −48 dBFS. A rise of more than 3 dB above either channel’s lowest RMS ends the run. A failed check requires fresh playback. The two types of idle time never add together.

The `palIdleV1` warning and `reading.idleRunMS` are independent of these timers. Check `endCountdownFinished` and the saved recording’s `finishReason` to see why it ended. A long gap can precede another scene.

### Pauses, source and space

- A `control` event with `reason = manualPause` closes admission. A `resumeRequested` with `manualResume` records the request. Look for `control` with `manualJoin` at the first packet of the next section. Use its `atMS` or `Capture.json.manualJoinsMS` for a review marker. A pause followed by Stop has no join.
- `resumeRefused` with `reason = transportChanged` means the input changed during a resume check. No packet was admitted by that attempt. Match subsequent packets to a later `resumeRequested` before assessing the join.
- Recording times exclude a deliberate pause. `host_ns` in packet indexes retains the original clock. `pausedHostNS` is a cumulative decimal string for the excluded nanoseconds at log time, omitted when zero. Use the packet's `session_ms` for exact alignment, especially for events that refer back to an earlier frame. A USB or sleep interruption has a separate `disconnected` event and may have a measured `usbGap`. A return request can carry `inputRestored` or `playbackDetected`.
- `profile.captureDevice`, `usbID` and `usbRevision` are optional device name, hexadecimal vendor/product pair and revision. No serial number is recorded. An older recording or a source with no device metadata may omit all three.
- `diskReserveBytes` is the selected free-space floor. Samples can include `freeBytes`, extra `workingSpaceBytes` needed for finishing, `verifiedBytes` for checked parts and `measuredBytesPerMinute` normalized to a minute of verified media. These are bytes, independent of display units. Look for `control` with `storageLimitReached` for a protective stop. Verify the final manifest before treating the take as complete.
- `verifiedBytes` counts MKV files and part indexes. The `bytes` field of a segment in `Capture.json` describes its uncompressed input. Don’t add it to the checked total.
- Compare `closed.queueBytes` with `opened.queueLimitBytes`. Recording stops when the next packet won’t fit, so the peak can be below the limit. PAL video and stereo PCM arrive at about 20.9 MB/s. A gap in `loggedUTC` while `reading.endHostNS` advances regularly can indicate that the writer fell behind.

### Signal measurements

- `profile` identifies the input, picture settings and timing. Numeric `brightness`, `contrast`, `saturation` and `hue` and hexadecimal `htlHex` and `pllHex` are included when the device supplied them. `format` describes the nominal video and PCM layout. Field order is an assumption. Check each segment for tracks actually received. Listening in mono does not remove a channel from the masters.
- `format.ffv1Coder` is `range_tab` for extra lossless compression. Standard recordings use Rice coding and can omit the field. The same choice in `Capture.json` lets recovery rebuild a part with the right FFV1 header.
- `reading.intervalMS` covers one poll window. `polls`, `stablePAL`, `failedReads`, `vcr`/`vcrPolls` and `colour`/`colourPolls` count signal checks. The colour and VCR flags are hints. `classification` can be `movingWithAudio`, `tapeSignal`, `quietSource`, `idle` or `uncertain`. `tapeFlag` and `quietCamera` combine multiple measurements.
- `blankState` is `watching`, `idle`, `noPicture`, `likelyBlank` or `possibleEnd`. `idleRunMS` and `playbackSeen` can include monitoring before the file was opened. The `palIdleV1` rule requires two consecutive moving intervals with sound before suggesting an end. It requires the Elgato blue signature throughout the interval, no stable PAL checks, VCR flag in at least three quarters of its reads, normal delivery, no USB or field faults, both RMS levels at or below −48 dBFS and peaks no greater than −32 dBFS. The last eight levels must stay within 3 dB after flooring levels at −62. Quiet, locked pictures are preserved without this warning.
- `videoFrames`, `incompleteFrames`, `idleFrames` and `longestFrameMS` describe delivery. `meanLumaChange` and `spatialLumaDifference` sample motion and detail. `slantedFrames`/`analysedFrames` and `chromaRowDifference` help investigate horizontal instability. `lumaP01` and `lumaP99` are 8-bit luma percentiles. Divide `lowLimitSamples` (0–1) or `highLimitSamples` (254–255) by `lumaSamples` when positive. These are sampled levels. Inspect the scene before adjusting the next capture.
- `uniformDark` records whether every complete PAL frame passed the brightness and colour checks in both fields of the active picture. A single bright patch can set it to false even when the percentiles stay low. A missing value means the check was unavailable, including in older logs. This flag alone never authorizes a stop or a cut.
- `pcmFrames` counts stereo sample frames. `audioStatus` is a display description. `leftRMSDBFS`, `rightRMSDBFS`, `leftPeakDBFS` and `rightPeakDBFS` omit non-finite readings, including digital silence. Missing values are unknown or silent, never 0 dBFS. `leftFullScale` and `rightFullScale` count samples at either endpoint. White is left. Red is right.
- `videoUSBErrors` and `audioUSBErrors` combine packet and transfer errors. `shortFields` and `longFields` count atypical field runs. `transport` breaks down packets, bytes, errors, empty packets, discarded audio bytes, lines and runs for each field. `flags` can include `usbErrors`, `unstableSync`, `idleVideo`, `fullScale`, `missingPCM`, `lineShift`, `fieldLength`, `incompleteVideo`, `lowDelivery`, `highlightLimit` and `shadowLimit`. The last two flag at least 1% at the sampled limits.

## Integrity and privacy

No signal log is written during preview or while waiting to start. An optional lead-in keeps a limited number of readings in memory. Writing starts in the new recording folder. The app flushes at checkpoints and roughly every two seconds of advancing media time. At close it rereads the file and records its SHA-256 and counts in `Capture.json.captureLog`. A log failure is reported separately so the recorder can continue saving media when storage permits.

Recovery copies the original log if available and leaves the original unchanged. An unsealed source remains unsealed. A recovered folder can have different part numbers. Use the source indexes to verify original references. An older recording without a log retains its existing manifest and CSV files.

The log stays local. It contains measurements, identifiers, times, software information and disk statistics. It omits pictures, sound, tape titles and destination paths. The recording manifest, report, archive index and MP4 sidecar can contain private names or locations. Review files before sharing.
