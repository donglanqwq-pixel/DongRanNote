#!/usr/bin/env python3
"""Synthetic bundle tests: these do NOT build, sign, or validate iOS runtime behavior."""
import hashlib
import io
import json
import os
from pathlib import Path
import plistlib
import stat
import struct
import tempfile
import unittest
from unittest import mock
import zipfile

from package_unsigned_ios import PackageError, main, package_app, validate_macho


def macho(cpu=0x0100000C, subtype=0, platform=2, legacy=False):
    """Synthetic structure only; it is not a runnable binary."""
    command = (struct.pack('<4I', 0x25, 16, 0, 0) if legacy else
               struct.pack('<6I', 0x32, 24, platform, 0, 0, 0))
    return struct.pack('<8I', 0xFEEDFACF, cpu, subtype, 2, 1, len(command), 0, 0) + command


def fat_macho(slices, wide=False, endian='>'):
    magic = 0xCAFEBABF if wide else 0xCAFEBABE
    table_size = 8 + len(slices) * (32 if wide else 20)
    data = bytearray(struct.pack(endian + '2I', magic, len(slices)))
    payload = bytearray()
    for cpu, subtype, binary in slices:
        fields = (cpu, subtype, table_size + len(payload), len(binary), 0)
        data.extend(struct.pack(endian + ('IIQQII' if wide else '5I'),
                                *(fields + (0,) if wide else fields)))
        payload.extend(binary)
    return bytes(data + payload)


class MachOValidationTests(unittest.TestCase):
    def validate(self, data):
        validate_macho(io.BytesIO(data), len(data))

    def test_accepts_thin_device_and_legacy(self):
        self.validate(macho())
        self.validate(macho(legacy=True))

    def test_accepts_fat_device_formats(self):
        for wide in (False, True):
            for endian in ('<', '>'):
                with self.subTest(wide=wide, endian=endian):
                    self.validate(fat_macho([(0x0100000C, 0, macho()),
                                             (0x0100000C, 2, macho(subtype=2))], wide, endian))

    def test_rejects_simulator_even_with_arm64_cpu(self):
        with self.assertRaises(PackageError): self.validate(macho(platform=7))
        with self.assertRaises(PackageError):
            self.validate(fat_macho([(0x0100000C, 0, macho(platform=7))]))

    def test_rejects_mixed_x86_and_spoofed_fat_headers(self):
        candidates = [
            [(0x0100000C, 0, macho()), (0x01000007, 3, macho(cpu=0x01000007, subtype=3))],
            [(0x0100000C, 0, macho(cpu=0x01000007))],
            [(0x0100000C, 0, macho(subtype=2))],
            [(0x0100000C, 0, macho()), (0x0100000C, 0, macho())],
        ]
        for slices in candidates:
            with self.subTest(slices=slices), self.assertRaises(PackageError):
                self.validate(fat_macho(slices))

    def test_rejects_fat_bounds_overlap_and_alignment(self):
        valid = fat_macho([(0x0100000C, 0, macho()), (0x0100000C, 2, macho(subtype=2))])
        for field_offset, value in ((16, 0), (20, 0xFFFFFFFF), (24, 64),
                                    (36, 48), (40, 0), (44, 4)):
            with self.subTest(field_offset=field_offset):
                invalid = bytearray(valid)
                struct.pack_into('>I', invalid, field_offset, value)
                with self.assertRaises(PackageError): self.validate(invalid)
        with self.assertRaises(PackageError): self.validate(valid[:16])

    def test_rejects_missing_or_invalid_platform_commands(self):
        missing = struct.pack('<8I', 0xFEEDFACF, 0x0100000C, 0, 2, 0, 0, 0, 0)
        with self.assertRaises(PackageError): self.validate(missing)
        for offset, value in ((16, 2), (20, 8), (36, 0), (36, 32), (52, 1), (32, 0x24)):
            invalid = bytearray(macho())
            struct.pack_into('<I', invalid, offset, value)
            with self.subTest(offset=offset, value=value), self.assertRaises(PackageError):
                self.validate(invalid)


