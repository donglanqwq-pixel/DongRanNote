"""Synthetic tests for ml_workspace/datasets/catalog.py.

Every fixture is a tiny ZIP built in a temporary directory. No real note
archives, author names, filenames, or handwriting data are read.
"""
from __future__ import annotations

import hashlib
import importlib.util
import struct
import zlib
from unittest import mock
import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "ml_workspace" / "datasets" / "catalog.py"
PYTHON = sys.executable
FORMAT = "lightweight-notes-document"
BACKUP_FORMAT = "lightweight-notes-backup"


def _configure_output():
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if reconfigure is not None:
            try:
                reconfigure(encoding="utf-8")
            except (ValueError, OSError):
                pass


_configure_output()


def manifest_for(entries):
    return {
        "format": FORMAT,
        "version": 1,
        "files": {
            name: {"size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
            for name, data in entries.items()
        },
    }


def zip_bytes(entries=None, *, manifest=None, extra=(), special=None):
    entries = (
        {"library.json": b'{"notebooks": []}', "notebooks/n1.json": b'{"objects": []}'}
        if entries is None
        else dict(entries)
    )
    if manifest is None:
        manifest = manifest_for(entries)
    buffer = io.BytesIO()
    with warnings.catch_warnings():
        warnings.simplefilter("ignore")
        with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("manifest.json", json.dumps(manifest).encode("utf-8"))
            for name, data in entries.items():
                archive.writestr(name, data)
            for name, data in extra:
                archive.writestr(name, data)
            if special is not None:
                info, data = special
                archive.writestr(info, data)
    return buffer.getvalue()


def zip_without_manifest(entries=None):
    entries = {"library.json": b"{}"} if entries is None else dict(entries)
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in entries.items():
            archive.writestr(name, data)
    return buffer.getvalue()


def symlink_zip(entries=None):
    entries = {"library.json": b"{}"} if entries is None else dict(entries)
    link_data = b"target"
    manifest = manifest_for({**entries, "assets/link": link_data})
    info = zipfile.ZipInfo("assets/link")
    info.create_system = 3
    info.external_attr = (stat.S_IFLNK | 0o777) << 16
    return zip_bytes(entries, manifest=manifest, special=(info, link_data))


def encrypt_zip(data):
    data = bytearray(data)
    for signature, offset in ((b"PK\x03\x04", 6), (b"PK\x01\x02", 8)):
        start = 0
        while True:
            index = data.find(signature, start)
            if index < 0:
                break
            data[index + offset] |= 1
            start = index + 4
    return bytes(data)


def run(root, *args, check=0):
    result = subprocess.run(
        [PYTHON, str(CATALOG), "--root", str(root), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if check is not None:
        assert result.returncode == check, (
            f"expected exit {check}, got {result.returncode}\n"
            f"stdout:\n{result.stdout}\nstderr:\n{result.stderr}"
        )
    return result


class CatalogTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.base = Path(self.temp.name)
        self.root = self.base / "data"
        self.root.mkdir()

    def tearDown(self):
        self.temp.cleanup()

    def source(self, data=None, name="source.dlnote"):
        path = self.base / name
        path.write_bytes(zip_bytes() if data is None else data)
        return path

    def participant(self, pid="p1", name="Synthetic One", check=0):
        return run(self.root, "participant", "--id", pid, "--name", name, check=check)

    def register(
        self,
        source,
        *,
        participant="p1",
        book="book-1",
        role="body",
        protocol=None,
        check=0,
    ):
        args = [
            "register",
            "--participant",
            participant,
            "--book",
            book,
            "--role",
            role,
            "--source",
            str(source),
        ]
        if protocol is not None:
            args += ["--protocol", protocol]
        return run(self.root, *args, check=check)

    def catalog(self):
        return json.loads((self.root / "raw" / "catalog.json").read_text(encoding="utf-8"))

    def payloads(self):
        raw = self.root / "raw"
        return (
            sorted([*raw.rglob("*.dlnote"), *raw.rglob("*.dlbackup")])
            if raw.exists() else []
        )


class ParticipantTests(CatalogTest):
    def test_participant_is_idempotent_and_identity_is_immutable(self):
        self.participant()
        result = self.participant()
        self.assertIn("姓名一致", result.stdout)
        result = self.participant(name="Other Name", check=1)
        self.assertIn("拒绝改写", result.stderr)
        result = self.participant(pid="p2", name="Synthetic One", check=1)
        self.assertIn("已被", result.stderr)

        catalog = self.catalog()
        self.assertEqual(catalog["schema_version"], 1)
        self.assertEqual(list(catalog["participants"]), ["p1"])
        self.assertEqual(catalog["participants"]["p1"]["name"], "Synthetic One")
        self.assertEqual(catalog["records"], [])

    def test_participant_rejects_unsafe_ids_without_creating_raw(self):
        for pid in ("../escape", "P1", "a/b", "", "x" * 65):
            with self.subTest(pid=pid):
                result = self.participant(pid=pid, check=1)
                self.assertIn("错误", result.stderr)
        self.assertFalse((self.root / "raw").exists())


class RegisterTests(CatalogTest):
    def test_register_copies_source_without_modifying_it(self):
        self.participant()
        source = self.source()
        before = source.read_bytes()
        before_stat = source.stat()
        result = self.register(source, protocol="red-purple-v1")
        self.assertIn("已登记", result.stdout)
        self.assertEqual(source.read_bytes(), before)
        self.assertEqual(source.stat().st_size, before_stat.st_size)
        self.assertEqual(source.stat().st_mtime_ns, before_stat.st_mtime_ns)

        catalog = self.catalog()
        self.assertEqual(len(catalog["records"]), 1)
        record = catalog["records"][0]
        digest = hashlib.sha256(before).hexdigest()
        self.assertEqual(record["archive_sha256"], digest)
        self.assertEqual(record["archive_bytes"], len(before))
        self.assertEqual(record["participant_id"], "p1")
        self.assertEqual(record["book_id"], "book-1")
        self.assertEqual(record["role"], "body")
        self.assertEqual(record["status"], "container_checked")
        self.assertEqual(record["review_status"], "pending")
        self.assertEqual(record["annotation_protocol"], "red-purple-v1")
        self.assertEqual(record["original_name"], "source.dlnote")
        self.assertEqual(
            record["payload_path"],
            f"participants/p1/books/book-1/body/{digest}.dlnote",
        )
        payload = self.root / "raw" / record["payload_path"]
        self.assertEqual(payload.read_bytes(), before)
        self.assertEqual(self.payloads(), [payload])

    def test_register_is_idempotent_for_same_scope_and_digest(self):
        self.participant()
        source = self.source()
        self.register(source)
        before = self.catalog()
        payload = self.payloads()[0]
        payload_stat = payload.stat()
        result = self.register(source)
        self.assertIn("未重复复制", result.stdout)
        self.assertEqual(self.catalog(), before)
        self.assertEqual(payload.read_bytes(), source.read_bytes())
        self.assertEqual(payload.stat().st_mtime_ns, payload_stat.st_mtime_ns)

    def test_new_bytes_are_a_new_version_and_old_payload_remains(self):
        self.participant()
        first = zip_bytes({"library.json": b'{"version": 1}'})
        second = zip_bytes({"library.json": b'{"version": 2}'})
        self.register(self.source(first, "first.dlnote"))
        first_payload = self.payloads()[0]
        first_bytes = first_payload.read_bytes()
        self.register(self.source(second, "second.dlnote"))

        catalog = self.catalog()
        self.assertEqual(len(catalog["records"]), 2)
        self.assertEqual(len(self.payloads()), 2)
        self.assertEqual(first_payload.read_bytes(), first_bytes)
        self.assertEqual(
            {record["archive_sha256"] for record in catalog["records"]},
            {
                hashlib.sha256(first).hexdigest(),
                hashlib.sha256(second).hexdigest(),
            },
        )
        self.assertTrue(
            all(
                record["book_id"] == "book-1" and record["role"] == "body"
                for record in catalog["records"]
            )
        )

    def test_same_digest_cannot_become_another_participant_book_or_role(self):
        self.participant()
        self.participant(pid="p2", name="Synthetic Two")
        source = self.source()
        self.register(source)
        before = self.catalog()
        file_count = len(self.payloads())
        for pid, book, role in (
            ("p2", "book-1", "body"),
            ("p1", "book-2", "body"),
            ("p1", "book-1", "annotation"),
        ):
            with self.subTest(pid=pid, book=book, role=role):
                result = self.register(
                    source, participant=pid, book=book, role=role, check=1
                )
                self.assertIn("拒绝", result.stderr)
        self.assertEqual(self.catalog(), before)
        self.assertEqual(len(self.payloads()), file_count)

    def test_register_requires_existing_source_and_known_participant(self):
        source = self.source()
        result = self.register(source, check=1)
        self.assertIn("尚未登记", result.stderr)
        self.participant()
        before = self.catalog()
        result = self.register(self.base / "missing.dlnote", check=1)
        self.assertIn("不存在", result.stderr)
        self.assertEqual(self.catalog(), before)

    def test_register_rejects_invalid_scope_values(self):
        self.participant()
        source = self.source()
        result = self.register(source, book="../escape", check=1)
        self.assertIn("book id", result.stderr)
        result = self.register(source, role="notes", check=2)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.base / "escape").exists())


class BackupContainerTests(CatalogTest):
    def setUp(self):
        super().setUp()
        self.participant()

    def backup_bytes(self):
        entries = {
            "library.json": b'{"notebooks": ["n1", "n2"]}',
            "notebooks/n1.json": b'{"objects": []}',
            "notebooks/n2.json": b'{"objects": []}',
        }
        return zip_bytes(
            entries, manifest={**manifest_for(entries), "format": BACKUP_FORMAT}
        )

    def test_backup_preserves_parent_bytes_once_and_lists_and_verifies(self):
        data = self.backup_bytes()
        source = self.source(data, "source-bundle.dlbackup")
        source_stat = source.stat()
        self.register(source, role="backup", book="source-bundle-1")
        catalog = self.catalog()
        self.assertEqual(catalog["schema_version"], 1)
        self.assertEqual(len(catalog["records"]), 1)
        record = catalog["records"][0]
        digest = hashlib.sha256(data).hexdigest()
        self.assertEqual(record["participant_id"], "p1")
        self.assertEqual(record["book_id"], "source-bundle-1")
        self.assertEqual(record["role"], "backup")
        self.assertEqual(record["archive_sha256"], digest)
        self.assertEqual(record["archive_bytes"], len(data))
        self.assertIsNone(record["annotation_protocol"])
        self.assertEqual(record["original_name"], "source-bundle.dlbackup")
        self.assertEqual(
            record["payload_path"],
            f"participants/p1/books/source-bundle-1/backup/{digest}.dlbackup",
        )
        payload = self.root / "raw" / record["payload_path"]
        self.assertEqual(self.payloads(), [payload])
        self.assertEqual(payload.read_bytes(), data)
        self.assertEqual(source.read_bytes(), data)
        self.assertEqual(source.stat().st_mtime_ns, source_stat.st_mtime_ns)
        payload_stat = payload.stat()
        catalog_bytes = (self.root / "raw/catalog.json").read_bytes()
        result = self.register(source, role="backup", book="source-bundle-1")
        self.assertIn("未重复复制", result.stdout)
        self.assertEqual((self.root / "raw/catalog.json").read_bytes(), catalog_bytes)
        self.assertEqual(payload.stat().st_mtime_ns, payload_stat.st_mtime_ns)
        self.assertEqual(self.payloads(), [payload])
        listed = json.loads(run(self.root, "list", "--json").stdout)
        self.assertEqual(listed["counts"]["records"], 1)
        self.assertEqual(listed["counts"]["available_payloads"], 1)
        self.assertEqual(listed["records"][0]["role"], "backup")
        self.assertTrue(listed["records"][0]["payload_exists"])
        self.assertIn("backup", run(self.root, "list").stdout)
        verified = json.loads(run(self.root, "verify", "--json").stdout)
        self.assertTrue(verified["ok"])
        self.assertTrue(verified["complete"])
        self.assertEqual(verified["counts"]["checked_ok"], 1)
        self.assertEqual(verified["records"][0]["role"], "backup")

    def test_role_requires_matching_manifest_format(self):
        for role, data in (
            ("backup", zip_bytes()),
            ("body", self.backup_bytes()),
            ("annotation", self.backup_bytes()),
        ):
            with self.subTest(role=role):
                result = self.register(self.source(data), role=role, check=1)
                expected = BACKUP_FORMAT if role == "backup" else FORMAT
                self.assertIn(expected, result.stderr)
                self.assertEqual(self.catalog()["records"], [])
                self.assertEqual(self.payloads(), [])

    def test_backup_rejects_protocol(self):
        source = self.source(self.backup_bytes(), "source.dlbackup")
        before = self.catalog()
        result = self.register(source, role="backup", protocol="v1", check=1)
        self.assertIn("backup 不能设置 annotation protocol", result.stderr)
        self.assertEqual(self.catalog(), before)
        self.assertEqual(self.payloads(), [])

    def test_backup_digest_cannot_be_registered_in_another_scope(self):
        source = self.source(self.backup_bytes(), "source.dlbackup")
        self.participant(pid="p2", name="Synthetic Two")
        self.register(source, role="backup")
        before = self.catalog()
        for participant, book in (("p2", "book-1"), ("p1", "book-2")):
            with self.subTest(participant=participant, book=book):
                result = self.register(
                    source, role="backup", participant=participant, book=book, check=1
                )
                self.assertIn("拒绝", result.stderr)
        self.assertEqual(self.catalog(), before)
        self.assertEqual(len(self.payloads()), 1)

    def test_missing_backup_is_listed_verified_and_completed_as_one_record(self):
        data = self.backup_bytes()
        args = (
            "record-missing", "--participant", "p1", "--book", "source-bundle-1",
            "--role", "backup", "--source-name", "historical.dlbackup",
            "--sha256", hashlib.sha256(data).hexdigest(), "--bytes", str(len(data)),
            "--evidence", "evidence/synthetic.json",
        )
        run(self.root, *args)
        run(self.root, *args)
        record = self.catalog()["records"][0]
        self.assertEqual(len(self.catalog()["records"]), 1)
        self.assertEqual(record["role"], "backup")
        self.assertIsNone(record["payload_path"])
        self.assertEqual(self.payloads(), [])
        listed = json.loads(run(self.root, "list", "--json").stdout)
        self.assertEqual(listed["counts"]["raw_missing"], 1)
        self.assertEqual(listed["counts"]["available_payloads"], 0)
        report = json.loads(run(self.root, "verify", "--json", check=1).stdout)
        self.assertFalse(report["complete"])
        self.assertEqual(report["raw_missing"][0]["role"], "backup")
        self.register(
            self.source(data, "actual.dlbackup"), role="backup", book="source-bundle-1"
        )
        completed = self.catalog()["records"][0]
        self.assertEqual(len(self.catalog()["records"]), 1)
        self.assertEqual(completed["record_id"], record["record_id"])
        self.assertEqual(completed["original_name"], "historical.dlbackup")
        self.assertTrue(completed["payload_path"].endswith(".dlbackup"))
        self.assertEqual(self.payloads()[0].read_bytes(), data)
        self.assertTrue(json.loads(run(self.root, "verify", "--json").stdout)["ok"])

    def test_body_and_annotation_keep_document_protocol_contract(self):
        for marker, role in enumerate(("body", "annotation")):
            with self.subTest(role=role):
                data = zip_bytes({"library.json": json.dumps({"v": marker}).encode()})
                source = self.source(data, f"{role}.dlnote")
                self.register(source, role=role)
                self.register(source, role=role, protocol="v1")
                self.register(source, role=role, protocol="v1")
                self.register(source, role=role)
                before = self.catalog()
                self.register(source, role=role, protocol="v2", check=1)
                self.assertEqual(self.catalog(), before)
                record = next(r for r in before["records"] if r["role"] == role)
                self.assertEqual(record["annotation_protocol"], "v1")
                self.assertTrue(record["payload_path"].endswith(".dlnote"))
                self.assertEqual((self.root / "raw" / record["payload_path"]).read_bytes(), data)
        self.assertEqual(len(self.catalog()["records"]), 2)
        self.assertTrue(json.loads(run(self.root, "verify", "--json").stdout)["ok"])


class ArchiveValidationTests(CatalogTest):
    def setUp(self):
        super().setUp()
        self.participant()

    def assert_rejected(self, data, label):
        source = self.source(data, f"{label}.dlnote")
        result = self.register(source, check=1)
        self.assertIn("错误", result.stderr)
        self.assertEqual(self.catalog()["records"], [])
        self.assertEqual(self.payloads(), [])

    def test_rejects_bad_manifest_and_declared_values(self):
        entries = {"library.json": b"{}"}
        good = manifest_for(entries)
        cases = {
            "bad-format": zip_bytes(
                entries,
                manifest={"format": "lightweight-notes-backup", **{k: v for k, v in good.items() if k != "format"}},
            ),
            "bad-version": zip_bytes(entries, manifest={**good, "version": 2}),
            "missing-files": zip_bytes(
                entries, manifest={"format": FORMAT, "version": 1}
            ),
            "size-mismatch": zip_bytes(
                entries,
                manifest={
                    **good,
                    "files": {
                        "library.json": {
                            "size": 3,
                            "sha256": good["files"]["library.json"]["sha256"],
                        }
                    },
                },
            ),
            "digest-mismatch": zip_bytes(
                entries,
                manifest={
                    **good,
                    "files": {
                        "library.json": {"size": 2, "sha256": "0" * 64}
                    },
                },
            ),
            "missing-manifest": zip_without_manifest(entries),
        }
        for label, data in cases.items():
            with self.subTest(label=label):
                self.assert_rejected(data, label)

    def test_rejects_unsafe_or_duplicate_zip_paths(self):
        for name in ("../escape", "/absolute", "a\\b", "a//b", "a/./b"):
            with self.subTest(name=name):
                entries = {name: b"x"}
                self.assert_rejected(zip_bytes(entries), "unsafe")
        self.assert_rejected(
            zip_bytes({"library.json": b"{}"}, extra=[("library.json", b"{}")]),
            "duplicate",
        )

    def test_rejects_symlink_encrypted_and_oversized_archives(self):
        entries = {"library.json": b"{}"}
        self.assert_rejected(symlink_zip(entries), "symlink")
        self.assert_rejected(encrypt_zip(zip_bytes(entries)), "encrypted")
        big_manifest = manifest_for(entries)
        big_manifest["padding"] = "x" * (4 * 1024 * 1024 + 1)
        self.assert_rejected(
            zip_bytes(entries, manifest=big_manifest), "manifest-too-large"
        )
        self.assert_rejected(
            zip_bytes({"library.json": b"\0" * (16 * 1024 * 1024)}),
            "expansion-ratio",
        )


class MissingAndVerifyTests(CatalogTest):
    def setUp(self):
        super().setUp()
        self.participant()

    def test_record_missing_is_explicit_and_can_be_completed(self):
        data = zip_bytes()
        digest = hashlib.sha256(data).hexdigest()
        args = (
            "record-missing",
            "--participant",
            "p1",
            "--book",
            "book-1",
            "--role",
            "annotation",
            "--source-name",
            "historical.dlnote",
            "--sha256",
            digest,
            "--bytes",
            str(len(data)),
            "--evidence",
            "evidence/example.json",
        )
        result = run(self.root, *args, check=0)
        self.assertIn("已登记缺原件", result.stdout)
        catalog = self.catalog()
        self.assertEqual(len(catalog["records"]), 1)
        record = catalog["records"][0]
        self.assertEqual(record["status"], "raw_missing")
        self.assertIsNone(record["payload_path"])
        self.assertEqual(record["original_name"], "historical.dlnote")
        self.assertEqual(record["evidence"], "evidence/example.json")
        self.assertEqual(self.payloads(), [])

        listed = json.loads(run(self.root, "list", "--json", check=0).stdout)
        self.assertEqual(listed["counts"]["raw_missing"], 1)
        self.assertEqual(listed["counts"]["available_payloads"], 0)

        verified = run(self.root, "verify", "--json", check=1)
        report = json.loads(verified.stdout)
        self.assertFalse(report["ok"])
        self.assertEqual(report["counts"]["raw_missing"], 1)
        self.assertEqual(report["raw_missing"][0]["record_id"], record["record_id"])
        self.assertIn("raw_missing", verified.stdout)

        run(self.root, *args, check=0)
        self.assertEqual(len(self.catalog()["records"]), 1)

        self.register(
            self.source(data, "actual-source.dlnote"),
            role="annotation",
        )
        catalog = self.catalog()
        self.assertEqual(len(catalog["records"]), 1)
        record = catalog["records"][0]
        self.assertEqual(record["status"], "container_checked")
        self.assertIsNotNone(record["payload_path"])
        self.assertEqual(record["original_name"], "historical.dlnote")
        self.assertEqual(len(self.payloads()), 1)
        final = json.loads(run(self.root, "verify", "--json", check=0).stdout)
        self.assertTrue(final["ok"])
        self.assertTrue(final["complete"])

    def test_verify_reports_tampering_without_repairing(self):
        source = self.source()
        self.register(source)
        payload = self.payloads()[0]
        original = payload.read_bytes()

        payload.write_bytes(original + b"x")
        report = json.loads(run(self.root, "verify", "--json", check=1).stdout)
        self.assertEqual(report["failures"][0]["result"], "size_mismatch")
        self.assertEqual(payload.read_bytes(), original + b"x")

        tampered = original[:-1] + bytes([original[-1] ^ 1])
        payload.write_bytes(tampered)
        report = json.loads(run(self.root, "verify", "--json", check=1).stdout)
        self.assertEqual(report["failures"][0]["result"], "digest_mismatch")
        self.assertEqual(payload.read_bytes(), tampered)

        payload.unlink()
        report = json.loads(run(self.root, "verify", "--json", check=1).stdout)
        self.assertEqual(report["failures"][0]["result"], "missing_payload")
        self.assertFalse(payload.exists())

    def test_verify_missing_catalog_is_not_all_green(self):
        empty_root = self.base / "empty"
        empty_root.mkdir()
        result = run(empty_root, "verify", "--json", check=1)
        report = json.loads(result.stdout)
        self.assertFalse(report["ok"])
        self.assertEqual(report["failures"][0]["result"], "catalog_error")
        listing = json.loads(run(empty_root, "list", "--json", check=0).stdout)
        self.assertEqual(
            listing["counts"],
            {
                "participants": 0,
                "books": 0,
                "records": 0,
                "available_payloads": 0,
                "raw_missing": 0,
            },
        )
        self.assertFalse((empty_root / "raw").exists())


class CatalogSafetyTests(CatalogTest):
    def test_corrupt_catalog_is_rejected_without_overwrite(self):
        raw = self.root / "raw"
        raw.mkdir()
        catalog = raw / "catalog.json"
        catalog.write_bytes(b"{not json")
        before = catalog.read_bytes()
        result = self.participant(check=1)
        self.assertIn("JSON", result.stderr)
        self.assertEqual(catalog.read_bytes(), before)
        self.assertEqual(run(self.root, "list", check=1).returncode, 1)
        self.assertEqual(catalog.read_bytes(), before)
        report = json.loads(run(self.root, "verify", "--json", check=1).stdout)
        self.assertFalse(report["ok"])

    def test_lock_is_fail_closed_and_not_removed(self):
        self.participant()
        raw = self.root / "raw"
        before = (raw / "catalog.json").read_bytes()
        lock = raw / ".catalog.lock"
        lock.write_text("held by test", encoding="utf-8")
        result = self.participant(pid="p2", name="Synthetic Two", check=1)
        self.assertIn("另一个进程", result.stderr)
        self.assertTrue(lock.exists())
        self.assertEqual((raw / "catalog.json").read_bytes(), before)

    def test_destination_write_failure_keeps_old_catalog(self):
        self.participant()
        self.register(self.source(zip_bytes({"library.json": b'{"v": 1}'}), "v1.dlnote"))
        raw = self.root / "raw"
        before = (raw / "catalog.json").read_bytes()
        second = zip_bytes({"library.json": b'{"v": 2}'})
        digest = hashlib.sha256(second).hexdigest()
        conflict = (
            raw
            / "participants"
            / "p1"
            / "books"
            / "book-1"
            / "body"
            / f"{digest}.dlnote"
        )
        conflict.parent.mkdir(parents=True, exist_ok=True)
        conflict.mkdir()

        result = self.register(self.source(second, "v2.dlnote"), check=1)
        self.assertIn("写入管理副本失败", result.stderr)
        self.assertEqual((raw / "catalog.json").read_bytes(), before)
        self.assertTrue(conflict.is_dir())
        self.assertEqual(len(self.catalog()["records"]), 1)

    def test_source_and_root_links_are_rejected(self):
        self.participant()
        source = self.source()
        link = self.base / "linked-source.dlnote"
        try:
            os.symlink(source, link)
        except OSError as error:
            self.skipTest(f"symlink unavailable: {error}")
        result = self.register(link, check=1)
        self.assertIn("符号链接", result.stderr)

        linked_root = self.base / "linked-root"
        os.symlink(self.root, linked_root, target_is_directory=True)
        result = run(
            linked_root,
            "participant",
            "--id",
            "p2",
            "--name",
            "Synthetic Two",
            check=1,
        )
        self.assertIn("符号链接", result.stderr)
        self.assertNotIn("p2", self.catalog()["participants"])

    def test_record_missing_rejects_cross_scope_digest(self):
        self.participant()
        self.participant(pid="p2", name="Synthetic Two")
        data = zip_bytes()
        digest = hashlib.sha256(data).hexdigest()
        self.register(self.source(data))
        result = run(
            self.root,
            "record-missing",
            "--participant",
            "p2",
            "--book",
            "book-1",
            "--role",
            "body",
            "--source-name",
            "historical.dlnote",
            "--sha256",
            digest,
            "--bytes",
            str(len(data)),
            "--evidence",
            "evidence/example.json",
            check=1,
        )
        self.assertIn("拒绝", result.stderr)
        self.assertEqual(len(self.catalog()["records"]), 1)


class ListTests(CatalogTest):
    def test_counts_authors_books_versions_and_missing_without_names(self):
        self.participant("p1", "Synthetic One")
        self.participant("p2", "Synthetic Two")
        for marker, pid, book, role in (
            (1, "p1", "book-1", "body"),
            (2, "p1", "book-1", "annotation"),
            (3, "p2", "book-1", "body"),
            (4, "p1", "book-1", "annotation"),
        ):
            data = zip_bytes({"library.json": json.dumps({"v": marker}).encode()})
            self.register(
                self.source(data, f"s{marker}.dlnote"),
                participant=pid,
                book=book,
                role=role,
            )
        missing = b"not-present"
        run(
            self.root,
            "record-missing",
            "--participant",
            "p2",
            "--book",
            "book-1",
            "--role",
            "annotation",
            "--source-name",
            "missing.dlnote",
            "--sha256",
            hashlib.sha256(missing).hexdigest(),
            "--bytes",
            str(len(missing)),
            "--evidence",
            "evidence/example.json",
            check=0,
        )
        result = run(self.root, "list", "--json", check=0)
        data = json.loads(result.stdout)
        self.assertEqual(
            data["counts"],
            {
                "participants": 2,
                "books": 2,
                "records": 5,
                "available_payloads": 4,
                "raw_missing": 1,
            },
        )
        self.assertNotIn("Synthetic One", result.stdout)
        self.assertNotIn("Synthetic Two", result.stdout)
        self.assertNotIn("name", data["participants"][0])
        human = run(self.root, "list", check=0)
        self.assertIn("raw_missing：1", human.stdout)
        self.assertNotIn("Synthetic One", human.stdout)


class SafetyRegressionTests(CatalogTest):
    def setUp(self):
        super().setUp()
        self.participant()
        spec = importlib.util.spec_from_file_location("synthetic_catalog", CATALOG)
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)

    def direct_register(self, source, protocol=None):
        return self.module.main([
            "--root", str(self.root), "register", "--participant", "p1",
            "--book", "book-1", "--role", "body", "--source", str(source),
            *([] if protocol is None else ["--protocol", protocol]),
        ])

    def test_forged_deflate_length_is_bounded_for_payload_and_manifest(self):
        for member in ("library.json", "manifest.json"):
            with self.subTest(member=member):
                entries = {"library.json": b"{}"}
                manifest = manifest_for(entries)
                buffer = io.BytesIO()
                with zipfile.ZipFile(buffer, "w", zipfile.ZIP_DEFLATED) as archive:
                    archive.writestr("manifest.json", b"{}" + b"x" * 101711872 if member == "manifest.json" else json.dumps(manifest).encode())
                    archive.writestr("library.json", b"{}" + b"x" * 101711872 if member == "library.json" else b"{}")
                data = bytearray(buffer.getvalue())
                with zipfile.ZipFile(io.BytesIO(data)) as archive:
                    info = archive.getinfo(member)
                struct.pack_into("<I", data, info.header_offset + 14, zlib.crc32(b"{}"))
                struct.pack_into("<I", data, info.header_offset + 22, 2)
                position = data.find(b"PK\x01\x02")
                while position >= 0:
                    name_length = struct.unpack_from("<H", data, position + 28)[0]
                    if data[position + 46:position + 46 + name_length] == member.encode():
                        struct.pack_into("<I", data, position + 16, zlib.crc32(b"{}"))
                        struct.pack_into("<I", data, position + 24, 2)
                        break
                    position = data.find(b"PK\x01\x02", position + 4)
                source = self.source(bytes(data))
                before = source.read_bytes()
                self.register(source, check=1)
                self.assertEqual(source.read_bytes(), before)
                self.assertEqual(self.payloads(), [])

    def test_nul_in_original_zip_name_rejected(self):
        data = zip_bytes({"library.jsonXsuffix": b"{}"})
        data = data.replace(b"library.jsonXsuffix", b"library.json\0suffix")
        source = self.source(data)
        self.register(source, check=1)
        self.assertEqual(source.read_bytes(), data)
        self.assertEqual(self.payloads(), [])

    def test_duplicate_corruption_rejected_without_overwrite(self):
        source = self.source()
        self.register(source)
        payload = self.payloads()[0]
        old_catalog = (self.root / "raw/catalog.json").read_bytes()
        for changed in (b"broken", bytes([source.read_bytes()[0] ^ 1]) + source.read_bytes()[1:]):
            payload.write_bytes(changed)
            self.register(source, check=1)
            self.assertEqual(payload.read_bytes(), changed)
            self.assertEqual((self.root / "raw/catalog.json").read_bytes(), old_catalog)

    def test_protocol_fill_conflict_and_precise_idempotency(self):
        source = self.source()
        self.register(source)
        self.register(source, protocol="v1")
        self.assertEqual(self.catalog()["records"][0]["annotation_protocol"], "v1")
        with mock.patch.object(self.module, "_write_catalog", side_effect=AssertionError("unexpected write")):
            self.assertEqual(self.direct_register(source, "v1"), 0)
            self.assertEqual(self.direct_register(source), 0)
        old = (self.root / "raw/catalog.json").read_bytes()
        self.register(source, protocol="v2", check=1)
        self.assertEqual((self.root / "raw/catalog.json").read_bytes(), old)

    def missing_record(self, source):
        data = source.read_bytes()
        run(self.root, "record-missing", "--participant", "p1", "--book", "book-1",
            "--role", "body", "--source-name", "historical.dlnote", "--sha256",
            hashlib.sha256(data).hexdigest(), "--bytes", str(len(data)),
            "--evidence", "evidence/synthetic.json")

    def test_missing_completion_fills_protocol_and_rejects_conflict(self):
        source = self.source()
        self.missing_record(source)
        catalog = self.catalog()
        catalog["records"][0]["annotation_protocol"] = "v1"
        path = self.root / "raw/catalog.json"
        path.write_text(json.dumps(catalog), encoding="utf-8")
        before = path.read_bytes()
        self.register(source, protocol="v2", check=1)
        self.assertEqual(path.read_bytes(), before)
        self.assertEqual(self.payloads(), [])
        catalog["records"][0]["annotation_protocol"] = None
        path.write_text(json.dumps(catalog), encoding="utf-8")
        self.register(source, protocol="v2")
        self.assertEqual(self.catalog()["records"][0]["annotation_protocol"], "v2")
        self.assertEqual(self.catalog()["records"][0]["status"], "container_checked")

    def test_failed_publish_rolls_back_only_new_payload(self):
        source = self.source()
        original = source.read_bytes()
        for missing in (False, True):
            with self.subTest(missing=missing):
                if missing:
                    self.missing_record(source)
                path = self.root / "raw/catalog.json"
                before = path.read_bytes()
                with mock.patch.object(self.module.os, "replace", side_effect=OSError("synthetic replace failure")):
                    self.assertEqual(self.direct_register(source, "v1"), 1)
                self.assertEqual(path.read_bytes(), before)
                self.assertEqual(self.payloads(), [])
                self.assertEqual(source.read_bytes(), original)
        # A matching pre-existing copy is never owned by this registration.
        digest = hashlib.sha256(original).hexdigest()
        dest = self.root / "raw" / self.module._payload_rel("p1", "book-1", "body", digest)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(original)
        with mock.patch.object(self.module.os, "replace", side_effect=OSError("synthetic replace failure")):
            self.assertEqual(self.direct_register(source), 1)
        self.assertEqual(dest.read_bytes(), original)

    def test_failed_publish_preserves_changed_payload_and_reports_cleanup(self):
        source = self.source()
        def fail_replace(*args):
            self.payloads()[0].write_bytes(b"changed by synthetic peer")
            raise OSError("synthetic replace failure")
        with mock.patch.object(self.module.os, "replace", side_effect=fail_replace), mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            self.assertEqual(self.direct_register(source), 1)
        self.assertIn("回滚失败", stderr.getvalue())
        self.assertEqual(self.payloads()[0].read_bytes(), b"changed by synthetic peer")
        self.assertEqual(self.catalog()["records"], [])

    def test_stored_and_deflated_v1_pass(self):
        for compression in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
            buffer = io.BytesIO()
            entries = {"library.json": b"{}"}
            with zipfile.ZipFile(buffer, "w", compression) as archive:
                archive.writestr("manifest.json", json.dumps(manifest_for(entries)).encode())
                archive.writestr("library.json", b"{}")
            self.assertEqual(self.module._validate_container(buffer.getvalue()), 1)


if __name__ == "__main__":
    unittest.main()
