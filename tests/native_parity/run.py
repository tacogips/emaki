"""Native parity evidence collection, failing closed on missing observations."""
import json
import math
import re
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

import composer_oracle
import zoom_oracle as oracle

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

ROOT = Path(__file__).resolve().parents[2]
PHASES = ('Initial', 'Pan', 'Zoom', 'Reverse', 'Fit')
ACTIONS = ['initial', 'pan', 'zoom', 'reverse', 'fit']


def png(path, bgra, width, height):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    rows = bytearray()
    for y in range(height):
        rows.append(0)
        for x in range(width):
            i = (y * width + x) * 4
            b, g, r, a = bgra[i:i + 4]
            rows.extend((r, g, b, a))
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(rows)) + chunk(b'IEND', b''))


def numbers(value):
    return [float(x) for x in re.findall(r'(?<![A-Za-z_])[-+]?(?:\d+\.\d*|\d*\.\d+|\d+)(?:[eE][-+]?\d+)?', value)]


def read_phase(scratch, phase):
    record = (scratch / (phase + '.txt')).read_text().strip()
    match = re.fullmatch(r'phase=(\w+) sequence=(\d+) generation=(\d+) width=(\d+) height=(\d+) camera=(.*?) metrics=(.*)', record)
    if not match or match[1] != phase:
        raise ValueError('invalid phase record: ' + record)
    seq, generation, width, height = map(int, match.group(2, 3, 4, 5))
    camera, metrics = numbers(match[6]), numbers(match[7])
    if len(camera) != 3 or len(metrics) != 6 or not seq or not generation or width <= 0 or height <= 0:
        raise ValueError('invalid camera or metrics: ' + record)
    if not all(math.isfinite(x) for x in camera + metrics) or metrics[0] <= 0 or metrics[1] <= 0 or metrics[3:5] != [width, height]:
        raise ValueError('invalid drawable metrics: ' + record)
    pixels = (scratch / (phase + '.bgra')).read_bytes()
    if len(pixels) != width * height * 4:
        raise ValueError('invalid pixel length: ' + phase)
    return dict(record=record, seq=seq, generation=generation, width=width, height=height,
                scale=camera[2] / 10000, pan=(camera[0] / 100, camera[1] / 100),
                viewport=tuple(metrics[:2]), pixels=pixels)


def pixel_checks(frame):
    w, h = frame['width'], frame['height']
    sx, sy = w / frame['viewport'][0], h / frame['viewport'][1]
    pixels = frame['pixels']
    x, y = int(220 * sx), int(230 * sy)
    red = pixels[(y * w + x) * 4:(y * w + x) * 4 + 4] == b'\x00\x00\xff\xff'
    xs, ys = [], []
    for y in range(h):
        for x in range(w):
            i = (y * w + x) * 4
            if pixels[i:i + 4] == b'\xff\x00\x00\xff':
                xs.append(x); ys.append(y)
    if not xs:
        return False, 0
    scale, pan = frame['scale'], frame['pan']
    bounds = ((620 - pan[0]) * scale * sx, (395 - pan[1]) * scale * sy,
              (710 - pan[0]) * scale * sx, (455 - pan[1]) * scale * sy)
    actual = (min(xs), min(ys), max(xs) + 1, max(ys) + 1)
    area = len(xs)
    expected_area = (bounds[2] - bounds[0]) * (bounds[3] - bounds[1])
    tolerance = 2 * ((bounds[2] - bounds[0]) + (bounds[3] - bounds[1])) * 2 + 16
    centroid = (sum(xs) / area + .5, sum(ys) / area + .5)
    ok = red and all(abs(a - b) <= 2 for a, b in zip(actual, bounds)) and abs(area - expected_area) <= tolerance and all(abs(a-b) <= 2 for a, b in zip(centroid, ((bounds[0]+bounds[2])/2, (bounds[1]+bounds[3])/2)))
    return ok, area


