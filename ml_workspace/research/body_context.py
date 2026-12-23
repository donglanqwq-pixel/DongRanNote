"""Read-only v1 notebook geometry and page-local research context queries."""
from __future__ import annotations

from dataclasses import dataclass
import json
import math
from zipfile import ZipFile

import numpy as np


def load_notebook(path, notebook_id=None):
    """Return the selected notebook JSON without changing the source archive."""
    with ZipFile(path, 'r') as archive:
        library = json.loads(archive.read('library.json'))
        ids = library['notebooks']
        if not isinstance(ids, list) or not all(isinstance(i, str) for i in ids):
            raise ValueError('library.notebooks must be an array of notebook IDs')
        if notebook_id is None:
            if len(ids) != 1:
                raise ValueError('An explicit notebook_id is required unless there is one notebook')
            notebook_id = ids[0]
        if notebook_id not in ids:
            raise ValueError('notebook_id is not present in library.notebooks')
        note = json.loads(archive.read(f'notebooks/{notebook_id}.json'))
        if not isinstance(note, dict) or note.get('id') != notebook_id:
            raise ValueError('Notebook JSON identity conflicts with selected archive member')
        return note


def _finite(value, name):
    try:
        number = float(value)
    except (TypeError, ValueError, OverflowError) as exc:
        raise ValueError(f'{name} must be finite') from exc
    if not math.isfinite(number):
        raise ValueError(f'{name} must be finite')
    return number


def _xy(points):
    try:
        result = np.array([[p[0], p[1]] for p in points], dtype=float).reshape(-1, 2)
    except (IndexError, TypeError, ValueError, OverflowError) as exc:
        raise ValueError('Points must contain finite XY pairs') from exc
    if not np.isfinite(result).all():
        raise ValueError('Points must contain finite XY pairs')
    return result


def _default(obj, key, fallback):
    """Match nullable optional fields of NoteObject.fromJson."""
    value = obj.get(key)
    return fallback if value is None else value


def object_points_page(obj):
    """Transform raw local XY samples about the object center, preserving order."""
    points = _xy(_default(obj, 'points', []))
    center = np.array([_finite(_default(obj, 'width', 100), 'width'),
                       _finite(_default(obj, 'height', 100), 'height')]) / 2
    scale = np.array([_finite(_default(obj, 'scaleX', 1), 'scaleX'),
                      _finite(_default(obj, 'scaleY', 1), 'scaleY')])
    position = _xy([_default(obj, 'position', [0, 0])])[0]
    angle = _finite(_default(obj, 'rotation', 0), 'rotation')
    c, s = math.cos(angle), math.sin(angle)
    with np.errstate(over='ignore', invalid='ignore'):
        result = ((points - center) * scale) @ np.array([[c, s], [-s, c]]) + position + center
    if not np.isfinite(result).all():
        raise ValueError('Transformed XY points must be finite')
    return result


@dataclass(frozen=True)
class Stroke:
    object_id: str
    source_index: int
    points: np.ndarray
    bounds: tuple[float, float, float, float]
    locked: bool
    opacity: float


def _bounds(points):
    return (*points.min(axis=0).tolist(), *points.max(axis=0).tolist())


def _annotation_color(color):
    r, g, b = (color >> 16) & 255, (color >> 8) & 255, color & 255
    red = r > 1.3 * g and r > 1.3 * b
    purple = not red and b > 1.15 * g and r > 1.1 * g
    return red or purple


def page_strokes(page, exclude_annotations=False, allowed_ids=None):
    """Extract nonempty ink; color exclusion is opt-in for positive body sources."""
    allowed = None if allowed_ids is None else set(allowed_ids)
    strokes = []
    for index, obj in enumerate(page.get('objects', [])):
        if _default(obj, 'type', 'ink') != 'ink' or not len(_default(obj, 'points', [])):
            continue
        if allowed is not None and obj['id'] not in allowed:
            continue
        if exclude_annotations and _annotation_color(_default(obj, 'color', 0xff243346)):
            continue
        points = object_points_page(obj)
        strokes.append(Stroke(obj['id'], index, points, _bounds(points),
                              _default(obj, 'locked', False),
                              float(np.clip(_finite(_default(obj, 'opacity', 1), 'opacity'), 0, 1))))
    return strokes


class PageContext:
    """Cache stroke bounds once; query complete polylines using bbox intersection."""

    def __init__(self, strokes):
        self.strokes = tuple(strokes)
        self.bounds = np.array([s.bounds for s in self.strokes], dtype=float).reshape(-1, 4)
        self.source_indices = np.array([s.source_index for s in self.strokes], dtype=int)

    def neighbors(self, gesture_points, prefix_count=None, padding_ratio=1.0):
        """Pad by ratio times gesture bbox diagonal; zero diagonal pads by 1 pixel."""
        points = _xy(gesture_points)
        if not len(points):
            raise ValueError('A context query needs at least one gesture point')
        ratio = _finite(padding_ratio, 'padding_ratio')
        if ratio < 0:
            raise ValueError('padding_ratio must be nonnegative')
        xmin, ymin, xmax, ymax = _bounds(points)
        diameter = math.hypot(xmax - xmin, ymax - ymin)
        padding = ratio * diameter if diameter else 1.0
        query = np.array([xmin - padding, ymin - padding, xmax + padding, ymax + padding])
        if not np.isfinite(query).all():
            raise ValueError('Gesture query bounds must be finite')
        mask = ((self.bounds[:, 0] <= query[2]) & (self.bounds[:, 2] >= query[0])
                & (self.bounds[:, 1] <= query[3]) & (self.bounds[:, 3] >= query[1]))
        if prefix_count is not None:
            mask &= self.source_indices < prefix_count
        return [self.strokes[i] for i in np.flatnonzero(mask)]
