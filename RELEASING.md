# Releasing Tape Shelf

[Install a release](README.md#install-on-a-mac) · [Component notices](Packaging/Notices.md) · [Published versions](https://github.com/Cederman/TapeShelf/releases)

## Choose the right build

| Command | Result |
| --- | --- |
| `make personal-app` | A local build for development. Read `.build/prepared-path` for its location. No publisher key or GitHub account is needed. |
| `make prepare-release` | A signed candidate in `.build/candidates/v<version>-<commit>/`. It stays on this Mac. The command creates no tag, draft or push. |
| `make release` | A fresh build, a push of the reviewed commit to `main`, then a GitHub draft, upload checks and publication. Requires the public repository and its owner. |

None of these commands installs an app, changes repository visibility or opens a capture device. Never replace a running installation. Wait until recording, verification, recovery and exports have finished before quitting or installing.

## Prepare a candidate

Use an Apple silicon Mac running macOS 26 or later with the Xcode command line tools, Python 3.11 or later and libusb for the [test suite](CONTRIBUTING.md#build-on-a-mac). Release builds also need the existing Ed25519 publisher key. Only the publisher needs GitHub CLI to publish. Keep the private key and its encrypted backup outside the checkout. The app carries the [public verification key](Diagnostics/Info.plist). Losing the private key without a backup would require a separately trusted reinstall.

1. For a new version, run `make version VERSION=1.1`, substituting the next version. The build number must always increase, including a release that reverts a change. The public series starts at 1.0, build 35.
2. Update [the release notes](RELEASE-NOTES.md) and their tagged installer, installation and source links. Keep the README download on `releases/latest/download/TapeShelf.dmg`.
3. Review the code, build scripts and dependency changes. Check the [license](LICENSE), [name and logo policy](BRANDING.md), [artwork](Artwork/README.md) and [notices](Packaging/Notices.md). Preserve upstream notices and the matching sources for every shipped binary.
4. Run `make test test-publisher test-updates test-install test-quit` and the [checks for the changed areas](CONTRIBUTING.md#choose-a-check-that-can-fail). Use `make test-release-media` to test the packaged encoders with generated video. Use a disposable catalog for any restart or recovery test.
5. Review the full staged diff, run `git diff --cached --check` and commit on `main`. Confirm `git status --short` is empty. Check both origin URLs against `https://github.com/Cederman/TapeShelf.git`.
6. Run `make prepare-release`. Keep the candidate private until release approval. A second preparation of the same commit refuses to overwrite the previous candidate.

The publisher rebuilds the helpers from verified sources and checks the app signature, embedded tools and minimum macOS. It extracts the ZIP and compares the files with the staged bundle. It mounts the disk image without opening Finder and checks the app, Applications link, artwork and layout. The update rehearsal verifies the signed candidate and tests a corrupt download, replacement and rollback on a temporary app.

For a separate check, run the following from the checkout, substituting the version if necessary.

```sh
commit=$(git rev-parse HEAD)
candidate=".build/candidates/v1.0-$commit"
(cd "$candidate" && shasum -a 256 -c SHA256SUMS.txt)
.build/update-tests --verify-candidate "$candidate" "$commit"
```

Extract the source download into a new directory and run `make personal-app` there. It should build using only the supplied dependency archives and local tools. Compare the app version and helper configuration. A build from a source download carries a local build label and no repository history.

## Before the first public release

- Review Git history, commit identities, branches, issues, pull requests, uploaded files, logs and any automation that would become public. Remove private media and credentials from the proposed publication. Review repository access separately.
- Keep prior private releases, sources and Git refs in a verified private archive. Retain the ability to supply corresponding source to earlier recipients. Never push archived tags or private branches. Removing a tag leaves its commits in history.
- Review distribution rights, any codec patent questions in the intended markets and the app’s name and logo. The current build is ad hoc signed. It has no Developer ID signature or Apple notarization. Describe that clearly and test a downloaded copy on a separate Mac before broad distribution.
- Arrange a one-time disk image install for anyone using a private 0.x build. Those builds expect a private repository. From 1.0 onward the app checks public releases anonymously.
- Obtain separate approval for repository visibility and publication. The 1.0 publisher expects an empty release and tag list. Keep the website in its own repository.

## Publish and verify

After publication is approved, sign in to GitHub CLI as the owner of `Cederman/TapeShelf`. Verify the repository is public, the checkout is clean and the reviewed commit is still current. Run `make release` once. It rebuilds and tests, then checks the remote commit, draft and five asset digests before promoting the draft. The publication build can have different hashes from a rehearsal. Use the hashes from the published build.

| File | Purpose |
| --- | --- |
| `TapeShelf.dmg` | First installation or a manual upgrade. |
| `TapeShelf-macOS-arm64.zip` | In-app updates. |
| `TapeShelf-update.json` | Signed version, build, minimum macOS, commit, ZIP size and SHA-256. |
| `TapeShelf-sources.tar.gz` | The reviewed tree, build scripts and matching FFmpeg, x264, libusb and pkgconf source archives. |
| `SHA256SUMS.txt` | SHA-256 checksums for the other four files. |

If publication stops, inspect the remote commit, tag, draft and assets before retrying. Never promote an unverified draft, overwrite a published file or reuse a tag.

Confirm the latest release points to the reviewed commit. Download all five assets without signing in. Check their SHA-256 values against the publisher’s results, inspect the DMG in Finder on a test Mac and verify the source download. Share the installer checksum through a separate trusted channel.

Run `.build/update-tests --verify-release "$(cat .build/release-path)"` from the publishing checkout to rehearse an anonymous update on a disposable older app. Check a real upgrade and restart separately on an idle test Mac. A push alone doesn’t trigger an update.
