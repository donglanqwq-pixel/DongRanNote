"""Pin both Xcode entry points used by Flutter's unsigned iOS build."""

import argparse
import json
from pathlib import Path
import re
import shutil


WORKSPACE = Path('ios/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved')
PROJECT = Path('ios/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved')
PROVENANCE = Path('build/unsigned-provenance')


def version():
    text = Path('pubspec.yaml').read_text(encoding='utf-8')
    match = re.search(r'^version:\s*(\d+\.\d+\.\d+\+\d+)\s*$', text, re.MULTILINE)
    if not match:
        raise ValueError('Expected pubspec.yaml version: MAJOR.MINOR.PATCH+BUILD')
    return match[1]


def revisions(path):
    # Xcode can rewrite v2 as v3 or resolve a tag specified as a branch.
    # Compare the source revisions, not the lock file serialization.
    packages = {}
    for pin in json.loads(path.read_text(encoding='utf-8'))['pins']:
        identity = pin['identity']
        revision = pin['state']['revision']
        if identity in packages or not re.fullmatch('[0-9a-f]{40}', revision):
            raise ValueError(f'Invalid Swift package pin for {identity} in {path}')
        packages[identity] = revision
    if not packages:
        raise ValueError(f'No pinned Swift dependencies in {path}')
    return packages


def prepare():
    # Run before Flutter touches either the project or the workspace.
    revisions(WORKSPACE)
    PROVENANCE.mkdir(parents=True, exist_ok=True)
    PROJECT.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(WORKSPACE, PROJECT)
    shutil.copyfile(WORKSPACE, PROVENANCE / 'Package.resolved')
    shutil.copyfile('pubspec.lock', PROVENANCE / 'pubspec.lock')
    (PROVENANCE / 'version.txt').write_text(version() + '\n', encoding='utf-8')


def check():
    if (Path('pubspec.lock').read_bytes() != (PROVENANCE / 'pubspec.lock').read_bytes()
            or version() != (PROVENANCE / 'version.txt').read_text(encoding='utf-8').strip()):
        raise ValueError('Flutter dependencies or version changed during the build')
    expected = revisions(PROVENANCE / 'Package.resolved')
    for path in (WORKSPACE, PROJECT):
        actual = revisions(path)
        changed = sorted(key for key in expected.keys() | actual.keys()
                         if expected.get(key) != actual.get(key))
        if changed:
            raise ValueError(f'{path}: Swift package revisions changed: {", ".join(changed)}')
    print(f'Checked {len(expected)} Swift packages and Flutter lock for {version()}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('prepare', 'check'))
    if parser.parse_args().command == 'prepare':
        prepare()
    else:
        check()
