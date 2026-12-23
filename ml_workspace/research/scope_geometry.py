"""Finite-polyline geometry for weak-scope research, in input coordinate units.

Polygon fill uses even-odd parity, including its boundary. Coverage deliberately
uses five midpoint probes per original segment; unlike polygon clipping it is an
approximation and can change when the same segment is subdivided.
"""
import math
import numpy as np

EPS = 1e-9
# _cuts permits EPS of extension at each of two segment endpoints.
_BBOX_PADDING = 2*EPS
_BLOCK = 128


def _path(points):
    try:
        p = np.asarray(points, dtype=float)
    except (ValueError, TypeError) as exc:
        raise ValueError('Expected a finite nonempty Nx2 path') from exc
    if p.ndim != 2 or p.shape[1] != 2 or not len(p) or not np.isfinite(p).all():
        raise ValueError('Expected a finite nonempty Nx2 path')
    return p.copy()


def _point(point):
    p = np.asarray(point, dtype=float)
    if p.shape != (2,) or not np.isfinite(p).all():
        raise ValueError('Expected a finite 2D point')
    return p


def _cross(a, b):
    return a[..., 0]*b[..., 1] - a[..., 1]*b[..., 0]


def _lengths(p):
    v = np.diff(p, axis=0)
    return np.hypot(v[:, 0], v[:, 1])


def _distances(points, starts, ends):
    """Bounded point/segment blocks; zero-length segments represent dots."""
    result = np.full(len(points), np.inf)
    for i in range(0, len(points), _BLOCK):
        q = points[i:i+_BLOCK]
        best = np.full(len(q), np.inf)
        for j in range(0, len(starts), _BLOCK):
            a, b = starts[j:j+_BLOCK], ends[j:j+_BLOCK]
            v = b-a
            lengths = np.hypot(v[:, 0], v[:, 1])
            unit = v/np.where(lengths > 0, lengths, 1)[:, None]
            delta = q[:, None, :]-a[None, :, :]
            along = np.clip(np.sum(delta*unit[None, :, :], axis=2), 0, lengths)
            residual = delta-along[..., None]*unit[None, :, :]
            best = np.minimum(best, np.hypot(residual[..., 0], residual[..., 1]).min(axis=1))
        result[i:i+len(q)] = best
    return result


def _cuts(a, b, c, d):
    """Intersection parameters on ab, including collinear overlap endpoints."""
    r, s = b-a, d-c
    lr, ls = math.hypot(*r), math.hypot(*s)
    if lr == 0:
        return []
    if ls == 0:
        t = float(np.dot(c-a, r/lr)/lr)
        if -EPS/lr <= t <= 1+EPS/lr and abs(_cross(c-a, r/lr)) <= EPS:
            return [float(np.clip(t, 0, 1))]
        return []
    ru, su = r/lr, s/ls
    den = float(_cross(ru, su))
    if abs(den) > EPS:
        t = float(_cross(c-a, su)/den/lr)
        u = float(_cross(c-a, ru)/den/ls)
        if -EPS/lr <= t <= 1+EPS/lr and -EPS/ls <= u <= 1+EPS/ls:
            return [float(np.clip(t, 0, 1))]
    elif abs(_cross(c-a, ru)) <= EPS:
        t0, t1 = sorted([float(np.dot(c-a, ru)/lr), float(np.dot(d-a, ru)/lr)])
        lo, hi = max(0., t0), min(1., t1)
        if lo <= hi+EPS/lr:
            return [float(np.clip(lo, 0, 1)), float(np.clip(hi, 0, 1))]
    return []


