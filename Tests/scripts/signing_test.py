#!/usr/bin/env python3
"""Exercise signing only in disposable keychains, without UI prompts."""
import base64
from datetime import datetime
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def run(*args, **kwargs):
    return subprocess.run(args, capture_output=True, text=True, **kwargs)


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        before = run('security', 'list-keychains', '-d', 'user', check=True).stdout
        self.before = before
        self.keys = shlex.split(before)
        self.addCleanup(self.restore)
        self.kc = self.root / 'test.keychain-db'
        self.addCleanup(lambda: run('security', 'delete-keychain', str(self.kc)))
        run('security', 'create-keychain', '-p', 'test', str(self.kc), check=True)
        self.restore()
        run('security', 'set-keychain-settings', str(self.kc), check=True)
        run('security', 'unlock-keychain', '-p', 'test', str(self.kc), check=True)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(('MEUDOCK_', 'GITHUB_'))}
        self.env.update(MEUDOCK_KEYCHAIN=str(self.kc), RUNNER_TEMP=str(self.root))

    def restore(self):
        run('security', 'list-keychains', '-d', 'user', '-s', *self.keys, check=True)

    def make(self, folder, checkout=ROOT):
        return run(str(checkout / 'scripts/make-signing-cert.sh'), str(folder), env=self.env)

    def repository_with_worktree(self):
        """A throwaway repository that holds a copy of the script, and a worktree of it."""
        repository, worktree = self.root.resolve() / 'repository', self.root.resolve() / 'worktree'
        (repository / 'scripts').mkdir(parents=True)
        shutil.copy(ROOT / 'scripts/make-signing-cert.sh', repository / 'scripts')
        env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        env.update(GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')
        identity = ('-c', 'user.name=Test', '-c', 'user.email=test@example.com')
        for command in (('init', '-q'), ('add', 'scripts'), (*identity, 'commit', '-qm', 'Initial'),
                        ('worktree', 'add', '-q', str(worktree))):
            run('git', '-C', str(repository), *command, env=env, check=True)
        return repository, worktree

    def certificates(self):
        run('security', 'show-keychain-info', str(self.kc), check=True)
        result = run('security', 'find-certificate', '-a', '-p', str(self.kc))
        self.assertIn(result.returncode, (0, 44), result.stderr)
        return result.stdout

    def create(self):
        folder = self.root / 'saved'
        result = self.make(folder)
        self.assertEqual(result.returncode, 0, result.stderr)
        return folder, result.stdout

    def test_nothing_is_overwritten(self):
        before = self.certificates()
        for name in ('meudock-signing.p12', 'meudock-signing-password.txt'):
            for link in (False, True):
                folder = self.root / (name + str(link))
                folder.mkdir()
                file = folder / name
                if link:
                    file.symlink_to(self.root / 'missing')
                else:
                    file.write_bytes(b'keep exactly\x00\xff')
                result = self.make(folder)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(list(folder.iterdir()), [file])
                if link:
                    self.assertTrue(file.is_symlink())
                    self.assertFalse((self.root / 'missing').exists())
                else:
                    self.assertEqual(file.read_bytes(), b'keep exactly\x00\xff')
                self.assertEqual(self.certificates(), before)
        folder, _ = self.create()
        saved = {p.name: p.read_bytes() for p in folder.iterdir()}
        before = self.certificates()
        result = self.make(self.root / 'other')
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertFalse((self.root / 'other').exists())
        self.assertEqual(self.certificates(), before)
        self.assertEqual(saved, {p.name: p.read_bytes() for p in folder.iterdir()})

    def test_folder_inside_the_repository_is_refused(self):
        repository, worktree = self.repository_with_worktree()
        link = self.root / 'link'
        link.symlink_to(repository, target_is_directory=True)
        # The same folder under its other physical name: not a symbolic link, so no path resolves to it.
        firmlink = Path(f'/System/Volumes/Data{repository}')
        self.assertTrue(os.path.samefile(firmlink, repository))
        cases = [(repository, folder) for folder in (
            repository / 'keys', Path(str(repository).swapcase()) / 'keys', self.root / 'missing/../link/keys',
            link / 'keys', firmlink / 'keys', firmlink / 'new/deep', worktree / 'keys')]
        # From a worktree, the main checkout is the repository too.
        cases += [(worktree, folder) for folder in (repository / 'keys', firmlink / 'keys', worktree / 'keys')]
        before = self.certificates()
        for checkout, folder in cases:
            with self.subTest(checkout=checkout.name, folder=folder):
                result = self.make(folder, checkout)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn('inside the repository', result.stderr)
                self.assertFalse(folder.exists())
                self.assertEqual(self.certificates(), before)
        for checkout in (repository, worktree):
            self.assertEqual(run('git', '-C', str(checkout), 'status', '--porcelain', check=True).stdout, '')
        # With no list of worktrees nothing is created, not even outside.
        tools = self.root / 'tools'
        tools.mkdir()
        (tools / 'git').write_text('#!/bin/sh\nexit 1\n')
        (tools / 'git').chmod(0o755)
        path = self.env['PATH']
        self.env['PATH'] = f'{tools}:{path}'
        for folder in (repository / 'keys', self.root / 'outside'):
            result = self.make(folder, worktree)
            self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
            self.assertFalse(folder.exists())
            self.assertEqual(self.certificates(), before)
        self.env['PATH'] = path
        # What is outside every checkout is still accepted.
        outside = self.root / 'outside'
        result = self.make(outside, worktree)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(list(outside.iterdir())), 2)
        # A key that reaches the repository anyway is not staged by git.
        for name in ('keys/meudock-signing.p12', 'keys/meudock-signing-password.txt'):
            ignored = run('git', '-C', str(ROOT), 'check-ignore', '--no-index', '-q', name)
            self.assertEqual(ignored.returncode, 0, name)

    def test_certificate_signs_with_the_requirement(self):
        folder, output = self.create()
        for path in folder.iterdir():
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        pem = self.certificates()
        cert = self.root / 'cert.pem'
        cert.write_text(pem)
        detail = run('/usr/bin/openssl', 'x509', '-in', str(cert), '-noout', '-text', check=True).stdout
        self.assertIn('CN=MeuDock', detail.replace('CN = ', 'CN='))
        self.assertIn('2048 bit', detail)
        self.assertIn('Code Signing', detail)
        dates = run('/usr/bin/openssl', 'x509', '-in', str(cert), '-noout', '-dates', check=True).stdout.splitlines()
        start, end = [datetime.strptime(line.split('=', 1)[1], '%b %d %H:%M:%S %Y %Z') for line in dates]
        self.assertEqual((end - start).days, 7300)
        fingerprint = run('/usr/bin/openssl', 'x509', '-in', str(cert), '-noout', '-fingerprint', '-sha1', check=True).stdout
        sha = fingerprint.split('=')[1].strip().replace(':', '')
        requirement = 'identifier "com.lucasruon.MeuDock" and certificate leaf = H"' + sha.lower() + '"'
        for text in (sha, requirement, 'SIGNER', 'scripts/install.sh'):
            self.assertIn(text, output)
        saved = folder.resolve()
        for command in (f'base64 -i "{saved}/meudock-signing.p12" | gh secret set MEUDOCK_SIGN_P12',
                        f'gh secret set MEUDOCK_SIGN_P12_PASSWORD < "{saved}/meudock-signing-password.txt"'):
            self.assertIn(command, [line.strip() for line in output.splitlines()])
        run('security', 'set-key-partition-list', '-S', 'apple-tool:,apple:,codesign:', '-s', '-k', 'test', str(self.kc), check=True)
        source = self.root / 'main.c'
        source.write_text('int main(void) { return 0; }\n')
        binary = self.root / 'probe'
        run('clang', str(source), '-o', str(binary), check=True)
        run('codesign', '--force', '--keychain', str(self.kc), '--sign', sha, '--identifier', 'com.lucasruon.MeuDock', str(binary), check=True)
        run('codesign', '--verify', '--strict', '-R=' + requirement, str(binary), check=True)

    def test_ci_keychain_is_temporary(self):
        script = str(ROOT / 'scripts/ci-signing.sh')
        for secret, password in (('', ''), ('invalid base64!', 'bad'), (base64.b64encode(b'not a certificate').decode(), 'bad')):
            env = dict(self.env, MEUDOCK_SIGN_P12=secret, MEUDOCK_SIGN_P12_PASSWORD=password)
            self.assertNotEqual(run(script, 'import', env=env).returncode, 0)
            self.assertEqual(run('security', 'list-keychains', '-d', 'user', check=True).stdout, self.before)
        folder, _ = self.create()
        env = dict(self.env, MEUDOCK_SIGN_P12=base64.b64encode((folder / 'meudock-signing.p12').read_bytes()).decode(),
                   MEUDOCK_SIGN_P12_PASSWORD=(folder / 'meudock-signing-password.txt').read_text(),
                   GITHUB_ENV=str(self.root / 'env'))
        self.addCleanup(lambda: run(script, 'cleanup', env=env))
        wrong = 'not-the-password-8kq2'
        invalid = run(script, 'import', env=dict(env, MEUDOCK_SIGN_P12_PASSWORD=wrong))
        self.assertNotEqual(invalid.returncode, 0)
        self.assertIn('Could not import the signing certificate', invalid.stderr)
        self.assertNotIn(wrong, invalid.stdout + invalid.stderr)
        self.assertFalse((self.root / 'meudock-signing').exists())
        self.assertEqual(run('security', 'list-keychains', '-d', 'user', check=True).stdout, self.before)
        result = run(script, 'import', env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        exports = (self.root / 'env').read_text().splitlines()
        self.assertEqual(len(exports), 1)
        self.assertTrue(exports[0].startswith('MEUDOCK_SIGN_KEYCHAIN='))
        self.assertIn(exports[0], result.stdout)
        keychain = Path(exports[0].split('=', 1)[1])
        self.assertTrue(keychain.exists())
        self.assertNotIn(env['MEUDOCK_SIGN_P12_PASSWORD'], result.stdout + result.stderr)
        self.assertEqual(run('security', 'list-keychains', '-d', 'user', check=True).stdout, self.before)
        identities = run('security', 'find-identity', '-p', 'codesigning', str(keychain), check=True).stdout
        self.assertIn('\"MeuDock\"', identities)
        self.assertEqual(run(script, 'cleanup', env=env).returncode, 0)
        self.assertFalse(keychain.exists())
        self.assertEqual(run('security', 'list-keychains', '-d', 'user', check=True).stdout, self.before)


if __name__ == '__main__':
    unittest.main()
