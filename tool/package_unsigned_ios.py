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
import re
import stat
import struct
import tempfile
import zipfile
from xml.parsers.expat import ExpatError


class PackageError(ValueError):
    """Bundle is not safe or suitable for an unsigned iPhoneOS archive."""


def validate_macho(stream, size: int) -> None:
    """Validate ARM64 device slices, including their own CPU and platform headers."""
    def read_at(offset, length):
        stream.seek(offset)
        data = stream.read(length)
        if len(data) != length:
            raise PackageError('Truncated Mach-O executable')
        return data

    def thin(offset, length, expected_cpu=None):
        if length < 32:
            raise PackageError('Truncated Mach-O header')
        header = read_at(offset, 32)
        endian = {b'\xcf\xfa\xed\xfe': '<', b'\xfe\xed\xfa\xcf': '>'}.get(header[:4])
        if endian is None:
            raise PackageError('Expected a 64-bit Mach-O slice')
        _, cpu, subtype, kind, count, command_bytes, _, _ = struct.unpack(endian + '8I', header)
        if cpu != 0x0100000C or kind != 2 or (subtype & 0xFFFFFF) not in (0, 1, 2):
            raise PackageError('Expected an ARM64 Mach-O application executable')
        if expected_cpu is not None and expected_cpu != (cpu, subtype):
            raise PackageError('Fat architecture entry does not match its Mach-O slice')
        if command_bytes > length - 32 or count > command_bytes // 8:
            raise PackageError('Invalid Mach-O load command bounds')
        position = offset + 32
        end = position + command_bytes
        device_platform = False
        for _ in range(count):
            if position + 8 > end:
                raise PackageError('Truncated Mach-O load command')
            command, command_size = struct.unpack(endian + '2I', read_at(position, 8))
            if command_size < 8 or command_size % 8 or position + command_size > end:
                raise PackageError('Invalid Mach-O load command size')
            if command == 0x32:  # LC_BUILD_VERSION
                if command_size < 24:
                    raise PackageError('Truncated Mach-O build version')
                platform, _, _, tools = struct.unpack(endian + '4I', read_at(position + 8, 16))
                if platform != 2 or command_size != 24 + tools * 8:
                    raise PackageError('Mach-O build platform must be iOS device, not simulator')
                device_platform = True
            elif command in (0x24, 0x25, 0x2F, 0x30):
                # Legacy minimum-version commands: macOS, iOS, tvOS, watchOS.
                if command != 0x25 or command_size != 16:
                    raise PackageError('Mach-O minimum platform must be iOS device')
                device_platform = True
            position += command_size
        if position != end or not device_platform:
            raise PackageError('Missing or inconsistent iOS device load commands')

    magic = read_at(0, 4)
    fat_format = {
        b'\xca\xfe\xba\xbe': ('>', False), b'\xbe\xba\xfe\xca': ('<', False),
        b'\xca\xfe\xba\xbf': ('>', True), b'\xbf\xba\xfe\xca': ('<', True),
    }.get(magic)
    if fat_format is None:
        thin(0, size)
        return
    endian, wide = fat_format
    count, = struct.unpack(endian + 'I', read_at(4, 4))
    entry_size = 32 if wide else 20
    table_end = 8 + count * entry_size
    if not count or table_end > size:
        raise PackageError('Invalid fat Mach-O architecture table')
    slices = []
    architectures = set()
    for index in range(count):
        entry = struct.unpack(endian + ('IIQQII' if wide else '5I'),
                              read_at(8 + index * entry_size, entry_size))
        cpu, subtype, offset, length, alignment = entry[:5]
        if cpu != 0x0100000C or (cpu, subtype) in architectures:
            raise PackageError('Fat executable contains unsupported or duplicate architectures')
        if (alignment > 63 or offset % (1 << alignment) or offset < table_end
                or length < 32 or offset > size or length > size - offset
                or (wide and entry[5] != 0)):
            raise PackageError('Invalid fat Mach-O slice bounds or alignment')
        architectures.add((cpu, subtype))
        slices.append((offset, length, cpu, subtype))
    previous_end = table_end
    for offset, length, cpu, subtype in sorted(slices):
        if offset < previous_end:
            raise PackageError('Overlapping fat Mach-O slices')
        thin(offset, length, (cpu, subtype))
        previous_end = offset + length


