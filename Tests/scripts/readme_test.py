#!/usr/bin/env python3
"""Check the two READMEs: same sections, linked to each other, captures, installation and licenses."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
READMES = {'en': 'README.md', 'pt-BR': 'README.pt-BR.md'}
SECTIONS = {
    'en': ['What it is', 'Features', 'Installation', 'First launch', 'Permissions',
           "How Apple's Dock comes back", 'Privacy', 'Updates and uninstall', 'Build and test', 'Licenses'],
    'pt-BR': ['O que é', 'Recursos', 'Instalação', 'Primeira abertura', 'Permissões',
              'Como o Dock da Apple volta', 'Privacidade', 'Atualizar e desinstalar', 'Compilar e testar', 'Licenças'],
}
# Frequent words that belong to one language only.
COMMON_WORDS = {
    'en': {'the', 'and', 'is', 'of', 'with', 'you', 'it', 'to', 'when', 'for'},
    'pt-BR': {'o', 'os', 'um', 'uma', 'de', 'da', 'que', 'com', 'não', 'para', 'você', 'quando'},
}
NOT_PUBLIC = {'en': 'There is no public version yet', 'pt-BR': 'Ainda não há versão pública'}
INSTALL_COMMAND = 'curl -fsSL https://github.com/LucasRuon/MeuDock/releases/latest/download/install.sh | bash'
RELEASE_LINK = '](https://github.com/LucasRuon/MeuDock/releases/latest)'
BUILD_COMMAND = './scripts/build-app.sh --install'
# What the license section says before anything else.
OWN_LICENSE = {
    'en': "MeuDock's own code is under the [MIT License](LICENSE). Third-party components keep their own licenses.",
    'pt-BR': 'O código próprio do MeuDock está sob a [licença MIT](LICENSE). '
             'Os componentes de terceiros mantêm as licenças deles.',
}
NO_LICENSE = {
    'en': "No license has been chosen yet for MeuDock's own code",
    'pt-BR': 'O código do próprio MeuDock ainda não tem licença escolhida',
}
MIT_LICENSE = """MIT License

Copyright (c) 2026 Lucas Ruon

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""
# What the documentation says MeuDock does to Apple's Dock besides hiding it, and that it is all undone.
DOCK_CHANGES = {
    'en': {
        'shrinks it': r'\bshrinks\b',
        'turns off its magnification': r'\bturns off (its |the |Apple\'s Dock )?magnification\b',
        'moves it to the edge of MeuDock': r'\b(MeuDock\'s edge|edge of MeuDock)\b',
        'restores all of it': r'\b(all of (it|this|that)|everything)\b[^.:]*\b(restored|given back)\b',
    },
    'pt-BR': {
        'shrinks it': r'\bencolhe\b',
        'turns off its magnification': r'\bdesliga a ampliação\b',
        'moves it to the edge of MeuDock': r'\bborda do MeuDock\b',
        'restores all of it': r'\btudo( isso)?\b[^.:]*\b(devolvido|restaurado)\b',
    },
}
# The paragraph of the site about the way back, in each language.
SITE_BACK_INTRO = {
    'en': ('site/index.html', r'data-i18n="back_intro">(.*?)</p>'),
    'pt-BR': ('site/pt.js', r"'back_intro': '((?:\\.|[^'\\])*)'"),
}
# Every setting of Apple's Dock that MeuDock writes, then the restart that applies their removal.
DOCK_RECOVERY = [f'defaults delete com.apple.dock {key}'
                 for key in ('autohide-delay', 'autohide', 'tilesize', 'magnification', 'orientation')]
DOCK_RESTART = 'killall Dock'
PNG_SIGNATURE = b'\x89PNG\r\n\x1a\n'
FENCE = re.compile(r'^```.*?^```', re.M | re.S)


def read(language):
    return (ROOT / READMES[language]).read_text(encoding='utf-8')


def sections(text):
    """Return (heading, body) for each level two heading, ignoring code blocks."""
    lines = []
    fenced = False
    for line in text.splitlines():
        if line.startswith('```'):
            fenced = not fenced
        if line.startswith('## ') and not fenced:
            lines.append((line[3:].strip(), []))
        elif lines:
            lines[-1][1].append(line)
    return [(heading, '\n'.join(body)) for heading, body in lines]


def prose(body):
    """Drop code, images and link targets, which carry no language."""
    body = FENCE.sub(' ', body)
    body = re.sub(r'`[^`]*`|!\[[^\]]*\]\([^)]*\)|<[^>]*>', ' ', body)
    return re.sub(r'\]\([^)]*\)', ']', body)


def images(text):
    """Return the path of every image, written as Markdown or as HTML."""
    return re.findall(r'!\[[^\]]*\]\(([^)\s]+)', text) + re.findall(r'<img\b[^>]*?\bsrc="([^"]+)"', text)


