"""Intrinsic page-content blocks, built before any erase gesture is considered.

This research partition groups body strokes first. Small/flat marks may attach
afterwards, but cannot join two body blocks. Long thin structural strokes remain
separate. A block is a spatial candidate, not permission to delete its members.
"""
from dataclasses import dataclass
import math
import numpy as np

from ml_workspace.research.scope_geometry import PolylineSet


LOCAL_SUPPORT_RADIUS = 1.5
SHORT_RATIO = .35
STRUCTURE_LENGTH_RATIO = 3.
MAX_BODY_GAP_RATIO = 1.5
MIN_VERTICAL_OVERLAP = .25
MAX_BLOCK_HEIGHT_RATIO = 2.
MARK_GAP_RATIO = .75
BODY_ANGLE_TOLERANCE = 1e-9
BODY_QUANTILE_LOW = .1
BODY_QUANTILE_HIGH = .9


@dataclass(frozen=True)
class ContentBlock:
    members: tuple[str, ...]
    bodies: tuple[str, ...]
    bounds: tuple[float, float, float, float]
    kind: str


@dataclass(frozen=True)
class ContentPartition:
    blocks: tuple[ContentBlock, ...]
    roles: dict[str, str]
    local_scales: dict[str, float]
    tested_edges: int
    height_rejections: int

    def query(self, bounds):
        """Coarse bbox candidates only; does not regroup or authorize deletion."""
        q = np.asarray(bounds, float)
        if q.shape != (4,) or not np.isfinite(q).all() or np.any(q[:2] > q[2:]):
            raise ValueError('Query requires finite ordered bounds')
        return tuple(b for b in self.blocks
                     if b.bounds[0] <= q[2] and b.bounds[2] >= q[0]
                     and b.bounds[1] <= q[3] and b.bounds[3] >= q[1])


def _gap(a, b):
    delta = np.maximum(0., np.maximum(a[:2] - b[2:], b[:2] - a[2:]))
    return float(np.hypot(*delta))


def _reference_scale(extents):
    """Physical extent, rather than stroke count, supplies scale support."""
    positive = np.sort(extents[extents > 0])
    if not len(positive):
        return 0.
    weights = np.sqrt(positive)
    index = np.searchsorted(np.cumsum(weights), weights.sum() * (.5 - 1e-12))
    return float(positive[min(index, len(positive) - 1)])


def _oriented_span(points):
    """Arc-weighted principal axes; inserted collinear samples add no weight."""
    p = points - points[0]
    delta = np.diff(p, axis=0)
    lengths = np.linalg.norm(delta, axis=1)
    total = float(lengths.sum())
    if total == 0:
        return 0., 0.
    middle = (p[:-1] + p[1:]) / 2
    center = (middle * lengths[:, None]).sum(axis=0) / total
    centered = middle - center
    covariance = (np.einsum('i,ij,ik->jk', lengths, centered, centered)
                  + np.einsum('i,ij,ik->jk', lengths, delta, delta) / 12) / total
    _, axes = np.linalg.eigh(covariance)
    spans = np.ptp(p @ axes, axis=0)
    return float(spans.max()), float(spans.min())



def _intrinsic_body_box(points, scale):
    """Locate the turning body without using the current erase gesture."""
    p = np.asarray(points, float)
    box = np.r_[p.min(axis=0), p.max(axis=0)]
    if len(p) < 3 or scale <= 0:
        return box
    delta = np.diff(p, axis=0)
    length = np.hypot(delta[:, 0], delta[:, 1])
    p = p[np.r_[True, length > 0]]
    if len(p) < 3:
        return box
    direction = np.diff(p, axis=0)
    direction /= np.hypot(direction[:, 0], direction[:, 1])[:, None]
    cross = (direction[:-1, 0] * direction[1:, 1]
             - direction[:-1, 1] * direction[1:, 0])
    dot = (direction[:-1] * direction[1:]).sum(axis=1)
    angle = np.arctan2(np.abs(cross), dot)
    angle[angle < BODY_ANGLE_TOLERANCE] = 0.
    total = float(angle.sum())
    if total + BODY_ANGLE_TOLERANCE < math.pi:
        return box
    order = np.argsort(p[1:-1, 1], kind='stable')
    ys = p[1:-1, 1][order]
    cumulative = np.cumsum(angle[order])

    def quantile(fraction):
        threshold = max(0., fraction * total - BODY_ANGLE_TOLERANCE)
        index = np.searchsorted(cumulative, threshold, side='left')
        return float(ys[min(len(ys) - 1, index)])

    low, high = quantile(BODY_QUANTILE_LOW), quantile(BODY_QUANTILE_HIGH)
    height = max(high - low, min(box[3] - box[1], SHORT_RATIO * scale))
    center = (low + high) / 2
    box[1] = max(box[1], center - height / 2)
    box[3] = min(box[3], center + height / 2)
    return box


