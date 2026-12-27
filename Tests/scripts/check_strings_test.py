#!/usr/bin/env python3
"""Exercise localization validation without invoking Swift."""
import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location('check_strings', Path(__file__).resolve().parents[2] / 'scripts/check-strings.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


class CheckStringsTests(unittest.TestCase):
    def failure(self, entries, raw, key):
        status, output = checker.compare_entries(entries, raw)
        self.assertEqual(status, 1)
        self.assertIn(key, output)

    def scan(self, files, entries=()):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for name, text in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(text if isinstance(text, bytes) else text.encode())
            return checker.scan_texts(root, entries)

    def test_bilingual_files(self):
        installer = 'scripts/install.sh'
        readme = 'scripts/dmg/Read Me - Leia-me.txt'
        for text in ('say "Ready" "Pronto para usar"', 'say "Failed" "Não abriu" # English',
                     'info "Ready" "Não abriu"', 'warn "Ready" "Não abriu"', '[ -d x ] || fail "Ready" "Não abriu"',
                     'info() { say "▸ $1" "▸ Ação"; }'):
            self.assertEqual(self.scan({installer: text})[0], 0, text)
        for text in ('# \"English\" \"Ação\"', '# ação', 'say "Ação" "Pronto"', 'say "Ready"; "Ação"',
                     'say "Ready" "Pronto" # ação', 'say "Ação"', 'say "Ready"\n"Ação"',
                     # Only the message functions take a Portuguese text after the English one.
                     'printf "%s" "Ação"', 'echo say "Ready" "Ação"', 'printf "%s" info "Ready" "Não abriu"', 'echo "Ready" "Não abriu"', 'essay "Ready" "Ação"',
                     'say "Ready" "Pronto" "Ação"'):
            self.assertEqual(self.scan({installer: text})[0], 1, text)
        self.assertEqual(self.scan({readme: 'English instructions\nPortuguês\nAção para instalar'})[0], 0)
        for text in ('Ação\nPortuguês\nTexto', 'English\n Português\nAção',
                     'English\nPortuguês extra\nAção', 'Ação'):
            self.assertEqual(self.scan({readme: text})[0], 1, text)

    def test_portuguese_source_lines(self):
        lines = ['// Fecha o painel quando a janela some', 'NSLog("MeuDock: não abriu")',
                 'func gravaQuandoFecha()', 'Text("Ação")', 'def test_fecha_quando_some(self):',
                 '// Ac\u0327a\u0303o', 'func fechaQuando2()', 'let para1 = 0', '// Cafés fechados']
        status, report = self.scan({'Sources/App.swift': '\n'.join(lines)})
        self.assertEqual(status, 1)
        for number, line in enumerate(lines, 1):
            self.assertIn(f'Sources/App.swift:{number}: {line}', report)

    def test_every_portuguese_mark(self):
        for mark in list('áàâãéêíóôõúçÁÀÂÃÉÊÍÓÔÕÚÇ') + [
                'que', 'para', 'uma', 'dos', 'sem', 'quando', 'QUE', 'PARA', 'UMA', 'DOS', 'SEM', 'QUANDO']:
            with self.subTest(mark=mark):
                self.assertEqual(self.scan({'Sources/App.swift': mark})[0], 1)
        self.assertEqual(self.scan({'Sources/App.swift': 'parameter semaphore request quantity sum'})[0], 0)

    def test_every_scanned_place(self):
        for path in ('Sources/a.swift', 'Tests/a.swift', 'scripts/a.py', '.github/workflows/a.yml',
                     'Package.swift', 'site/index.html'):
            with self.subTest(path=path):
                status, report = self.scan({path: 'quando'})
                self.assertEqual(status, 1)
                self.assertIn(path + ':1:', report)
        status, report = self.scan({'Sources/a.bin': b'\x00quando',
                                    'Tests/__pycache__/a.py': 'quando', 'Resources/sample.txt': 'quando'})
        self.assertEqual(status, 0, report)
        self.assertIn('ok sources 0 files', report)

    def test_listed_exceptions(self):
        for text in ('Português (Brasil)', 'Café'):
            self.assertEqual(self.scan({'Sources/a.swift': text})[0], 0)
            self.assertEqual(self.scan({'Sources/a.swift': text + ' quando'})[0], 1)
        menu = 'Sources/MeuDock/DockAppActions.swift'
        text = '"nova janela de visualização"'
        self.assertEqual(self.scan({menu: text})[0], 0)
        self.assertEqual(self.scan({menu: text + ' quando'})[0], 1)
        self.assertEqual(self.scan({'Sources/Other.swift': text})[0], 1)
        for path in ('scripts/proxima-fase.zsh', 'scripts/revisar-pr.zsh'):
            self.assertEqual(self.scan({path: 'quando ação'})[0], 0)
        # Files that hold expected Portuguese texts: only what is quoted passes.
        for path in ('Tests/MeuDockTests/PortugueseSamples.swift', 'Tests/scripts/readme_test.py',
                     'Tests/scripts/check_strings_test.py', 'Tests/scripts/permissions-reference.json'):
            self.assertEqual(self.scan({path: 'texts = ["quando \\"ação\\"", "não"]'})[0], 0)
            for line in ('# Fecha quando some', 'def test_quando_falha():', 'let x = "não" // ação',
                         '// Fecha "quando" some', 'x = 1  # "ação"', '@Test("Ação que fecha")', 'print("ação")',
                         '"""Fecha quando some."""', '/* "ação" */', '@Suite("Ação")'):
                self.assertEqual(self.scan({path: line})[0], 1, line)
        own_path = 'scripts/check-strings.py'
        status, report = self.scan({own_path: (Path(__file__).resolve().parents[2] / own_path).read_text()})
        self.assertEqual(status, 0, report)

    def test_site_portuguese_file(self):
        inside = lambda text: 'window.MeuDockPT = {\n' + text + '\n};\n'
        # Only the values of the dictionary pass; keys, comments, code and logs are still checked.
        for line in ("  'tagline': 'Um dock que faz coisas.',", '  "note": "Ação"', "  note: 'Não',",
                     "  'quoted': 'it\\'s não', // copy", '  "quoted": "say \\"não\\"",'):
            with self.subTest(line=line):
                self.assertEqual(self.scan({'site/pt.js': inside(line)})[0], 0)
        for line in ('console.log("não abriu")', "console.log('não abriu')", 'console.error("Ação")',
                     "console.error('Ação');", '  console.log("não abriu");', "const text = 'não';",
                     "  'key': translate('não'),", '  "key": translate("não"),', "  'key': 'ok', console.log('não')",
                     '  "key": "ok", console.error("Ação")', "  'key': 'não' + 'não',", "  'ação': 'ok',",
                     '  "ação": "ok",', "  log(key, 'não')", '  "não abriu",', "  'não abriu'"):
            with self.subTest(line=line):
                self.assertEqual(self.scan({'site/pt.js': inside(line)})[0], 1)
        texts = "  'tagline': 'Um dock que faz coisas.',\n  'note': \"Ação\","
        self.assertEqual(self.scan({'site/pt.js': inside(texts)})[0], 0)
        self.assertEqual(self.scan({'Tests/scripts/site_test.py': texts})[0], 0)
        # The same line outside the dictionary, before it, after it or in a block comment.
        for text in (texts, 'console.log({\n  warning: "Não abriu"\n})', inside("  'a': 'b'") + 'console.log({\n  note: "Ação"\n})',
                     "window.MeuDockPT = {\n  };\nconst other = {\n  note: 'Ação'\n};",
                     '/*\n' + inside('  note: "Ação"') + '*/',
                     inside('/*\n  note: "Ação"\n*/')):
            with self.subTest(text=text):
                self.assertEqual(self.scan({'site/pt.js': text})[0], 1)
        for line in ("// Textos que aparecem na página", "/* ação */", "  'key': 'ok', // não", "const ação = 1;",
                     "const texto = `Não`;", "  * 'x' para nada"):
            with self.subTest(line=line):
                self.assertEqual(self.scan({'site/pt.js': inside(line)})[0], 1)
        for path in ('site/index.html', 'site/dock.js', 'site/language.js', 'site/motion.js', 'site/styles.css',
                     'site/pt/pt.js'):
            with self.subTest(path=path):
                self.assertEqual(self.scan({path: "'não'"})[0], 1)
        self.assertEqual(self.scan({'site/pt.js': "'Magic" + " Dock'"})[0], 1)

    def test_original_app_is_not_named(self):
        for path in ('README.md', 'README.pt-BR.md', 'site/index.html', 'Resources/example.txt', 'Sources/a.swift',
                     'Resources/pt.lproj/Localizable.strings'):
            for name in (('Magic' + ' Dock'), ('MAGIC' + ' DOCK'), ('magic' + 'dock'), ('MAGIC' + 'DOCK'), ('lo.' + 'cafe'), ('Lo.' + 'CaFe')):
                with self.subTest(path=path, name=name):
                    status, report = self.scan({path: name})
                    self.assertEqual(status, 1)
                    self.assertIn(path + ':1:', report)
        for name in ('Magic' + ' Dock', 'MAGIC' + ' DOCK', 'magic' + 'dock', 'MAGIC' + 'DOCK',
                     'lo.' + 'cafe', 'LO.' + 'CAFE'):
            for entry in ({'key': name}, {'key': 'About', 'value': name}):
                status, report = self.scan({}, [entry])
                self.assertEqual(status, 1)
                self.assertIn(name, report)
        self.assertEqual(self.scan({'Sources/a.swift': 'window.magic' + 'dock'})[0], 1)
        # Text-only checks decoded interface keys and values, without extracting Swift.
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            path = root / 'Resources/pt.lproj/Localizable.strings'
            path.parent.mkdir(parents=True)
            for raw, expected in ((r'"About" = "Magic\U0020Dock";', 1),
                                  (r'"lo\U002ecafe" = "About";', 1),
                                  ('"About" = "Sobre";', 0)):
                path.write_text(raw)
                output = io.StringIO()
                with mock.patch.object(checker, 'ROOT', root), \
                     mock.patch.object(checker.sys, 'argv', ['check-strings.py', '--text-only']), \
                     mock.patch.object(checker, 'extract_entries') as extract, \
                     contextlib.redirect_stdout(output):
                    self.assertEqual(checker.main(), expected, output.getvalue())
                    extract.assert_not_called()
                if expected == 0:
                    self.assertIn('ok sources 0 files', output.getvalue())

    def test_missing_translation(self):
        self.failure([{'key': 'Settings'}], '', 'Settings')

    def test_unused_translation(self):
        self.failure([], '"Settings" = "Ajustes";', 'Settings')

    def test_different_specifiers(self):
        self.failure([{'key': '%@ files'}], '"%@ files" = "%lld arquivos";', '%@ files')
        # The flags, the width and the precision change what the person reads.
        for key, value in (('Time %02lld:%02lld', 'Tempo %lld:%02lld'), ('Size %.1f', 'Tamanho %.0f'),
                           ('Change %+lld', 'Mudança %lld'), ('Row %3lld', 'Linha %lld'),
                           ('%1$@ in %2$.1f', '%2$.2f em %1$@')):
            with self.subTest(key=key):
                self.failure([{'key': key}], f'"{key}" = "{value}";', repr(key))
        status, output = checker.compare_entries(
            [{'key': '%@ took %.1f of %02lld'}], '"%@ took %.1f of %02lld" = "%3$02lld: %1$@ levou %2$.1f";')
        self.assertEqual(status, 0, output)

    def test_two_portuguese_texts_on_one_key(self):
        self.failure([{'key': 'Glass'}], '"Glass" = "Vidro"; "Glass" = "Copo";', 'Glass')
        self.failure([{'key': 'Glass', 'value': 'Glass'}, {'key': 'Glass', 'value': 'Cup'}],
                     '"Glass" = "Vidro";', 'Glass')

    def test_missing_short_translation(self):
        # Any letter left outside the specifiers is a text to translate.
        for text in ('W', 'E', '%lld d', '%02lld x', '%.1f m'):
            self.failure([{'key': text}], '', repr(text))
        # Nothing but specifiers, digits and symbols needs no translation.
        for text in ('%lld', '%02lld:%02lld', '%.1f%%', '%1$@ · %2$lld', '+1', '—'):
            status, output = checker.compare_entries([{'key': text}], '')
            self.assertEqual(status, 0, output)

    def test_empty_translation(self):
        self.failure([{'key': 'Settings…'}], '"Settings…" = "";', 'Settings…')
        self.failure([{'key': 'Settings…'}], '"Settings…" = "  ";', 'Settings…')

    def test_missing_contextual_translation(self):
        # A contextual key shows its default, so a default that needs no translation does not excuse the key.
        for key, default in (('Digital (clock face)', 'Digital'), ('Swap (units)', 'Swap'), ('Count (label)', '%lld')):
            self.failure([{'key': key, 'value': default}], '', repr(key))
        status, output = checker.compare_entries([{'key': 'Digital', 'value': 'Digital'}, {'key': 'Swap'}], '')
        self.assertEqual(status, 0, output)

    def test_extra_unknown_specifier(self):
        for specifier in ('%s', '%x', '%i', '%c', '%e', '%X', '%o', '%a', '%p', '%2$s', '%.f'):
            self.failure([{'key': 'Files'}], '"Files" = "Arquivos %s";' % specifier, 'Files')
        # A percent sign in running text and an escaped one are not specifiers.
        status, output = checker.compare_entries(
            [{'key': '100% sure'}, {'key': '%lld%% of %@'}],
            '"100% sure" = "100% certo"; "%lld%% of %@" = "%2$@: %1$lld%%";')
        self.assertEqual(status, 0, output)

    def test_dynamic_width_specifier(self):
        # Width or precision taken from an argument is not supported: any such format is reported.
        for specifier in ('%*d', '%.*f', '%-*s', '%5.*f', '%3$*2$d', '%1$.*2$f'):
            self.failure([{'key': 'Files'}], '"Files" = "Arquivos %s";' % specifier, 'Files')
            key = 'Size ' + specifier
            self.failure([{'key': key}], '"%s" = "Tamanho %s";' % (key, specifier), repr(key))
        status, output = checker.compare_entries([{'key': '%lld%%*'}, {'key': 'a * b'}], '"a * b" = "a * b";')
        self.assertEqual(status, 0, output)

    def test_unicode_escape(self):
        # The same reading as macOS: up to four digits, surrogate pairs, and a lowercase \\u that is no escape.
        for literal, text in ((r'Caf\U00e9', 'Café'), (r'\U00e91', 'é1'), (r'\U41z', 'Az'),
                              (r'\Ud83d\Ude00', '😀'), (r'\u00e9', 'u00e9')):
            self.assertEqual(checker.parse_strings('"k" = "%s";' % literal), [('k', text)])
        status, output = checker.compare_entries([{'key': 'Settings…'}], r'"Settings\U2026" = "Ajustes\U2026";')
        self.assertEqual(status, 0, output)

    def test_literal_line_break(self):
        status, output = checker.compare_entries([{'key': 'One\nTwo'}], '"One\nTwo" = "Um\nDois";')
        self.assertEqual(status, 0, output)
        self.assertEqual(checker.parse_strings('"One\\nTwo" = "Um\tA\nDois";'), [('One\nTwo', 'Um\tA\nDois')])

    def test_line_breaks_survive_reading(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'Localizable.strings'
            path.write_bytes(b'"One\r\nTwo" = "Um\r\nDois";\r\n')
            self.assertEqual(checker.parse_strings(checker.read_strings(path)), [('One\r\nTwo', 'Um\r\nDois')])

    def test_simple_escapes(self):
        self.assertEqual(checker.parse_strings(r'''"k" = "\"a\" \'b\' \\n \t";'''), [('k', '"a" \'b\' \\n \t')])

    def test_invalid_escape(self):
        for literal in (r'\Uzz', r'\351', r'\Ud83d'):
            with self.assertRaises(ValueError):
                checker.parse_strings('"k" = "%s";' % literal)

    def test_passing(self):
        status, output = checker.compare_entries(
            [{'key': 'Settings'}, {'key': 'Glass (cup)', 'value': 'Glass'}, {'key': '%@ %lld'}],
            '/* Portuguese */ "Settings" = "Ajustes"; "Glass (cup)" = "Copo"; "%@ %lld" = "%2$lld %1$@";')
        self.assertEqual(status, 0)
        self.assertTrue(output.startswith('ok strings'))


if __name__ == '__main__':
    unittest.main()