def terminal_observation(transcript):
    prefix = 'diagram-window: journey terminal '
    records = [line[len(prefix):] for line in transcript.splitlines() if line.startswith(prefix)]
    if len(records) != 1:
        raise ValueError('missing or duplicate journey terminal witness')
    fields = records[0].split()
    pairs = [field.split('=', 1) for field in fields]
    if any(len(pair) != 2 for pair in pairs):
        raise ValueError('malformed journey terminal witness')
    values = dict(pairs)
    required = {'phase': 'Done', 'focus_changed': 'false', 'reason': 'Requested',
                'result_ok': 'true', 'failure': 'None', 'io_calls': '0',
                'has_path': 'false', 'occupied': '0', 'frame_errors': '0',
                'host_failed': 'false', 'leaked': 'false', 'verdict': 'true'}
    if len(values) != len(pairs) or any(values.get(k) != v for k, v in required.items()):
        raise ValueError('journey terminal witness rejected: ' + records[0])
    try:
        created, released, submitted, finished, failed = (int(values[k]) for k in
            ('created', 'released', 'gpu_submitted', 'gpu_finished', 'gpu_failed'))
    except (KeyError, ValueError) as error:
        raise ValueError('invalid journey terminal counters') from error
    if min(created, released, submitted, finished, failed) < 0 or created != released or submitted != finished or failed != 0:
        raise ValueError('journey terminal counters rejected')
    return values


def zoom_journey(output, case):
    transcript = []
    observed = {}
    expected = dict(initial=True, camera=True, fit=True, stable=True, pixels=True, terminal=True)
    try:
        with tempfile.TemporaryDirectory(prefix='zoom-build-', dir=raven_home.output_dir()) as build, tempfile.TemporaryDirectory(prefix='zoom-scratch-') as scratch:
            binary = str(Path(build) / 'diagram-window')
            commands = [['mise', 'exec', '--', 'odin', 'build', 'odin/diagram_window/app', '-define:EMAKI_NATIVE_JOURNEY=true', '-out:' + binary], [binary, '--native-zoom-journey', scratch]]
            for command in commands:
                transcript.append('command: ' + repr(command))
                try:
                    run = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=180)
                except subprocess.TimeoutExpired as error:
                    transcript.append('timeout: ' + str(error) + '\n' + str(error.stdout or ''))
                    raise RuntimeError('child timed out') from error
                transcript.append(run.stdout + '\nexit status: ' + str(run.returncode))
                if run.returncode:
                    raise RuntimeError('child failed: ' + str(run.returncode))
            terminal_observation(run.stdout)
            observed['terminal'] = True
            frames = [read_phase(Path(scratch), phase) for phase in PHASES]
            transcript.extend(f['record'] for f in frames)
            initial, pan, zoom, reverse, fit = frames
            observed['initial'] = abs(initial['scale'] - 1) <= .0001 and all(abs(x) <= .05 for x in initial['pan'])
            observed['camera'] = oracle.camera_checks(pan['scale'], pan['pan'], zoom['scale'], zoom['pan'], reverse['scale'], reverse['pan'])
            observed['fit'] = oracle.fit_checks(fit['scale'], fit['pan'], fit['viewport'])
            observed['stable'] = len({f['generation'] for f in frames}) == 1 and len({(f['width'], f['height'], f['viewport']) for f in frames}) == 1
            pan_ok, pan_area = pixel_checks(pan)
            zoom_ok, zoom_area = pixel_checks(zoom)
            observed['pixels'] = pan_ok and zoom_ok and zoom_area > pan_area and pan['pixels'] != zoom['pixels']
            transcript.append('pixel areas: pan=%d zoom=%d' % (pan_area, zoom_area))
            if observed != expected:
                raise ValueError('oracle rejected observations: ' + repr(observed))
            png(output / (case + '.before.png'), pan['pixels'], pan['width'], pan['height'])
            png(output / (case + '.after.png'), zoom['pixels'], zoom['width'], zoom['height'])
    except (OSError, ValueError, RuntimeError) as error:
        transcript.append('failure: ' + str(error))
        for suffix in ('.before.png', '.after.png'):
            (output / (case + suffix)).unlink(missing_ok=True)
        passed = False
    else:
        passed = True
    transcript.append('terminal status: ' + str(0 if passed else 1))
    (output / (case + '.log')).write_text('\n'.join(transcript) + '\n')
    (output / (case + '.json')).write_text(json.dumps(dict(case=case, backend='AppKit', passed=passed, actions=ACTIONS, expected=expected, observed=observed, exitCode=0 if passed else 1)) + '\n')
    return passed


def run_command(command, transcript, timeout=240):
    transcript.append('command: ' + repr(command))
    try:
        run = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        transcript.append('timeout: ' + str(error) + '\n' + str(error.stdout or ''))
        raise RuntimeError('child timed out') from error
    transcript.append(run.stdout + '\nexit status: ' + str(run.returncode))
    if run.returncode:
        raise RuntimeError('child failed: ' + str(run.returncode))


