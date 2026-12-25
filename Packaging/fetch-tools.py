#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Fetch the two self-contained macOS packages once. Authenticate bytes before extraction."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".build" / "update-deps"
GH = "https://github.com/cli/cli/releases/download/v2.108.0/gh_2.108.0_macOS_arm64.zip"
GH_HASH = "1d64e18a3b08c9c22109179b4c7e71efee59851afdcf36a67f0dbedbb77dc509"
MEDIA = "https://github.com/jellyfin/jellyfin-ffmpeg/releases/download/v8.1.3-1/jellyfin-ffmpeg_8.1.3-1_portable_macarm64-gpl.tar.xz"
MEDIA_HASH = "22445d7299742749ad2eeb9ce87963d50def0357e45b3e6c7b69987c8365dbf6"


def download(name, url, expected):
    target = CACHE / name
    if not target.is_file():
        with tempfile.TemporaryDirectory(dir=CACHE) as folder:
            temp = Path(folder) / name
            subprocess.run(["/usr/bin/curl", "-q", "--proto", "=https", "--proto-redir", "=https",
                            "-fsSL", "--max-time", "180", "--retry", "2", url, "-o", temp], check=True)
            if hashlib.sha256(temp.read_bytes()).hexdigest() != expected:
                raise SystemExit("Download failed verification for " + name)
            temp.replace(target)
    if target.is_symlink() or hashlib.sha256(target.read_bytes()).hexdigest() != expected:
        raise SystemExit("Unexpected cached package. Check " + str(target))
    return target


def copy(source, target, executable=True):
    with tempfile.NamedTemporaryFile(dir=CACHE, delete=False) as out:
        shutil.copyfileobj(source, out)
        file = Path(out.name)
    file.chmod(0o755 if executable else 0o644)
    file.replace(target)


SOURCES = (
    ("jellyfin-ffmpeg-8.1.3-1.tar.gz", "https://codeload.github.com/jellyfin/jellyfin-ffmpeg/tar.gz/refs/tags/v8.1.3-1", "87bedcefc860cd234cdeddbebdcd3ce45aeedc81d0fbb258ed839ff778be3140"),
    ("libusb-1.0.30.tar.bz2", "https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2", "fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf"),
)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--sources", action="store_true")
    args = parser.parse_args()
    CACHE.mkdir(parents=True, exist_ok=True)
    if args.sources:
        for name, url, expected in SOURCES:
            download(name, url, expected)
        print("Verified source archives.")
        return
    (CACHE / "media").mkdir(exist_ok=True)
    with zipfile.ZipFile(download("gh-macos-arm64.zip", GH, GH_HASH)) as package:
        with package.open("gh_2.108.0_macOS_arm64/bin/gh") as tool:
            copy(tool, CACHE / "gh")
        with package.open("gh_2.108.0_macOS_arm64/LICENSE") as license_text:
            copy(license_text, CACHE / "LICENSE", False)
    with tarfile.open(download("ffmpeg-macos-arm64.tar.xz", MEDIA, MEDIA_HASH), "r|xz") as package:
        needed = {"ffmpeg", "ffprobe"}
        for item in package:
            if item.name in needed and item.isfile():
                with package.extractfile(item) as tool:
                    copy(tool, CACHE / "media" / item.name)
                needed.remove(item.name)
        if needed:
            raise SystemExit("Incomplete portable media package.")
    print("Verified GitHub CLI 2.108.0 and Jellyfin FFmpeg 8.1.3-1 for arm64.")


if __name__ == "__main__":
    main()
