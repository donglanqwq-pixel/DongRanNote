"""Read-only, source-grouped index for private erase-intent study rows.

Archive validation and geometry extraction belong to their existing codecs.
This index keeps annotation authors, source versions and shared body groups
separate; it never interprets a purple region as a confirmed deletion target.
"""
from __future__ import annotations

import argparse
import json
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from typing import Any


class StudyError(ValueError):
    pass


@dataclass(frozen=True)
class Study:
    manifest: dict[str, Any]
    rows: tuple[dict[str, Any], ...]

    def summary(self) -> dict[str, Any]:
        positive = [r for r in self.rows if r["label"] == 1]
        negative = [r for r in self.rows if r["label"] == 0]
        result = {
            "study_id": self.manifest["study_id"],
            "rows": len(self.rows),
            "positive": len(positive),
            "negative": len(negative),
            "annotation_sets": len(self.manifest["annotation_sets"]),
            "positive_by_annotator": dict(Counter(r["annotation_author_id"] for r in positive)),
            "positive_by_body_group": dict(Counter(r["book_group"] for r in positive)),
            "negative_by_body_group": dict(Counter(r["book_group"] for r in negative)),
            "split_key": "book_group",
        }
        if "research_policy" in self.manifest:
            policy = self.manifest["research_policy"]
            result.update(evaluation_roles=dict(policy["roles"]),
                          primary_annotator_id=policy["primary_annotator_id"])
        return result

    def held_out(self, body_group: str) -> tuple[tuple[dict[str, Any], ...], tuple[dict[str, Any], ...]]:
        if body_group not in self.manifest["body_groups"]:
            raise StudyError("Unknown body-source group")
        return (
            tuple(r for r in self.rows if r["book_group"] != body_group),
            tuple(r for r in self.rows if r["book_group"] == body_group),
        )


def _private_file(root: Path, relative: Any) -> Path:
    if not isinstance(relative, str) or not relative or Path(relative).is_absolute():
        raise StudyError("Study artifacts must use relative private-data paths")
    path = root / relative
    if any(p.is_symlink() or (hasattr(p, "is_junction") and p.is_junction()) for p in (path, *path.parents)):
        raise StudyError("Study artifacts cannot use links")
    resolved = path.resolve()
    if not resolved.is_relative_to(root.resolve()) or not resolved.is_file():
        raise StudyError("Study artifact is missing or outside the private dataset root")
    return resolved


def _named(entries: Any, label: str) -> dict[str, Any]:
    if not isinstance(entries, dict) or not entries or any(not isinstance(k, str) or not k for k in entries):
        raise StudyError(f"Invalid {label}")
    return entries


def load_study(manifest_path: str | Path) -> Study:
    path = Path(manifest_path).resolve()
    manifest = json.loads(path.read_text(encoding="utf-8-sig"))
    if manifest.get("schema_version") != 1 or not isinstance(manifest.get("study_id"), str):
        raise StudyError("Unsupported study manifest")
    if manifest.get("split_key") != "book_group":
        raise StudyError("Evaluation must split shared body sources together")
    root = path.parent.parent
    participants = _named(manifest.get("participants"), "participants")
    policy = manifest.get("research_policy")
    if "research_policy" in manifest:
        if not isinstance(policy, dict):
            raise StudyError("Invalid research policy")
        roles = policy.get("roles")
        if (not isinstance(roles, dict) or set(roles) != set(participants)
                or any(role not in ("strict_standard", "nonstandard_test") for role in roles.values())):
            raise StudyError("Research roles must register every participant with a valid evaluation role")
        primary = policy.get("primary_annotator_id")
        if not isinstance(primary, str) or roles.get(primary) != "strict_standard":
            raise StudyError("Primary annotator must be a registered strict-standard participant")
        if policy.get("nonstandard_use") != "diagnostic_test_only":
            raise StudyError("Nonstandard annotations are restricted to diagnostic tests")
    aliases = manifest.get("annotation_aliases", {})
    if not isinstance(aliases, dict) or any(
        not isinstance(alias, str) or not alias or owner not in participants
        for alias, owner in aliases.items()
    ):
        raise StudyError("Invalid annotation-author aliases")
    groups = _named(manifest.get("body_groups"), "body groups")
    sources = _named(manifest.get("row_sources"), "row sources")
    sets = _named(manifest.get("annotation_sets"), "annotation sets")
    rows: dict[str, dict[str, Any]] = {}
    for source_id, source in sources.items():
        source_path = _private_file(root, source["path"])
        source_count = 0
        with source_path.open(encoding="utf-8-sig") as stream:
            for line in stream:
                row = json.loads(line)
                row_id = row.get("row_id")
                if not isinstance(row_id, str) or not row_id or row_id in rows:
                    raise StudyError("Missing or duplicate study row identity")
                if type(row.get("label")) is not int or row["label"] not in (0, 1):
                    raise StudyError("Intent labels must be binary integers")
                if row.get("book_group") not in groups:
                    raise StudyError("Unknown row body-source group")
                if row["label"] == 0 and any(
                    row.get(field) is not None
                    for field in ("annotation_author", "annotation_author_id")
                ):
                    raise StudyError("Unannotated body rows cannot be assigned an annotation author")
                rows[row_id] = {**row, "row_source_id": source_id}
                source_count += 1
        if source_count != source.get("expected_rows"):
            raise StudyError("Row source count differs from its registered snapshot")
    assigned: set[str] = set()
    for set_id, annotation in sets.items():
        participant = annotation.get("annotation_author_id")
        group = annotation.get("body_group")
        if participant not in participants or group not in groups:
            raise StudyError("Unknown annotator or body-source group")
        ids = annotation.get("row_ids")
        if not isinstance(ids, list) or len(ids) != annotation.get("expected_rows"):
            raise StudyError("Annotation set row count differs from its registration")
        for row_id in ids:
            if row_id in assigned or row_id not in rows:
                raise StudyError("Annotation row is missing or assigned more than once")
            row = rows[row_id]
            if row["label"] != 1 or row["book_group"] != group:
                raise StudyError("Annotation membership conflicts with row label or body source")
            if row["row_source_id"] != annotation.get("row_source_id"):
                raise StudyError("Annotation belongs to another source snapshot")
            raw_author = row.get("annotation_author")
            if raw_author is not None and (
                not isinstance(raw_author, str) or aliases.get(raw_author) != participant
            ):
                raise StudyError("Annotation author contradicts the extracted source row")
            if row.get("annotation_author_id", participant) != participant:
                raise StudyError("Annotation author identity contradicts registration")
            if policy is not None:
                role = policy["roles"][participant]
                if "evaluation_role" in row and row["evaluation_role"] != role:
                    raise StudyError("Annotation evaluation role contradicts research policy")
                row["evaluation_role"] = role
            row.update(annotation_author_id=participant, annotation_set_id=set_id)
            assigned.add(row_id)
    if assigned != {key for key, row in rows.items() if row["label"] == 1}:
        raise StudyError("Positive intent rows must all have one confirmed annotation author")
    expected = manifest.get("expected_counts", {})
    positive_count = len(assigned)
    if expected != {"positive": positive_count, "negative": len(rows) - positive_count}:
        raise StudyError("Study class counts differ from registration")
    for artifact in manifest.get("artifacts", {}).values():
        _private_file(root, artifact["path"])
    return Study(manifest, tuple(rows.values()))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    args = parser.parse_args()
    print(json.dumps(load_study(args.manifest).summary(), ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
