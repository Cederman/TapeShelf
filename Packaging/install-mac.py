#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Install the checked personal build at one stable URL. No app control or USB."""
import ctypes
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from personal_backup import BUNDLED_MEDIA, digest

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
APP = Path.home() / "Applications" / "Tape Shelf.app"
LEGACY = BUILD / "VHS Signal Monitor.app"
POINTER = BUILD / "prepared-path"
IDENTITY = "local.vhscapture.signalmonitor"


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def verify(bundle):
    require(bundle.is_dir() and not bundle.is_symlink(), "Expected an app directory at " + str(bundle))
    require(not (bundle / "Contents").is_symlink() and not (bundle / "Contents/Info.plist").is_symlink(),
            "Unexpected bundle shortcut.")
    with (bundle / "Contents/Info.plist").open("rb") as f:
        info = plistlib.load(f)
    require(info.get("CFBundleIdentifier") == IDENTITY and
            info.get("CFBundleExecutable") == "evc-preview" and
            info.get("CFBundleName") in ("VHS Signal Monitor", "Tape Shelf"),
            "Refusing to replace an unrelated app.")
    for path in bundle.rglob("*"):
        require(not path.is_symlink() and path.suffix.lower() not in {
            ".mkv", ".mp4", ".mov", ".csv", ".jpg", ".heic", ".jpeg", ".uyvy", ".s16le", ".json", ".jsonl"
        }, "Unexpected media or shortcut in app bundle. Check " + str(path))
        if path.suffix.lower() in {".png", ".wav"}:
            name = "Tape Shelf.app/" + path.relative_to(bundle).as_posix()
            require(path.is_file() and name in BUNDLED_MEDIA and digest(path) == BUNDLED_MEDIA[name],
                    "Unrecognized artwork or sound in Tape Shelf.")
    subprocess.run(["/usr/bin/codesign","--verify","--deep","--strict",bundle],check=True)
    return int(info["CFBundleVersion"])


def swap(first, second):
    # Atomic exchange on the same APFS volume, including initial migration
    # of the old build path to a link. The older bundle remains recoverable.
    rename = ctypes.CDLL(None,use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p,ctypes.c_char_p,ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(first),os.fsencode(second),2):  # RENAME_SWAP
        raise OSError(ctypes.get_errno(), "Could not exchange app bundles")


def main():
    require(sys.platform == "darwin","This installer requires macOS.")
    require(sys.argv[1:] in ([],["--check"]), "Use --check for a dry run.")
    require(POINTER.is_file() and not POINTER.is_symlink(), "Stage the new app with make personal-app first.")
    staged = ROOT / POINTER.read_text().strip()
    if staged == APP:
        verify(APP)
        require(LEGACY.is_symlink() and LEGACY.resolve() == APP, "Check the legacy link.")
        print("Already installed at",APP)
        return
    require(staged.name == APP.name and staged.parent.parent == BUILD and
            re.fullmatch(r"prepared-[A-Za-z0-9]{8}",staged.parent.name)
            and not staged.parent.is_symlink() and not BUILD.is_symlink(), "Invalid staging directory.")
    new_version = verify(staged)
    tool = Path("Contents/MacOS/evc-preview")
    subprocess.run([staged / tool,"--verify-bundle"],check=True)
    already = os.path.lexists(APP)
    if already:
        require(verify(APP) <= new_version, "Refusing to replace a newer build.")
    legacy = os.path.lexists(LEGACY) and not LEGACY.is_symlink()
    if legacy:
        require(verify(LEGACY) <= new_version, "Project app is newer than staged app.")
    elif LEGACY.is_symlink():
        require(LEGACY.resolve() == APP,"Refusing to change an unrelated shortcut.")
    require(not APP.parent.is_symlink(),"Unexpected Applications shortcut.")
    require(os.stat(APP.parent if APP.parent.exists() else Path.home()).st_dev == os.stat(BUILD).st_dev,
            "The personal app requires the same volume as the build.")
    print("Verified build",new_version,"for",APP,flush=True)
    if sys.argv[1:]:
        return
    check = subprocess.run(["/usr/bin/pgrep","-x","evc-preview"],stdout=subprocess.DEVNULL)
    require(check.returncode == 1, "The viewfinder may be running. Finish any work and quit before updating.")
    APP.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD,prefix="install-") as work:
        scratch = Path(work)
        pointer = scratch / "target"
        pointer.write_text(str(APP)+"\n")
        shortcut = scratch / LEGACY.name
        shortcut.symlink_to(APP,target_is_directory=True)
        if already:
            swap(staged,APP)
        else:
            staged.rename(APP)
        moved = False
        linked = False
        prior = staged.parent / "prior.bundle"
        try:
            require(verify(APP) == new_version,"Unexpected install result.")
            subprocess.run([APP / tool,"--verify-bundle"],check=True)
            if legacy:
                require(not os.path.lexists(prior),"Unexpected file in staging.")
                LEGACY.rename(prior)
                moved = True
            if not LEGACY.is_symlink():
                shortcut.rename(LEGACY)
                linked = True
            require(LEGACY.samefile(APP),"Check the project shortcut.")
            pointer.replace(POINTER)
        except BaseException:
            if linked and LEGACY.is_symlink():
                LEGACY.rename(shortcut)
            if moved:
                prior.rename(LEGACY)
            if already:
                swap(staged,APP)
            else:
                APP.rename(staged)
            raise
        # macOS Trash is recoverable. Only earlier, verified app bundles,
        # never a media directory, are retired.
        for old in ([staged] if already else []) + ([prior] if legacy else []):
            result = subprocess.run(["/usr/bin/trash","-s",old])
            if result.returncode:
                print("Older verified app remains in",old, file=sys.stderr)
        try:
            staged.parent.rmdir()  # Only an empty, consumed staging directory.
        except OSError:
            pass
    print("Installed",APP,"with the same identity and one project shortcut.")


if __name__ == "__main__":
    main()
