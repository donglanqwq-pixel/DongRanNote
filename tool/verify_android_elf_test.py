#!/usr/bin/env python3
"""Pure Python regression fixtures for the APK ELF layout verifier.

Run: python3 -B tool/verify_android_elf_test.py
Fixtures are constructed in memory; no SDK, Flutter, native code or /tmp is used.
"""

import io
import struct
import unittest
import zipfile

from verify_android_elf import (
    PT_GNU_RELRO,
    PT_LOAD,
    load_16k_aligned,
    program_headers,
    relro_16k_safe,
    verify,
)


def segment(start, end, *, kind=PT_LOAD, flags=6, offset=None, alignment=16384):
    return {
        "type": kind, "flags": flags, "offset": start if offset is None else offset,
        "address": start, "size": end - start, "alignment": alignment,
    }


def relro(start, end):
    return segment(start, end, kind=PT_GNU_RELRO, flags=4, alignment=1)


def elf(segments, *, bits=64):
    """Construct real ELF headers and file-backed segments for parser coverage."""
    header_size, entry_size = (64, 56) if bits == 64 else (52, 32)
    file_size = max(
        header_size + entry_size * len(segments),
        *(item["offset"] + item["size"] for item in segments),
    )
    data = bytearray(file_size)
    ident = b"\x7fELF" + bytes((2 if bits == 64 else 1, 1, 1)) + bytes(9)
    if bits == 64:
        struct.pack_into(
            "<16sHHIQQQIHHHHHH", data, 0, ident, 3, 183, 1, 0,
            header_size, 0, 0, header_size, entry_size, len(segments), 0, 0, 0,
        )
    else:
        struct.pack_into(
            "<16sHHIIIIIHHHHHH", data, 0, ident, 3, 40, 1, 0,
            header_size, 0, 0, header_size, entry_size, len(segments), 0, 0, 0,
        )
    for index, item in enumerate(segments):
        location = header_size + index * entry_size
        fields = (
            item["type"], item["offset"], item["address"], item["address"],
            item["size"], item["size"], item["flags"], item["alignment"],
        )
        if bits == 64:
            fields = (fields[0], fields[6], *fields[1:6], fields[7])
            struct.pack_into("<IIQQQQQQ", data, location, *fields)
        else:
            struct.pack_into("<IIIIIIII", data, location, *fields)
    return bytes(data)


def apk(libraries):
    content = io.BytesIO()
    with zipfile.ZipFile(content, "w") as archive:
        for name, data in libraries.items():
            archive.writestr(name, data)
    content.seek(0)
    return content


class ElfLayoutTests(unittest.TestCase):
    def layout_safe(self, *segments):
        headers = program_headers(elf(segments))
        self.assertTrue(load_16k_aligned(headers))
        return relro_16k_safe(headers)

    def test_aligned_relro_allows_following_mutable_data(self):
        data = elf([segment(0x4000, 0xC000), relro(0x4000, 0x8000)])
        result = verify(apk({"lib/arm64-v8a/libvalid.so": data}))
        self.assertTrue(result["all_64bit_libraries_16k_aligned"])
        self.assertEqual(result["checked_64bit_libraries"], 1)
        self.assertTrue(result["native_libraries"][0]["relro_16k_safe"])

    def test_relro_start_rounding_cannot_protect_mutable_prefix(self):
        self.assertFalse(self.layout_safe(
            segment(0x4000, 0x8000), relro(0x6000, 0x8000),
        ))

    def test_relro_end_rounding_cannot_protect_same_load_tail(self):
        self.assertFalse(self.layout_safe(
            segment(0x4000, 0x8000), relro(0x4000, 0x6000),
        ))

    def test_relro_end_rounding_checks_other_writable_loads(self):
        data = elf([
            segment(0x4000, 0x6000), segment(0x6000, 0x8000),
            relro(0x4000, 0x6000),
        ])
        result = verify(apk({"lib/arm64-v8a/libneighbor.so": data}))
        self.assertFalse(result["all_64bit_libraries_16k_aligned"])
        self.assertFalse(result["native_libraries"][0]["relro_16k_safe"])

    def test_padding_between_relro_and_next_load_is_allowed(self):
        self.assertTrue(self.layout_safe(
            segment(0x4000, 0x6000), segment(0x8000, 0xC000),
            relro(0x4000, 0x6000),
        ))

    def test_adjacent_relro_ranges_are_considered_as_a_union(self):
        self.assertTrue(self.layout_safe(
            segment(0x4000, 0x8000), relro(0x4000, 0x6000),
            relro(0x6000, 0x8000),
        ))

    def test_claimed_alignment_cannot_hide_offset_address_mismatch(self):
        data = elf([segment(0x4000, 0x8000, offset=0x5000)])
        with self.assertRaisesRegex(ValueError, "offset/address"):
            verify(apk({"lib/arm64-v8a/libbad.so": data}))

    def test_non_power_of_two_alignment_is_rejected(self):
        data = elf([segment(0, 0x8000, alignment=0x6000)])
        with self.assertRaisesRegex(ValueError, "power of two"):
            program_headers(data)

    def test_four_k_load_is_rejected_for_each_64_bit_abi(self):
        data = elf([segment(0, 0x8000, alignment=4096)])
        for abi in ("arm64-v8a", "x86_64"):
            with self.subTest(abi=abi):
                result = verify(apk({f"lib/{abi}/libold.so": data}))
                self.assertFalse(result["all_64bit_libraries_16k_aligned"])

    def test_32_bit_library_is_not_reported_as_16k_tested(self):
        data = elf([segment(0, 0x2000, alignment=4096)], bits=32)
        result = verify(apk({"lib/armeabi-v7a/lib32.so": data}))
        self.assertEqual(result["checked_64bit_libraries"], 0)
        self.assertFalse(result["native_libraries"][0]["requires_16k_check"])
        self.assertIsNone(result["native_libraries"][0]["supports_16k_alignment"])

    def test_64_bit_abi_cannot_silently_skip_an_elf32_library(self):
        data = elf([segment(0, 0x2000, alignment=4096)], bits=32)
        with self.assertRaisesRegex(ValueError, "non-ELF64"):
            verify(apk({"lib/arm64-v8a/libwrong.so": data}))

    def test_truncated_or_invalid_program_header_table_is_rejected(self):
        data = elf([segment(0, 0x4000)])
        with self.assertRaisesRegex(ValueError, "truncated ELF program-header"):
            program_headers(data[:80])
        changed = bytearray(data)
        struct.pack_into("<H", changed, 54, 0)
        with self.assertRaisesRegex(ValueError, "entry size"):
            program_headers(changed)

    def test_load_file_and_memory_bounds_are_validated(self):
        data = bytearray(elf([segment(0, 0x4000)]))
        struct.pack_into("<Q", data, 64 + 40, 0x1000)
        with self.assertRaisesRegex(ValueError, "exceeds memory"):
            program_headers(data)
        data = elf([segment(0, 0x4000)])[:-1]
        with self.assertRaisesRegex(ValueError, "beyond the file"):
            program_headers(data)


if __name__ == "__main__":
    unittest.main(verbosity=2)
