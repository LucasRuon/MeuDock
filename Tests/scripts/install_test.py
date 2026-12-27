#!/usr/bin/env python3
"""Run scripts/install.sh against a release served on localhost.

The tools that download, verify and unpack are the real ones (curl, shasum, hdiutil, codesign). Those
that would reach this Mac are stand-ins on PATH, and a guard stops the installer from signalling any
process that the test did not start. ReleaseServer and Sandbox are also used by dmg_test.py.
"""
from concurrent.futures import ThreadPoolExecutor
import functools
import hashlib
import http.server
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import subprocess
import tempfile
import threading
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
INSTALLER = ROOT / 'scripts/install.sh'
APP_ID = 'com.lucasruon.MeuDock'
VERSION = '0.1.0'
REAL_APP = Path('/Applications/MeuDock.app')
SIGNER_LINE = re.compile(r'^SIGNER="([0-9a-fA-F]{40})?"$', re.M)

# Stand-ins for the commands that would reach this Mac. Every one writes to the same log, in order.
STAND_INS = {
    # Only the processes of the test exist, printed by the real ps.
    # Whose process a lock names is asked to the real one, which only answers.
    'ps': '''[ "$1 $2 $3" != "-o uid= -p" ] || exec /bin/ps "$@"
echo "ps $*" >> "$MEUDOCK_TEST_LOG"
[ ! -s "$MEUDOCK_TEST_PIDS" ] || /bin/ps -ww -o pid=,command= -p "$(paste -s -d , "$MEUDOCK_TEST_PIDS")" || true
# Asked for the processes of every user, it also shows a MeuDock of somebody else.
case $1 in *a*) [ -z "$MEUDOCK_TEST_OTHER_USER" ] || echo "999999 $MEUDOCK_TEST_OTHER_USER" ;; esac''',
    # Only a shell translated by Rosetta answers 1. An Intel Mac does not know the name.
    'sysctl': '''[ "$*" = "-n sysctl.proc_translated" ] && [ -n "$MEUDOCK_TEST_TRANSLATED" ] || exit 1
echo "$MEUDOCK_TEST_TRANSLATED"''',
    'open': '''marker=$(cat "$1/Contents/Resources/marker.txt" 2>/dev/null)
echo "open $1 installed=$marker" >> "$MEUDOCK_TEST_LOG"
[ -z "$MEUDOCK_TEST_OPEN_FAILS" ] || [ "$marker" != "$MEUDOCK_TEST_OPEN_FAILS" ]''',
    'tccutil': '''echo "tccutil $* installed=$(cat "$MEUDOCK_TEST_MARKER" 2>/dev/null)" >> "$MEUDOCK_TEST_LOG"
[ -z "$MEUDOCK_TEST_TCCUTIL_FAILS" ]''',
    'mv': '''echo "mv $1 -> $2" >> "$MEUDOCK_TEST_LOG"
if [ -n "$MEUDOCK_TEST_SWAP_FAILS" ] && [ "$2" = "$MEUDOCK_DEST/MeuDock.app" ]; then
  case $1 in */previous.app) ;; *) exit 1 ;; esac
fi
exec /bin/mv "$@"''',
    'sw_vers': 'echo "${MEUDOCK_TEST_MACOS:-15.5}"',
    'id': 'echo "${MEUDOCK_TEST_UID:-$(/usr/bin/id -u)}"',
    'uname': '''case $1 in
  -s) echo Darwin ;;
  -m) echo "${MEUDOCK_TEST_ARCH:-arm64}" ;;
  *) exec /usr/bin/uname "$@" ;;
esac''',
    **{name: f'echo "BLOCKED {name} $*" >> "$MEUDOCK_TEST_LOG"\nexit 1'
       for name in ('sudo', 'pkill', 'killall', 'osascript')},
}
# Read by every bash through BASH_ENV: kill reaches only the processes of the test.
GUARD = '''kill() {
  if [ "$1" = "-0" ]; then builtin kill "$@"; return; fi
  if grep -qx -- "${!#}" "$MEUDOCK_TEST_PIDS" 2>/dev/null; then
    echo "kill $*" >> "$MEUDOCK_TEST_LOG"
    builtin kill "$@"
  else
    echo "BLOCKED kill $*" >> "$MEUDOCK_TEST_LOG"
    return 1
  fi
}
'''
# The app of the tests: it waits, and on SIGTERM notes what was installed and gives the dock back.
APP_SOURCE = r'''
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static volatile sig_atomic_t received = 0;
static void note(int number) { received = number; }

int main(void) {
    const char *log = getenv("MEUDOCK_TEST_LOG");
    const char *marker = getenv("MEUDOCK_TEST_MARKER");
    int stays = getenv("MEUDOCK_TEST_IGNORE_TERM") != NULL;
    signal(SIGTERM, note);
    signal(SIGINT, note);
    signal(SIGHUP, note);
    alarm(120);
    puts("ready");
    fflush(stdout);
    for (;;) {
        usleep(20000);
        if (!received) continue;
        char installed[32] = "";
        FILE *file = marker ? fopen(marker, "r") : NULL;
        if (file) {
            if (fscanf(file, "%31s", installed) != 1) installed[0] = 0;
            fclose(file);
        }
        FILE *out = log ? fopen(log, "a") : NULL;
        if (!out) return 1;
        fprintf(out, "signal %d to %d installed=%s\n", (int)received, getpid(), installed);
        fclose(out);
        received = 0;
        if (stays) continue;
        if (getenv("MEUDOCK_TEST_SLOW_QUIT")) sleep(1);
        out = fopen(log, "a");
        if (!out) return 1;
        fprintf(out, "dock restored %d\n", getpid());
        fclose(out);
        return 0;
    }
}
'''


