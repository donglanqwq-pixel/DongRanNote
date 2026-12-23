"""Compare design input metadata with the last observed snapshot; never edit inputs."""
import argparse
import json
import sys
from pathlib import Path


def main():
    sys.stdout.reconfigure(encoding='utf-8')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--editor-file', type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    source = root / 'docs/Pencil'
    paths = list(source.glob('*.md')) + list(source.glob('*.pen'))
    delivery = source / '成品/UISketch'
    paths += list(delivery.rglob('*.png'))
    paths += list(delivery.glob('*.md')) + list(delivery.glob('*.pen'))
    if args.editor_file:
        paths.append(args.editor_file)
    current = {}
    for path in sorted(paths):
        if path.is_file():
            stat = path.stat()
            current[str(path)] = {'bytes': stat.st_size, 'mtime_ns': stat.st_mtime_ns}
    if not current:
        raise SystemExit('Design inputs missing; no snapshot updated.')
    record = root / 'artifacts/reports/legacy-build-root/pencil-design-state.json'
    previous = json.loads(record.read_text(encoding='utf-8')) if record.exists() else None
    changes = [] if previous is None else [
        name for name in sorted(set(previous) | set(current))
        if previous.get(name) != current.get(name)
    ]
    print(json.dumps({'baseline_created': previous is None, 'files': len(current),
                      'changed': changes}, ensure_ascii=False, indent=2))
    record.parent.mkdir(parents=True, exist_ok=True)
    record.write_text(json.dumps(current, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


if __name__ == '__main__':
    main()
