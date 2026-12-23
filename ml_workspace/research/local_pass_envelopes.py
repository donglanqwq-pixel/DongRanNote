"""Research-only support from adjacent qualified passes of one observed path.

Uses the production length-weighted motion axis and reversal amplitude recipe.
No purple geometry, fit, runtime decision, or synthetic closure between pages.
"""
import math
import numpy as np

from ml_workspace.research.scope_geometry import PolygonRegion, _path

VERSION = 'adjacent_qualified_pass_envelopes_v1'


def convex_hull(points):
    """Monotone-chain hull; collinear subdivisions cannot change its region."""
    ordered = sorted(set(map(tuple, _path(points))))
    if len(ordered) < 3:
        return None
    def cross(a, b, c):
        return (b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0])
    halves = []
    for sequence in (ordered, ordered[::-1]):
        half = []
        for point in sequence:
            while len(half) >= 2 and cross(half[-2], half[-1], point) <= 0:
                half.pop()
            half.append(point)
        halves.append(half[:-1])
    hull = np.asarray(halves[0]+halves[1], float)
    return hull if len(hull) >= 3 else None


class LocalPassEnvelopes:
    def __init__(self, points, glyph_scale):
        raw = _path(points)
        if not math.isfinite(glyph_scale) or glyph_scale <= 0:
            raise ValueError('Expected positive glyph scale')
        raw = raw[np.r_[True, np.any(raw[1:] != raw[:-1], axis=1)]]
        if len(raw) < 2:
            raise ValueError('Unobserved motion axis')
        self.origin = raw[0].copy()
        self.scale = float(np.max(np.abs(raw-self.origin)))
        path = (raw-self.origin)/self.scale
        vectors = np.diff(path, axis=0)
        lengths = np.linalg.norm(vectors, axis=1)
        cosine = float(((vectors[:, 0]**2-vectors[:, 1]**2)/lengths).sum())
        sine = float((2*vectors[:, 0]*vectors[:, 1]/lengths).sum())
        self.concentration = math.hypot(cosine, sine)/float(lengths.sum())
        if self.concentration < .75:
            raise ValueError('Motion axis is not qualified')
        angle = .5*math.atan2(sine, cosine)
        axis = np.array([math.cos(angle), math.sin(angle)])
        projected = path @ axis
        amplitude = min(.45*float(np.ptp(projected)), 4*glyph_scale/self.scale)
        if amplitude <= 0:
            raise ValueError('No qualified pass span')
        self.minimum_pass_span = amplitude*self.scale
        direction = 0
        low = high = 0
        turns = [0]
        for i in range(1, len(path)):
            value = projected[i]
            if direction <= 0 and value <= projected[low]:
                low = i
            if direction >= 0 and value >= projected[high]:
                high = i
            if direction <= 0 and value-projected[low] >= amplitude:
                if direction < 0:
                    turns.append(low)
                direction, high = 1, i
            elif direction >= 0 and projected[high]-value >= amplitude:
                if direction > 0:
                    turns.append(high)
                direction, low = -1, i
        if turns[-1] != len(path)-1:
            turns.append(len(path)-1)
        passes = [path[a:b+1] for a, b in zip(turns[:-1], turns[1:])]
        qualified = [float(np.ptp(p @ axis)) >= amplitude-1e-12 for p in passes]
        self.qualified_passes = sum(qualified)
        self.regions = []
        for i in range(len(passes)-1):
            if not (qualified[i] and qualified[i+1]):
                continue  # Never bridge a skipped, unqualified pass.
            hull = convex_hull(np.vstack([passes[i], passes[i+1]]))
            if hull is not None:
                self.regions.append(PolygonRegion(hull))
        hull = convex_hull(path)
        self.global_region = PolygonRegion(hull) if hull is not None else None

    def measure(self, body):
        path = (_path(body)-self.origin)/self.scale
        center = (path.min(axis=0)+path.max(axis=0))/2
        total = inside = 0.
        for start, end in zip(path[:-1], path[1:]):
            length = float(np.linalg.norm(end-start))
            if not length:
                continue
            intervals = sorted(interval for region in self.regions
                               for interval in region.interior_intervals(start, end))
            covered, right = 0., 0.
            for lo, hi in intervals:
                covered += max(0., hi-max(right, lo))
                right = max(right, hi)
            total += length
            inside += covered*length
        local = inside/total if total else float(any(r.contains(path[0]) for r in self.regions))
        return dict(local_interior_arc_ratio=local,
                    global_arc_ratio=self.global_region.relation(path)['inside_ratio']
                    if self.global_region else 0.,
                    local_center=any(r.contains(center) for r in self.regions),
                    global_center=self.global_region.contains(center)
                    if self.global_region else False,
                    qualified_passes=self.qualified_passes,
                    adjacent_envelopes=len(self.regions))
