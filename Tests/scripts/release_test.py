#!/usr/bin/env python3
"""Release contract tests with isolated tools and repositories."""
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import unittest

ROOT = Path(__file__).resolve().parents[2]
SHA = '2' * 40
WORKFLOW = ROOT / '.github/workflows/release.yml'
# The tests write the version into their own copy of Info.plist: none depends on the one of the repository.
VERSIONS = ('0.1.0', '1.2.3')
# Each step that has to work before the image is built and kept, with its commands as whole lines.
TEST_COMMANDS = ['python3 Tests/scripts/run_tests.py', 'python3 scripts/check-strings.py',
                 'python3 Tests/scripts/check_strings_test.py -v', 'python3 Tests/scripts/readme_test.py -v',
                 'python3 Tests/scripts/signing_test.py -v', 'python3 Tests/scripts/release_test.py -v',
                 'python3 Tests/scripts/install_test.py -v', 'bash Tests/scripts/language-selection.sh']
CONDITION = ("${{ !github.event.repository.private && github.ref == 'refs/heads/main' "
             "&& needs.build.outputs.publish == 'true' }}")


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.prepare(VERSIONS[0])

    def prepare(self, version):
        """Start over in a new copy of the scripts and resources, at the given version."""
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        shutil.copytree(ROOT / 'scripts', self.root / 'scripts')
        shutil.copytree(ROOT / 'Resources', self.root / 'Resources')
        self.bin = self.root / 'tools'
        self.bin.mkdir()
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(('MEUDOCK_SIGN', 'GITHUB_'))}
        self.env['PATH'] = str(self.bin) + ':' + os.environ['PATH']
        self.env['CALLS'] = str(self.root / 'calls')
        self.stub('security', 'echo "  1) ' + SHA + ' \\"MeuDock\\""\n')
        self.stub('swift', 'echo swift >> "$CALLS"\nif [[ "$*" == *--show-bin-path* ]]; then echo "$PWD/bin"; fi\n')
        self.stub('codesign', 'echo "codesign $*" >> "$CALLS"\nexit "${SIGN_FAIL:-0}"\n')
        # Nothing running and nothing opened: the tests never touch the MeuDock of the person.
        self.stub('ps', 'exit 0\n')
        self.stub('open', 'echo "open $*" >> "$CALLS"\n')
        self.stub('clang', 'while [ "$1" != -o ]; do shift; done\ntouch "$2"\n')
        self.set_version(version)

    def set_version(self, version):
        path = self.root / 'Resources/Info.plist'
        data = plistlib.loads(path.read_bytes())
        data['CFBundleShortVersionString'] = version
        path.write_bytes(plistlib.dumps(data))

    def stub(self, name, body):
        path = self.bin / name
        path.write_text('#!/bin/bash\nset -eu\n' + body)
        path.chmod(0o755)

    def run_script(self, name, *args):
        return subprocess.run([str(self.root / 'scripts' / name), *args], cwd=self.root,
                              env=self.env, capture_output=True, text=True)

    def test_no_certificate_no_image(self):
        for version in VERSIONS:
            with self.subTest(version=version):
                self.prepare(version)
                self.assert_no_certificate_no_image(version)

    def assert_no_certificate_no_image(self, version):
        (self.root / 'scripts/install.sh').write_text('SIGNER="' + SHA + '"\n')
        build = self.root / 'build'
        build.mkdir()
        for identity in ('', ' 1) ' + '3' * 40 + ' "MeuDock"', ' 1) ' + SHA + ' "MeuDock Test"'):
            with self.subTest(identity=identity):
                self.stub('security', 'cat <<\'EOF\'\n' + identity + '\nEOF\n')
                for name in (f'MeuDock-{version}.dmg', f'MeuDock-{version}.dmg.sha256'):
                    (build / name).write_text('old')
                result = self.run_script('make-dmg.sh')
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn('certificate', result.stderr.lower())
                self.assertFalse(list(build.glob('*.dmg*')))
                self.assertFalse((self.root / 'calls').exists())
        (self.root / 'scripts/install.sh').write_text('SIGNER=""\n')
        self.assertEqual(self.run_script('make-dmg.sh').returncode, 1)
        (self.root / 'scripts/install.sh').write_text('SIGNER="' + SHA + '"\n')
        self.stub('security', 'echo "security $*" >> "$CALLS"\ncat <<EOF\n 1) ' + SHA + ' "MeuDock" (CSSMERR_TP_NOT_TRUSTED)\nEOF\n')
        self.env['MEUDOCK_SIGN_KEYCHAIN'] = str(self.root / 'only.keychain')
        (self.root / 'scripts/build-app.sh').write_text('#!/bin/bash\necho "$MEUDOCK_SIGN_IDENTITY" >> "$CALLS"\nexit 73\n')
        self.assertEqual(self.run_script('make-dmg.sh').returncode, 73)
        calls = (self.root / 'calls').read_text()
        self.assertIn('find-identity -p codesigning ' + self.env['MEUDOCK_SIGN_KEYCHAIN'], calls)
        self.assertNotIn(' -v ', calls)
        self.assertIn(SHA, calls)

    def test_local_build_keeps_its_identity(self):
        script = self.root / 'scripts/build-app.sh'
        script.write_text(script.read_text().replace('/Applications', str(self.root / 'Applications')))
        self.assertNotIn('/Applications', script.read_text().replace(str(self.root / 'Applications'), 'SAFE'))
        (self.root / 'Applications').mkdir()
        (self.root / 'bin').mkdir()
        (self.root / 'bin/MeuDock').touch()
        for name in ('Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl', 'Vendor/mediaremote-adapter/LICENSE',
                     'Vendor/voulum/LICENSE', '.build/checkouts/SwiftTerm/LICENSE'):
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        # Keep the real framework assembly, with fake source and compiler.
        for folder in ('adapter', 'private', 'utility'):
            path = self.root / 'Vendor/mediaremote-adapter/src' / folder
            path.mkdir(parents=True)
            (path / 'empty.m').touch()
        for install in (False, True):
            for dev in (False, True):
                with self.subTest(install=install, dev=dev):
                    identity = 'Apple Development: Test' if dev else '-'
                    output = ' 1) ' + SHA + ' "MeuDock"\n'
                    if dev:
                        output += ' 2) ' + '1' * 40 + ' "Apple Development: Test"\n'
                    self.stub('security', "cat <<'EOF'\n" + output + 'EOF\n')
                    (self.root / 'calls').write_text('')
                    result = self.run_script('build-app.sh', *(['--install'] if install else []))
                    self.assertEqual(result.returncode, 0, result.stderr)
                    signs = [line for line in (self.root / 'calls').read_text().splitlines() if line.startswith('codesign')]
                    self.assertEqual(len(signs), 2)
                    self.assertIn(f"(signature: {identity if dev else 'ad-hoc'})", result.stdout)
                    self.assertTrue(all('--sign ' + identity in line for line in signs), signs)
        self.env.update(MEUDOCK_SIGN_IDENTITY=SHA, MEUDOCK_SIGN_KEYCHAIN='/tmp/test.keychain', SIGN_FAIL='1')
        (self.root / 'calls').write_text('')
        self.assertNotEqual(self.run_script('build-app.sh').returncode, 0)
        calls = (self.root / 'calls').read_text()
        self.assertIn('--keychain /tmp/test.keychain', calls)
        self.assertNotIn('--sign - ', calls)

    def test_install_updates_only_an_older_copy(self):
        self.init_repo()
        (self.root / '.gitignore').write_text('*\n!.gitignore\n')
        self.git('add', '.gitignore')
        self.git('commit', '-qam', 'Ignore')
        commits = []
        for message in ('first', 'second', 'third'):
            self.git('commit', '-qm', message, '--allow-empty')
            commits.append(subprocess.run(['git', 'rev-parse', 'HEAD'], cwd=self.root, check=True,
                                          capture_output=True, text=True).stdout.strip())
        self.git('reset', '-q', '--hard', commits[1])
        # The build stops at the compiler: reaching it means the copy is going to be replaced.
        self.stub('swift', 'exit 73\n')
        self.env['MEUDOCK_DEST'] = str(self.root / 'dest')
        plist = self.root / 'dest/MeuDock.app/Contents/Info.plist'
        plist.parent.mkdir(parents=True)
        for installed, code, said in ((commits[1], 0, 'up to date'), (commits[2], 0, 'is newer'),
                                      (commits[0], 73, ''), (None, 73, '')):
            with self.subTest(installed=installed):
                plist.write_bytes(plistlib.dumps({'MeuDockCommit': installed} if installed else {}))
                result = self.run_script('build-app.sh', '--install')
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertIn(said, result.stdout)

    def test_newest_xcode_is_selected(self):
        script = re.search(r"python3 - <<'PY'\n(.*?)\n *PY\n", WORKFLOW.read_text(), re.S)[1]
        apps = self.root / 'Applications'
        # The version comes from the app: a name may have no number, or an old one.
        for name, version in (('Xcode', '27.3'), ('Xcode_26.0', '26.0'), ('Xcode_9', '9.4.1'), ('Xcode-beta', '28.0')):
            path = apps / f'{name}.app/Contents/version.plist'
            path.parent.mkdir(parents=True)
            path.write_bytes(plistlib.dumps({'CFBundleShortVersionString': version}))
        script = textwrap.dedent(script).replace('/Applications', str(apps))
        result = subprocess.run([sys.executable, '-c', script], capture_output=True, text=True, check=True)
        self.assertEqual(result.stdout.strip(), str(apps / 'Xcode.app'))

    def test_workflow_is_manual_and_does_not_publish_while_private(self):
        result = subprocess.run(['/usr/bin/ruby', '-ryaml', '-rjson', '-e',
                                 'puts JSON.generate(YAML.load_file(ARGV[0]))', str(WORKFLOW)],
                                capture_output=True, text=True, check=True)
        workflow = json.loads(result.stdout)
        self.assertEqual(workflow['name'], 'release')
        self.assertEqual(set(workflow.get('on', workflow.get('true'))), {'workflow_dispatch'})
        self.assertEqual(workflow['permissions'], {'contents': 'read'})
        self.assertNotIn('defaults', workflow)
        # No third job, and only the one that stays skipped while private may write or publish.
        self.assertEqual(set(workflow['jobs']), {'build', 'release'})
        build, release = (workflow['jobs'][name] for name in ('build', 'release'))
        self.assertEqual(build['runs-on'], 'xcode-27')
        self.assertEqual(release['if'], CONDITION)
        self.assertEqual(release['needs'], 'build')
        self.assertEqual(release['permissions'], {'contents': 'write', 'pull-requests': 'read'})
        for key in ('permissions', 'if', 'defaults'):
            self.assertNotIn(key, build)
        steps = build['steps']
        self.assertNotIn('gh release', json.dumps(build))
        # Nothing that lets a failure through.
        for job in (build, release):
            self.assertNotIn('continue-on-error', json.dumps(job))
        for step in steps:
            self.assertNotIn('shell', step)
        self.assertEqual(steps[0]['with']['fetch-depth'], 0)

        def position(command):
            found = [index for index, step in enumerate(steps) if command in step.get('run', '').splitlines()]
            self.assertEqual(len(found), 1, command)
            return found[0]

        tests = position(TEST_COMMANDS[0])
        self.assertEqual(steps[tests]['run'].splitlines(), TEST_COMMANDS)
        order = [tests, position('./scripts/ci-signing.sh import'), position('./scripts/make-dmg.sh'),
                 position('python3 Tests/scripts/dmg_test.py -v')]
        order.append(next(index for index, step in enumerate(steps)
                          if 'actions/upload-artifact@' in step.get('uses', '')))
        self.assertEqual(order, sorted(order))
        # None of them can be skipped.
        for index in order:
            self.assertNotIn('if', steps[index])
        image = steps[order[3]]
        self.assertEqual(image['run'], 'python3 Tests/scripts/dmg_test.py -v')
        self.assertEqual(str(image['env']['MEUDOCK_DMG_READY']), '1')
        cleanup = next(s for s in steps if 'ci-signing.sh cleanup' in s.get('run', ''))
        self.assertEqual(cleanup['if'], 'always()')
        artifact = steps[order[-1]]
        for suffix in ('.dmg', '.sha256'):
            self.assertIn(suffix, artifact['with']['path'])
        for step in steps:
            if 'secrets.' in json.dumps(step):
                self.assertIn('ci-signing.sh import', step['run'])
        publish = '\n'.join(s.get('run', '') for s in release['steps'])
        for command in ('shasum -a 256 -c', 'gh release', 'scripts/install.sh'):
            self.assertIn(command, publish)

    def git(self, *args):
        return subprocess.run(['git', *args], cwd=self.root, check=True, capture_output=True, text=True).stdout

    def init_repo(self):
        self.git('init', '-q')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.com')
        self.git('add', 'Resources/Info.plist')
        self.git('commit', '-qm', 'Initial')
        remote = self.root / 'remote.git'
        subprocess.run(['git', 'init', '--bare', '-q', str(remote)], check=True)
        self.git('remote', 'add', 'origin', str(remote))

    def test_release_plan(self):
        for version in VERSIONS:
            with self.subTest(version=version):
                self.prepare(version)
                self.assert_release_plan(version)

    def assert_release_plan(self, version):
        self.init_repo()
        self.env['GITHUB_OUTPUT'] = str(self.root / 'output')
        result = self.run_script('release-plan.sh')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, f'version={version}\ntag=v{version}\npublish=true\n')
        self.assertEqual((self.root / 'output').read_text(), result.stdout)
        self.git('tag', f'v{version}')
        self.assertIn('publish=false', self.run_script('release-plan.sh').stdout)
        self.git('push', 'origin', f'v{version}')
        self.git('tag', '-d', f'v{version}')
        self.assertIn('publish=false', self.run_script('release-plan.sh').stdout)
        self.git('tag', 'v20.0.0')
        self.set_version('10.0.0')
        result = self.run_script('release-plan.sh')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('publish=false', result.stdout)
        self.set_version('bad')
        self.assertNotEqual(self.run_script('release-plan.sh').returncode, 0)
        self.set_version('30.0.0')
        self.git('remote', 'set-url', 'origin', str(self.root / 'missing.git'))
        self.assertNotEqual(self.run_script('release-plan.sh').returncode, 0)

    def test_versions_have_three_numbers(self):
        self.init_repo()
        (self.root / 'scripts/install.sh').write_text('SIGNER="' + SHA + '"\n')
        (self.root / 'scripts/build-app.sh').write_text('#!/bin/bash\necho build >> "$CALLS"\nexit 73\n')
        for version in ('1', '1.0', '1.0.0.0', '1.0.0-rc1'):
            with self.subTest(version=version):
                self.set_version(version)
                for script in ('release-plan.sh', 'make-dmg.sh'):
                    result = self.run_script(script)
                    self.assertNotIn(result.returncode, (0, 73), f'{script}: {result.stdout}')
                    self.assertIn('Invalid app version', result.stderr, script)
                    self.assertNotIn('publish=', result.stdout)
                self.assertFalse((self.root / 'calls').exists())
        # Three numbers, the only form the installer accepts.
        self.set_version('1.2.3')
        self.assertEqual(self.run_script('release-plan.sh').returncode, 0)
        self.assertEqual(self.run_script('make-dmg.sh').returncode, 73)

    def test_release_notes(self):
        for version in VERSIONS:
            with self.subTest(version=version):
                self.prepare(version)
                self.assert_release_notes(version)

    def assert_release_notes(self, version):
        self.init_repo()
        self.stub('gh', 'echo gh >> "$CALLS"\nif [ -f "$PWD/pull$3.json" ]; then cat "$PWD/pull$3.json"; '
                        'else cat "$PWD/pull.json"; fi\n')
        args = ('--tag', f'v{version}', '--sha256', 'a' * 64, '--repo', 'owner/MeuDock')

        def notes():
            result = self.run_script('release-notes.py', *args)
            self.assertEqual(result.returncode, 0, result.stderr)
            return result.stdout

        def pull(body, name='pull.json'):
            (self.root / name).write_text(json.dumps({'number': 7, 'body': body}))

        first = notes()
        self.assertIn('First public version.', first)
        self.assertIn('Primeira versão pública.', first)
        self.assertFalse((self.root / 'calls').exists())
        self.git('tag', 'v0.0.1')
        self.git('commit', '--allow-empty', '-qm', 'Feature (#7)')
        pull('## Release notes\n- Better windows.\n### Portuguese\n- Janelas melhores.\n## Internal\nSECRET')
        found = notes()
        for text in ('Better windows.', 'Janelas melhores.', 'a' * 64, 'macOS 14', 'Apple Silicon',
                     'Open Anyway', 'Abrir Mesmo Assim', f'MeuDock-{version}.dmg',
                     f'curl -fsSL https://github.com/owner/MeuDock/releases/download/v{version}/install.sh | bash'):
            self.assertIn(text, found)
        self.assertLess(found.index('Better windows.'), found.index('Janelas melhores.'))
        self.assertNotIn('SECRET', found)
        pull('Internal only')
        found = notes()
        self.assertIn('Maintenance release.', found)
        self.assertIn('Versão de manutenção.', found)
        self.assertNotIn('Internal only', found)
        # Notes written in one language only: the other part shows them, and does not call it maintenance.
        for body, text in (('## Release notes\n- Only English.', '- Only English. (#7)'),
                           ('## Release notes\n### Portuguese\n- Só em português.', '- Só em português. (#7)')):
            with self.subTest(body=body):
                pull(body)
                english, portuguese = notes().split('# Português')
                self.assertIn(text, english)
                self.assertIn(text, portuguese)
                self.assertNotIn('Maintenance release.', english)
                self.assertNotIn('Versão de manutenção.', portuguese)
        # One pull request in both languages and one in English only: the Portuguese part keeps both.
        self.git('commit', '--allow-empty', '-qm', 'Another (#8)')
        pull('## Release notes\n- Better windows.\n### Portuguese\n- Janelas melhores.')
        pull('## Release notes\n- Only English.', 'pull8.json')
        english, portuguese = notes().split('# Português')
        for text in ('- Janelas melhores. (#7)', '- Only English. (#8)'):
            self.assertIn(text, portuguese)
        self.assertNotIn('Better windows.', portuguese)

if __name__ == '__main__':
    unittest.main()