class UnsignedPackagingTests(unittest.TestCase):
    def setUp(self):
        temp_root = Path(__file__).resolve().parents[1] / 'build' / 'tool-temp'
        temp_root.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=temp_root)
        self.root = Path(self.temp.name)
        self.app = self.root / 'Runner.app'
        self.app.mkdir()
        self.info = {'CFBundlePackageType': 'APPL', 'CFBundleIdentifier': 'test.dongran.notes',
                     'CFBundleExecutable': 'Runner', 'CFBundleSupportedPlatforms': ['iPhoneOS'],
                     'DTPlatformName': 'iphoneos', 'CFBundleShortVersionString': '0.3.0',
                     'CFBundleVersion': '3'}
        self.write_info()
        (self.app / 'Runner').write_bytes(macho())
        (self.app / 'Runner').chmod(0o755)
        # NTFS Python stat does not expose POSIX executable bits. Model only
        # this fixture's mode; production still requires real executable bits.
        self.executable_mode = 0o755
        if os.name == 'nt':
            original_stat = Path.stat
            original_lstat = Path.lstat

            def fixture_mode(path, result):
                if path == self.app / 'Runner' and stat.S_ISREG(result.st_mode):
                    fields = list(result)
                    fields[0] = stat.S_IFREG | self.executable_mode
                    return os.stat_result(fields)
                return result

            def fixture_stat(path, *args, **kwargs):
                return fixture_mode(path, original_stat(path, *args, **kwargs))

            def fixture_lstat(path, *args, **kwargs):
                return fixture_mode(path, original_lstat(path, *args, **kwargs))

            for method, replacement in (('stat', fixture_stat), ('lstat', fixture_lstat)):
                patcher = mock.patch.object(Path, method, replacement)
                patcher.start()
                self.addCleanup(patcher.stop)
        self.out = self.root / 'dist' / 'DongRanNote-unsigned.ipa'

    def tearDown(self):
        self.temp.cleanup()

    def write_info(self):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info))

    def package(self, **kwargs):
        return package_app(self.app, self.out, 'a' * 40, **kwargs)

    def symlink(self, path, target, **kwargs):
        try:
            path.symlink_to(target, **kwargs)
        except OSError as error:
            if os.name != 'nt':
                raise
            self.skipTest(f'Windows symlink fixture unavailable: {error}')

    def test_manifest_archive_checksum_and_permissions(self):
        report = self.package()
        self.assertFalse(report['installable_without_signing'])
        self.assertFalse(report['signed_by_this_tool'])
        self.assertFalse(report['device_tested'])
        self.assertEqual(report['native_test_status'], 'not-run-by-packager')
        self.assertEqual(report['source_commit'], 'a' * 40)
        self.assertEqual(report['sha256'], hashlib.sha256(self.out.read_bytes()).hexdigest())
        self.assertEqual(json.loads(self.out.with_suffix('.ipa.json').read_text()), report)
        self.assertIn(report['sha256'], self.out.with_suffix('.ipa.sha256').read_text())
        with zipfile.ZipFile(self.out) as archive:
            self.assertIsNone(archive.testzip())
            self.assertTrue(archive.getinfo('Payload/Runner.app/Runner').external_attr >> 16 & 0o111)
            self.assertEqual(plistlib.loads(archive.read('Payload/Runner.app/Info.plist')), self.info)

    def test_working_tree_archive_records_origin_not_a_claim_of_exact_commit(self):
        source = {'application': '冬冉Note', 'version': '0.3.0+3', 'head': 'b' * 40,
                  'archive': 'DongRanNote-20261224-145934182-source.zip'}
        (self.root / 'MANIFEST.json').write_text(json.dumps(source), encoding='utf-8')
        with mock.patch('package_unsigned_ios.__file__', str(self.root / 'tool/package_unsigned_ios.py')):
            report = package_app(self.app, self.out)
            self.assertEqual(report['source_commit'], 'unknown')
            self.assertEqual(report['source_base_commit'], source['head'])
            self.assertEqual(report['source_archive'], source['archive'])
            self.assertNotIn('source_base_commit', self.package())

    def test_preserves_internal_symlink(self):
        (self.app / 'asset').write_text('fixture')
        self.symlink(self.app / 'linked', 'asset')
        self.package()
        with zipfile.ZipFile(self.out) as archive:
            item = archive.getinfo('Payload/Runner.app/linked')
            self.assertTrue(stat.S_ISLNK(item.external_attr >> 16))
            self.assertEqual(archive.read(item), b'asset')

    def test_rejects_missing_app(self):
        with self.assertRaises(PackageError):
            package_app(self.root / 'Missing.app', self.out)

    def test_rejects_missing_plist(self):
        (self.app / 'Info.plist').unlink()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_invalid_plist(self):
        (self.app / 'Info.plist').write_text('not a plist')
        with self.assertRaises(PackageError): self.package()

    def test_rejects_non_dictionary_plist(self):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(['bad']))
        with self.assertRaises(PackageError): self.package()

    def test_rejects_simulator_bundle(self):
        self.info['CFBundleSupportedPlatforms'] = ['iPhoneSimulator']; self.write_info()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_simulator_platform_name(self):
        self.info['DTPlatformName'] = 'iphonesimulator'; self.write_info()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_mixed_supported_platforms(self):
        self.info['CFBundleSupportedPlatforms'] = ['iPhoneOS', 'iPhoneSimulator']
        self.write_info()
        with self.assertRaises(PackageError): self.package()

    def test_expected_identity_and_version(self):
        self.package(expected_bundle_id='test.dongran.notes', expected_version='0.3.0+3')
        for arguments in ({'expected_bundle_id': 'wrong.id'},
                          {'expected_version': '0.3.1+3'}, {'expected_version': '0.3.0+4'},
                          {'expected_version': '0.3.0'}, {'expected_version': '0.3.0+3+4'}):
            with self.subTest(arguments=arguments), self.assertRaises(PackageError):
                self.package(**arguments)

    def test_cli_forwards_optional_expectations(self):
        arguments = ['package_unsigned_ios.py', '--app', str(self.app), '--output', str(self.out),
                     '--commit', 'fixture', '--expected-bundle-id', 'test.dongran.notes',
                     '--expected-version', '0.3.0+3']
        with mock.patch('sys.argv', arguments), mock.patch('sys.stdout', io.StringIO()), \
                mock.patch('package_unsigned_ios.package_app', return_value={}) as package:
            main()
        package.assert_called_once_with(self.app, self.out, 'fixture',
                                        expected_bundle_id='test.dongran.notes',
                                        expected_version='0.3.0+3')

    def test_rejects_missing_or_invalid_version_metadata(self):
        for field in ('CFBundleShortVersionString', 'CFBundleVersion'):
            previous = self.info[field]
            for value in (None, '', ' ', 3):
                if value is None:
                    self.info.pop(field, None)
                else:
                    self.info[field] = value
                self.write_info()
                with self.subTest(field=field, value=value), self.assertRaises(PackageError):
                    self.package()
            self.info[field] = previous
        self.write_info()

    def test_packages_fat_device_binary(self):
        (self.app / 'Runner').write_bytes(fat_macho([(0x0100000C, 0, macho()),
                                                   (0x0100000C, 2, macho(subtype=2))]))
        self.package(expected_bundle_id='test.dongran.notes', expected_version='0.3.0+3')

    def test_final_archive_permission_loss_preserves_output(self):
        self.out.parent.mkdir()
        self.out.write_bytes(b'previous archive')
        original_open = zipfile.ZipFile.open

        def remove_executable_mode(archive, name, *args, **kwargs):
            if isinstance(name, zipfile.ZipInfo) and name.filename == 'Payload/Runner.app/Runner':
                name.external_attr = (stat.S_IFREG | 0o644) << 16
            return original_open(archive, name, *args, **kwargs)

        with mock.patch.object(zipfile.ZipFile, 'open', remove_executable_mode):
            with self.assertRaises(PackageError): self.package()
        self.assertEqual(self.out.read_bytes(), b'previous archive')

    def test_final_archive_metadata_change_is_rejected(self):
        original_read = zipfile.ZipFile.read
        changed = dict(self.info, CFBundleVersion='99')

        def change_metadata(archive, name, *args, **kwargs):
            if name == 'Payload/Runner.app/Info.plist':
                return plistlib.dumps(changed)
            return original_read(archive, name, *args, **kwargs)

        with mock.patch.object(zipfile.ZipFile, 'read', change_metadata):
            with self.assertRaises(PackageError):
                self.package(expected_version='0.3.0+3')

    def test_rejects_invalid_executable_names(self):
        for name in ('../Runner', '.', '', 'dir/Runner', 'dir\\Runner'):
            with self.subTest(name=name):
                self.info['CFBundleExecutable'] = name; self.write_info()
                with self.assertRaises(PackageError): self.package()

    def test_rejects_lost_executable_bit(self):
        self.executable_mode = 0o644
        (self.app / 'Runner').chmod(0o644)
        with self.assertRaises(PackageError): self.package()

    def test_rejects_text_instead_of_macho(self):
        (self.app / 'Runner').write_text('not a binary' * 4)
        with self.assertRaises(PackageError): self.package()

    def test_rejects_truncated_binary(self):
        (self.app / 'Runner').write_bytes(b'\xcf\xfa\xed\xfe')
        with self.assertRaises(PackageError): self.package()

    def test_rejects_x86_binary(self):
        (self.app / 'Runner').write_bytes(struct.pack('<8I', 0xFEEDFACF, 0x01000007, 0, 2, 0, 0, 0, 0))
        with self.assertRaises(PackageError): self.package()

    def test_rejects_missing_identifier(self):
        del self.info['CFBundleIdentifier']; self.write_info()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_signing_material(self):
        for name in ('embedded.mobileprovision', 'private.p12', 'key.p8', 'private.key'):
            with self.subTest(name=name):
                file = self.app / name; file.write_text('fixture')
                with self.assertRaises(PackageError): self.package()
                file.unlink()

    def test_rejects_escape_and_broken_links(self):
        for target in ('../outside', '/etc/passwd', 'missing'):
            with self.subTest(target=target):
                link = self.app / 'escape'; self.symlink(link, target)
                with self.assertRaises(PackageError): self.package()
                link.unlink()

    def test_rejects_symlink_app(self):
        alias = self.root / 'Alias.app'; self.symlink(alias, self.app, target_is_directory=True)
        with self.assertRaises(PackageError): package_app(alias, self.out)

    def test_rejects_output_inside_source(self):
        with self.assertRaises(PackageError): package_app(self.app, self.app / 'bad.ipa')

    def test_rejects_incorrect_output_extension(self):
        with self.assertRaises(PackageError): package_app(self.app, self.root / 'bad.zip')

    def test_failure_preserves_existing_output(self):
        self.out.parent.mkdir(); self.out.write_bytes(b'previous archive')
        (self.app / 'Runner').unlink()
        with self.assertRaises(PackageError): self.package()
        self.assertEqual(self.out.read_bytes(), b'previous archive')
        self.assertFalse(list(self.out.parent.glob('.unsigned-*')))

    def test_preserves_unicode_resource_name(self):
        (self.app / '冬冉.txt').write_text('hello', encoding='utf-8')
        self.package()
        with zipfile.ZipFile(self.out) as archive:
            self.assertEqual(archive.read('Payload/Runner.app/冬冉.txt'), b'hello')


if __name__ == '__main__':
    unittest.main(verbosity=2)
