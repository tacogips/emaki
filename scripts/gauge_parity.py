"""Independent UI inventory and fresh native evidence gate for AI Usage Gauge."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

BASE = 'f30689398f1c79a65fde283a91ebb981c1e15643'


def original(file):
    path = 'crates/ai-usage-' + file
    return subprocess.check_output(['git', 'show', f'{BASE}:{path}'], text=True)


def inventory():
    settings = original('app/src/settings_model.rs').split('match req.kind.as_str() {', 1)[1].split('Ok(Some(next))', 1)[0]
    toggles = set(re.findall(r'^        "([a-zA-Z0-9]+)" =>', settings, re.M))
    cycles = set(re.findall(r'"(\w+)" => ResetCycle::', settings))
    grid = set(re.findall(r'DashboardSectionId::(\w+)', original('app/src/ui/dashboard_grid.rs')))
    tray = set(re.findall(r'\bMENU_ID_([A-Z_]+)', original('app/src/tray_runtime.rs')))
    windows = original('core/src/types.rs').split('pub fn menu_usage_cases()', 1)[1].split(']', 1)[0]
    vendors = set(re.findall(r'Self::(\w+)', windows))
    if min(map(len, [grid, tray, cycles, toggles])) == 0 or len(vendors) < 9:
        raise ValueError('incomplete Rust inventory')
    required = {f'{group}.{item}' for group, items in [
        ('settings', toggles), ('cycle', cycles), ('dashboard', grid), ('tray', tray)
    ] for item in items}
    required.update(f'{action}.{vendor}' for vendor in vendors
                    for action in ('menuUsage', 'icon', 'ratio', 'refreshPixels'))
    return required | {'drag.exitReturn', 'drag.releaseOutside', 'drag.restart', 'drag.pair',
                       'chart.click', 'chart.scroll', 'dashboard.refocus', 'dashboard.translucency',
                       'settings.restart', 'settings.offline', 'settings.malformed',
                       'icon.Budget', 'ratio.Budget', 'filter.agent', 'filter.period'}


def check(folder, cases):
    failures = []
    for case in sorted(cases):
        try:
            row = json.loads((folder / f'{case}.json').read_text())
            if row['case'] != case or row['passed'] is not True or row['backend'] != 'AppKit':
                raise ValueError('missing native success')
            if not row['actions'] or not isinstance(row['actions'], list) or not all(
                    isinstance(a, str) and a.strip() for a in row['actions']):
                raise ValueError('no interaction')
            if not row['expected'] or row['expected'] != row['observed']:
                raise ValueError('outcome mismatch')
            images = []
            for phase in ('before', 'after'):
                image = folder / f'{case}.{phase}.png'
                if image.is_symlink():
                    raise ValueError('linked capture')
                data = image.read_bytes()
                if not data.startswith(b'\x89PNG\r\n\x1a\n'):
                    raise ValueError('invalid capture')
                # Decode instead of comparing PNG metadata or compression choices.
                with tempfile.TemporaryDirectory(dir=folder) as work:
                    rgba = Path(work) / 'image.bmp'
                    subprocess.run(['sips', '-s', 'format', 'bmp', str(image), '--out', str(rgba)],
                                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    bitmap = rgba.read_bytes()
                    start = int.from_bytes(bitmap[10:14], 'little')
                    if bitmap[:2] != b'BM' or start < 26 or len(bitmap) < start + 16:
                        raise ValueError('empty or invalid bitmap')
                    images.append(hashlib.sha256(bitmap[start:]).hexdigest())
            if case.startswith('refreshPixels.') and images[0] == images[1]:
                raise ValueError('unchanged icon')
        except (OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError) as error:
            failures.append(f'{case}: {error}')
    return failures


def main():
    cases = inventory()
    print(json.dumps(dict(reference=BASE, required=sorted(cases))), flush=True)
    if sys.argv[1:] == ['--inventory']:
        return
    root = Path(subprocess.check_output(['.raven/raven', 'home'], text=True).strip())
    folder = Path(tempfile.mkdtemp(prefix='native-parity.', dir=root))
    print('Evidence', folder, flush=True)
    runner = Path('tests/native_parity/run.py')
    code = 1
    if runner.is_file():
        result = subprocess.run([sys.executable, '-B', str(runner), str(folder), *sorted(cases)],
                                env={**os.environ, 'GAUGE_FIXTURES_ONLY': '1'}, timeout=3600)
        code = result.returncode
    else:
        print('Missing native runner', runner)
    errors = check(folder, cases)
    for error in errors:
        print(error)
    print(f'{len(cases)} required, {len(errors)} missing or failed, native exit {code}')
    if errors or code:
        sys.exit(1)
    for task in ['verify:menu-usage', 'verify:dashboard-panels', 'verify:chart-pan', 'test']:
        subprocess.run(['mise', 'run', '--jobs', '1', task], check=True)


if __name__ == '__main__':
    main()
