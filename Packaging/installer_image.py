#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Build and verify a drag-to-Applications image without opening Finder."""
import importlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

try:
    from . import personal_backup as backup
except ImportError:
    import personal_backup as backup

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / '.build'
CACHE = BUILD / 'update-deps'
WHEELS = (
    ('ds_store-1.3.4-py3-none-any.whl', 'https://files.pythonhosted.org/packages/48/9d/ced6d5b2d74d6b30e8afbb384fe7425e521ce963053a72984865aa6a326c/ds_store-1.3.4-py3-none-any.whl', '6d8ae662921846c96b03c244a92aab19a5b4fb3d9cada118fc83cace9250f049'),
    ('mac_alias-2.2.4-py3-none-any.whl', 'https://files.pythonhosted.org/packages/ef/5f/27dfff0e5ae012b4ddcf9db0357f64d51213b881dcef7d9acdedbf5ba42b/mac_alias-2.2.4-py3-none-any.whl', 'c20f95f75d7f966dd8ea2f84c317d4ff4abee0db9cc8a13b454891c15aa04226'),
)


def require(value, message):
    if not value:
        raise ValueError(message)


def run(*args, capture=False):
    result = subprocess.run([str(x) for x in args], check=True,
                            stdout=subprocess.PIPE if capture else None)
    return result.stdout if capture else None


def layout_modules():
    """Verify publisher-only wheels before making them importable."""
    CACHE.mkdir(parents=True, exist_ok=True)
    paths = []
    for name, url, expected in WHEELS:
        target = CACHE / name
        if not os.path.lexists(target):
            with tempfile.TemporaryDirectory(prefix='.wheel-', dir=CACHE) as folder:
                temporary = Path(folder) / name
                run('/usr/bin/curl', '-q', '--proto', '=https', '--proto-redir', '=https',
                    '-fsSL', '--retry', '2', '--max-time', '180', url, '-o', temporary)
                require(backup.digest(temporary) == expected, 'Layout download failed verification.')
                os.link(temporary, target)
        require(target.is_file() and not target.is_symlink() and backup.digest(target) == expected,
                'Unexpected layout wheel: ' + name)
        paths.append(str(target))
    # Wheels remain in the private build cache; nothing is installed or bundled.
    for path in reversed(paths):
        if path not in sys.path:
            sys.path.insert(0, path)
    ds_module = importlib.import_module('ds_store')
    alias_module = importlib.import_module('mac_alias')
    require(str(ds_module.__file__).startswith(paths[0] + '/') and
            str(alias_module.__file__).startswith(paths[1] + '/'),
            'Unexpected layout module already loaded.')
    return ds_module.DSStore, alias_module.Alias


def write_layout(mount, store_class, alias_class):
    background = mount / '.background.png'
    alias = alias_class.for_file(str(background))
    # Keep the publisher’s temporary path out of the Finder alias.
    alias.volume.posix_path = b'/Volumes/Tape Shelf'
    alias.target.folder_name = b'Tape Shelf'
    window = {'ShowStatusBar': False, 'WindowBounds': '{{150, 150}, {720, 474}}',
              'ContainerShowSidebar': False, 'PreviewPaneVisibility': False,
              'SidebarWidth': 0, 'ShowTabView': False, 'ShowToolbar': False,
              'ShowPathbar': False, 'ShowSidebar': False}
    icons = {'viewOptionsVersion': 1, 'backgroundType': 2,
             'backgroundColorRed': 0.065, 'backgroundColorGreen': 0.085, 'backgroundColorBlue': 0.095,
             'backgroundImageAlias': alias.to_bytes(), 'gridOffsetX': 0.0,
             'gridOffsetY': 0.0, 'gridSpacing': 100.0, 'arrangeBy': 'none',
             'showIconPreview': True, 'showItemInfo': False, 'labelOnBottom': True,
             'textSize': 14.0, 'iconSize': 112.0,
             'scrollPositionX': 0.0, 'scrollPositionY': 0.0}
    with store_class.open(str(mount / '.DS_Store'), 'w+') as store:
        store['.']['vSrn'] = ('long', 1)
        store['.']['bwsp'] = window
        store['.']['icvp'] = icons
        store['.']['icvl'] = ('type', b'icnv')
        store['Tape Shelf.app']['Iloc'] = (196, 251)
        store['Applications']['Iloc'] = (524, 251)


def attach(image, mount, readonly):
    args = ['/usr/bin/hdiutil', 'attach', '-nobrowse', '-plist', '-mountpoint', mount]
    if readonly:
        args.append('-readonly')
    response = plistlib.loads(run(*args, image, capture=True))
    require(any(e.get('mount-point') == str(mount) for e in response.get('system-entities', [])),
            'The image did not mount at its private mount point.')


