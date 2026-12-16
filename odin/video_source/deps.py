#!/usr/bin/env python3
"""Audit compiler source closures for the bridge and its real consumer.

This is one component of the verification gate, not native or linkage evidence.
Run from the repository root with the pinned Odin on PATH.
"""
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HELPER = '.agents/skills/odin-package-design/scripts/deps.py'
CASES = (
    ('bridge', 'odin/video_source',
     ('odin/video_source', 'odin/video_source/decisions', 'odin/media_playback',
      'vendor/gekko/gpu', 'vendor/gekko/pixel_buffer'),
     ('odin/media_playback/avfoundation', 'odin/media_playback/fixture_gen',
      'vendor/gekko/gputest', 'odin/video_source/bridge_smoke')),
    ('smoke', 'odin/video_source/bridge_smoke',
     ('odin/video_source', 'odin/media_playback/avfoundation',
      'odin/media_playback/fixture_gen', 'vendor/gekko/gputest',
      'vendor/gekko/gpu', 'vendor/gekko/pixel_buffer'), ()),
    ('consumer', 'odin/video_source/consumer',
     ('odin/video_source', 'odin/video_source/consumer', 'odin/media_playback',
      'vendor/gekko/gpu', 'vendor/gekko/pixel_buffer'),
     ('odin/media_playback/avfoundation', 'odin/media_playback/fixture_gen',
      'vendor/gekko/gputest', 'odin/video_source/bridge_smoke')),
)


def main():
    failed = False
    for label, entry, required, forbidden in CASES:
        cmd = [sys.executable, '-B', HELPER, entry, '--forbid-tests-under', 'odin']
        for path in required:
            cmd += ['--require', path]
        for path in forbidden:
            cmd += ['--forbid', path]
        print(f'=== {label}: {" ".join(cmd)}', flush=True)
        try:
            result = subprocess.run(cmd, cwd=ROOT, timeout=120, check=False)
            print(f'{label} exit {result.returncode}', flush=True)
            failed |= result.returncode != 0
        except subprocess.TimeoutExpired:
            print(f'{label} timed out', flush=True)
            failed = True
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
