#!/usr/bin/env python3
"""Private participant/source catalog for .dlnote files and parent .dlbackup containers.

The tool performs container-level registration only: it validates the ZIP
container and manifest, then stores an immutable digest-addressed copy under
the private raw directory. Production parsing of note content stays with the
application codec; this tool does not claim semantic validation.

participant_id identifies the source submitter, not inferred handwriting authorship.
Annotation authors and shared body identity are recorded separately in the study index.

Standard library only. No note content is printed, extracted, or uploaded.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import re
import stat
import struct
import sys
import tempfile
import uuid
import zipfile
import zlib
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

SCHEMA_VERSION = 1
ROLES = ("body", "annotation", "backup")
STATUS_CHECKED = "container_checked"
STATUS_MISSING = "raw_missing"
REVIEW_PENDING = "pending"
DOCUMENT_FORMAT = "lightweight-notes-document"
BACKUP_FORMAT = "lightweight-notes-backup"

MAX_COMPRESSED_BYTES = 128 * 1024 * 1024
MAX_EXPANDED_BYTES = 384 * 1024 * 1024
MAX_ENTRY_BYTES = 96 * 1024 * 1024
MAX_ENTRIES = 20000
MAX_EXPANSION_RATIO = 1000
MAX_MANIFEST_BYTES = 4 * 1024 * 1024

_ID_RE = re.compile(r"^[a-z0-9](?:[a-z0-9_-]{0,62}[a-z0-9])?$")
_PROTOCOL_RE = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
_SHA_RE = re.compile(r"^[0-9a-f]{64}$")

DEFAULT_ROOT = Path(__file__).resolve().parent

_RECORD_FIELDS = (
    "record_id",
    "participant_id",
    "book_id",
    "role",
    "archive_sha256",
    "archive_bytes",
    "original_name",
    "payload_path",
    "status",
    "annotation_protocol",
    "review_status",
    "registered_at",
)


class CatalogError(Exception):
    """A user-facing failure. The CLI prints it without a traceback."""


def _configure_stdio() -> None:
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if reconfigure is None:
            continue
        try:
            reconfigure(encoding="utf-8")
        except (ValueError, OSError):
            pass


def _utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _absolute_input(value: str | os.PathLike[str], label: str) -> Path:
    text = os.path.expanduser(os.fspath(value))
    if any(part == ".." for part in Path(text).parts):
        raise CatalogError(f"{label}不能包含 .. 路径段")
    return Path(os.path.abspath(text))


def _is_link(path: Path) -> bool:
    try:
        if path.is_symlink():
            return True
        is_junction = getattr(path, "is_junction", None)
        return bool(is_junction is not None and is_junction())
    except OSError:
        return False


def _assert_no_links(path: Path, label: str) -> None:
    current = _absolute_input(path, label)
    for item in (current, *current.parents):
        if _is_link(item):
            raise CatalogError(f"{label}包含符号链接或 junction：{item}")


def _slug(value: str, label: str) -> str:
    if not isinstance(value, str) or not _ID_RE.fullmatch(value):
        raise CatalogError(
            f"{label}必须是小写字母/数字/下划线/短横线组成的 1-64 字符 slug：{value!r}"
        )
    return value


def _private_name(value: str) -> str:
    name = value.strip()
    if (
        not name
        or len(name) > 128
        or any(ord(char) < 32 or ord(char) == 127 for char in name)
    ):
        raise CatalogError("参与者姓名/别名不能为空、不能含控制字符，最长 128 字符")
    return name


def _valid_private_name(value: object) -> bool:
    return (
        isinstance(value, str)
        and bool(value)
        and value == value.strip()
        and len(value) <= 128
        and not any(ord(char) < 32 or ord(char) == 127 for char in value)
    )


def _filename(value: str, label: str) -> str:
    if (
        not value
        or value != value.strip()
        or len(value) > 255
        or "\x00" in value
        or "/" in value
        or "\\" in value
        or any(ord(char) < 32 or ord(char) == 127 for char in value)
    ):
        raise CatalogError(
            f"{label}必须是单个文件名（不含路径分隔符或控制字符），最长 255 字符"
        )
    return value


def _protocol(value: str | None) -> str | None:
    if value is None:
        return None
    if not isinstance(value, str) or not _PROTOCOL_RE.fullmatch(value):
        raise CatalogError(
            "protocol 必须是小写字母/数字/点/下划线/短横线组成的 1-64 字符标识"
        )
    return value


def _sha256_text(value: str) -> str:
    if not isinstance(value, str):
        raise CatalogError("sha256 必须是 64 位十六进制字符串")
    lowered = value.lower()
    if not _SHA_RE.fullmatch(lowered):
        raise CatalogError("sha256 必须是 64 位十六进制字符串")
    return lowered


def _byte_count(value: int) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or value < 0:
        raise CatalogError("字节数必须是非负整数")
    return value


def _safe_relative(name: str) -> bool:
    if not name or "\x00" in name or "\\" in name:
        return False
    if name.startswith("/") or re.match(r"^[A-Za-z]:", name):
        return False
    if any(ord(char) < 32 for char in name):
        return False
    parts = name.split("/")
    if any(part in ("", ".", "..") for part in parts):
        return False
    return True


def _no_duplicate_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise CatalogError(f"JSON 包含重复键：{key}")
        result[key] = value
    return result


def _read_json(path: Path, label: str, *, max_bytes: int | None = None):
    try:
        raw = path.read_bytes()
    except OSError as error:
        raise CatalogError(f"无法读取{label}：{error}") from error
    if max_bytes is not None and len(raw) > max_bytes:
        raise CatalogError(f"{label}超过大小限制")
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        raise CatalogError(f"{label}不是有效 UTF-8：{error}") from error
    try:
        return json.loads(text, object_pairs_hook=_no_duplicate_keys)
    except CatalogError:
        raise
    except json.JSONDecodeError as error:
        raise CatalogError(f"{label} JSON 损坏：{error}") from error


def _empty_catalog() -> dict:
    return {"schema_version": SCHEMA_VERSION, "participants": {}, "records": []}


def _payload_rel(participant: str, book: str, role: str, sha256: str) -> str:
    suffix = ".dlbackup" if role == "backup" else ".dlnote"
    return f"participants/{participant}/books/{book}/{role}/{sha256}{suffix}"


def _validate_catalog(catalog) -> None:
    if not isinstance(catalog, dict):
        raise CatalogError("目录清单必须是 JSON 对象")
    version = catalog.get("schema_version")
    if isinstance(version, bool) or version != SCHEMA_VERSION:
        raise CatalogError("目录 schema_version 必须为 1")
    participants = catalog.get("participants")
    records = catalog.get("records")
    if not isinstance(participants, dict) or not isinstance(records, list):
        raise CatalogError("目录清单缺少 participants 对象或 records 数组")

    names: dict[str, str] = {}
    for participant_id, entry in participants.items():
        _slug(participant_id, "participant id")
        if not isinstance(entry, dict) or not _valid_private_name(entry.get("name")):
            raise CatalogError(f"participant {participant_id} 的姓名无效")
        key = entry["name"].casefold()
        if key in names:
            raise CatalogError(
                f"目录清单中姓名重复：participant {names[key]} 与 {participant_id}"
            )
        names[key] = participant_id

    record_ids: set[str] = set()
    digests: dict[str, str] = {}
    for index, record in enumerate(records):
        if not isinstance(record, dict):
            raise CatalogError(f"第 {index + 1} 条记录不是 JSON 对象")
        for field in _RECORD_FIELDS:
            if field not in record:
                raise CatalogError(f"第 {index + 1} 条记录缺少字段：{field}")
        record_id = record["record_id"]
        if not isinstance(record_id, str) or not record_id:
            raise CatalogError(f"第 {index + 1} 条记录 record_id 无效")
        if record_id in record_ids:
            raise CatalogError(f"record_id 重复：{record_id}")
        record_ids.add(record_id)
        participant_id = _slug(record["participant_id"], "participant id")
        if participant_id not in participants:
            raise CatalogError(f"记录 {record_id} 引用了未登记的参与者")
        book_id = _slug(record["book_id"], "book id")
        role = record["role"]
        if role not in ROLES:
            raise CatalogError(f"记录 {record_id} 的 role 无效")
        sha256 = _sha256_text(record["archive_sha256"])
        if sha256 in digests:
            raise CatalogError(
                f"摘要 {sha256} 同时出现在记录 {digests[sha256]} 与 {record_id}"
            )
        digests[sha256] = record_id
        _byte_count(record["archive_bytes"])
        _filename(record["original_name"], "original_name")
        status = record["status"]
        if status not in (STATUS_CHECKED, STATUS_MISSING):
            raise CatalogError(f"记录 {record_id} 的 status 无效")
        expected_payload = _payload_rel(participant_id, book_id, role, sha256)
        if status == STATUS_CHECKED:
            if record["payload_path"] != expected_payload:
                raise CatalogError(f"记录 {record_id} 的 payload_path 不符合目录布局")
        elif record["payload_path"] is not None:
            raise CatalogError(f"raw_missing 记录 {record_id} 不能有 payload_path")
        protocol = record["annotation_protocol"]
        if role == "backup" and protocol is not None:
            raise CatalogError("backup 不能设置 annotation protocol；请在研究索引逐成员记录")
        if protocol is not None:
            _protocol(protocol)
        if not isinstance(record["review_status"], str) or not record["review_status"]:
            raise CatalogError(f"记录 {record_id} 的 review_status 无效")
        if not isinstance(record["registered_at"], str) or not record["registered_at"]:
            raise CatalogError(f"记录 {record_id} 的 registered_at 无效")
        evidence = record.get("evidence")
        if evidence is not None:
            if (
                not isinstance(evidence, str)
                or not evidence
                or evidence != evidence.strip()
                or any(ord(char) < 32 or ord(char) == 127 for char in evidence)
            ):
                raise CatalogError(f"记录 {record_id} 的 evidence 无效")
        if status == STATUS_MISSING and not evidence:
            raise CatalogError(f"raw_missing 记录 {record_id} 缺少 evidence")


def _write_raw(root: Path) -> Path:
    _assert_no_links(root, "数据根")
    try:
        root.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        raise CatalogError(f"无法创建数据根：{error}") from error
    _assert_no_links(root, "数据根")
    raw = root / "raw"
    _assert_no_links(raw, "raw 根")
    try:
        raw.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        raise CatalogError(f"无法创建 raw 目录：{error}") from error
    _assert_no_links(raw, "raw 根")
    if not raw.is_dir():
        raise CatalogError("raw 根不是目录")
    return raw


def _read_raw(root: Path) -> Path | None:
    _assert_no_links(root, "数据根")
    raw = root / "raw"
    if not raw.exists():
        return None
    _assert_no_links(raw, "raw 根")
    if not raw.is_dir():
        raise CatalogError("raw 根不是目录")
    return raw


def _load_catalog(raw: Path, *, allow_missing: bool) -> dict:
    path = raw / "catalog.json"
    _assert_no_links(path, "目录清单")
    if not path.exists():
        if allow_missing:
            return _empty_catalog()
        raise CatalogError(f"目录清单不存在：{path}")
    if not path.is_file():
        raise CatalogError("目录清单不是普通文件")
    catalog = _read_json(path, "目录清单")
    _validate_catalog(catalog)
    return catalog


def _write_catalog(raw: Path, catalog: dict) -> None:
    _validate_catalog(catalog)
    payload = (json.dumps(catalog, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    descriptor, temp_name = tempfile.mkstemp(
        prefix=".catalog.", suffix=".tmp", dir=raw
    )
    temp_path = Path(temp_name)
    try:
        with os.fdopen(descriptor, "wb") as stream:
            stream.write(payload)
            stream.flush()
            os.fsync(stream.fileno())
        target = raw / "catalog.json"
        _assert_no_links(target, "目录清单")
        os.replace(temp_path, target)
        if os.name != "nt":
            try:
                directory = os.open(raw, os.O_RDONLY)
                try:
                    os.fsync(directory)
                finally:
                    os.close(directory)
            except OSError:
                pass
    except BaseException:
        try:
            temp_path.unlink()
        except OSError:
            pass
        raise


@contextmanager
def _catalog_lock(raw: Path, command: str):
    lock_path = raw / ".catalog.lock"
    _assert_no_links(lock_path, "目录锁")
    try:
        descriptor = os.open(
            lock_path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600
        )
    except FileExistsError as error:
        raise CatalogError(
            f"目录正被另一个进程修改（存在 {lock_path}）；请确认无并发登记后手工处理"
        ) from error
    except OSError as error:
        raise CatalogError(f"无法创建目录锁：{error}") from error
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            stream.write(f"pid={os.getpid()} at={_utc_now()} command={command}\n")
        yield
    finally:
        try:
            lock_path.unlink()
        except FileNotFoundError:
            pass
        except OSError as error:
            print(f"警告：无法删除目录锁 {lock_path}：{error}", file=sys.stderr)


def _read_source(source_arg: str):
    source = _absolute_input(source_arg, "源文件")
    _assert_no_links(source, "源文件")
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        descriptor = os.open(source, flags)
    except FileNotFoundError as error:
        raise CatalogError(f"源文件不存在：{source}") from error
    except OSError as error:
        raise CatalogError(f"无法打开源文件：{error}") from error
    try:
        info = os.fstat(descriptor)
        if not stat.S_ISREG(info.st_mode):
            raise CatalogError("源文件必须是普通文件")
        if info.st_size <= 0:
            raise CatalogError("源文件为空")
        if info.st_size > MAX_COMPRESSED_BYTES:
            raise CatalogError("源文件超过 128 MiB 压缩大小限制")
        with os.fdopen(descriptor, "rb") as stream:
            descriptor = -1
            data = stream.read(MAX_COMPRESSED_BYTES + 1)
    finally:
        if descriptor >= 0:
            try:
                os.close(descriptor)
            except OSError:
                pass
    if len(data) > MAX_COMPRESSED_BYTES:
        raise CatalogError("源文件超过 128 MiB 压缩大小限制")
    if len(data) != info.st_size:
        raise CatalogError("读取期间源文件长度发生变化；请重新登记")
    return source, data, hashlib.sha256(data).hexdigest(), len(data)


def _parse_manifest(data: bytes, expected_format: str = DOCUMENT_FORMAT) -> dict:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise CatalogError("清单不是有效 UTF-8") from error
    try:
        manifest = json.loads(text, object_pairs_hook=_no_duplicate_keys)
    except CatalogError:
        raise
    except json.JSONDecodeError as error:
        raise CatalogError(f"清单 JSON 损坏：{error}") from error
    if not isinstance(manifest, dict):
        raise CatalogError("清单必须是 JSON 对象")
    if manifest.get("format") != expected_format:
        raise CatalogError(f"清单 format 必须是 {expected_format}")
    version = manifest.get("version")
    if isinstance(version, bool) or version != 1:
        raise CatalogError("清单 version 必须为 1")
    files = manifest.get("files")
    if not isinstance(files, dict):
        raise CatalogError("清单缺少 files 对象")
    declared = {}
    for name, value in files.items():
        if (
            not isinstance(name, str)
            or name == "manifest.json"
            or not _safe_relative(name)
        ):
            raise CatalogError(f"清单声明了不安全或不允许的条目名：{name!r}")
        if not isinstance(value, dict):
            raise CatalogError(f"清单条目 {name} 的声明必须是 JSON 对象")
        size = value.get("size")
        sha256 = value.get("sha256")
        if isinstance(size, bool) or not isinstance(size, int) or size < 0:
            raise CatalogError(f"清单条目 {name} 的 size 无效")
        if not isinstance(sha256, str) or not _SHA_RE.fullmatch(sha256.lower()):
            raise CatalogError(f"清单条目 {name} 的 sha256 无效")
        declared[name] = {"size": size, "sha256": sha256.lower()}
    return declared


def _bounded_member(data: bytes, archive: zipfile.ZipFile, info: zipfile.ZipInfo) -> bytes:
    # Let ZipFile check the local name, header and overlapping entries, without
    # using ZipExtFile's declared-length truncation for the actual decode.
    with archive.open(info):
        pass
    offset = info.header_offset
    if offset < 0 or offset + 30 > len(data):
        raise CatalogError("ZIP local header 越界")
    header = struct.unpack_from("<4s5H3I2H", data, offset)
    if header[0] != b"PK\x03\x04":
        raise CatalogError("ZIP local header 无效")
    start = offset + 30 + header[-2] + header[-1]
    end = start + info.compress_size
    if start < offset + 30 or end > len(data):
        raise CatalogError("ZIP compressed member 越界")
    output = bytearray()
    decoder = zlib.decompressobj(-15) if info.compress_type == zipfile.ZIP_DEFLATED else None
    for position in range(start, end, 64 * 1024):
        chunk = data[position:min(position + 64 * 1024, end)]
        remaining = info.file_size - len(output)
        if decoder is None:
            if len(chunk) > remaining:
                raise CatalogError("ZIP 条目实际长度超过声明")
            decoded = chunk
        else:
            decoded = decoder.decompress(chunk, remaining + 1)
        if len(decoded) > remaining:
            raise CatalogError("ZIP 条目实际长度超过声明")
        output.extend(decoded)
        if decoder is not None and (decoder.unused_data or decoder.unconsumed_tail):
            raise CatalogError("ZIP DEFLATE 包含额外或未消费数据")
    if decoder is not None and (not decoder.eof or decoder.unused_data or decoder.unconsumed_tail):
        raise CatalogError("ZIP DEFLATE 流不完整")
    if len(output) != info.file_size:
        raise CatalogError("ZIP 条目实际长度与声明不一致")
    if zlib.crc32(output) != info.CRC:
        raise CatalogError("ZIP 条目 CRC 不一致")
    return bytes(output)


def _validate_container(data: bytes, expected_format: str = DOCUMENT_FORMAT) -> int:
    if len(data) < 22:
        raise CatalogError("不是有效 ZIP：文件过短")
    try:
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            infos = archive.infolist()
            if len(infos) > MAX_ENTRIES:
                raise CatalogError("ZIP 条目数量超过限制")
            names: set[str] = set()
            manifest_info = None
            payload_infos = []
            expanded = 0
            for info in infos:
                name = info.filename
                if "\x00" in info.orig_filename or info.orig_filename != name:
                    raise CatalogError("ZIP 原始条目名含 NUL 或发生规范化变化")
                if not _safe_relative(name):
                    raise CatalogError(f"ZIP 包含不安全路径：{name!r}")
                if name in names:
                    raise CatalogError(f"ZIP 包含重复条目：{name}")
                names.add(name)
                if info.is_dir():
                    raise CatalogError(f"ZIP 包含目录条目：{name}")
                if info.flag_bits & 1:
                    raise CatalogError(f"ZIP 条目已加密：{name}")
                if info.compress_type not in (
                    zipfile.ZIP_STORED,
                    zipfile.ZIP_DEFLATED,
                ):
                    raise CatalogError(f"ZIP 条目使用了不支持的压缩方式：{name}")
                unix_mode = (info.external_attr >> 16) & 0xFFFF
                if stat.S_ISLNK(unix_mode):
                    raise CatalogError(f"ZIP 包含符号链接条目：{name}")
                size = info.file_size
                compressed = info.compress_size
                if size < 0 or compressed < 0:
                    raise CatalogError(f"ZIP 条目大小无效：{name}")
                expanded += size
                if size > MAX_ENTRY_BYTES:
                    raise CatalogError("ZIP 单项展开大小超过限制")
                if expanded > MAX_EXPANDED_BYTES:
                    raise CatalogError("ZIP 总展开大小超过限制")
                if size > max(compressed, 1) * MAX_EXPANSION_RATIO:
                    raise CatalogError("ZIP 展开比超过限制")
                if name == "manifest.json":
                    manifest_info = info
                else:
                    payload_infos.append(info)
            if manifest_info is None:
                raise CatalogError("ZIP 缺少 manifest.json")
            if manifest_info.file_size > MAX_MANIFEST_BYTES:
                raise CatalogError("manifest.json 超过 4 MiB 限制")
            manifest_bytes = _bounded_member(data, archive, manifest_info)
            if len(manifest_bytes) > MAX_MANIFEST_BYTES:
                raise CatalogError("manifest.json 超过 4 MiB 限制")
            if len(manifest_bytes) != manifest_info.file_size:
                raise CatalogError("manifest.json 长度与目录声明不一致")
            declared = _parse_manifest(manifest_bytes, expected_format=expected_format)
            actual_names = {info.filename for info in payload_infos}
            if set(declared) != actual_names:
                raise CatalogError("清单声明与 ZIP payload 条目不一致")
            for info in payload_infos:
                entry = declared[info.filename]
                if info.file_size != entry["size"]:
                    raise CatalogError(f"清单长度与条目不一致：{info.filename}")
                content = _bounded_member(data, archive, info)
                if len(content) != info.file_size or len(content) != entry["size"]:
                    raise CatalogError(f"条目实际长度与声明不一致：{info.filename}")
                if hashlib.sha256(content).hexdigest() != entry["sha256"]:
                    raise CatalogError(f"条目摘要不一致：{info.filename}")
            return len(payload_infos)
    except CatalogError:
        raise
    except (
        zipfile.BadZipFile,
        zipfile.LargeZipFile,
        NotImplementedError,
        RuntimeError,
        ValueError,
        OSError,
        EOFError,
        zlib.error,
    ) as error:
        raise CatalogError(f"ZIP 容器校验失败：{error}") from error


def _payload_abs(raw: Path, rel: str) -> Path:
    if not _safe_relative(rel):
        raise CatalogError(f"payload 路径不安全：{rel!r}")
    dest = raw.joinpath(*rel.split("/"))
    _assert_no_links(dest, "payload 路径")
    try:
        dest.resolve(strict=False).relative_to(raw.resolve())
    except (OSError, ValueError) as error:
        raise CatalogError("payload 路径越出 raw 根") from error
    return dest


def _ensure_payload_parent(raw: Path, dest: Path) -> Path:
    _assert_no_links(dest.parent, "payload 目标")
    try:
        dest.parent.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        raise CatalogError(f"无法创建 payload 目录：{error}") from error
    _assert_no_links(dest, "payload 目标")
    try:
        resolved = dest.resolve(strict=False)
        resolved.relative_to(raw.resolve())
    except (OSError, ValueError) as error:
        raise CatalogError("payload 目标越出 raw 根") from error
    return resolved


def _sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _existing_payload_matches(dest: Path, data: bytes, sha256: str) -> bool:
    if _is_link(dest):
        return False
    try:
        info = dest.stat()
    except OSError:
        return False
    if not stat.S_ISREG(info.st_mode) or info.st_size != len(data):
        return False
    try:
        return _sha256_file(dest) == sha256
    except OSError:
        return False


def _write_payload(dest: Path, data: bytes) -> bool:
    created = False
    try:
        with open(dest, "xb") as stream:
            created = True
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        return True
    except FileExistsError:
        return False
    except OSError as error:
        if created:
            try:
                dest.unlink()
            except OSError:
                pass
        raise CatalogError(f"写入管理副本失败：{error}") from error


def _publish_with_payload(raw: Path, catalog: dict, dest: Path,
                          data: bytes, sha256: str, created: bool) -> None:
    try:
        _write_catalog(raw, catalog)
    except BaseException as error:
        if created:
            try:
                _assert_no_links(dest, "回滚管理副本")
                if not _existing_payload_matches(dest, data, sha256):
                    raise CatalogError("新管理副本已变化；保留副本，无法安全回滚")
                dest.unlink()
            except (CatalogError, OSError) as cleanup_error:
                raise CatalogError(
                    f"目录发布失败：{error}；管理副本回滚失败：{cleanup_error}"
                ) from error
        raise


def _record_base(record: dict) -> dict:
    return {
        "record_id": record["record_id"],
        "participant_id": record["participant_id"],
        "book_id": record["book_id"],
        "role": record["role"],
        "archive_sha256": record["archive_sha256"],
        "archive_bytes": record["archive_bytes"],
        "original_name": record["original_name"],
        "payload_path": record["payload_path"],
        "status": record["status"],
        "annotation_protocol": record["annotation_protocol"],
        "review_status": record["review_status"],
        "registered_at": record["registered_at"],
        "evidence": record.get("evidence"),
    }


def _payload_exists(raw: Path | None, record: dict) -> bool:
    if raw is None or record["status"] != STATUS_CHECKED:
        return False
    try:
        dest = _payload_abs(raw, record["payload_path"])
    except CatalogError:
        return False
    return dest.is_file() and not _is_link(dest)


def cmd_participant(args) -> int:
    participant = _slug(args.id, "participant id")
    name = _private_name(args.name)
    root = _absolute_input(args.root, "数据根")
    raw = _write_raw(root)
    with _catalog_lock(raw, "participant"):
        catalog = _load_catalog(raw, allow_missing=True)
        existing = catalog["participants"].get(participant)
        if existing is not None:
            if existing["name"] != name:
                raise CatalogError(
                    f"participant {participant} 已登记为其他姓名，拒绝改写"
                )
            print(f"参与者已存在且姓名一致：{participant}")
            return 0
        for other_id, other in catalog["participants"].items():
            if other["name"].casefold() == name.casefold():
                raise CatalogError(
                    f"姓名已被 participant {other_id} 使用；不同参与者请使用不同别名"
                )
        catalog["participants"][participant] = {
            "name": name,
            "registered_at": _utc_now(),
        }
        _write_catalog(raw, catalog)
    print(f"已登记参与者：{participant}")
    return 0


def cmd_register(args) -> int:
    participant = _slug(args.participant, "participant id")
    book = _slug(args.book, "book id")
    role = args.role
    protocol = _protocol(args.protocol)
    if role == "backup" and protocol is not None:
        raise CatalogError("backup 不能设置 annotation protocol；请在研究索引逐成员记录")
    source, data, sha256, archive_bytes = _read_source(args.source)
    original_name = _filename(source.name, "源文件名")
    expected_format = BACKUP_FORMAT if role == "backup" else DOCUMENT_FORMAT
    entries = _validate_container(data, expected_format=expected_format)

    root = _absolute_input(args.root, "数据根")
    raw = _write_raw(root)
    with _catalog_lock(raw, "register"):
        catalog = _load_catalog(raw, allow_missing=True)
        if participant not in catalog["participants"]:
            raise CatalogError(f"participant 尚未登记：{participant}")
        existing = None
        for record in catalog["records"]:
            if record["archive_sha256"] != sha256:
                continue
            scope = (record["participant_id"], record["book_id"], record["role"])
            if scope != (participant, book, role):
                raise CatalogError(
                    "该摘要已登记到其他参与者/书本/角色；拒绝把同一原稿当作独立样本"
                )
            existing = record
        rel = _payload_rel(participant, book, role, sha256)
        dest = _ensure_payload_parent(raw, _payload_abs(raw, rel))

        if existing is not None:
            record_id = existing["record_id"]
            old_protocol = existing["annotation_protocol"]
            if protocol is not None and old_protocol is not None and protocol != old_protocol:
                raise CatalogError("annotation protocol 冲突；拒绝改写")
            protocol_changed = protocol is not None and old_protocol is None
            if protocol_changed:
                existing["annotation_protocol"] = protocol
            if existing["status"] == STATUS_MISSING:
                if existing["archive_bytes"] != archive_bytes:
                    raise CatalogError("缺原件记录的长度与补齐源不一致")
                created = _write_payload(dest, data)
                if not created and not _existing_payload_matches(dest, data, sha256):
                    raise CatalogError("管理副本路径已存在不同内容；拒绝覆盖")
                existing["status"] = STATUS_CHECKED
                existing["payload_path"] = rel
                _publish_with_payload(raw, catalog, dest, data, sha256, created)
                print(f"已补齐原件：{record_id}")
                print(f"  管理副本：{rel}")
                return 0
            if dest.exists():
                if not _existing_payload_matches(dest, data, sha256):
                    raise CatalogError("管理副本内容不一致；拒绝覆盖")
                if protocol_changed:
                    _publish_with_payload(raw, catalog, dest, data, sha256, False)
                print(f"已存在，未重复复制：{record_id}")
                return 0
            created = _write_payload(dest, data)
            if not created and not _existing_payload_matches(dest, data, sha256):
                raise CatalogError("管理副本缺失但无法重建；路径已有不同内容")
            if protocol_changed:
                _publish_with_payload(raw, catalog, dest, data, sha256, created)
            print(f"管理副本缺失，已按源文件补齐：{record_id}")
            return 0

        created = _write_payload(dest, data)
        if not created and not _existing_payload_matches(dest, data, sha256):
            raise CatalogError("管理副本路径已存在不同内容；拒绝覆盖")
        record = {
            "record_id": uuid.uuid4().hex,
            "participant_id": participant,
            "book_id": book,
            "role": role,
            "archive_sha256": sha256,
            "archive_bytes": archive_bytes,
            "original_name": original_name,
            "payload_path": rel,
            "status": STATUS_CHECKED,
            "annotation_protocol": protocol,
            "review_status": REVIEW_PENDING,
            "registered_at": _utc_now(),
            "evidence": None,
        }
        catalog["records"].append(record)
        _publish_with_payload(raw, catalog, dest, data, sha256, created)
    print(f"已登记：{record['record_id']}")
    print(f"  参与者：{participant}  书本：{book}  角色：{role}")
    print(f"  摘要：{sha256}  字节：{archive_bytes}  payload 条目：{entries}")
    print(f"  管理副本：{rel}")
    print(f"  状态：{STATUS_CHECKED}  审核：{REVIEW_PENDING}")
    return 0


def cmd_record_missing(args) -> int:
    participant = _slug(args.participant, "participant id")
    book = _slug(args.book, "book id")
    role = args.role
    source_name = _filename(args.source_name, "source-name")
    sha256 = _sha256_text(args.sha256)
    archive_bytes = _byte_count(args.bytes)
    evidence = args.evidence.strip()
    if not evidence or any(
        ord(char) < 32 or ord(char) == 127 for char in evidence
    ):
        raise CatalogError("evidence 必须是非空路径字符串，且不含控制字符")

    root = _absolute_input(args.root, "数据根")
    raw = _write_raw(root)
    with _catalog_lock(raw, "record-missing"):
        catalog = _load_catalog(raw, allow_missing=True)
        if participant not in catalog["participants"]:
            raise CatalogError(f"participant 尚未登记：{participant}")
        for record in catalog["records"]:
            if record["archive_sha256"] != sha256:
                continue
            scope = (record["participant_id"], record["book_id"], record["role"])
            if scope != (participant, book, role):
                raise CatalogError(
                    "该摘要已登记到其他参与者/书本/角色；拒绝把同一原稿当作独立样本"
                )
            print(
                f"记录已存在，未改动：{record['record_id']}（{record['status']}）"
            )
            return 0
        record = {
            "record_id": uuid.uuid4().hex,
            "participant_id": participant,
            "book_id": book,
            "role": role,
            "archive_sha256": sha256,
            "archive_bytes": archive_bytes,
            "original_name": source_name,
            "payload_path": None,
            "status": STATUS_MISSING,
            "annotation_protocol": None,
            "review_status": REVIEW_PENDING,
            "registered_at": _utc_now(),
            "evidence": evidence,
        }
        catalog["records"].append(record)
        _write_catalog(raw, catalog)
    print(f"已登记缺原件：{record['record_id']}")
    print(
        f"  参与者：{participant}  书本：{book}  角色：{role}  "
        f"摘要：{sha256}  字节：{archive_bytes}"
    )
    print("  状态：raw_missing（没有 payload，不可当作训练可用）")
    return 0


def cmd_list(args) -> int:
    root = _absolute_input(args.root, "数据根")
    raw = _read_raw(root)
    catalog = _load_catalog(raw, allow_missing=True) if raw else _empty_catalog()
    records = catalog["records"]
    books = {(record["participant_id"], record["book_id"]) for record in records}
    items = []
    available = 0
    missing = 0
    for record in records:
        exists = _payload_exists(raw, record)
        if record["status"] == STATUS_CHECKED:
            available += 1 if exists else 0
        else:
            missing += 1
        item = _record_base(record)
        item["payload_exists"] = exists
        items.append(item)
    participant_counts = {}
    for record in records:
        participant_counts[record["participant_id"]] = (
            participant_counts.get(record["participant_id"], 0) + 1
        )
    counts = {
        "participants": len(catalog["participants"]),
        "books": len(books),
        "records": len(records),
        "available_payloads": available,
        "raw_missing": missing,
    }
    if args.json_output:
        print(
            json.dumps(
                {
                    "schema_version": SCHEMA_VERSION,
                    "counts": counts,
                    "participants": [
                        {"id": participant_id, "records": participant_counts.get(participant_id, 0)}
                        for participant_id in catalog["participants"]
                    ],
                    "records": items,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0
    print(f"参与者：{counts['participants']}")
    print(f"书本：{counts['books']}")
    print(f"记录：{counts['records']}")
    print(f"可用 payload：{counts['available_payloads']}")
    print(f"raw_missing：{counts['raw_missing']}")
    if raw is None:
        print("目录清单尚未创建。")
        return 0
    for item in items:
        print(
            f"- {item['record_id']} | {item['participant_id']} | {item['book_id']} | "
            f"{item['role']} | {item['status']} | {item['archive_sha256']} | "
            f"{item['archive_bytes']} bytes | {item['original_name']} | "
            f"payload={item['payload_path'] or '-'} | exists={'yes' if item['payload_exists'] else 'no'} | "
            f"review={item['review_status']} | protocol={item['annotation_protocol'] or '-'} | "
            f"registered={item['registered_at']}"
        )
    return 0


def _verify_error(args, message: str) -> int:
    if args.json_output:
        print(
            json.dumps(
                {
                    "schema_version": SCHEMA_VERSION,
                    "ok": False,
                    "complete": False,
                    "integrity_ok": False,
                    "error": message,
                    "counts": {
                        "records": 0,
                        "checked_ok": 0,
                        "raw_missing": 0,
                        "failures": 1,
                    },
                    "records": [],
                    "raw_missing": [],
                    "failures": [{"result": "catalog_error", "detail": message}],
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        print(f"错误：{message}", file=sys.stderr)
    return 1


def cmd_verify(args) -> int:
    root = _absolute_input(args.root, "数据根")
    try:
        raw = _read_raw(root)
        if raw is None:
            return _verify_error(args, "目录清单不存在：raw 目录尚未创建")
        catalog = _load_catalog(raw, allow_missing=False)
    except CatalogError as error:
        return _verify_error(args, str(error))

    results = []
    checked = []
    missing = []
    failures = []
    for record in catalog["records"]:
        item = _record_base(record)
        if record["status"] == STATUS_MISSING:
            item["result"] = STATUS_MISSING
            missing.append(item)
            results.append(item)
            continue
        try:
            dest = _payload_abs(raw, record["payload_path"])
        except CatalogError as error:
            item.update({"result": "unsafe_path", "detail": str(error)})
            failures.append(item)
            results.append(item)
            continue
        if _is_link(dest):
            item.update({"result": "unsafe_payload", "detail": "payload 是符号链接或 junction"})
            failures.append(item)
            results.append(item)
            continue
        if not dest.is_file():
            item.update({"result": "missing_payload", "detail": "payload 文件不存在"})
            failures.append(item)
            results.append(item)
            continue
        try:
            actual_bytes = dest.stat().st_size
        except OSError as error:
            item.update({"result": "unreadable_payload", "detail": str(error)})
            failures.append(item)
            results.append(item)
            continue
        if actual_bytes != record["archive_bytes"]:
            item.update(
                {
                    "result": "size_mismatch",
                    "actual_bytes": actual_bytes,
                    "detail": "payload 字节数与登记不一致",
                }
            )
            failures.append(item)
            results.append(item)
            continue
        try:
            actual_sha256 = _sha256_file(dest)
        except OSError as error:
            item.update({"result": "unreadable_payload", "detail": str(error)})
            failures.append(item)
            results.append(item)
            continue
        if actual_sha256 != record["archive_sha256"]:
            item.update(
                {
                    "result": "digest_mismatch",
                    "actual_sha256": actual_sha256,
                    "detail": "payload 摘要与登记不一致",
                }
            )
            failures.append(item)
            results.append(item)
            continue
        item["result"] = "ok"
        checked.append(item)
        results.append(item)

    complete = not missing
    integrity_ok = not failures
    ok = complete and integrity_ok
    counts = {
        "records": len(results),
        "checked_ok": len(checked),
        "raw_missing": len(missing),
        "failures": len(failures),
    }
    if args.json_output:
        print(
            json.dumps(
                {
                    "schema_version": SCHEMA_VERSION,
                    "ok": ok,
                    "complete": complete,
                    "integrity_ok": integrity_ok,
                    "counts": counts,
                    "records": results,
                    "raw_missing": missing,
                    "failures": failures,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
    else:
        print(
            f"校验 {counts['records']} 条记录：{counts['checked_ok']} 可用，"
            f"{counts['raw_missing']} 缺原件，{counts['failures']} 失败"
        )
        if missing:
            print("缺原件（raw_missing，不代表可用）：")
            for item in missing:
                print(
                    f"- {item['record_id']} | {item['participant_id']} | "
                    f"{item['book_id']} | {item['role']} | {item['archive_sha256']} | "
                    f"{item['archive_bytes']} bytes | evidence={item['evidence'] or '-'}"
                )
        if failures:
            print("失败：")
            for item in failures:
                print(
                    f"- {item['record_id']} | {item['result']} | "
                    f"{item['participant_id']} | {item['book_id']} | "
                    f"{item['role']} | {item.get('detail', '')}"
                )
        if ok:
            print("全部登记 payload 校验通过；无 raw_missing。")
    return 0 if ok else 1


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="catalog.py",
        description=(
            "私有 .dlnote/.dlbackup 多参与者目录登记工具；只校验 ZIP 容器/manifest，"
            "不替代应用的生产语义校验。"
        ),
        allow_abbrev=False,
    )
    parser.add_argument(
        "--root",
        default=str(DEFAULT_ROOT),
        help="数据根；默认是脚本所在的 datasets 目录。测试可指向临时目录。",
    )
    subparsers = parser.add_subparsers(dest="command", required=True)

    participant = subparsers.add_parser(
        "participant", help="登记或确认参与者匿名 ID 与本地姓名/别名"
    )
    participant.add_argument("--id", required=True)
    participant.add_argument("--name", required=True)
    participant.set_defaults(func=cmd_participant)

    register = subparsers.add_parser(
        "register", help="登记原稿/标注 .dlnote 或源父容器 .dlbackup，保存不可覆盖的管理副本"
    )
    register.add_argument("--participant", required=True)
    register.add_argument("--book", required=True)
    register.add_argument("--role", required=True, choices=ROLES)
    register.add_argument("--source", required=True)
    register.add_argument("--protocol")
    register.set_defaults(func=cmd_register)

    record_missing = subparsers.add_parser(
        "record-missing", help="登记已有指纹但当前没有原件的版本"
    )
    record_missing.add_argument("--participant", required=True)
    record_missing.add_argument("--book", required=True)
    record_missing.add_argument("--role", required=True, choices=ROLES)
    record_missing.add_argument("--source-name", required=True)
    record_missing.add_argument("--sha256", required=True)
    record_missing.add_argument("--bytes", required=True, type=int)
    record_missing.add_argument("--evidence", required=True)
    record_missing.set_defaults(func=cmd_record_missing)

    list_command = subparsers.add_parser(
        "list", help="列出参与者数、书本数、payload 数、缺原件数与条目 metadata"
    )
    list_command.add_argument("--json", dest="json_output", action="store_true")
    list_command.set_defaults(func=cmd_list)

    verify = subparsers.add_parser(
        "verify", help="校验已登记 payload 的存在、字节与摘要；显式列出缺原件"
    )
    verify.add_argument("--json", dest="json_output", action="store_true")
    verify.set_defaults(func=cmd_verify)
    return parser


def main(argv: list[str] | None = None) -> int:
    _configure_stdio()
    args = _parser().parse_args(argv)
    try:
        return args.func(args)
    except CatalogError as error:
        print(f"错误：{error}", file=sys.stderr)
        return 1
    except (OSError, ValueError) as error:
        print(f"错误：{error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
