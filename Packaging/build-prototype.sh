#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# A separate local app. Never write the path consumed by install-personal.
set -eu
parent=$(mktemp -d .build/capture-preview-XXXXXXXX)
bundle="$parent/Tape Shelf Preview.app"
contents="$bundle/Contents"
tool="$contents/MacOS/evc-preview"
library="$contents/Frameworks/libusb-1.0.0.dylib"
mkdir -p "$contents/MacOS" "$contents/Frameworks" "$contents/Resources/Notices"
python3 -B Packaging/build_info.py --capture-prototype > "$contents/Info.plist"
cp .build/VHS.icns Artwork/Summer.png Artwork/Studio.png Artwork/Evening.png "$contents/Resources/"
cp Artwork/crt_warmup_bloom.wav Artwork/crt_collapse_short.wav "$contents/Resources/"
cp "$LIBUSB/COPYING" "$contents/Resources/Notices/libusb.txt"
cp Vendor/libevc/LICENSE "$contents/Resources/Notices/libevc.txt"
cp Vendor/libevc/UPSTREAM.md "$contents/Resources/Notices/"
cp .build/evc-preview "$tool"
cp "$LIBUSB/lib/libusb-1.0.0.dylib" "$library"
chmod u+w "$library"
install_name_tool -id "@rpath/libusb-1.0.0.dylib" "$library"
dependency=$(otool -L "$tool" | awk '/\/libusb-1\.0\.0\.dylib / {print $1; exit}')
test -n "$dependency"
install_name_tool -change "$dependency" "@executable_path/../Frameworks/libusb-1.0.0.dylib" "$tool"
codesign --force --sign - "$library"
# Use the same ad hoc signing mode as the local app. The executable and
# embedded libusb have no development team ID for library validation.
codesign --force --sign - --entitlements Packaging/Capture.entitlements "$bundle"
codesign --verify --deep --strict "$bundle"
codesign --display --entitlements - --xml "$bundle" > "$parent/signed.plist"
python3 - "$parent/signed.plist" <<'PY'
import plistlib
import sys
from pathlib import Path
if plistlib.loads(Path(sys.argv[1]).read_bytes()) != {
        'com.apple.security.device.camera': True, 'com.apple.security.device.audio-input': True}:
    raise SystemExit('Unexpected capture entitlements.')
PY
"$tool" --verify-capture-prototype
printf '%s\n' "$bundle" > "$parent/path"
mv "$parent/path" .build/capture-prototype-path
echo "Ready at $bundle"
