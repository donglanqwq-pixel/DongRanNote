"""Research-only existing-ink contacts, separate from intrinsic self intersections.

All paths use page XY. Main arc sampling is 128; one-point ink stays a point.
No minimum contact count or context density gate is imposed.
"""
from dataclasses import dataclass
import numpy as np

from ml_workspace.research.trajectory_geometry import proper_crossings

FEATURE_NAMES = [
    'body_crossings', 'body_crossings_per_relative_length', 'touched_body_objects',
    'touched_body_fraction', 'gesture_body_contact_fraction', 'body_covered_fraction',
    'local_body_length_over_extent', 'nearest_body_gap_over_extent', 'touched_body_dots',
]
CONTACT_RADIUS = .05


def _sample(points, count=128):
    if count not in (64, 128, 256):
        raise ValueError('Sampling count must be 64, 128 or 256')
    p = np.asarray(points, dtype=float)
    if p.ndim != 2 or p.shape[1] != 2 or not len(p) or not np.isfinite(p).all():
        raise ValueError('A body path requires finite nonempty XY points')
    p = p[np.r_[True, np.any(np.diff(p, axis=0) != 0, axis=1)]]
    if len(p) == 1:
        return p, 0.0
    arcs = np.r_[0, np.cumsum(np.linalg.norm(np.diff(p, axis=0), axis=1))]
    if not np.isfinite(arcs).all():
        raise ValueError('Nonfinite body arc length')
    targets = np.linspace(0, arcs[-1], count)
    return np.column_stack([np.interp(targets, arcs, p[:, k]) for k in (0, 1)]), float(arcs[-1])


def _probes(p):
    if len(p) == 1:
        return p, np.zeros(1)
    vectors = np.diff(p, axis=0)
    lengths = np.linalg.norm(vectors, axis=1)
    fractions = np.array([.1, .3, .5, .7, .9])
    return (p[:-1, None, :] + vectors[:, None, :] * fractions[None, :, None]).reshape(-1, 2), np.repeat(lengths / 5, 5)


@dataclass(frozen=True)
class PreparedBody:
    points: np.ndarray
    probes: np.ndarray
    weights: np.ndarray


def prepare_body(points, sample_count=128):
    sampled, raw_length = _sample(points, sample_count)
    if raw_length:
        raw_span = float(np.linalg.norm(np.ptp(np.asarray(points, float), axis=0)))
        sampled_span = float(np.linalg.norm(np.ptp(sampled, axis=0)))
        if sampled_span <= 1e-10*raw_span:
            raise ValueError('Body resampling collapsed; context geometry is unresolved')
    probes, weights = _probes(sampled)
    return PreparedBody(sampled, probes, weights)


def _distances(probes, path):
    """Exact point-to-sampled-segment distances in bounded probe chunks."""
    if len(path) == 1:
        return np.linalg.norm(probes-path[0], axis=1)
    a, v = path[:-1], np.diff(path, axis=0)
    squares = (v*v).sum(axis=1)
    active = squares > 0
    if not active.any():
        return np.linalg.norm(probes-path[0], axis=1)
    a, v, squares = a[active], v[active], squares[active]
    result = []
    for start in range(0, len(probes), 64):
        delta = probes[start:start+64, None, :]-a[None, :, :]
        t = np.clip((delta*v).sum(axis=2)/squares, 0, 1)
        result.append(np.sqrt(np.min(((delta-t[..., None]*v)**2).sum(axis=2), axis=1)))
    return np.concatenate(result)


def _length_in_unit_circle(path, center):
    if len(path) < 2:
        return 0.0
    a, v = path[:-1]-center, np.diff(path, axis=0)
    square = (v*v).sum(axis=1)
    active = square > 0
    a, v, square = a[active], v[active], square[active]
    dot = (a*v).sum(axis=1)
    discriminant = dot*dot-square*((a*a).sum(axis=1)-1)
    hit = discriminant > 0
    if not hit.any():
        return 0.0
    root = np.sqrt(discriminant[hit])
    low = np.maximum(0, (-dot[hit]-root)/square[hit])
    high = np.minimum(1, (-dot[hit]+root)/square[hit])
    return float((np.maximum(0, high-low)*np.sqrt(square[hit])).sum())


def extract_contacts(gesture_points, bodies, sample_count=128):
    """Return soft contacts or None for a degenerate gesture, never a class label.

    bodies are complete prepared polylines from eligible page-local context.
    An empty list is known empty context; a missing context must be handled by
    the caller, rather than passed here as though it were observed empty ink.
    """
    if len(gesture_points) < 2:
        return None
    g, raw_length = _sample(gesture_points, sample_count)
    if len(g) < 2:
        return None
    diameter = float(np.sqrt(np.max(((g[:, None]-g[None, :])**2).sum(axis=2))))
    original = np.asarray(gesture_points, float)
    original_span = float(np.linalg.norm(np.ptp(original, axis=0)))
    if not np.isfinite(diameter) or diameter <= 1e-10*original_span:
        return None
    origin = g[0].copy()
    g = (g-origin)/diameter
    probes, weights = _probes(g)
    relative_length = raw_length/diameter
    minimum_probe = np.full(len(probes), np.inf)
    crossings, touched, dots = 0, 0, 0
    covered_body, total_body, local_length = 0.0, 0.0, 0.0
    nearest = None
    gesture_low, gesture_high = g.min(axis=0), g.max(axis=0)
    for body in bodies:
        p = (body.points-origin)/diameter
        body_weights = body.weights/diameter
        total_body += float(body_weights.sum())
        local_length += _length_in_unit_circle(p, g.mean(axis=0))
        separation = np.maximum(0, np.maximum(gesture_low-p.max(axis=0), p.min(axis=0)-gesture_high))
        lower_bound = float(np.linalg.norm(separation))
        # Proven bbox distance bound: cannot cross/touch or improve nearest gap.
        if lower_bound > CONTACT_RADIUS and nearest is not None and lower_bound >= nearest:
            continue
        events = proper_crossings(g, p) if len(p) > 1 and lower_bound == 0 else []
        crossings += len(events)
        gap = 0.0 if events else float(min(_distances(g, p).min(), _distances(p, g).min()))
        nearest = gap if nearest is None else min(nearest, gap)
        hit = gap <= CONTACT_RADIUS
        touched += int(hit)
        dots += int(hit and not body.weights.any())
        if not hit:
            continue
        minimum_probe = np.minimum(minimum_probe, _distances(probes, p))
        # Complete neighboring stroke lengths form this coverage denominator.
        body_distances = _distances((body.probes-origin)/diameter, g)
        covered_body += float(body_weights[body_distances <= CONTACT_RADIUS].sum())
    gesture_total = float(weights.sum())
    values = [float(crossings), crossings/(1+relative_length), float(touched),
              touched/len(bodies) if bodies else 0.0,
              float(weights[minimum_probe <= CONTACT_RADIUS].sum())/gesture_total if gesture_total else 0.0,
              covered_body/total_body if total_body else 0.0, local_length, nearest, float(dots)]
    return dict(zip(FEATURE_NAMES, values))
