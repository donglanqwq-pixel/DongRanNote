#!/usr/bin/env python3
"""Deliver the current working-tree source as a verified ZIP, without Git history."""

from __future__ import annotations

import argparse
import errno
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import tempfile
import zipfile

from prepare_apple_sync import BUNDLED_SOURCE, validate_bundle
from package_latest_source import SECRET_BYTES, SECRET_NAME, digest, excluded, git, revision


def contains_credential(data: bytes) -> bool:
    compiled_binary = data.startswith((b'\x7fELF', b'MZ'))
    for match in SECRET_BYTES.finditer(data):
        # TLS libraries contain standalone PEM delimiters for parsing keys.
        # A NUL-terminated delimiter has no encoded key body; actual PEM blocks
        # and token-shaped strings still require review, including in binaries.
        standalone_pem_marker = (
            compiled_binary
            and match.group().startswith(b'-----BEGIN ')
            and match.start() > 0
            and data[match.start() - 1:match.start()] == b'\0'
            and data[match.end():match.end() + 1] == b'\0'
        )
        if not standalone_pem_marker:
            return True
    return False


def source_snapshot(root: Path) -> dict:
    """Apply the existing snapshot policy plus local-only delivery exclusions."""
    names = git(root, 'ls-files', '-z', '--cached', '--others', '--exclude-standard')
    result = {}
    for name in sorted(set(names.decode('utf-8').split('\0')) - {''}):
        parts = PurePosixPath(name).parts
        if (excluded(name) or '.codex' in parts or name == 'ReadMeOnce.md'
                or parts[:2] in {('docs', 'Pencil'), ('test', 'failures')}):
            continue
        if PurePosixPath(name).is_absolute() or '..' in parts or '\\' in name:
            raise ValueError(f'Unsafe source path: {name}')
        if SECRET_NAME.search(name):
            raise ValueError(f'Credential-like path requires manual review: {name}')
        path = root / name
        # Reject linked parent directories too; a tracked child may otherwise
        # resolve outside the repository even when the child itself is regular.
        for component in (path, *path.parents):
            if component == root:
                break
            if component.is_symlink() or getattr(component, 'is_junction', lambda: False)():
                raise ValueError(f'Symlink/junction requires manual review: {name}')
        if not path.resolve().is_relative_to(root):
            raise ValueError(f'Source path escapes repository: {name}')
        if not path.exists():
            continue
        if not path.is_file():
            raise ValueError(f'Unsupported source entry: {name}')
        data = path.read_bytes()
        if contains_credential(data):
            raise ValueError(f'Potential credential requires manual review: {name}')
        result[name] = {'sha256': digest(data),
                        'executable': bool(path.stat().st_mode & 0o111)}
    return result


def checked_child(path: Path, parent: Path) -> Path:
    resolved = path.resolve()
    if resolved == parent or not resolved.is_relative_to(parent):
        raise ValueError(f'Path escapes expected directory: {path}')
    return resolved


def publish_candidate(candidate: Path, output: Path) -> None:
    """Publish exclusively, including a Desktop on a different Windows drive."""
    if os.name == 'nt':
        try:
            os.rename(candidate, output)
            return
        except OSError as error:
            if error.errno != errno.EXDEV:
                raise
        # Verification scratch files stay on the project drive. An exclusive
        # final-file copy keeps cross-drive delivery from overwriting a race.
        destination = output.open('xb')
        try:
            with destination, candidate.open('rb') as source:
                shutil.copyfileobj(source, destination)
                destination.flush()
                os.fsync(destination.fileno())
        except BaseException:
            output.unlink()
            raise
    else:
        os.link(candidate, output)


def verify_zip(archive: Path, destination: Path, prefix: str, metadata: dict) -> int:
    """Check CRC, exact inventory, and extracted bytes against the source manifest."""
    expected = {f'{prefix}/{name}' for name in metadata['files']}
    manifest_name = f'{prefix}/MANIFEST.json'
    expected.add(manifest_name)
    destination.mkdir()
    with zipfile.ZipFile(archive) as zipped:
        if zipped.testzip() is not None:
            raise ValueError('ZIP CRC verification failed')
        entries = zipped.infolist()
        if len(entries) != len(expected) or {entry.filename for entry in entries} != expected:
            raise ValueError('ZIP file inventory verification failed')
        for entry in entries:
            if entry.is_dir() or not stat.S_ISREG(entry.external_attr >> 16):
                raise ValueError(f'Unsupported ZIP entry: {entry.filename}')
            if entry.filename != manifest_name:
                name = entry.filename[len(prefix) + 1:]
                if bool((entry.external_attr >> 16) & 0o111) != metadata['files'][name]['executable']:
                    raise ValueError(f'ZIP mode verification failed: {name}')
            target = checked_child(destination / entry.filename, destination)
            target.parent.mkdir(parents=True, exist_ok=True)
            with zipped.open(entry) as source, target.open('xb') as output:
                shutil.copyfileobj(source, output)
    actual = {path.relative_to(destination).as_posix()
              for path in destination.rglob('*') if path.is_file()}
    if actual != expected:
        raise ValueError('Extracted file inventory verification failed')
    if json.loads((destination / manifest_name).read_text(encoding='utf-8')) != metadata:
        raise ValueError('Extracted manifest verification failed')
    for name, info in metadata['files'].items():
        if digest((destination / prefix / name).read_bytes()) != info['sha256']:
            raise ValueError(f'Extracted content verification failed: {name}')
    project = destination / prefix
    if (project / 'ios/Runner.xcodeproj/project.pbxproj').is_file():
        validate_bundle(project / BUNDLED_SOURCE)
        for path in ('ios/Flutter/NoteSyncSDK.xcconfig', 'tool/prepare_apple_sync.py',
                     'tool/apple_sdk_build.py'):
            if not (project / path).is_file():
                raise ValueError(f'Missing Apple SDK build input: {path}')
    return len(entries)


