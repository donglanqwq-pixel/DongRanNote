#!/usr/bin/env python3
"""Synthetic regression and pipeline check, NOT human handwriting evaluation."""
import argparse
import json
import math
from pathlib import Path
import sys
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "preprocessing"))
from features import extract, eligible, NAMES

# The synthetic geometry fixtures were calibrated against the strictest mode.
MODE = "conservative"
THRESHOLD_FLOOR = .96


def trajectories():
    zigzag = [(0 if i % 2 == 0 else 100, i * 2.0) for i in range(15)]
    for degree in range(0, 360, 15):
        a = math.radians(degree)
        yield f"rotated_scribble_{degree}", 1, [(x * math.cos(a) - y * math.sin(a), x * math.sin(a) + y * math.cos(a)) for x, y in zigzag]
    yield "diagonal", 0, [(i, i) for i in range(100)]
    yield "box", 0, [(0, 0), (100, 0), (100, 100), (0, 100), (0, 0)]
    yield "circle", 0, [(100 * math.cos(i * math.tau / 99), 100 * math.sin(i * math.tau / 99)) for i in range(100)]
    yield "writing_wave", 0, [(i * 2, 20 * math.sin(i / 7)) for i in range(200)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    model = json.loads((Path(__file__).resolve().parents[2] / "assets/models/model_config.json").read_text())
    args.output.mkdir(parents=True, exist_ok=True)
    fixtures, times = [], []
    for name, label, points in trajectories():
        start = time.perf_counter_ns()
        f = extract(points)
        times.append((time.perf_counter_ns() - start) / 1e6)
        score = min(.999, max(0, .7 + .03 * min(f[0], 8) + .13 * f[2] + .04 * (1 - f[3])))
        prediction = eligible(f, model["limits"], MODE) and score >= THRESHOLD_FLOOR
        assert prediction == bool(label), (name, f, score)
        fixtures.append(dict(name=name, source="synthetic", label=label, points=points,
                             feature_names=NAMES, features=f))
    (args.output / "feature_parity.json").write_text(json.dumps(fixtures, indent=2) + "\n")
    rows = []
    for person in range(8):
        for index, fixture in enumerate(fixtures):
            # Synthetic IDs are explicit and must never be described as humans.
            rows.append(dict(sample_id=f"synthetic_{person}_{index}", participant_id=f"synthetic_group_{person}",
                             session_id="synthetic_session", device_id="synthetic_generator",
                             source="synthetic", consent=True, label=fixture["label"],
                             points=[dict(x=x * (1 + person * .03), y=y * (1 + person * .03), t=i * 10.0)
                                     for i, (x, y) in enumerate(fixture["points"])]))
    (args.output / "synthetic.jsonl").write_text("".join(json.dumps(r) + "\n" for r in rows))
    report = dict(scope="synthetic geometry only; not human FPR or device latency", cases=len(fixtures),
                  passed=len(fixtures), mode=MODE, threshold_floor=THRESHOLD_FLOOR,
                  feature_python_ms=dict(min=min(times), mean=sum(times) / len(times), max=max(times)))
    (args.output / "smoke_report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__": main()
