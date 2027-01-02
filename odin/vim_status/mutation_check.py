#!/usr/bin/env python3
"""Mutation controls on an isolated copy of the production closure.

A passing baseline is required first. Each mutant changes exactly one
production line in the isolated copy only; the run must exit nonzero and
report the named test with the expected fragment. The pristine bytes are
then restored, hash-checked against production, and the suite must pass
again. Raw mutant output goes to artifact files under the work directory;
stdout carries one hashed summary line per run so the stage log stays
diagnostic-clean without hiding the evidence.
"""
import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / 'scripts'))
import check_jobs  # noqa: E402
COPY_DIRS = ('odin/controls', 'odin/vim_status', 'odin/vim', 'odin/document',
             'vendor/gekko/gpu', 'vendor/gekko/text', 'vendor/gekko/text_index', 'vendor/gekko/atlas',
             'vendor/gekko/metal', 'vendor/gekko/paths', 'vendor/raven/quint-odin')
# Modules of scripts/ that the copied drivers import.
COPY_FILES = ('scripts/check_jobs.py', 'scripts/fault_controls.py', 'scripts/check_modes.py', 'scripts/raven_home.py', 'scripts/odin_paths.py')
EXPECTED_TESTS = 23
TIMEOUT = check_jobs.TIMEOUT

# name, production file, exact current line fragment, replacement,
# test that must report the failure, expected output fragment.
MUTANTS = (
    ('search-backward-prefix', 'odin/vim_status/line.odin',
     'case .Search_Backward: l.left[0] = "?"', 'case .Search_Backward: l.left[0] = "/"',
     'formatter_contract', 'expected string(buf[:n]) to be ?, got /'),
    ('split-quarter-edge', 'odin/vim_status/geometry.odin',
     'e := logical.y / 4', 'e := logical.y / 2',
     'split_contract', 'one.seam == 0 && one.editor.height == 0.25'),
    ('lease-release-generation', 'odin/vim_status/leases.odin',
     'if l.generation != generation || l.phase != phase || phase == .Free { return false }',
     'if l.phase != phase || phase == .Free { return false }',
     'lease_lifetime', 'ok3 && next == 2 && !lease_release(&table, 0, a, .Preparing)'),
    ('cache-find-scale', 'odin/vim_status/cache.odin',
     'old.color != key.color || old.scale != key.scale { continue }',
     'old.color != key.color { continue }',
     'cache_reader_protection', 'expected cache_find(&c, &changed) == -1 to be true'),
    ('suffix-pen-clamp', 'odin/vim_status/presenter.odin',
     'return min(cell.lo, cell.hi - advance)', 'return cell.hi - advance',
     'test_overlong_suffix_uses_full_advance', 'expected suffix_pen(cell, 10) to be 70, got 90'),
    ('bounded-text-control-space', 'odin/vim_status/text_window.odin',
     "out.bytes[out.length] = ' '", "out.bytes[out.length] = '_'",
     'bounded_text_contract', 'expected string(got.bytes[:got.length]) to be a b c d, got a_b_c_d'),
    ('seam-rounding', 'odin/vim_status/geometry.odin',
     'seam = gpu.edge_to_pixel(f64(edge), logical.y, pixels.y)',
     'seam = int(f64(edge) / logical.y * f64(pixels.y) + 0.5)',
     'test_differential_vectors', 'sp.seam == 12 && sp.editor.height == 6.25'),
    ('victim-reader-protection', 'odin/vim_status/cache.odin',
     'if leases.readers[i] == 0 { return i }', 'return i',
     'cache_reader_protection', 'cache_victim(&c, &leases) == -1'),
    ('admission-publish-before-callback', 'odin/vim_status/cache.odin',
     '   if !callback(user, page, &keys[i]) { return false }\n   c.keys[page] = keys[i]\n   c.valid[page] = true',
     '   c.keys[page] = keys[i]\n   c.valid[page] = true\n   if !callback(user, page, &keys[i]) { return false }',
     'cache_failed_admission_and_cancellation', 'cache_find(&c, &miss) to be -1'),
    ('utf8-suffix-cut', 'odin/vim_status/text_window.odin',
     '   lo -= width', '   lo -= 1',
     'bounded_text_contract', 'expected string(got.bytes[:got.length]) to be'),
    ('lease-generation-reuse', 'odin/vim_status/leases.odin',
     'l.generation += 1', 'l.generation += 0',
     'lease_lifetime', 'ok3 && next == 2'),
)