class PolygonRegion:
    def __init__(self, points):
        p = _path(points)
        p = p[np.r_[True, np.any(p[1:] != p[:-1], axis=1)]]
        if len(p) > 1 and np.array_equal(p[-1], p[0]):
            p = p[:-1]
        if len(np.unique(p, axis=0)) < 3:
            raise ValueError('Polygon needs three distinct noncollinear points')
        self._origin = p[0].copy()
        self._scale = float(np.max(np.abs(p-self._origin)))
        if not math.isfinite(self._scale) or self._scale == 0:
            raise ValueError('Polygon has invalid extent')
        q = (p-self._origin)/self._scale
        axis = q[np.argmax(np.hypot(q[:, 0], q[:, 1]))]
        if np.max(np.abs(_cross(q, axis/math.hypot(*axis)))) <= EPS:
            raise ValueError('Polygon needs three distinct noncollinear points')
        self._a, self._b = q, np.roll(q, -1, axis=0)
        self._edge_min = np.minimum(self._a, self._b)
        self._edge_max = np.maximum(self._a, self._b)
        self._min, self._max = q.min(axis=0), q.max(axis=0)

    def _boundary(self, q):
        return bool(_distances(q[None, :], self._a, self._b)[0] <= EPS)

    def _contains(self, q):
        if self._boundary(q):
            return True
        a, b = self._a, self._b
        active = (a[:, 1] > q[1]) != (b[:, 1] > q[1])
        a, b = a[active], b[active]
        x = a[:, 0] + (q[1]-a[:, 1])*(b[:, 0]-a[:, 0])/(b[:, 1]-a[:, 1])
        return bool(np.count_nonzero(x > q[0]) % 2)

    def contains(self, point):
        return self._contains((_point(point)-self._origin)/self._scale)

    def interior_intervals(self, start, end):
        """Exact open-interior intervals along one segment; a boundary graze is not a target."""
        a = (_point(start)-self._origin)/self._scale
        b = (_point(end)-self._origin)/self._scale
        cuts = [0., 1.]
        candidates = (np.all(self._edge_max >= np.minimum(a, b)-_BBOX_PADDING, axis=1)
                      & np.all(self._edge_min <= np.maximum(a, b)+_BBOX_PADDING, axis=1))
        for c, d in zip(self._a[candidates], self._b[candidates]):
            cuts.extend(_cuts(a, b, c, d))
        cuts = sorted(set(cuts))
        return [(lo, hi) for lo, hi in zip(cuts[:-1], cuts[1:])
                if hi > lo and not self._boundary(a+(b-a)*((lo+hi)/2))
                and self._contains(a+(b-a)*((lo+hi)/2))]

    def contains_interior(self, point):
        q = (_point(point)-self._origin)/self._scale
        return not self._boundary(q) and self._contains(q)

    def relation(self, path):
        p = (_path(path)-self._origin)/self._scale
        lengths = _lengths(p)
        total = float(lengths.sum())
        if (np.any(p.max(axis=0) < self._min-_BBOX_PADDING)
                or np.any(p.min(axis=0) > self._max+_BBOX_PADDING)):
            return {'inside_length': 0., 'total_length': total*self._scale,
                    'inside_ratio': 0., 'boundary_touched': False}
        touched = bool(np.any(_distances(p, self._a, self._b) <= EPS))
        segment_cuts = []
        for a, b, length in zip(p[:-1], p[1:], lengths):
            cuts = [0., 1.]
            if length:
                candidates = (np.all(self._edge_max >= np.minimum(a, b)-_BBOX_PADDING, axis=1)
                              & np.all(self._edge_min <= np.maximum(a, b)+_BBOX_PADDING, axis=1))
                for c, d in zip(self._a[candidates], self._b[candidates]):
                    hits = _cuts(a, b, c, d)
                    touched = touched or bool(hits)
                    cuts.extend(hits)
            segment_cuts.append(sorted(set(cuts)))
        if not touched:
            inside = total if self._contains(p[0]) else 0.
            return {'inside_length': inside*self._scale, 'total_length': total*self._scale,
                    'inside_ratio': inside/total if total else float(self._contains(p[0])),
                    'boundary_touched': False}
        inside = 0.
        for a, b, length, cuts in zip(p[:-1], p[1:], lengths, segment_cuts):
            if length == 0:
                continue
            for lo, hi in zip(cuts[:-1], cuts[1:]):
                if self._contains(a+(b-a)*((lo+hi)/2)):
                    inside += (hi-lo)*length
        return {'inside_length': inside*self._scale,
                'total_length': total*self._scale,
                'inside_ratio': min(1., max(0., inside/total)) if total else float(self._contains(p[0])),
                'boundary_touched': bool(touched)}


