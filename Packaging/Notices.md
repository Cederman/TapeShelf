# Tape Shelf for Apple silicon

The [private repository](https://github.com/Cederman/TapeShelf) contains Tape Shelf source, local libevc changes, build instructions and notices. Use the tag matching the version of the app. You can rebuild with the command line tools. No user recordings or account credentials are part of the build.

* [libevc](https://github.com/Evilu/elgato-video-capture-mac/tree/6016c2a75cdb5abd024652352d9c4d4b2c293829/src/libevc) is included in source under Vendor/libevc. Its license is GPL-2.0-or-later. See libevc.txt and UPSTREAM.md.
* The dynamically linked [libusb 1.0.30](https://github.com/libusb/libusb/releases/tag/v1.0.30) library comes from the Homebrew libusb formula. Its license is LGPL-2.1-or-later. See libusb.txt. To link another compatible build, set LIBUSB to the prefix containing include/libusb-1.0, lib and COPYING when building.
* FFmpeg and FFprobe are separate programs by the FFmpeg contributors. The bundled portable GPL build includes encoders such as libx264. See GPLv3.txt, FFmpeg-build.txt and the [Jellyfin FFmpeg source, dependency versions and build scripts](https://github.com/jellyfin/jellyfin-ffmpeg/tree/v8.1.3-1). The package is the [macarm64 portable release](https://github.com/jellyfin/jellyfin-ffmpeg/releases/tag/v8.1.3-1).
* GitHub CLI is a separate, optional sign-in and private download helper from [cli/cli v2.108.0](https://github.com/cli/cli/tree/v2.108.0). See GitHub-CLI.txt for its MIT license. It is included unmodified.

Packaging/fetch-tools.py pins the download digests. Source-binaries.txt gives the digests of the individual executables and original USB library. In each release, TapeShelf-sources.tar.gz includes the Tape Shelf source tree and matching FFmpeg and libusb sources in third-party-sources/.
