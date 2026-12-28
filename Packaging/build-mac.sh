#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Always build beside the live app. Shipping tools come from pinned upstream archives.
set -eu
umask 022
tools=.build/portable
usb="${LIBUSB:-$tools}"
av="$tools/bin"
parent=$(mktemp -d .build/prepared-XXXXXXXX)
bundle="$parent/Tape Shelf.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$contents/Helpers" "$contents/Resources/Notices"
python3 -B Packaging/build_info.py > "$contents/Info.plist"
cp .build/VHS.icns "$contents/Resources/"
cp Artwork/Summer.png Artwork/Studio.png Artwork/Evening.png "$contents/Resources/"
cp Artwork/crt_warmup_bloom.wav Artwork/crt_collapse_short.wav "$contents/Resources/"
mkdir -p "$contents/Resources/Recording Log/Tools"
cp docs/CAPTURE-LOG.md "$contents/Resources/Recording Log/"
cp Tools/read_capture_log.py "$contents/Resources/Recording Log/Tools/"
cp .build/package/evc-preview "$contents/MacOS/evc-preview"
cp "$usb/lib/libusb-1.0.0.dylib" "$contents/Frameworks/"
cp "$usb/COPYING" "$contents/Resources/Notices/libusb.txt"
cp Vendor/libevc/LICENSE "$contents/Resources/Notices/libevc.txt"
cp Vendor/libevc/UPSTREAM.md "$contents/Resources/Notices/"
cp Packaging/Notices.md "$contents/Resources/Notices/"
cp LICENSE docs/BRANDING.md "$tools/notices/"* "$contents/Resources/Notices/"
shasum -a 256 "$usb/lib/libusb-1.0.0.dylib" "$av/ffmpeg" "$av/ffprobe" | sed 's@  .*/@  @' > "$contents/Resources/Notices/Source-binaries.txt"
"$av/ffmpeg" -version > "$contents/Resources/Notices/FFmpeg-build.txt"
for binary in "$av/ffmpeg" "$av/ffprobe"; do
    codesign --verify --strict "$binary"
    cp "$binary" "$contents/Helpers/"
done
tool="$contents/MacOS/evc-preview"
library="$contents/Frameworks/libusb-1.0.0.dylib"
chmod u+w "$library"
install_name_tool -id "@rpath/libusb-1.0.0.dylib" "$library"
dependency=$(otool -L "$tool" | awk '/\/libusb-1\.0\.0\.dylib / {print $1; exit}')
test -n "$dependency"
install_name_tool -change "$dependency" "@executable_path/../Frameworks/libusb-1.0.0.dylib" "$tool"
codesign --force --sign - "$library"
codesign --force --sign - --entitlements Packaging/Capture.entitlements "$bundle"
codesign --verify --deep --strict "$bundle"
codesign --display --entitlements - --xml "$bundle" | python3 -B Packaging/build_info.py --verify-capture "$contents/Info.plist"
minimum=$(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist")
for path in "$tool" "$library" "$contents/Helpers/"*; do
    lipo "$path" -verify_arch arm64
    required=$(otool -arch arm64 -l "$path" | awk '$1 == "minos" {print $2; exit}')
    python3 -c 'import sys; v=lambda s:tuple(map(int,(s+".0.0").split(".")[:3])); sys.exit(0 if v(sys.argv[1]) <= v(sys.argv[2]) else "A helper needs a newer macOS than the app declares.")' "$required" "$minimum"
    if otool -L "$path" | grep -Eq '^[[:space:]]+/(opt|usr/local|Applications|Users)/'; then
        echo "Unexpected dependency for $path" >&2
        exit 1
    fi
done
echo "Verified arm64 and macOS $minimum compatibility for app, USB library and all helpers."
"$tool" --verify-bundle
printf '%s\n' "$bundle" > "$parent/path"
if [ -n "${TAPESHELF_RELEASE_COMMIT:-}" ]; then
    mv "$parent/path" .build/release-path
else
    mv "$parent/path" .build/prepared-path
fi
echo "Ready at $bundle"