def partition_content(strokes):
    """Partition finite page-space strokes using geometry alone.

    Each input supplies object_id and points (e.g. body_context.Stroke). IDs only
    identify output members. Colors, order, labels, gestures and delete results
    are not inputs to decisions. Feed rendered centerlines for production parity.
    """
    items = []
    ids = set()
    for stroke in strokes:
        if stroke.object_id in ids:
            raise ValueError('Duplicate object identity')
        ids.add(stroke.object_id)
        p = np.asarray(stroke.points, float)
        if p.ndim != 2 or p.shape[1] != 2 or not len(p) or not np.isfinite(p).all():
            raise ValueError('A content stroke needs finite nonempty XY points')
        b = np.r_[p.min(axis=0), p.max(axis=0)]
        items.append((stroke.object_id, p, b))
    if not items:
        return ContentPartition((), {}, {}, 0, 0)
    # Geometry order makes greedy merge ties independent of object IDs and order.
    items.sort(key=lambda item: tuple(item[2]))
    boxes = np.array([item[2] for item in items])
    sizes = boxes[:, 2:] - boxes[:, :2]
    extents = sizes.max(axis=1)
    page_scale = _reference_scale(extents)
    if page_scale == 0:
        # Separate point-only content has no inferred text scale.
        blocks = tuple(ContentBlock((i,), (), tuple(b), 'mark') for i, _, b in items)
        return ContentPartition(blocks, {i: 'mark' for i, _, _ in items},
                                {i: 0. for i, _, _ in items}, 0, 0)
    spans = [_oriented_span(item[1]) for item in items]
    neighborhoods = []
    for i, box in enumerate(boxes):
        delta = np.maximum(0., np.maximum(boxes[:, :2] - box[2:],
                                         box[:2] - boxes[:, 2:]))
        distance = np.hypot(delta[:, 0], delta[:, 1])
        neighborhoods.append(np.flatnonzero(
            (extents > 0) &
            (distance <= LOCAL_SUPPORT_RADIUS * np.maximum(extents[i], extents))
        ).tolist())

    def estimate(excluded):
        result = []
        for i, neighbors in enumerate(neighborhoods):
            support = [extents[j] for j in neighbors if j not in excluded]
            # An isolated stroke retains its own size; distant text never fills
            # an arbitrary neighbor-count quota.
            result.append(_reference_scale(np.array(support)) if support
                          else (extents[i] if extents[i] > 0 else page_scale))
        return np.array(result)

    def is_structure(i, scale):
        long, short = spans[i]
        return (long > STRUCTURE_LENGTH_RATIO * scale + 1e-10 * page_scale
                and short <= SHORT_RATIO * long + 1e-10 * page_scale)

    preliminary = estimate(set())
    structural = {i for i, scale in enumerate(preliminary) if is_structure(i, scale)}
    # Structural lines may be near many letters. Once identified, they cannot
    # enlarge the letters' local text-size estimate.
    scales = estimate(structural)
    roles = []
    for i, ((w, h), size, scale) in enumerate(zip(sizes, extents, scales)):
        if i in structural or is_structure(i, scale):
            roles.append('structure')
        elif size < SHORT_RATIO * scale or h < SHORT_RATIO * scale:
            roles.append('mark')
        else:
            roles.append('body')
    body_boxes = np.array([_intrinsic_body_box(item[1], scale)
                           for item, scale in zip(items, scales)])
    body_sizes = body_boxes[:, 2:] - body_boxes[:, :2]
    bodies = [i for i, role in enumerate(roles) if role == 'body']
    parents = list(range(len(items)))
    groups = {i: [i] for i in bodies}

    def root(i):
        while parents[i] != i:
            parents[i] = parents[parents[i]]
            i = parents[i]
        return i

    edges = []
    for pos, i in enumerate(bodies):
        a = body_boxes[i]
        for j in bodies[pos + 1:]:
            b = body_boxes[j]
            scale = min(scales[i], scales[j])
            overlap = min(a[3], b[3]) - max(a[1], b[1])
            if overlap >= 0 and min(a[2], b[2]) >= max(a[0], b[0]):
                # Coincident bodies must join before competing with other ink.
                priority = -2. if np.array_equal(a, b) else -1.
                edges.append((priority, i, j))
                continue
            gap = max(0., max(a[0], b[0]) - min(a[2], b[2]))
            if (overlap < MIN_VERTICAL_OVERLAP * min(body_sizes[i, 1], body_sizes[j, 1])
                    or gap > MAX_BODY_GAP_RATIO * scale):
                continue
            center_gap = abs((a[1] + a[3] - b[1] - b[3]) / 2)
            edges.append(((gap + center_gap) / scale, i, j))
    rejected = 0
    atomic_owner = None
    atomic_heights = {}

    def edge_key(edge):
        priority, i, j = edge
        endpoints = sorted(tuple(boxes[k]) + tuple(body_boxes[k]) for k in (i, j))
        return (priority, *endpoints)

    for priority, i, j in sorted(edges, key=edge_key):
        if priority >= 0 and atomic_owner is None:
            # Freeze local components before row merging. A multi-stroke glyph
            # contributes one height, rather than many short-stroke votes.
            atomic_owner = {k: root(k) for k in bodies}
            atomic_heights = {
                k: float(body_boxes[g, 3].max() - body_boxes[g, 1].min())
                for k, g in groups.items()
            }
        a, b = root(i), root(j)
        if a == b:
            continue
        merged = groups[a] + groups[b]
        height = float(body_boxes[merged, 3].max() - body_boxes[merged, 1].min())
        if priority < 0:
            median = float(np.median(sizes[merged, 1]))
        else:
            atoms = {atomic_owner[m] for m in merged}
            median = float(np.median([atomic_heights[k] for k in atoms]))
        if height > MAX_BLOCK_HEIGHT_RATIO * median + 1e-10 * page_scale:
            rejected += 1
            continue
        parents[b] = a
        groups[a] = merged
        del groups[b]
    body_groups = list(groups.values())
    attachments = [[] for _ in body_groups]
    paths = {}
    for i, role in enumerate(roles):
        if role != 'mark':
            continue
        candidates = []
        for k, group in enumerate(body_groups):
            median = float(np.median(sizes[group, 1]))
            box = np.r_[boxes[group, :2].min(axis=0), boxes[group, 2:].max(axis=0)]
            if (max(box[3], boxes[i, 3]) - min(box[1], boxes[i, 1])
                    > MAX_BLOCK_HEIGHT_RATIO * median):
                continue
            allowed = MARK_GAP_RATIO * min(scales[i], float(np.median(scales[group])))
            near = [(j, _gap(boxes[i], boxes[j])) for j in group]
            near = [(j, gap) for j, gap in near if gap <= allowed]
            distance = math.inf
            for j, lower_bound in sorted(near, key=lambda pair: pair[1]):
                if lower_bound > distance:
                    continue
                if j not in paths:
                    paths[j] = PolylineSet([items[j][1]])
                distance = min(distance, paths[j].minimum_distance(items[i][1]))
            if distance <= allowed:
                candidates.append((distance, k))
        candidates.sort()
        if candidates and (len(candidates) == 1 or
                           candidates[1][0] - candidates[0][0] > 1e-9 * page_scale):
            attachments[candidates[0][1]].append(i)
    attached = {i for group in attachments for i in group}
    result = []
    for group, marks in zip(body_groups, attachments):
        members = sorted(group + marks)
        box = np.r_[boxes[members, :2].min(axis=0), boxes[members, 2:].max(axis=0)]
        result.append(ContentBlock(tuple(items[i][0] for i in members),
                                   tuple(items[i][0] for i in sorted(group)),
                                   tuple(map(float, box)), 'body'))
    for i, role in enumerate(roles):
        if role != 'body' and i not in attached:
            result.append(ContentBlock((items[i][0],), (), tuple(map(float, boxes[i])), role))
    result.sort(key=lambda block: block.bounds)
    return ContentPartition(tuple(result), {items[i][0]: role for i, role in enumerate(roles)},
                            {items[i][0]: float(scale) for i, scale in enumerate(scales)},
                            len(edges), rejected)
