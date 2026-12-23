#!/usr/bin/env python3
"""Bind a Web release to its app sources and dependency lockfile."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path


def create_provenance(root: Path, platform: str = "web") -> dict:
    if platform not in ("web", "windows"):
        raise ValueError(f"Unsupported build platform: {platform}")
    def regular_file(path: Path) -> bool:
        if path.is_symlink() or getattr(path, "is_junction", lambda: False)():
            raise ValueError(f"Source provenance cannot verify a symbolic link: {path}")
        return path.is_file()

    def walk(directory: Path):
        if regular_file(directory):
            raise ValueError(f"Source directory is not a directory: {directory}")
        for path in directory.iterdir():
            if regular_file(path):
                yield path
            elif path.is_dir():
                yield from walk(path)
            else:
                raise ValueError(f"Unsupported source provenance entry: {path}")

    inputs = [root / "pubspec.yaml", root / "pubspec.lock"]
    for directory in ["lib", "assets", "web" if platform == "web" else "windows/runner"]:
        inputs.extend(walk(root / directory))
    local_packages = root / "third_party"
    if local_packages.exists() or local_packages.is_symlink():
        inputs.extend(walk(local_packages))
    if platform == "web":
        inputs.extend(path for path in (root / "tool").glob("build_web.*") if regular_file(path))
        inputs.append(root / "tool/offline_cache.py")
    else:
        inputs.extend(root / name for name in [
            "windows/CMakeLists.txt", "windows/flutter/CMakeLists.txt", "tool/build_windows.ps1",
        ])
    inputs.extend(root / "tool" / name for name in ["web_provenance.py", "project_environment.ps1"])
    for path in inputs:
        if not regular_file(path):
            raise ValueError(f"Source input is not a regular file: {path}")
    hashes = {
        path.relative_to(root).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in sorted(inputs)
    }
    canonical = json.dumps(hashes, sort_keys=True, separators=(",", ":")).encode()
    version = next(
        line.split(":", 1)[1].strip()
        for line in (root / "pubspec.yaml").read_text().splitlines()
        if line.startswith("version:")
    )
    return {
        "schema_version": 1,
        "application_version": version,
        "source_sha256": hashlib.sha256(canonical).hexdigest(),
        "inputs": hashes,
    }


def verify_provenance(root: Path, expected: dict, platform: str = "web") -> dict:
    actual = create_provenance(root, platform)
    if actual['inputs'].keys() != expected.get('inputs', {}).keys():
        raise ValueError('Source input set differs; rebuild before packaging.')
    if actual != expected:
        raise ValueError('Source content changed; rebuild before packaging.')
    return actual


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("web_directory", type=Path, nargs="?")
    parser.add_argument("--snapshot", type=Path)
    parser.add_argument("--check-before", type=Path)
    parser.add_argument("--platform", choices=["web", "windows"], default="web")
    args = parser.parse_args()
    if (args.web_directory is None) == (args.snapshot is None):
        parser.error("Choose a Web directory or --snapshot output file.")
    root = Path(__file__).resolve().parents[1]
    result = (verify_provenance(root, json.loads(args.check_before.read_text(encoding='utf-8')), args.platform)
              if args.check_before else create_provenance(root, args.platform))
    target = args.snapshot or args.web_directory / "build-provenance.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(
        json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(json.dumps({"application_version": result["application_version"],
                      "source_sha256": result["source_sha256"]}))


if __name__ == "__main__":
    main()
