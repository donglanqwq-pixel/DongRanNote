"""Executable abstract protocol check, NOT a Flutter/Dart implementation test.

Explores interleavings of completed strokes, active pointers, save completion /
failure and a guarded exit. Also reproduces the last-row undo identity failure.
No user data or SDK is read. Run with Python 3 standard library only.
"""
from dataclasses import dataclass, replace
import json


@dataclass(frozen=True)
class State:
    revision: int = 0
    saved: int = 0
    active: int = 0
    pending: int = -1
    error: bool = False
    leaving: bool = False
    exited: bool = False


def transitions(s):
    if s.exited:
        return
    # Up to two simultaneously active cells; same-cell second touch is
    # canceled by the widget and is outside this persistence model.
    if s.active < 2:
        yield 'down', replace(s, active=s.active + 1)
    if s.active:
        yield 'up/change', replace(s, active=s.active - 1, revision=s.revision + 1,
                                  error=False)
        yield 'cancel', replace(s, active=s.active - 1)
    if s.pending < 0 and s.revision != s.saved and (s.leaving or not s.active):
        yield 'start-save', replace(s, pending=s.revision)
    if s.pending >= 0:
        yield 'save-ok', replace(s, saved=s.pending, pending=-1, error=False)
        yield 'save-error', replace(s, pending=-1, error=True)
    if not s.leaving and not s.active:
        yield 'request-exit', replace(s, leaving=True)
    if s.leaving and s.pending < 0:
        if s.active:
            yield 'refuse-active-exit', replace(s, leaving=False)
        elif s.saved == s.revision:
            yield 'exit', replace(s, exited=True)
        elif s.error:
            # Discard is excluded: it requires a distinct explicit user choice.
            yield 'return-to-save', replace(s, leaving=False)


def check_interleavings(depth=14):
    frontier = {State()}
    visited = set(frontier)
    edges = 0
    exits = 0
    for _ in range(depth):
        next_frontier = set()
        for before in frontier:
            for event, after in transitions(before):
                edges += 1
                assert 0 <= after.saved <= after.revision, (before, event, after)
                if after.pending >= 0:
                    assert after.saved <= after.pending <= after.revision
                if after.exited:
                    exits += 1
                    assert not after.active and after.saved == after.revision
                    assert after.pending < 0
                if after not in visited:
                    next_frontier.add(after)
                    visited.add(after)
        frontier = next_frontier
    assert exits > 0 and edges > 100
    return dict(depth=depth, states=len(visited), transitions=edges,
                safe_exit_transitions=exits)


def check_undo_identity():
    original = {'strokes': ['synthetic']}
    placeholder = {'strokes': []}
    # Mirrors the prior failed-change behavior, rebuilding rows from snapshot.
    old_rows = [dict(placeholder)]
    if any(row is placeholder for row in old_rows):
        old_rows.remove(placeholder)
    old_rows.insert(0, original)
    assert len(old_rows) == 2, 'Must reproduce the old extra-blank-row defect'
    # New rollback restores state without replacing the live row reference.
    rows = [placeholder]
    saved = {'strokes': []}
    placeholder.clear()
    placeholder.update(saved)
    rows = [row for row in rows if row is not placeholder]
    rows.insert(0, original)
    assert len(rows) == 1 and rows[0]['strokes'] == ['synthetic']
    return dict(old_behavior_reproduced=True, identity_preserving_model_passed=True)


if __name__ == '__main__':
    print(json.dumps({
        'scope': 'Abstract Python protocol model only; not Dart, widget, browser or performance validation',
        'limitations': [
            'No Flutter event dispatch, timers or renderer',
            'Encode and storage await stages abstracted to one pending save',
            'Force-drain recursion and lifecycle not modeled exactly',
            'Explicit discard excluded; no implementation-equivalence claim',
        ],
        'save_exit': check_interleavings(),
        'last_row_undo': check_undo_identity(),
    }, indent=2))
