"""Independent UI inventory and fresh native evidence gate for AI Usage Gauge."""
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import struct
import sys
import tempfile
import time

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


def decoded_pixels(bitmap):
    """Normalize uncompressed sips BMP output, excluding headers and row padding."""
    if len(bitmap) < 54 or bitmap[:2] != b'BM':
        raise ValueError('invalid bitmap header')
    start = struct.unpack_from('<I', bitmap, 10)[0]
    header, width, height, planes, depth, compression = struct.unpack_from('<IiiHHI', bitmap, 14)
    if (header < 40 or len(bitmap) < 14 + header or start < 14 + header or
            width <= 0 or height == 0 or planes != 1 or depth not in (24, 32) or compression != 0):
        raise ValueError('unsupported bitmap layout')
    stride = ((width * depth + 31) // 32) * 4
    if start + stride * abs(height) > len(bitmap):
        raise ValueError('truncated bitmap')
    pixels = bytearray()
    for y in range(abs(height)):
        row = y if height < 0 else abs(height) - 1 - y
        offset = start + row * stride
        for x in range(width):
            i = offset + x * (depth // 8)
            blue, green, red = bitmap[i:i + 3]
            # BI_RGB's fourth byte is reserved, not an alpha channel.
            alpha = 255
            pixels.extend((red, green, blue, alpha) if alpha else (0, 0, 0, 0))
    return width, abs(height), bytes(pixels)


def json_equal(left, right):
    if isinstance(left, bool) or isinstance(right, bool):
        return type(left) is type(right) and left == right
    if isinstance(left, (int, float)) and isinstance(right, (int, float)):
        return left == right
    if type(left) is not type(right):
        return False
    if isinstance(left, dict):
        return left.keys() == right.keys() and all(json_equal(left[k], right[k]) for k in left)
    if isinstance(left, list):
        return len(left) == len(right) and all(json_equal(a, b) for a, b in zip(left, right))
    return left == right


def check(folder, cases, profile=None):
    failures = []
    for case in sorted(cases):
        try:
            row = json.loads((folder / f'{case}.json').read_text())
            if row['case'] != case or row['passed'] is not True or row['backend'] != backend(case):
                raise ValueError('missing native success')
            if not row['actions'] or not isinstance(row['actions'], list) or not all(
                    isinstance(a, str) and a.strip() for a in row['actions']):
                raise ValueError('no interaction')
            if (profile == 'gauge' and not row['expected']) or (backend(case) == 'AppKit' and (row['expected'] is None or row['expected'] == '')):
                raise ValueError('missing expected outcome')
            if not json_equal(row['expected'], row['observed']):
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
                    images.append(decoded_pixels(bitmap))
            mutates = case.startswith('refreshPixels.') or case in (
                'canvas.zoomAnchor', 'pdf.rotate', 'graph.zoom', 'chart.scroll')
            if mutates and images[0][:2] != images[1][:2]:
                raise ValueError('capture dimensions differ')
            if mutates and images[0] == images[1]:
                raise ValueError('unchanged capture')
        except (OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError) as error:
            failures.append(f'{case}: {error}')
    return failures


def run_native(command, env, timeout=3600):
    """Own the runner group until its leader and descendants are stopped."""
    process = None
    cancelled = False
    cleaned = False

    def leader_exited():
        if hasattr(os, 'waitid'):
            return os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None
        # macOS system Python 3.9 lacks waitid. Inspect without reaping so
        # the process group ID remains reserved until cleanup finishes.
        listing = subprocess.run(['/bin/ps', '-o', 'state=', '-p', str(process.pid)],
                                 capture_output=True, text=True)
        state = listing.stdout.strip()
        if listing.returncode != 0 or not state:
            raise RuntimeError('cannot inspect native runner')
        return state.startswith('Z')

    def zombie_only():
        if sys.platform != 'darwin' or not leader_exited():
            return False
        listing = subprocess.run(['/bin/ps', '-axo', 'pgid=,pid=,state='],
                                 capture_output=True, text=True, check=True)
        for line in listing.stdout.splitlines():
            fields = line.split()
            if len(fields) != 3:
                raise RuntimeError('invalid ps output')
            try:
                pgid, pid = int(fields[0]), int(fields[1])
            except ValueError as error:
                raise RuntimeError('invalid ps process identifiers') from error
            if pgid == process.pid and not fields[2].startswith('Z'):
                return False
        return True

    def signal_group(sig):
        try:
            os.killpg(process.pid, sig)
            return True
        except ProcessLookupError:
            return False
        except PermissionError:
            if zombie_only():
                return False
            raise

    def cancel(_signum, _frame):
        nonlocal cancelled
        cancelled = True

    previous = signal.signal(signal.SIGTERM, cancel)
    try:
        try:
            process = subprocess.Popen(command, env=env, start_new_session=True)
        except OSError as error:
            print('Native runner launch failed:', error, flush=True)
            return 128 + signal.SIGTERM if cancelled else 127

        deadline = time.monotonic() + timeout
        while not cancelled:
            if leader_exited():
                signal_group(signal.SIGKILL)
                result = process.wait()
                cleaned = True
                return 128 + signal.SIGTERM if cancelled else result
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                print('Native runner timed out', flush=True)
                break
            time.sleep(min(remaining, 0.1))

        term_sent = time.monotonic()
        signal_group(signal.SIGTERM)
        # Keep the leader unreaped while descendants receive their grace period.
        while time.monotonic() - term_sent < 2:
            if not signal_group(0):
                break
            time.sleep(min(0.1, max(0, 2 - (time.monotonic() - term_sent))))
        signal_group(signal.SIGKILL)
        process.wait()
        cleaned = True
        return 128 + signal.SIGTERM if cancelled else 124
    finally:
        try:
            if process is not None and not cleaned:
                try:
                    signal_group(signal.SIGKILL)
                finally:
                    process.wait()
        finally:
            signal.signal(signal.SIGTERM, previous)


def main(output_dir=None):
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
    if output_dir is None:
        from raven_home import output_dir
    root = output_dir()
    if not root.is_absolute() or not root.is_dir():
        raise ValueError('invalid Raven home directory')
    folder = Path(tempfile.mkdtemp(prefix='native-parity.', dir=root))
    print('Evidence', folder, flush=True)
    runner = Path('tests/native_parity/run.py')
    code = 1
    if runner.is_file():
        code = run_native([sys.executable, '-B', str(runner), str(folder), *sorted(cases)],
                          env={**os.environ, 'GAUGE_FIXTURES_ONLY': '1', 'PARITY_FIXTURES_ONLY': '1'})
    else:
        print('Missing native runner', runner)
    errors = check(folder, cases, profile)
    for error in errors:
        print(error)
    print(f'{len(cases)} required, {len(errors)} missing or failed, native exit {code}')
    if errors or code:
        sys.exit(code or 1)
    tasks = ['verify:menu-usage', 'verify:dashboard-panels', 'verify:chart-pan'] if profile == 'gauge' else []
    for task in [*tasks, 'test']:
        subprocess.run(['mise', 'run', '--jobs', '1', task], check=True)


if __name__ == '__main__':
    main()
