#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Publisher checks use mock commands and disposable fixtures only."""
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'Packaging'))
spec = importlib.util.spec_from_file_location('publisher', ROOT / 'Packaging/publish.py')
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)


class PublisherTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.plist = self.root / 'Info.plist'
        self.data = {'CFBundleShortVersionString': '1.0', 'CFBundleVersion': '35',
                     'CFBundleIdentifier': 'local.vhscapture.signalmonitor', 'TapeShelfUpdatePublicKey': 'public'}
        self.plist.write_bytes(plistlib.dumps(self.data))

    def test_version_updates_only_version_and_build(self):
        publisher.version('1.1', self.plist)
        value = plistlib.loads(self.plist.read_bytes())
        self.assertEqual(value, {**self.data, 'CFBundleShortVersionString': '1.1', 'CFBundleVersion': '36'})
        for value in ('1.1', '0.20', 'v1.2', '1.2;bad', '1.2.1.1'):
            with self.assertRaises(SystemExit):
                publisher.version(value, self.plist)

    def test_repo_must_be_public_and_owned(self):
        good = {'private': False, 'visibility': 'public', 'full_name': publisher.REPO, 'owner': {'login': 'Cederman'},
                'node_id': 'R_kgDOWhMXjw', 'permissions': {'admin': True}}
        with patch.object(publisher, 'gh_api', side_effect=[{'login':'Cederman'}, good]):
            publisher.public_repo()
        for repo in ({**good, 'private': True}, {**good, 'visibility': 'internal'}, {**good, 'owner': {'login': 'other'}},
                     {**good, 'full_name': 'other/repo'}, {**good, 'permissions': {'admin': False}},
                     {**good, 'node_id': 'another'}):
            with patch.object(publisher, 'gh_api', side_effect=[{'login':'Cederman'}, repo]), self.assertRaises(SystemExit):
                publisher.public_repo()
        with patch.object(publisher, 'gh_api', side_effect=[{'login':'other'}, good]), self.assertRaises(SystemExit):
            publisher.public_repo()

    def test_preview_bundle_has_separate_consent_and_no_document_or_update_registration(self):
        source = plistlib.loads((ROOT / 'Diagnostics/Info.plist').read_bytes())
        self.assertNotIn('TapeShelfCapturePrototype', source)
        preview = source.copy()
        publisher.build_info.capture_prototype(preview)
        self.assertNotEqual(source['CFBundleIdentifier'], preview['CFBundleIdentifier'])
        self.assertTrue(preview['TapeShelfCapturePrototype'])
        self.assertEqual(preview['CFBundleExecutable'], source['CFBundleExecutable'])
        for key in ('NSCameraUsageDescription', 'NSMicrophoneUsageDescription'):
            self.assertTrue(preview[key])
            self.assertIn('press Record', source[key])
            self.assertNotIn('Record', preview[key])
        for key in ('TapeShelfUpdatePublicKey', 'CFBundleDocumentTypes', 'UTExportedTypeDeclarations'):
            self.assertIn(key, source)
            self.assertNotIn(key, preview)

    def test_both_bundles_require_capture_access_and_purpose_strings(self):
        source = plistlib.loads((ROOT / 'Diagnostics/Info.plist').read_bytes())
        grants = plistlib.loads((ROOT / 'Packaging/Capture.entitlements').read_bytes())
        preview = source.copy()
        publisher.build_info.capture_prototype(preview)
        for info in (source, preview):
            publisher.build_info.verify_capture(info, grants)
            for name in grants:
                with self.assertRaises(SystemExit):
                    publisher.build_info.verify_capture(info, {**grants, name: False})
            for key in ('NSCameraUsageDescription', 'NSMicrophoneUsageDescription'):
                with self.assertRaises(SystemExit):
                    publisher.build_info.verify_capture({**info, key: ' '}, grants)

    def test_build_identifies_local_changes_and_release_source(self):
        source = publisher.build_info.source
        self.assertEqual(source(self.root), {'release': False})
        with self.assertRaises(SystemExit):
            source(self.root, 'a' * 40)

        def git(*args):
            return subprocess.check_output(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                                            '-c', 'commit.gpgSign=false', '-c', 'core.hooksPath=/dev/null', *args],
                                           cwd=self.root, text=True).strip()

        git('init', '-q')
        git('add', 'Info.plist')
        git('commit', '-qm', 'Fixture')
        base = git('rev-parse', 'HEAD')
        self.assertEqual(source(self.root, base), {'release': True, 'commit': base})
        self.assertEqual(source(self.root), {'release': False, 'commit': base, 'modified': False, 'ancestors': []})
        guides = self.root / 'docs'
        guides.mkdir()
        (guides / 'RECORDING.md').write_text('Web guide')
        self.assertFalse(source(self.root)['modified'])
        for name in ('BRANDING.md', 'CAPTURE-LOG.md'):
            with self.subTest(guide=name):
                manual = guides / name
                manual.write_text('Bundled guide')
                self.assertTrue(source(self.root)['modified'])
                manual.unlink()
        (guides / 'RECORDING.md').unlink()
        folder = self.root / 'Library'
        folder.mkdir()
        self.assertEqual(source(folder), {'release': False})
        path = folder / 'Player.swift'
        path.write_text('fixture')
        self.assertTrue(source(self.root)['modified'])
        git('add', 'Library')
        self.assertTrue(source(self.root)['modified'])
        with self.assertRaises(SystemExit):
            source(self.root, base)
        git('commit', '-qm', 'Add player')
        tip = git('rev-parse', 'HEAD')
        self.assertEqual(source(self.root), {'release': False, 'commit': tip, 'modified': False, 'ancestors': [base]})
        with self.assertRaises(SystemExit):
            source(self.root, base)
        path.write_text('changed')
        self.assertTrue(source(self.root)['modified'])
        self.assertNotIn('Player.swift', str(source(self.root)))
        self.assertNotIn(str(self.root), str(source(self.root)))

    def test_preflight_fails_closed(self):
        base = {('git','branch','--show-current'): 'main',
                ('git','status','--porcelain=v1','--untracked-files=all'): '',
                ('git','remote','get-url','--all','origin'): publisher.REMOTE,
                ('git','remote','get-url','--push','--all','origin'): publisher.REMOTE,
                ('git','rev-parse','HEAD'): 'a'*40}
        def execute(*args, **kwargs):
            if args[0] == 'gh':
                return json.dumps([[]])
            return base[args]
        with patch.object(publisher, 'run', side_effect=execute), patch.object(publisher, 'public_repo'), patch.object(publisher, 'info', return_value=self.data), \
             patch.object(publisher, 'merged_release') as merged:
            self.assertEqual(publisher.preflight()[:2], ('a'*40, 'v1.0'))
            merged.assert_called_once_with('a'*40, 'v1.0')
            with patch.object(publisher, 'info', return_value={**self.data, 'CFBundleVersion': '34'}), self.assertRaises(SystemExit):
                publisher.preflight()
            for key, bad in [(('git','branch','--show-current'), 'work'),
                             (('git','status','--porcelain=v1','--untracked-files=all'), '?? file'),
                             (('git','remote','get-url','--all','origin'), 'https://other.invalid/repo'),
                             (('git','remote','get-url','--push','--all','origin'), publisher.REMOTE + '\nhttps://second.invalid/repo')]:
                old = base[key]; base[key] = bad
                with self.assertRaises(SystemExit): publisher.preflight()
                base[key] = old
        def collision(*args, **kwargs):
            if args[0] == 'gh':
                return json.dumps([[{'name':'v0.31'}]])
            return base[args]
        with patch.object(publisher, 'run', side_effect=collision), patch.object(publisher, 'public_repo'), patch.object(publisher, 'info', return_value=self.data), self.assertRaises(SystemExit):
            publisher.preflight()

    def test_release_requires_the_merged_tree_on_current_main(self):
        main = 'a' * 40
        head = 'b' * 40
        tree = 'c' * 40
        source = {'ref': 'release/v1.4', 'repo': {'full_name': publisher.REPO}, 'sha': head}
        good = {'merged_at': 'yesterday', 'merge_commit_sha': main, 'head': source,
                'base': {'ref': 'main'}, 'number': 11}
        ref = {'object': {'sha': main}}
        pulls = [good]
        remote_tree = {'tree': {'sha': tree}}

        def api(path):
            if path.endswith('/git/ref/heads/main'): return ref
            if path.endswith('/commits/' + main + '/pulls'): return pulls
            if path.endswith('/git/commits/' + head): return remote_tree
            raise AssertionError(path)

        with patch.object(publisher, 'gh_api', side_effect=api), patch.object(publisher, 'run', return_value=tree):
            publisher.merged_release(main, 'v1.4')
            for invalid in [[], [{**good, 'merged_at': None}], [{**good, 'merge_commit_sha': head}],
                            [{**good, 'head': {**source, 'ref': 'release/v1.3'}}],
                            [{**good, 'base': {'ref': 'other'}}],
                            [{**good, 'head': {**source, 'repo': None}}]]:
                pulls = invalid
                with self.assertRaises(SystemExit):
                    publisher.merged_release(main, 'v1.4')
            pulls = [good]
            remote_tree = {'tree': {'sha': 'd' * 40}}
            with self.assertRaisesRegex(SystemExit, 'tree'):
                publisher.merged_release(main, 'v1.4')
            ref = {'object': {'sha': head}}
            with self.assertRaisesRegex(SystemExit, 'main'):
                publisher.merged_release(main, 'v1.4')

    def test_release_pr_commits_only_reviewed_work_and_resumes(self):
        # Exercise the Git operations against a local, disposable remote.
        work = self.root / 'work'
        work.mkdir()
        remote = self.root / 'origin.git'
        def git(*args):
            return subprocess.check_output(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                                            '-c', 'commit.gpgSign=false', '-c', 'core.hooksPath=/dev/null', *args],
                                           cwd=work, text=True, stderr=subprocess.PIPE).strip()
        git('init', '-q', '-b', 'main')
        git('init', '--bare', '-q', str(remote))
        git('remote', 'add', 'origin', str(remote))
        (work / 'App').write_text('previous')
        git('add', 'App')
        git('commit', '-qm', 'Published')
        base = git('rev-parse', 'HEAD')
        git('push', '-q', 'origin', 'main')
        git('tag', 'old-private-tag')
        git('branch', 'unrelated')
        build = work / '.build'
        build.mkdir()
        (work / '.git/info/exclude').write_text('.build/\n')
        (build / 'pr-v1.4.md').write_text('Reviewed release description')
        changes = work / 'App'
        changes.write_text('reviewed')
        git('add', 'App')
        app = {**self.data, 'CFBundleShortVersionString': '1.4', 'CFBundleVersion': '39'}
        requests = []
        created = []

        def api(path):
            if path.endswith('/git/ref/heads/main'): return {'object': {'sha': base}}
            if '/pulls?' in path:
                if requests: requests[0]['head']['sha'] = git('--git-dir=' + str(remote), 'rev-parse', 'release/v1.4')
                return requests
            raise AssertionError(path)

        def execute(*args, **kwargs):
            if args[0] == 'git':
                return git(*args[1:])
            if args[:3] == ('gh', 'pr', 'create'):
                created.append(args)
                self.assertEqual(kwargs.get('input'), b'Reviewed release description')
                requests.append({'number': 12, 'head': {'ref': 'release/v1.4', 'repo': {'full_name': publisher.REPO}},
                                 'base': {'ref': 'main'}})
                return 'https://github.com/Cederman/TapeShelf/pull/12'
            raise AssertionError(args)

        with patch('builtins.print'), patch.multiple(publisher, ROOT=work, BUILD=build, REMOTE=str(remote)), \
             patch.object(publisher, 'public_repo'), patch.object(publisher, 'available_tag'), \
             patch.object(publisher, 'info', return_value=app), patch.object(publisher, 'gh_api', side_effect=api), \
             patch.object(publisher, 'run', side_effect=execute):
            with self.assertRaisesRegex(SystemExit, 'branch'):
                publisher.release_pr()
            git('switch', '-qc', 'release/v1.4')
            changes.write_text('late change')
            with self.assertRaisesRegex(SystemExit, 'unstaged'):
                publisher.release_pr()
            changes.write_text('reviewed')
            (work / 'New.swift').write_text('new')
            with self.assertRaisesRegex(SystemExit, 'untracked'):
                publisher.release_pr()
            self.assertEqual(git('rev-parse', 'HEAD'), base)
            git('add', 'New.swift')
            (build / 'private.txt').write_text('ignored')
            git('add', '--force', '.build/private.txt')
            with self.assertRaisesRegex(SystemExit, 'ignored'):
                publisher.release_pr()
            git('restore', '--staged', '.build/private.txt')
            expected = git('write-tree')
            publisher.release_pr()
            tip = git('rev-parse', 'HEAD')
            self.assertEqual(git('rev-parse', 'HEAD^{tree}'), expected)
            self.assertEqual(git('status', '--porcelain'), '')
            publisher.release_pr()
            self.assertEqual(git('rev-parse', 'HEAD'), tip)
            changes.write_text('follow-up')
            git('add', 'App')
            publisher.release_pr()
            self.assertNotEqual(git('rev-parse', 'HEAD'), tip)
            refs = git('ls-remote', '--refs', 'origin')
            self.assertEqual(set(refs.splitlines()), {base + '\trefs/heads/main',
                                                       git('rev-parse', 'HEAD') + '\trefs/heads/release/v1.4'})
            self.assertEqual(len(created), 1)
            self.assertEqual(created[0][created[0].index('--base')+1], 'main')
            self.assertEqual(created[0][created[0].index('--head')+1], 'release/v1.4')

    def test_source_bundle_checks_pinned_bytes(self):
        deps = self.root / 'update-deps'; deps.mkdir()
        raw_file = self.root / 'source.txt'; raw_file.write_text('reviewed')
        import hashlib
        data = b'upstream source'
        (deps / 'source.tar.gz').write_bytes(data)
        digest = hashlib.sha256(data).hexdigest()
        def archive(args, **kwargs):
            with tarfile.open(fileobj=kwargs['stdout'], mode='w|') as tar:
                tar.add(raw_file, arcname='source.txt')
        with patch.object(publisher, 'BUILD', self.root), patch.object(publisher, 'SOURCE_FILES', {'source.tar.gz': digest}), patch.object(publisher.subprocess, 'run', side_effect=archive):
            publisher.source_bundle(self.root / 'result.tar.gz', 'a'*40, self.root)
            with tarfile.open(self.root / 'result.tar.gz') as tar:
                self.assertEqual(set(tar.getnames()), {'source.txt', 'third-party-sources/source.tar.gz'})
            oid = hashlib.sha1(b'blob 8\0reviewed', usedforsecurity=False).hexdigest().encode()
            tree = b'100644 blob ' + oid + b'\tsource.txt\0'
            with patch.object(publisher.subprocess, 'check_output', return_value=tree):
                publisher.verify_sources(self.root / 'result.tar.gz', 'a'*40)
                raw_file.write_text('modified')
                publisher.source_bundle(self.root / 'modified.tar.gz', 'a'*40, self.root)
                with self.assertRaisesRegex(SystemExit, 'Changed source'):
                    publisher.verify_sources(self.root / 'modified.tar.gz', 'a'*40)
            with patch.object(publisher.subprocess, 'check_output', return_value=tree+tree.replace(b'source.txt', b'absent')):
                with self.assertRaisesRegex(SystemExit, 'Incomplete'):
                    publisher.verify_sources(self.root / 'result.tar.gz', 'a'*40)
            (deps / 'source.tar.gz').write_bytes(b'tampered')
            with self.assertRaises(SystemExit):
                publisher.source_bundle(self.root / 'bad.tar.gz', 'a'*40, self.root)

    def test_offline_dependencies_are_verified_before_use(self):
        dep = publisher.dependencies
        bundled = self.root / 'third-party-sources'
        bundled.mkdir()
        cache = self.root / 'cache'
        package = bundled / 'source.tar.gz'
        package.write_bytes(b'upstream source')
        pins = {package.name: ('https://example.invalid/', dep.digest(package))}
        with patch.multiple(dep, ROOT=self.root, CACHE=cache, SOURCES=pins), \
             patch.object(dep.subprocess, 'run', side_effect=AssertionError('Network request')):
            dep.sources()
            copy = cache / package.name
            self.assertEqual(copy.read_bytes(), package.read_bytes())
            copy.write_bytes(b'corrupt')
            with self.assertRaisesRegex(SystemExit, 'Unexpected cached'):
                dep.sources()
            copy.unlink()
            package.write_bytes(b'wrong')
            with self.assertRaisesRegex(SystemExit, 'verification'):
                dep.sources()
            package.unlink()
            with self.assertRaisesRegex(SystemExit, 'Missing source'):
                dep.sources()

    def test_release_checks_before_promotion(self):
        build = self.root / '.build'; build.mkdir()
        stage = build / 'prepared' / 'Tape Shelf.app'
        (stage / 'Contents').mkdir(parents=True)
        commit = 'a' * 40
        info = {**self.data, 'TapeShelfSource': {'release': True, 'commit': commit}}
        (stage / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        (build / 'release-path').write_text(str(stage))
        notes = ('https://github.com/Cederman/TapeShelf/releases/download/v1.0/TapeShelf.dmg\n'
                 'https://github.com/Cederman/TapeShelf/releases/download/v1.0/TapeShelf-sources.tar.gz\n'
                 'https://github.com/Cederman/TapeShelf/blob/v1.0/README.md#install-on-a-mac')
        (self.root / 'docs').mkdir()
        notes_path = self.root / 'docs/RELEASE-NOTES.md'
        notes_path.write_text(notes)
        calls = []
        uploaded = {}
        broken = [False]
        def execute(*args, **kwargs):
            args = tuple(map(str, args)); calls.append(args)
            if args[0].endswith('release-signer'):
                if args[1] == 'public': return 'public'
                Path(args[-1]).write_bytes(b'signed')
            elif args[:3] == ('/usr/bin/ditto', '-c', '-k'):
                Path(args[-1]).write_bytes(b'archive')
            elif args[:3] == ('/usr/bin/ditto', '-x', '-k'):
                pass
            elif args[:3] == ('gh', 'release', 'create'):
                self.assertEqual(args[args.index('--repo')+1], 'github.com/Cederman/TapeShelf')
                self.assertEqual(args[args.index('--notes-file')+1], str(notes_path))
                for name in (publisher.INSTALLER, publisher.ARCHIVE, publisher.METADATA, publisher.SOURCES, publisher.CHECKSUM):
                    path = next(Path(a) for a in args if Path(a).name == name)
                    uploaded[name] = (path.stat().st_size, 'sha256:' + publisher.backup.digest(path))
            elif args[:2] == ('git', 'show'):
                self.assertEqual(args[2], commit + ':docs/RELEASE-NOTES.md')
                return notes
            elif args[:3] == ('git', 'rev-parse', 'HEAD'):
                return commit
            return ''
        def api(path):
            assets = [{'name': name, 'state': 'uploaded', 'size': size,
                       'digest': ('sha256:wrong' if broken[0] and name == publisher.INSTALLER else digest)}
                      for name, (size, digest) in uploaded.items()]
            if '/releases?' in path:
                return [{'id':10, 'draft': True, 'tag_name': 'v1.0', 'target_commitish': commit,
                        'assets': assets}]
            if '/git/matching-refs/' in path: return []
            if '/releases/latest' in path: return {'id':10, 'draft':False,'tag_name':'v1.0', 'assets': assets}
            if '/git/ref/tags/' in path: return {'object': {'type': 'commit', 'sha': commit}}
            if '/git/ref/heads/' in path: return {'object': {'sha': commit}}
            raise AssertionError(path)
        def sources(target, unused_commit, work): target.write_bytes(b'sources')
        with patch('builtins.print'), patch.multiple(publisher, ROOT=self.root, BUILD=build), \
             patch.object(publisher, 'preflight', return_value=(commit, 'v1.0', self.data)), \
             patch.object(publisher, 'public_repo'), patch.object(publisher, 'run', side_effect=execute), \
             patch.object(publisher, 'gh_api', side_effect=api), patch.object(publisher, 'source_bundle', side_effect=sources), \
             patch.object(publisher, 'verify_sources'), patch.object(publisher.backup, 'verify'), \
             patch.object(publisher.backup, 'inventory', return_value={}), \
             patch.object(publisher.installer_image, 'create', side_effect=lambda app, dest: dest.write_bytes(b'dmg')), \
             patch.object(publisher.backup, 'checked_zip'):
            with patch.object(publisher, 'reviewed', return_value=(commit, 'v1.0', self.data)), \
                 patch.object(publisher, 'preflight', side_effect=AssertionError('Remote preflight')), \
                 patch.object(publisher, 'gh_api', side_effect=AssertionError('Remote API')):
                publisher.release(prepare=True)
                self.assertFalse(any(c[0] == 'gh' or 'push' in c for c in calls))
                self.assertTrue(any('--verify-candidate' in c for c in calls))
                candidate = build / 'candidates' / ('v1.0-' + commit)
                self.assertEqual({p.name for p in candidate.iterdir()}, {
                    publisher.INSTALLER, publisher.ARCHIVE, publisher.METADATA, publisher.SOURCES, publisher.CHECKSUM})
                with self.assertRaisesRegex(SystemExit, 'already exists'):
                    publisher.release(prepare=True)
            calls.clear()
            publisher.release()
            self.assertTrue(any('TAPESHELF_RELEASE_COMMIT=' + commit in c for c in calls if c[0] == 'make'))
            self.assertTrue(any(c[:3] == ('gh', 'release', 'edit') for c in calls))
            self.assertFalse(any('push' in c for c in calls))
            calls.clear(); broken[0] = True
            with self.assertRaisesRegex(SystemExit, 'checksum'):
                publisher.release()
            self.assertFalse(any(c[:3] == ('gh', 'release', 'edit') for c in calls))
            calls.clear()
            (stage / 'Contents/Info.plist').write_bytes(plistlib.dumps(self.data))
            with self.assertRaisesRegex(SystemExit, 'reviewed commit'):
                publisher.release()
            self.assertFalse(any('push' in c for c in calls))


if __name__ == '__main__':
    unittest.main()