def run(*command, **options):
    """Run a command that must work and return what it printed."""
    return subprocess.run([str(part) for part in command], check=True, capture_output=True, text=True, **options)


def configured_installer(folder, signer):
    """Copy the installer to the folder, changing only the line that names the certificate."""
    text, count = SIGNER_LINE.subn(f'SIGNER="{signer}"', INSTALLER.read_text(encoding='utf-8'))
    if count != 1:
        raise AssertionError(f'{INSTALLER} has {count} SIGNER lines')
    path = Path(folder) / 'install.sh'
    path.write_text(text, encoding='utf-8')
    return path


def signature_holds(app, signer):
    requirement = f'identifier "{APP_ID}" and certificate leaf = H"{signer}"'
    command = ['/usr/bin/codesign', '--verify', '--deep', '--strict', f'-R={requirement}', str(app)]
    return subprocess.run(command, capture_output=True).returncode == 0


def tree(folder):
    """Everything under a folder, byte by byte and with the times of the files."""
    found = {}
    for path in sorted(Path(folder).rglob('*')):
        name = path.relative_to(folder).as_posix()
        if path.is_symlink():
            found[name] = ('link', os.readlink(path))
        elif path.is_file():
            stat = path.stat()
            found[name] = (stat.st_mode, stat.st_mtime_ns, path.read_bytes())
        else:
            found[name] = ('folder',)
    return found


def real_meudock():
    """The MeuDock installed and running on this Mac, only read."""
    executable = f'{REAL_APP}/Contents/MacOS/MeuDock'
    listed = run('/bin/ps', '-axww', '-o', 'pid=,command=').stdout.splitlines()
    pids = []
    for line in listed:
        pid, _, command = line.strip().partition(' ')
        command = command.strip() + ' '
        if command.startswith(executable + ' ') and not command.startswith(executable + ' --'):
            pids.append(int(pid))
    if not REAL_APP.exists():
        return sorted(pids), None
    details = subprocess.run(['/usr/bin/codesign', '-dvvv', str(REAL_APP)], capture_output=True, text=True)
    cdhash = re.findall(r'^CDHash=(\w+)', details.stderr, re.M)
    binary = REAL_APP / 'Contents/MacOS/MeuDock'
    return sorted(pids), (cdhash, REAL_APP.stat().st_mtime_ns, binary.stat().st_mtime_ns)


def lock_path(destination, account=None):
    """Where the installer holds its lock for a destination, whatever TMPDIR and the path say."""
    place = os.stat(destination)
    return Path(f'/tmp/{APP_ID}.install.{os.getuid() if account is None else account}.{place.st_dev}.{place.st_ino}')


class ReleaseServer:
    """A release on localhost, with the same addresses as the repository. It records every request."""

    def __init__(self, folder, version=VERSION):
        self.folder = Path(folder)
        self.version = version
        self.requests = []
        # Downloads that go wrong, by the end of their address: 'missing' or 'cut'.
        self.faults = {}
        self.dmg_requested = threading.Event()
        self.dmg_allowed = threading.Event()
        self.dmg_allowed.set()
        server = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *arguments):
                pass

            def do_GET(self):
                server.requests.append(self.path)
                if self.path == '/releases/latest':
                    self.send_response(302)
                    self.send_header('Location', f'/releases/tag/v{server.version}')
                    self.end_headers()
                    return
                if self.path == f'/releases/tag/v{server.version}':
                    self.send_response(200)
                    self.send_header('Content-Length', '0')
                    self.end_headers()
                    return
                for suffix, fault in server.faults.items():
                    if not self.path.endswith(suffix):
                        continue
                    if fault == 'missing':
                        self.send_error(404)
                    else:
                        # Announce more than is sent, then hang up.
                        self.send_response(200)
                        self.send_header('Content-Length', '1000')
                        self.end_headers()
                        self.wfile.write(b'cut')
                        self.close_connection = True
                    return
                if self.path.endswith('.dmg'):
                    server.dmg_requested.set()
                    server.dmg_allowed.wait(30)
                super().do_GET()

        self.folder.mkdir(parents=True, exist_ok=True)
        handler = functools.partial(Handler, directory=str(self.folder))
        self.httpd = http.server.ThreadingHTTPServer(('127.0.0.1', 0), handler)
        self.url = f'http://127.0.0.1:{self.httpd.server_address[1]}'
        threading.Thread(target=self.httpd.serve_forever, args=(0.05,), daemon=True).start()

    def publish(self, dmg, checksum=None):
        """Offer a disk image as the release, with its own checksum unless another is given."""
        folder = self.folder / f'releases/download/v{self.version}'
        folder.mkdir(parents=True, exist_ok=True)
        name = f'MeuDock-{self.version}.dmg'
        shutil.copyfile(dmg, folder / name)
        checksum = checksum or hashlib.sha256((folder / name).read_bytes()).hexdigest()
        (folder / f'{name}.sha256').write_text(f'{checksum}  {name}\n')

    def close(self):
        self.dmg_allowed.set()
        self.httpd.shutdown()
        self.httpd.server_close()