class ReadmeTests(unittest.TestCase):
    def test_same_sections_in_both_languages(self):
        for language, expected in SECTIONS.items():
            found = sections(read(language))
            self.assertEqual([heading for heading, _ in found], expected, READMES[language])
            other = next(name for name in SECTIONS if name != language)
            introduction = ('introduction', re.split(r'^## ', read(language), flags=re.M)[0].split('\n', 1)[1])
            for heading, body in [introduction, *found]:
                words = re.findall(r'[^\W\d_]+', prose(body).lower())
                own = sum(word in COMMON_WORDS[language] for word in words)
                foreign = sum(word in COMMON_WORDS[other] for word in words)
                self.assertGreater(own, foreign, f'{READMES[language]}: {heading}')
                # A paragraph, list item or table row in the other language does not hide in its section.
                for line in prose(body).splitlines():
                    words = re.findall(r'[^\W\d_]+', line.lower())
                    own = sum(word in COMMON_WORDS[language] for word in words)
                    foreign = sum(word in COMMON_WORDS[other] for word in words)
                    self.assertGreaterEqual(own, foreign, f'{READMES[language]}: {line}')

    def test_first_line_links_to_the_other(self):
        for language, name in READMES.items():
            other = next(file for file in READMES.values() if file != name)
            self.assertIn(f']({other})', read(language).splitlines()[0], name)

    def test_captures_exist_in_each_language(self):
        names = {}
        for language, readme in READMES.items():
            paths = images(read(language))
            self.assertTrue(paths, f'{readme} shows no capture')
            folder = f'docs/images/{language}/'
            for path in paths:
                self.assertTrue(path.startswith(folder), f'{readme}: {path} is outside {folder}')
                self.assertTrue((ROOT / path).is_file(), f'{readme}: {path} does not exist')
                self.assertEqual((ROOT / path).read_bytes()[:8], PNG_SIGNATURE, f'{path} is not a PNG')
            names[language] = sorted(path[len(folder):] for path in paths)
        self.assertEqual(names['en'], names['pt-BR'])
        for name in names['en']:
            english, portuguese = ((ROOT / f'docs/images/{language}/{name}').read_bytes() for language in READMES)
            self.assertNotEqual(english, portuguese, f'{name} is the same in both languages')

    def test_install_section_offers_the_release(self):
        for language, readme in READMES.items():
            body = dict(sections(read(language)))[SECTIONS[language][2]]
            for offer in (INSTALL_COMMAND, RELEASE_LINK, BUILD_COMMAND):
                self.assertIn(offer, body, readme)
            # Terminal first, then the disk image, then the source.
            self.assertLess(body.index(INSTALL_COMMAND), body.index(RELEASE_LINK), readme)
            self.assertLess(body.index(RELEASE_LINK), body.index(BUILD_COMMAND), readme)
        for name in [*READMES.values(), 'site/index.html', 'site/pt.js']:
            content = (ROOT / name).read_text(encoding='utf-8').lower()
            for phrase in NOT_PUBLIC.values():
                self.assertNotIn(phrase.lower(), content, name)

    def test_says_what_changes_in_apples_dock(self):
        for language, readme in READMES.items():
            name, pattern = SITE_BACK_INTRO[language]
            intro = re.search(pattern, (ROOT / name).read_text(encoding='utf-8'))
            self.assertIsNotNone(intro, f'{name} has no back_intro')
            section = dict(sections(read(language)))[SECTIONS[language][5]]
            for place, text in ((readme, section), (name, intro.group(1).replace("\\'", "'"))):
                for fact, expected in DOCK_CHANGES[language].items():
                    self.assertRegex(text, expected, f'{place} does not say that MeuDock {fact}')

            blocks = [block.splitlines()[1:-1] for block in FENCE.findall(read(language))]
            manual = [lines for lines in blocks if any('com.apple.dock' in line for line in lines)]
            self.assertEqual(len(manual), 1, f'{readme}: one block of manual Dock commands')
            commands = manual[0]
            for command in [*DOCK_RECOVERY, DOCK_RESTART]:
                self.assertIn(command, commands, readme)
            for command in DOCK_RECOVERY:
                self.assertLess(commands.index(command), commands.index(DOCK_RESTART), f'{readme}: {command}')

    def test_license_section_says_mit(self):
        for language, readme in READMES.items():
            body = dict(sections(read(language)))[SECTIONS[language][-1]]
            self.assertTrue(body.strip().startswith(OWN_LICENSE[language]), readme)
            self.assertNotIn(NO_LICENSE[language], read(language), readme)

    def test_license_is_mit(self):
        self.assertEqual((ROOT / 'LICENSE').read_text(encoding='utf-8'), MIT_LICENSE)


if __name__ == '__main__':
    unittest.main()
