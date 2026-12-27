#!/usr/bin/env python3
"""Build bilingual release notes from merged pull request sections."""
import argparse
import json
import re
import subprocess
import sys


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout.strip()


def sections(body):
    parts = [[], []]
    inside = False
    language = 0
    for line in (body or '').splitlines():
        if line.strip() == '## Release notes':
            inside = True
        elif inside and line.startswith('## '):
            break
        elif inside and line.strip() == '### Portuguese':
            language = 1
        elif inside:
            parts[language].append(line)
    return ['\n'.join(part).strip() for part in parts]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ('tag', 'sha256', 'repo'):
        parser.add_argument('--' + arg, required=True)
    parser.add_argument('--head', default='HEAD')
    args = parser.parse_args()
    previous = None
    # Exclude the requested tag even when it already points at head.
    tags = run('git', 'tag', '--merged', args.head, '--list', 'v*').splitlines()
    candidates = [t for t in tags if t != args.tag and re.fullmatch(r'v[0-9]+(?:\.[0-9]+)*', t)]
    if candidates:
        previous = max(candidates, key=lambda t: tuple(map(int, t[1:].split('.'))))
    changes = [[], []]
    if previous:
        numbers = set()
        for subject in run('git', 'log', '--first-parent', '--format=%s', f'{previous}..{args.head}').splitlines():
            match = re.search(r'^Merge pull request #(\d+)|\(#(\d+)\)$', subject)
            if match:
                numbers.add(int(match[1] or match[2]))
        for number in sorted(numbers):
            pull = json.loads(run('gh', 'pr', 'view', str(number), '--repo', args.repo, '--json', 'number,body'))
            english, portuguese = sections(pull['body'])
            # Notes written in one language serve both: the other part must not call that maintenance.
            for language, text in enumerate((english or portuguese, portuguese or english)):
                if text:
                    changes[language].append(text + f' (#{number})')
    defaults = ('Maintenance release.', 'Versão de manutenção.') if previous else ('First public version.', 'Primeira versão pública.')
    version = args.tag.removeprefix('v')
    url = f'https://github.com/{args.repo}/releases/download/{args.tag}'
    command = f'```bash\ncurl -fsSL {url}/install.sh | bash\n```'
    image = f'MeuDock-{version}.dmg'
    english = [f'# MeuDock {version}', '\n\n'.join(changes[0]) or defaults[0],
               '## Install or update', f'[Download {image}]({url}/{image})', command,
               'Requires macOS 14 or newer and Apple Silicon. This app is not notarized. '
               'Open System Settings › Privacy & Security › Open Anyway.', f'SHA-256: `{args.sha256}`']
    portuguese = ['# Português', '\n\n'.join(changes[1]) or defaults[1], '## Instalar ou atualizar',
                  f'[Baixar {image}]({url}/{image})', command,
                  'Requer macOS 14 ou mais recente e Apple Silicon. Este app não é notarizado. '
                  'Abra Ajustes do Sistema › Privacidade e Segurança › Abrir Mesmo Assim.', f'SHA-256: `{args.sha256}`']
    sys.stdout.write('\n\n'.join(english + portuguese) + '\n')


if __name__ == '__main__':
    main()
