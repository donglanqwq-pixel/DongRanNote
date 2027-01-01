"""Build and verify Runner's bundled GlobalSend SDK. Xcode invokes --xcode
before linking and --verify-runner afterwards. Manual staging is also available.
"""

import argparse
import json
import re
import os
from pathlib import Path, PurePosixPath
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from zipfile import ZipFile

from apple_sdk_build import CORE, DOWNLOADS, REQUIRED_FILES, build_archives


PROJECT = Path(__file__).resolve().parents[1]
BUNDLED_SOURCE = 'third_party/globalsend_sdk/apple/GlobalSend-AppleSDK-source.zip'
SDK_SCRIPT = 'packages/globalsend_core/cmake/Build-AppleSdk.ps1'
# The Note Apple integration's critical owner, identity, transport and business
# boundaries. This checks exports, not runtime features or platform behavior.
REQUIRED_EXPORTS = (
    'gs_sdk_abi_version', 'gs_sdk_features',
    'gs_center_discovery_receive_target', 'gs_batch_dispatch_signal_nearby',
    'gs_batch_dispatch_signal_directory',
    'gs_engine_owner_create', 'gs_engine_owner_close',
    'gs_engine_owner_open_apple_center', 'gs_engine_owner_open_batch',
    'gs_center_fetch_trust_apple', 'gs_center_enroll_signed',
    'gs_center_app_authorization', 'gs_center_declare_capabilities',
    'gs_center_rename_device', 'gs_center_sign_out',
    'gs_center_account_authorizations', 'gs_center_revoke_app_authorization',
    'gs_center_account_authorizations_with_activity',
    'gs_center_join_signed', 'gs_center_refresh_signed',
    'gs_keystore_create', 'gs_keystore_open', 'gs_keystore_copy',
    'gs_keystore_sign', 'gs_keystore_close',
    'gs_center_open_batch_listener_apple',
    'gs_center_open_batch_attachment_listener_apple',
    'gs_batch_listener_serve_apple_once',
    'gs_batch_listener_serve_attachment_apple_once',
    'gs_batch_listener_close_apple', 'gs_batch_dispatch_pump_apple',
    'gs_batch_dispatch_pump_apple_restricted_relay', 'gs_batch_sync_relay',
    'gs_batch_sync_relay_details', 'gs_batch_dispatch_evidence',
    'gs_batch_sync_dispatch_changes',
    'gs_batch_dispatch_pump_file_apple',
    'gs_batch_dispatch_set_authorization_revalidation',
    'gs_center_revoke_batch_write_grant',
    'gs_center_poll_relay_files_signed', 'gs_batch_stop_relay_file_polls',
    'gs_batch_download_run', 'gs_batch_open', 'gs_batch_submit_dispatched',
    'gs_batch_inbound_source', 'gs_batch_metadata_sequence',
    'gs_batch_content_hold_replace', 'gs_batch_content_hold_get',
    'gs_object_exchange_begin', 'gs_center_send_listed_object_frame_apple',
    'gs_object_turn_bind', 'gs_object_turn_read', 'gs_object_turn_reply',
    'gs_object_turn_close', 'gs_object_baseline_open', 'gs_object_baseline_load',
    'gs_object_baseline_commit', 'gs_object_baseline_close',
    'gs_object_baseline_free_json', 'gs_object_baseline_error',
    'gs_batch_content_holds_page',
    'gs_image_edit_turn_bind',
    'gs_center_device_catalog_list', 'gs_center_peer_status_refresh',
    'gs_center_peer_is_denied',
)


# Public declarations and implementation units for nearby and directory hints.
HINT_EXPORT_SOURCES = (
    ('gs_center_discovery_receive_target', 'gs_discovery.h', 'center_abi.cpp'),
    ('gs_batch_dispatch_signal_nearby', 'gs_dispatch.h', 'batch_dispatch_runtime_abi.cpp'),
    ('gs_batch_dispatch_signal_directory', 'gs_dispatch.h', 'batch_dispatch_runtime_abi.cpp'),
)

OBJECT_EXPORT_SOURCES = (
    ('gs_object_exchange_begin', 'gs_batch.h', 'batch_abi.cpp'),
    ('gs_center_send_listed_object_frame_apple', 'gs_batch_network.h', 'apple_batch_send_abi.cpp'),
    *((f'gs_object_turn_{name}', 'gs_object_turn.h', 'object_turn_abi.cpp')
      for name in ('bind', 'read', 'reply', 'close')),
    *((f'gs_object_baseline_{name}', 'gs_object_baseline.h', 'object_baseline_abi.cpp')
      for name in ('open', 'load', 'commit')),
)

