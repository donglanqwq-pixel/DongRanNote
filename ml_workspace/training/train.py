#!/usr/bin/env python3
"""Offline participant-disjoint logistic training. Never run inside the app.

Example:
 python3 ml_workspace/training/train.py data.jsonl --output ml_workspace/exports/run1
Synthetic smoke data must pass --allow-synthetic and cannot be promoted.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import random
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "preprocessing"))
from features import SCHEMA, NAMES, SENSITIVITY_MODES, extract, eligible, probability

# Export the same approved geometric limits that the application ships.
LIMITS = json.loads((Path(__file__).resolve().parents[2] / "assets/models/model_config.json")
                    .read_text(encoding="utf-8"))["limits"]
DEFAULT_MODE = "standard"
_MODE_THRESHOLD_FLOORS = {"conservative": .96, "standard": .92, "sensitive": .92}


def load_rows(path, allow_synthetic):
    rows, seen = [], set()
    for line_number, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip():
            continue
        row = json.loads(line)
        for name in ("sample_id", "participant_id", "session_id", "device_id", "source", "label", "points", "consent"):
            if name not in row:
                raise ValueError(f"line {line_number}: missing {name}")
        if row["sample_id"] in seen:
            raise ValueError(f"duplicate sample id: {row['sample_id']}")
        seen.add(row["sample_id"])
        if row["consent"] is not True:
            raise ValueError(f"line {line_number}: consent required")
        if row["label"] not in (0, 1):
            raise ValueError(f"line {line_number}: label must be 0=ink or 1=erase")
        if row["source"] != "real" and not (allow_synthetic and row["source"] == "synthetic"):
            raise ValueError(f"line {line_number}: only consented real data, or explicitly permitted synthetic smoke fixtures")
        pts = row["points"]
        if len(pts) > 100_000:
            raise ValueError("oversized sample")
        duration = float(pts[-1].get("t", 0)) - float(pts[0].get("t", 0)) if pts else 0
        features = extract([(p["x"], p["y"]) for p in pts], duration)
        if features is None:
            raise ValueError(f"line {line_number}: invalid/insufficient trajectory")
        row["features"] = features
        rows.append(row)
    if not rows:
        raise ValueError("empty dataset")
    return rows


def split_rows(rows, seed):
    participants = sorted({r["participant_id"] for r in rows})
    if len(participants) < 6:
        raise ValueError("at least 6 anonymous participants required for disjoint train/validation/test")
    random.Random(seed).shuffle(participants)
    n_test = max(1, len(participants) // 5)
    n_validation = max(1, len(participants) // 5)
    test_ids = set(participants[:n_test])
    validation_ids = set(participants[n_test:n_test + n_validation])
    train_ids = set(participants[n_test + n_validation:])
    splits = {name: [r for r in rows if r["participant_id"] in ids]
              for name, ids in (("train", train_ids), ("validation", validation_ids), ("test", test_ids))}
    for name, group in splits.items():
        if {r["label"] for r in group} != {0, 1}:
            raise ValueError(f"{name} must have positives and negatives; recollect or choose another seed")
    # participant grouping automatically keeps every person's sessions together.
    assert not train_ids & test_ids and not train_ids & validation_ids and not test_ids & validation_ids
    return splits


def fit(rows, epochs=1200, learning_rate=.05):
    n, size = len(rows), len(NAMES)
    means = [sum(r["features"][i] for r in rows) / n for i in range(size)]
    scales = [max(1e-8, math.sqrt(sum((r["features"][i] - means[i]) ** 2 for r in rows) / n)) for i in range(size)]
    xs = [[(x - m) / s for x, m, s in zip(r["features"], means, scales)] for r in rows]
    weights, bias = [0.0] * size, 0.0
    for _ in range(epochs):
        gradient, bias_gradient, total_weight = [0.0] * size, 0.0, 0.0
        for x, row in zip(xs, rows):
            z = bias + sum(w * f for w, f in zip(weights, x))
            prediction = 1 / (1 + math.exp(-max(-40, min(40, z))))
            # False deletion costs more than a missed deletion gesture.
            cost = 5.0 if row["label"] == 0 else 1.0
            error = (prediction - row["label"]) * cost
            total_weight += cost
            bias_gradient += error
            for i in range(size):
                gradient[i] += error * x[i]
        for i in range(size):
            weights[i] -= learning_rate * (gradient[i] / total_weight + .001 * weights[i])
        bias -= learning_rate * bias_gradient / total_weight
    return dict(version=1, kind="logistic", feature_schema=SCHEMA,
                feature_names=NAMES, weights=weights, means=means, scales=scales,
                bias=bias, threshold=.99, limits=LIMITS)


def evaluate(model, rows, threshold, mode=DEFAULT_MODE):
    # Match each runtime mode's minimum confidence, then respect the evaluated
    # model's own exported threshold.
    threshold = max(_MODE_THRESHOLD_FLOORS[mode], threshold)
    tp = fp = tn = fn = 0
    for row in rows:
        predicted = eligible(row["features"], model["limits"], mode) and probability(model, row["features"]) >= threshold
        if predicted and row["label"] == 1: tp += 1
        elif predicted: fp += 1
        elif row["label"] == 0: tn += 1
        else: fn += 1
    return dict(tp=tp, fp=fp, tn=tn, fn=fn, precision=tp / (tp + fp) if tp + fp else None,
                recall=tp / (tp + fn), false_positive_rate=fp / (fp + tn),
                negative_count=fp + tn, positive_count=tp + fn,
                # Rule-of-three upper bound when zero failures are observed.
                fpr_upper_bound_95=min(1.0, 3 / (fp + tn)) if fp == 0 else None,
                mode=mode, threshold=threshold)


def evaluate_modes(model, rows, threshold):
    return {mode: evaluate(model, rows, threshold, mode) for mode in SENSITIVITY_MODES}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dataset", type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--allow-synthetic", action="store_true")
    parser.add_argument("--seed", type=int, default=173)
    parser.add_argument("--max-fpr", type=float, default=.001)
    parser.add_argument("--epochs", type=int, default=1200)
    args = parser.parse_args()
    if not 0 <= args.max_fpr <= .01:
        parser.error("max-fpr must be between 0 and 0.01")
    rows = load_rows(args.dataset, args.allow_synthetic)
    splits = split_rows(rows, args.seed)
    model = fit(splits["train"], epochs=args.epochs)
    candidates = []
    for step in range(960, 1000):
        threshold = step / 1000
        metrics = evaluate_modes(model, splits["validation"], threshold)
        if all(m["false_positive_rate"] <= args.max_fpr for m in metrics.values()):
            candidates.append((metrics[DEFAULT_MODE]["recall"], threshold, metrics))
    if not candidates:
        raise ValueError("no threshold meets every validation sensitivity-mode false-positive gate; do not deploy")
    _, threshold, validation_modes = max(candidates, key=lambda x: (x[0], x[1]))
    validation = validation_modes[DEFAULT_MODE]
    model["threshold"] = threshold
    test_modes = evaluate_modes(model, splits["test"], threshold)
    test_metrics = test_modes[DEFAULT_MODE]
    real_only = all(r["source"] == "real" for r in rows)
    report = dict(dataset_sha256=hashlib.sha256(args.dataset.read_bytes()).hexdigest(), seed=args.seed,
                  source="real" if real_only else "synthetic_smoke_only", threshold=threshold,
                  split_method="participant_disjoint_all_sessions_grouped",
                  default_mode=DEFAULT_MODE, evaluated_modes=list(SENSITIVITY_MODES),
                  target_fpr=args.max_fpr, evaluated_limits=model["limits"],
                  splits={name: dict(samples=len(group), participants=sorted({r["participant_id"] for r in group}),
                                     sessions=sorted({f"{r['participant_id']}/{r['session_id']}" for r in group}))
                          for name, group in splits.items()},
                  validation=validation, test=test_metrics,
                  validation_modes=validation_modes, test_modes=test_modes,
                  production_eligible=(real_only and test_metrics["negative_count"] >= 3000
                                       and test_metrics["positive_count"] >= 100
                                       and all(m["false_positive_rate"] <= args.max_fpr
                                               for m in test_modes.values())
                                       and test_metrics["recall"] >= .7))
    model["validation"] = dict(human_handwriting_evaluated=real_only,
                               production_eligible=report["production_eligible"],
                               report="evaluation.json", dataset_sha256=report["dataset_sha256"],
                               default_mode=DEFAULT_MODE,
                               evaluated_modes=list(SENSITIVITY_MODES))
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "model_config.json").write_text(json.dumps(model, indent=2) + "\n")
    (args.output / "evaluation.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
