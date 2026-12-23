#!/usr/bin/env python3
"""Check the actual iOS package inventory and optionally compare upgrade signing identity on macOS."""

from __future__ import annotations

import argparse
import json
import plistlib
import shutil
import stat
import subprocess
import sys
from pathlib import Path, PurePosixPath
from tempfile import TemporaryDirectory
from xml.parsers.expat import ExpatError
from zipfile import BadZipFile, ZipFile


WEB_TEXT_FONTS = frozenset({
    "notosanssc-regular.ttf",
    "notoserifsc-regular.ttf",
    "notosansmono-regular.ttf",
    "ofl-notoserifsc.txt",
    "ofl-notosansmono.txt",
})
FONT_SUFFIXES = frozenset({".ttf", ".otf", ".ttc", ".woff", ".woff2"})


def _app_root(archive: ZipFile) -> str:
    metadata = [entry.filename for entry in archive.infolist()
                if entry.filename.startswith("Payload/")
                and entry.filename.count("/") == 2
                and entry.filename.endswith(".app/Info.plist")]
    if len(metadata) != 1:
        raise ValueError("IPA must contain exactly one top-level app Info.plist")
    return metadata[0].removesuffix("Info.plist")


def inspect_ipa(path: Path) -> dict:
    with ZipFile(path) as archive:
        names = set(archive.namelist())
        root = _app_root(archive)
        info = plistlib.loads(archive.read(root + "Info.plist"))
        assets = [
            item for item in archive.infolist()
            if item.filename.startswith(root) and "/flutter_assets/" in item.filename
            and not item.is_dir()
        ]
        if not assets:
            raise ValueError("No Flutter assets in the app bundle")
        web_fonts = []
        fonts = []
        for item in assets:
            name = item.filename.split("/flutter_assets/", 1)[1]
            file = Path(name)
            if file.name.lower() in WEB_TEXT_FONTS or name.lower() == "assets/fonts/ofl.txt":
                web_fonts.append(name)
            if file.suffix.lower() in FONT_SUFFIXES:
                fonts.append({"name": name, "bytes": item.file_size})
        return {
            "bundle_id": info["CFBundleIdentifier"],
            "version": info["CFBundleShortVersionString"],
            "build": str(info["CFBundleVersion"]),
            "minimum_os": info.get("MinimumOSVersion"),
            "ipa_bytes": path.stat().st_size,
            "flutter_assets": len(assets),
            "bundled_fonts": sorted(fonts, key=lambda item: item["name"]),
            "unexpected_web_text_font_assets": sorted(web_fonts),
            # This checks the archive layout only, not signing validity or identity.
            "signature_resources_present": root + "_CodeSignature/CodeResources" in names,
        }


def _run_apple_tool(arguments: list[str], failure: str) -> bytes:
    # Do not print signing tool output: it can contain local paths and IDs.
    try:
        result = subprocess.run(arguments, capture_output=True, check=True, timeout=90)
    except (OSError, subprocess.SubprocessError) as error:
        raise ValueError(failure) from error
    return result.stdout


def _signed_identity(path: Path, bundle_id: str, label: str) -> tuple[str, str]:
    with TemporaryDirectory(prefix="dongrannote-signature-") as directory, ZipFile(path) as archive:
        root = _app_root(archive)
        names: set[str] = set()
        for entry in archive.infolist():
            if not entry.filename.startswith(root):
                continue
            raw = entry.filename.rstrip('/')
            path_parts = PurePosixPath(raw)
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if (not raw or raw != path_parts.as_posix() or path_parts.is_absolute()
                    or '..' in path_parts.parts or '\\' in raw or ':' in raw
                    or kind not in (0, stat.S_IFDIR, stat.S_IFREG)
                    or raw.casefold() in names):
                raise ValueError(f"{label} IPA contains an unsafe or ambiguous ZIP entry")
            names.add(raw.casefold())
            target = Path(directory).joinpath(*path_parts.parts)
            if entry.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(entry) as source, target.open('xb') as extracted:
                    shutil.copyfileobj(source, extracted)
                if attributes := (entry.external_attr >> 16) & 0o777:
                    target.chmod(attributes)
        app = str(Path(directory) / root)
        _run_apple_tool(["/usr/bin/codesign", "--verify", "--deep", "--strict", app],
                        f"{label} app signature did not verify")
        payload = _run_apple_tool(
            ["/usr/bin/codesign", "--display", "--entitlements", "-", "--xml", app],
            f"{label} app signature entitlements could not be read",
        )
        try:
            entitlements = plistlib.loads(payload)
            app_id = entitlements["application-identifier"]
            team = entitlements["com.apple.developer.team-identifier"]
        except (KeyError, TypeError, ValueError, plistlib.InvalidFileException, ExpatError) as error:
            raise ValueError(f"{label} app lacks identified iOS signing entitlements") from error
        prefix, separator, suffix = app_id.partition('.') if isinstance(app_id, str) else ('', '', '')
        if not prefix or not separator or suffix != bundle_id or not isinstance(team, str) or not team:
            raise ValueError(f"{label} signing entitlements do not identify the app's Bundle ID and Team")
        return app_id, team


def check_upgrade(path: Path, report: dict, previous: Path) -> list[str]:
    before = inspect_ipa(previous)
    failures = []
    if before["bundle_id"] != report["bundle_id"]:
        failures.append("Candidate and previous IPA Bundle IDs do not match")
    old_build, new_build = before["build"], report["build"]
    if not (old_build.isdecimal() and new_build.isdecimal() and int(new_build) > int(old_build)):
        failures.append("Candidate build number must be greater than the previous signed IPA build")
    if not before["signature_resources_present"]:
        failures.append("Previous IPA has no signature resources; use the actual installed release's signed IPA")
    if not report["signature_resources_present"]:
        failures.append("Candidate IPA has no signature resources; export the signed IPA first")
    if failures:
        return failures
    if sys.platform != "darwin":
        return ["Comparing signed upgrade identity requires macOS codesign"]
    old_id, old_team = _signed_identity(previous, before["bundle_id"], "Previous")
    new_id, new_team = _signed_identity(path, report["bundle_id"], "Candidate")
    if new_id != old_id:
        failures.append("Signed application-identifier does not match the previous release")
    if new_team != old_team:
        failures.append("Signed Team does not match the previous release")
    return failures


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--bundle-id", default="com.donglan.dongrannote")
    parser.add_argument("--newer-than", type=int, help="Existing installed Flutter build number.")
    parser.add_argument("--previous-signed-ipa", type=Path,
                        help="On macOS, verify and compare with the exact previously installed signed IPA.")
    args = parser.parse_args()
    report = {"scope": "inventory" if args.previous_signed_ipa is None else "signed_upgrade_identity"}
    failures = []
    try:
        report.update(inspect_ipa(args.ipa))
        if report["bundle_id"] != args.bundle_id:
            failures.append(f"Unexpected bundle ID; expected {args.bundle_id}")
        if args.newer_than is not None and (
            not report["build"].isdecimal() or int(report["build"]) <= args.newer_than
        ):
            failures.append(f"App build must be greater than {args.newer_than}")
        if report["unexpected_web_text_font_assets"]:
            failures.append("Found Web-only text font assets")
        if not failures and args.previous_signed_ipa is not None:
            failures.extend(check_upgrade(args.ipa, report, args.previous_signed_ipa))
    except (BadZipFile, OSError, KeyError, TypeError, plistlib.InvalidFileException, ExpatError):
        failures.append("Cannot read an IPA or its app metadata")
    except ValueError as error:
        failures.append(str(error))
    report["passed"] = not failures
    report["failures"] = failures
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
