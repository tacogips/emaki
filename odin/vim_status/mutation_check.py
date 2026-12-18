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

ROOT = Path(__file__).resolve().parents[2]
COPY_DIRS = ('odin/vim_status', 'odin/vim', 'odin/document',
             'vendor/gekko/gpu', 'vendor/gekko/text', 'vendor/gekko/atlas',
             'vendor/gekko/metal', 'vendor/gekko/paths', 'vendor/raven/quint-odin')
EXPECTED_TESTS = 23
TIMEOUT = 120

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


def copy_closure(work):
    for rel in COPY_DIRS:
        src = ROOT / rel
        if not src.is_dir():
            raise ValueError('missing production directory: ' + rel)
        shutil.copytree(src, work / rel,
                        ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))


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
    print(f'RUN {label}: exit status {rc}; artifact {artifact.name} sha256 {digest}')
    return rc, output


def hash_tree(base, rel):
    return {str(p.relative_to(base)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted((base / rel).rglob('*')) if p.is_file() and '__pycache__' not in p.parts}


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument('--work-dir', required=True)
    args = parser.parse_args(argv)
    work = Path(args.work_dir)
    raven = (ROOT / '.raven').resolve()
    resolved = work.resolve()
    if not resolved.is_relative_to(raven) or any(p.is_symlink() for p in (work, *work.parents)):
        print('FAIL: mutation work directory must be a non-symlink path under .raven')
        return 2
    if work.exists() and any(work.iterdir()):
        print('FAIL: mutation work directory must be fresh and empty: ' + str(work))
        return 2
    work.mkdir(parents=True, exist_ok=True)
    work = resolved
    failures = []
    try:
        copy_closure(work)
    except (OSError, ValueError) as exc:
        print('FAIL: ' + str(exc))
        return 1
    # Pristine bytes for every mutated production file, taken from production.
    pristine = {}
    for _, rel, old, _, _, _ in MUTANTS:
        text = (ROOT / rel).read_text()
        if text.count(old) != 1:
            print('FAIL: mutant source fragment is not unique in production: ' + rel)
            return 1
        pristine[rel] = text
    # Raven storage can be outside the checkout. Select the checkout's tool
    # before entering the isolated work tree, which has no mise configuration.
    odin = subprocess.check_output(['mise', 'which', 'odin'], cwd=ROOT, text=True,
                                   timeout=TIMEOUT).strip()
    if not Path(odin).is_absolute() or not Path(odin).is_file():
        print('FAIL: mise did not resolve a local Odin compiler')
        return 1
    rc, output = run_suite(work, 'baseline', odin)
    if rc != 0 or f'Finished {EXPECTED_TESTS} tests' not in output or 'All tests were successful.' not in output:
        print('FAIL: baseline suite did not pass on the isolated copy')
        return 1
    else:
        print(f'BASELINE-PASS finished {EXPECTED_TESTS} tests')
    for name, rel, old, new, test, fragment in MUTANTS:
        target = work / rel
        target.write_text(pristine[rel].replace(old, new))
        rc, output = run_suite(work, 'mutant-' + name, odin)
        killed = (rc != 0 and ('vim_status.' + test) in output and fragment in output)
        if killed:
            print(f'MUTANT-KILLED {name}: test vim_status.{test} reported the expected fragment')
        else:
            failures.append(f'mutant {name} was not killed by vim_status.{test}')
            print(f'MUTANT-SURVIVED {name}: expected vim_status.{test} fragment in output')
        target.write_text(pristine[rel])
    rc, output = run_suite(work, 'restored', odin)
    if rc != 0 or f'Finished {EXPECTED_TESTS} tests' not in output or 'All tests were successful.' not in output:
        failures.append('restored suite did not pass on the isolated copy')
    else:
        print(f'RESTORED-PASS finished {EXPECTED_TESTS} tests')
    for rel in COPY_DIRS:
        if hash_tree(work, rel) != hash_tree(ROOT, rel):
            failures.append('isolated copy differs from production after restore: ' + rel)
    if failures:
        for failure in failures:
            print('FAIL: ' + failure)
        return 1
    print('Mutation controls passed: baseline, each mutant killed, restored source hash-identical to production.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
