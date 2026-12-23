"""Check that R8 retained the SDK's JNI-to-Java dispatch entry points in an APK."""

import argparse
import json
from pathlib import Path
import re
from zipfile import ZipFile


def verify(apk: Path, mapping: Path) -> dict:
    name = 'dev.globalsend.sdk.PlatformBatchExchange'
    text = mapping.read_text(encoding='utf-8')
    match = re.search(r'^' + re.escape(name) + r' -> ([^:\n]+):\n(.*?)'
                      r'(?=^[^\s#][^\n]* -> [^:\n]+:\n|\Z)',
                      text, re.MULTILINE | re.DOTALL)
    if not match or match.group(1) != name:
        raise ValueError('SDK JNI dispatch class was removed or renamed by R8')
    methods = ('sendDispatch', 'sendDispatchForRelay', 'sendRankedDispatch')
    for method in methods:
        if not re.search(r'\b' + method + r'\([^\n]+\)(?::[0-9]+)* -> ' + method + r'$',
                         match.group(2), re.MULTILINE):
            raise ValueError(f'SDK JNI dispatch method was removed or renamed: {method}')
    with ZipFile(apk) as archive:
        dex = [archive.read(n) for n in archive.namelist()
               if re.fullmatch(r'classes\d*\.dex', n)]
        descriptor = ('L' + name.replace('.', '/') + ';').encode()
        if not any(descriptor in data and all(m.encode() in data for m in methods)
                   for data in dex):
            raise ValueError('SDK JNI dispatch entries are missing from the effective DEX')
    return {'apk': str(apk.resolve()), 'jniDispatchClass': name,
            'retainedMethods': list(methods), 'mappingAndDexVerified': True}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--mapping', required=True, type=Path)
    args = parser.parse_args()
    print(json.dumps(verify(args.apk, args.mapping), ensure_ascii=False, indent=2))
