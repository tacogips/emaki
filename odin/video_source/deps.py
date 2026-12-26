#!/usr/bin/env python3
"""Audit compiler source closures for the bridge and its real consumer.

This is one component of the verification gate, not native or linkage evidence.
Run from the repository root with the pinned Odin on PATH.
"""
from pathlib import Path
import re
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
HELPER = '.agents/skills/odin-package-design/scripts/deps.py'
CASES = (
    ('playback-core', 'odin/media_playback',
     ('odin/media_playback', 'odin/rich'),
     ('odin/media_playback/platform', 'odin/media_playback/avfoundation', 'vendor/gekko')),
    ('platform', 'odin/media_playback/platform',
     ('odin/media_playback/platform', 'odin/media_playback', 'odin/media_playback/avfoundation'),
     ('odin/video_source', 'odin/media_playback/fixture_gen', 'vendor/gekko')),
    ('bridge', 'odin/video_source',
     ('odin/video_source', 'odin/video_source/decisions', 'odin/media_playback',
      'vendor/gekko/gpu', 'vendor/gekko/pixel_buffer'),
     ('odin/media_playback/platform', 'odin/media_playback/avfoundation', 'odin/media_playback/fixture_gen',
      'vendor/gekko/gputest', 'odin/video_source/bridge_smoke')),
    ('smoke', 'odin/video_source/bridge_smoke',
     ('odin/video_source', 'odin/media_playback/platform', 'odin/media_playback/avfoundation',
      'odin/media_playback/fixture_gen', 'vendor/gekko/gputest',
      'vendor/gekko/gpu', 'vendor/gekko/pixel_buffer'), ()),
    ('consumer', 'odin/video_source/consumer',
     ('odin/video_source', 'odin/video_source/consumer', 'odin/media_playback',
      'vendor/gekko/gpu', 'vendor/gekko/pixel_buffer'),
     ('odin/media_playback/platform', 'odin/media_playback/avfoundation', 'odin/media_playback/fixture_gen',
      'vendor/gekko/gputest', 'odin/video_source/bridge_smoke')),
)


def audit_editor_imports(root):
    # A transitive AVFoundation dependency through platform is expected.
    # Direct provider imports would hardwire a specific decoder into the host.
    for folder in ("rich", "rich_editor", "rich_paint", "editor_video"):
        for file in (root / "odin" / folder).glob("*.odin"):
            if file.name.endswith("_test.odin"):
                continue
            for line in file.read_text().splitlines():
                match = re.match(r'^\s*(?:foreign\s+)?import\s+(?:\w+\s+)?"([^"]+)"', line)
                if not match:
                    continue
                target = match[1].lower()
                if ("avfoundation" in target or "corevideo.framework" in target
                        or "metal.framework" in target or "webkit.framework" in target
                        or (folder != "editor_video" and target.endswith("media_playback/platform"))):
                    raise ValueError(f"{file}: platform dependency {target}")


def main():
    audit_editor_imports(ROOT)
    failed = False
    for label, entry, required, forbidden in CASES:
        cmd = [sys.executable, '-B', HELPER, entry, '--forbid-tests-under', 'odin']
        for path in required:
            cmd += ['--require', path]
        for path in forbidden:
            cmd += ['--forbid', path]
        print(f'=== {label}: {" ".join(cmd)}', flush=True)
        try:
            result = subprocess.run(cmd, cwd=ROOT, timeout=check_jobs.TIMEOUT, check=False)
            print(f'{label} exit {result.returncode}', flush=True)
            failed |= result.returncode != 0
        except subprocess.TimeoutExpired:
            print(f'{label} timed out', flush=True)
            failed = True
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
