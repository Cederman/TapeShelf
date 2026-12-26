#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Prepare versions and publish reviewed private releases from the release Mac."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tarfile
import tempfile

import build_info
import installer_image
import personal_backup as backup

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / '.build'
PLIST = ROOT / 'Diagnostics/Info.plist'
REPO = 'Cederman/TapeShelf'
REMOTE = 'https://github.com/Cederman/TapeShelf.git'
INSTALLER = 'TapeShelf.dmg'
ARCHIVE = 'TapeShelf-macOS-arm64.zip'
METADATA = 'TapeShelf-update.json'
SOURCES = 'TapeShelf-sources.tar.gz'
CHECKSUM = 'SHA256SUMS.txt'
VERSION = re.compile(r'[0-9]{1,5}\.[0-9]{1,5}(?:\.[0-9]{1,5})?\Z')
SOURCE_FILES = {
    'jellyfin-ffmpeg-8.1.3-1.tar.gz': '87bedcefc860cd234cdeddbebdcd3ce45aeedc81d0fbb258ed839ff778be3140',
    'libusb-1.0.30.tar.bz2': 'fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf',
}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def run(*args, capture=True, **kwargs):
    result = subprocess.run(list(map(str, args)), cwd=ROOT, check=True,
                            stdout=subprocess.PIPE if capture else None,
                            stderr=None, **kwargs)
    return result.stdout.decode().strip() if capture else ''


def info(path=PLIST):
    return plistlib.loads(path.read_bytes())


def version(value, path=None):
    path = path or PLIST
    require(bool(VERSION.fullmatch(value)), 'Use a version such as 0.22 or 0.22.1.')
    data = path.read_bytes()
    current = plistlib.loads(data)
    previous = current['CFBundleShortVersionString']
    def parts(v):
        x = tuple(map(int, v.split('.')))
        return x + (0,) * (3-len(x))
    require(bool(VERSION.fullmatch(previous)) and parts(value) > parts(previous), 'Version must increase.')
    number = int(current['CFBundleVersion']) + 1
    require(0 < number < 1_000_000_000, 'Invalid build number.')
    for key, new in (('CFBundleShortVersionString', value), ('CFBundleVersion', str(number))):
        pattern = rb'(<key>' + key.encode() + rb'</key>\s*<string>)[^<]*(</string>)'
        data, count = re.subn(pattern, lambda m: m[1] + new.encode() + m[2], data)
        require(count == 1, 'Expected one XML plist value for ' + key)
    updated = plistlib.loads(data)
    require(updated['CFBundleShortVersionString'] == value and updated['CFBundleVersion'] == str(number), 'Invalid updated plist.')
    path.write_bytes(data)
    print('Prepared version', value, 'build', number)


def gh_api(endpoint):
    return json.loads(run('gh', 'api', '--hostname', 'github.com', endpoint))


def private_repo():
    require(gh_api('user').get('login') == 'Cederman', 'Sign in to GitHub CLI as the owner of the release key.')
    repo = gh_api('repos/' + REPO)
    require(repo.get('private') is True and repo.get('full_name') == REPO and
            repo.get('node_id') == 'R_kgDOWhMXjw' and repo.get('permissions', {}).get('admin') is True and
            repo.get('owner', {}).get('login') == 'Cederman', 'Repository identity or privacy does not match.')