# GPU/editor-level controls in the mac closure, each killed by the
# --smoke-vim oracle on a Metal host; in a deviceless sandbox the baseline
# smoke cannot pass and this phase reports that explicitly instead of
# claiming a kill. editor-actual-emission suppresses the atlas draws
# themselves; editor-status-stats-drop zeroes only the recorded telemetry
# (killed by the visible-quads assertion, not by emission). The
# equal-revision damage drop is killed by a unit oracle instead (below),
# because smoke_acted requests damage itself after every step.
# The isolated `odin test odin/mac` build needs the test imports under
# vendor/gekko/gputest and vendor/raven/quint-odin.
MAC_COPY_DIRS = ('odin', 'vendor/gekko', 'vendor/raven/quint-odin')
MAC_MUTANTS = (
    ('editor-status-stats-drop', 'odin/mac/frames.odin',
     'status = stats if has_status else {},', 'status = {},',
     'the completed frame emitted no visible status quads'),
    ('editor-actual-emission-drop', 'odin/vim_status/presenter.odin',
     'atlas.emit_prepared(&prepared, 0, f.count, &as)', 'atlas.emit_prepared(&prepared, 0, 0, &as)',
     'encode failed'),
)
# Unit-level control: gating the equal-revision request_damage after a
# Vim key on a revision change must fail the windowless host test that
# counts damage requests inside request_damage itself (damage_requests).
# Line 198 is the only request_damage call executed during `d` and Escape
# in that test, so no other damage source in the key path can mask the
# gate across an operator-pending `d` at an unchanged revision.
UNIT_MUTANTS = (
    ('editor-equal-revision-damage-drop', 'odin/mac/vim_native.odin',
     'request_damage(h) // modal presentation (shape, prompt, pending) can change at an equal revision',
     'if d.rev_after != d.rev_before { request_damage(h) } // modal presentation (shape, prompt, pending) can change at an equal revision',
     'test_native_vim_status_equal_revision_damage',
     'equal revision requested damage'),
)
UNIT_TEST = 'test_native_vim_status_equal_revision_damage'
MAC_MUTANT = MAC_MUTANTS[0]
# Pixel-level control in the same mac copy: painting the bar background with
# the border color leaves emission statistics untouched, so only the GPU
# pixel oracle (exact bottom-row color) can kill it.
PIXEL_MUTANTS = (
    ('bar-background-fill-swap', 'odin/vim_status/presenter.odin',
     'add_quad(f, 0, layout.seam, layout.pixels.x, layout.pixels.y, theme.background)',
     'add_quad(f, 0, layout.seam, layout.pixels.x, layout.pixels.y, theme.border)',
     'bottom row carries the theme background'),
)
PIXEL_TEST = 'test_vim_status_bar_pixels'
MAC_SMOKE_OK = 'smoke-vim status bar rendered: uploads='
MAC_BUILD_TIMEOUT = check_jobs.TIMEOUT
MAC_RUN_TIMEOUT = check_jobs.TIMEOUT


def copy_trees(work, dirs):
    for rel in dirs:
        src = ROOT / rel
        if not src.is_dir():
            raise ValueError('missing production directory: ' + rel)
        ignored = ['__pycache__', '*.pyc']
        if rel == 'odin/controls':
            # Vim Status needs the production measurement code. Its dependency's
            # cross-package tests also import Widgets, outside this isolated tree.
            ignored.append('*_test.odin')
        shutil.copytree(src, work / rel, symlinks=True, ignore=shutil.ignore_patterns(*ignored))


def copy_files(work):
    for rel in COPY_FILES:
        (work / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / rel, work / rel)


def copy_closure(work):
    copy_trees(work, COPY_DIRS)
    copy_files(work)


def copy_mac_closure(work):
    copy_trees(work, MAC_COPY_DIRS)
    copy_files(work)


def run_suite(work, label, odin):
    out_bin = work.parent / ('mutations-' + label + '-bin')
    cmd = [odin, 'test', 'odin/vim_status', '-vet', '-o:none',
           '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-define:ODIN_TEST_RANDOM_SEED=12345',
           '-out:' + str(out_bin)]
    try:
        result = subprocess.run(cmd, cwd=work, capture_output=True, text=True, errors='replace', timeout=TIMEOUT)
        rc, output = result.returncode, result.stdout + result.stderr
    except (OSError, subprocess.TimeoutExpired) as exc:
        rc, output = 127, str(exc) + '\n'
    artifact = work / (label + '.log')
    artifact.write_text('$ ' + ' '.join(cmd) + '\n' + output + 'exit status: ' + str(rc) + '\n')
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
    print(f'RUN {label}: exit status {rc}; artifact {artifact.name} sha256 {digest}', flush=True)
    return rc, output


