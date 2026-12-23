"""Prepare only build diagnostics for the public workflow's failure artifact."""

from collections import deque
from pathlib import Path
import re


LOGS = (
    'build/ipa-logs/setup.log', 'build/ipa-logs/packages.log',
    'build/ipa-logs/configure.log', 'build/ipa-logs/compile.log',
    'build/apple-sync/sdk-build.log', 'build/ipa-logs/package.log',
)
SECRET = re.compile(
    r'(?i)(?:https?://[^/\s]+@'
    r'|\b[\w-]*(?:password|secret|token|api[_-]?key|private[_-]?key|authorization|cookie)'
    r"""(?:\\?["'])?\s*\\?[=:]"""
    r'|\b(?:github_pat_|gh[pousr]_)[a-zA-Z0-9_]+|[?&](?:sig|signature|x-amz-signature)='
    r'|\b(?:Bearer|Basic)\s+[A-Za-z0-9+_=./-]{8,}|(?:-D|--)dart-defines?\b)'
)
EXPORT = re.compile(r'(?:^|\s)export\s+[A-Za-z_]\w*\\?=')


def sanitized(lines):
    private_key = False
    for line in lines:
        if '-----BEGIN ' in line and 'PRIVATE KEY-----' in line:
            private_key = True
        if private_key:
            if '-----END ' in line and 'PRIVATE KEY-----' in line:
                private_key = False
            continue
        if EXPORT.search(line):
            continue
        yield '[redacted]\n' if SECRET.search(line) else line


def collect():
    output = Path('build/ipa-diagnostics')
    output.mkdir(parents=True, exist_ok=True)
    for name in LOGS:
        source = Path(name)
        if not source.is_file() or source.is_symlink():
            continue
        tail = deque(maxlen=60)
        with source.open(encoding='utf-8', errors='replace') as stream, \
                (output / source.name).open('w', encoding='utf-8') as target:
            for line in sanitized(stream):
                target.write(line)
                tail.append(line)
        print(f'Last lines of {source.name}:')
        for line in tail:
            print('  | ' + line.rstrip()[:1200])


if __name__ == '__main__':
    collect()
