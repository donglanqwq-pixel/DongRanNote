#!/usr/bin/env python3
"""Local-only aggregate diagnostics. Never upload data or choose a filter."""
import argparse
import collections
import json
import math
from pathlib import Path

MAX_BYTES = 16 * 1024 * 1024
MAX_EVENTS = 12000


def number(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise ValueError('Expected a finite number')
    try:
        finite = math.isfinite(value)
    except OverflowError as error:
        raise ValueError('Numeric value exceeds supported range') from error
    if not finite:
        raise ValueError('Expected a finite number')
    return value


def nonnegative(value):
    if number(value) < 0:
        raise ValueError('Expected a nonnegative number')
    return value


def integer(value):
    if isinstance(value, bool) or not isinstance(value, int) or not 0 <= value <= 2**53-1:
        raise ValueError('Expected a nonnegative safe integer')
    return value


def vector(value, size):
    if not isinstance(value, list) or len(value) != size:
        raise ValueError('Invalid vector')
    return [number(x) for x in value]


def stats(values):
    values = sorted(number(value) for value in values)
    if not values:
        return {'count': 0, 'median': None, 'p95': None, 'max': None}
    def percentile(q):
        pos = (len(values) - 1) * q
        lo = int(pos)
        return values[lo] * (1-(pos-lo)) + values[min(lo + 1, len(values)-1)] * (pos-lo)
    return {'count': len(values), 'median': percentile(.5), 'p95': percentile(.95), 'max': values[-1]}


def target_view(event):
    x, y, scale, angle = vector(event['start_view'], 4)
    factor = number(event['scale_factor'])
    if scale <= 0 or factor <= 0:
        raise ValueError('Scale must be positive')
    fx, fy = vector(event['focal'], 2)
    sx, sy = vector(event['start_focal'], 2)
    delta = number(event['rotation_delta'])
    # Preserve the same focal document point, without application clamps/snaps.
    dx, dy = sx-x, sy-y
    c, s = math.cos(delta), math.sin(delta)
    result = tuple(number(v) for v in (fx-factor*(c*dx-s*dy), fy-factor*(s*dx+c*dy), scale*factor, angle+delta))
    if result[2] <= 0:
        raise ValueError('Target scale underflow')
    return result


class InputBoundaries:
    """Observed lifecycle rows, without inferring commits or display latency."""

    def __init__(self):
        self.phases = collections.Counter()
        self.devices = collections.Counter()
        self.missing_fields = collections.Counter()
        self.failed_handlers = self.rejected = self.blocked = 0
        self.sequences = []
        self.current = {}

    def add(self, event):
        phase, device = event['phase'], event['device']
        actions = ('begin', 'update', 'commit', 'cancel', 'tap', 'undo', 'redo')
        if phase not in ('down', 'down-result', 'up', 'cancel', 'action-rejected',
                         *(f'action-{action}' for action in actions)):
            raise ValueError('Invalid input boundary phase')
        if device not in ('stylus', 'touch', 'mouse'):
            raise ValueError('Invalid input boundary device')
        for key in ('pointer', 'event_us', 'samples', 'objects_before', 'objects_after'):
            if key in event:
                integer(event[key])
        for key in ('handler_completed', 'blocked', 'owns_input'):
            if key in event and not isinstance(event[key], bool):
                raise ValueError(f'Invalid input boundary {key}')
        for key in ('tool', 'rejection_reason'):
            if key in event and (not isinstance(event[key], str) or not event[key]):
                raise ValueError(f'Invalid input boundary {key}')
        if phase in ('down', 'up', 'cancel'):
            expected = ('pointer', 'event_us')
        elif phase == 'down-result':
            expected = ('pointer', 'handler_completed', 'blocked', 'owns_input')
        elif phase == 'action-rejected':
            expected = ('tool', 'rejection_reason')
        else:
            expected = ('tool', 'samples', 'objects_before', 'objects_after', 'handler_completed')
        missing = [key for key in expected if key not in event]
        self.missing_fields.update(missing)
        self.phases[phase] += 1
        self.devices[device] += 1
        self.failed_handlers += event.get('handler_completed') is False
        self.rejected += phase == 'action-rejected'
        self.blocked += phase == 'down-result' and event.get('blocked') is True
        pointer = event.get('pointer')
        key = (event['canvas'], device, pointer)
        # Pointerless actions cannot be assigned to a contact. Keep each visible.
        if pointer is None or phase == 'down' or key not in self.current:
            sequence = {'canvas': event['canvas'], 'device': device,
                        'pointer': pointer, 'rows': []}
            self.sequences.append(sequence)
            if pointer is not None:
                self.current[key] = sequence
        else:
            sequence = self.current[key]
        row = {'seq': event['seq'], 'phase': phase}
        for field in ('handler_completed', 'blocked', 'owns_input'):
            if field in event:
                row[field] = event[field]
        if missing:
            row['missing_fields'] = missing
        sequence['rows'].append(row)

    def summary(self):
        for sequence in self.sequences:
            phases = {row['phase'] for row in sequence['rows']}
            if sequence['pointer'] is None:
                sequence['missing_observations'] = ['pointer-association']
            else:
                sequence['missing_observations'] = [
                    name for name, present in (
                        ('down', 'down' in phases),
                        ('down-result', 'down-result' in phases),
                        ('up-or-cancel', bool(phases & {'up', 'cancel'}))) if not present]
        return {'phases': dict(self.phases), 'devices': dict(self.devices),
                'failed_handlers': self.failed_handlers, 'rejected_actions': self.rejected,
                'blocked_down_results': self.blocked, 'missing_fields': dict(self.missing_fields),
                'sequences': self.sequences}


def analyze(data):
    if not isinstance(data, dict) or data.get('schema') != 'dongran.gesture-audit.v1':
        raise ValueError('Unsupported audit schema')
    events = data.get('events')
    if not isinstance(events, list) or len(events) > MAX_EVENTS:
        raise ValueError('Invalid event count')
    dropped = integer(data.get('dropped', 0))
    previous_seq = previous_time = -1
    sessions, targets = {}, {}
    types = collections.Counter()
    operations = collections.defaultdict(lambda: {'elapsed_us': [], 'object_delta': [], 'failed': 0})
    frames = collections.defaultdict(list)
    gaps, displacement, scale_error, angle_error = [], [], [], []
    orphan = 0
    completed = cancelled = starts = 0
    first_time = None
    frame_numbers = set()
    boundaries = InputBoundaries()
    for event in events:
        if not isinstance(event, dict):
            raise ValueError('Invalid event')
        seq, time = integer(event['seq']), nonnegative(event['t_us'])
        if seq <= previous_seq or time < previous_time:
            raise ValueError('Sequence or receive time is not monotonic')
        if previous_seq >= 0 and seq != previous_seq+1:
            raise ValueError('Unexpected internal sequence gap')
        first_time = time if first_time is None else first_time
        previous_seq, previous_time = seq, time
        kind = event.get('type')
        if kind not in ('start', 'touch', 'target', 'applied', 'end', 'operation', 'frame', 'input-boundary'):
            raise ValueError('Unknown event type')
        types[kind] += 1
        if kind == 'frame':
            if event.get('scope') != 'engine-global-delayed-batch':
                raise ValueError('Unsupported frame scope')
            if 'frame_number' in event:
                n = integer(event['frame_number'])
                if n in frame_numbers:
                    raise ValueError('Duplicate frame number')
                frame_numbers.add(n)
            for key in ('build_us', 'raster_us', 'total_us'):
                frames[key].append(nonnegative(event[key]))
            continue
        canvas = integer(event['canvas'])
        if kind == 'input-boundary':
            boundaries.add(event)
        elif kind == 'start':
            starts += 1
            sessions[canvas] = {'end': None, 'last_touch': None}
            targets.pop(canvas, None)
        elif kind == 'operation':
            name = event['operation']
            if name not in ('partialErase', 'wholeErase', 'scribbleErase', 'scribbleIntent', 'scribblePipeline') or not isinstance(event['completed'], bool):
                raise ValueError('Invalid operation')
            o = operations[name]
            o['elapsed_us'].append(nonnegative(event['duration_us']))
            o['object_delta'].append(integer(event['objects_after']) - integer(event['objects_before']))
            o['failed'] += not event['completed']
        elif canvas not in sessions:
            orphan += 1
        elif kind == 'end':
            if not isinstance(event['cancelled'], bool):
                raise ValueError('Invalid end state')
            sessions[canvas]['end'] = time
            completed += 1
            cancelled += event['cancelled']
        elif kind == 'touch':
            # Only receive-clock gaps; pointer timestamps are a separate clock.
            session = sessions[canvas]
            if session['last_touch'] is not None:
                gaps.append(time-session['last_touch'])
            session['last_touch'] = time
        elif kind == 'target':
            targets[canvas] = (time, target_view(event))
        elif kind == 'applied':
            end = sessions[canvas]['end']
            if canvas not in targets or (end is not None and time-end > 300000):
                orphan += 1
                continue
            _, target = targets[canvas]
            applied = vector(event['view'], 4)
            if applied[2] <= 0:
                raise ValueError('Scale must be positive')
            displacement.append(math.hypot(applied[0]-target[0], applied[1]-target[1]))
            scale_error.append(abs(math.log(applied[2])-math.log(target[2])))
            angle_error.append(abs(math.atan2(math.sin(applied[3]-target[3]), math.cos(applied[3]-target[3]))))
    warnings = ['Target/applied differences include intentional clamps, angle snapping and animation; they are not measured input latency.',
                'Frames are engine-global delayed batches, never attributed to individual gestures.',
                'No filter selection, human intent inference or real-device acceptance is performed.']
    if dropped or (events and events[0]['seq'] != 0):
        warnings.append('Recording is truncated; retained rows may begin mid-gesture.')
    if not frames:
        warnings.append('No frame timings available; this does not mean zero rendering latency.')
    if boundaries.phases:
        warnings.append('Input boundary sequences report retained observations only; missing rows may reflect truncation or an unfinished contact. Pointerless actions are unassociated. Action rows do not establish a saved stroke or display latency.')
    return {'schema': 'dongran.gesture-audit-summary.v1', 'events': len(events), 'dropped': dropped,
            'receive_span_us': 0 if first_time is None else previous_time-first_time,
            'event_types': dict(types), 'sessions': {'starts': starts, 'ends': completed, 'cancelled': cancelled,
            'open_at_end': sum(s['end'] is None for s in sessions.values()), 'orphan_rows': orphan},
            'touch_receive_gap_us': stats(gaps), 'target_applied': {'translation_difference_px': stats(displacement),
            'absolute_log_scale_ratio': stats(scale_error), 'rotation_difference_rad': stats(angle_error)},
            'operations': {name: {'elapsed_us': stats(o['elapsed_us']), 'object_delta': stats(o['object_delta']),
            'failed_calls': o['failed']} for name, o in operations.items()},
            'global_frame_timings': {key: stats(value) for key, value in frames.items()},
            'input_boundaries': boundaries.summary(), 'warnings': warnings}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('input', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if args.input.resolve() == args.output.resolve():
        parser.error('Output must not overwrite the input recording')
    try:
        with args.input.open('rb') as stream:
            raw = stream.read(MAX_BYTES+1)
        if len(raw) > MAX_BYTES:
            raise ValueError('Input exceeds 16 MiB')
        summary = analyze(json.loads(raw))
        encoded = json.dumps(summary, ensure_ascii=False, indent=2, allow_nan=False) + '\n'
        # Exclusive output creation preserves prior reports on accidental retries.
        with args.output.open('x', encoding='utf-8') as stream:
            stream.write(encoded)
    except (ValueError, KeyError, TypeError, OSError) as error:
        parser.exit(2, f'Cannot analyze audit: {error}\n')


if __name__ == '__main__':
    main()