def read_composer_frames(scratch):
    frames = {}
    for step in composer_oracle.STEPS:
        state = composer_oracle.parse_state((scratch / (step + '.txt')).read_text())
        if state['step'] != step:
            raise ValueError('record names another step: ' + step)
        pixels = (scratch / (step + '.bgra')).read_bytes()
        frames[step] = dict(state=state, width=state['width'], height=state['height'], pixels=pixels)
    return frames


def composer_journey(output, case):
    transcript = []
    observed = {}
    expected = {mode + '.' + key: True for mode in ('Code', 'Rich')
                for key in ('complete', 'stable', 'initial', 'emptySubmit', 'input', 'submitOnce', 'stream', 'finish', 'pixels')}
    try:
        with tempfile.TemporaryDirectory(prefix='composer-build-', dir=raven_home.output_dir()) as build:
            binary = str(Path(build) / 'composer-journey')
            run_command(['mise', 'exec', '--', 'odin', 'build', 'odin/composer/journey', '-define:EMAKI_NATIVE_JOURNEY=true', '-out:' + binary], transcript)
            captured = {}
            for mode in ('Code', 'Rich'):
                with tempfile.TemporaryDirectory(prefix='composer-scratch-') as scratch:
                    run_command([binary, '--native-composer-journey', mode.lower(), scratch], transcript)
                    frames = read_composer_frames(Path(scratch))
                    captured[mode] = frames
                    for key, value in composer_oracle.check(frames, mode).items():
                        observed[mode + '.' + key] = value
            if observed != expected:
                raise ValueError('oracle rejected observations: ' + repr(observed))
            before, after = captured['Code']['Typed'], captured['Code']['Submitted']
            png(output / (case + '.before.png'), before['pixels'], before['width'], before['height'])
            png(output / (case + '.after.png'), after['pixels'], after['width'], after['height'])
    except (OSError, ValueError, KeyError, IndexError, RuntimeError) as error:
        transcript.append('failure: ' + str(error))
        for suffix in ('.before.png', '.after.png'):
            (output / (case + suffix)).unlink(missing_ok=True)
        passed = False
    else:
        passed = True
    transcript.append('terminal status: ' + str(0 if passed else 1))
    (output / (case + '.log')).write_text('\n'.join(transcript) + '\n')
    # Keep a copy inside the checkout's Raven directory so a failed journey stays diagnosable
    # when the external evidence directory is not readable by the implementer.
    if not passed and (raven_home.output_dir()).is_dir():
        (raven_home.output_dir() / 'composer-journey-last.log').write_text('\n'.join(transcript) + '\n')
    (output / (case + '.json')).write_text(json.dumps(dict(case=case, backend='AppKit', passed=passed, actions=composer_oracle.ACTIONS, expected=expected, observed=observed, exitCode=0 if passed else 1)) + '\n')
    return passed


def main(argv):
    if len(argv) < 2:
        print('usage: run.py OUTPUT CASE...', file=sys.stderr)
        return 2
    output, cases = Path(argv[0]), argv[1:]
    if len(set(cases)) != len(cases) or any(not re.fullmatch(r'[A-Za-z0-9_.-]+', case) or case in ('.', '..') for case in cases):
        print('duplicate or invalid case', file=sys.stderr)
        return 2
    if not output.is_dir() or any(output.iterdir()):
        print('output must be an existing empty directory', file=sys.stderr)
        return 2
    success = True
    for case in cases:
        if case == 'canvas.zoomAnchor':
            passed = zoom_journey(output, case)
        elif case == 'kit.stream_composer':
            passed = composer_journey(output, case)
        else:
            prefix = case.split('.')[0]
            backend = prefix if prefix in ('Cli', 'Command', 'Tui', 'GraphQl', 'WebApi', 'Library', 'service') else 'AppKit'
            message = 'Native driver and independent observation are not implemented.'
            (output / (case + '.log')).write_text(message + '\n')
            (output / (case + '.json')).write_text(json.dumps(dict(case=case, backend=backend, passed=False, actions=[], expected=None, observed=None, exitCode=1)) + '\n')
            passed = False
        print(case + (': passed' if passed else ': failed'), flush=True)
        success = success and passed
    return 0 if success else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
