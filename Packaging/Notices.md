# Tape Shelf licenses and source

Tape Shelf’s own code, documentation and original assets are available under the GNU General Public License, version 2 or any later version, to the extent the contributors hold rights. Tape Shelf comes without warranty. The app includes `LICENSE` and `BRANDING.md` in its Notices folder. In the source tree, see `LICENSE` and `docs/BRANDING.md`.

Download `TapeShelf-sources.tar.gz` from the [release matching your version](https://github.com/Cederman/TapeShelf/releases). It includes the app, modified driver, build scripts and the exact dependency source archives in `third-party-sources/`. The automatic GitHub source snapshots omit those archives. See `CONTRIBUTING.md` in the source tree for build instructions.

## What ships in the app

- [libevc](https://github.com/Evilu/elgato-video-capture-mac/tree/6016c2a75cdb5abd024652352d9c4d4b2c293829/src/libevc) is compiled into Tape Shelf under GPL-2.0-or-later. See `libevc.txt` and `UPSTREAM.md` for the license, original authorship and local changes. The matching source is in `Vendor/libevc/`.
- [libusb 1.0.30](https://github.com/libusb/libusb/releases/tag/v1.0.30) is a separate, dynamically linked library under LGPL-2.1-or-later. See `libusb.txt`. You may modify and replace it and debug your changes. To build with a compatible replacement, use `make personal-app APP_LIBUSB=/path/to/prefix` with `include/libusb-1.0/libusb.h`, `lib/libusb-1.0.0.dylib` and `COPYING` under that prefix. This signs a new local copy.
- FFmpeg and FFprobe are separate programs built from [Jellyfin FFmpeg 8.1.3-1](https://github.com/jellyfin/jellyfin-ffmpeg/tree/v8.1.3-1) with GPL features enabled. They include [x264](https://github.com/mirror/x264/tree/0480cb05fa188d37ae87e8f4fd8f1aea3711f7ee) for H.264 encoding. These helpers use GPL version 2 or later. They link to the system zlib. See `FFmpeg.md`, `FFmpeg-GPLv2.txt`, `FFmpeg-LGPLv2.1.txt`, `FFmpeg-credits.txt`, `x264.txt`, `x264-authors.txt` and the two `*-notices.txt` files for the upstream terms and credits.

This software is based in part on the work of the Independent JPEG Group. Tape Shelf makes no further changes to the JPEG code in the cited FFmpeg source.

## Building the helpers

`Packaging/dependencies.py` pins the source downloads by SHA-256. `Packaging/build-dependencies.sh` builds them. The app includes the FFmpeg configuration in `FFmpeg-build.txt` and the SHA-256 hashes of the helpers and original USB library in `Source-binaries.txt`. Packaging changes the library’s install name and applies a local signature.

The source download also includes [pkgconf 2.4.3](https://distfiles.ariadne.space/pkgconf/), used only during compilation. Its license is in its source archive. The disk image builder uses `ds_store` and `mac_alias`. These tools stay on the build Mac.
