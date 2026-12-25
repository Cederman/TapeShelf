# Private releases

[Install a release](README.md#install-on-a-mac) · [Manage access](https://github.com/Cederman/TapeShelf/settings/access) · [Published versions](https://github.com/Cederman/TapeShelf/releases)

## On the publisher’s Mac

This is a local release, published to **Cederman/TapeShelf** on GitHub. The build needs Apple silicon, macOS 26, the Xcode command line tools, Python 3, GitHub CLI and libusb 1.0.30. The development machine uses Homebrew. Keep your release key off GitHub.

```sh
brew install gh libusb
gh auth login --hostname github.com --web
make personal-app
```

The build pins and verifies the Mac versions of FFmpeg, FFprobe and the GitHub CLI helper, embeds the USB library, checks the deployment target of every executable, verifies code signatures and opens no capture device. The staged path is in `.build/prepared-path`. With Tape Shelf safely quit, `make install-personal` updates the copy under your home folder.

## Publish the next version

1. Review the diff, including the build and publishing scripts. Only publish code you trust. Test the changes on a disposable tape or synthetic input. Keep private footage and local validation files out of the commit.
2. Run `make version VERSION=0.22` for example. Use a new version each time. This also increments the build number.
3. Commit the reviewed source and version on `main`. Run `make release` from the clean working tree. That command checks the repository and signer's key, publishes the commit, builds an app-only ZIP and signs its version and SHA-256 digest. It verifies the uploaded private draft before making it the latest release.
4. Open [the latest release](https://github.com/Cederman/TapeShelf/releases/latest) and check the version. An invited Mac can choose **Tape Shelf → Check for Updates…** immediately.

No CI secret, shared access token, public repository or external update server is needed. A private release is visible to anyone with access to this repository. A collaborator can change files and release listings. A Mac with Tape Shelf installed checks the update against the public key it already trusts. Verify the checksum of a **first** download independently with the publisher.

## Keep the key safe

The private Ed25519 key is in `~/Library/Application Support/Tape Shelf Publisher/release-ed25519.key` on the publishing Mac. Keep an encrypted backup separate from the repository. No other Mac needs it to install an update. The public verification key is in [Info.plist](Diagnostics/Info.plist).

If the key is lost, restore it from that backup. Creating a replacement key would require a separately trusted reinstall. Don't reuse a version number, force a tag or overwrite a published archive. Ship a higher build to roll back a change.

## Scope

This is a private, ad hoc signed build. Apple has not notarized it. See [component notices and sources](Packaging/Notices.md). The publisher should review licenses, distribution signing and notarization before wider distribution.
