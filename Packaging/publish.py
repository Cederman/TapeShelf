#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Prepare a local candidate or publish a reviewed build to the public repository."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tarfile
import tempfile

import build_info
import dependencies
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
SOURCE_FILES = {name: pin for name, (_, pin) in dependencies.SOURCES.items()}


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
    require(bool(VERSION.fullmatch(value)), 'Use a version such as 1.1 or 1.1.1.')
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


def public_repo():
    require(gh_api('user').get('login') == 'Cederman', 'Sign in to GitHub CLI as the owner of the release key.')
    repo = gh_api('repos/' + REPO)
    require(repo.get('private') is False and repo.get('visibility') == 'public' and repo.get('full_name') == REPO and
            repo.get('node_id') == 'R_kgDOWhMXjw' and repo.get('permissions', {}).get('admin') is True and
            repo.get('owner', {}).get('login') == 'Cederman', 'Publication requires the public Tape Shelf repository and owner access. Use make prepare-release for a local candidate.')


def check_origin():
    require(run('git', 'remote', 'get-url', '--all', 'origin') == REMOTE, 'Origin must be ' + REMOTE)
    require(run('git', 'remote', 'get-url', '--push', '--all', 'origin') == REMOTE, 'Push URL must match origin.')


def app_version():
    app = info()
    v = app.get('CFBundleShortVersionString', '')
    require(bool(VERSION.fullmatch(v)) and str(app.get('CFBundleVersion', '')).isdigit(), 'Invalid app version.')
    require(app.get('CFBundleIdentifier') == 'local.vhscapture.signalmonitor', 'Unexpected app identity.')
    require(int(v.split('.')[0]) >= 1 and int(app['CFBundleVersion']) >= 35, 'The public series starts at 1.0, build 35.')
    return 'v' + v, app


def reviewed(branch='main'):
    require(run('git', 'branch', '--show-current') == branch, 'Release requires ' + branch + '.')
    require(not run('git', 'status', '--porcelain=v1', '--untracked-files=all'), 'Review all changes before releasing.')
    check_origin()
    commit = run('git', 'rev-parse', 'HEAD')
    require(bool(re.fullmatch('[0-9a-f]{40}', commit)), 'Invalid commit.')
    return commit, *app_version()


def available_tag(tag):
    # Slurp makes all paginated responses one JSON array. Errors never mean absent.
    tags = json.loads(run('gh', 'api', '--hostname', 'github.com', '--paginate', '--slurp', 'repos/' + REPO + '/tags?per_page=100'))
    releases = json.loads(run('gh', 'api', '--hostname', 'github.com', '--paginate', '--slurp', 'repos/' + REPO + '/releases?per_page=100'))
    if tag == 'v1.0':
        require(not any(tags) and not any(releases), 'Check the release and tag history before the first public release.')
    require(not any(row.get('name') == tag for page in tags for row in page), 'Tag already exists.')
    require(not any(row.get('tag_name') == tag for page in releases for row in page), 'Release already exists.')


def remote_main():
    sha = gh_api('repos/' + REPO + '/git/ref/heads/main')['object']['sha']
    require(bool(re.fullmatch('[0-9a-f]{40}', sha)), 'Check the main branch on GitHub.')
    return sha


def from_release_branch(pull, branch):
    head = pull.get('head') or {}
    return (head.get('ref') == branch and (head.get('repo') or {}).get('full_name') == REPO
            and pull.get('base', {}).get('ref') == 'main')


