#!/usr/bin/env python3
"""Read the mounted image and Finder records using only the standard library."""
import os
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import tempfile
import unittest

from install_test import INSTALLER, ReleaseServer, Sandbox, signature_holds

ROOT = Path(__file__).resolve().parents[2]


def run(*args, **kwargs):
    return subprocess.run(args, check=True, capture_output=True, text=True, **kwargs)


class FinderStore:
    def __init__(self, path):
        self.data = Path(path).read_bytes()
        if self.data[4:8] != b'Bud1':
            raise ValueError('Invalid Finder store header')
        offset, size = struct.unpack_from('>II', self.data, 8)
        self.buffer = self.data[offset + 4:offset + 4 + size]
        self.pos = 0
        count = self.integer()
        self.integer()
        self.offsets = [self.integer() for _ in range(count)]
        self.pos = 8 + ((count + 255) // 256) * 256 * 4
        table = {}
        for _ in range(self.integer()):
            name = self.take(self.take(1)[0]).decode('ascii')
            table[name] = self.integer()
        self.block(table['DSDB'])
        root = self.integer()
        self.records = {}
        self.node(root)

    def take(self, count):
        value = self.buffer[self.pos:self.pos + count]
        if len(value) != count:
            raise ValueError('Truncated Finder store')
        self.pos += count
        return value

    def integer(self):
        return struct.unpack('>I', self.take(4))[0]

    def block(self, number):
        address = self.offsets[number]
        offset = (address & ~31) + 4
        self.buffer = self.data[offset:offset + (1 << (address & 31))]
        self.pos = 0

    def node(self, number):
        self.block(number)
        last, count = self.integer(), self.integer()
        children = []
        for _ in range(count):
            if last:
                children.append(self.integer())
            name = self.take(self.integer() * 2).decode('utf-16be')
            code, kind = self.take(4).decode('ascii'), self.take(4)
            if kind == b'blob':
                value = self.take(self.integer())
            elif kind == b'ustr':
                value = self.take(self.integer() * 2).decode('utf-16be')
            elif kind in (b'long', b'shor'):
                value = self.integer()
            elif kind == b'bool':
                value = self.take(1)[0]
            elif kind in (b'comp', b'dutc'):
                value = self.take(8)
            elif kind == b'type':
                value = self.take(4)
            else:
                raise ValueError('Unknown Finder record type: ' + repr(kind))
            self.records[name, code] = value
        if last:
            children.append(last)
        for child in children:
            self.node(child)


class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if os.environ.get('MEUDOCK_DMG_READY') != '1':
            run(str(ROOT / 'scripts/make-dmg.sh'), cwd=ROOT)
        with (ROOT / 'Resources/Info.plist').open('rb') as file:
            cls.version = plistlib.load(file)['CFBundleShortVersionString']
        cls.image = ROOT / 'build' / f'MeuDock-{cls.version}.dmg'
        cls.temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.temp.cleanup)
        cls.volume = Path(cls.temp.name) / 'volume'
        cls.volume.mkdir()
        run('hdiutil', 'attach', str(cls.image), '-nobrowse', '-readonly', '-mountpoint', str(cls.volume))
        cls.addClassCleanup(lambda: run('hdiutil', 'detach', str(cls.volume)))

    def test_image_has_the_three_items(self):
        self.assertEqual({p.name for p in self.volume.iterdir() if not p.name.startswith('.')},
                         {'MeuDock.app', 'Applications', 'Read Me - Leia-me.txt'})
        self.assertTrue((self.volume / 'Applications').is_symlink())
        self.assertEqual(os.readlink(self.volume / 'Applications'), '/Applications')
        self.assertTrue((self.volume / 'MeuDock.app').is_dir())
        run('shasum', '-a', '256', '-c', self.image.name + '.sha256', cwd=self.image.parent)

    def test_items_fit_in_the_window(self):
        records = FinderStore(self.volume / '.DS_Store').records
        window = plistlib.loads(records['.', 'bwsp'])
        view = plistlib.loads(records['.', 'icvp'])
        bounds = list(map(float, re.findall(r'-?\d+(?:\.\d+)?', window['WindowBounds'])))
        self.assertEqual(len(bounds), 4)
        width, height = bounds[2], bounds[3] - 28
        icon, text = float(view['iconSize']), float(view['textSize'])
        self.assertGreater(icon, 0)
        self.assertGreater(text, 0)
        for name in ('MeuDock.app', 'Applications', 'Read Me - Leia-me.txt'):
            with self.subTest(item=name):
                x, y = struct.unpack_from('>II', records[name, 'Iloc'])
                label = name.removesuffix('.app')
                half_width = max(icon / 2, len(label) * text * 0.65 / 2) + 10
                self.assertGreaterEqual(x - half_width, 0)
                self.assertLessEqual(x + half_width, width)
                self.assertGreaterEqual(y - icon / 2 - 10, 0)
                self.assertLessEqual(y + icon / 2 + text * 1.5 + 10, height)

    def test_app_is_signed_with_the_certificate(self):
        match = re.search(r'^SIGNER="([0-9a-fA-F]{40})"$', (ROOT / 'scripts/install.sh').read_text(), re.M)
        self.assertIsNotNone(match)
        requirement = 'identifier "com.lucasruon.MeuDock" and certificate leaf = H"' + match[1].lower() + '"'
        run('codesign', '--verify', '--strict', str(self.volume / 'MeuDock.app'))
        run('codesign', '--verify', '--strict', '-R=' + requirement, str(self.volume / 'MeuDock.app'))

    def test_read_me_has_both_languages(self):
        text = (self.volume / 'Read Me - Leia-me.txt').read_text(encoding='utf-8')
        english, portuguese = text.split('\nPortuguês\n')
        commands = ('xattr -dr com.apple.quarantine /Applications/MeuDock.app',
                    '/Applications/MeuDock.app/Contents/MacOS/MeuDock --restore-native-dock')
        points = {
            'English': (english, 'not notarized by Apple', 'System Settings › Privacy & Security › Open Anyway',
                        "Apple's Dock disappears while MeuDock is running and comes back when you quit MeuDock.",
                        *commands),
            'Portuguese': (portuguese, 'não é notarizado pela Apple',
                           'Ajustes do Sistema › Privacidade e Segurança › Abrir Mesmo Assim',
                           'O Dock da Apple some enquanto o MeuDock está rodando e volta quando você encerra o MeuDock.',
                           *commands),
        }
        for language, (part, *expected) in points.items():
            for point in expected:
                with self.subTest(language=language, point=point):
                    self.assertIn(point, ' '.join(part.split()))
            # Each path and command is on a line of its own, ready to copy.
            for point in (expected[1], *commands):
                self.assertIn(point, [line.strip() for line in part.splitlines()])

    def test_quarantine_command_works(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / 'MeuDock.app'
            run('/bin/cp', '-R', str(self.volume / 'MeuDock.app'), str(app))
            for file in [app, *app.rglob('*')]:
                if not file.is_symlink():
                    run('/usr/bin/xattr', '-w', 'com.apple.quarantine', '0081;00000000;Test;', str(file))
            run('/usr/bin/xattr', '-dr', 'com.apple.quarantine', str(app))
            self.assertNotIn('com.apple.quarantine', run('/usr/bin/xattr', '-r', str(app)).stdout)

    def test_installer_accepts_this_image(self):
        signer = re.search(r'^SIGNER="([0-9a-fA-F]{40})"$', INSTALLER.read_text(), re.M)[1]
        with tempfile.TemporaryDirectory() as folder:
            places = [Path(folder) / name for name in ('sandbox', 'server')]
            for place in places:
                place.mkdir()
            sandbox = Sandbox(places[0])
            self.addCleanup(sandbox.close)
            server = ReleaseServer(places[1], version=self.version)
            self.addCleanup(server.close)
            checksum = self.image.with_name(self.image.name + '.sha256').read_text().split()[0]
            server.publish(self.image, checksum=checksum)
            result = sandbox.install(INSTALLER, server.url)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertTrue(signature_holds(sandbox.app, signer))
            self.assertEqual(len(sandbox.calls('open')), 1)
            self.assertEqual(sandbox.calls('tccutil'), [])


if __name__ == '__main__':
    unittest.main()
