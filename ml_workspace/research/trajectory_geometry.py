"""Coordinate-only, research-stage trajectory structure (main sampling: 128).

All outputs are dimensionless. Invalid/nonfinite/zero-length inputs and
numerically collapsed resampling return None;
two distinct points are sufficient. Original point count is never a feature.
See GEOMETRY.md beside this module for formulas and numerical limitations.
"""
from __future__ import annotations

import math
import numpy as np

RADII = (0.02, 0.05, 0.10)
SAMPLE_COLLAPSE_RELATIVE_TOLERANCE = 1e-10
FEATURE_NAMES = [
    "self_crossings", "crossings_per_relative_length", "crossing_time_cv",
    "crossing_spatial_dispersion",
] + [f"overlap_r{r}" for r in ("02", "05", "10")] + [
    f"parallel_overlap_r{r}" for r in ("02", "05", "10")
] + [f"footprint_r{r}" for r in ("02", "05", "10")] + [
    "relative_length", "packing_r05",
]


def _clean(points):
    try:
        p = np.asarray(points, dtype=float)
    except (TypeError, ValueError):
        return None
    if p.ndim != 2 or p.shape[1] != 2 or len(p) < 2 or not np.isfinite(p).all():
        return None
    p = p[np.r_[True, np.any(p[1:] != p[:-1], axis=1)]]
    return p if len(p) >= 2 else None


def _arcs(p):
    return np.r_[0.0, np.cumsum(np.linalg.norm(np.diff(p, axis=0), axis=1))]


def _cross(a, b):
    return a[..., 0] * b[..., 1] - a[..., 1] * b[..., 0]


def _rays(p, i, t, eps):
    """Two outgoing rays at an interior path location; open ends have no pair."""
    closed = np.linalg.norm(p[0] - p[-1]) <= eps
    if eps < t < 1 - eps:
        return np.array([p[i] - p[i + 1], p[i + 1] - p[i]])
    k = i if t <= eps else i + 1
    if k == 0 or k == len(p) - 1:
        if not closed:
            return None
        return np.array([p[-2] - p[0], p[1] - p[0]])
    return np.array([p[k - 1] - p[k], p[k + 1] - p[k]])


def _alternates(a, b):
    if a is None or b is None:
        return False
    rays = np.vstack([a, b])
    rays = rays / np.linalg.norm(rays, axis=1)[:, None]
    angles = np.mod(np.arctan2(rays[:, 1], rays[:, 0]), 2 * math.pi)
    order = np.argsort(angles)
    sorted_angles = angles[order]
    gaps = np.diff(np.r_[sorted_angles, sorted_angles[0] + 2 * math.pi])
    if np.min(gaps) < 1e-9:  # Shared ray: overlap or tangency, not a proper crossing.
        return False
    labels = order // 2
    return bool(np.all(labels != np.roll(labels, 1)))


