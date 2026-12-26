# Private releases

[Install a release](README.md#install-on-a-mac) · [Manage access](https://github.com/Cederman/TapeShelf/settings/access) · [Published versions](https://github.com/Cederman/TapeShelf/releases)

## On the publisher’s Mac

Build releases on the Apple silicon Mac that holds the release key. You’ll need macOS 26, the Xcode command line tools, Python 3.11 or later, GitHub CLI and libusb 1.0.30. With Homebrew installed, run the commands below. Skip the login if you’re already signed in as Cederman.

```sh
brew install gh libusb python
gh auth login --hostname github.com --web
make personal-app
```

The build checks the downloads for FFmpeg, FFprobe and GitHub CLI, then bundles them with the USB library. It verifies macOS compatibility and code signatures without opening a capture device. The path to the finished app is in `.build/prepared-path`. To use that copy locally, quit Tape Shelf and run `make install-personal`.

The disk image builder downloads two Python packages, `ds_store` and `mac_alias`. It checks both against pinned SHA-256 digests and keeps them in the build cache. Neither package ships in Tape Shelf.

### Compare a local build with GitHub

Choose **Tape Shelf → Check for Updates…**. The app compares the installed build with the signed release on GitHub. A higher local build number shows **Local build ahead**. When the numbers match, the same badge appears for local changes on the release commit or for a later commit that includes it.

`make personal-app` records the source commit, whether the app files have local changes and up to 128 recent ancestors. A source archive without Git history can only report the build number. If the app can’t establish which commit came first, it won’t claim to be ahead. Published apps carry only the reviewed commit and a release flag. The app never sends local history to GitHub.

## Publish the next version

1. Choose a version higher than the current one and run `make version VERSION=0.23`, replacing `0.23` with your version. The command also increments the build number.
2. Update [the release notes](RELEASE-NOTES.md), including the version in the download and installation links. Test the changes on synthetic input or a disposable tape. Run `make test-quit` for changes to installation or quitting. It exercises the real update sheet with a temporary archive.
3. Review the diff, including the build and publishing scripts. Keep recordings, local validation files and keys out of the commit. Commit the changes on `main` and check that `git status --short` prints nothing.
4. Run `make release`. It checks the private repository and your key, runs the installer and update tests, then builds and signs the release. It mounts the disk image to check the app, the Applications link and the Finder layout. It then pushes the reviewed commit, uploads a draft and checks all five files against local SHA-256 checksums before publishing.
5. Open [the latest release](https://github.com/Cederman/TapeShelf/releases/latest) and download `TapeShelf.dmg`. Check both labels in Finder, then eject the disk. Use **Tape Shelf → Check for Updates…** on an earlier installation to check the signed upgrade.

Share the DMG checksum printed by `make release` with first-time users through a separate channel. GitHub collaborators have write access. After installation, Tape Shelf verifies the signed release details against the public key in the app, then checks the exact ZIP before replacing anything.

If publication stops at the draft stage, inspect the draft on GitHub and resolve the problem before retrying. The command refuses to overwrite an existing version. Never publish an unverified draft by hand.

### What gets uploaded

| File | Purpose |
| --- | --- |
| `TapeShelf.dmg` | The only file you need for a first install. Drag Tape Shelf onto Applications. |
| `TapeShelf-macOS-arm64.zip` | Tape Shelf downloads this copy for in-app updates. |
| `TapeShelf-update.json` | Signed version, build, minimum macOS, commit, file size and ZIP checksum. |
| `TapeShelf-sources.tar.gz` | The reviewed source tree with matching FFmpeg and libusb source archives. |
| `SHA256SUMS.txt` | Checksums for the other four files. |

## Keep the key safe

The private Ed25519 key is in `~/Library/Application Support/Tape Shelf Publisher/release-ed25519.key` on the publishing Mac. Keep an encrypted backup separate from the repository. No other Mac needs it to install an update. The public verification key is in [Info.plist](Diagnostics/Info.plist).

If the key is lost, restore it from that backup. Creating a replacement key would require a separately trusted reinstall. Don't reuse a version number, force a tag or overwrite a published archive. Ship a higher build to roll back a change.

## Scope

This is a private, ad hoc signed build. Apple has not notarized it. See [component notices and sources](Packaging/Notices.md). Both the publisher and the updater check that `Cederman/TapeShelf` is private. Before making the repository public, ship an update that supports public downloads without signing in. Test the transition on an installed copy and review licenses, distribution signing and notarization.
