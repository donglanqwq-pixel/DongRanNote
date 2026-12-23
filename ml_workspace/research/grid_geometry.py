"""Research-only grid descriptors with one fixed whole-path arc sampling.

Version grid_arc128_v2 changes the historical feature definitions. Do not feed
these values to the old 55-dimensional estimator. See GRID_GEOMETRY.md.
"""
from collections import Counter
import math

import numpy as np

from ml_workspace.research.body_contacts import prepare_body

VERSION = 'grid_arc128_v2'
FEATURE_NAMES = (
    'grid_revisit_sample_frac', 'grid_revisit_cell_frac',
    'grid_unique_cell_ratio', 'grid_delayed_revisit_frac',
    'grid_max_cell_visits', 'grid_occupancy_entropy', 'grid_bbox_fill_ratio',
    'turn_reversal_rate_135', 'turn_sign_change_rate',
    'turn_abs_sum_per_local_height',
)


def extract_grid(points, local_height):
    """Return ten dimensionless measurements, or None for unresolved geometry.

    One continuous observed fragment per call; never bridge fragment/page gaps.
    Missing values must remain counted by the consuming study.
    """
    try:
        raw = np.asarray(points, dtype=float)
        height = float(local_height)
    except (TypeError, ValueError):
        return None
    if (raw.ndim != 2 or raw.shape[1] != 2 or len(raw) < 2
            or not np.isfinite(raw).all() or not math.isfinite(height) or height <= 0):
        return None
    with np.errstate(over='ignore', invalid='ignore', divide='ignore'):
        normalized = (raw - raw[0]) / height
    if not np.isfinite(normalized).all():
        return None
    try:
        sampled = prepare_body(normalized).points
    except ValueError:
        return None
    if len(sampled) < 2:
        return None
    vectors = np.diff(sampled, axis=0)
    lengths = np.linalg.norm(vectors, axis=1)
    active = lengths > 0
    if not active.any():
        return None
    # A sampled first tangent fixes a rigid-motion-equivariant grid frame.
    axis = vectors[np.flatnonzero(active)[0]] / lengths[active][0]
    normal = np.array([-axis[1], axis[0]])
    framed = (sampled - sampled[0]) @ np.column_stack([axis, normal])
    # Grid cells have side 0.25 local scales. Snap only numerical boundary noise.
    grid_float = np.floor(np.round(framed / .25, decimals=9))
    if not np.isfinite(grid_float).all() or np.max(np.abs(grid_float)) >= 2**52:
        return None
    keys = [tuple(row) for row in grid_float.tolist()]
    counts = Counter(keys)
    visits = np.asarray(list(counts.values()), dtype=float)
    count, unique = len(keys), len(counts)
    delayed, last = 0, {}
    for index, key in enumerate(keys):
        if key in last and index - last[key] >= 4:
            delayed += 1
        last[key] = index
    probabilities = visits / count
    entropy = float(-(probabilities*np.log(probabilities)).sum() / math.log(max(unique, 2)))
    bbox_cells = float(np.prod(np.ptp(grid_float, axis=0) + 1))
    directions = np.arctan2(vectors[active, 1], vectors[active, 0])
    turns = np.diff(directions)
    turns = np.arctan2(np.sin(turns), np.cos(turns))
    # Uniform sampling of straight lines can leave floating-point turn noise.
    turns[np.abs(turns) <= 1e-9] = 0
    signs = np.sign(turns[np.abs(turns) > .05])
    values = (
        (count-unique)/count, sum(c > 1 for c in counts.values())/unique,
        unique/count, delayed/count, float(visits.max()), entropy,
        unique/bbox_cells, float(np.mean(np.abs(turns) > 3*math.pi/4)) if len(turns) else 0.,
        float(np.sum(signs[1:] != signs[:-1]))/max(len(turns), 1),
        float(np.abs(turns).sum()) / float(lengths.sum()),
    )
    if not np.isfinite(values).all():
        return None
    return dict(zip(FEATURE_NAMES, values))
