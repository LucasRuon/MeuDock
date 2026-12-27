#!/bin/bash
# Compare the app version with local and remote release tags.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 - <<'PY'
import os, plistlib, re, subprocess, sys

def git(*args):
    return subprocess.run(['git', *args], check=True, capture_output=True, text=True).stdout

def version_tuple(value):
    values = list(map(int, value.split('.')))
    while len(values) > 1 and values[-1] == 0:
        values.pop()
    return tuple(values)

try:
    with open('Resources/Info.plist', 'rb') as file:
        version = plistlib.load(file)['CFBundleShortVersionString']
    # Three numbers, the only form install.sh accepts.
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
        raise ValueError('Invalid app version.')
    tag = 'v' + version
    tags = set(git('tag', '-l', 'v*').splitlines())
    # Query all remote tags: a higher remote version must also prevent publication.
    remote = git('ls-remote', '--tags', 'origin')
    tags.update(line.split('\t')[1].removeprefix('refs/tags/').removesuffix('^{}')
                for line in remote.splitlines())
    versions = [version_tuple(t[1:]) for t in tags if re.fullmatch(r'v[0-9]+(?:\.[0-9]+)*', t)]
    publish = tag not in tags and (not versions or version_tuple(version) > max(versions))
    output = f'version={version}\ntag={tag}\npublish={str(publish).lower()}\n'
    if os.environ.get('GITHUB_OUTPUT'):
        with open(os.environ['GITHUB_OUTPUT'], 'a') as file:
            file.write(output)
    print(output, end='')
except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
    sys.exit(f'Release plan failed; could not verify version and origin tags: {error}')
PY