def validate_metadata(info: dict, expected_bundle_id=None, expected_version=None) -> None:
    if not isinstance(info, dict):
        raise PackageError('Info.plist must be a dictionary')
    for field in ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion'):
        if not isinstance(info.get(field), str) or not info[field].strip():
            raise PackageError(f'Missing or invalid {field}')
    if expected_bundle_id is not None and info['CFBundleIdentifier'] != expected_bundle_id:
        raise PackageError('Bundle ID does not match expected Bundle ID')
    if expected_version is not None:
        version, separator, build = expected_version.partition('+')
        if not separator or not version or not build or '+' in build:
            raise PackageError('Expected version must use NAME+BUILD format')
        if (info['CFBundleShortVersionString'], info['CFBundleVersion']) != (version, build):
            raise PackageError('App version/build does not match expected version')


def validate_app(app: Path, expected_bundle_id=None, expected_version=None) -> dict:
    if app.is_symlink() or not app.is_dir() or app.suffix != '.app':
        raise PackageError('Expected an existing, non-symlink .app directory')
    try:
        info = plistlib.loads((app / 'Info.plist').read_bytes())
    except (OSError, plistlib.InvalidFileException, ValueError, ExpatError) as error:
        raise PackageError('Missing or invalid Info.plist') from error
    validate_metadata(info, expected_bundle_id, expected_version)
    if info.get('CFBundlePackageType') != 'APPL':
        raise PackageError('Bundle is not an application')
    platforms = info.get('CFBundleSupportedPlatforms')
    if platforms != ['iPhoneOS']:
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
        validate_macho(stream, executable.stat().st_size)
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


def snapshot_origin(path: Path, version: str) -> dict[str, str]:
    """A working-tree ZIP can contain changes beyond its base commit."""
    if not path.is_file():
        return {}
    try:
        source = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError) as error:
        raise PackageError('Cannot read source MANIFEST.json') from error
    if not isinstance(source, dict) or source.get('application') != '冬冉Note':
        return {}
    if source.get('version') != version:
        raise PackageError('Source MANIFEST.json version differs from Runner.app')
    result = {}
    head = source.get('head')
    if isinstance(head, str) and re.fullmatch(r'[0-9a-f]{40}|[0-9a-f]{64}', head):
        result['source_base_commit'] = head
    archive = source.get('archive')
    if isinstance(archive, str) and re.fullmatch(r'DongRanNote-\d{8}-\d{9}-source\.zip', archive):
        result['source_archive'] = archive
    return result


def package_app(app: Path, output: Path, commit: str = 'unknown', *,
                expected_bundle_id: str | None = None,
                expected_version: str | None = None) -> dict:
    app = app.absolute()
    output = output.absolute()
    info = validate_app(app, expected_bundle_id, expected_version)
    origin = {}
    if commit == 'unknown':
        version = f"{info.get('CFBundleShortVersionString')}+{info.get('CFBundleVersion')}"
        origin = snapshot_origin(Path(__file__).resolve().parents[1] / 'MANIFEST.json', version)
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
            root = 'Payload/' + app.name + '/'
            archived_info = plistlib.loads(archive.read(root + 'Info.plist'))
            validate_metadata(archived_info, expected_bundle_id, expected_version)
            if archived_info != info:
                raise PackageError('Archived Info.plist changed during packaging')
            executable = archive.getinfo(root + info['CFBundleExecutable'])
            mode = executable.external_attr >> 16
            if executable.create_system != 3 or not stat.S_ISREG(mode) or not mode & 0o111:
                raise PackageError('Archived main executable has lost its executable permission')
            with archive.open(executable) as stream:
                validate_macho(stream, executable.file_size)
        with temporary_path.open('rb') as stream:
            digest = hashlib.file_digest(stream, 'sha256').hexdigest()
        manifest = {
            'kind': 'unsigned-ios-manual-signing-input', 'signed_by_this_tool': False,
            'installable_without_signing': False, 'device_tested': False,
            'native_test_status': 'not-run-by-packager',
            'source_commit': commit, **origin, 'bundle_id': info['CFBundleIdentifier'],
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
    parser.add_argument('--expected-bundle-id', help='Require this exact Bundle ID in the final IPA.')
    parser.add_argument('--expected-version', help='Require this exact NAME+BUILD in the final IPA.')
    arguments = parser.parse_args()
    try:
        result = package_app(arguments.app, arguments.output, arguments.commit,
                             expected_bundle_id=arguments.expected_bundle_id,
                             expected_version=arguments.expected_version)
    except (OSError, PackageError) as error:
        parser.exit(1, f'Unsigned iOS packaging failed: {error}\n')
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
