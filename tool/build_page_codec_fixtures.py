#!/usr/bin/env python3
"""Independent stdlib wire-format fixture generator; never invokes Dart/Flutter.
Synthetic JSON only. This validates fixture construction, NOT the app decoder.
"""
import base64
import gzip
import hashlib
import json
import struct
from pathlib import Path

MAGIC = b'DNRPAGE\0'

def envelope(payload, codec):
    body = gzip.compress(payload, compresslevel=6, mtime=0) if codec else payload
    return MAGIC + bytes([1, codec, 0, 0]) + struct.pack('>I', len(payload)) + hashlib.sha256(payload).digest() + body

def fixtures():
    logical = {'id': 'synthetic-page', 'text': '合成数据 only', 'points': [[.125, -2.5], [1e-9, 3.141592653589793]]}
    raw = json.dumps(logical, ensure_ascii=False, separators=(',', ':')).encode()
    plain, packed = envelope(raw, 0), envelope(raw, 1)
    vectors = [('legacy_raw', raw, True), ('envelope_raw', plain, True), ('envelope_gzip', packed, True)]
    for name, index, value in [('unknown_version', 8, 2), ('unknown_codec', 9, 3), ('flags', 10, 1), ('hash_mismatch', 16, plain[16] ^ 1)]:
        broken = bytearray(plain); broken[index] = value
        vectors.append((name, bytes(broken), False))
    broken = bytearray(plain); broken[12:16] = struct.pack('>I', len(raw) + 1)
    vectors.extend([('length_mismatch', bytes(broken), False), ('truncated_header', plain[:47], False), ('truncated_gzip', packed[:-8], False)])
    # Independent standard-library fixture sanity checks, no application imports.
    assert plain[:8] == MAGIC and len(plain) == 48 + len(raw)
    assert gzip.decompress(packed[48:]) == raw
    assert hashlib.sha256(raw).digest() == packed[16:48]
    assert json.loads(raw) == logical
    try:
        gzip.decompress(packed[48:-8])
    except (EOFError, OSError):
        pass
    else:
        raise AssertionError('Truncated fixture unexpectedly valid')
    return {'scope': 'Synthetic independent wire fixtures; not Dart execution evidence',
            'logical': logical, 'cases': [{'name': n, 'base64': base64.b64encode(b).decode(), 'accept': ok} for n,b,ok in vectors]}

if __name__ == '__main__':
    target = Path(__file__).resolve().parents[1] / 'test/fixtures/page_codec_interop.json'
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps(fixtures(), ensure_ascii=False, indent=2) + '\n')
    print('Created 10 synthetic Python/gzip wire fixtures; fixture sanity checks passed. Dart decoder NOT run.')