def preflight():
    require(run('git', 'branch', '--show-current') == 'main', 'Release requires main.')
    require(not run('git', 'status', '--porcelain=v1', '--untracked-files=all'), 'Commit or remove all changes before releasing.')
    require(run('git', 'remote', 'get-url', '--all', 'origin') == REMOTE, 'Origin must be ' + REMOTE)
    require(run('git', 'remote', 'get-url', '--push', '--all', 'origin') == REMOTE, 'Push URL must match origin.')
    commit = run('git', 'rev-parse', 'HEAD')
    require(bool(re.fullmatch('[0-9a-f]{40}', commit)), 'Invalid commit.')
    app = info()
    v = app.get('CFBundleShortVersionString', '')
    require(bool(VERSION.fullmatch(v)) and str(app.get('CFBundleVersion', '')).isdigit(), 'Invalid app version.')
    require(app.get('CFBundleIdentifier') == 'local.vhscapture.signalmonitor', 'Unexpected app identity.')
    private_repo()
    # Slurp makes all paginated responses one JSON array. Errors never mean absent.
    tags = json.loads(run('gh', 'api', '--hostname', 'github.com', '--paginate', '--slurp', 'repos/' + REPO + '/tags?per_page=100'))
    releases = json.loads(run('gh', 'api', '--hostname', 'github.com', '--paginate', '--slurp', 'repos/' + REPO + '/releases?per_page=100'))
    tag = 'v' + v
    require(not any(row.get('name') == tag for page in tags for row in page), 'Tag already exists.')
    require(not any(row.get('tag_name') == tag for page in releases for row in page), 'Release already exists.')
    return commit, tag, app


def source_bundle(target, commit, work):
    raw = work / 'tracked.tar'
    with raw.open('wb') as out:
        subprocess.run(['git', 'archive', '--format=tar', commit], cwd=ROOT, stdout=out, check=True)
    deps = BUILD / 'update-deps'
    with tarfile.open(target, 'w:gz') as dest, tarfile.open(raw, 'r:') as src:
        for member in src:
            require(not member.name.startswith('/') and '..' not in Path(member.name).parts, 'Unsafe source archive path.')
            require(member.isfile() or member.isdir(), 'Unexpected link or special file in source tree.')
            stream = src.extractfile(member) if member.isfile() else None
            dest.addfile(member, stream)
            if stream:
                stream.close()
        for name, expected in SOURCE_FILES.items():
            path = deps / name
            require(path.is_file() and not path.is_symlink() and backup.digest(path) == expected, 'Source archive failed verification: ' + name)
            entry = tarfile.TarInfo('third-party-sources/' + name)
            entry.size = path.stat().st_size
            with path.open('rb') as stream:
                dest.addfile(entry, stream)


def draft(tag, commit):
    # GitHub's "by tag" lookup is for published releases. A draft can exist
    # without any Git ref, and is only visible here to an authorised writer.
    found = [r for r in gh_api('repos/' + REPO + '/releases?per_page=100') if r.get('tag_name') == tag]
    require(len(found) == 1 and found[0].get('draft') is True and not found[0].get('prerelease') and
            found[0].get('target_commitish') == commit, 'Could not verify the draft and its commit.')
    return found[0]


def check_assets(release, files):
    assets = release.get('assets', [])
    expected = {p.name: (p.stat().st_size, 'sha256:' + backup.digest(p)) for p in files}
    require(len(files) == len(assets) == len(expected) and {a['name'] for a in assets} == set(expected),
            'Check the release filenames.')
    require(all(a.get('state') == 'uploaded' and (a.get('size'), a.get('digest')) == expected[a['name']]
                for a in assets), 'An uploaded file failed its size or checksum check.')