def run_mac_smoke(work, label):
    out_bin = work.parent / ('mac-' + label + '-bin')
    # -o:none keeps each isolated build to seconds; the shipping -o:speed
    # smoke is already covered by the editor stage's mise smoke tasks.
    build = ['mise', 'exec', '--', 'odin', 'build', 'odin/mac', '-vet', '-o:none',
             '-out:' + str(out_bin)]
    try:
        result = subprocess.run(build, cwd=work, capture_output=True, text=True,
                                errors='replace', timeout=MAC_BUILD_TIMEOUT)
        rc, output = result.returncode, result.stdout + result.stderr
    except (OSError, subprocess.TimeoutExpired) as exc:
        rc, output = 127, str(exc) + '\n'
    if rc == 0:
        try:
            result = subprocess.run([str(out_bin), '--smoke-vim'], cwd=work,
                                    capture_output=True, text=True, errors='replace',
                                    timeout=MAC_RUN_TIMEOUT)
            rc, output = result.returncode, output + result.stdout + result.stderr
        except (OSError, subprocess.TimeoutExpired) as exc:
            rc, output = 127, output + str(exc) + '\n'
    artifact = work / (label + '.log')
    artifact.write_text('$ ' + ' '.join(build) + '\n$ ' + str(out_bin) + ' --smoke-vim\n' + output +
                        'exit status: ' + str(rc) + '\n')
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
    print(f'RUN {label}: exit status {rc}; artifact {artifact.name} sha256 {digest}', flush=True)
    return rc, output


def run_mac_test(work, label, test_name):
    out_bin = work.parent / ('pixel-' + label + '-bin')
    cmd = ['mise', 'exec', '--', 'odin', 'test', 'odin/mac', '-vet', '-o:none',
           '-define:ODIN_TEST_INLINE=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
           '-define:ODIN_TEST_RANDOM_SEED=12345',
           '-define:ODIN_TEST_NAMES=main.' + test_name,
           '-out:' + str(out_bin)]
    try:
        result = subprocess.run(cmd, cwd=work, capture_output=True, text=True,
                                errors='replace', timeout=MAC_BUILD_TIMEOUT)
        rc, output = result.returncode, result.stdout + result.stderr
    except (OSError, subprocess.TimeoutExpired) as exc:
        rc, output = 127, str(exc) + '\n'
    artifact = work / (label + '.log')
    artifact.write_text('$ ' + ' '.join(cmd) + '\n' + output + 'exit status: ' + str(rc) + '\n')
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
    print(f'RUN {label}: exit status {rc}; artifact {artifact.name} sha256 {digest}', flush=True)
    return rc, output


def pixel_suite_ok(rc, output):
    return rc == 0 and 'Finished 1 test' in output and 'The test was successful.' in output