class Sandbox:
    """Everything the installer may touch in a temporary folder, with the stand-ins on PATH."""

    def __init__(self, folder):
        self.folder = Path(folder).resolve()
        self.dest = self.folder / 'Applications of the test'
        self.app = self.dest / 'MeuDock.app'
        self.bin = self.folder / 'bin'
        self.tmp = self.folder / 'tmp'
        self.log = self.folder / 'calls.log'
        self.pids = self.folder / 'pids'
        self.guard = self.folder / 'guard.sh'
        self.processes = []
        for path in (self.dest, self.bin, self.tmp, self.folder / 'home'):
            path.mkdir()
        self.log.touch()
        self.pids.touch()
        self.guard.write_text(GUARD)
        for name, body in STAND_INS.items():
            (self.bin / name).write_text(f'#!/bin/sh\n{body}\n')
            (self.bin / name).chmod(0o755)

    def env(self, **extra):
        # Built from nothing: no proxy, locale or override of the person running the tests.
        env = {
            'PATH': f'{self.bin}:/usr/bin:/bin:/usr/sbin:/sbin',
            'HOME': str(self.folder / 'home'),
            'TMPDIR': f'{self.tmp}/',
            'BASH_ENV': str(self.guard),
            'MEUDOCK_DEST': str(self.dest),
            'MEUDOCK_TEST_LOG': str(self.log),
            'MEUDOCK_TEST_PIDS': str(self.pids),
            'MEUDOCK_TEST_MARKER': str(self.app / 'Contents/Resources/marker.txt'),
        }
        env.update(extra)
        return env

    def popen(self, script, base_url, **extra):
        return subprocess.Popen(['/bin/bash', str(script)], env=self.env(MEUDOCK_BASE_URL=base_url, **extra),
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def install(self, script, base_url, **extra):
        process = self.popen(script, base_url, **extra)
        try:
            output, errors = process.communicate(timeout=60)
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate()
            raise
        return subprocess.CompletedProcess(process.args, process.returncode, output, errors)

    def start(self, command, **extra):
        """Start a process of the test: listed by the ps stand-in and allowed to be signalled."""
        process = subprocess.Popen([str(part) for part in command], env=self.env(**extra),
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE)
        self.processes.append(process)
        with self.pids.open('a') as pids:
            pids.write(f'{process.pid}\n')
        # Reap it as soon as it exits, as launchd does with an app.
        threading.Thread(target=process.wait, daemon=True).start()
        return process

    def start_app(self, bundle, *arguments, **extra):
        process = self.start([Path(bundle) / 'Contents/MacOS/MeuDock', *arguments], **extra)
        if process.stdout.readline() != b'ready\n':
            raise AssertionError(f'{bundle} did not start')
        return process

    def calls(self, *prefixes):
        lines = self.log.read_text().splitlines()
        return [line for line in lines if line.startswith(prefixes)] if prefixes else lines

    def close(self):
        for process in self.processes:
            process.kill()
            process.wait()
            process.stdout.close()


class Fixtures:
    """Signed apps and disk images, built once for all the tests."""

    def __init__(self, folder):
        self.folder = Path(folder)
        self.keychain = self.folder / 'test.keychain-db'
        self.password = secrets.token_hex(16)
        self.apps = {}
        self.images = {}

    def build(self):
        self.create_keychain()
        release = self.create_certificate('release', 'MeuDock')
        other = self.create_certificate('other', 'MeuDock')
        development = self.create_certificate('development', 'Apple Development: test')
        run('/usr/bin/security', 'set-key-partition-list', '-S', 'apple-tool:,apple:,codesign:', '-s',
            '-k', self.password, self.keychain)
        self.signer = release
        source = self.folder / 'app.c'
        source.write_text(APP_SOURCE)
        self.binary = self.folder / 'MeuDock'
        run('/usr/bin/clang', '-o', self.binary, source)
        self.create_app('release', release, 'new')
        self.create_app('previous-release', release, 'old', version='0.0.9')
        self.create_app('development', development, 'old')
        self.create_app('ad-hoc', '-', 'old')
        self.create_app('other-certificate', other, 'new')
        self.create_app('newer', development, 'old', version='0.2.0')
        self.create_app('other-identifier', development, 'copy', identifier=f'{APP_ID}.readme-en')
        for name in ('release', 'other-certificate'):
            self.create_image(name)
        self.installer = configured_installer(self.folder, self.signer)

    def user_keychains(self):
        listed = run('/usr/bin/security', 'list-keychains', '-d', 'user').stdout.splitlines()
        return [line.strip().strip('"') for line in listed]

    def create_keychain(self):
        run('/usr/bin/security', 'create-keychain', '-p', self.password, self.keychain)
        unittest.addModuleCleanup(subprocess.run, ['/usr/bin/security', 'delete-keychain', str(self.keychain)],
                                  capture_output=True)
        # The search list of the person stays as it was: take out only this keychain, if it was added.
        listed = self.user_keychains()
        others = [path for path in listed if os.path.realpath(path) != os.path.realpath(self.keychain)]
        if others != listed:
            run('/usr/bin/security', 'list-keychains', '-d', 'user', '-s', *others)
        run('/usr/bin/security', 'set-keychain-settings', self.keychain)
        run('/usr/bin/security', 'unlock-keychain', '-p', self.password, self.keychain)

    def create_certificate(self, name, common_name):
        """Create a self-signed code signing certificate in the keychain and return its SHA-1."""
        config, key, certificate, p12 = (self.folder / f'{name}.{suffix}' for suffix in ('cnf', 'key', 'pem', 'p12'))
        config.write_text('[req]\ndistinguished_name = dn\nx509_extensions = ext\nprompt = no\n'
                          f'[dn]\nCN = {common_name}\n'
                          '[ext]\nbasicConstraints = critical,CA:false\nkeyUsage = critical,digitalSignature\n'
                          'extendedKeyUsage = critical,codeSigning\n')
        run('/usr/bin/openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-sha256', '-days', '2',
            '-config', config, '-keyout', key, '-out', certificate)
        run('/usr/bin/openssl', 'pkcs12', '-export', '-inkey', key, '-in', certificate, '-out', p12,
            '-passout', f'pass:{self.password}')
        run('/usr/bin/security', 'import', p12, '-k', self.keychain, '-f', 'pkcs12', '-P', self.password,
            '-T', '/usr/bin/codesign')
        fingerprint = run('/usr/bin/openssl', 'x509', '-in', certificate, '-noout', '-fingerprint', '-sha1').stdout
        return fingerprint.strip().split('=')[1].replace(':', '').lower()

    def create_app(self, name, signer, marker, version=VERSION, identifier=APP_ID):
        app = self.folder / name / 'MeuDock.app'
        (app / 'Contents/MacOS').mkdir(parents=True)
        (app / 'Contents/Resources').mkdir()
        shutil.copyfile(self.binary, app / 'Contents/MacOS/MeuDock')
        (app / 'Contents/MacOS/MeuDock').chmod(0o755)
        (app / 'Contents/Resources/marker.txt').write_text(marker)
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
            'CFBundleExecutable': 'MeuDock', 'CFBundleIdentifier': identifier, 'CFBundlePackageType': 'APPL',
            'CFBundleShortVersionString': version}))
        run('/usr/bin/codesign', '--force', '--sign', signer, '--keychain', self.keychain, '--timestamp=none',
            '--identifier', identifier, app)
        self.apps[name] = app

    def create_image(self, name):
        image = self.folder / f'{name}.dmg'
        run('/usr/bin/hdiutil', 'create', '-volname', 'MeuDock', '-srcfolder', self.apps[name].parent,
            '-fs', 'HFS+', '-format', 'UDZO', '-quiet', image)
        self.images[name] = image


