#!/usr/bin/env python3
"""Verified latest working-tree snapshot + complete reachable Git history, no build required."""
from __future__ import annotations
import argparse
import hashlib
import json
import lzma
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

BLOCKED_DIRS = {'.git', '.dart_tool', 'build', 'artifacts', 'coverage', 'node_modules', '__pycache__', '.venv', 'Pods', '.symlinks', '.aws', '.ssh'}
SECRET_NAME = re.compile(r'(^|/)(\.env(?:\..*)?|credentials(?:\..*)?|id_rsa|id_ed25519|key\.properties)$|\.(pem|p12|pfx|jks|keystore)$', re.I)
SECRET_BYTES = re.compile(rb'-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----|(?:gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{40,}|AKIA[0-9A-Z]{16}|sk-proj-[A-Za-z0-9_-]{40,})')
EXCLUDED_SUFFIXES = {'.apk', '.aab', '.ipa', '.exe', '.msi', '.bundle', '.pyc'}

def git(root: Path, *args: str) -> bytes:
    return subprocess.check_output(['git', '-C', str(root), *args], stderr=subprocess.PIPE)

def excluded(name: str) -> bool:
    p = Path(name)
    return bool(set(p.parts) & BLOCKED_DIRS or p.suffix in EXCLUDED_SUFFIXES or name in {'android/local.properties', 'ios/Flutter/Generated.xcconfig', 'ios/Flutter/flutter_export_environment.sh'} or 'ephemeral' in p.parts)

def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()

def snapshot(root: Path) -> dict:
    names = git(root, 'ls-files', '-z', '--cached', '--others', '--exclude-standard').decode().split('\0')
    result = {}
    for name in sorted(set(names) - {''}):
        if excluded(name):
            continue
        if SECRET_NAME.search(name):
            raise ValueError(f'Credential-like path requires manual review: {name}')
        path = root / name
        if path.is_symlink():
            raise ValueError(f'Symlink requires manual review: {name}')
        if not path.exists():
            continue
        if not path.is_file():
            raise ValueError(f'Unsupported source entry: {name}')
        data = path.read_bytes()
        if SECRET_BYTES.search(data):
            raise ValueError(f'Potential credential requires manual review: {name}')
        result[name] = {'sha256': digest(data), 'executable': bool(path.stat().st_mode & 0o111)}
    return result

def revision(root: Path) -> dict:
    return {key: git(root, *args).decode() for key, args in {
        'head': ('rev-parse', 'HEAD'), 'refs': ('for-each-ref', '--format=%(refname) %(objectname)'),
        'index': ('ls-files', '--stage', '-z')}.items()}

def scan_history(root: Path) -> None:
    # The full history must never be silently rewritten/redacted. Fail closed if
    # recognizable credentials are found, including deleted historical blobs.
    seen = set()
    for line in git(root, 'rev-list', '--objects', '--all', 'HEAD').decode().splitlines():
        oid, _, name = line.partition(' ')
        if name and SECRET_NAME.search(name):
            raise ValueError(f'Credential-like historical path requires manual review: {name}')
        if oid in seen:
            continue
        seen.add(oid)
        kind = git(root, 'cat-file', '-t', oid).strip().decode()
        if kind in {'blob', 'commit', 'tag'}:
            if SECRET_BYTES.search(git(root, 'cat-file', kind, oid)):
                raise ValueError('Potential credential in Git history requires manual review')

RESTORE = '''#!/usr/bin/env python3
# Run in this extracted delivery folder. Destination must not exist.
import json, pathlib, shutil, subprocess, sys
base = pathlib.Path(__file__).resolve().parent
dest = pathlib.Path(sys.argv[1]).resolve()
if dest.exists(): raise SystemExit("Destination must not exist")
subprocess.run(["git", "clone", "--mirror", str(base / "history.bundle"), str(dest / ".git")], check=True)
subprocess.run(["git", "-C", str(dest), "config", "core.bare", "false"], check=True)
subprocess.run(["git", "-C", str(dest), "config", "--remove-section", "remote.origin"], check=True)
manifest = json.loads((base / "MANIFEST.json").read_text())
subprocess.run(["git", "-C", str(dest), "update-ref", "--no-deref", "HEAD", manifest["head"].strip()], check=True)
subprocess.run(["git", "-C", str(dest), "reset", "--mixed", "HEAD"], check=True)
shutil.copytree(base / "source", dest, dirs_exist_ok=True)
subprocess.run(["git", "-C", str(dest), "fsck", "--full"], check=True)
print("Restored working tree and complete reachable Git history; staged/unstaged distinction is not restored.")
'''

