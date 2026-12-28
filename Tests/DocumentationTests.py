#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Check local Markdown links in a checkout or source download."""
import os
from pathlib import Path
import re
import unittest
from urllib.parse import unquote, urlsplit


ROOT = Path(__file__).resolve().parents[1]


def headings(text):
    for label in re.findall(r'^#+ +(.+)$', text, re.MULTILINE):
        yield re.sub(r'[^\w -]', '', label.lower()).replace(' ', '-')


class DocumentationTests(unittest.TestCase):
    def test_links(self):
        guides = [ROOT / name for name in ('README.md', 'AGENTS.md', 'CONTRIBUTING.md')]
        for folder in ('docs', 'Artwork', 'Packaging', 'Vendor/libevc', '.github'):
            guides.extend((ROOT / folder).glob('*.md'))
        pages = {path: path.read_text() for path in guides}
        anchors = {path: set(headings(text)) for path, text in pages.items()}
        count = 0
        for path, text in pages.items():
            for link in re.findall(r'\]\(([^)]+)\)', text):
                url = urlsplit(link)
                if url.scheme or url.netloc:
                    continue
                with self.subTest(page=str(path.relative_to(ROOT)), link=link):
                    target = path.parent / unquote(url.path) if url.path else path
                    relative = Path(os.path.normpath(target)).relative_to(ROOT)
                    # Check spelling even on a case-insensitive Mac.
                    target = ROOT
                    for part in relative.parts:
                        self.assertIn(part, os.listdir(target))
                        target = target / part
                    if url.fragment:
                        self.assertIn(unquote(url.fragment), anchors[target])
                    count += 1
        print(f'Checked {count} local links in {len(pages)} Markdown files.')

    def test_public_destinations(self):
        for name, required in {
            'README.md': {'install-on-a-mac', 'build-from-source'},
            'docs/HARDWARE.md': {'record-a-test-movie', 'adding-a-capture-adapter'},
            'docs/DEVELOPMENT.md': {'what-the-tests-need-to-protect'},
            'CONTRIBUTING.md': {'choose-a-check-that-can-fail'},
        }.items():
            with self.subTest(page=name):
                self.assertLessEqual(required, set(headings((ROOT / name).read_text())))

    def test_bundled_guides_stand_alone(self):
        for name in ('docs/CAPTURE-LOG.md', 'docs/BRANDING.md', 'Packaging/Notices.md'):
            for link in re.findall(r'\]\(([^)]+)\)', (ROOT / name).read_text()):
                self.assertTrue(urlsplit(link).scheme or link.startswith('#'), (name, link))


if __name__ == '__main__':
    unittest.main()
