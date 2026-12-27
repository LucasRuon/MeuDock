#!/usr/bin/env python3
"""Check compiler-extracted English source strings against Portuguese translations."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import unicodedata

ROOT = Path(__file__).resolve().parent.parent
# Remove only these texts before checking the rest of a source line.
SOURCE_TEXT_EXCEPTIONS = (
    'Português (Brasil)',  # Native language picker label.
    'Café',  # The same music style name in both languages.
)
FILE_TEXT_EXCEPTIONS = {
    'Sources/MeuDock/DockAppActions.swift': (
        '"nova janela"',  # Recognize another app's Portuguese menu.
        '"nova janela do finder"',  # Recognize Finder's Portuguese menu.
        '"nova janela de visualiza\u00e7\u00e3o"',  # Recognize its viewer menu.
        '"janela"',  # Recognize the window shortcut fallback.
        '"novo"',  # Recognize the new-item shortcut fallback.
    ),
    'Sources/MeuDock/CustomWidgetTemplates.swift': (  # Recognize scripts that earlier versions wrote.
        '"# Gerado pelo MeuDock: a \u00faltima execu\u00e7\u00e3o do Actions de $MEUDOCK_REPO."',
        '"# Gerado pelo MeuDock: a situa\u00e7\u00e3o de cada workflow do Actions de $MEUDOCK_REPO."',
        '"# Gerado pelo MeuDock: confere se $MEUDOCK_URL responde e em quanto tempo."',
    ),
    'Tests/MeuDockTests/ClockTests.swift': ('S\u00e3o Paulo',),  # City name.
    'Tests/MeuDockTests/LanguageTests.swift': ('S\u00e3o Paulo',),  # City searched in both languages.
    'scripts/check-strings.py': (
        r'\b(?:que|para|uma|dos|sem|quando)\b',  # Detector vocabulary only.
    ),
}
# In these files only quoted data may be in Portuguese: comments, names, test names and logs are still checked.
QUOTED_TEXT_EXCEPTIONS = {
    'scripts/release-notes.py',  # Bilingual release text.
    'Tests/scripts/release_test.py',  # Expected release text.
    'Tests/scripts/install_test.py',  # Expected installer text.
    'Tests/scripts/dmg_test.py',  # Expected image text.
    'Tests/MeuDockTests/PortugueseSamples.swift',  # Expected Portuguese demo data.
    'Tests/scripts/readme_test.py',  # Expected Portuguese README texts.
    'Tests/scripts/check_strings_test.py',  # Portuguese detector fixtures.
    'Tests/scripts/site_test.py',  # Expected Portuguese site texts.
    'Tests/scripts/permissions-reference.json',  # Expected bilingual permission data only.
}
# In these files only the values of a dictionary, one `key: "value"` per line, may be in Portuguese.
DICTIONARY_FILES = {'site/pt.js': 'window.MeuDockPT = {'}  # Its first line; a line that starts with } ends it.
SOURCE_FILE_EXCEPTIONS = {
    'scripts/proxima-fase.zsh',  # Internal phase workflow.
    'scripts/revisar-pr.zsh',  # Internal review workflow.
}
QUOTED = re.compile(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'')
# A comment, a docstring, or the text of a test name or log, quotes included.
NOT_DATA = re.compile(r'""".*|(?P<data>' + QUOTED.pattern + r')|/[/*].*|#(?!"|expect|require).*|(?:@Test|@Suite|\bprint|\bNSLog)\(.*')
SOURCE_PLACES = ('Sources', 'Tests', 'scripts', '.github', 'Package.swift', 'site')
NAME_PLACES = ('README.md', 'README.pt-BR.md', 'site', 'Resources', 'Sources')
DICTIONARY_VALUE = re.compile(
    r'''^(\s*(?:"[\w-]+"|'[\w-]+'|[\w-]+)\s*:\s*)(?:''' + QUOTED.pattern + r''')(?=\s*,?\s*(?:/[/*].*)?$)''')
PORTUGUESE = re.compile(r'[\u00e1\u00e0\u00e2\u00e3\u00e9\u00ea\u00ed\u00f3\u00f4\u00f5\u00fa\u00e7]|\b(?:que|para|uma|dos|sem|quando)\b', re.I)
ORIGINAL_NAME = re.compile(r'magic' + r' ?dock|lo' + r'\.cafe', re.I)


def text_files(root, places):
    """Walk existing places, yielding readable text and skipping binary caches."""
    for place in places:
        path = root / place
        paths = []
        if path.is_file():
            paths.append(path)
        else:
            for folder, directories, names in os.walk(path):
                directories[:] = sorted(name for name in directories if name != '__pycache__')
                paths.extend(Path(folder) / name for name in sorted(names))
        for file in paths:
            data = file.read_bytes()
            if b'\0' in data:
                continue
            try:
                yield file.relative_to(root).as_posix(), data.decode('utf-8')
            except UnicodeDecodeError:
                continue


def scan_texts(root, entries=()):
    """Check source language and original-app names without a Swift build."""
    root = Path(root)
    errors = []
    count = 0
    for path, text in text_files(root, SOURCE_PLACES):
        if path in SOURCE_FILE_EXCEPTIONS:
            continue
        count += 1
        in_dictionary = block_comment = False
        for number, line in enumerate(text.splitlines(), 1):
            if path == 'scripts/dmg/Read Me - Leia-me.txt' and line == 'Portugu\u00eas':
                break
            remaining = unicodedata.normalize('NFC', line)
            if path == 'scripts/install.sh':
                # Remove only the text that follows the English one in a call of a message function.
                pair = r'((?:^|[;{&|)]|\b(?:then|else|do)\b)[ \t]*(?:say|info|warn|fail)[ \t]+"(?:\\.|[^"\\])*")[ \t]+"(?:\\.|[^"\\])*"'
                tokens = re.compile(r'#.*|' + pair + '|' + QUOTED.pattern)
                remaining = tokens.sub(lambda match: match[1] if match[1] is not None else match[0], remaining)
            for exception in (*SOURCE_TEXT_EXCEPTIONS, *FILE_TEXT_EXCEPTIONS.get(path, ())):
                remaining = re.sub(r'(?<!\w)' + re.escape(exception) + r'(?!\w)', '', remaining)
            if path in DICTIONARY_FILES:
                block_comment = block_comment or '/*' in QUOTED.sub('', line)  # Ends the exception for good.
                if line == DICTIONARY_FILES[path] and not block_comment:
                    in_dictionary = True
                elif line.lstrip().startswith('}') or block_comment:
                    in_dictionary = False
                if in_dictionary:
                    remaining = DICTIONARY_VALUE.sub(r'\1', remaining)
            if path in QUOTED_TEXT_EXCEPTIONS:
                judged = [match[0] for match in NOT_DATA.finditer(remaining) if match['data'] is None]
                remaining = ' '.join([QUOTED.sub('', remaining), *judged])
            # Judge the words inside camelCase, snake_case and numbered names.
            remaining = re.sub(r'([a-z])([A-Z])', r'\1 \2', re.sub(r'[_\d]', ' ', remaining))
            remaining = re.sub(r'([A-Z])([A-Z][a-z])', r'\1 \2', remaining)
            if PORTUGUESE.search(remaining):
                errors.append(f'{path}:{number}: {line}')
    for path, text in text_files(root, NAME_PLACES):
        for number, line in enumerate(text.splitlines(), 1):
            if ORIGINAL_NAME.search(line):
                errors.append(f'{path}:{number}: {line}')
    for entry in entries:
        for text in (entry['key'], entry.get('value', entry['key'])):
            if ORIGINAL_NAME.search(text):
                errors.append(f'Interface text: {text}')
    if errors:
        return 1, '\n'.join(errors)
    return 0, f'ok sources {count} files'


# Texts that read the same in both languages.
EQUAL_TEXTS = {
    '%@ tokens', '%@ tokens · %@', '%lld h', '%lld memos', '%lld min', '%lld ml', '%lld pt', '%lld s', '+1 min',
    '1 memo', '10 s', '5 s', 'AirDrop', 'App', 'Apps', 'Bits (Mbps)', 'Bytes (MB/s)', 'Café', 'Claude Code', 'CPU',
    'Digital', 'Drone', 'EEE, HH:mm', 'Emoji', 'Emojis…', 'GitHub', 'Hip-hop', 'Instrumental', 'Interface', 'Jazz',
    'Link', 'Links', 'Link…', 'Live Activities', 'Loudness', 'Mail', 'MEM', 'Memo', 'Menu', 'Mono', 'N', 'NE',
    'Normal', 'OK', 'ok', 'Original', 'Pastel', 'Player', 'Podcast', 'Pop', 'Preset', 'Pulse', 'Rock', 'S', 'SE',
    'Shell', 'Spaces', 'Swap', 'Terminal', 'Timer', 'Timers', 'Token', 'Tokens', 'Total', 'Volume', 'Widgets',
    'Widgets…', '−1 min',
}
# Position, flags, width, precision and conversion: %@, %2$lld, %02lld, %.1f, %%.
# No space flag, so that "100% sure" stays plain text.
SPECIFIER = re.compile(r'%(?:(\d+)\$)?([-+#0]*\d*(?:\.\d*)?)((?:hh|h|ll|l|q|L|z|t|j)?[diouxXfFeEgGaAcCsSp@]|%)')
# `%*d`, `%.*f`: width or precision taken from an argument. The app has none, so none is supported.
DYNAMIC_WIDTH = re.compile(r'%(?:\d+\$)?[-+#0]*(?:\*|\d*\.\*)')


def neutral(text):
    return not any(character.isalpha() for character in SPECIFIER.sub('', text))


def specifiers(text):
    """Argument, format (flags, width, precision) and conversion of each one, whatever their order."""
    result = []
    index = 0
    for match in SPECIFIER.finditer(text):
        if match[3] == '%':
            result.append((0, '', '%'))
            continue
        index += 1
        result.append((int(match[1]) if match[1] else index, match[2], match[3]))
    return sorted(result)


# Escapes as macOS reads them: \Uxxxx takes one to four hexadecimal digits, and any other
# escaped character stands for itself, a lowercase \u included.
ESCAPE = re.compile(r'\\(?:U([0-9A-Fa-f]{1,4})|(.))', re.S)
CONTROL_ESCAPES = {'a': '\a', 'b': '\b', 'f': '\f', 'n': '\n', 'r': '\r', 't': '\t', 'v': '\v'}


def unquote(literal):
    """Return the text of a quoted .strings literal, which may span lines."""
    def replace(match):
        if match[1]:
            return chr(int(match[1], 16))
        # Octal escapes follow the NeXTSTEP encoding and the app has none, so none is supported.
        if match[2] in 'U01234567':
            raise ValueError('Unsupported escape in .strings: ' + literal)
        return CONTROL_ESCAPES.get(match[2], match[2])
    # Characters beyond four digits are written as a surrogate pair.
    text = ESCAPE.sub(replace, literal[1:-1])
    try:
        return text.encode('utf-16-le', 'surrogatepass').decode('utf-16-le')
    except UnicodeDecodeError:
        raise ValueError('Unpaired surrogate in .strings: ' + literal) from None


def read_strings(path):
    """Read a .strings file keeping CR and CRLF, which macOS keeps inside a literal."""
    return Path(path).read_bytes().decode('utf-8')


def parse_strings(raw):
    """Read every entry, retaining duplicate keys that plist parsers discard."""
    token = re.compile(r'/\*.*?\*/|//[^\n]*|("(?:\\.|[^"\\])*")\s*=\s*("(?:\\.|[^"\\])*")\s*;', re.S)
    entries = []
    end = 0
    for match in token.finditer(raw):
        if raw[end:match.start()].strip():
            raise ValueError('Invalid .strings content: ' + raw[end:match.start()])
        end = match.end()
        if match[1]:
            entries.append((unquote(match[1]), unquote(match[2])))
    if raw[end:].strip():
        raise ValueError('Invalid .strings content: ' + raw[end:])
    return entries


def compare_entries(entries, raw):
    """Return (exit status, report) without builds, files or preferences."""
    errors = []
    translations = {}
    for key, value in parse_strings(raw):
        if key in translations and translations[key] != value:
            errors.append(f'Two Portuguese texts on one key: {key!r}')
        translations[key] = value
        if not value.strip():
            errors.append(f'Empty translation: {key!r}')
    defaults = {}
    for entry in entries:
        key = entry['key']
        default = entry.get('value', key)
        if key in defaults and defaults[key] != default:
            errors.append(f'Different defaults on one key: {key!r}')
        defaults[key] = default
        if any(DYNAMIC_WIDTH.search(text.replace('%%', '')) for text in (default, translations.get(key, ''))):
            errors.append(f'Unsupported dynamic width or precision: {key!r}')
        # Only a key that is its own text can do without a translation; a contextual one cannot.
        same_in_both = key == default and (neutral(default) or default in EQUAL_TEXTS)
        if key not in translations and not same_in_both:
            errors.append(f'Missing Portuguese translation: {key!r}')
        if key in translations and specifiers(default) != specifiers(translations[key]):
            errors.append(f'Different specifiers: {key!r}')
    for key in translations.keys() - defaults.keys():
        errors.append(f'Unused translation: {key!r}')
    if errors:
        return 1, '\n'.join(sorted(set(errors)))
    return 0, f'ok strings {len(defaults)} keys, {len(translations)} Portuguese translations'


def extract_entries():
    """Incrementally extract occurrences, with UTF-8 byte positions, in a private build."""
    output = ROOT / '.build/l10n/strings'
    output.mkdir(parents=True, exist_ok=True)
    flags = []
    for flag in ('-emit-localized-strings', '-emit-localized-strings-path', str(output)):
        flags.extend(('-Xswiftc', flag))
    subprocess.run(['swift', 'build', '--arch', 'arm64', '--scratch-path', '.build/l10n',
                    *flags, *os.environ.get('MEUDOCK_SWIFT_FLAGS', '').split()],
                   cwd=ROOT, check=True, stdout=sys.stderr)
    result = []
    for path in sorted(output.glob('*.stringsdata')):
        data = json.loads(path.read_text())
        source = Path(data.get('source', ''))
        if not source.is_file() or ROOT / 'Sources/MeuDock' not in source.parents:
            continue
        for entries in data.get('tables', {}).values():
            for entry in entries:
                result.append(dict(entry, file=source.name))
    return sorted(result, key=lambda e: (e['file'], e['location']['startingLine'], e['location']['startingColumn']))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--text-only', action='store_true', help='Check text without building Swift')
    args = parser.parse_args()
    status = 0
    raw = read_strings(ROOT / 'Resources/pt.lproj/Localizable.strings')
    texts = [{'key': key, 'value': value} for key, value in parse_strings(raw)]
    if not args.text_only:
        entries = extract_entries()
        status, report = compare_entries(entries, raw)
        print(report)
        texts += entries
    result, report = scan_texts(ROOT, texts)
    print(report)
    return status | result


if __name__ == '__main__':
    sys.exit(main())