def release_pr():
    tag, app = app_version()
    branch = 'release/' + tag
    require(run('git', 'branch', '--show-current') == branch, 'Use the release branch ' + branch + '.')
    check_origin()
    require(not run('git', 'diff', '--name-only', '--'), 'Review the unstaged changes before opening the pull request.')
    require(not run('git', 'ls-files', '--others', '--exclude-standard'), 'Review the untracked files before opening the pull request.')
    require(not run('git', 'ls-files', '--cached', '--ignored', '--exclude-standard'), 'Check the ignored files in the index.')
    description = BUILD / ('pr-' + tag + '.md')
    require(description.is_file() and not description.is_symlink(), 'Fill in the pull request template at ' + str(description))
    body = description.read_bytes()
    require(body.strip() and b'<!--' not in body, 'Complete the pull request description and remove the prompts.')
    public_repo()
    available_tag(tag)
    base = remote_main()
    run('git', 'merge-base', '--is-ancestor', base, 'HEAD')
    run('git', 'diff', '--cached', '--check', base)
    tree = run('git', 'write-tree')
    require(tree != run('git', 'rev-parse', base + '^{tree}'), 'There are no release changes compared with main.')
    title = 'Release Tape Shelf ' + tag[1:] + ' (build ' + app['CFBundleVersion'] + ')'
    if tree != run('git', 'rev-parse', 'HEAD^{tree}'):
        run('git', 'commit', '-m', title, capture=False)
    commit, current, _ = reviewed(branch)
    require(current == tag and run('git', 'rev-parse', commit + '^{tree}') == tree,
            'The commit differs from the staged files. Review it before pushing.')

    # A retry can follow a successful push or an interrupted PR creation.
    endpoint = 'repos/' + REPO + '/pulls?state=open&base=main&head=Cederman:' + branch
    pulls = gh_api(endpoint)
    require(len(pulls) <= 1 and all(from_release_branch(pr, branch) for pr in pulls), 'Check the existing pull requests.')
    require(remote_main() == base, 'GitHub main changed. Update the release branch and repeat the checks.')
    run('git', '-c', 'credential.helper=', '-c', 'credential.helper=!gh auth git-credential',
        'push', '--no-follow-tags', 'origin', commit + ':refs/heads/' + branch, capture=False)
    if not pulls:
        run('gh', 'pr', 'create', '--repo', 'github.com/' + REPO, '--base', 'main', '--head', branch,
            '--title', title, '--body-file', '-', input=body, capture=False)
    pulls = gh_api(endpoint)
    require(len(pulls) == 1 and from_release_branch(pulls[0], branch) and pulls[0]['head']['sha'] == commit,
            'Check that the pull request shows the latest commit before merging.')
    print('Review https://github.com/' + REPO + '/pull/' + str(pulls[0]['number']), 'at', commit)


def merged_release(commit, tag):
    require(remote_main() == commit, 'Update local main to the merged commit on GitHub before publishing.')
    pulls = gh_api('repos/' + REPO + '/commits/' + commit + '/pulls')
    merged = [pr for pr in pulls if pr.get('merged_at') and pr.get('merge_commit_sha') == commit
              and from_release_branch(pr, 'release/' + tag)]
    require(len(merged) == 1, 'Merge the release/' + tag + ' pull request into main before publishing.')
    head = merged[0]['head']['sha']
    source = gh_api('repos/' + REPO + '/git/commits/' + head)
    require(source['tree']['sha'] == run('git', 'rev-parse', commit + '^{tree}'),
            'The merged tree differs from the release pull request. Review the changes before publishing.')


def preflight():
    commit, tag, app = reviewed()
    public_repo()
    available_tag(tag)
    merged_release(commit, tag)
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


def verify_sources(target, commit):
    # git archive can omit or transform files through export attributes.
    # Compare the finished download with the Git objects, including file modes.
    tree = subprocess.check_output(['git', 'ls-tree', '-rz', commit], cwd=ROOT)
    expected = {}
    for row in tree.rstrip(b'\0').split(b'\0'):
        fields, path = row.split(b'\t', 1)
        mode, kind, oid = fields.split()
        require(kind == b'blob' and mode in (b'100644', b'100755'), 'Unexpected source file type.')
        expected[path.decode()] = (oid.decode(), mode == b'100755')
    deps = {'third-party-sources/' + name: pin for name, pin in SOURCE_FILES.items()}
    with tarfile.open(target, 'r:gz') as package:
        for item in package:
            if item.isdir():
                continue
            require(item.isfile(), 'Unexpected item in source download.')
            with package.extractfile(item) as stream:
                if item.name in deps:
                    require(hashlib.file_digest(stream, 'sha256').hexdigest() == deps.pop(item.name),
                            'Dependency source mismatch: ' + item.name)
                else:
                    require(item.name in expected, 'Unexpected source: ' + item.name)
                    oid, executable = expected.pop(item.name)
                    blob = b'blob %d\0' % item.size + stream.read()
                    require(hashlib.sha1(blob, usedforsecurity=False).hexdigest() == oid and
                            bool(item.mode & 0o111) == executable, 'Changed source: ' + item.name)
    require(not expected and not deps, 'Incomplete source download.')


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