def setUpModule():
    global FIXTURES, REAL_BEFORE
    REAL_BEFORE = real_meudock()
    folder = Path(tempfile.mkdtemp(prefix='meudock-install-test.')).resolve()
    unittest.addModuleCleanup(shutil.rmtree, folder, ignore_errors=True)
    FIXTURES = Fixtures(folder)
    FIXTURES.build()


def tearDownModule():
    after = real_meudock()
    if after != REAL_BEFORE:
        raise AssertionError(f'The real MeuDock changed during the tests: {REAL_BEFORE} -> {after}')


class InstallerTests(unittest.TestCase):
    def sandbox(self, installed=None):
        folder = Path(tempfile.mkdtemp(prefix='meudock-install-test.'))
        self.addCleanup(shutil.rmtree, folder, ignore_errors=True)
        sandbox = Sandbox(folder)
        # Cleanups run backwards: check the log, then stop the processes, then delete the folder.
        self.addCleanup(sandbox.close)
        self.addCleanup(lambda: self.assertEqual(sandbox.calls('BLOCKED'), []))
        self.addCleanup(lock_path(sandbox.dest).unlink, missing_ok=True)
        if installed:
            self.copy_app(installed, sandbox.app)
        return sandbox

    def copy_app(self, name, target):
        target.parent.mkdir(parents=True, exist_ok=True)
        run('/bin/cp', '-Rp', FIXTURES.apps[name], target)

    def server(self, image='release', checksum=None):
        folder = Path(tempfile.mkdtemp(prefix='meudock-install-test.'))
        self.addCleanup(shutil.rmtree, folder, ignore_errors=True)
        server = ReleaseServer(folder)
        self.addCleanup(server.close)
        server.publish(FIXTURES.images[image], checksum)
        return server

    def install(self, sandbox, server, **extra):
        return sandbox.install(FIXTURES.installer, server.url, **extra)

    def install_together(self, cases):
        """Run the installers of independent cases, each in its own sandbox, at the same time."""
        with ThreadPoolExecutor() as pool:
            running = [pool.submit(self.install, sandbox, server, **extra) for sandbox, server, extra in cases]
        return [installation.result() for installation in running]

    def assert_succeeds(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def assert_fails(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def assert_installed(self, sandbox):
        self.assertEqual((sandbox.app / 'Contents/Resources/marker.txt').read_text(), 'new')
        self.assertTrue(signature_holds(sandbox.app, FIXTURES.signer))

    def assert_nothing_left_behind(self, sandbox):
        self.assertEqual([path.name for path in sandbox.dest.iterdir()], ['MeuDock.app'])
        # Neither the download nor the lock stays.
        self.assertEqual(list(sandbox.tmp.iterdir()), [])
        self.assertFalse(lock_path(sandbox.dest).is_symlink())

    def assert_left_alone(self, sandbox, before, app):
        self.assertEqual(tree(sandbox.dest), before)
        self.assertIsNone(app.poll(), 'MeuDock was quit')
        self.assertEqual(sandbox.calls('kill', 'signal', 'open', 'tccutil'), [])
        self.assert_nothing_left_behind(sandbox)

    def test_first_installation(self):
        sandbox, server = self.sandbox(), self.server()
        shutil.copyfile(FIXTURES.installer, server.folder / 'install.sh')
        # Locks that hold nothing: the installer of another account that died, and a number since reused by a
        # process that is not of the account that made the lock.
        gone = subprocess.Popen(['/usr/bin/true'])
        gone.wait()
        for account, process in ((os.getuid() + 1, gone.pid), (os.getuid() + 2, 1)):
            abandoned = lock_path(sandbox.dest, account)
            abandoned.symlink_to(str(process))
            self.addCleanup(abandoned.unlink, missing_ok=True)
        # As in the instructions: the script arrives on the standard input of bash.
        result = subprocess.run(['/bin/bash', '-c', 'set -o pipefail; curl -fsSL "$1" | /bin/bash', 'pipe',
                                 f'{server.url}/install.sh'], env=sandbox.env(MEUDOCK_BASE_URL=server.url),
                                capture_output=True, text=True, timeout=60)
        self.assert_succeeds(result)
        self.assert_installed(sandbox)
        self.assertEqual(sandbox.calls('open', 'tccutil', 'kill'), [f'open {sandbox.app} installed=new'])
        release = f'/releases/download/v{VERSION}/MeuDock-{VERSION}.dmg'
        self.assertEqual(server.requests, ['/install.sh', '/releases/latest', f'/releases/tag/v{VERSION}',
                                           release, f'{release}.sha256'])
        self.assert_nothing_left_behind(sandbox)

        # A script that does not name a certificate installs nothing, whatever the environment says.
        self.assertEqual(len(SIGNER_LINE.findall(INSTALLER.read_text(encoding='utf-8'))), 1)
        for signer in ('', 'abc'):
            with self.subTest(signer=signer):
                empty, silent = self.sandbox(), self.server()
                script = configured_installer(empty.folder, '')
                script.write_text(script.read_text().replace('SIGNER=""', f'SIGNER="{signer}"'))
                self.assert_fails(empty.install(script, silent.url, SIGNER=FIXTURES.signer))
                self.assertEqual(silent.requests, [])
                self.assertEqual(list(empty.dest.iterdir()), [])

        # A download cut short runs nothing.
        text = FIXTURES.installer.read_text(encoding='utf-8')
        for cut in (text[:len(text) // 2], text[:text.rindex('\nmain\n') + 1]):
            empty, silent = self.sandbox(), self.server()
            script = empty.folder / 'cut.sh'
            script.write_text(cut, encoding='utf-8')
            empty.install(script, silent.url)
            self.assertEqual(silent.requests, [])
            self.assertEqual(list(empty.dest.iterdir()), [])

        # What is at the destination and is not MeuDock stays.
        for kind in ('folder', 'link'):
            with self.subTest(destination=kind):
                taken, silent = self.sandbox(), self.server()
                if kind == 'folder':
                    taken.app.mkdir()
                    (taken.app / 'notes.txt').write_text('mine')
                else:
                    taken.app.symlink_to(FIXTURES.apps['development'])
                before = tree(taken.dest)
                self.assert_fails(self.install(taken, silent))
                self.assertEqual(tree(taken.dest), before)
                self.assertEqual(silent.requests, [])

    def test_wrong_checksum_leaves_the_app_alone(self):
        sandbox, server = self.sandbox('development'), self.server(checksum='0' * 64)
        app = sandbox.start_app(sandbox.app)
        before = tree(sandbox.dest)
        result = self.install(sandbox, server)
        self.assert_fails(result)
        self.assertIn('SHA-256', result.stderr)
        self.assert_left_alone(sandbox, before, app)

    def test_other_certificate_leaves_the_app_alone(self):
        sandbox, server = self.sandbox('development'), self.server('other-certificate')
        app = sandbox.start_app(sandbox.app)
        before = tree(sandbox.dest)
        result = self.install(sandbox, server)
        self.assert_fails(result)
        self.assertIn('not signed with the certificate', result.stderr)
        self.assert_left_alone(sandbox, before, app)

    def test_failed_download_leaves_the_app_alone(self):
        latest = ('Could not check the latest release.', 'Não foi possível consultar a versão mais recente.')
        image = ('Could not download http', 'Não foi possível baixar http')
        checksum = ('Could not download the checksum', 'Não foi possível baixar a soma de verificação')
        cases = (('missing image', {'.dmg': 'missing'}, image),
                 ('missing checksum', {'.sha256': 'missing'}, checksum),
                 ('cut image', {'.dmg': 'cut'}, image),
                 ('cut checksum', {'.sha256': 'cut'}, checksum),
                 ('no server', None, latest))
        languages = (('en_US.UTF-8', 'Error: '), ('pt_BR.UTF-8', 'Erro: '))
        for failure, faults, messages in cases:
            for (locale, prefix), message in zip(languages, messages):
                with self.subTest(failure=failure, locale=locale):
                    sandbox, server = self.sandbox('development'), self.server()
                    if faults is None:
                        server.close()
                    else:
                        server.faults = faults
                    app = sandbox.start_app(sandbox.app)
                    before = tree(sandbox.dest)
                    result = self.install(sandbox, server, LANG=locale)
                    self.assert_fails(result)
                    self.assertIn(prefix + message, result.stderr)
                    # The installer says it, not the tools that would have read a file that is not there.
                    self.assertNotIn('shasum:', result.stderr)
                    self.assertNotIn('awk:', result.stderr)
                    self.assert_left_alone(sandbox, before, app)

    def test_same_release_is_not_downloaded(self):
        # The release itself, and a local build that is newer than it.
        for installed in ('release', 'newer'):
            with self.subTest(installed=installed):
                sandbox, server = self.sandbox(installed), self.server()
                app = sandbox.start_app(sandbox.app)
                before = tree(sandbox.dest)
                self.assert_succeeds(self.install(sandbox, server))
                self.assertEqual(server.requests, ['/releases/latest', f'/releases/tag/v{VERSION}'])
                self.assert_left_alone(sandbox, before, app)

    def test_local_build_is_replaced(self):
        builds = ('development', 'ad-hoc', 'other-certificate')
        cases = []
        for installed in builds:
            sandbox, server = self.sandbox(installed), self.server()
            if installed == 'other-certificate':
                # Tell it apart from the release it has to give way to.
                (sandbox.app / 'Contents/Resources/marker.txt').write_text('old')
            self.assertFalse(signature_holds(sandbox.app, FIXTURES.signer))
            cases.append((sandbox, server, {}))
        for installed, (sandbox, server, _), result in zip(builds, cases, self.install_together(cases)):
            with self.subTest(installed=installed):
                self.assert_succeeds(result)
                self.assertIn(f'/releases/download/v{VERSION}/MeuDock-{VERSION}.dmg', server.requests)
                self.assert_installed(sandbox)
                self.assert_nothing_left_behind(sandbox)

    def test_requirements(self):
        for machine in ({'MEUDOCK_TEST_MACOS': '13.6.9'}, {'MEUDOCK_TEST_ARCH': 'x86_64'},
                        {'MEUDOCK_TEST_ARCH': 'x86_64', 'MEUDOCK_TEST_TRANSLATED': '0'}):
            for locale in ('en_US.UTF-8', 'pt_BR.UTF-8'):
                with self.subTest(machine=machine, locale=locale):
                    sandbox, server = self.sandbox(), self.server()
                    result = self.install(sandbox, server, LANG=locale, **machine)
                    self.assert_fails(result)
                    self.assertIn('macOS 14', result.stderr)
                    self.assertIn('Apple Silicon', result.stderr)
                    self.assertEqual(server.requests, [])
                    self.assertEqual(list(sandbox.dest.iterdir()), [])
        sandbox, server = self.sandbox(), self.server()
        result = self.install(sandbox, server, MEUDOCK_TEST_UID='0')
        self.assert_fails(result)
        self.assertIn('without sudo', result.stderr)
        self.assertEqual(server.requests, [])
        # Apple Silicon, and a Terminal that Rosetta translates on it.
        for machine in ({'MEUDOCK_TEST_ARCH': 'arm64'},
                        {'MEUDOCK_TEST_ARCH': 'x86_64', 'MEUDOCK_TEST_TRANSLATED': '1'}):
            with self.subTest(machine=machine):
                sandbox, server = self.sandbox(), self.server()
                self.assert_succeeds(self.install(sandbox, server, MEUDOCK_TEST_MACOS='14.0', **machine))
                self.assert_installed(sandbox)

    def test_running_app_quits_before_the_swap(self):
        sandbox, server = self.sandbox('development'), self.server()
        # A copy that macOS runs from another place, and one with another identifier, both with spaces.
        translocated = sandbox.folder / 'App Translocation/1 2/d/MeuDock.app'
        other = sandbox.folder / 'Other copy/MeuDock.app'
        self.copy_app('development', translocated)
        self.copy_app('other-identifier', other)
        apps = [sandbox.start_app(sandbox.app, '-hideNativeDock', 'NO', MEUDOCK_TEST_SLOW_QUIT='1'),
                sandbox.start_app(translocated, MEUDOCK_TEST_SLOW_QUIT='1')]
        watcher = sandbox.start(['/bin/sh', '-c', 'while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; '
                                 'while :; do sleep 0.2; done', sandbox.app / 'Contents/MacOS/MeuDock', apps[0].pid])
        others = [sandbox.start_app(sandbox.app, '--agent-hook', 'claude'),
                  sandbox.start_app(sandbox.app, '--cli', 'widget', 'list'),
                  sandbox.start_app(sandbox.app, '--restore-orphaned-dock', '1'),
                  sandbox.start_app(other, '-hideNativeDock', 'NO'), watcher]

        server.dmg_allowed.clear()
        somebody_else = str(sandbox.app / 'Contents/MacOS/MeuDock')
        first = sandbox.popen(FIXTURES.installer, server.url, MEUDOCK_TEST_OTHER_USER=somebody_else)
        self.addCleanup(first.kill)
        self.assertTrue(server.dmg_requested.wait(20), 'the disk image was not requested')
        self.assertTrue(lock_path(sandbox.dest).is_symlink())
        # A second installation is refused while the first one runs, also from a session with another TMPDIR
        # and with the destination written with a slash, and nothing is quit before the checks.
        session = sandbox.folder / 'another session'
        session.mkdir()
        second = self.install(sandbox, server, TMPDIR=f'{session}/',
                              MEUDOCK_DEST=f'/System/Volumes/Data{sandbox.dest.resolve()}/')
        self.assert_fails(second)
        self.assertIn('Another installation', second.stderr)
        # Refused as well for another account of this Mac, which has a lock of its own and leaves none behind.
        other_account = os.getuid() + 1
        third = self.install(sandbox, server, MEUDOCK_TEST_UID=str(other_account))
        self.assert_fails(third)
        self.assertIn('Another installation', third.stderr)
        self.assertFalse(lock_path(sandbox.dest, other_account).is_symlink())
        self.assertTrue(lock_path(sandbox.dest).is_symlink())
        self.assertEqual(sandbox.calls('kill', 'signal'), [])
        server.dmg_allowed.set()
        output, errors = first.communicate(timeout=60)
        self.assertEqual(first.returncode, 0, output + errors)

        for app in apps:
            self.assertEqual(app.wait(5), 0)
        for process in others:
            self.assertIsNone(process.poll(), process.args)
        self.assertCountEqual(sandbox.calls('kill'), [f'kill -TERM {app.pid}' for app in apps])
        calls = sandbox.calls()
        swap = next(index for index, line in enumerate(calls)
                    if line.startswith('mv ') and line.endswith(f' -> {sandbox.app}'))
        for app in apps:
            self.assertIn(f'signal 15 to {app.pid} installed=old', calls)
            self.assertLess(calls.index(f'dock restored {app.pid}'), swap)
        reset = calls.index(f'tccutil reset All {APP_ID} installed=new')
        opened = calls.index(f'open {sandbox.app} installed=new')
        self.assertLess(swap, reset)
        self.assertLess(reset, opened)
        self.assert_installed(sandbox)
        self.assert_nothing_left_behind(sandbox)

    def test_app_that_does_not_quit_is_left_alone(self):
        sandbox, server = self.sandbox('development'), self.server()
        app = sandbox.start_app(sandbox.app, MEUDOCK_TEST_IGNORE_TERM='1')
        before = tree(sandbox.dest)
        started = time.monotonic()
        result = self.install(sandbox, server)
        waited = time.monotonic() - started
        self.assert_fails(result)
        self.assertIn('did not quit', result.stderr)
        self.assertGreater(waited, 8)
        self.assertLess(waited, 25)
        self.assertIsNone(app.poll(), 'MeuDock was killed')
        self.assertEqual(tree(sandbox.dest), before)
        self.assertEqual(sandbox.calls('kill'), [f'kill -TERM {app.pid}'])
        self.assertEqual(sandbox.calls('mv', 'open', 'tccutil'), [])
        self.assert_nothing_left_behind(sandbox)

    def test_failed_swap_restores_the_previous_app(self):
        # The new app cannot take its place, or it takes it and cannot be opened.
        not_opened = {'MEUDOCK_TEST_OPEN_FAILS': 'new'}
        faults = (('development', {'MEUDOCK_TEST_SWAP_FAILS': '1'}, False),
                  ('previous-release', not_opened, False),
                  # Another signature: the permissions are already cleared, and the previous app still comes back.
                  ('development', not_opened, True),
                  ('ad-hoc', not_opened, True))
        cases, running = [], []
        for installed, fault, _ in faults:
            sandbox, server = self.sandbox(installed), self.server()
            running.append((sandbox.start_app(sandbox.app), tree(sandbox.dest)))
            cases.append((sandbox, server, fault))
        results = self.install_together(cases)
        for (installed, fault, reset), (sandbox, _, _), (app, before), result in zip(faults, cases, running, results):
            with self.subTest(installed=installed, fault=fault):
                self.assert_fails(result)
                self.assertEqual(app.wait(5), 0)
                self.assertEqual(tree(sandbox.dest), before)
                # The one that was running is opened again, so the person is not left without a dock.
                calls = sandbox.calls()
                self.assertEqual(sandbox.calls('open')[-1:], [f'open {sandbox.app} installed=old'])
                self.assertLess(calls.index(f'dock restored {app.pid}'),
                                calls.index(f'open {sandbox.app} installed=old'))
                self.assertEqual(sandbox.calls('tccutil'),
                                 [f'tccutil reset All {APP_ID} installed=new'] if reset else [])
                self.assert_nothing_left_behind(sandbox)

    def test_language_follows_the_locale(self):
        english, portuguese = 'MeuDock needs macOS 14 or later', 'O MeuDock precisa do macOS 14 ou mais novo'
        cases = (
            ({}, english),
            ({'LANG': 'pt_BR.UTF-8'}, portuguese),
            ({'LANG': 'de_DE.UTF-8'}, english),
            ({'LC_MESSAGES': 'pt_PT.UTF-8', 'LANG': 'en_US.UTF-8'}, portuguese),
            ({'LC_MESSAGES': 'en_US.UTF-8', 'LANG': 'pt_BR.UTF-8'}, english),
            ({'LC_ALL': 'pt_BR.UTF-8', 'LC_MESSAGES': 'en_US.UTF-8', 'LANG': 'en_US.UTF-8'}, portuguese),
            ({'LC_ALL': 'en_US.UTF-8', 'LANG': 'pt_BR.UTF-8'}, english),
        )
        server = self.server()
        for locale, expected in cases:
            with self.subTest(locale=locale):
                result = self.install(self.sandbox(), server, MEUDOCK_TEST_MACOS='13.0', **locale)
                self.assertIn(expected, result.stderr)
                self.assertNotIn(portuguese if expected == english else english, result.stderr)

        # A whole update speaks one language from start to end.
        spoken = {
            'en_US.UTF-8': ['Downloading MeuDock 0.1.0…', 'Quitting MeuDock…', 'The signature of MeuDock changed',
                            'Installed MeuDock 0.1.0 at'],
            'pt_BR.UTF-8': ['Baixando o MeuDock 0.1.0…', 'Encerrando o MeuDock…', 'A assinatura do MeuDock mudou',
                            'MeuDock 0.1.0 instalado em'],
        }
        for locale, expected in spoken.items():
            with self.subTest(update=locale):
                sandbox = self.sandbox('development')
                sandbox.start_app(sandbox.app)
                result = self.install(sandbox, server, LANG=locale)
                self.assert_succeeds(result)
                lines = result.stdout.splitlines()
                self.assertEqual(len(lines), len(expected), result.stdout)
                for line, start in zip(lines, expected):
                    self.assertTrue(line.startswith(f'▸ {start}'), line)

        # No message to the person has one language only.
        script = INSTALLER.read_text(encoding='utf-8')
        messages = re.findall(r'(?<![\w-])(?:info|warn|fail) ("(?:\\.|[^"\\])*")( "(?:\\.|[^"\\])*")?', script)
        self.assertGreater(len(messages), 10)
        for first, second in messages:
            self.assertTrue(second, first)

    def test_permissions_reset_only_when_the_signature_changes(self):
        reset = f'tccutil reset All {APP_ID} installed=new'
        # Another signature; the same certificate; nothing installed before; and tccutil failing.
        cases = [(self.sandbox(installed), self.server(), extra) for installed, extra in (
            ('development', {}), ('previous-release', {}), (None, {}),
            ('development', {'MEUDOCK_TEST_TCCUTIL_FAILS': '1'}))]
        changed, same, first, failing = self.install_together(cases)
        sandboxes = [sandbox for sandbox, _, _ in cases]

        self.assert_succeeds(changed)
        self.assertIn('permissions again', changed.stdout)
        opened = f'open {sandboxes[0].app} installed=new'
        self.assertEqual(sandboxes[0].calls('tccutil', 'open'), [reset, opened])

        for sandbox, result in ((sandboxes[1], same), (sandboxes[2], first)):
            with self.subTest(sandbox=sandbox.folder.name):
                self.assert_succeeds(result)
                self.assert_installed(sandbox)
                self.assertNotIn('permissions', result.stdout + result.stderr)
                self.assertEqual(sandbox.calls('tccutil', 'open'), [f'open {sandbox.app} installed=new'])

        self.assert_succeeds(failing)
        self.assertIn('System Settings › Privacy & Security', failing.stderr)
        self.assert_installed(sandboxes[3])
        self.assertEqual(sandboxes[3].calls('tccutil', 'open'), [reset, f'open {sandboxes[3].app} installed=new'])

    def test_unreadable_signature_keeps_the_permissions(self):
        spoken = {
            'en_US.UTF-8': ('Could not read the signature', 'System Settings › Privacy & Security'),
            'pt_BR.UTF-8': ('Não foi possível ler a assinatura', 'Ajustes do Sistema › Privacidade e Segurança'),
        }
        cases = []
        for locale in spoken:
            sandbox = self.sandbox('development')
            # codesign answers "Permission denied", which says nothing about the signature.
            (sandbox.app / 'Contents/MacOS/MeuDock').chmod(0)
            cases.append((sandbox, self.server(), {'LANG': locale}))
        # No signature at all is another signature.
        unsigned = self.sandbox('development')
        run('/usr/bin/codesign', '--remove-signature', unsigned.app)
        cases.append((unsigned, self.server(), {}))
        *unreadable, last = self.install_together(cases)

        for (locale, expected), (sandbox, _, _), result in zip(spoken.items(), cases, unreadable):
            with self.subTest(locale=locale):
                self.assert_succeeds(result)
                self.assert_installed(sandbox)
                self.assertEqual(sandbox.calls('tccutil', 'open'), [f'open {sandbox.app} installed=new'])
                for text in expected:
                    self.assertIn(text, result.stderr)
                self.assert_nothing_left_behind(sandbox)

        self.assert_succeeds(last)
        self.assert_installed(unsigned)
        self.assertEqual(unsigned.calls('tccutil', 'open'),
                         [f'tccutil reset All {APP_ID} installed=new', f'open {unsigned.app} installed=new'])

    def test_real_app_is_untouched(self):
        before = real_meudock()
        sandbox, server = self.sandbox('development'), self.server()
        sandbox.start_app(sandbox.app)
        for command in ('tccutil', 'open', 'ps'):
            self.assertEqual(shutil.which(command, path=sandbox.env()['PATH']), str(sandbox.bin / command))
        self.assert_succeeds(self.install(sandbox, server))
        # The update went through the stand-ins.
        for command in ('ps ', 'tccutil ', 'open '):
            self.assertTrue(sandbox.calls(command), command)
        # Nothing goes around them by a full path or by another way of signalling.
        script = INSTALLER.read_text(encoding='utf-8')
        for around in ('/bin/ps', '/usr/bin/open', '/usr/bin/tccutil', '/bin/kill', 'pkill', 'killall', 'osascript'):
            self.assertNotIn(around, script)
        self.assertEqual(real_meudock(), before)
        self.assertEqual(before, REAL_BEFORE)


if __name__ == '__main__':
    unittest.main()