IMAGE_EDIT_EXPORT_SOURCES = (
    ('gs_image_edit_turn_bind', 'gs_object_turn.h', 'object_turn_abi.cpp'),
    *((name, 'gs_peer_catalog.h', 'center_abi.cpp') for name in (
        'gs_center_device_catalog_list', 'gs_center_peer_status_refresh',
        'gs_center_peer_is_denied')),
)

IMAGE_EDIT_REQUIRED_FILES = (
    'src/transfer/image_edit_channel.h',
    'src/transfer/object_stream_channel.h',
)


def archive_members(archive):
    """Validate the complete official source inventory before writing it."""
    members = []
    names = set()
    for entry in archive.infolist():
        # ZipInfo normalizes platform separators on Windows. Validate the raw
        # stored name too, before normalization can hide an ambiguous member.
        name = entry.orig_filename
        path = PurePosixPath(name)
        if (not name or '\x00' in name or '\\' in name or ':' in name or path.is_absolute()
                or any(part in ('', '.', '..') for part in name.rstrip('/').split('/'))
                or stat.S_ISLNK(entry.external_attr >> 16)):
            raise ValueError(f'Unsafe SDK source entry: {name}')
        if name in names:
            raise ValueError(f'Duplicate SDK source entry: {name}')
        names.add(name)
        members.append(entry)
    if f'{CORE}/CMakeLists.txt' not in names:
        raise ValueError(f'Official source archive is missing {CORE}/CMakeLists.txt')
    return members


def validate_bundle(bundle):
    with ZipFile(bundle) as archive:
        names = {entry.filename for entry in archive_members(archive)}
        required = set(REQUIRED_FILES)
        required.update(f'{CORE}/{name}' for name in (
            'bindings/apple/GlobalSendCore.h', 'bindings/apple/module.modulemap',
            'include/globalsend/gs_dispatch.h', 'src/batch_dispatch_runtime_abi.cpp',
            'src/apple_listener_abi.cpp', 'src/engine_owner_abi.cpp',
            'src/identity/relay_sign_input.h',
        ))
        for _, header, implementation in HINT_EXPORT_SOURCES + OBJECT_EXPORT_SOURCES + IMAGE_EDIT_EXPORT_SOURCES:
            required.add(f'{CORE}/include/globalsend/{header}')
            required.add(f'{CORE}/src/{implementation}')
        required.update(f'{CORE}/{name}' for name in IMAGE_EDIT_REQUIRED_FILES)
        missing = required - names
        if missing:
            raise ValueError(f'Incomplete Apple SDK: {sorted(missing)}')
        header = archive.read(f'{CORE}/include/globalsend/gs.h')
        if not re.search(rb'GS_SDK_ABI_VERSION\s+UINT32_C\(0x0001008b\)',
                         header, re.IGNORECASE):
            raise ValueError('Expected Apple SDK ABI 1.139')
        for symbol, header_name, implementation_name in HINT_EXPORT_SOURCES + OBJECT_EXPORT_SOURCES + IMAGE_EDIT_EXPORT_SOURCES:
            declaration = archive.read(f'{CORE}/include/globalsend/{header_name}').decode('utf-8')
            implementation = archive.read(f'{CORE}/src/{implementation_name}').decode('utf-8')
            if not re.search(r'GS_API\s+gs_status\s+' + symbol + r'\s*\(', declaration):
                raise ValueError(f'Apple SDK is missing public declaration: {symbol}')
            if not re.search(r'\bgs_status\s+' + symbol + r'\s*\([^;{}]*\)\s*noexcept\s*\{',
                             implementation):
                raise ValueError(f'Apple SDK is missing implementation: {symbol}')
        # An exported fallback returning NOT_SUPPORTED is insufficient. Require
        # the official Apple branch to enable and link the object exchange path.
        cmake = archive.read(f'{CORE}/CMakeLists.txt').decode('utf-8')
        for unit in ('object_baseline_abi.cpp', 'object_turn_abi.cpp'):
            if f'src/{unit}' not in cmake:
                raise ValueError(f'Apple SDK is missing object source: {unit}')
        apple_objects = re.search(
            r'if\(APPLE AND GLOBALSEND_ENABLE_CENTER AND GLOBALSEND_ENABLE_LINK_ACTIONS\)'
            r'(?P<body>.*?)\n  endif\(\)', cmake, re.DOTALL)
        if (apple_objects is None or any(fragment not in apple_objects['body'] for fragment in (
                'GLOBALSEND_APPLE_DIRECTORY_BATCH=1',
                'GS_HAS_FOLDER_MANIFEST=1 GS_OBJECT_ONLY=1',
                'src/transfer/folder_manifest_channel.cpp',
                'target_link_libraries(globalsend_sdk PRIVATE gs_sync)'))):
            raise ValueError('Apple SDK object exchange production link configuration is missing')
        if archive.testzip() is not None:
            raise ValueError('Corrupt Apple SDK source')


