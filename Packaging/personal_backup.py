#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Keep one checked, app-only backup of the current personal installation."""
import hashlib
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import tempfile
import zipfile

# Only these paintings and sound effects ship in the app. Check the
# contents and location so a personal still or recording cannot slip in.
BUNDLED_MEDIA = {
    "Tape Shelf.app/Contents/Resources/crt_warmup_bloom.wav": "13cf9228556e175754740e6762c9adadadc044e8c9c188905cd3999930359448",
    "Tape Shelf.app/Contents/Resources/crt_collapse_short.wav": "07a21b7966b191550cf78ba392f48624e55b934ae338529ef31221cd49da501a",
    "Tape Shelf.app/Contents/Resources/Summer.png": "48c0815a43d25c7d4d0078b932ff45d1a04ec3741404b579e8321cbac31dfe52",
    "Tape Shelf.app/Contents/Resources/Studio.png": "50eef0867c616ec9ff06d252dd4b6cc11d3641e7781834ff1eb071926cd393c9",
    "Tape Shelf.app/Contents/Resources/Evening.png": "017ed8cff3876ab263463be933b6e719a77e659842d3de5b2272a9531f7b50db",
}


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def validate_name(name):
    if name in BUNDLED_MEDIA:
        return
    rel = Path(name)
    require(not rel.is_absolute() and ".." not in rel.parts and
            name.startswith("Tape Shelf.app/") and
            (name == "Tape Shelf.app/" or name.startswith("Tape Shelf.app/Contents/")) and
            rel.suffix.lower() not in {".mkv", ".mp4", ".mov", ".csv", ".jpg", ".jpeg", ".heic",
                                       ".png", ".wav", ".uyvy", ".s16le", ".json", ".jsonl"},
            "Unexpected item in the app-only backup.")


def checked_zip(path):
    with zipfile.ZipFile(path) as package:
        members = package.infolist()
        require(len(members) == len(set(package.namelist())), "Duplicate entry in app backup.")
        for item in members:
            validate_name(item.filename)
            require(not stat.S_ISLNK(item.external_attr >> 16), "Unexpected shortcut in app backup.")
            if item.filename in BUNDLED_MEDIA:
                require(item.file_size < 8 * 1024 * 1024 and
                        hashlib.sha256(package.read(item)).hexdigest() == BUNDLED_MEDIA[item.filename],
                        "Unrecognized artwork or sound in app backup.")
        info = plistlib.loads(package.read("Tape Shelf.app/Contents/Info.plist"))
        require(info.get("CFBundleIdentifier") == "local.vhscapture.signalmonitor" and
                info.get("CFBundleExecutable") == "evc-preview" and
                info.get("CFBundleName") == "Tape Shelf", "Unrelated backup at destination.")
        require(package.testzip() is None, "Damaged app backup.")
        return int(info["CFBundleVersion"])


def inventory(app):
    files = {}
    for item in app.rglob("*"):
        require(not item.is_symlink() and (item.is_dir() or item.is_file()),
                "Unexpected file type in Tape Shelf.")
        name = item.relative_to(app.parent).as_posix()
        validate_name(name + ("/" if item.is_dir() else ""))
        if item.is_file():
            files[name] = digest(item)
            if name in BUNDLED_MEDIA:
                require(files[name] == BUNDLED_MEDIA[name], "Unrecognized artwork or sound in Tape Shelf.")
    return files


def verify(app):
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)


def backup(app, release):
    require(app.name == "Tape Shelf.app" and app.is_dir() and not app.is_symlink(),
            "Install Tape Shelf before backing it up.")
    verify(app)
    original = inventory(app)
    require(not release.is_symlink(), "Unexpected release directory.")
    release.mkdir(exist_ok=True)
    target = release / "Tape-Shelf-arm64.zip"
    checksum = target.with_suffix(".zip.sha256")
    for previous in (target, checksum):
        require(not os.path.lexists(previous) or
                (previous.is_file() and not previous.is_symlink()), "Unexpected backup destination.")
    require(target.exists() == checksum.exists(), "Check the incomplete backup pair in Releases.")
    previous_hash = None
    if target.exists():
        previous_hash = digest(target)
        require(checksum.read_text() == previous_hash + "  " + target.name + "\n",
                "Existing app backup failed its checksum. No replacement made.")
        old_version = checked_zip(target)
        new_version = int(plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"])
        require(old_version <= new_version, "The backup belongs to a newer version of Tape Shelf.")
    with tempfile.TemporaryDirectory(prefix=".verify-", dir=release) as folder:
        scratch = Path(folder)
        archive = scratch / target.name
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", app, archive], check=True)
        version = checked_zip(archive)
        subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, scratch / "check"], check=True)
        restored = scratch / "check" / app.name
        require(inventory(restored) == original, "Restored files differ from the installed app.")
        verify(restored)
        subprocess.run([restored / "Contents/MacOS/evc-preview", "--verify-bundle"], check=True)
        current_hash = digest(archive)
        if current_hash != previous_hash:
            check = scratch / checksum.name
            check.write_text(current_hash + "  " + target.name + "\n")
            prior = scratch / "prior.zip"
            if previous_hash:
                os.link(target, prior)
            archive.replace(target)
            try:
                check.replace(checksum)
            except BaseException:
                if previous_hash:
                    prior.replace(target)
                else:
                    target.rename(archive)
                raise
        print("Verified Tape Shelf build", version, "and its app-only backup at", target)


if __name__ == "__main__":
    backup(Path.home() / "Applications" / "Tape Shelf.app", Path(__file__).resolve().parents[1] / "Releases")
