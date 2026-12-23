#!/usr/bin/env python3
"""Package a clean Git checkout, its history, and an already verified Web build."""

from __future__ import annotations

import argparse
import hashlib
import json
import lzma
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tarfile
import tempfile
import zipfile

from web_provenance import create_provenance


def run(*args: str, cwd: Path) -> str:
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def safe_link(path: Path, target: str, root: Path) -> None:
    if Path(target).is_absolute() or not (path.parent / target).resolve().is_relative_to(root):
        raise SystemExit(f"Archive symbolic link escapes the delivery: {path.name}")


def write_archive(staging: Path, output: Path, archive_format: str) -> None:
    paths = sorted(staging.rglob("*"))
    for path in paths:
        if path.is_symlink():
            safe_link(path, os.readlink(path), staging)
    if archive_format == "tar.xz":
        with tarfile.open(output, "w:xz", preset=9, format=tarfile.PAX_FORMAT) as archive:
            for path in paths:
                archive.add(path, arcname=path.relative_to(staging).as_posix(), recursive=False)
        return
    with zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for path in paths:
            name = path.relative_to(staging).as_posix()
            if path.is_symlink():
                # ZipFile.write follows symlinks, which can silently replace
                # a tracked link with a regular file (or disclose its target).
                info = zipfile.ZipInfo(name)
                info.create_system = 3
                info.external_attr = (stat.S_IFLNK | 0o777) << 16
                archive.writestr(info, os.readlink(path).encode("utf-8"),
                                 compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
            else:
                # Include empty Git directories such as refs/ after pack-refs.
                archive.write(path, name)


def extract_source_for_verification(archive_path: Path, destination: Path,
                                    archive_format: str) -> int:
    destination.mkdir()
    if archive_format == "tar.xz":
        # Read the complete XZ stream, including its integrity footer. A tar
        # reader may otherwise stop at its own end marker before that footer.
        with lzma.open(archive_path, "rb") as stream:
            while stream.read(1024 * 1024):
                pass
        with tarfile.open(archive_path, "r:xz") as archive:
            entries = archive.getmembers()
            archive.extractall(destination, members=[
                member for member in entries if member.name.startswith("source/")
            ], filter="data")
        return len(entries)
    with zipfile.ZipFile(archive_path) as archive:
        failed = archive.testzip()
        if failed:
            raise SystemExit(f"Archive CRC failed: {failed}")
        entries = archive.infolist()
        for info in entries:
            if not info.filename.startswith("source/"):
                continue
            target = destination / info.filename
            if not target.resolve().is_relative_to(destination):
                raise SystemExit(f"Unsafe archive path: {info.filename}")
            mode = info.external_attr >> 16
            if info.is_dir():
                target.mkdir(parents=True, exist_ok=True)
            elif stat.S_ISLNK(mode):
                link = archive.read(info).decode("utf-8")
                safe_link(target, link, destination)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.symlink_to(link)
            else:
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(info) as source, target.open("wb") as output:
                    shutil.copyfileobj(source, output)
            # Python's ZIP extractor does not restore stored POSIX modes.
            if not stat.S_ISLNK(mode) and mode & 0o777:
                target.chmod(mode & 0o777)
    return len(entries)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path,
                        help="Delivery .tar.xz (LZMA2 preset 9) or .zip (Deflate 9).")
    parser.add_argument("--web", type=Path, default=Path("build/web"))
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    output = args.output.resolve()
    web = args.web.resolve()
    if output.name.endswith(".tar.xz"):
        archive_format, compression = "tar.xz", "LZMA2 preset 9"
    elif output.suffix == ".zip":
        archive_format, compression = "zip", "Deflate 9"
    else:
        raise SystemExit("Source delivery output must end with .tar.xz or .zip.")
    if output.is_relative_to(web):
        raise SystemExit("Delivery output must not be inside the Web build.")
    if run("git", "status", "--porcelain", cwd=root):
        raise SystemExit("Commit all intended source and evidence before packaging.")
    if run("git", "rev-parse", "--is-shallow-repository", cwd=root) == "true":
        raise SystemExit("Fetch full Git history before creating a source delivery.")
    commit = run("git", "rev-parse", "HEAD", cwd=root)
    version = next(
        line.split(":", 1)[1].strip()
        for line in (root / "pubspec.yaml").read_text().splitlines()
        if line.startswith("version:")
    )
    web_version = json.loads((web / "version.json").read_text())
    semantic, build_number = (version.split("+", 1) + ["0"])[:2]
    if (web_version["version"] != semantic or
            web_version["build_number"] != build_number):
        raise SystemExit("The Web build version does not match source.")
    provenance = json.loads((web / "build-provenance.json").read_text())
    if provenance != create_provenance(root):
        raise SystemExit("The Web release was built from different source inputs.")
    offline = json.loads((web / "offline-manifest.json").read_text())
    for name, digest in offline["sha256"].items():
        path = web / name
        if not path.resolve().is_relative_to(web):
            raise SystemExit("Unsafe Web manifest path")
        if sha256(path) != digest:
            raise SystemExit(f"Web manifest hash mismatch: {name}")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="dongran-note-package-", dir=output.parent) as temp:
        temporary = Path(temp)
        staging = temporary / "payload"
        staging.mkdir()
        candidate = temporary / output.name
        source = staging / "source"
        source.mkdir()
        # A mirror preserves non-current branches and notes as well as tags.
        # Remove only remote configuration, never its mirrored refs.
        run("git", "clone", "--quiet", "--mirror", "--no-hardlinks",
            str(root), str(source / ".git"), cwd=root)
        run("git", "config", "--remove-section", "remote.origin", cwd=source)
        run("git", "config", "core.bare", "false", cwd=source)
        run("git", "config", "core.logallrefupdates", "true", cwd=source)
        run("git", "reset", "--hard", "HEAD", cwd=source)
        original_refs = run("git", "for-each-ref", "--format=%(refname) %(objectname)", cwd=root)
        copied_refs = run("git", "for-each-ref", "--format=%(refname) %(objectname)", cwd=source)
        if original_refs != copied_refs:
            raise SystemExit("The delivery does not preserve every source Git ref.")
        run("git", "fsck", "--full", cwd=source)
        if run("git", "rev-parse", "HEAD", cwd=source) != commit:
            raise SystemExit("Cloned history does not match the intended commit.")
        bundle = staging / "dongran-note-history.bundle"
        run("git", "bundle", "create", str(bundle), "--all", cwd=source)
        run("git", "bundle", "verify", str(bundle), cwd=source)
        public = staging / "web_release"
        for name in [*offline["sha256"], "offline-manifest.json", "app_offline.js"]:
            if not (web / name).resolve().is_relative_to(web):
                raise SystemExit(f"Unsafe Web release path: {name}")
            target = public / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(web / name, target)
        tags = run("git", "tag", "--points-at", commit, cwd=source).splitlines()
        metadata = {
            "application": "冬冉Note",
            "version": version,
            "source_commit": commit,
            "tags": tags,
            "git_history_included": True,
            "git_remote_included": False,
            "archive_format": archive_format,
            "compression": compression,
            "web_offline_version": offline["version"],
            "web_source_sha256": provenance["source_sha256"],
            "web_static_files": offline["file_count"],
            "instructions": "See README_DELIVERY.txt and source/README.md",
        }
        (staging / "DELIVERY_MANIFEST.json").write_text(
            json.dumps(metadata, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        (staging / "README_DELIVERY.txt").write_text(
            f"""冬冉Note {version} — 含完整版本历史的源码包

source/ 是可直接继续开发的 Git 仓库，包含 .git 和已提交测试/文档。
当前提交：{commit}
解压时保留隐藏目录；在 source/ 执行 git log --oneline --decorate 查看历史。
没有绑定远程仓库，你可以自行执行 git remote add origin <你的仓库地址>。

dongran-note-history.bundle 是独立的完整历史备份。如果解压工具遗漏 .git：
  git clone dongran-note-history.bundle source-restored
普通克隆会将其他分支放在 origin/ 下。精确保留 notes/custom refs 时使用：
  git clone --mirror dongran-note-history.bundle source-restored/.git
  git -C source-restored config --remove-section remote.origin
  git -C source-restored config core.bare false
  git -C source-restored reset --hard HEAD
以上两种恢复方式任选其一，并使用尚不存在的目标目录。

web_release/ 是随附的 Web 发布包。必须用 HTTP(S) 服务打开：
  cd web_release
  python3 -m http.server 8080
然后打开 http://localhost:8080 。直接双击 index.html 无法运行。

Windows、Android 的安装说明和平台能力见 source/docs/PLATFORMS.md。
iOS 原生安装需要 macOS/Xcode 和你自己的 Apple 签名配置。
查看 source/README.md、source/docs/README.md 和 source/docs/BUILDING.md。
开发 SDK、依赖缓存、账号令牌、签名私钥和个人笔记不包含在此包。
""",
            encoding="utf-8",
        )
        write_archive(staging, candidate, archive_format)
        verification = temporary / "extracted"
        entries = extract_source_for_verification(candidate, verification, archive_format)
        extracted = verification / "source"
        run("git", "fsck", "--full", cwd=extracted)
        if (run("git", "status", "--porcelain", cwd=extracted) or
                run("git", "for-each-ref", "--format=%(refname) %(objectname)",
                    cwd=extracted) != original_refs):
            raise SystemExit("Extracted archive does not restore a clean, complete Git repository.")
        # Only publish after the archive has passed extraction and Git checks.
        # A failed attempt leaves any previous valid delivery untouched.
        candidate.replace(output)
    result = {
        **metadata,
        "archive": str(output),
        "bytes": output.stat().st_size,
        "entries": entries,
        "sha256": sha256(output),
    }
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