def release():
    commit, tag, app_info = preflight()
    notes = ROOT / 'RELEASE-NOTES.md'
    require(notes.is_file() and not notes.is_symlink() and notes.stat().st_size > 0, 'Add RELEASE-NOTES.md before publishing.')
    content = notes.read_text().strip()
    require(run('git', 'show', commit + ':RELEASE-NOTES.md') == content, 'Release notes must match the reviewed commit.')
    require('https://github.com/' + REPO + '/releases/download/' + tag + '/' + INSTALLER in content and
            'https://github.com/' + REPO + '/blob/' + tag + '/README.md#install-on-a-mac' in content,
            'Update the download link in RELEASE-NOTES.md for ' + tag + '.')
    run('make', 'test-updates', 'test-install', capture=False)
    run('make', '-B', 'personal-app', '.build/release-signer', 'TAPESHELF_RELEASE_COMMIT=' + commit, capture=False)
    signer = BUILD / 'release-signer'
    require(run(signer, 'public') == app_info.get('TapeShelfUpdatePublicKey'), 'Publisher key does not match the app.')
    run('python3', '-B', 'Packaging/fetch-tools.py', '--sources', capture=False)
    pointer = (BUILD / 'prepared-path').read_text().strip()
    stage = (ROOT / pointer).resolve()
    require(stage.is_relative_to(BUILD.resolve()) and stage.name == 'Tape Shelf.app' and stage.is_dir(), 'Invalid prepared app.')
    expected = {**app_info, build_info.SOURCE: {'release': True, 'commit': commit}}
    require(info(stage / 'Contents/Info.plist') == expected, 'Prepared app does not match the reviewed commit.')
    backup.verify(stage)
    original = backup.inventory(stage)
    with tempfile.TemporaryDirectory(prefix='publish-', dir=BUILD) as directory:
        work = Path(directory)
        archive = work / ARCHIVE
        run('/usr/bin/ditto', '-c', '-k', '--norsrc', '--keepParent', stage, archive, capture=False)
        backup.checked_zip(archive)
        run('/usr/bin/ditto', '-x', '-k', archive, work / 'check', capture=False)
        restored = work / 'check' / 'Tape Shelf.app'
        require(backup.inventory(restored) == original, 'App archive differs from the prepared app.')
        backup.verify(restored)
        run(restored / 'Contents/MacOS/evc-preview', '--verify-bundle', capture=False)
        meta = work / METADATA
        run(signer, 'sign', stage / 'Contents/Info.plist', archive, commit, meta, capture=False)
        source = work / SOURCES
        source_bundle(source, commit, work)
        installer = work / INSTALLER
        installer_image.create(stage, installer)
        files = [installer, archive, meta, source]
        sums = work / CHECKSUM
        sums.write_text(''.join(backup.digest(p) + '  ' + p.name + '\n' for p in files))
        files.append(sums)
        # Recheck the worktree, push URLs, release names and privacy after the build.
        require(preflight() == (commit, tag, app_info), 'Source changed during build.')
        run('git', '-c', 'credential.helper=', '-c', 'credential.helper=!gh auth git-credential',
            'push', 'origin', commit + ':refs/heads/main', capture=False)
        require(gh_api('repos/' + REPO + '/git/ref/heads/main').get('object', {}).get('sha') == commit,
                'Remote main differs from reviewed commit.')
        run('gh', 'release', 'create', tag, '--repo', 'github.com/' + REPO, '--target', commit,
            '--draft', '--title', 'Tape Shelf ' + tag[1:], '--notes-file', notes, *files, capture=False)
        release_info = draft(tag, commit)
        check_assets(release_info, files)
        private_repo()
        require(gh_api('repos/' + REPO + '/git/ref/heads/main').get('object', {}).get('sha') == commit, 'Remote main changed before publication.')
        require(run('git', 'rev-parse', 'HEAD') == commit and not run('git', 'status', '--porcelain=v1', '--untracked-files=all'), 'Source changed before publication.')
        # With no pre-existing tag, publishing a GitHub draft creates the
        # lightweight tag from target_commitish. Check both before and after.
        refs = gh_api('repos/' + REPO + '/git/matching-refs/tags/' + tag)
        require(all(r.get('object', {}).get('sha') == commit for r in refs if r.get('ref') == 'refs/tags/' + tag),
                'An unrelated tag was created while building.')
        require(draft(tag, commit) == release_info, 'The draft changed during validation.')
        run('gh', 'release', 'edit', tag, '--repo', 'github.com/' + REPO, '--draft=false', '--latest', capture=False)
        ref = gh_api('repos/' + REPO + '/git/ref/tags/' + tag).get('object', {})
        live = gh_api('repos/' + REPO + '/releases/latest')
        require(ref.get('type') == 'commit' and ref.get('sha') == commit and live.get('tag_name') == tag
                and live.get('id') == release_info.get('id') and live.get('draft') is False,
                'Check the published release and tag on GitHub.')
        check_assets(live, files)
        print('Published', tag, 'to', REPO)
        for file in (installer, archive):
            print(backup.digest(file), ' ', file.name)


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('release')
    v = commands.add_parser('version')
    v.add_argument('value')
    args = parser.parse_args()
    if args.command == 'version':
        version(args.value)
    else:
        release()


if __name__ == '__main__':
    main()