class PolylineSet:
    def __init__(self, paths):
        paths = [_path(p) for p in paths]
        self._origin = paths[0][0].copy() if paths else np.zeros(2)
        self._scale = max((float(np.max(np.abs(p-self._origin))) for p in paths), default=1.) or 1.
        if not math.isfinite(self._scale):
            raise ValueError('Polyline set has invalid extent')
        starts, ends = [], []
        for p in paths:
            p = (p-self._origin)/self._scale
            starts.extend(p[:-1] if len(p) > 1 else p)
            ends.extend(p[1:] if len(p) > 1 else p)
        self._a = np.asarray(starts, float).reshape(-1, 2)
        self._b = np.asarray(ends, float).reshape(-1, 2)
        self._edge_min = np.minimum(self._a, self._b)
        self._edge_max = np.maximum(self._a, self._b)

    def distances(self, points):
        p = _path(points)
        return _distances((p-self._origin)/self._scale, self._a, self._b)*self._scale

    def minimum_distance(self, path):
        p = (_path(path)-self._origin)/self._scale
        if not len(self._a):
            return math.inf
        best = float(_distances(p, self._a, self._b).min())
        if len(p) > 1:
            best = min(best, float(_distances(self._a, p[:-1], p[1:]).min()),
                       float(_distances(self._b, p[:-1], p[1:]).min()))
            for a, b in zip(p[:-1], p[1:]):
                candidates = (np.all(self._edge_max >= np.minimum(a, b)-_BBOX_PADDING, axis=1)
                              & np.all(self._edge_min <= np.maximum(a, b)+_BBOX_PADDING, axis=1))
                for c, d in zip(self._a[candidates], self._b[candidates]):
                    if _cuts(a, b, c, d):
                        return 0.
        return best*self._scale

    def coverage(self, path, radius):
        p = _path(path)
        try:
            radius = float(radius)
        except (TypeError, ValueError) as exc:
            raise ValueError('Radius must be finite and nonnegative') from exc
        if not math.isfinite(radius) or radius < 0:
            raise ValueError('Radius must be finite and nonnegative')
        lengths = _lengths(p)
        total = float(lengths.sum())
        if total == 0:
            return float(self.distances(p[:1])[0] <= radius)
        fractions = np.array([.1, .3, .5, .7, .9])
        active = lengths > 0
        probes = (p[:-1][active, None, :]
                  + np.diff(p, axis=0)[active, None, :]*fractions[None, :, None]).reshape(-1, 2)
        weights = np.repeat(lengths[active]/5, 5)
        fraction = float(weights[self.distances(probes) <= radius].sum())/total
        return min(1., max(0., fraction))


def length_in_box(path, box):
    """Exact Liang-Barsky arc length inside a closed axis-aligned rectangle."""
    p = _path(path)
    box = np.asarray(box, dtype=float)
    if box.shape != (4,) or not np.isfinite(box).all() or np.any(box[:2] > box[2:]):
        raise ValueError('Expected finite ordered [xmin, ymin, xmax, ymax]')
    origin = box[:2]
    scale = max(float(np.max(np.abs(box[2:]-origin))), float(np.max(np.abs(p-origin)))) or 1.
    p, bounds = (p-origin)/scale, (box-origin[[0, 1, 0, 1]])/scale
    result = 0.
    for a, b in zip(p[:-1], p[1:]):
        v = b-a
        lo, hi = 0., 1.
        for k in (0, 1):
            if v[k] == 0:
                if a[k] < bounds[k] or a[k] > bounds[k+2]:
                    hi = -1.
                    break
            else:
                t0, t1 = sorted(((bounds[k]-a[k])/v[k], (bounds[k+2]-a[k])/v[k]))
                lo, hi = max(lo, t0), min(hi, t1)
        if hi > lo:
            result += (hi-lo)*math.hypot(*v)
    return result*scale
