"""Research descriptors for sweeping motion versus spatial trajectory drift.

One observed continuous path per call. These values have no fitted estimator or
runtime consumer. See MOTION_GEOMETRY.md for the hypothesis and missing values.
"""
import numpy as np

VERSION = 'motion_arc128_v1'
FEATURE_NAMES = (
    'motion_axial_concentration', 'motion_travel_over_span', 'motion_reversals',
    'motion_turn_amplitude_cv', 'motion_turn_spacing_cv',
    'motion_spatial_axis_alignment',
)
REVERSAL_FRACTION = .12
AXIS_TIE_TOLERANCE = 1e-10


def _turns(points, axis, amplitude):
    """Hysteretic extrema; a flat extremum uses its geometric midpoint."""
    projected = points @ axis
    tolerance = max(float(np.ptp(projected)), 1.) * 1e-9
    extreme, direction = float(projected[0]), 0
    start = end = points[0]
    turns = []
    for point, value in zip(points[1:], projected[1:]):
        value = float(value)
        if direction == 0:
            if abs(value-extreme) >= amplitude:
                direction = 1 if value > extreme else -1
                extreme, start, end = value, point, point
            continue
        if direction*(value-extreme) > tolerance:
            extreme, start, end = value, point, point
        elif abs(value-extreme) <= tolerance:
            extreme = max(extreme, value) if direction > 0 else min(extreme, value)
            end = point
        if direction*(extreme-value) >= amplitude:
            turns.append((start+end)/2)
            direction = -direction
            extreme, start, end = value, point, point
    return np.asarray(turns, float).reshape(-1, 2)


def _variation(values):
    if len(values) < 2:
        return None
    mean = float(np.mean(values))
    return float(np.std(values)/mean) if mean > 1e-12 else None


def extract_motion(points):
    """Six dimensionless descriptors, or None for unresolved path geometry."""
    from ml_workspace.research.body_contacts import prepare_body

    try:
        raw = np.asarray(points, dtype=float)
    except (ValueError, TypeError):
        return None
    if raw.ndim != 2 or raw.shape[1] != 2 or len(raw) < 2 or not np.isfinite(raw).all():
        return None
    with np.errstate(over='ignore', invalid='ignore'):
        centered = raw-raw[0]
    scale = float(np.max(np.abs(centered)))
    if not np.isfinite(centered).all() or not np.isfinite(scale) or scale <= 0:
        return None
    try:
        sampled = prepare_body(centered/scale).points
    except ValueError:
        return None
    vectors = np.diff(sampled, axis=0)
    lengths = np.linalg.norm(vectors, axis=1)
    active = lengths > 0
    if not active.any():
        return None
    vectors, lengths = vectors[active], lengths[active]
    # Length-weighted axial tangent tensor. Opposing passes share one axis;
    # their progress across the page does not rotate it into the drift axis.
    tensor = (vectors.T/lengths) @ vectors
    eigenvalues, axes = np.linalg.eigh(tensor)
    concentration = float(np.clip((eigenvalues[1]-eigenvalues[0])/eigenvalues.sum(), 0, 1))
    result = dict.fromkeys(FEATURE_NAMES)
    result['motion_axial_concentration'] = concentration
    if concentration <= AXIS_TIE_TOLERANCE:
        return result
    axis = axes[:, 1]
    projected = sampled @ axis
    span = float(np.ptp(projected))
    turns = _turns(sampled, axis, REVERSAL_FRACTION*span)
    turn_steps = np.diff(turns, axis=0)
    normal = np.array([-axis[1], axis[0]])
    result.update(
        motion_travel_over_span=float(np.abs(np.diff(projected)).sum()/span),
        motion_reversals=float(len(turns)),
        motion_turn_amplitude_cv=_variation(np.abs(turn_steps @ axis)),
        motion_turn_spacing_cv=_variation(np.abs(turn_steps @ normal)),
    )
    locations = sampled-sampled.mean(axis=0)
    spatial_values, spatial_axes = np.linalg.eigh(locations.T @ locations)
    if (spatial_values[1]-spatial_values[0])/spatial_values.sum() > AXIS_TIE_TOLERANCE:
        result['motion_spatial_axis_alignment'] = float(np.clip((axis @ spatial_axes[:, 1])**2, 0, 1))
    return result