def detach(mount):
    if os.path.ismount(mount):
        run('/usr/bin/hdiutil', 'detach', '-quiet', mount)


def create(app: Path, destination: Path) -> None:
    """Create and verify a new image. Never replace an existing destination."""
    app, destination = Path(app), Path(destination)
    require(app.name == 'Tape Shelf.app' and app.is_dir() and not app.is_symlink(), 'Choose the Tape Shelf app bundle.')
    require(destination.suffix == '.dmg' and destination.parent.is_dir() and not os.path.lexists(destination),
            'Choose a new DMG destination in an existing folder.')
    BUILD.mkdir(parents=True, exist_ok=True)
    store_class, alias_class = layout_modules()
    backup.verify(app)
    original = backup.inventory(app)
    with tempfile.TemporaryDirectory(prefix='dmg-proof-', dir=BUILD) as folder:
        work = Path(folder)
        os.chmod(work, 0o700)
        contents = work / 'contents'; contents.mkdir()
        copied = contents / app.name
        run('/usr/bin/ditto', '--norsrc', '--noextattr', '--noqtn', '--noacl', app, copied)
        require(backup.inventory(copied) == original, 'The copied app does not match the source.')
        backup.verify(copied)
        (contents / 'Applications').symlink_to('/Applications')
        background = work / 'background.png'
        run('/usr/bin/swift', '-module-cache-path', BUILD / 'module-cache', ROOT / 'Packaging/InstallerArt.swift',
            ROOT / 'Artwork/Studio.png', background)
        writable = work / 'writable.dmg'
        run('/usr/bin/hdiutil', 'create', '-quiet', '-fs', 'HFS+', '-volname', 'Tape Shelf',
            '-format', 'UDRW', '-srcfolder', contents, writable)
        mount = work / 'Tape Shelf'; mount.mkdir()
        try:
            attach(writable, mount, False)
            # Keep indexing and filesystem event history out of the image.
            (mount / '.metadata_never_index').touch()
            events = mount / '.fseventsd'
            if events.exists():
                shutil.rmtree(events)
            events.mkdir()
            (events / 'no_log').touch()
            shutil.copyfile(background, mount / '.background.png')
            write_layout(mount, store_class, alias_class)
            raw = (mount / '.DS_Store').read_bytes()
            for private in (str(Path.home()), Path.home().name, str(work)):
                require(private.encode() not in raw and private.encode('utf-16be') not in raw,
                        'Private path found in Finder layout.')
        finally:
            detach(mount)
        image = work / 'installer.dmg'
        run('/usr/bin/hdiutil', 'convert', '-quiet', writable, '-format', 'UDZO', '-o', image)
        try:
            attach(image, mount, True)
            visible = {item.name for item in mount.iterdir() if not item.name.startswith('.')}
            require(visible == {app.name, 'Applications'}, 'Unexpected items in the installer window.')
            link = mount / 'Applications'
            require(link.is_symlink() and os.readlink(link) == '/Applications', 'The Applications link is incorrect.')
            installed = mount / app.name
            require(installed.is_dir() and not installed.is_symlink(), 'The app is missing from the image.')
            require(backup.inventory(installed) == original, 'The app in the image does not match the source.')
            backup.verify(installed)
            with store_class.open(str(mount / '.DS_Store'), 'r') as store:
                require(store['Tape Shelf.app']['Iloc'] == (196, 251) and
                        store['Applications']['Iloc'] == (524, 251), 'Finder icon positions are missing.')
                icons = store['.']['icvp']
                require(icons.get('backgroundType') == 2 and icons.get('iconSize') == 112.0,
                        'Check the Finder background and icon sizes.')
                alias = alias_class.from_bytes(icons['backgroundImageAlias'])
                require(alias.volume.posix_path == '/Volumes/Tape Shelf' and
                        alias.target.folder_name == 'Tape Shelf' and alias.target.posix_path == '/.background.png',
                        'The Finder alias must point to the artwork on the installer.')
            require((mount / '.background.png').read_bytes() == background.read_bytes(), 'Background changed.')
        finally:
            detach(mount)
        temporary = None
        try:
            with tempfile.NamedTemporaryFile(prefix='.tapeshelf-', dir=destination.parent, delete=False) as out:
                temporary = Path(out.name)
                with image.open('rb') as source:
                    shutil.copyfileobj(source, out)
                out.flush(); os.fsync(out.fileno())
            os.link(temporary, destination)
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)
