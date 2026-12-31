# Releasing Tape Shelf

[Install a release](../README.md#install-on-a-mac) · [Component notices](../Packaging/Notices.md) · [Published versions](https://github.com/Cederman/TapeShelf/releases)

## Choose the right build

| Command | Result |
| --- | --- |
| `make personal-app` | A local build for development. Read `.build/prepared-path` for its location. No publisher key or GitHub account is needed. |
| `make release-pr` | Commits the staged changes, pushes the release branch and opens a pull request or reuses the existing one. |
| `make prepare-release` | A signed candidate in `.build/candidates/v<version>-<commit>/`. It stays on this Mac. The command creates no tag, draft or push. |
| `make release` | Checks the merged pull request and rebuilds from that commit. Creates a GitHub draft, checks the uploads and publishes. Requires the public repository and its owner. |

None of these commands installs an app, changes repository visibility or opens a capture device. Never replace a running installation. Wait until recording, verification, recovery and exports have finished before quitting or installing.

Tape Shelf uses ad hoc code signing. Building and releasing the app requires no Apple developer account, Developer ID certificate or notarization. The publisher signs the update manifest separately with the project’s Ed25519 key. Keep the [first-launch instructions](../README.md#if-macos-cant-verify-the-developer) visible to anyone installing a download.

## Install a development build

Only do this when a personal installation is requested. For the public disk image, follow [Install on a Mac](../README.md#install-on-a-mac).

1. Run `make personal-app` from the repository root. Read `.build/prepared-path`. The publisher uses a different path, `.build/release-path`.
2. Run `python3 -B Packaging/install-mac.py --check`. This validates the staged app and destination. Check separately that recording, verification, recovery and exports have finished. Quit Tape Shelf normally.
3. Run `make install-personal`. Check the installed version in `~/Applications/Tape Shelf.app` and the app-only backup in `Releases/`. If the backup fails, inspect the installed copy first. The swap may already have succeeded.

## Prepare a candidate

Use an Apple silicon Mac running macOS 26 or later with the Xcode command line tools, Python 3.11 or later and libusb for the [test suite](../CONTRIBUTING.md#build-on-a-mac). Release builds also need the existing Ed25519 publisher key. Only the publisher needs GitHub CLI to publish. Keep the private key and its encrypted backup outside the checkout. The app carries the [public verification key](../Diagnostics/Info.plist). Losing the private key without a backup would require a separately trusted reinstall.

1. Start from the latest public `main`. Set `next` to the new version without the leading `v`. Run `git switch -c "release/v$next" main`, then `make version VERSION="$next"` once. The build number must always increase, including a release that reverts a change. The first public release was 1.0, build 35.
2. Update [the release notes](RELEASE-NOTES.md) and their tagged installer, installation and source links. Keep the README download on `releases/latest/download/TapeShelf.dmg`.
3. Review the code, build scripts and dependency changes. Check the [license](../LICENSE), [name and logo policy](BRANDING.md), [artwork](../Artwork/README.md) and [notices](../Packaging/Notices.md). Preserve upstream notices and the matching sources for every shipped binary.
4. Run `make test test-docs test-publisher test-updates test-install test-quit` and the [checks for the changed areas](../CONTRIBUTING.md#choose-a-check-that-can-fail). Use `make test-release-media` to test the packaged encoders with generated video. Use a disposable catalog for any restart or recovery test.
5. Stage the reviewed files by name, including new sources and tests. Check `git status --short`, `git log origin/main..HEAD` and `git diff --cached origin/main`. Run `git diff --cached --check origin/main`. Check both origin URLs against `https://github.com/Cederman/TapeShelf.git`.

## Open and merge the release pull request

After approval to push and open a pull request, sign in to GitHub CLI as the owner. Fill in the [PR template](../.github/pull_request_template.md) in `.build/pr-v${next}.md`, using the version you set above. Remove the template comments and check the description for private details.

Run `make release-pr` on the release branch. It stops if you have unstaged changes or untracked files, or if you staged an ignored file. It commits the staged changes and pushes only the versioned branch. A retry reuses the open pull request. Stage any follow-up edits and run it again. Update the description on GitHub if the scope changes.

Review the PR files and checks. Record the branch’s commit with `git rev-parse HEAD` and its file tree with `git rev-parse 'HEAD^{tree}'`. Merge the exact head you checked. Switch to `main` and run `git pull --ff-only --no-tags origin main`. Confirm that `HEAD` is the merge commit, its tree matches the reviewed tree and `git status --short` is empty.

## Build from the merged commit

Run `make prepare-release` on clean `main` to rehearse the release locally. Keep the candidate private until release approval. A second preparation of the same commit refuses to overwrite the previous candidate.

The publisher rebuilds the helpers from verified sources and checks the app signature, embedded tools and minimum macOS. It extracts the ZIP and compares the files with the staged bundle. It mounts the disk image without opening Finder and checks the app, Applications link, artwork and layout. The update rehearsal verifies the signed candidate and tests a corrupt download, replacement and rollback on a temporary app.

For a separate check, run these commands from the checkout.

```sh
commit=$(git rev-parse HEAD)
version=$(plutil -extract CFBundleShortVersionString raw Diagnostics/Info.plist)
candidate=".build/candidates/v$version-$commit"
(cd "$candidate" && shasum -a 256 -c SHA256SUMS.txt)
.build/update-tests --verify-candidate "$candidate" "$commit"
```

Extract the source download into a new directory and run `make personal-app` there. It should build using only the supplied dependency archives and local tools. Compare the app version and helper configuration. A build from a source download carries a local build label and no repository history.

## Protect the public history

Check that the tag and release are new, including drafts. Only the first public release (1.0) required an empty tag and release history. Preserve earlier public releases. Keep retired tags, private branches and the separate website out of release pushes.

Before any visibility change, obtain separate approval and check history, author details, branches, issues, pull requests, uploads, logs, automation and access for private material. Removing a tag leaves its commits in history. Review distribution rights, any codec patent questions in the intended markets and the app’s name and logo.

## Publish and verify

After publication is approved, sign in to GitHub CLI as the owner of `Cederman/TapeShelf`. Verify the repository is public, the checkout is clean and the reviewed commit is still current. Run `make release` once. Before and after the build, it checks that local and remote `main` match the merge commit and that the files match the release pull request. It checks the draft and all five asset digests before publishing. The publication build can have different hashes from a rehearsal. Use the hashes from the published build.

| File | Purpose |
| --- | --- |
| `TapeShelf.dmg` | First installation or a manual upgrade. |
| `TapeShelf-macOS-arm64.zip` | In-app updates. |
| `TapeShelf-update.json` | Signed version, build, minimum macOS, commit, ZIP size and SHA-256. |
| `TapeShelf-sources.tar.gz` | The reviewed tree, build scripts and matching FFmpeg, x264, libusb and pkgconf source archives. |
| `SHA256SUMS.txt` | SHA-256 checksums for the other four files. |

If publication stops, inspect the remote commit, tag, draft and assets before retrying. Never promote an unverified draft, overwrite a published file or reuse a tag.

Confirm the latest release points to the reviewed commit. Download all five assets without signing in. Check their SHA-256 values against the publisher’s results, inspect the DMG in Finder on a test Mac and verify the source download. Share the installer checksum through a separate trusted channel.

Run `.build/update-tests --verify-release "$(cat .build/release-path)"` from the publishing checkout to rehearse an anonymous update on a disposable older app. Test [first installation](../README.md#install-on-a-mac) on a separate Mac. Check a real upgrade and restart separately on an idle test Mac. A push alone doesn’t trigger an update.