def package(root: Path, output: Path, *, before_recheck=None) -> dict:
    root, output = root.resolve(), output.resolve()
    if output.is_relative_to(root):
        raise ValueError('Output must be outside the source repository')
    if not output.name.endswith('.tar.xz'):
        raise ValueError('Output must end with .tar.xz')
    if git(root, 'rev-parse', '--is-shallow-repository').strip() == b'true':
        raise ValueError('Complete history required; shallow repository refused')
    start, files = revision(root), snapshot(root)
    scan_history(root)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='.latest-source-', dir=output.parent) as temp:
        temp = Path(temp)
        payload = temp / 'payload'
        source = payload / 'source'
        source.mkdir(parents=True)
        for name, info in files.items():
            target = source / name
            target.parent.mkdir(parents=True, exist_ok=True)
            data = (root / name).read_bytes()
            if digest(data) != info['sha256']:
                raise ValueError('Source changed while copying')
            target.write_bytes(data)
            target.chmod(0o755 if info['executable'] else 0o644)
        git(root, 'bundle', 'create', str(payload / 'history.bundle'), '--all', 'HEAD')
        git(root, 'bundle', 'verify', str(payload / 'history.bundle'))
        metadata = {'head': start['head'], 'refs': start['refs'], 'files': files,
                    'history': 'all reachable refs and HEAD; no reflogs, remote credentials or hooks',
                    'history_sha256': digest((payload / 'history.bundle').read_bytes())}
        (payload / 'MANIFEST.json').write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + '\n')
        (payload / 'restore.py').write_text(RESTORE)
        (payload / 'README.txt').write_text('Latest source snapshot. No build required.\nRestore: python3 restore.py /path/to/NEW-directory\nComplete reachable Git history is in history.bundle. Working-tree deletions and uncommitted files are preserved. Index staging distinction is not preserved.\nCredential checks are conservative heuristics, not a guarantee; review before sharing. Historical committed content is preserved verbatim and can include old artifacts.\n')
        archive = temp / 'candidate.tar.xz'
        with tarfile.open(archive, 'w:xz', preset=9) as tar:
            for path in sorted(payload.rglob('*')):
                tar.add(path, arcname=path.relative_to(payload), recursive=False)
        # Consume the complete compression stream, including the XZ footer.
        with lzma.open(archive, 'rb') as stream:
            while stream.read(1024 * 1024):
                pass
        extracted = temp / 'extracted'
        with tarfile.open(archive, 'r:xz') as tar:
            tar.extractall(extracted, filter='data')
        restored = temp / 'restored'
        subprocess.run(['python3', str(extracted / 'restore.py'), str(restored)], check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if snapshot(restored) != files or git(restored, 'for-each-ref', '--format=%(refname) %(objectname)').decode() != start['refs']:
            raise ValueError('Restored snapshot/history verification failed')
        if before_recheck:
            before_recheck()
        if revision(root) != start or snapshot(root) != files:
            raise ValueError('Concurrent source/index/ref change detected; previous delivery retained')
        # Both the verified archive and an extracted/restored copy exist before
        # replacement. os.replace never exposes a partial latest archive.
        with archive.open('rb') as stream:
            os.fsync(stream.fileno())
        os.replace(archive, output)
    return {'archive': str(output), 'sha256': digest(output.read_bytes()), 'bytes': output.stat().st_size, 'files': len(files), 'head': start['head'].strip()}

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    print(json.dumps(package(Path(__file__).resolve().parents[1], args.output), indent=2))