def update_bundle(source_archive, dependency_bundle=None):
    """Install official source, reusing only missing fixed HTTPS downloads."""
    source_archive = source_archive.resolve(strict=True)
    destination = PROJECT / BUNDLED_SOURCE
    dependency_bundle = (dependency_bundle or destination).resolve(strict=True)
    output = PROJECT / 'build/apple-sync'
    output.mkdir(parents=True, exist_ok=True)
    downloads = tuple(name for name in REQUIRED_FILES
                      if PurePosixPath(name).parent == PurePosixPath(DOWNLOADS))
    with ZipFile(source_archive) as source:
        names = {entry.filename for entry in archive_members(source)}
    missing = [name for name in downloads if name not in names]
    with tempfile.TemporaryDirectory(dir=output, prefix='update-') as temporary:
        prepared = Path(temporary) / 'GlobalSend-AppleSDK-source.zip'
        with ZipFile(source_archive) as source, ZipFile(prepared, 'w') as target:
            target.comment = source.comment
            for entry in archive_members(source):
                content = source.read(entry)
                if entry.filename == f'{CORE}/src/platform/apple_peer_tls.mm':
                    content = content.replace(
                        b'__attribute__((objc_precise_lifetime)) const auto mapped =',
                        b'__attribute__((objc_precise_lifetime)) dispatch_data_t const mapped =')
                target.writestr(entry, content)
        if missing:
            with ZipFile(dependency_bundle) as previous, ZipFile(prepared, 'a') as target:
                archive_members(previous)
                for name in missing:
                    target.writestr(previous.getinfo(name), previous.read(name))
        validate_bundle(prepared)
        os.replace(prepared, destination)
    return destination


def extract_source(source_archive, output):
    with ZipFile(source_archive) as archive:
        members = archive_members(archive)
        source = Path(tempfile.mkdtemp(prefix='source-', dir=output))
        for entry in members:
            destination = source.joinpath(*PurePosixPath(entry.filename).parts)
            if entry.is_dir():
                destination.mkdir(parents=True, exist_ok=True)
                continue
            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as incoming, destination.open('xb') as target:
                shutil.copyfileobj(incoming, target)
            mode = (entry.external_attr >> 16) & 0o777
            if mode:
                destination.chmod(mode)
    return source


def inside(root, relative):
    if (not isinstance(relative, str) or not relative or '\\' in relative
            or any(p in ('', '.', '..') for p in relative.split('/'))):
        raise ValueError('Invalid XCFramework member path')
    member = (root / relative).resolve()
    if not member.is_relative_to(root.resolve()):
        raise ValueError('XCFramework member escapes its directory')
    return member


def framework_slices(framework):
    framework = framework.resolve(strict=True)
    with (framework / 'Info.plist').open('rb') as source:
        metadata = plistlib.load(source)
    slices = {}
    for row in metadata.get('AvailableLibraries', []):
        if row.get('SupportedPlatform') != 'ios':
            continue
        variant = row.get('SupportedPlatformVariant', 'device')
        expected = {'device': {'arm64'}, 'simulator': {'arm64', 'x86_64'}}
        if (variant not in expected or variant in slices
                or set(row.get('SupportedArchitectures', [])) != expected[variant]):
            raise ValueError('Expected one iOS arm64 and one universal simulator slice')
        directory = inside(framework, row['LibraryIdentifier'])
        archive = inside(directory, row['LibraryPath'])
        headers = inside(directory, row['HeadersPath'])
        if archive.suffix != '.a' or not archive.is_file() or archive.stat().st_size == 0:
            raise ValueError('Expected a nonempty static Apple SDK archive')
        if not (headers / 'GlobalSendCore.h').is_file():
            raise ValueError('Apple SDK public umbrella header is missing')
        slices[variant] = dict(archive=str(archive), headers=str(headers))
    if set(slices) != {'device', 'simulator'}:
        raise ValueError('Apple SDK device/simulator slices are incomplete')
    return slices


