#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Build the shipped helpers and USB library from the same sources we distribute."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".build" / "update-deps"
BUILD = ROOT / ".build" / "portable"
RECIPE = ROOT / "Packaging" / "build-dependencies.sh"
SOURCES = {
    "jellyfin-ffmpeg-8.1.3-1.tar.gz": (
        "https://codeload.github.com/jellyfin/jellyfin-ffmpeg/tar.gz/refs/tags/v8.1.3-1",
        "87bedcefc860cd234cdeddbebdcd3ce45aeedc81d0fbb258ed839ff778be3140"),
    "libusb-1.0.30.tar.bz2": (
        "https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2",
        "fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf"),
    "x264-0480cb05.tar.gz": (
        "https://codeload.github.com/mirror/x264/tar.gz/0480cb05fa188d37ae87e8f4fd8f1aea3711f7ee",
        "d0967a1348c85dfde363bb52610403be898171493100561efa0dd05d5fd1ae50"),
    "pkgconf-2.4.3.tar.xz": (
        "https://distfiles.ariadne.space/pkgconf/pkgconf-2.4.3.tar.xz",
        "51203d99ed573fa7344bf07ca626f10c7cc094e0846ac4aa0023bd0c83c25a41"),
}


def digest(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def sources():
    CACHE.mkdir(parents=True, exist_ok=True)
    for name, (url, expected) in SOURCES.items():
        path = CACHE / name
        bundled = ROOT / "third-party-sources" / name
        if not path.exists():
            with tempfile.TemporaryDirectory(dir=CACHE) as directory:
                temp = Path(directory) / name
                if bundled.parent.exists():
                    if not bundled.is_file() or bundled.is_symlink():
                        raise SystemExit("Missing source archive " + name)
                    shutil.copyfile(bundled, temp)
                else:
                    subprocess.run(["/usr/bin/curl", "-q", "--proto", "=https", "--proto-redir", "=https",
                                    "-fsSL", "--max-time", "180", "--retry", "2", url, "-o", temp], check=True)
                if digest(temp) != expected:
                    raise SystemExit("Download failed verification for " + name)
                temp.replace(path)
        if path.is_symlink() or not path.is_file() or digest(path) != expected:
            raise SystemExit("Unexpected cached source package " + name)


def include_notices(work):
    # These pinned source trees also contain individual BSD, MIT, IJG,
    # Boost and similar notices. Preserve the full comments, including
    # notices for optional code, with the binaries as well as the sources.
    notice = re.compile(rb'redistribution and use|permission is hereby granted|permission to use', re.I)
    comment = re.compile(rb'/\*.*?\*/|(?:^[ \t]*(?://|;)[^\n]*\n)+', re.S | re.M)
    destination = work / 'out' / 'notices'
    for prefix, expected in (('jellyfin-ffmpeg', 125), ('x264', 5)):
        tree, = work.glob(prefix + '-*')
        sections = []
        for path in sorted(tree.rglob('*')):
            if path.suffix.lower() not in {'.c', '.h', '.s', '.asm', '.cpp', '.inc', '.m', '.cc'}:
                continue
            data = path.read_bytes()
            if not notice.search(data):
                continue
            blocks = [block for block in comment.findall(data) if notice.search(block)]
            if len(blocks) != 1 or b'copyright' not in blocks[0].lower():
                raise SystemExit('Review licensing in ' + str(path.relative_to(tree)))
            sections.append(str(path.relative_to(tree)) + '\n' + blocks[0].decode('utf-8').strip())
        if len(sections) != expected:
            raise SystemExit('Review third-party notices for ' + prefix)
        (destination / (prefix + '-notices.txt')).write_text('\n\n'.join(sections) + '\n')


def build(rebuild=False):
    sources()
    # Do not reuse a binary from an earlier recipe or a partial build.
    key = hashlib.sha256(RECIPE.read_bytes() + Path(__file__).read_bytes()).hexdigest()
    marker = BUILD / "recipe"
    if not rebuild and marker.is_file() and marker.read_text() == key:
        subprocess.run(["/usr/bin/shasum", "-a", "256", "-c", "checksums"], cwd=BUILD, check=True)
        return
    with tempfile.TemporaryDirectory(prefix="tapeshelf-tools-", dir="/private/tmp") as tmp:
        work = Path(tmp)
        for name in SOURCES:
            subprocess.run(["/usr/bin/tar", "-xf", CACHE / name], cwd=work, check=True)
        (work / "out" / "notices").mkdir(parents=True)
        include_notices(work)
        subprocess.run(["/bin/sh", RECIPE], cwd=work, check=True,
                       env={"PATH":"/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL":"C", "TMPDIR":tmp,
                            "JOBS":os.environ.get("TAPESHELF_JOBS", "2")})
        out = work / "out"
        files = sorted(p for p in out.rglob("*") if p.is_file())
        (out / "checksums").write_text("".join(f"{digest(p)}  {p.relative_to(out)}\n" for p in files))
        (out / "recipe").write_text(key)
        with tempfile.TemporaryDirectory(dir=BUILD.parent) as temp:
            stage = Path(temp) / "portable"
            shutil.copytree(out, stage)
            if BUILD.exists():
                BUILD.rename(Path(temp) / "previous")
            stage.rename(BUILD)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--sources", action="store_true")
    mode.add_argument("--rebuild", action="store_true")
    args = parser.parse_args()
    sources() if args.sources else build(args.rebuild)