def hash_tree(base, rel):
    return {str(p.relative_to(base)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted((base / rel).rglob('*'))
            if p.is_file() and '__pycache__' not in p.parts
            and not (rel == 'odin/controls' and p.name.endswith('_test.odin'))}


def control_texts():
    return [row[:3] for row in (*MUTANTS, *MAC_MUTANTS, *UNIT_MUTANTS, *PIXEL_MUTANTS)]


def main(argv=None):
    if not fault_controls.wanted("test:mac", control_texts()):
        return 0
    parser = argparse.ArgumentParser()
    parser.add_argument('--work-dir', required=True)
    args = parser.parse_args(argv)
    work = Path(args.work_dir)
    raven = (raven_home.output_dir()).resolve()
    resolved = work.resolve()
    if not resolved.is_relative_to(raven) or any(p.is_symlink() for p in (work, *work.parents)):
        print('FAIL: mutation work directory must be a non-symlink path under the Raven output directory', flush=True)
        return 2
    if work.exists() and any(work.iterdir()):
        print('FAIL: mutation work directory must be fresh and empty: ' + str(work), flush=True)
        return 2
    work.mkdir(parents=True, exist_ok=True)
    work = resolved
    failures = []
    try:
        copy_closure(work)
    except (OSError, ValueError) as exc:
        print('FAIL: ' + str(exc), flush=True)
        return 1
    # Pristine bytes for every mutated production file, taken from production.
    pristine = {}
    for _, rel, old, _, _, _ in MUTANTS:
        text = (ROOT / rel).read_text()
        if text.count(old) != 1:
            print('FAIL: mutant source fragment is not unique in production: ' + rel, flush=True)
            return 1
        pristine[rel] = text
    # Raven storage can be outside the checkout. Select the checkout's tool
    # before entering the isolated work tree, which has no mise configuration.
    odin = subprocess.check_output(['mise', 'which', 'odin'], cwd=ROOT, text=True,
                                   timeout=TIMEOUT).strip()
    if not Path(odin).is_absolute() or not Path(odin).is_file():
        print('FAIL: mise did not resolve a local Odin compiler', flush=True)
        return 1
    rc, output = run_suite(work, 'baseline', odin)
    if rc != 0 or f'Finished {EXPECTED_TESTS} tests' not in output or 'All tests were successful.' not in output:
        print('FAIL: baseline suite did not pass on the isolated copy', flush=True)
        return 1
    else:
        print(f'BASELINE-PASS finished {EXPECTED_TESTS} tests', flush=True)
    for name, rel, old, new, test, fragment in MUTANTS:
        target = work / rel
        target.write_text(pristine[rel].replace(old, new))
        rc, output = run_suite(work, 'mutant-' + name, odin)
        killed = (rc != 0 and ('vim_status.' + test) in output and fragment in output)
        if killed:
            print(f'MUTANT-KILLED {name}: test vim_status.{test} reported the expected fragment', flush=True)
        else:
            failures.append(f'mutant {name} was not killed by vim_status.{test}')
            print(f'MUTANT-SURVIVED {name}: expected vim_status.{test} fragment in output', flush=True)
        target.write_text(pristine[rel])
    rc, output = run_suite(work, 'restored', odin)
    if rc != 0 or f'Finished {EXPECTED_TESTS} tests' not in output or 'All tests were successful.' not in output:
        failures.append('restored suite did not pass on the isolated copy')
    else:
        print(f'RESTORED-PASS finished {EXPECTED_TESTS} tests', flush=True)
    for rel in COPY_DIRS:
        if hash_tree(work, rel) != hash_tree(ROOT, rel):
            failures.append('isolated copy differs from production after restore: ' + rel)
    for rel in COPY_FILES:
        if (work / rel).read_bytes() != (ROOT / rel).read_bytes():
            failures.append('isolated copy differs from production after restore: ' + rel)
    # Editor-level phase on an isolated copy of the mac closure.
    mac_texts = {}
    for mac_name, mac_rel, mac_old, mac_new, mac_fragment in MAC_MUTANTS:
        mac_text = (ROOT / mac_rel).read_text()
        if mac_text.count(mac_old) != 1:
            print('FAIL: editor mutant source fragment is not unique in production: ' + mac_rel, flush=True)
            return 1
        mac_texts[mac_rel] = mac_text
    mac_work = work / 'mac-copy'
    try:
        copy_mac_closure(mac_work)
    except (OSError, ValueError) as exc:
        print('FAIL: ' + str(exc), flush=True)
        return 1
    rc, output = run_mac_smoke(mac_work, 'editor-baseline')
    if rc != 0 or MAC_SMOKE_OK not in output or 'smoke-vim check failed' in output:
        failures.append('editor baseline smoke-vim did not pass on the isolated mac copy')
    else:
        print('EDITOR-BASELINE-PASS smoke-vim status bar rendered', flush=True)
    for mac_name, mac_rel, mac_old, mac_new, mac_fragment in MAC_MUTANTS:
        mac_text = mac_texts[mac_rel]
        target = mac_work / mac_rel
        target.write_text(mac_text.replace(mac_old, mac_new))
        rc, output = run_mac_smoke(mac_work, 'editor-mutant-' + mac_name)
        killed = rc != 0 and mac_fragment in output
        if killed:
            print(f'MUTANT-KILLED {mac_name}: smoke-vim reported the expected fragment', flush=True)
        else:
            failures.append(f'mutant {mac_name} was not killed by the smoke-vim oracle')
            print(f'MUTANT-SURVIVED {mac_name}: expected smoke-vim fragment in output', flush=True)
        target.write_text(mac_text)
    rc, output = run_mac_smoke(mac_work, 'editor-restored')
    if rc != 0 or MAC_SMOKE_OK not in output or 'smoke-vim check failed' in output:
        failures.append('restored smoke-vim did not pass on the isolated mac copy')
    else:
        print('EDITOR-RESTORED-PASS smoke-vim status bar rendered', flush=True)
    # Pixel-level phase on the same restored mac copy.
    for pix_name, pix_rel, pix_old, pix_new, pix_fragment in PIXEL_MUTANTS:
        pix_text = (ROOT / pix_rel).read_text()
        if pix_text.count(pix_old) != 1:
            print('FAIL: pixel mutant source fragment is not unique in production: ' + pix_rel, flush=True)
            return 1
        mac_texts[pix_rel] = pix_text
    rc, output = run_mac_test(mac_work, 'pixel-baseline', PIXEL_TEST)
    if not pixel_suite_ok(rc, output):
        failures.append('pixel baseline did not pass on the isolated mac copy')
    else:
        print('PIXEL-BASELINE-PASS finished 1 test', flush=True)
    for pix_name, pix_rel, pix_old, pix_new, pix_fragment in PIXEL_MUTANTS:
        pix_text = mac_texts[pix_rel]
        target = mac_work / pix_rel
        target.write_text(pix_text.replace(pix_old, pix_new))
        rc, output = run_mac_test(mac_work, 'pixel-mutant-' + pix_name, PIXEL_TEST)
        killed = (rc != 0 and pix_fragment in output and PIXEL_TEST in output)
        if killed:
            print(f'MUTANT-KILLED {pix_name}: pixel test main.{PIXEL_TEST} reported the expected fragment', flush=True)
        else:
            failures.append(f'mutant {pix_name} was not killed by the pixel oracle')
            print(f'MUTANT-SURVIVED {pix_name}: expected pixel fragment in output', flush=True)
        target.write_text(pix_text)
    rc, output = run_mac_test(mac_work, 'pixel-restored', PIXEL_TEST)
    if not pixel_suite_ok(rc, output):
        failures.append('restored pixel suite did not pass on the isolated mac copy')
    else:
        print('PIXEL-RESTORED-PASS finished 1 test', flush=True)
    # Unit-level phase: equal-revision damage drop on the same restored copy.
    for unit_name, unit_rel, unit_old, unit_new, unit_test_name, unit_fragment in UNIT_MUTANTS:
        unit_text = (ROOT / unit_rel).read_text()
        if unit_text.count(unit_old) != 1:
            print('FAIL: unit mutant source fragment is not unique in production: ' + unit_rel, flush=True)
            return 1
        mac_texts[unit_rel] = unit_text
    rc, output = run_mac_test(mac_work, 'unit-baseline', UNIT_TEST)
    if not pixel_suite_ok(rc, output):
        failures.append('unit baseline did not pass on the isolated mac copy')
    else:
        print('UNIT-BASELINE-PASS finished 1 test', flush=True)
    for unit_name, unit_rel, unit_old, unit_new, unit_test_name, unit_fragment in UNIT_MUTANTS:
        unit_text = mac_texts[unit_rel]
        target = mac_work / unit_rel
        target.write_text(unit_text.replace(unit_old, unit_new))
        rc, output = run_mac_test(mac_work, 'unit-mutant-' + unit_name, unit_test_name)
        killed = (rc != 0 and unit_fragment in output and unit_test_name in output)
        if killed:
            print(f'MUTANT-KILLED {unit_name}: unit test main.{unit_test_name} reported the expected fragment', flush=True)
        else:
            failures.append(f'mutant {unit_name} was not killed by the unit oracle')
            print(f'MUTANT-SURVIVED {unit_name}: expected unit fragment in output', flush=True)
        target.write_text(unit_text)
    rc, output = run_mac_test(mac_work, 'unit-restored', UNIT_TEST)
    if not pixel_suite_ok(rc, output):
        failures.append('restored unit suite did not pass on the isolated mac copy')
    else:
        print('UNIT-RESTORED-PASS finished 1 test', flush=True)
    for mac_rel, mac_text in mac_texts.items():
        if hashlib.sha256((mac_work / mac_rel).read_bytes()).hexdigest() != \
                hashlib.sha256((ROOT / mac_rel).read_bytes()).hexdigest():
            failures.append('isolated mac copy differs from production after restore: ' + mac_rel)
    if failures:
        for failure in failures:
            print('FAIL: ' + failure, flush=True)
        return 1
    print('Mutation controls passed: baseline, each mutant killed, restored source hash-identical to production.', flush=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