def linker_config(slices):
    lines = ['// Generated by tool/prepare_apple_sync.py; kept under build/.']
    for variant, sdk in (('device', 'iphoneos*'), ('simulator', 'iphonesimulator*')):
        for name, field in (('ARCHIVE', 'archive'), ('HEADERS', 'headers')):
            value = slices[variant][field]
            if any(c in value for c in ('\r', '\n', '$', '#', '"')) or '//' in value:
                raise ValueError('SDK path cannot be represented safely in xcconfig')
            lines.append(f'NOTE_SYNC_SDK_{name}[sdk={sdk}] = {value}')
    lines.extend([
        'HEADER_SEARCH_PATHS = $(inherited) "$(NOTE_SYNC_SDK_HEADERS)"',
        'SWIFT_INCLUDE_PATHS = $(inherited) "$(NOTE_SYNC_SDK_HEADERS)"',
        'OTHER_LDFLAGS = $(inherited) -Xlinker -force_load -Xlinker "$(NOTE_SYNC_SDK_ARCHIVE)" -Xlinker -export_dynamic -framework Network -framework Security -framework CoreFoundation -lc++ -lobjc',
        'DEAD_CODE_STRIPPING = NO',
        'STRIP_STYLE = non-global',
        '',
    ])
    return '\n'.join(lines)


def compile_sdk(source, work, platforms, output):
    log = output / 'sdk-build.log'
    build = work / 'build'
    build.mkdir()
    try:
        with log.open('w', encoding='utf-8') as stream:
            archives = build_archives(source, build, platforms, stream)
    except subprocess.CalledProcessError:
        print(log.read_text(encoding='utf-8', errors='replace')[-4000:], file=sys.stderr)
        raise
    for platform in platforms:
        if not archives[platform].stat().st_size:
            raise RuntimeError(f'Empty SDK archive for {platform}')
    return archives


def build_sdk(source, output):
    """Only the explicit manual packaging command needs both platforms."""
    if sys.platform != 'darwin':
        raise RuntimeError('Apple SDK compilation requires macOS and full Xcode')
    platforms = ('iphoneos', 'iphonesimulator')
    framework = source / 'GlobalSendCore.xcframework'
    with tempfile.TemporaryDirectory(dir=output, prefix='work-') as tmp:
        work = Path(tmp)
        archives = compile_sdk(source, work, platforms, output)
        headers = work / 'Headers'
        shutil.copytree(source / CORE / 'include/globalsend', headers / 'globalsend')
        for name in ('GlobalSendCore.h', 'module.modulemap'):
            shutil.copyfile(source / CORE / 'bindings/apple' / name, headers / name)
        command = ['xcodebuild', '-create-xcframework']
        for platform in platforms:
            command.extend(['-library', str(archives[platform]), '-headers', str(headers)])
        subprocess.run([*command, '-output', str(framework)], check=True)
    return framework


