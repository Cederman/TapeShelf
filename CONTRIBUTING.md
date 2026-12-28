# Contributing to Tape Shelf

A good pull request lets someone reproduce the problem and check the fix in a few minutes. For example, “Keep the selected chapter visible when resizing Archive” gives a reviewer a specific action and a result to look for.

## Start small

1. Check [open issues](https://github.com/Cederman/TapeShelf/issues) and [pull requests](https://github.com/Cederman/TapeShelf/pulls) for related work. Discuss new hardware, dependencies, storage formats or changes to recording defaults before building them. A small fix can go straight to a PR.
2. Branch from the latest `main`. Keep the fix, its tests and any instructions it changes together. Split out unrelated cleanup, formatting and refactors.
3. Reuse an existing control, parser or test fixture where possible. If a dependency is necessary, explain what it replaces, the cost to the app and how it’s licensed. Leave out switches and abstractions that have no current use.

Please submit only work you have the right to share under [GPL-2.0-or-later](LICENSE). Keep third-party notices and identify any other terms that apply. Follow the [name and logo policy](BRANDING.md) when sharing independent builds. Issues and PRs are public. Use generated examples and remove paths, credentials and personal video from attachments.

## Build on a Mac

Use an Apple silicon Mac with macOS 26 or later, the Xcode command line tools, Python 3.11 or later and libusb. The media tests also need FFmpeg and FFprobe. With Homebrew installed, start here.

```sh
brew install libusb python ffmpeg
make test
```

`make test` checks signal detection, parsing and timing with generated data. It works without a capture device, saved recordings or a release key. See [the engineering guide](DEVELOPMENT.md) for a map of the code and a way to try the interface with a sample archive.

To build the full app, run these commands separately.

```sh
make personal-app
cat .build/prepared-path
```

The first build from Git downloads the [pinned sources](Packaging/dependencies.py) and checks their SHA-256 digests. The release asset `TapeShelf-sources.tar.gz` already contains them. Extract it into an empty folder to build offline. The automatic GitHub source snapshots need the same downloads as a Git checkout.

`make personal-app` builds FFmpeg, FFprobe, x264 and libusb for Apple silicon, then stages an app without replacing the installed copy. Allow several minutes for the first build. See [component notices](Packaging/Notices.md) for a compatible libusb replacement. Launching the full app can claim a USB adapter and open your archive. Use Interface Lab for UI work.

## Choose a check that can fail

For a bug, reproduce it on the base commit first. Add a regression test when practical. Run the same check after your change and report both results. Pick the rows that match your diff.

| Changed area | Start with | What to check |
| --- | --- | --- |
| Signal or timing | `make test` | Include the input pattern and expected timing. |
| Live sound or input changes | `make test-interface` | Check first audio, mute, output failure and reconnect. Verify audible output separately. |
| Video source menu, audio pairing and QuickTime recording | `make test-camera test-quit capture-prototype` | Use a logged-in Mac with at least 3 GB free. Check [generated movie readback and the separate preview app](DEVELOPMENT.md#try-a-macos-video-input). |
| Capture session timestamps | `make test-source` | Check [field order, stereo, gaps, recovery and lossless export](DEVELOPMENT.md#check-a-source-clock). Run `make test-source-soak` on a local disk with over 25 GB free for the two-hour check. |
| Layout or motion | `make test-interface test-motion` | Compare the affected screen at regular and large text sizes. Check keyboard focus and Reduce Motion where relevant. |
| Capture or reconnection | `make test-recorder test-reconnect test-capture-navigation` | Compare frame and audio counts. Check the log and what happens after a dropout. |
| Plan and storage | `make test-recorder test-interface` | Compare an example with a measured estimate. Check a disk that fits the estimate but falls short of the budget. Verify the low-space stop and the sizes of the checked files. |
| Lossless compression | `make test-compression test-recorder test-mkv` | Compare checked bytes and closing time for two one-minute runs. Check identical video and PCM hashes, then recovery and the exported MKV. |
| End watch | `make test-recorder test-preview test-interface` | Send a sound peak during continuous decoder blue. Check both timers, picture return, Keep Recording, the finish reason and the next take. |
| Recording summary | `make test-interface test-preview test-quit test-replay` | Finish a generated take, disconnect USB and reopen the same test shelf. Check the duration, warning and selected clip. Repeat with failed checks and a different recording ID. |
| Capture logs | `make test-preview test-log-reader test-log-duration` | Check the generated recording log, frame references and three hours of simulated readings. |
| Sound timing | `make test-airplay-audio` | Compare generated audio at 44.1 and 48 kHz and check five live delays and the sound across Archive AirPlay joins. |
| Replay during recording | `make test-replay` | Check scrubs, marks, stills, pause and resume, TV handoff, a stalled TV encoder, reconnecting AirPlay, final file counts and playback yielding to recording. |
| AirPlay | `make test-airplay test-airplay-player test-combined` | Check loopback playback, delay changes, TV shutdown under load and recording counts. Measure TV latency separately. |
| Review or export | `make test-preview test-review-export test-long-review` | Play and scrub before export. Check cut boundaries, restored drafts and the original media inventory. |
| Recording folders or Finder | `make test-projects test-recorder test-reconnect` | Check one Archive entry after a move, explicit relinking for copies, missing media, project saves and recovery. |
| Lossless MKV | `make test-mkv test-projects` | Check the chapter structure, PNGs, packet times, decoded picture and sound, cancellation and replacement. Check seeking in two players separately. |
| Performance | `make test-responsiveness` | Use the same Mac, window size and fixture. Report median and p95 before and after. |
| Bundled dependencies | `make test-release-media personal-app` | Use the pinned helpers for synthetic preview, lossless MKV, MP4 and AirPlay. Check the app’s notices and library paths. |
| Installation or updates | `make test-updates test-install test-publisher test-quit` | Check cancellation during capture, verification, save failure, retry and restart. The last test needs a logged-in Mac session. |
| Documentation | Check links, commands and control names against the app. | Say which instructions you followed. |

Use a logged-in Mac for AppKit and media tests. Run related targets in one `make` invocation without `-j` so they can share generated files. For longer reconnect tests, `make test-reconnect-soak` needs more than 15 GB free. See [local fixtures](DEVELOPMENT.md#local-fixtures) before using any tests that read past captures.

### Show the same scene twice

For a visual change, attach **Before** and **After** to the PR. Match the window size, content, scroll position and selection. Describe the visible difference in a sentence. For motion, include a short clip and say how the same action works with Reduce Motion. Use synthetic media.

For example, run this once on the base revision and once on your branch in separate checkouts.

```sh
TAPESHELF_SNAPSHOTS=ui-review-regular,ui-review-large make test-interface
```

Compare `.build/current-ui/ui-review-regular.png` across the two checkouts. Then compare `ui-review-large.png`, which uses larger text and increased contrast. Check modification times. Older renders may still be in the folder.

| What to inspect | Set `TAPESHELF_SNAPSHOTS` to |
| --- | --- |
| File size, disk budget and measured totals | `ui-plan,ui-plan-short,ui-plan-history,ui-plan-extra,ui-plan-extra-large,ui-plan-details,ui-plan-details-large,ui-disk-details,ui-disk-details-large,ui-disk-checked` |
| Sound during video loss | `ui-plan-video-normal,ui-plan-video,ui-watch-sound,ui-watch-sound-large,ui-watch-video,ui-watch-video-large,ui-stop-video,ui-video-finished` |
| Record page in Guide | `ui-guide-Record,ui-guide-record-full,ui-guide-record-large` |
| Recording finished | `ui-finished-manual,ui-finished-disconnected,ui-finished-small,ui-finished-full,ui-finished-guide,ui-finished-sidebar` |
| Video sources | `ui-inputs-missing,ui-inputs-missing-small,ui-camera-choose,ui-camera-choose-large,ui-camera-wait,ui-camera-wait-small,ui-camera-pal,ui-camera-pal-small,ui-camera-live,ui-camera-live-small,ui-camera-missing,ui-camera-denied,ui-camera-muted,ui-camera-unsupported,ui-camera-details` |
| Frame rate and export limits in Archive | `ui-review-regular,ui-source-review,ui-review-large,ui-source-review-large,ui-source-trim,ui-source-trim-large,ui-chapter-dialog,ui-source-chapter-dialog,ui-source-chapter-dialog-large` |
| Missing recording folders and the last known location | `ui-folders,ui-folders-Shelf,ui-folders-Sleeves,ui-folders-Catalog,ui-folder-detail,ui-folder-detail-large` |
| Chapter titles and the detected count | `ui-chapters,ui-chapters-large,ui-chapter-detected-large,ui-chapter-medium,ui-chapter-long-large` |
| A saved MKV, changed chapters or a missing original | `ui-chapter-mkv,ui-chapter-stale,ui-chapter-missing` |
| The three export passes and the TV at different widths | `ui-tv-1,ui-tv-2,ui-tv-3,ui-tv-detail,ui-tv-tall,ui-tv-wide` |
| Export, cancellation and return | `ui-flow-writing,ui-flow-checking,ui-flow-ready,ui-flow-mp4,ui-flow-cancelled,ui-flow-failed` and their `-small` variants |
| Cassette and top bar | `ui-reels-start,ui-reels-half,ui-reels-full,ui-reels-return,ui-reels-park,ui-pass-line` |
| Saved files from `make test-preview` | `archive-exported-real,archive-exported-real-small,archive-exported-mkv` |
| Power, progress and cancellation on the TV | `ui-tube-off,ui-tube-warm,ui-tube-first,ui-tube-stalled,ui-tube-cancel,ui-tube-published,ui-tube-line,ui-tube-spot,ui-tube-tail,ui-tube-end` |

See [the review fixtures](Tests/ReviewDeskTests.swift). For other screens, find the relevant `as:` name in [the interface tests](Tests/InterfaceTests.swift) and add the `ui-` prefix. The motion test writes `.build/Viewfinder-Motion.mp4`. Attach the relevant synthetic evidence to the PR and leave it out of Git.

### Say what you tested

Separate simulated results from hardware observations. A successful synthetic run can verify gap handling. It can’t establish that a new USB adapter works. For hardware tests, give the player, adapter ID, input, video standard, duration and steps. For a test you couldn’t run, explain why and give the reviewer the next check.

## Open the PR

Target `main`. Use a title that states the outcome, then fill in the [PR template](.github/pull_request_template.md). When using a CLI, supply the completed template as the PR body. For example, run `gh pr create --draft --base main --title "Keep the selected chapter visible on resize" --body-file .build/pr.md` after writing the description locally. Remove unused prompts. Link an issue when there is one.

Here’s an example of a useful validation note for a change with no visible UI difference.

> On macOS 26, Update & Reopen stalled while saving a 125-tape test archive. The old quit path timed out after 12 seconds. With the fix, `make test-quit` finished all four cases, and the saved archive matched all 125 entries. A second Mac still needs a check.

If you use an agent, read the whole diff, remove unrelated edits and be ready to explain each change. State what the agent did and what you checked yourself. Before requesting review, run `git diff --check origin/main...HEAD` and inspect `git diff origin/main...HEAD`. Keep the PR in draft if a check essential to the claim is still missing.
