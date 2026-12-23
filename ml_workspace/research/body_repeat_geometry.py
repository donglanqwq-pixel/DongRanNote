"""Repeated crossings of the same pre-existing ink object, research only.

Total crossings alone cannot distinguish many single contacts from repeated
passes over one target. These descriptors also retain their relative location.
"""
import numpy as np

VERSION = 'body_repeat_arc128_v1'
FEATURE_NAMES = (
    'body_repeat_max_crossings', 'body_repeat_multi_object_fraction',
    'body_repeat_redundant_fraction', 'body_repeat_fourfold_object_count',
    'body_repeat_crossing_dispersion', 'body_repeat_crossing_center_offset',
)


def extract_body_repeat(points, bodies):
    from ml_workspace.research.body_contacts import prepare_body
    from ml_workspace.research.trajectory_geometry import proper_crossings

    if bodies is None:
        raise ValueError('Unresolved body context is not an observed empty list')
    try:
        gesture = prepare_body(points).points
    except (ValueError, TypeError):
        return None
    if len(gesture) < 2:
        return None
    # A bbox diagonal changes under rotation. Use the same sampled-path
    # diameter convention as the existing intrinsic/contact descriptors.
    extent = float(np.sqrt(np.max(np.sum((gesture[:, None]-gesture[None, :])**2, axis=2))))
    if not np.isfinite(extent) or extent <= 0:
        return None
    low, high = gesture.min(axis=0), gesture.max(axis=0)
    counts, positions = [], []
    for body in bodies:
        other = body.points
        if len(other) < 2 or np.any(other.max(axis=0) < low) or np.any(other.min(axis=0) > high):
            continue
        events = proper_crossings(gesture, other)
        if events:
            counts.append(len(events))
            positions.extend(event['position'] for event in events)
    total = sum(counts)
    dispersion = center_offset = None
    if positions:
        locations = np.asarray(positions, float)
        center = locations.mean(axis=0)
        dispersion = float(np.sqrt(np.mean(np.sum((locations-center)**2, axis=1)))/extent)
        center_offset = float(np.linalg.norm(center-gesture.mean(axis=0))/extent)
    values = (float(max(counts, default=0)), sum(c >= 2 for c in counts)/len(counts) if counts else 0.,
              (total-len(counts))/total if total else 0., float(sum(c >= 4 for c in counts)),
              dispersion, center_offset)
    return dict(zip(FEATURE_NAMES, values))