def prepare_xcode(output):
    if sys.platform != 'darwin':
        raise RuntimeError('Runner SDK build requires macOS/Xcode')
    import fcntl
    platform = os.environ.get('PLATFORM_NAME', 'iphoneos')
    if platform not in ('iphoneos', 'iphonesimulator'):
        raise ValueError(f'Unsupported Runner platform: {platform}')
    bundle = PROJECT / BUNDLED_SOURCE
    directory = output / platform
    directory.mkdir(exist_ok=True)
    archive = directory / 'libGlobalSendCore.a'
    stamp = directory / 'prepared.json'
    with (output / 'prepare.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        script = Path(__file__)
        signature = json.dumps({
            'inputs': [(p.stat().st_size, p.stat().st_mtime_ns)
                       for p in (bundle, script, script.with_name('apple_sdk_build.py'))],
            'platform': platform,
            'xcode': os.environ.get('XCODE_PRODUCT_BUILD_VERSION'),
            'tools': os.environ.get('NOTE_IPA_TOOLS_BIN'),
        })
        if (stamp.is_file() and stamp.read_text(encoding='utf-8') == signature
                and archive.is_file() and archive.stat().st_size):
            return
        validate_bundle(bundle)
        stamp.unlink(missing_ok=True)
        with tempfile.TemporaryDirectory(dir=output, prefix='work-') as tmp:
            source = extract_source(bundle, tmp)
            archives = compile_sdk(source, Path(tmp), (platform,), output)
            os.replace(archives[platform], archive)
        stamp.write_text(signature, encoding='utf-8')


def verify_runner(binary):
    if sys.platform != 'darwin':
        raise RuntimeError('Runner Mach-O export verification requires macOS/Xcode')
    binary = binary.resolve(strict=True)
    if not binary.is_file():
        raise ValueError('Specify the final Runner executable')
    architectures = subprocess.run(
        ['xcrun', 'lipo', '-archs', str(binary)], capture_output=True, text=True,
        check=True, timeout=90).stdout.split()
    if not architectures or any(a not in ('arm64', 'arm64e', 'x86_64') for a in architectures):
        raise ValueError('Unexpected Runner architecture inventory')
    for arch in architectures:
        result = subprocess.run(
            ['xcrun', 'nm', '-arch', arch, '-gjU', str(binary)],
            capture_output=True, text=True, check=True, timeout=90)
        exported = {line.strip().removeprefix('_') for line in result.stdout.splitlines()}
        missing = sorted(set(REQUIRED_EXPORTS) - exported)
        if missing:
            raise ValueError(f'Runner {arch} is missing SDK exports: {", ".join(missing)}')
    return dict(runner=str(binary), architectures=architectures,
                criticalExports=list(REQUIRED_EXPORTS),
                exportedSymbolsVerified=True, macRuntimeVerified=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument('--xcode', action='store_true')
    inputs.add_argument('--check-bundle', action='store_true')
    inputs.add_argument('--update-bundle', type=Path,
                        help='Install official source and reuse missing fixed HTTPS downloads')
    inputs.add_argument('--source-archive', type=Path)
    inputs.add_argument('--framework', type=Path)
    inputs.add_argument('--verify-runner', type=Path,
                        help='Check critical public C exports in every final Runner slice on Mac')
    parser.add_argument('--build-sdk', action='store_true',
                        help='Build the unchanged source SDK on macOS, then configure Runner')
    parser.add_argument('--dependency-bundle', type=Path,
                        help='Existing source bundle supplying fixed HTTPS downloads for --update-bundle')
    args = parser.parse_args()
    if args.dependency_bundle is not None and args.update_bundle is None:
        parser.error('--dependency-bundle requires --update-bundle')
    if args.build_sdk and (args.source_archive is None or sys.platform != 'darwin'):
        parser.error('--build-sdk requires --source-archive and macOS/full Xcode')
    output = PROJECT / 'build/apple-sync'
    if args.update_bundle is not None:
        destination = update_bundle(args.update_bundle, args.dependency_bundle)
        print(f'Updated bundled Apple SDK ABI 1.139: {destination}')
        return
    if args.check_bundle:
        validate_bundle(PROJECT / BUNDLED_SOURCE)
        print('Bundled Apple SDK ABI 1.139 source and HTTPS dependencies verified')
        return
    if args.xcode:
        output.mkdir(parents=True, exist_ok=True)
        prepare_xcode(output)
        return
    if args.verify_runner is not None:
        report = verify_runner(args.verify_runner)
        output.mkdir(parents=True, exist_ok=True)
        (output / 'runner-symbols.json').write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return
    output.mkdir(parents=True, exist_ok=True)
    report = dict(appleRuntimeEnabled=False, macRuntimeVerified=False)
    framework = args.framework
    if args.source_archive is not None:
        source = extract_source(args.source_archive.resolve(strict=True), output)
        report.update(sourceArchive=str(args.source_archive.resolve()),
                      sourceDirectory=str(source),
                      officialBuildScript=str(source / SDK_SCRIPT)
                      if (source / SDK_SCRIPT).is_file() else None)
        if args.build_sdk:
            framework = build_sdk(source, output)
    if framework is not None:
        slices = framework_slices(framework)
        configuration = linker_config(slices)
        destination = output / 'NoteSyncSDK.generated.xcconfig'
        temporary = output / 'NoteSyncSDK.generated.xcconfig.tmp'
        temporary.write_text(configuration, encoding='utf-8')
        os.replace(temporary, destination)
        report.update(framework=str(framework.resolve()), slices=slices,
                      runnerLinkConfiguration=str(destination))
    else:
        report['runnerLinkConfiguration'] = None
    (output / 'preparation.json').write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
