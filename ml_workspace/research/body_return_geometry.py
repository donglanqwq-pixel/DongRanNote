"""Differentiate returning across a body from passing a wiggly body once.

One observed continuous gesture, fixed whole-path arc sampling. These four
descriptors are research measurements, not additional erase rules or labels.
"""
import numpy as np

from ml_workspace.research.body_contacts import prepare_body
from ml_workspace.research.trajectory_geometry import proper_crossings

VERSION = 'body_return_arc128_v1'
FEATURE_NAMES = ('body_return_max_opposition', 'body_return_opposition_fraction',
                 'body_return_max_detour', 'body_return_arc_span')


def _position(points, arcs, distance):
    distance = float(np.clip(distance, 0, arcs[-1]))
    segment = min(max(int(np.searchsorted(arcs, distance, side='right')), 1), len(points)-1)
    fraction = (distance-arcs[segment-1])/(arcs[segment]-arcs[segment-1])
    return points[segment-1] + fraction*(points[segment]-points[segment-1])


def extract_body_returns(points, bodies):
    if bodies is None:
        raise ValueError('Unresolved context is not an empty body set')
    try:
        gesture = prepare_body(points).points
    except (ValueError, TypeError):
        return None
    if len(gesture) < 2:
        return None
    # Drop only exact duplicates in the prepared representation; event arcs
    # and local direction probes then refer to the same physical polyline.
    gesture = gesture[np.r_[True, np.any(np.diff(gesture, axis=0) != 0, axis=1)]]
    if len(gesture) < 2:
        return None
    arcs = np.r_[0., np.cumsum(np.linalg.norm(np.diff(gesture, axis=0), axis=1))]
    total, window = arcs[-1], arcs[-1]/127
    low, high = gesture.min(axis=0), gesture.max(axis=0)
    maximum_opposition = maximum_detour = maximum_span = 0.
    opposition_sum = pair_count = 0.
    for body in bodies:
        other = body.points
        if len(other) < 2 or np.any(other.max(axis=0) < low) or np.any(other.min(axis=0) > high):
            continue
        events = proper_crossings(gesture, other)
        if len(events) < 2:
            continue
        distances = np.array([e['arc_a'] for e in events])
        positions = np.array([e['position'] for e in events])
        headings = np.array([_position(gesture, arcs, d+window/2)
                             - _position(gesture, arcs, d-window/2) for d in distances])
        lengths = np.linalg.norm(headings, axis=1)
        directions = headings/np.where(lengths > 0, lengths, 1)[:, None]
        opposite = np.maximum(0., -np.sum(directions[:-1]*directions[1:], axis=1))
        valid = (lengths[:-1] > total*1e-12) & (lengths[1:] > total*1e-12)
        opposite = opposite[valid]
        gaps = np.diff(distances)
        chords = np.linalg.norm(np.diff(positions, axis=0), axis=1)
        detours = np.clip(1-chords/np.where(gaps > 0, gaps, 1), 0, 1)
        detours[gaps <= 0] = 0
        maximum_opposition = max(maximum_opposition, float(opposite.sum()))
        opposition_sum += float(opposite.sum())
        pair_count += len(opposite)
        maximum_detour = max(maximum_detour, float(detours.sum()))
        maximum_span = max(maximum_span, float((distances[-1]-distances[0])/total))
    return dict(zip(FEATURE_NAMES, (maximum_opposition,
                    opposition_sum/pair_count if pair_count else 0., maximum_detour, maximum_span)))
