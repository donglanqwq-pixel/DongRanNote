#!/usr/bin/env python3
"""Explicitly promote a real evaluated artifact; synthetic results are refused."""
import argparse
import json
from pathlib import Path
import shutil

MODES = ("conservative", "standard", "sensitive")


def refuse(message):
    raise SystemExit(f"REFUSED: {message}")


p = argparse.ArgumentParser(description=__doc__)
p.add_argument("run", type=Path)
p.add_argument("--destination", type=Path, required=True)
a = p.parse_args()
report = json.loads((a.run / "evaluation.json").read_text())
model = json.loads((a.run / "model_config.json").read_text())
if not report.get("production_eligible") or report.get("source") != "real":
    refuse("human participant-disjoint evaluation gates have not passed")
if report.get("default_mode") != "standard" or set(report.get("evaluated_modes") or []) != set(MODES):
    refuse("evaluation report does not cover all sensitivity modes")
validation_modes = report.get("validation_modes")
test_modes = report.get("test_modes")
if (not isinstance(validation_modes, dict) or not isinstance(test_modes, dict)
        or set(validation_modes) != set(MODES) or set(test_modes) != set(MODES)):
    refuse("evaluation report does not cover all sensitivity modes")
target_fpr = report.get("target_fpr")
if (not isinstance(target_fpr, (int, float)) or isinstance(target_fpr, bool)
        or not 0 <= target_fpr <= .01):
    refuse("evaluation report has no usable false-positive target")
for split_name, metrics_by_mode in (("validation", validation_modes), ("test", test_modes)):
    for mode in MODES:
        metrics = metrics_by_mode[mode]
        if not isinstance(metrics, dict) or metrics.get("false_positive_rate", 1.0) > target_fpr:
            refuse(f"{split_name} {mode} false-positive gate not met")
if test_modes["standard"].get("recall", 0.0) < .7:
    refuse("standard-mode recall gate not met")
if report.get("evaluated_limits") != model.get("limits"):
    refuse("evaluated limits differ from the model limits")
if report["dataset_sha256"] != model["validation"]["dataset_sha256"]:
    refuse("dataset identity differs between model and evaluation")
if report["threshold"] != model["threshold"]:
    refuse("threshold changed after evaluation")
a.destination.parent.mkdir(parents=True, exist_ok=True)
shutil.copyfile(a.run / "model_config.json", a.destination)
print(f"Promoted evaluated model to {a.destination}")