def release(*, prepare=False):
    check = reviewed if prepare else preflight
    commit, tag, app_info = check()
    candidate = BUILD / 'candidates' / (tag + '-' + commit)
    if prepare:
        require(not candidate.exists(), 'A candidate for this commit already exists at ' + str(candidate))
    notes_path = 'docs/RELEASE-NOTES.md'
    notes = ROOT / notes_path
    require(notes.is_file() and not notes.is_symlink() and notes.stat().st_size > 0, f'Add {notes_path} before publishing.')
    content = notes.read_text().strip()
    require(run('git', 'show', commit + ':' + notes_path) == content, 'Release notes must match the reviewed commit.')
    require('https://github.com/' + REPO + '/releases/download/' + tag + '/' + INSTALLER in content and
            'https://github.com/' + REPO + '/releases/download/' + tag + '/' + SOURCES in content and
            'https://github.com/' + REPO + '/blob/' + tag + '/README.md#install-on-a-mac' in content,
            f'Update the download link in {notes_path} for {tag}.')
    run('make', '-B', 'test-updates', 'test-install', '.build/release-signer', capture=False)
    signer = BUILD / 'release-signer'
    require(run(signer, 'public') == app_info.get('TapeShelfUpdatePublicKey'), 'Publisher key does not match the app.')
    run('python3', '-B', 'Packaging/dependencies.py', '--rebuild', capture=False)
    run('make', '-B', 'personal-app', 'APP_LIBUSB=.build/portable', 'TAPESHELF_RELEASE_COMMIT=' + commit, capture=False)
    pointer = (BUILD / 'release-path').read_text().strip()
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
        verify_sources(source, commit)
        installer = work / INSTALLER
        installer_image.create(stage, installer)
        files = [installer, archive, meta, source]
        sums = work / CHECKSUM
        sums.write_text(''.join(backup.digest(p) + '  ' + p.name + '\n' for p in files))
        files.append(sums)
        run(BUILD / 'update-tests', '--verify-candidate', work, commit, capture=False)
        require(check() == (commit, tag, app_info), 'Source changed during build.')
        if prepare:
            # Only the five checked deliverables leave this temporary directory.
            ready = work / 'candidate'
            ready.mkdir(mode=0o700)
            for path in files:
                path.rename(ready / path.name)
            candidate.parent.mkdir(exist_ok=True)
            ready.rename(candidate)
            print('Prepared locally at', candidate)
            return
        # The second preflight checked the merged commit after building.
        run('gh', 'release', 'create', tag, '--repo', 'github.com/' + REPO, '--target', commit,
            '--draft', '--title', 'Tape Shelf ' + tag[1:], '--notes-file', notes, *files, capture=False)
        release_info = draft(tag, commit)
        check_assets(release_info, files)
        public_repo()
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
        for file in files:
            print(backup.digest(file), ' ', file.name)


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('pr')
    commands.add_parser('prepare')
    commands.add_parser('release')
    v = commands.add_parser('version')
    v.add_argument('value')
    args = parser.parse_args()
    if args.command == 'version':
        version(args.value)
    elif args.command == 'pr':
        release_pr()
    else:
        release(prepare=args.command == 'prepare')


if __name__ == '__main__':
    main()
