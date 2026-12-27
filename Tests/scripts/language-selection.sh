#!/bin/bash
# Exercise Foundation's real bundle language selection without launching MeuDock.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TEMP="$(mktemp -d "${TMPDIR:-/tmp}/meudock-language.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT
BUNDLE="$TEMP/LanguageProbe.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources" "$TEMP/home"
cp "$ROOT/Resources/Info.plist" "$BUNDLE/Contents/Info.plist"
cp -R "$ROOT/Resources/en.lproj" "$ROOT/Resources/pt.lproj" "$BUNDLE/Contents/Resources/"
python3 - "$BUNDLE/Contents/Info.plist" <<'PY'
import plistlib, sys, uuid
p = sys.argv[1]
with open(p, 'rb') as f:
    info = plistlib.load(f)
info['CFBundleIdentifier'] = 'com.lucasruon.MeuDock.language-test.' + uuid.uuid4().hex
info['CFBundleExecutable'] = 'LanguageProbe'
with open(p, 'wb') as f:
    plistlib.dump(info, f)
PY
cat > "$TEMP/main.swift" <<'SWIFT'
import Foundation
let bundle = Bundle.main
var permissions: [String: String] = [:]
for key in bundle.infoDictionary!.keys where key.hasPrefix("NS") && key.hasSuffix("UsageDescription") {
    permissions[key] = bundle.object(forInfoDictionaryKey: key) as? String
}
let result: [String: Any] = [
    "language": bundle.preferredLocalizations.first ?? "",
    "settings": bundle.localizedString(forKey: "Settings…", value: nil, table: nil),
    "permissions": permissions,
]
let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
print(String(decoding: data, as: UTF8.self))
SWIFT
if ! swiftc -module-cache-path "$ROOT/.build/clang-cache" "$TEMP/main.swift" -o "$BUNDLE/Contents/MacOS/LanguageProbe"; then
    echo 'FAILED language probe compilation'
    exit 1
fi
python3 - "$ROOT" "$TEMP" "$BUNDLE/Contents/MacOS/LanguageProbe" <<'PY'
from concurrent.futures import ThreadPoolExecutor
import json, os, pathlib, subprocess, sys
root, temp, executable = sys.argv[1:]
before = json.loads((pathlib.Path(root) / 'Tests/scripts/permissions-reference.json').read_text())
cases = [('de-DE', 'en', 'Settings…'), ('pt-PT,en', 'pt', 'Ajustes…'),
         ('es-ES,pt-BR', 'pt', 'Ajustes…'), ('en-GB,pt-BR', 'en', 'Settings…'), ('pt-BR', 'pt', 'Ajustes…')]
def run(case):
    languages, language, text = case
    env = dict(os.environ, CFFIXED_USER_HOME=temp + '/home')
    args = '(' + ','.join('"' + item + '"' for item in languages.split(',')) + ')'
    process = subprocess.run([executable, '-AppleLanguages', args], env=env, capture_output=True, text=True)
    if process.returncode:
        return f'FAILED {languages}: {process.stderr}', False, language
    actual = json.loads(process.stdout)
    expected = {key: pair[0 if language == 'pt' else 1] for key, pair in before.items()}
    valid = actual['permissions'] == expected and len(expected) == 10
    message = (f'ok {languages} -> {language} {text}' if actual['language'] == language and actual['settings'] == text
               else f'FAILED {languages}: {actual}')
    return message, valid, language
with ThreadPoolExecutor(max_workers=5) as pool:
    results = list(pool.map(run, cases))
for message, _, _ in results:
    print(message)
for language in ('en', 'pt'):
    valid = all(ok for _, ok, lang in results if lang == language)
    print(f'{"ok" if valid else "FAILED"} permissions {language} 10')
sys.exit(int(any(message.startswith('FAILED') or not ok for message, ok, _ in results)))
PY
