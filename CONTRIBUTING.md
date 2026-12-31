# Contributing to Tape Shelf

A good pull request lets someone reproduce the problem and check the fix in a few minutes. For example, “Keep the selected chapter visible when resizing Archive” gives a reviewer a specific action and a result to look for.

## Start small

1. Check [open issues](https://github.com/Cederman/TapeShelf/issues) and [pull requests](https://github.com/Cederman/TapeShelf/pulls) for related work. Discuss new hardware, dependencies, storage formats or changes to recording defaults before building them. A small fix can go straight to a PR.
2. Branch from the latest `main`. Keep the fix, its tests and any instructions it changes together. Split out unrelated cleanup, formatting and refactors.
3. Reuse an existing control, parser or test fixture where possible. If a dependency is necessary, explain what it replaces, the cost to the app and how it’s licensed. Leave out switches and abstractions that have no current use.

Please submit only work you have the right to share under [GPL-2.0-or-later](LICENSE). Keep third-party notices and identify any other terms that apply. Follow the [name and logo policy](docs/BRANDING.md) when sharing independent builds. Issues and PRs are public. Use generated examples and remove paths, credentials and personal video from attachments.

## Build on a Mac

[Run the first tests](#run-the-first-tests) · [Find the code](docs/DEVELOPMENT.md#where-to-start) · [Agent instructions](AGENTS.md) · [Prepare a release](docs/RELEASING.md#prepare-a-candidate)

On an Apple silicon Mac running macOS 26 or later, check these two requirements in Terminal.

- Run `xcode-select --install` if you need the [Xcode Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools). Wait for installation to finish.
- Run `python3 --version` and check for **Python 3.11 or later**. You can [download Python for macOS](https://www.python.org/downloads/macos/) or run `brew install python` if you use Homebrew.

### Choose the source

**For a specific release**, download `TapeShelf-sources.tar.gz` from its [release assets](https://github.com/Cederman/TapeShelf/releases). This package includes the dependency sources so you can build offline. Extract it into a new folder.

```sh
mkdir TapeShelf-source && cd TapeShelf-source && tar -xzf ~/Downloads/TapeShelf-sources.tar.gz
```

**For the latest code**, clone the repository in Terminal. A Git checkout and GitHub’s automatic **Source code** downloads fetch dependencies on the first build.

```sh
git clone https://github.com/Cederman/TapeShelf.git
cd TapeShelf
```

### Build the app

In the folder containing `Makefile`, build the app and reveal it in Finder.

```sh
make personal-app && open -R "$(cat .build/prepared-path)"
```

The first build takes several minutes. It verifies the [pinned sources](Packaging/dependencies.py) against their checksums. It builds FFmpeg, FFprobe, x264 and libusb, signs the app locally and checks the bundle. It leaves any installed copy alone.

Launching the full app can claim a USB adapter and open your archive. For a test with generated media, use [Interface Lab](docs/DEVELOPMENT.md#rehearse-in-interface-lab). To install the app, wait for recording, verification, recovery and exports to finish. Quit Tape Shelf and copy the new app into Applications. See [the installation guide](README.md#install-on-a-mac) for first launch.

Keep the name **Tape Shelf.app** for [in-app updates](README.md#automatic-updates). If you want to keep building your own copy, choose **Not Now** at first launch and rebuild when you want to update.

### Run the first tests

Use the Mac and tool versions above. Work in a local checkout under your home folder. On macOS, a checkout in `/private/tmp` can appear as `/tmp` after path normalization. Archive skips size checks through symbolic links, so the preview test can fail there.

Install libusb for the tests and FFmpeg and FFprobe for media checks. With Homebrew, run these commands from the repository root.

```sh
brew install libusb python ffmpeg
make test
```

`make test` checks signal detection, parsing and timing with generated data. It works without a capture device, saved recordings or a release key. See [component notices](Packaging/Notices.md) for a compatible libusb replacement.

## Choose a check that can fail

For a bug, reproduce it on the base commit first. Add a regression test when practical. Run the same check after your change and report both results. Pick the rows that match your diff.

| Changed area | Start with | What to check |
| --- | --- | --- |
| Signal or timing | `make test` | Include the input pattern and expected timing. |
| Live sound or input changes | `make test-interface` | Check first audio, mute, output failure and reconnect. Verify audible output separately. |
| Video source menu, audio pairing and QuickTime recording | `make test-camera test-quit capture-prototype` | Use a logged-in Mac with at least 3 GB free. Check [generated movie readback and the separate preview app](docs/DEVELOPMENT.md#try-a-macos-video-input). |
| Capture session timestamps | `make test-source` | Check [field order, stereo, gaps, recovery and lossless export](docs/DEVELOPMENT.md#check-a-source-clock). Run `make test-source-soak` on a local disk with over 25 GB free for the two-hour check. |
| Layout or motion | `make test-interface test-motion` | Compare the affected screen at regular and large text sizes. Check keyboard focus and Reduce Motion where relevant. |
| Capture or reconnection | `make test-recorder test-reconnect test-capture-navigation` | Compare frame and audio counts. Check the log and what happens after a dropout. |
| Plan and storage | `make test-recorder test-interface` | Compare an example with a measured estimate. Check a disk that fits the estimate but falls short of the budget. Verify the low-space stop and the sizes of the checked files. |
| Recording drives and permanent trims | `make test-recorder test-editor test-permanent-trim` | Repeat the [recording checks](docs/DEVELOPMENT.md#capture-and-storage) and [trim checks](docs/DEVELOPMENT.md#rehearse-delete-excluded-parts) on APFS and a disposable exFAT volume. Check file collisions, retained samples and recovery after each move. |
| Lossless compression | `make test-compression test-recorder test-mkv` | Compare checked bytes and closing time for two one-minute runs. Check identical video and PCM hashes, then recovery and the exported MKV. |
| End watch | `make test-recorder test-preview test-interface` | Send a sound peak during continuous decoder blue. Check both timers, picture return, Keep Recording, the finish reason and the next take. |
| Recording summary | `make test-interface test-preview test-quit test-replay` | Finish a generated take, disconnect USB and reopen the same test shelf. Check the duration, warning and selected clip. Repeat with failed checks and a different recording ID. |
| Capture logs | `make test-preview test-log-reader test-log-duration` | Check the generated recording log, frame references and three hours of simulated readings. |
| Sound timing | `make test-airplay-audio` | Compare generated audio at 44.1 and 48 kHz and check five live delays and the sound across Archive AirPlay joins. |
| Replay during recording | `make test-replay` | Check scrubs, marks, stills, pause and resume, TV handoff, a stalled TV encoder, reconnecting AirPlay, final file counts and playback yielding to recording. |
| AirPlay | `make test-airplay test-airplay-player test-combined` | Check loopback playback, delay changes, TV shutdown under load and recording counts. Measure TV latency separately. |
| Scene detection while recording | `make test-live-chapters test-review-export` | Compare identical real-time input with Vision off and on. Check frame counts and decoded hashes, automatic starts against Find Scenes, and the fallback if the scan stalls. |
| Chapters and timeline flags | `make test-recorder test-review-export test-interface` | Check the opening, detected and possible starts, playhead picture and saved edits. Rescan across a dropout and check that Smart Trim stays unchanged. Use `make test-mkv` for embedded chapters. |
| Review or export | `make test-editor test-preview test-review-export test-long-review` | [Rehearse the editor](docs/DEVELOPMENT.md#playable-archive). Play and scrub before export. Check cut boundaries, restored drafts and the original media inventory. |
| Recording folders or Finder | `make test-projects test-recorder test-reconnect` | Check one Archive entry after a move, explicit relinking for copies, missing media, project saves and recovery. |
| Consolidate Recording | `make test-consolidation test-source test-editor test-permanent-trim` | Check [one editable MKV](docs/DEVELOPMENT.md#consolidate-a-recording), exact original bytes, recovery, Undo and chapter updates. |
| Lossless MKV | `make test-mkv test-projects` | Check the chapter structure, PNGs, packet times, decoded picture and sound, cancellation and replacement. Check seeking in two players separately. |
| Navigation and UI load | `make test-navigation test-ui-load` | Check movement between pages and recording while the interface is busy. |
| Performance | `make test-responsiveness` | Use the same Mac, window size and fixture. Report median and p95 before and after. |
| Bundled dependencies | `make test-release-media personal-app` | Use the pinned helpers for synthetic preview, lossless MKV, MP4 and AirPlay. Check the app’s notices and library paths. |
| Installation or updates | `make test-updates test-install test-publisher test-quit` | Check cancellation during capture, verification, save failure, retry and restart. The last test needs a logged-in Mac session. |
| Documentation | `make test-docs` | Check the commands and control names against the app. Say which instructions you followed. |

Use a logged-in Mac for AppKit and media tests. Run related targets in one `make` invocation without `-j` so they can share generated files. For real-time tests with generated video, use `make test-timer` for 12 seconds or `make test-endurance` for two minutes. For longer reconnect tests, `make test-reconnect-soak` needs more than 15 GB free. See [local fixtures](docs/DEVELOPMENT.md#local-fixtures) before using any tests that read past captures.

### Show the same scene twice

For a visual change, attach **Before** and **After** to the PR. Match the window size, content, scroll position and selection. Describe the visible difference in a sentence. For motion, include a short clip and say how the same action works with Reduce Motion. Use synthetic media.

For example, run this once on the base revision and once on your branch in separate checkouts.

```sh
TAPESHELF_SNAPSHOTS=ui-review-regular,ui-review-large make test-interface
```

Compare `.build/current-ui/ui-review-regular.png` across the two checkouts. Then compare `ui-review-large.png`, which uses larger text and increased contrast. Check modification times. Older renders may still be in the folder.

Use the [snapshot list](docs/DEVELOPMENT.md#snapshot-names) for other screens. Attach relevant synthetic evidence to the PR and leave it out of Git.

### Say what you tested

Separate simulated results from hardware observations. A successful synthetic run can verify gap handling. It can’t establish that a new USB adapter works. For hardware tests, give the player, adapter ID, input, video standard, duration and steps. For a test you couldn’t run, explain why and give the reviewer the next check.

## Open the PR

Target `main`. Use a title that states the outcome, then fill in the [PR template](.github/pull_request_template.md). When using a CLI, supply the completed template as the PR body. For example, run `gh pr create --draft --base main --title "Keep the selected chapter visible on resize" --body-file .build/pr.md` after writing the description locally. Remove unused prompts. Link an issue when there is one.

Here’s an example of a useful validation note for a change with no visible UI difference.

> On macOS 26, Update & Reopen stalled while saving a 125-tape test archive. The old quit path timed out after 12 seconds. With the fix, `make test-quit` passed, and the saved archive matched all 125 entries. A second Mac still needs a check.

If you use an agent, read the whole diff, remove unrelated edits and be ready to explain each change. State what the agent did and what you checked yourself. Before requesting review, run `git diff --check origin/main...HEAD` and inspect `git diff origin/main...HEAD`. Keep the PR in draft if a check essential to the claim is still missing.
