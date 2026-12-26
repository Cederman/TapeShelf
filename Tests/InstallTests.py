#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise real APFS bundle exchange on isolated fixtures. No live app access."""
import contextlib
import importlib.util
import io
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT / "Packaging"))
spec = importlib.util.spec_from_file_location("installer", ROOT / "Packaging/install-mac.py")
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)
spec = importlib.util.spec_from_file_location("backup", ROOT / "Packaging/personal_backup.py")
backup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(backup)


class InstallTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=ROOT / ".build")
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        self.root = home
        self.build = home / ".build"
        self.path = self.build / "prepared-path"
        self.app = home / "Applications" / "Tape Shelf.app"
        self.legacy = self.build / "VHS Signal Monitor.app"
        self.stage = self.build / "prepared-1234abCD" / self.app.name
        self.saved = home / "Movies" / "VHS" / "Capture.json"
        self.saved.parent.mkdir(parents=True)
        self.saved.write_text("unchanged")
        self.build.mkdir()
        self.process = 1
        self.fail_check = False
        self.retired = []
        mods = [
            patch.multiple(installer, ROOT=home, BUILD=self.build, POINTER=self.path,
                           APP=self.app, LEGACY=self.legacy),
            patch.object(sys, "argv", ["install-mac.py"]),
            patch.object(installer.subprocess, "run", self.run_tool),
        ]
        for item in mods:
            item.start()
            self.addCleanup(item.stop)
        self.stage_build(10)

    def tearDown(self):
        self.assertEqual(self.saved.read_text(), "unchanged")

    def run_tool(self, args, **kwargs):
        if args[0] == "/usr/bin/pgrep":
            return subprocess.CompletedProcess(args, self.process)
        if args[0] == "/usr/bin/trash":
            old = args[-1]
            self.assertTrue(old.is_relative_to(self.build))
            self.assertFalse(old.samefile(self.app))
            self.retired.append(self.version(old))
            old.rename(self.root / ("retired-" + str(len(self.retired))))
        elif args[0] == "/usr/bin/codesign":
            self.assertTrue(args[-1].is_relative_to(self.root))
        else:
            self.assertEqual(args[1:], ["--verify-bundle"])
            self.assertTrue(args[0].is_relative_to(self.root))
            if self.fail_check and args[0].is_relative_to(self.app):
                raise subprocess.CalledProcessError(1, args)
        return subprocess.CompletedProcess(args, 0)

    @staticmethod
    def bundle(path, version, identifier="local.vhscapture.signalmonitor"):
        contents = path / "Contents"
        contents.mkdir(exist_ok=True, parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleName": path.stem, "CFBundleIdentifier": identifier,
            "CFBundleExecutable": "evc-preview", "CFBundleVersion": str(version)
        }))

    @staticmethod
    def version(path):
        return int(plistlib.loads((path / "Contents/Info.plist").read_bytes())["CFBundleVersion"])

    def stage_build(self, version):
        self.bundle(self.stage, version)
        self.path.write_text(str(self.stage.relative_to(self.root)) + "\n")

    def install(self):
        with contextlib.redirect_stdout(io.StringIO()):
            installer.main()

    def test_upgrade(self):
        self.bundle(self.legacy, 9)
        self.install()
        self.assertTrue(self.legacy.is_symlink())
        self.assertTrue(self.app.samefile(self.legacy))
        self.assertEqual(self.retired, [9])
        self.assertEqual(self.version(self.app), 10)
        self.stage_build(11)
        self.install()
        self.assertEqual(self.version(self.legacy), 11)
        self.assertEqual(self.path.read_text().strip(), str(self.app))
        self.assertFalse(self.stage.exists())
        self.assertTrue(self.app.samefile(self.legacy))
        self.install()
        self.assertEqual(self.retired, [9, 10])

    def test_busy_or_unavailable(self):
        self.bundle(self.app, 9)
        for response in (0, 2):
            self.process = response
            with self.assertRaisesRegex(SystemExit, "may be running"):
                self.install()
            self.assertEqual(self.version(self.app), 9)
            self.assertEqual(self.version(self.stage), 10)
            self.assertEqual(self.retired, [])

    def test_failed_install_keeps_prior_build_and_link(self):
        self.bundle(self.app, 9)
        self.legacy.symlink_to(self.app)
        self.fail_check = True
        with self.assertRaises(subprocess.CalledProcessError):
            self.install()
        self.assertEqual(self.version(self.legacy), 9)
        self.assertEqual(self.version(self.stage), 10)
        self.assertEqual(self.retired, [])
        self.fail_check = False
        self.install()
        self.assertEqual(self.retired, [9])

    def test_refuse_newer_and_unrelated_and_media(self):
        self.bundle(self.app, 12)
        with self.assertRaisesRegex(SystemExit, "newer build"):
            self.install()
        self.bundle(self.app, 7, "example.unrelated")
        with self.assertRaisesRegex(SystemExit, "unrelated app"):
            self.install()
        self.bundle(self.app, 7)
        (self.app / "example.mkv").write_text("fixture")
        with self.assertRaisesRegex(SystemExit, "Unexpected media"):
            self.install()
        self.assertEqual(self.retired, [])
        self.assertEqual(self.version(self.app), 7)

    def test_no_replacement_of_unrelated_link(self):
        self.bundle(self.app, 9)
        self.legacy.symlink_to(self.saved)
        with self.assertRaisesRegex(SystemExit, "unrelated shortcut"):
            self.install()
        self.assertTrue(self.legacy.samefile(self.saved))
        self.assertEqual(self.version(self.app), 9)
        self.assertEqual(self.retired, [])


class BackupTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=ROOT / ".build")
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.release = root / "Releases"
        self.app = root / "Tape Shelf.app"
        self.zip = self.release / "Tape-Shelf-arm64.zip"
        self.checksum = self.zip.with_suffix(".zip.sha256")
        InstallTests.bundle(self.app, 10)
        # Allow ditto only on the private fixture. All other subprocesses
        # including signature and embedded tool checks are test doubles.
        original = subprocess.run
        def fake(args, **kwargs):
            if args[0] == "/usr/bin/ditto":
                self.assertTrue(args[-1].is_relative_to(root))
                self.assertTrue(args[-2].is_relative_to(root))
                return original(args, **kwargs)
            self.assertTrue(any(str(root) in str(arg) for arg in args))
            return subprocess.CompletedProcess(args, 0)
        calls = patch.object(backup.subprocess, "run", fake)
        calls.start()
        self.addCleanup(calls.stop)
        self.refresh()

    def refresh(self):
        with contextlib.redirect_stdout(io.StringIO()):
            backup.backup(self.app, self.release)

    def test_backup_update(self):
        self.assertEqual(backup.checked_zip(self.zip), 10)
        InstallTests.bundle(self.app, 11)
        self.refresh()
        self.assertEqual(backup.checked_zip(self.zip), 11)
        self.assertEqual(set(self.release.iterdir()), {self.zip, self.checksum})
        self.assertEqual(self.checksum.read_text(), backup.digest(self.zip) + "  " + self.zip.name + "\n")
        InstallTests.bundle(self.app, 10)
        with self.assertRaisesRegex(SystemExit, "newer version"):
            self.refresh()
        self.assertEqual(backup.checked_zip(self.zip), 11)

    def test_exact_paintings_and_sounds_only(self):
        root = self.app / "Contents" / "Resources"
        root.mkdir(exist_ok=True)
        for name in backup.BUNDLED_MEDIA:
            path = root / Path(name).name
            path.write_bytes((ROOT / "Artwork" / path.name).read_bytes())
        self.refresh()
        self.assertEqual(backup.checked_zip(self.zip), 10)
        installer.verify(self.app)
        for file in ("Studio.png", "crt_warmup_bloom.wav"):
            original = (root / file).read_bytes()
            (root / file).write_bytes(b"unrelated media")
            for check in (self.refresh, lambda: installer.verify(self.app)):
                with self.assertRaisesRegex(SystemExit, "Unrecognized artwork or sound"):
                    check()
            (root / file).write_bytes(original)
        for name in ("Studio.png", "Contents/still.png", "Contents/Resources/Elsewhere/Studio.png",
                     "Contents/Resources/Evening.PNG", "Contents/Resources/tape.wav", "Contents/crt_collapse_short.wav"):
            with self.assertRaisesRegex(SystemExit, "Unexpected item"):
                backup.validate_name("Tape Shelf.app/"+name)

    def test_rollback_if_checksum_write_fails(self):
        before = (self.zip.read_bytes(), self.checksum.read_bytes())
        InstallTests.bundle(self.app, 11)
        original = Path.replace
        def fail(src, dst):
            if dst == self.checksum:
                raise OSError("test interrupted publication")
            return original(src, dst)
        with patch.object(Path, "replace", fail), self.assertRaises(OSError):
            self.refresh()
        self.assertEqual((self.zip.read_bytes(), self.checksum.read_bytes()), before)

    def test_media_and_changed_destination(self):
        old = self.zip.read_bytes()
        (self.app / "Contents" / "CaptureLog.jsonl").write_text("fixture")
        with self.assertRaisesRegex(SystemExit, "Unexpected item"):
            self.refresh()
        self.assertEqual(self.zip.read_bytes(), old)
        (self.app / "Contents" / "CaptureLog.jsonl").rename(self.app.parent / "other.jsonl")
        self.checksum.write_text("changed")
        with self.assertRaisesRegex(SystemExit, "failed its checksum"):
            self.refresh()
        self.assertEqual(self.zip.read_bytes(), old)


if __name__ == "__main__":
    unittest.main(verbosity=2)
