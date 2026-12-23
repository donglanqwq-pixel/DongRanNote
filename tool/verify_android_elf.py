#!/usr/bin/env python3
"""Check ELF LOAD/RELRO layouts in built APKs, without executing native code.

This checks static binary layout, not runtime assumptions about PAGE_SIZE.
ZIP alignment and signatures are checked separately by verify_android_apk.sh.
"""
import json
import struct
import sys
import zipfile

PAGE_SIZE = 16384
PT_LOAD = 1
PT_GNU_RELRO = 0x6474E552
PF_W = 2


def program_headers(data):
    if len(data) < 16 or data[:4] != b"\x7fELF":
        raise ValueError("native library is not ELF")
    if data[5] not in (1, 2) or data[6] != 1:
        raise ValueError("unsupported ELF encoding or version")
    order = "<" if data[5] == 1 else ">"
    if data[4] == 2:
        if len(data) < 64:
            raise ValueError("truncated ELF64 header")
        offset = struct.unpack_from(order + "Q", data, 32)[0]
        entry_size, count = struct.unpack_from(order + "HH", data, 54)
        format_string = "IIQQQQQQ"
        address_limit = 1 << 64
    elif data[4] == 1:
        if len(data) < 52:
            raise ValueError("truncated ELF32 header")
        offset = struct.unpack_from(order + "I", data, 28)[0]
        entry_size, count = struct.unpack_from(order + "HH", data, 42)
        format_string = "IIIIIIII"
        address_limit = 1 << 32
    else:
        raise ValueError("unsupported ELF class")
    expected_size = struct.calcsize(order + format_string)
    if entry_size != expected_size:
        raise ValueError("invalid ELF program-header entry size")
    if offset + count * entry_size > len(data):
        raise ValueError("truncated ELF program-header table")
    result = []
    for index in range(count):
        entry = offset + index * entry_size
        fields = struct.unpack_from(order + format_string, data, entry)
        if data[4] == 2:
            kind, flags, file_offset, virtual, _, file_size, memory_size, alignment = fields
        else:
            kind, file_offset, virtual, _, file_size, memory_size, flags, alignment = fields
        if kind in (PT_LOAD, PT_GNU_RELRO) and virtual + memory_size >= address_limit:
            raise ValueError("ELF segment address range overflows")
        if kind == PT_LOAD:
            if file_size > memory_size:
                raise ValueError("ELF LOAD file size exceeds memory size")
            if file_size and file_offset + file_size > len(data):
                raise ValueError("ELF LOAD extends beyond the file")
            if alignment > 1:
                if alignment & (alignment - 1):
                    raise ValueError("ELF LOAD alignment is not a power of two")
                # ELF gABI requires congruence modulo p_align, not just a
                # large claimed alignment value in the program header.
                if file_offset % alignment != virtual % alignment:
                    raise ValueError("ELF LOAD offset/address disagree with p_align")
        result.append({
            "type": kind, "flags": flags, "address": virtual,
            "end": virtual + memory_size, "alignment": alignment,
            "offset": file_offset, "file_size": file_size,
        })
    if not any(header["type"] == PT_LOAD for header in result):
        raise ValueError("ELF contains no LOAD segments")
    return result


def load_alignments(data):
    return [
        header["alignment"] for header in program_headers(data)
        if header["type"] == PT_LOAD
    ]


def load_16k_aligned(headers):
    loads = [header for header in headers if header["type"] == PT_LOAD]
    return bool(loads) and all(
        load["alignment"] >= PAGE_SIZE
        and (load["alignment"] & (load["alignment"] - 1)) == 0
        and load["offset"] % PAGE_SIZE == load["address"] % PAGE_SIZE
        for load in loads
    )


def _merged_ranges(ranges):
    merged = []
    for start, end in sorted(ranges):
        if start >= end:
            continue
        if merged and start <= merged[-1][1]:
            merged[-1] = (merged[-1][0], max(end, merged[-1][1]))
        else:
            merged.append((start, end))
    return merged


def _covered(start, end, ranges):
    cursor = start
    for low, high in ranges:
        if high <= cursor:
            continue
        if low > cursor:
            return False
        cursor = max(cursor, high)
        if cursor >= end:
            return True
    return cursor >= end


def relro_16k_safe(headers):
    relros = [header for header in headers if header["type"] == PT_GNU_RELRO]
    intended_readonly = _merged_ranges(
        (header["address"], header["end"]) for header in relros
    )
    writable_loads = [
        header for header in headers
        if header["type"] == PT_LOAD and header["flags"] & PF_W
    ]
    for relro in relros:
        # Android Bionic protects every page touched by RELRO: floor(start),
        # ceil(end). Both ends can cover mutable bytes, including bytes in a
        # different LOAD segment. Only actual LOAD bytes count, not padding.
        # Multiple RELRO ranges form a union so adjacent ranges do not cause
        # a false rejection when together they protect the complete page.
        start = relro["address"] // PAGE_SIZE * PAGE_SIZE
        end = (relro["end"] + PAGE_SIZE - 1) // PAGE_SIZE * PAGE_SIZE
        for load in writable_loads:
            low = max(start, load["address"])
            high = min(end, load["end"])
            if low < high and not _covered(low, high, intended_readonly):
                return False
    return True


def verify(apk):
    libraries = []
    with zipfile.ZipFile(apk) as package:
        names = package.namelist()
        for name in names:
            if name.startswith("lib/") and name.endswith(".so"):
                data = package.read(name)
                try:
                    headers = program_headers(data)
                except ValueError as error:
                    raise ValueError(f"{name}: {error}") from error
                if (name.startswith(("lib/arm64-v8a/", "lib/x86_64/"))
                        and data[4] != 2):
                    raise ValueError(f"{name}: 64-bit ABI contains a non-ELF64 library")
                # Use the actual ELF class, including future 64-bit ABIs.
                requires_16k = data[4] == 2
                alignments = [
                    header["alignment"] for header in headers
                    if header["type"] == PT_LOAD
                ]
                aligned = load_16k_aligned(headers)
                relro_safe = relro_16k_safe(headers)
                libraries.append({
                    "entry": name, "load_alignment": alignments,
                    "requires_16k_check": requires_16k,
                    "load_16k_aligned": aligned,
                    "relro_16k_safe": relro_safe,
                    "supports_16k_alignment": (aligned and relro_safe)
                    if requires_16k else None,
                })
        if not libraries:
            raise ValueError("APK contains no native libraries")
    checked = [item for item in libraries if item["requires_16k_check"]]
    return {
        "apk": str(apk), "native_libraries": libraries,
        "checked_64bit_libraries": len(checked),
        "all_64bit_libraries_16k_aligned": all(
            item["supports_16k_alignment"] for item in checked
        ),
    }


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("usage: verify_android_elf.py APK [APK ...]")
    results = [verify(path) for path in sys.argv[1:]]
    print(json.dumps(results, indent=2))
    if not all(item["all_64bit_libraries_16k_aligned"] for item in results):
        raise SystemExit("At least one 64-bit library fails 16 KiB ELF LOAD/RELRO layout checks")
