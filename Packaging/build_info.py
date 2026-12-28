#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Identify the source of a packaged app without shipping a checkout."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SOURCE = 'TapeShelfSource'


def source(root, release_commit=None):
    def git(*args):
        return subprocess.check_output(['git', *args], cwd=root, text=True).strip()

    # A source archive can be unpacked inside a different Git repository.
    if not (root / '.git').exists():
        if release_commit:
            raise SystemExit('Build releases from the reviewed checkout.')
        return {'release': False}
    history = git('rev-list', '--max-count=129', 'HEAD').splitlines()
    if not history or not all(re.fullmatch('[a-f0-9]{40}', sha) for sha in history):
        raise SystemExit('Cannot identify the app’s source commit.')
    if release_commit:
        if history[0] != release_commit or git('status', '--porcelain', '--untracked-files=all'):
            raise SystemExit('The checkout changed during the release build.')
        return {'release': True, 'commit': release_commit}

    # Only local builds carry recent ancestry. The installed app never runs
    # Git or sends local commits, paths or filenames to GitHub.
    changes = git('status', '--porcelain', '--untracked-files=all', '--',
                  'Diagnostics', 'Library', 'Recorder', 'Updates', 'Vendor',
                  'Packaging', 'Artwork', 'Tools/read_capture_log.py', 'Makefile',
                  'docs/CAPTURE-LOG.md', 'docs/BRANDING.md')
    return {'release': False, 'commit': history[0], 'modified': bool(changes), 'ancestors': history[1:]}


def capture_prototype(info):
    for key in ('CFBundleDocumentTypes', 'UTExportedTypeDeclarations', 'TapeShelfUpdatePublicKey'):
        info.pop(key, None)
    info.update(CFBundleIdentifier='local.vhscapture.capture-preview',
                CFBundleName='Tape Shelf Preview', CFBundleDisplayName='Tape Shelf Preview',
                NSCameraUsageDescription='Show live video from the camera or capture adapter you choose in Viewfinder.',
                NSMicrophoneUsageDescription='Show sound levels for the audio input you choose in Viewfinder.',
                NSCameraUseContinuityCameraDeviceType=True, TapeShelfCapturePrototype=True)


def verify_capture(info, entitlements):
    if entitlements != {'com.apple.security.device.camera': True, 'com.apple.security.device.audio-input': True}:
        raise SystemExit('Unexpected capture entitlements.')
    for key in ('NSCameraUsageDescription', 'NSMicrophoneUsageDescription'):
        if not isinstance(info.get(key), str) or not info[key].strip():
            raise SystemExit('Missing capture purpose string for ' + key)


if __name__ == '__main__':
    if len(sys.argv) == 3 and sys.argv[1] == '--verify-capture':
        verify_capture(plistlib.loads(Path(sys.argv[2]).read_bytes()), plistlib.loads(sys.stdin.buffer.read()))
        raise SystemExit(0)
    info = plistlib.loads((ROOT / 'Diagnostics/Info.plist').read_bytes())
    if sys.argv[1:] == ['--capture-prototype']:
        capture_prototype(info)
        info[SOURCE] = source(ROOT)
    elif len(sys.argv) == 1:
        info[SOURCE] = source(ROOT, os.environ.get('TAPESHELF_RELEASE_COMMIT'))
    else:
        raise SystemExit('Usage: build_info.py [--capture-prototype | --verify-capture Info.plist]')
    plistlib.dump(info, sys.stdout.buffer, sort_keys=False)
