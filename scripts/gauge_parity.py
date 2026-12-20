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
    # Product requirements beyond the Rust baseline.
    vendors.update({'ClaudeCredit', 'CodexCredit'})
    required.update({'settings.menuIndependence', 'settings.creditBalanceOnly',
                     'settings.creditDisabled', 'settings.creditAfterQuotaRefresh'})
    required.update(f'{action}.{vendor}' for vendor in vendors
                    for action in ('menuUsage', 'icon', 'ratio', 'refreshPixels'))
    return required | {'drag.exitReturn', 'drag.releaseOutside', 'drag.restart', 'drag.pair',
                       'chart.click', 'chart.scroll', 'dashboard.refocus', 'dashboard.translucency',
                       'settings.restart', 'settings.offline', 'settings.malformed',
                       'icon.Budget', 'ratio.Budget', 'filter.agent', 'filter.period'}


def backend(case):
    prefix = case.split('.')[0]
    if prefix in ('Cli','Command','Tui','WebApi','GraphQl','Library','service'):
        return prefix
    return 'AppKit'


def check(folder, cases):
    failures = []
    for case in sorted(cases):
        try:
            row = json.loads((folder / f'{case}.json').read_text())
            if row['case'] != case or row['passed'] is not True or row['backend'] != backend(case):
                raise ValueError('missing native success')
            if not row['actions'] or not isinstance(row['actions'], list) or not all(
                    isinstance(a, str) and a.strip() for a in row['actions']):
                raise ValueError('no interaction')
            if not row['expected'] or row['expected'] != row['observed']:
                raise ValueError('outcome mismatch')
            if backend(case) != 'AppKit':
                trace = folder / f'{case}.log'
                if trace.is_symlink() or not trace.read_bytes().strip() or type(row.get('exitCode')) is not int or row['exitCode'] != 0:
                    raise ValueError('missing successful driver transcript')
                continue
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
    profile = sys.argv[1] if sys.argv[1:2] in (['noko'], ['emaki'], ['bukko']) else 'gauge'
    if profile == 'gauge':
        cases = inventory()
        revision = BASE
    else:
        from migration_inventory import cases_for, BASES
        cases = cases_for(profile)
        revision = BASES[profile]
    print(json.dumps(dict(reference=revision, required=sorted(cases))), flush=True)
    if sys.argv[-1:] == ['--inventory']:
        return
    root = Path(subprocess.check_output(['.raven/raven', 'home'], text=True).strip())
    folder = Path(tempfile.mkdtemp(prefix='native-parity.', dir=root))
    print('Evidence', folder, flush=True)
    runner = Path('tests/native_parity/run.py')
    code = 1
    if runner.is_file():
        result = subprocess.run([sys.executable, '-B', str(runner), str(folder), *sorted(cases)],
                                env={**os.environ, 'GAUGE_FIXTURES_ONLY': '1', 'PARITY_FIXTURES_ONLY': '1'}, timeout=3600)
        code = result.returncode
    else:
        print('Missing native runner', runner)
    errors = check(folder, cases)
    for error in errors:
        print(error)
    print(f'{len(cases)} required, {len(errors)} missing or failed, native exit {code}')
    if errors or code:
        sys.exit(1)
    tasks = ['verify:menu-usage', 'verify:dashboard-panels', 'verify:chart-pan'] if profile == 'gauge' else []
    for task in [*tasks, 'test']:
        subprocess.run(['mise', 'run', '--jobs', '1', task], check=True)


if __name__ == '__main__':
    main()