def package(root: Path, output: Path, *, before_recheck=None) -> dict:
    root, output = root.resolve(), output.absolute()
    # Check the unresolved filename too, including dangling links.
    if output.exists() or output.is_symlink():
        raise FileExistsError(f'Output already exists: {output}')
    output = output.resolve()
    if output.is_relative_to(root):
        raise ValueError('Output must be outside the source repository')
    if output.suffix.lower() != '.zip':
        raise ValueError('Output must end with .zip')
    start, files = revision(root), source_snapshot(root)
    if 'MANIFEST.json' in files:
        raise ValueError('Reserved delivery path already exists: MANIFEST.json')
    if 'pubspec.yaml' not in files:
        raise ValueError('Source pubspec.yaml is required')
    pubspec = (root / 'pubspec.yaml').read_bytes()
    if digest(pubspec) != files['pubspec.yaml']['sha256']:
        raise ValueError('Source changed while reading version')
    match = re.search(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+(?:\+[0-9]+)?)\s*$',
                      pubspec.decode('utf-8'), re.M)
    if not match:
        raise ValueError('Expected a numeric pubspec version')
    version = match.group(1)
    prefix = f'DongRanNote-{version.split("+", 1)[0]}'
    metadata = {'application': '冬冉Note', 'version': version, 'archive': output.name,
                'head': start['head'].strip(), 'git_history_included': False,
                'source': 'current Git-listed working tree; deleted files omitted',
                'files': files}
    output.parent.mkdir(parents=True, exist_ok=True)
    parent = output.parent.resolve()
    temporary_parent = checked_child(root / 'build' / 'tool-temp', root)
    temporary_parent.mkdir(parents=True, exist_ok=True)
    temp = Path(tempfile.mkdtemp(prefix='.source-zip-', dir=temporary_parent)).resolve()
    checked_child(temp, temporary_parent)
    try:
        candidate = checked_child(temp / 'candidate.zip', temp)
        with zipfile.ZipFile(candidate, 'x', zipfile.ZIP_DEFLATED, compresslevel=9) as zipped:
            for name, info in files.items():
                data = (root / name).read_bytes()
                if digest(data) != info['sha256']:
                    raise ValueError('Source changed while copying')
                entry = zipfile.ZipInfo(f'{prefix}/{name}')
                entry.create_system = 3
                entry.external_attr = (stat.S_IFREG | (0o755 if info['executable'] else 0o644)) << 16
                zipped.writestr(entry, data, compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
            entry = zipfile.ZipInfo(f'{prefix}/MANIFEST.json')
            entry.create_system = 3
            entry.external_attr = (stat.S_IFREG | 0o644) << 16
            zipped.writestr(entry, json.dumps(metadata, ensure_ascii=False, indent=2) + '\n',
                            compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
        entries = verify_zip(candidate, checked_child(temp / 'extracted', temp), prefix, metadata)
        if before_recheck:
            before_recheck()
        if revision(root) != start or source_snapshot(root) != files:
            raise ValueError('Concurrent source/index/ref change detected; no delivery published')
        with candidate.open('r+b') as stream:
            os.fsync(stream.fileno())
        checked_child(candidate, temp)
        checked_child(output, parent)
        publish_candidate(candidate, output)
        return {'archive': str(output), 'bytes': output.stat().st_size,
                'version': version, 'files': len(files), 'entries': entries,
                'zip_crc_verified': True, 'extracted_source_verified': True}
    finally:
        checked_child(temp, temporary_parent)
        if temp.is_symlink() or getattr(temp, 'is_junction', lambda: False)():
            raise ValueError('Temporary directory became a link; refusing cleanup')
        shutil.rmtree(temp)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path, help='Explicit new ZIP path outside the repository.')
    args = parser.parse_args()
    print(json.dumps(package(Path(__file__).resolve().parents[1], args.output),
                     ensure_ascii=False, indent=2))
