# Private releases

[Install a release](README.md#install-on-a-mac) · [Manage access](https://github.com/Cederman/TapeShelf/settings/access) · [Published versions](https://github.com/Cederman/TapeShelf/releases)

## On the publisher’s Mac

Build releases on the Apple silicon Mac that holds the release key. You’ll need macOS 26, the Xcode command line tools, Python 3.9 or later, GitHub CLI and libusb 1.0.30. With Homebrew installed, run the commands below. Skip the login if you’re already signed in as Cederman.

```sh
brew install gh libusb
gh auth login --hostname github.com --web
make personal-app
```

The build checks the downloads for FFmpeg, FFprobe and GitHub CLI, then bundles them with the USB library. It verifies macOS compatibility and code signatures without opening a capture device. The path to the finished app is in `.build/prepared-path`. To use that copy locally, quit Tape Shelf and run `make install-personal`.

## Publish the next version

1. Run `make version VERSION=0.22` for the release after 0.21. Pick a higher number for each new release. This also increments the build number.
2. Update [the release notes](RELEASE-NOTES.md), including the version in the download and installation links. Test the changes on synthetic input or a disposable tape.
3. Review the diff, including the build and publishing scripts. Keep recordings, local validation files and keys out of the commit. Commit the changes on `main` and check that `git status --short` prints nothing.
4. Run `make release`. It checks the private repository and your key, runs the installer and update tests, then builds and signs the release. It pushes the reviewed commit and uploads a draft. It compares all four uploads against local SHA-256 checksums before publishing.
5. Open [the latest release](https://github.com/Cederman/TapeShelf/releases/latest) and check the version. An invited Mac can choose **Tape Shelf → Check for Updates…** immediately.

Send the ZIP checksum printed by `make release` to anyone installing for the first time through a separate channel. GitHub collaborators have write access. After installation, Tape Shelf verifies the signed release details against the public key in the app, then checks the exact ZIP before replacing anything.

If publication stops at the draft stage, inspect the draft on GitHub and resolve the problem before retrying. The command refuses to overwrite an existing version. Never publish an unverified draft by hand.

### What gets uploaded

| File | Purpose |
| --- | --- |
| `TapeShelf-macOS-arm64.zip` | The only download needed to install Tape Shelf. |
| `TapeShelf-update.json` | Signed version, build, minimum macOS, commit, file size and ZIP checksum. |
| `TapeShelf-sources.tar.gz` | The reviewed source tree with matching FFmpeg and libusb source archives. |
| `SHA256SUMS.txt` | Checksums for the other three files. |

## Keep the key safe

The private Ed25519 key is in `~/Library/Application Support/Tape Shelf Publisher/release-ed25519.key` on the publishing Mac. Keep an encrypted backup separate from the repository. No other Mac needs it to install an update. The public verification key is in [Info.plist](Diagnostics/Info.plist).

If the key is lost, restore it from that backup. Creating a replacement key would require a separately trusted reinstall. Don't reuse a version number, force a tag or overwrite a published archive. Ship a higher build to roll back a change.

## Scope

This is a private, ad hoc signed build. Apple has not notarized it. See [component notices and sources](Packaging/Notices.md). The publisher should review licenses, distribution signing and notarization before wider distribution.
