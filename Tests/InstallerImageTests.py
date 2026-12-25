#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Exercise installer safety with isolated files and mocked system tools."""
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from Packaging import installer_image as image


class Store:
    values = {}
    def __init__(self): pass
    def __enter__(self): return self
    def __exit__(self, *args): pass
    def __getitem__(self, key): return self.values.setdefault(key, {})
    @classmethod
    def open(cls, path, mode): return cls()


class Alias:
    class Volume: posix_path = b'private'
    def __init__(self):
        self.volume = self.Volume()
        self.target = self.Volume()
    @classmethod
    def for_file(cls, path): return cls()
    @classmethod
    def from_bytes(cls, data):
        value = cls()
        value.volume.posix_path = data.decode()
        value.target.folder_name = 'Tape Shelf'
        value.target.posix_path = '/.background.png'
        return value
    def to_bytes(self): return self.volume.posix_path


class InstallerImageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(); self.addCleanup(temp.cleanup)
        self.root = Path(temp.name); self.build = self.root / 'build'
        self.app = self.root / 'Tape Shelf.app'; self.app.mkdir()
        self.destination = self.root / 'TapeShelf.dmg'
        self.calls = []; self.bad_link = False; self.extra_item = False
        self.real_layout = image.write_layout
        self.real_modules = image.layout_modules
        Store.values = {}
        def run(*args, **kwargs):
            args = list(map(str, args)); self.calls.append(args)
            if args[0].endswith('ditto'):
                Path(args[-1]).mkdir()
            elif args[0].endswith('swift'):
                Path(args[-1]).write_bytes(b'art')
            elif 'create' in args or 'convert' in args:
                Path(args[-1]).write_bytes(b'image')
        def attach(path, mount, readonly):
            if readonly:
                (mount / 'Tape Shelf.app').mkdir(exist_ok=True)
                (mount / 'Applications').symlink_to('/wrong' if self.bad_link else '/Applications')
                if self.extra_item:
                    (mount / 'background.png').touch()
        def detach(mount): self.calls.append(['detach'])
        def layout(mount, store, alias):
            self.real_layout(mount, store, alias)
            (mount / '.DS_Store').write_bytes(b'no private data')
        for p in (patch.object(image, 'BUILD', self.build), patch.object(image, 'run', side_effect=run),
                  patch.object(image, 'layout_modules', return_value=(Store, Alias)),
                  patch.object(image, 'attach', side_effect=attach), patch.object(image, 'detach', side_effect=detach),
                  patch.object(image, 'write_layout', side_effect=layout),
                  patch.object(image.backup, 'verify'), patch.object(image.backup, 'inventory', return_value={'file':'digest'})):
            p.start(); self.addCleanup(p.stop)

    def test_create_and_refuse_overwrite(self):
        image.create(self.app, self.destination)
        self.assertEqual(self.destination.read_bytes(), b'image')
        self.assertEqual(Store.values['Tape Shelf.app']['Iloc'], (196,251))
        self.assertEqual(Store.values['.']['icvp']['backgroundImageAlias'], b'/Volumes/Tape Shelf')
        self.assertEqual(sum('detach' in c for c in self.calls), 2)
        with self.assertRaises(ValueError): image.create(self.app, self.destination)
        self.assertEqual(self.destination.read_bytes(), b'image')

    def test_bad_link_detaches_and_does_not_publish(self):
        self.bad_link = True
        with self.assertRaises(ValueError): image.create(self.app, self.destination)
        self.assertEqual(sum('detach' in c for c in self.calls), 2)
        self.assertFalse(self.destination.exists())

    def test_only_app_and_destination_visible(self):
        self.extra_item = True
        with self.assertRaisesRegex(ValueError, 'Unexpected items'):
            image.create(self.app, self.destination)
        self.assertEqual(sum('detach' in c for c in self.calls), 2)
        self.assertFalse(self.destination.exists())

    def test_unverified_wheel_fails(self):
        cache = self.root / 'cache'; cache.mkdir()
        (cache / 'bad.whl').write_bytes(b'tampered')
        with patch.object(image, 'CACHE', cache), patch.object(image, 'WHEELS', [('bad.whl','https://example.invalid','0'*64)]):
            with self.assertRaisesRegex(ValueError, 'Unexpected layout wheel'):
                self.real_modules()


if __name__ == '__main__': unittest.main()
