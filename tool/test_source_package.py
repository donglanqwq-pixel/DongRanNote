#!/usr/bin/env python3
"""Exercise the real source packager in an isolated Git fixture, without Flutter.

Usage:
  python3 tool/test_source_package.py --temp-root /path/to/workspace/temp

The caller must choose a temporary workspace; this script never defaults to
system /tmp. Fixtures and report.json are retained there for inspection. The
application repository is only read. The fixture includes an unmerged branch,
annotated/lightweight tags, Git notes, a custom ref, and an executable file.
"""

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
import sys
import tarfile
import tempfile
import zipfile


TOOLS = (
    "package_source.py",
    "web_provenance.py",
    "project_environment.ps1",
    "offline_cache.py",
    "build_web.sh",
)


class PackageRegression:
    def __init__(self, project: Path, workspace: Path) -> None:
        self.project = project
        self.workspace = workspace
        self.repo = workspace / "original"
        self.repo.mkdir()
        self.checks: list[dict] = []

    def command(
        self, args: list, *, cwd: Path | None = None, okay: bool = True
    ) -> subprocess.CompletedProcess:
        result = subprocess.run(
            [str(arg) for arg in args],
            cwd=cwd or self.repo,
            text=True,
            capture_output=True,
            check=False,
        )
        if okay and result.returncode:
            raise RuntimeError(
                f"Command failed: {args!r}\n{result.stdout}\n{result.stderr}"
            )
        return result

    def git(self, *args: str | Path, cwd: Path | None = None) -> str:
        return self.command(
            [
                "git",
                "-c", "user.name=Package Audit",
                "-c", "user.email=audit@example.invalid",
                "-c", "commit.gpgsign=false",
                "-c", "tag.gpgsign=false",
                *args,
            ],
            cwd=cwd,
        ).stdout.strip()

    def check(self, label: str, condition: bool, detail: object = None) -> None:
        if not condition:
            raise AssertionError(f"{label}: {detail}")
        item = {"check": label, "passed": True}
        if detail is not None:
            item["detail"] = detail
        self.checks.append(item)

    def refs(self, repo: Path) -> str:
        return self.git(
            "for-each-ref", "--format=%(refname) %(objectname)", cwd=repo
        )

    def run_tool(self, name: str, *args: str | Path, okay: bool = True):
        return self.command([sys.executable, f"tool/{name}", *args], okay=okay)

    def restore_mirror(self, bundle: Path, target: Path) -> Path:
        # A normal clone maps other branches under origin and does not fetch
        # notes/custom refs. Mirror conversion restores the exact ref names.
        target.mkdir()
        self.git(
            "clone", "--quiet", "--mirror", "--no-hardlinks",
            bundle, target / ".git", cwd=self.workspace,
        )
        self.git("config", "--remove-section", "remote.origin", cwd=target)
        self.git("config", "core.bare", "false", cwd=target)
        self.git("config", "core.logallrefupdates", "true", cwd=target)
        self.git("reset", "--hard", "HEAD", cwd=target)
        return target

    def run(self) -> dict:
        repo = self.repo
        for directory in ("lib", "assets", "web", "tool", "docs"):
            (repo / directory).mkdir()
        for name in TOOLS:
            shutil.copy2(self.project / "tool" / name, repo / "tool" / name)
        (repo / "pubspec.yaml").write_text("name: toy_notes\nversion: 0.3.0+3\n")
        (repo / "pubspec.lock").write_text("# Dependency fixture\n")
        (repo / "lib/main.dart").write_text("void main() {}\n")
        (repo / "assets/toy.txt").write_text("fixture\n")
        (repo / "web/index.html").write_text(
            "<!doctype html><title>Toy audit</title>\n"
        )
        (repo / "README.md").write_text("Original base.\n")
        (repo / ".gitignore").write_text("build/\n__pycache__/\n.env\n.cache/\n")
        (repo / ".env").write_text("SAMPLE_MUST_NOT_LEAK=fixture-only\n")
        (repo / ".cache").mkdir()
        (repo / ".cache/ignored-sdk-cache").write_text("never ship caches\n")
        (repo / "docs/RELEASE_0.3.md").write_text("Fixture validation scope.\n")
        (repo / "docs/readme-link.md").symlink_to("../README.md")
        (repo / "tool/toy.sh").write_text("#!/bin/sh\nexit 0\n")
        (repo / "tool/toy.sh").chmod(0o755)
        self.git("init", "--quiet", "--initial-branch=main")
        self.git("remote", "add", "origin",
                 "https://account:SAMPLE_MUST_NOT_LEAK@example.invalid/toy.git")
        self.git("config", "http.https://example.invalid/.extraheader",
                 "Authorization: SAMPLE_MUST_NOT_LEAK")
        self.git("add", ".")
        self.git("commit", "--quiet", "-m", "base")
        base = self.git("rev-parse", "HEAD")
        self.git("tag", "-a", "v0.1.0", "-m", "annotated base tag")
        self.git("switch", "--quiet", "-c", "feature/unmerged")
        (repo / "feature.txt").write_text("Unmerged work must survive.\n")
        self.git("add", "feature.txt")
        self.git("commit", "--quiet", "-m", "unmerged branch")
        feature = self.git("rev-parse", "HEAD")
        self.git("switch", "--quiet", "main")
        (repo / "README.md").write_text("Main advances independently.\n")
        self.git("add", "README.md")
        self.git("commit", "--quiet", "-m", "main advances")
        head = self.git("rev-parse", "HEAD")
        self.git("tag", "v0.3.0")
        self.git("notes", "add", "-m", "Retain Git notes", head)
        self.git("update-ref", "refs/audit/custom", feature)
        expected = self.refs(repo)
        self.check(
            "independent main and unmerged branch",
            self.git("merge-base", "main", "feature/unmerged") == base
            and head != feature,
        )
        self.check("fixture starts clean", self.git("status", "--porcelain") == "")

        web = repo / "build/web"
        web.mkdir(parents=True)
        (web / "index.html").write_text("<!doctype html><title>Built toy</title>\n")
        (web / "main.dart.js").write_text('console.log("built fixture");\n')
        (web / "version.json").write_text(json.dumps({
            "app_name": "toy_notes", "version": "0.3.0",
            "build_number": "3", "package_name": "toy_notes",
        }))
        snapshot = repo / "build/before.json"
        self.run_tool("web_provenance.py", "--snapshot", snapshot)
        self.run_tool("web_provenance.py", web, "--check-before", snapshot)
        self.run_tool("offline_cache.py", web)
        archive = self.workspace / "toy-source.zip"
        result = self.run_tool("package_source.py", archive, "--web", web)
        manifest = json.loads(result.stdout)
        self.check(
            "latest production package script and its self-extraction gate pass",
            archive.is_file(),
            {"bytes": archive.stat().st_size, "commit": manifest["source_commit"]},
        )

        extracted = self.workspace / "extracted"
        with zipfile.ZipFile(archive) as zipped:
            self.check("ZIP CRC passes", zipped.testzip() is None)
            self.check(
                "required empty .git/refs directory is stored",
                "source/.git/refs/" in zipped.namelist(),
            )
            self.check(
                "executable mode is stored in ZIP",
                ((zipped.getinfo("source/tool/toy.sh").external_attr >> 16)
                 & 0o111) != 0,
            )
            zipped.extractall(extracted)
            # Python's extractor does not restore the POSIX modes stored by ZIP.
            for info in zipped.infolist():
                mode = info.external_attr >> 16
                if stat.S_ISLNK(mode):
                    link_path = extracted / info.filename
                    link_path.unlink()
                    link_path.symlink_to(zipped.read(info).decode("utf-8"))
                elif mode & 0o777:
                    (extracted / info.filename).chmod(mode & 0o777)
        source = extracted / "source"
        bundle = extracted / "dongran-note-history.bundle"
        self.check(
            "ZIP preserves a tracked symbolic link without copying its target",
            (source / "docs/readme-link.md").is_symlink()
            and os.readlink(source / "docs/readme-link.md") == "../README.md",
        )
        self.check(
            "ZIP delivery metadata and measured checksum match the archive",
            manifest["application"] == "冬冉Note"
            and manifest["version"] == "0.3.0+3"
            and manifest["archive_format"] == "zip"
            and manifest["compression"] == "Deflate 9"
            and manifest["sha256"] == hashlib.sha256(archive.read_bytes()).hexdigest(),
        )
        self.check(
            "packaged working repository preserves every ref",
            self.refs(source) == expected,
        )
        self.check(
            "packaged repository is non-bare with symbolic main HEAD",
            self.git("rev-parse", "--is-bare-repository", cwd=source) == "false"
            and self.git("symbolic-ref", "HEAD", cwd=source) == "refs/heads/main",
        )
        self.check(
            "packaged tree is clean and contains main files",
            self.git("status", "--porcelain", cwd=source) == ""
            and (source / "README.md").read_text() == "Main advances independently.\n",
        )
        self.check(
            "packaged repository has no remote configuration",
            self.git("remote", cwd=source) == "",
        )
        self.git("fsck", "--full", cwd=source)
        self.check("packaged object graph passes fsck", True)
        self.git("switch", "--quiet", "feature/unmerged", cwd=source)
        self.check(
            "unmerged branch checks out successfully",
            (source / "feature.txt").read_text() == "Unmerged work must survive.\n",
        )
        self.git("switch", "--quiet", "main", cwd=source)
        (source / "next.txt").write_text("New user commit.\n")
        self.git("add", "next.txt", cwd=source)
        self.git("commit", "--quiet", "-m", "continue development", cwd=source)
        self.check(
            "packaged repository can create a new commit",
            self.git("rev-parse", "HEAD^", cwd=source) == head,
        )
        self.check(
            "packaged development does not alter original refs",
            self.refs(repo) == expected,
        )

        listed = {
            name: oid
            for oid, name in (
                line.split(" ", 1)
                for line in self.git("bundle", "list-heads", bundle).splitlines()
            )
        }
        expected_map = dict(line.split(" ", 1) for line in expected.splitlines())
        self.check(
            "bundle contains all six original refs with exact object IDs",
            all(listed.get(name) == oid for name, oid in expected_map.items()),
            {"original_refs": list(expected_map),
             "bundle_advertised_ref_count": len(listed)},
        )
        restored = self.restore_mirror(bundle, self.workspace / "restored-mirror")
        self.check(
            "bundle mirror restore keeps exact branch tag note and custom refs",
            self.refs(restored) == expected,
        )
        self.check(
            "bundle mirror restore has a clean usable worktree",
            self.git("status", "--porcelain", cwd=restored) == ""
            and self.git("symbolic-ref", "HEAD", cwd=restored) == "refs/heads/main",
        )
        self.git("fsck", "--full", cwd=restored)
        self.check("bundle mirror restore passes fsck", True)
        normal = self.workspace / "restored-normal"
        self.git("clone", "--quiet", bundle, normal, cwd=self.workspace)
        self.check(
            "normal clone restores main and annotated tag",
            self.git("rev-parse", "HEAD", cwd=normal) == head
            and self.git("rev-parse", "v0.1.0^{commit}", cwd=normal) == base,
        )
        self.check(
            "normal clone retains unmerged branch via origin",
            self.git("rev-parse", "origin/feature/unmerged", cwd=normal) == feature,
        )
        normal_names = {
            line.split(" ", 1)[0] for line in self.refs(normal).splitlines()
        }

        xz_archive = self.workspace / "toy-source.tar.xz"
        result = self.run_tool("package_source.py", xz_archive, "--web", web)
        xz_manifest = json.loads(result.stdout)
        self.check(
            "tar.xz is a genuine XZ-compressed tar with matching metadata",
            xz_archive.read_bytes().startswith(b"\xfd7zXZ\x00")
            and xz_manifest["archive_format"] == "tar.xz"
            and xz_manifest["compression"] == "LZMA2 preset 9"
            and xz_manifest["source_commit"] == head
            and xz_manifest["bytes"] == xz_archive.stat().st_size
            and xz_manifest["sha256"] == hashlib.sha256(xz_archive.read_bytes()).hexdigest(),
        )
        with lzma.open(xz_archive, "rb") as stream:
            while stream.read(1024 * 1024):
                pass
        self.check("complete XZ stream integrity check passes", True)
        xz_extracted = self.workspace / "extracted-xz"
        with tarfile.open(xz_archive, "r:xz") as archived:
            self.check(
                "tar stores required Git directory and executable file modes",
                archived.getmember("source/.git/refs").isdir()
                and archived.getmember("source/tool/toy.sh").mode & 0o111 != 0
                and archived.getmember("source/docs/readme-link.md").issym(),
            )
            archived.extractall(xz_extracted, filter="data")
        xz_source = xz_extracted / "source"
        self.check(
            "tar extraction restores a clean worktree with executable and symlink",
            self.git("status", "--porcelain", cwd=xz_source) == ""
            and (xz_source / "tool/toy.sh").stat().st_mode & 0o111 != 0
            and (xz_source / "docs/readme-link.md").is_symlink()
            and os.readlink(xz_source / "docs/readme-link.md") == "../README.md",
        )
        self.check(
            "tar extraction preserves exact branch tag note and custom refs",
            self.refs(xz_source) == expected
            and self.git("symbolic-ref", "HEAD", cwd=xz_source) == "refs/heads/main",
        )
        self.git("fsck", "--full", cwd=xz_source)
        self.check("tar extracted Git object graph passes fsck", True)
        self.check(
            "both formats exclude local credentials and ignored dependencies",
            all(
                not (packaged / ".env").exists()
                and not (packaged / ".cache").exists()
                and "SAMPLE_MUST_NOT_LEAK" not in (packaged / ".git/config").read_text()
                and self.git("remote", cwd=packaged) == ""
                for packaged in (source, xz_source)
            ),
        )
        self.check(
            "tar delivery includes the current instructions and verified Web bytes",
            "source/docs" in (xz_extracted / "README_DELIVERY.txt").read_text()
            and (xz_source / "docs/RELEASE_0.3.md").is_file()
            and (xz_extracted / "web_release/main.dart.js").read_bytes()
                == (web / "main.dart.js").read_bytes()
            and json.loads((xz_extracted / "DELIVERY_MANIFEST.json").read_text())["application"]
                == "冬冉Note",
        )
        xz_bundle = xz_extracted / "dongran-note-history.bundle"
        xz_restored = self.restore_mirror(xz_bundle, self.workspace / "restored-xz")
        self.git("fsck", "--full", cwd=xz_restored)
        self.check(
            "tar bundle independently restores full refs and clean Git checkout",
            self.refs(xz_restored) == expected
            and self.git("status", "--porcelain", cwd=xz_restored) == "",
        )
        self.git("switch", "--quiet", "feature/unmerged", cwd=xz_source)
        self.check(
            "tar extracted unmerged branch checks out correctly",
            (xz_source / "feature.txt").read_text() == "Unmerged work must survive.\n",
        )
        self.git("switch", "--quiet", "main", cwd=xz_source)
        (xz_source / "next-xz.txt").write_text("Continue from tar delivery.\n")
        self.git("add", "next-xz.txt", cwd=xz_source)
        self.git("commit", "--quiet", "-m", "continue from tar delivery", cwd=xz_source)
        self.check(
            "tar extracted repository can create independent commits",
            self.git("rev-parse", "HEAD^", cwd=xz_source) == head
            and self.refs(repo) == expected,
        )

        unsupported = self.workspace / "unsupported.7z"
        result = self.run_tool("package_source.py", unsupported, "--web", web, okay=False)
        self.check(
            "unsupported archive extension fails without producing a mislabeled file",
            result.returncode != 0 and "must end with .tar.xz or .zip" in result.stderr
            and not unsupported.exists(),
        )
        original_archive = xz_archive.read_bytes()
        (repo / "unsafe-link").symlink_to("../../not-in-the-delivery")
        self.git("add", "unsafe-link")
        self.git("commit", "--quiet", "-m", "fixture unsafe archive link")
        result = self.run_tool("package_source.py", xz_archive, "--web", web, okay=False)
        self.check(
            "unsafe source link is rejected and an existing verified archive survives",
            result.returncode != 0 and "symbolic link escapes" in result.stderr
            and xz_archive.read_bytes() == original_archive,
        )
        self.git("reset", "--hard", head)

        shallow = self.workspace / "shallow"
        self.git(
            "clone", "--quiet", "--depth", "1", repo.as_uri(), shallow,
            cwd=self.workspace,
        )
        shutil.copytree(web, shallow / "build/web")
        result = self.command(
            [sys.executable, "tool/package_source.py", self.workspace / "shallow.zip",
             "--web", shallow / "build/web"],
            cwd=shallow, okay=False,
        )
        self.check(
            "shallow source is rejected",
            result.returncode != 0 and "Fetch full Git history" in result.stderr,
        )

        version_text = (web / "version.json").read_text()
        value = json.loads(version_text)
        value["build_number"] = "1"
        (web / "version.json").write_text(json.dumps(value))
        self.run_tool("offline_cache.py", web)
        result = self.run_tool(
            "package_source.py", self.workspace / "old-build-number.zip",
            "--web", web, okay=False,
        )
        self.check(
            "same semantic version but wrong build number is rejected",
            result.returncode != 0
            and "Web build version does not match" in result.stderr,
        )
        (web / "version.json").write_text(version_text)
        self.run_tool("offline_cache.py", web)

        (repo / "lib/main.dart").write_text(
            'void main() { print("new committed source"); }\n'
        )
        self.git("add", "lib/main.dart")
        self.git("commit", "--quiet", "-m", "source changed after build")
        result = self.run_tool(
            "package_source.py", self.workspace / "stale-provenance.zip",
            "--web", web, okay=False,
        )
        self.check(
            "same full version but stale provenance is rejected",
            result.returncode != 0 and "different source inputs" in result.stderr,
        )
        result = self.run_tool(
            "web_provenance.py", web, "--check-before", snapshot, okay=False
        )
        self.check(
            "source mutation between pre-build and post-build snapshots is rejected",
            result.returncode != 0
            and "Source inputs changed during the Web build" in result.stderr,
        )
        self.git("reset", "--hard", head)
        (web / "main.dart.js").write_text("tampered build bytes\n")
        result = self.run_tool(
            "package_source.py", self.workspace / "tampered-asset.zip",
            "--web", web, okay=False,
        )
        self.check(
            "tampered compiled asset is rejected",
            result.returncode != 0
            and "Web manifest hash mismatch: main.dart.js" in result.stderr,
        )
        return {
            "kind": "isolated real packaging script regression",
            "workspace": str(self.workspace),
            "project_modified": False,
            "flutter_started": False,
            "checks_passed": len(self.checks),
            "checks": self.checks,
            "normal_clone_missing_original_ref_names": [
                name for name in expected_map if name not in normal_names
            ],
            "normal_clone_note": (
                "Non-current branches are accessible under origin; notes and "
                "custom refs require mirror recovery for exact refs. The bundle "
                "and mirror restore retain all refs."
            ),
            "tested_source_sha256": {
                name: hashlib.sha256((repo / "tool" / name).read_bytes()).hexdigest()
                for name in TOOLS
            },
            "archive_sha256": hashlib.sha256(archive.read_bytes()).hexdigest(),
            "tar_xz_sha256": hashlib.sha256(xz_archive.read_bytes()).hexdigest(),
        }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--temp-root", required=True, type=Path,
        help="Caller-owned workspace for retained fixtures; no system /tmp default.",
    )
    args = parser.parse_args()
    temp_root = args.temp_root.resolve()
    temp_root.mkdir(parents=True, exist_ok=True)
    workspace = Path(tempfile.mkdtemp(prefix="source-package-regression-", dir=temp_root))
    regression = PackageRegression(Path(__file__).resolve().parents[1], workspace)
    try:
        report = regression.run()
    except Exception as error:
        report = {
            "workspace": str(workspace), "checks_passed": len(regression.checks),
            "checks": regression.checks, "error": str(error),
        }
        (workspace / "report.json").write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        print(json.dumps(report, ensure_ascii=False, indent=2), file=sys.stderr)
        raise
    (workspace / "report.json").write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
