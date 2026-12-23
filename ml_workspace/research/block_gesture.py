"""Gesture-local measurements on a pre-existing, gesture-independent partition.

Research descriptors only. Clipped visits never invent a connecting segment;
neither visiting a block nor a high repetition score grants deletion permission.
"""
import math

import numpy as np


BLOCK_PADDING_RATIO = .25
REVERSAL_SPAN_RATIO = .18


def _path(points):
    p = np.asarray(points, dtype=float)
    if p.ndim != 2 or p.shape[1] != 2 or not len(p) or not np.isfinite(p).all():
        raise ValueError('Expected a finite nonempty Nx2 path')
    return p


def clip_visits(fragments, bounds):
    """Return positive-length visits to a closed box, preserving input breaks.

    Point touches contribute no travel. Adjacent clipped edges join only when
    their shared original vertex lies inside the box. Equal boundary positions
    reached after an exterior excursion remain different visits.
    """
    box = np.asarray(bounds, dtype=float)
    if box.shape != (4,) or not np.isfinite(box).all() or np.any(box[:2] > box[2:]):
        raise ValueError('Expected finite ordered XY bounds')
    result = []
    for fragment in fragments:
        p = _path(fragment)
        current = None
        for a, b in zip(p, p[1:]):
            v = b - a
            if not np.any(v):
                continue
            lo, hi = 0., 1.
            for k in (0, 1):
                if v[k] == 0:
                    if a[k] < box[k] or a[k] > box[k + 2]:
                        hi = -1.
                        break
                else:
                    left, right = sorted(((box[k]-a[k])/v[k], (box[k+2]-a[k])/v[k]))
                    lo, hi = max(lo, left), min(hi, right)
            if hi <= lo:
                current = None
                continue
            start, end = a + lo*v, a + hi*v
            if current is None or lo > 0:
                current = [start.tolist(), end.tolist()]
                result.append(current)
            else:
                current.append(end.tolist())
            if hi < 1:
                current = None
    return result


def _reversals(projections, amplitude):
    direction = 0
    extreme = float(projections[0])
    low = high = extreme
    count = 0
    for value in projections[1:]:
        if direction == 0:
            low, high = min(low, float(value)), max(high, float(value))
            if high-low >= amplitude:
                direction = 1 if value == high else -1
                extreme = float(value)
        elif direction > 0:
            if extreme-value >= amplitude:
                count += 1
                direction, extreme = -1, float(value)
            else:
                extreme = max(extreme, float(value))
        elif value-extreme >= amplitude:
            count += 1
            direction, extreme = 1, float(value)
        else:
            extreme = min(extreme, float(value))
    return count


def measure_visits(visits, scale):
    """Arc-weighted motion axis, local travel and within-visit reversals.

    Opposing travel includes separate genuine visits; reversal count does not.
    When the doubled-angle resultant vanishes, no motion axis is assigned.
    """
    if not math.isfinite(scale) or scale <= 0:
        raise ValueError('Expected a positive finite content scale')
    raw_paths = [_path(p) for p in visits]
    origin = np.min(np.concatenate(raw_paths), axis=0) if raw_paths else np.zeros(2)
    with np.errstate(over='raise', invalid='raise', divide='raise'):
        try:
            paths = [(p-origin)/scale for p in raw_paths]
            # Preserve short edges far from the shared origin. Subtracting the
            # origin before differencing can collapse a representable edge.
            vectors = [np.diff(p, axis=0)/scale for p in raw_paths]
            local_paths = [(p-p[0])/scale for p in raw_paths]
        except FloatingPointError as exc:
            raise ValueError('Content-relative coordinates exceed finite range') from exc
    vectors = np.concatenate(vectors) if vectors else np.empty((0, 2))
    lengths = np.hypot(vectors[:, 0], vectors[:, 1])
    vectors, lengths = vectors[lengths > 0], lengths[lengths > 0]
    total = float(lengths.sum())
    if not math.isfinite(total):
        raise ValueError('Content-relative travel exceeds finite range')
    base = dict(visits=len(paths), travel_over_scale=total,
                axis_concentration=None, axis_travel_over_span=None,
                opposing_travel_fraction=None, within_visit_reversals=None)
    if total == 0:
        return base
    unit = vectors/lengths[:, None]
    weights = lengths/total
    double = np.array([np.sum(weights*(unit[:, 0]**2-unit[:, 1]**2)),
                       np.sum(weights*2*unit[:, 0]*unit[:, 1])])
    concentration = float(np.linalg.norm(double))
    base['axis_concentration'] = concentration
    if concentration <= 1e-10:
        return base
    angle = math.atan2(double[1], double[0]) / 2
    axis = np.array([math.cos(angle), math.sin(angle)])
    projections = [p @ axis for p in paths]
    span = float(np.ptp(np.concatenate(projections)))
    travel = vectors @ axis
    forward, backward = float(travel[travel > 0].sum()), float(-travel[travel < 0].sum())
    axis_length = forward+backward
    if span <= 1e-10 or axis_length <= 1e-10:
        return base
    base.update(axis_travel_over_span=axis_length/span,
                opposing_travel_fraction=2*min(forward, backward)/axis_length,
                within_visit_reversals=sum(_reversals(p @ axis, REVERSAL_SPAN_RATIO*span)
                                           for p in local_paths))
    return base


def query_block_gestures(partition, fragments):
    """Read a fixed page partition and measure each actually visited block.

    Padding is one quarter of the block's median intrinsic local scale. Empty
    or point-only content with no positive scale is reported as unresolved.
    Call separately per page; fragments on different pages are not interchangeable.
    """
    paths = [_path(p) for p in fragments]
    results = []
    for index, block in enumerate(partition.blocks):
        scale = float(np.median([partition.local_scales[oid] for oid in block.members]))
        padding = BLOCK_PADDING_RATIO*scale
        box = np.asarray(block.bounds)+np.array([-padding, -padding, padding, padding])
        if not any(np.all(p.min(axis=0) <= box[2:]) and np.all(p.max(axis=0) >= box[:2])
                   for p in paths):
            continue
        if scale <= 0:
            results.append(dict(block=index, members=block.members,
                                missing='content_scale_unresolved', features=None, visits=[]))
            continue
        visits = clip_visits(paths, box)
        if not visits:
            continue
        results.append(dict(block=index, members=block.members, missing=None,
                            features=measure_visits(visits, scale), visits=visits))
    return results