def proper_crossings(points, other=None):
    """Proper transverse events, with arc_a/arc_b in input-coordinate length.

    At vertices the four outgoing rays must alternate. Open path endpoints,
    tangencies, adjacent segments, closed seams and collinear overlap are not
    events. Repeated visits at the same position retain distinct arc pairs.
    Invalid paths return []. Work is quadratic in the supplied segment counts.
    """
    a = _clean(points)
    b = a if other is None else _clean(other)
    if a is None or b is None:
        return []
    # Work in a shared translated/scaled frame for numerical conditioning.
    origin = a[0].copy()
    scale = float(np.max(np.ptp(np.vstack([a, b]), axis=0)))
    if not scale > 0 or not math.isfinite(scale):
        return []
    a, b = (a - origin) / scale, (b - origin) / scale
    aa, ab = _arcs(a), _arcs(b)
    va, vb = np.diff(a, axis=0), np.diff(b, axis=0)
    eps = 1e-9
    events = []
    for i, u in enumerate(va):
        first = i + 2 if other is None else 0
        js = np.arange(first, len(vb))
        if not len(js):
            continue
        den = _cross(u, vb[js])
        valid = np.abs(den) > 1e-12 * np.linalg.norm(u) * np.linalg.norm(vb[js], axis=1)
        js, den = js[valid], den[valid]
        delta = b[js] - a[i]
        ts, ss = _cross(delta, vb[js]) / den, _cross(delta, u) / den
        for j, t, s in zip(js, ts, ss):
            if not (-eps <= t <= 1 + eps and -eps <= s <= 1 + eps):
                continue
            t, s = float(np.clip(t, 0, 1)), float(np.clip(s, 0, 1))
            if not _alternates(_rays(a, i, t, eps), _rays(b, j, s, eps)):
                continue
            ca, cb = aa[i] + t * (aa[i + 1] - aa[i]), ab[j] + s * (ab[j + 1] - ab[j])
            if np.linalg.norm(a[0] - a[-1]) <= eps and abs(ca - aa[-1]) <= eps:
                ca = 0.0
            if np.linalg.norm(b[0] - b[-1]) <= eps and abs(cb - ab[-1]) <= eps:
                cb = 0.0
            if other is None:
                ca, cb = min(ca, cb), max(ca, cb)
                if cb - ca <= eps or aa[-1] - (cb - ca) <= eps:
                    continue
            pos = a[i] + t * u
            if any(abs(ca - e[0]) <= eps and abs(cb - e[1]) <= eps
                   and np.linalg.norm(pos - e[2]) <= eps for e in events):
                continue
            events.append((ca, cb, pos))
    return [dict(arc_a=float(ca * scale), arc_b=float(cb * scale),
                 position=(pos * scale + origin).tolist())
            for ca, cb, pos in sorted(events, key=lambda e: (e[0], e[1]))]


def _canonical(p):
    q = p - p.mean(axis=0)
    vals, vecs = np.linalg.eigh(q.T @ q)
    reference = next(v for v in q if np.linalg.norm(v) > 1e-12)
    axis = reference / np.linalg.norm(reference) if vals[1] - vals[0] <= 1e-10 * vals[1] else vecs[:, 1]
    if np.dot(axis, reference) < 0:
        axis = -axis
    return np.column_stack([q @ axis, q @ np.array([-axis[1], axis[0]])])


def _footprint(p, radius):
    from PIL import Image

    # Pixel-center distance to the polyline gives a round-capped/round-joined
    # binary tube, avoiding integer-width Pillow stroke asymmetry.
    resolution = 128
    low = np.floor((p.min(axis=0) - radius) * resolution) - 1
    high = np.ceil((p.max(axis=0) + radius) * resolution) + 1
    width, height = (high - low).astype(int)
    mask = Image.new("1", (int(width), int(height)))
    for a, b in zip(p[:-1], p[1:]):
        if np.array_equal(a, b):
            continue
        lo = np.maximum(np.floor((np.minimum(a, b) - radius) * resolution - low).astype(int), 0)
        hi = np.minimum(np.ceil((np.maximum(a, b) + radius) * resolution - low).astype(int), [width, height])
        x, y = np.meshgrid(np.arange(lo[0], hi[0]), np.arange(lo[1], hi[1]))
        probes = (np.stack([x, y], axis=-1) + low + 0.5) / resolution
        v = b - a
        t = np.clip(((probes - a) * v).sum(axis=-1) / np.dot(v, v), 0, 1)
        inside = np.linalg.norm(probes - a - t[..., None] * v, axis=-1) <= radius
        tile = Image.fromarray(inside)
        mask.paste(True, (int(lo[0]), int(lo[1])), tile)
    return float(np.count_nonzero(np.asarray(mask))) / resolution**2


