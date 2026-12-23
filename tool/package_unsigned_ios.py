#!/usr/bin/env python3
"""Package a previously built iPhoneOS .app for MANUAL signing, without signing.

This script never compiles, signs, or claims installability. It validates the
bundle, preserves executable permissions and internal symlinks, atomically
writes the IPA, then emits a SHA-256 sidecar and provenance manifest.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import struct
import tempfile
import zipfile


class PackageError(ValueError):
    """Bundle is not safe or suitable for an unsigned iPhoneOS archive."""


def validate_app(app: Path) -> dict:
    if app.is_symlink() or not app.is_dir() or app.suffix != '.app':
        raise PackageError('Expected an existing, non-symlink .app directory')
    try:
        info = plistlib.loads((app / 'Info.plist').read_bytes())
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        raise PackageError('Missing or invalid Info.plist') from error
    if not isinstance(info, dict):
        raise PackageError('Info.plist must be a dictionary')
    if info.get('CFBundlePackageType') != 'APPL':
        raise PackageError('Bundle is not an application')
    platforms = info.get('CFBundleSupportedPlatforms')
    if not isinstance(platforms, list) or 'iPhoneOS' not in platforms:
        raise PackageError('Only iPhoneOS device bundles are accepted, not simulators')
    if info.get('DTPlatformName', 'iphoneos') != 'iphoneos':
        raise PackageError('Bundle platform must be iphoneos')
    name = info.get('CFBundleExecutable')
    if not isinstance(name, str) or not name or name in ('.', '..') or '/' in name or '\\' in name:
        raise PackageError('Invalid executable name')
    executable = app / name
    if executable.is_symlink() or not executable.is_file():
        raise PackageError('Main executable must be a regular file')
    if not executable.stat().st_mode & 0o111:
        raise PackageError('Main executable has lost its executable permission')
    with executable.open('rb') as stream:
        header = stream.read(32)
    if len(header) != 32:
        raise PackageError('Truncated executable')
    magic, cpu, _, kind, *_ = struct.unpack('<8I', header)
    # Flutter release iOS is a thin 64-bit ARM application (MH_EXECUTE).
    if magic != 0xFEEDFACF or cpu != 0x0100000C or kind != 2:
        raise PackageError('Expected a thin ARM64 Mach-O application executable')
    if not isinstance(info.get('CFBundleIdentifier'), str) or not info['CFBundleIdentifier']:
        raise PackageError('Missing bundle identifier')
    if (app / 'embedded.mobileprovision').exists():
        raise PackageError('Provisioning profile found: refuse to distribute signing material')
    return info


def bundle_entries(app: Path) -> list[Path]:
    root = app.resolve()
    entries = [app, *sorted(app.rglob('*'))]
    for entry in entries:
        mode = entry.lstat().st_mode
        if entry.is_symlink():
            target = os.readlink(entry)
            if os.path.isabs(target):
                raise PackageError(f'Absolute symlink: {entry.relative_to(app)}')
            try:
                entry.resolve(strict=True).relative_to(root)
            except (OSError, RuntimeError, ValueError) as error:
                raise PackageError(f'Unsafe or broken symlink: {entry.relative_to(app)}') from error
        elif not (stat.S_ISREG(mode) or stat.S_ISDIR(mode)):
            raise PackageError(f'Unsupported filesystem entry: {entry.relative_to(app)}')
        if entry.name == 'embedded.mobileprovision' or entry.suffix.lower() in ('.p12', '.p8', '.key'):
            raise PackageError(f'Possible signing material in app: {entry.relative_to(app)}')
    return entries


def package_app(app: Path, output: Path, commit: str = 'unknown') -> dict:
    app = app.absolute()
    output = output.absolute()
    info = validate_app(app)
    entries = bundle_entries(app)
    if output.suffix != '.ipa':
        raise PackageError('Output must have .ipa extension')
    try:
        output.resolve().relative_to(app.resolve())
    except ValueError:
        pass
    else:
        raise PackageError('Output must be outside the source app')
    output.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix='.unsigned-', suffix='.zip', dir=output.parent)
    os.close(descriptor)
    temporary_path = Path(temporary)
    try:
        with zipfile.ZipFile(temporary_path, 'w', compression=zipfile.ZIP_DEFLATED,
                             compresslevel=6, allowZip64=True) as archive:
            for entry in entries:
                relative = entry.relative_to(app.parent).as_posix()
                name = 'Payload/' + relative
                metadata = entry.lstat()
                item = zipfile.ZipInfo(name + ('/' if stat.S_ISDIR(metadata.st_mode) else ''))
                item.create_system = 3
                item.external_attr = (metadata.st_mode & 0xFFFF) << 16
                item.compress_type = zipfile.ZIP_DEFLATED
                if entry.is_symlink():
                    archive.writestr(item, os.readlink(entry).encode('utf-8'))
                elif entry.is_dir():
                    archive.writestr(item, b'')
                else:
                    with entry.open('rb') as source, archive.open(item, 'w', force_zip64=True) as dest:
                        while chunk := source.read(1024 * 1024):
                            dest.write(chunk)
        with zipfile.ZipFile(temporary_path) as archive:
            if archive.testzip() is not None:
                raise PackageError('Archive CRC verification failed')
        with temporary_path.open('rb') as stream:
            digest = hashlib.file_digest(stream, 'sha256').hexdigest()
        manifest = {
            'kind': 'unsigned-ios-manual-signing-input', 'signed_by_this_tool': False,
            'installable_without_signing': False, 'device_tested': False,
            'native_test_status': 'not-run-by-packager',
            'source_commit': commit, 'bundle_id': info['CFBundleIdentifier'],
            'version': info.get('CFBundleShortVersionString'), 'build': info.get('CFBundleVersion'),
            'archive': output.name, 'sha256': digest, 'bytes': temporary_path.stat().st_size,
            'entries': len(entries),
        }
        os.replace(temporary_path, output)
        output.with_suffix('.ipa.sha256').write_text(f'{digest}  {output.name}\n', encoding='utf-8')
        output.with_suffix('.ipa.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
        return manifest
    finally:
        temporary_path.unlink(missing_ok=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--commit', default=os.environ.get('GITHUB_SHA', 'unknown'))
    arguments = parser.parse_args()
    try:
        result = package_app(arguments.app, arguments.output, arguments.commit)
    except (OSError, PackageError) as error:
        parser.exit(1, f'Unsigned iOS packaging failed: {error}\n')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
