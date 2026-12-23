"""Offline checks for official-source staging and the Runner link contract."""

import io
import json
import os
from pathlib import Path
import plistlib
import stat
import sys
import tarfile
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch
from zipfile import ZipFile, ZipInfo

import prepare_apple_sync as prepare


class AppleSyncPreparation(unittest.TestCase):
    def setUp(self):
        directory = prepare.PROJECT / 'build/tool-temp'
        directory.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=directory, prefix='apple-sync-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def source(self, extra=None):
        archive = self.root / 'official-source.zip'
        with ZipFile(archive, 'w') as z:
            z.writestr(prepare.SDK_SCRIPT, 'param()\n# upstream build entry\n')
            z.writestr('packages/globalsend_core/bindings/dart/pubspec.yaml', 'name: globalsend_native')
            if extra is not None:
                if isinstance(extra, str):
                    # ZipInfo's Windows constructor normalizes backslashes;
                    # retain the raw member name to exercise hostile archives.
                    info = ZipInfo()
                    info.filename = extra
                    info.orig_filename = extra
                    extra = info
                z.writestr(extra, 'unexpected')
        return archive

    def framework(self, *, architectures=None, archive_missing=False):
        framework = self.root / 'SDK with spaces' / 'GlobalSendCore.xcframework'
        libraries = []
        for identifier, variant, archs in (
            ('ios-arm64', None, ['arm64']),
            ('ios-arm64_x86_64-simulator', 'simulator', ['arm64', 'x86_64']),
        ):
            directory = framework / identifier
            headers = directory / 'Headers'
            headers.mkdir(parents=True)
            (headers / 'GlobalSendCore.h').write_text('// public header', encoding='utf-8')
            if not archive_missing:
                (directory / 'libGlobalSendCore.a').write_bytes(b'!<arch>\nfixture')
            row = dict(LibraryIdentifier=identifier, LibraryPath='libGlobalSendCore.a',
                       HeadersPath='Headers', SupportedPlatform='ios',
                       SupportedArchitectures=architectures or archs)
            if variant is not None:
                row['SupportedPlatformVariant'] = variant
            libraries.append(row)
        with (framework / 'Info.plist').open('wb') as target:
            plistlib.dump(dict(AvailableLibraries=libraries), target)
        return framework

    def command(self, *args):
        output = io.StringIO()
        with patch.object(prepare, 'PROJECT', self.root), \
                patch.object(sys, 'argv', ['prepare_apple_sync.py', *map(str, args)]), \
                redirect_stdout(output):
            prepare.main()
        return json.loads(output.getvalue())

    def test_bundled_source_has_current_abi_and_offline_https_dependencies(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        prepare.validate_bundle(bundle)
        dependency_root = 'artifacts/downloads/cpp-sdk/https-deps/'
        with ZipFile(bundle) as archive:
            with tarfile.open(fileobj=io.BytesIO(archive.read(
                    dependency_root + 'curl-8.23.0.tar.xz'))) as source:
                self.assertIn('curl-8.23.0/CMakeLists.txt', source.getnames())
            with tarfile.open(fileobj=io.BytesIO(archive.read(
                    dependency_root + 'mbedtls-4.1.2.tar.bz2'))) as source:
                names = set(source.getnames())
                for name in ('CMakeLists.txt', 'framework/CMakeLists.txt',
                             'tf-psa-crypto/CMakeLists.txt',
                             'tf-psa-crypto/framework/CMakeLists.txt'):
                    self.assertIn('mbedtls-4.1.2/' + name, names)

    def test_bundle_abi_accepts_upper_and_lowercase_hex_and_rejects_previous_abi(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        header_name = 'packages/globalsend_core/include/globalsend/gs.h'
        for value, accepted in (('0x0001007E', True), ('0x0001007e', True),
                                ('0x0001007d', False)):
            with self.subTest(value=value), ZipFile(bundle) as archive:
                original_read = archive.read

                def read(name, *args, **kwargs):
                    if name == header_name:
                        return f'#define GS_SDK_ABI_VERSION UINT32_C({value})'.encode()
                    return original_read(name, *args, **kwargs)

                with patch.object(archive, 'read', side_effect=read), \
                        patch.object(prepare, 'ZipFile', return_value=archive):
                    if accepted:
                        prepare.validate_bundle(bundle)
                    else:
                        with self.assertRaisesRegex(ValueError, 'Expected Apple SDK ABI 1.126'):
                            prepare.validate_bundle(bundle)

    def test_source_staging_preserves_the_official_script_and_does_not_configure_runner(self):
        result = self.command('--source-archive', self.source())
        script = Path(result['officialBuildScript'])
        self.assertTrue(script.is_relative_to(self.root / 'build/apple-sync'))
        self.assertEqual(script.read_text(encoding='utf-8'), 'param()\n# upstream build entry\n')
        self.assertIsNone(result['runnerLinkConfiguration'])
        self.assertFalse(result['appleRuntimeEnabled'])
        self.assertFalse(result['macRuntimeVerified'])

    def test_source_validation_precedes_writes(self):
        for path in ('../escape', '/absolute', 'packages/../../escape',
                     'packages/./escape', 'packages\\escape', 'C:/escape'):
            with self.subTest(path=path):
                output = self.root / 'staging'
                output.mkdir(exist_ok=True)
                with self.assertRaises(ValueError):
                    prepare.extract_source(self.source(path), output)
                self.assertEqual(list(output.iterdir()), [])

    def test_source_symlinks_are_rejected(self):
        entry = ZipInfo('packages/link')
        entry.create_system = 3
        entry.external_attr = (stat.S_IFLNK | 0o777) << 16
        with ZipFile(self.source(entry)) as z:
            with self.assertRaises(ValueError):
                prepare.archive_members(z)

    def test_incomplete_source_is_rejected(self):
        archive = self.root / 'incomplete.zip'
        with ZipFile(archive, 'w') as z:
            z.writestr('README.md', 'not a build source')
        with ZipFile(archive) as z:
            with self.assertRaises(ValueError):
                prepare.archive_members(z)

    def test_static_framework_config_preserves_inherited_flags_and_selects_sdk_slices(self):
        result = self.command('--framework', self.framework())
        text = Path(result['runnerLinkConfiguration']).read_text(encoding='utf-8')
        self.assertIn('NOTE_SYNC_SDK_ARCHIVE[sdk=iphoneos*]', text)
        self.assertIn('NOTE_SYNC_SDK_ARCHIVE[sdk=iphonesimulator*]', text)
        self.assertIn('-Xlinker -force_load -Xlinker "$(NOTE_SYNC_SDK_ARCHIVE)"', text)
        self.assertIn('OTHER_LDFLAGS = $(inherited)', text)
        self.assertIn('SWIFT_INCLUDE_PATHS = $(inherited) "$(NOTE_SYNC_SDK_HEADERS)"', text)
        self.assertIn('-framework Network -framework Security -framework CoreFoundation -lc++ -lobjc', text)
        self.assertIn('STRIP_STYLE = non-global', text)
        self.assertNotIn('CODE_SIGN', text)
        self.assertNotIn('BUNDLE_IDENTIFIER', text)
        self.assertFalse(result['appleRuntimeEnabled'])

    def test_incomplete_architecture_set_does_not_overwrite_valid_config(self):
        output = self.root / 'build/apple-sync'
        output.mkdir(parents=True)
        previous = output / 'NoteSyncSDK.generated.xcconfig'
        previous.write_text('original', encoding='utf-8')
        with self.assertRaises(ValueError):
            self.command('--framework', self.framework(architectures=['arm64']))
        self.assertEqual(previous.read_text(encoding='utf-8'), 'original')

    def test_missing_archive_and_escaping_members_are_rejected(self):
        with self.assertRaises(ValueError):
            prepare.framework_slices(self.framework(archive_missing=True))
        for path in ('../escape', '/absolute', 'Headers/../../escape'):
            with self.subTest(path=path), self.assertRaises(ValueError):
                prepare.inside(self.root, path)

    def test_config_rejects_unrepresentable_paths(self):
        slices = {name: dict(archive='/sdk/$(injected)/core.a', headers='/sdk/Headers')
                  for name in ('device', 'simulator')}
        with self.assertRaises(ValueError):
            prepare.linker_config(slices)

    def test_clean_runner_build_uses_bundled_source_and_checks_final_executable(self):
        ios = prepare.PROJECT / 'ios'
        project = (ios / 'Runner.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
        phases = project.split('/* Begin PBXNativeTarget section */')[1]
        runner = phases.split('/* Build GlobalSend SDK */,', 1)[1].split('buildRules =', 1)[0]
        self.assertLess(runner.index('/* Sources */'), runner.index('/* Verify GlobalSend SDK */'))
        self.assertIn('tool/prepare_apple_sync.py --xcode', project)
        self.assertIn('--verify-runner', project)
        self.assertIn(prepare.BUNDLED_SOURCE, project)
        for config in ('Debug', 'Release'):
            text = (ios / f'Flutter/{config}.xcconfig').read_text(encoding='utf-8')
            self.assertIn('#include "NoteSyncSDK.xcconfig"', text)
        link = (ios / 'Flutter/NoteSyncSDK.xcconfig').read_text(encoding='utf-8')
        self.assertIn('$(PLATFORM_NAME)/libGlobalSendCore.a', link)
        self.assertIn('-force_load -Xlinker "$(NOTE_SYNC_SDK_ARCHIVE)"', link)
        self.assertIn('-export_dynamic', link)
        self.assertIn('ENABLE_DEBUG_DYLIB = NO', link)

    def test_xcode_stages_both_archives_and_recovers_a_missing_slice(self):
        from unittest.mock import MagicMock
        output = self.root / 'build/apple-sync'
        output.mkdir(parents=True)
        framework = self.framework()
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        with patch.dict(sys.modules, fcntl=MagicMock()), \
                patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare, 'build_sdk', return_value=framework) as build:
            prepare.prepare_xcode(output)
            prepare.prepare_xcode(output)
            self.assertEqual(build.call_count, 1)
            for sdk in ('iphoneos', 'iphonesimulator'):
                path = output / sdk / 'libGlobalSendCore.a'
                self.assertEqual(path.read_bytes(), b'!<arch>\nfixture')
            path.unlink()
            prepare.prepare_xcode(output)
            self.assertEqual(build.call_count, 2)
            self.assertTrue(path.is_file())
            self.assertTrue(bundle.is_file())

    def test_build_requires_mac_and_does_not_invoke_a_subprocess_on_windows(self):
        with patch.object(prepare.sys, 'platform', 'win32'), \
                patch.object(prepare.subprocess, 'run') as run:
            with self.assertRaises(RuntimeError):
                prepare.build_sdk(self.root, self.root)
            run.assert_not_called()

    def test_mac_build_invokes_only_the_original_powershell_entry(self):
        source = self.root / 'isolated-source'
        source.mkdir()

        def build(command, **options):
            self.assertEqual(command, ['pwsh', '-NoProfile', '-NonInteractive', '-File',
                                       str(source / prepare.SDK_SCRIPT)])
            self.assertEqual(options['cwd'], source)
            self.assertTrue(options['check'])
            env = options['env']
            self.assertNotIn('SDKROOT', env)
            self.assertNotIn('IPHONEOS_DEPLOYMENT_TARGET', env)
            self.assertEqual(env['DEVELOPER_DIR'], '/Applications/Xcode.app/Contents/Developer')
            host = Path(env['PATH'].split(os.pathsep)[0]) / 'swiftc'
            script = host.read_bytes()
            self.assertNotIn(b'\r', script)
            self.assertIn(b'xcrun --sdk macosx --show-sdk-path', script)
            self.assertIn(b'xcrun --sdk macosx swiftc -sdk "$sdk" "$@"', script)
            config = Path(env['CMAKE_TOOLCHAIN_FILE']).read_text(encoding='utf-8')
            self.assertIn('if(CMAKE_PROJECT_NAME STREQUAL "gs_https_dependency_probe")', config)
            self.assertIn('set(CMAKE_MACOSX_BUNDLE OFF)', config)
            candidate = source / 'artifacts/releases/sdk-candidates/GlobalSend-Apple-fixture'
            candidate.mkdir(parents=True)
            framework = candidate / 'GlobalSendCore.xcframework'
            framework.mkdir()
            (candidate / 'candidate.json').write_text(json.dumps(dict(framework=str(framework))),
                                                     encoding='utf-8')

        with patch.dict(os.environ, SDKROOT='/iphoneos', IPHONEOS_DEPLOYMENT_TARGET='15.0',
                        DEVELOPER_DIR='/Applications/Xcode.app/Contents/Developer'), \
                patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.shutil, 'which', return_value='/tool'), \
                patch.object(prepare.subprocess, 'run', side_effect=build):
            result = prepare.build_sdk(source, self.root)
        self.assertTrue(result.is_relative_to(source))

    def test_runner_checks_exports_separately_for_each_architecture(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')
        calls = []

        def inspect(command, **options):
            calls.append(command)
            self.assertTrue(options['check'])
            self.assertEqual(options['timeout'], 90)
            if command[1] == 'lipo':
                return prepare.subprocess.CompletedProcess(command, 0, 'arm64 x86_64\n')
            text = '\n'.join('_' + s for s in prepare.REQUIRED_EXPORTS)
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect):
            result = self.command('--verify-runner', binary)
        self.assertTrue(result['exportedSymbolsVerified'])
        self.assertFalse(result['macRuntimeVerified'])
        self.assertEqual([c[3] for c in calls[1:]], ['arm64', 'x86_64'])
        self.assertFalse((self.root / 'build/apple-sync/NoteSyncSDK.generated.xcconfig').exists())

    def test_a_missing_export_in_one_slice_fails_the_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')

        def inspect(command, **options):
            if command[1] == 'lipo':
                text = 'arm64 x86_64'
            else:
                exports = prepare.REQUIRED_EXPORTS if command[3] == 'arm64' else prepare.REQUIRED_EXPORTS[:-1]
                text = '\n'.join('_' + s for s in exports)
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                self.assertRaisesRegex(ValueError, 'x86_64.*gs_batch_content_holds_page'):
            prepare.verify_runner(binary)

    def test_missing_relay_details_export_fails_the_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')

        def inspect(command, **options):
            if command[1] == 'lipo':
                text = 'arm64'
            else:
                text = '\n'.join('_' + name for name in prepare.REQUIRED_EXPORTS
                                 if name != 'gs_batch_sync_relay_details')
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                self.assertRaisesRegex(ValueError, 'arm64.*gs_batch_sync_relay_details'):
            prepare.verify_runner(binary)


if __name__ == '__main__':
    unittest.main()