def extract_geometry(points, sample_count=128):
    """Extract FEATURE_NAMES in order; 64/256 are diagnostics, not model choices."""
    if sample_count not in (64, 128, 256):
        raise ValueError("sample_count must be 64, 128, or 256; model uses 128")
    clean = _clean(points)
    if clean is None:
        return None
    with np.errstate(over="ignore", invalid="ignore"):
        clean = clean - clean[0]
    if not np.isfinite(clean).all():
        return None
    scale = float(np.max(np.abs(clean)))
    if not scale > 0 or not math.isfinite(scale):
        return None
    clean = clean / scale
    if not np.isfinite(clean).all():
        return None
    original_bbox_diagonal = float(np.linalg.norm(np.ptp(clean, axis=0)))
    if not math.isfinite(original_bbox_diagonal) or original_bbox_diagonal <= 0:
        return None
    arcs = _arcs(clean)
    total = float(arcs[-1])
    if not math.isfinite(total) or total <= 0:
        return None
    targets = np.linspace(0, total, sample_count)
    if not np.isfinite(targets).all():
        return None
    p = np.column_stack([np.interp(targets, arcs, clean[:, k]) for k in range(2)])
    if not np.isfinite(p).all():
        return None
    diameter = float(np.sqrt(np.max(np.sum((p[:, None] - p[None, :])**2, axis=2))))
    if (not math.isfinite(diameter)
            or diameter <= SAMPLE_COLLAPSE_RELATIVE_TOLERANCE * original_bbox_diagonal):
        return None
    p = p / diameter
    total /= diameter
    # Resampling preserves endpoints but bridges corners; temporal exclusion
    # uses original uniform arc targets rather than shortened chord lengths.
    times = targets / diameter
    if not np.isfinite(p).all() or not math.isfinite(total) or not np.isfinite(times).all():
        return None
    chord_arcs = _arcs(p)
    events = []
    for e in proper_crossings(p):
        e["arc_a"] = float(np.interp(e["arc_a"], chord_arcs, times))
        e["arc_b"] = float(np.interp(e["arc_b"], chord_arcs, times))
        if e["arc_b"] - e["arc_a"] >= 0.08 * total:
            events.append(e)
    count = len(events)
    hist = np.zeros(8)
    for e in events:
        arrival = e["arc_b"]
        hist[min(int(8 * arrival / total), 7)] += 1
    dispersion = 0.0
    if count > 1:
        positions = np.asarray([e["position"] for e in events])
        dispersion = float(np.var(positions, axis=0).sum())
    values = [float(count), count / (1 + total), float(hist.std() / hist.mean()) if count else 0.0, dispersion]
    vectors = np.diff(p, axis=0)
    lengths = np.linalg.norm(vectors, axis=1)
    active = lengths > 0
    tangents = np.zeros_like(vectors)
    tangents[active] = vectors[active] / lengths[active, None]
    overlaps, parallels = np.zeros(3), np.zeros(3)
    for i in range(len(vectors)):
        if not active[i]:
            continue
        for fraction in (0.1, 0.3, 0.5, 0.7, 0.9):
            now = times[i] + fraction * (times[i + 1] - times[i])
            # Clip each reference segment at the exact temporal cutoff.
            cutoff = now - 0.08 * total
            js = np.flatnonzero((times[:-1] < cutoff) & active & (np.arange(len(vectors)) < i - 1))
            if not len(js):
                continue
            probe = p[i] + fraction * vectors[i]
            vs = vectors[js]
            maximum = np.clip((cutoff - times[js]) / (times[js + 1] - times[js]), 0, 1)
            t = np.clip(np.sum((probe - p[js]) * vs, axis=1) / lengths[js]**2, 0, maximum)
            distances = np.linalg.norm(probe - p[js] - t[:, None] * vs, axis=1)
            parallel = np.abs(tangents[js] @ tangents[i]) >= math.cos(math.radians(20))
            weight = lengths[i] / (5 * lengths.sum())
            for k, radius in enumerate(RADII):
                overlaps[k] += weight * bool(np.any(distances <= radius))
                parallels[k] += weight * bool(np.any((distances <= radius) & parallel))
    footprints = [_footprint(_canonical(p), r) for r in RADII]
    values += np.clip(overlaps, 0, 1).tolist() + np.clip(parallels, 0, 1).tolist() + footprints
    values += [total, total * 0.10 / footprints[1]]
    return dict(zip(FEATURE_NAMES, values))
