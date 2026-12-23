"""Versioned mirror of lib/core/scribble.dart. Python stdlib only.

Coordinates must be in document units, timestamps in monotonic milliseconds.
Do not change feature order without incrementing the feature schema.
"""
from __future__ import annotations

import math

SCHEMA = "scribble_geometry_v1"
NAMES = ["reversals", "path_ratio", "revisit_ratio", "straightness", "turn_ratio", "extent", "duration_ms"]
SENSITIVITY_MODES = ("conservative", "standard", "sensitive")
_REVERSAL_ADJUSTMENTS = {"conservative": 1, "standard": 0, "sensitive": -1}
_MINIMUM_SAFE_REVERSALS = 3


def extract(points, duration_ms=0.0):
    if len(points) < 4 or not math.isfinite(duration_ms) or duration_ms < 0:
        return None
    clean = []
    length = 0.0
    for point in points:
        x, y = float(point[0]), float(point[1])
        if not math.isfinite(x) or not math.isfinite(y):
            return None
        p = (x, y)
        if clean:
            d = math.dist(p, clean[-1])
            if d < 1e-5:
                continue
            length += d
        clean.append(p)
    if len(clean) < 4 or length < 1:
        return None
    count = 96
    sampled = [clean[0]]
    segment, traversed = 1, 0.0
    segment_length = math.dist(clean[1], clean[0])
    for i in range(1, count - 1):
        target = length * i / (count - 1)
        while segment < len(clean) - 1 and traversed + segment_length < target:
            traversed += segment_length
            segment += 1
            segment_length = math.dist(clean[segment], clean[segment - 1])
        t = min(1.0, max(0.0, (target - traversed) / segment_length))
        a, b = clean[segment - 1], clean[segment]
        sampled.append((a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t))
    sampled.append(clean[-1])
    diameter2 = max((a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2 for i, a in enumerate(sampled) for b in sampled[:i])
    diameter = math.sqrt(diameter2)
    if diameter < .001:
        return None
    mean = (sum(p[0] for p in sampled) / count, sum(p[1] for p in sampled) / count)
    xx = xy = yy = 0.0
    for p in sampled:
        x, y = p[0] - mean[0], p[1] - mean[1]
        xx += x * x
        xy += x * y
        yy += y * y
    angle = .5 * math.atan2(2 * xy, xx - yy)
    axis = math.cos(angle), math.sin(angle)
    # Match Dart's rotation-equivariant tie-break for isotropic covariance.
    eigenvalue_gap = math.hypot(xx - yy, 2 * xy)
    if eigenvalue_gap <= (xx + yy) * 1e-10:
        for p in sampled:
            delta = p[0] - mean[0], p[1] - mean[1]
            norm2 = delta[0] * delta[0] + delta[1] * delta[1]
            if norm2 > diameter2 * 1e-12:
                norm = math.sqrt(norm2)
                axis = delta[0] / norm, delta[1] / norm
                break
    projections = [(p[0] - mean[0]) * axis[0] + (p[1] - mean[1]) * axis[1] for p in sampled]
    swing = diameter * .18
    direction, reversals, extreme = 0, 0, projections[0]
    for p in projections[1:]:
        if direction == 0:
            if abs(p - extreme) >= swing:
                direction = 1 if p > extreme else -1
                extreme = p
        elif direction > 0:
            extreme = max(extreme, p)
            if extreme - p >= swing:
                reversals += 1
                direction, extreme = -1, p
        else:
            extreme = min(extreme, p)
            if p - extreme >= swing:
                reversals += 1
                direction, extreme = 1, p
    revisits = 0
    for i in range(9, count):
        if any((sampled[i][0] - sampled[j][0]) ** 2 + (sampled[i][1] - sampled[j][1]) ** 2 < diameter2 * .011025 for j in range(i - 8)):
            revisits += 1
    total_turn = 0.0
    for i in range(2, count):
        a = sampled[i - 1][0] - sampled[i - 2][0], sampled[i - 1][1] - sampled[i - 2][1]
        b = sampled[i][0] - sampled[i - 1][0], sampled[i][1] - sampled[i - 1][1]
        norm = math.hypot(*a) * math.hypot(*b)
        if norm > 1e-9:
            total_turn += math.atan2(abs(a[0] * b[1] - a[1] * b[0]), a[0] * b[0] + a[1] * b[1])
    return [float(reversals), length / diameter, revisits / (count - 9), math.dist(clean[0], clean[-1]) / length, total_turn / math.pi, diameter, duration_ms]


def eligible(features, limits, sensitivity="standard"):
    if sensitivity not in _REVERSAL_ADJUSTMENTS:
        raise ValueError(f"unknown sensitivity: {sensitivity}")
    if not features:
        return False
    # Mirror lib/core/scribble.dart: sensitivity shifts only the reversal
    # requirement, while every mode keeps the same density floor.
    minimum_reversals = max(_MINIMUM_SAFE_REVERSALS,
                            limits["min_reversals"] + _REVERSAL_ADJUSTMENTS[sensitivity])
    return bool(features[0] >= minimum_reversals
                and features[1] >= limits["min_path_ratio"]
                and features[2] >= limits["min_revisit_ratio"]
                and features[3] <= limits["max_straightness"]
                and features[5] >= limits["min_extent"])


def probability(model, features):
    z = model["bias"] + sum(w * (x - mean) / scale for w, x, mean, scale in zip(model["weights"], features, model["means"], model["scales"]))
    return 1 / (1 + math.exp(-max(-40, min(40, z))))
