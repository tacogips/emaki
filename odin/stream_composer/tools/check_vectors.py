#!/usr/bin/env python3
"""Run the Lean scalar oracle against isolated production decisions."""
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

PACKAGE = Path(__file__).resolve().parents[1]
ROOT = PACKAGE.parents[1]

def clean_output(output):
    return not re.search(r'(?i)\b(warning|error|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)

def clean_test(output):
    summaries = re.findall(r'^Finished \d+ tests? in .*$', output, re.MULTILINE)
    return clean_output(output) and len(summaries) == 1 and bool(
        re.fullmatch(r'Finished 1 test in .*? The test was successful\.', summaries[0]))

def mutant_detected(output, code, expected):
    failures = re.findall(r'^\[ERROR\].*\[vectors_test\.odin:\d+:test_lean_vectors\(\)\] (.+?)\s*$', output, re.MULTILINE)
    summary = re.findall(r'^ - decisions\.test_lean_vectors\s+(.+?)\s*$', output, re.MULTILINE)
    return (code == 1 and
            bool(re.search(r'Finished 1 test in .*? The test failed\.', output)) and
            failures == expected and summary == expected[:1] and
            not re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output))

def run(command, log, env=None):
    try:
        result = subprocess.run(command, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=300)
        output, code = result.stdout, result.returncode
    except (OSError, subprocess.TimeoutExpired) as error:
        output, code = str(error), 1
    log.write_text('command: ' + repr(command) + '\n' + output + '\nexit ' + str(code) + '\n')
    if code or not clean_output(output):
        raise RuntimeError(f'{log.name}: exit {code} or unexpected diagnostic')
    return output

def main(stage):
    if not stage.is_dir() or any(stage.iterdir()):
        raise ValueError('vector stage must be an empty directory')
    proofs = PACKAGE / 'proofs'
    env = os.environ.copy()
    env['LEAN_PATH'] = str(stage)
    run(['mise', 'exec', '--', 'lean', '-DwarningAsError=true', '-o', str(stage / 'Verified.olean'), str(proofs / 'Verified.lean')], stage / 'compile.log', env)
    vectors = run(['mise', 'exec', '--', 'lean', '-DwarningAsError=true', '--run', str(proofs / 'Oracle.lean')], stage / 'oracle.log', env)
    (stage / 'vectors.tsv').write_text(vectors)
    spec = importlib.util.spec_from_file_location('vector_test', PACKAGE / 'tools/vector_test.py')
    adapter = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(adapter)
    generated = adapter.generate(vectors)
    # Reject a missing row and an unexpected boundary input as independent controls.
    lines = vectors.splitlines()
    for broken in ('\n'.join(lines[:-1]), vectors.replace('issue\t3\t18446744073709551615', 'issue\t3\t18446744073709551614', 1)):
        try:
            adapter.generate(broken)
        except ValueError:
            continue
        raise RuntimeError('vector inventory negative control was accepted')
    work = stage / 'decisions'
    work.mkdir()
    original = (PACKAGE / 'decisions/decisions.odin').read_text()
    needle = 'return found && assistant && streaming'
    if original.count(needle) != 1:
        raise RuntimeError('live mutation target is not unique')
    decision = work / 'decisions.odin'
    decision.write_text(original)
    (work / 'vectors_test.odin').write_text(generated)
    memflags = ['-define:ODIN_TEST_TRACK_MEMORY=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true']
    for label, options in [('debug', ['-o:none', '-debug']), ('speed', ['-o:speed'])]:
        output = run(['mise', 'exec', '--', 'odin', 'test', str(work), '-define:ODIN_TEST_THREADS=1', *memflags, *options], stage / (label + '.log'))
        if not clean_test(output):
            raise RuntimeError(f'{label}: unexpected test inventory')
    # Exercise the generated expectations against an isolated, compilable fault.
    # A compiler failure or unrelated diagnostic cannot count as rejection.
    command = ['mise', 'exec', '--', 'odin', 'test', str(work), '-define:ODIN_TEST_THREADS=1', *memflags, '-o:none', '-debug']
    controls = [
        ('live', needle, 'return found && assistant', ['live 6']),
        ('rollback', 'if residual { return .Clear }',
         'if residual { return .Discard }', ['settle_submit 1']),
        ('mark', 'if !ready || marked { return .Blocked }',
         'if !ready { return .Blocked }', ['submit_gate 9', 'submit_gate 10', 'submit_gate 11']),
        ('split-overlap', 'return upper, height - upper',
         'return upper, height - upper + height % 2', ['split 1', 'split 3', 'split 4']),
        ('premature-retirement', 'if completed { return .Complete }',
         'if submitted || completed { return .Complete }', ['retire 26', 'retire 30']),
    ]
    for label, target, replacement, expected in controls:
        if original.count(target) != 1:
            raise RuntimeError(f'{label} mutation target is not unique')
        decision.write_text(original.replace(target, replacement))
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=300)
        (stage / (label + '-mutant.log')).write_text('command: ' + repr(command) + '\n' + result.stdout +
                                                     '\nexit ' + str(result.returncode) + '\n')
        if not mutant_detected(result.stdout, result.returncode, expected):
            raise RuntimeError(f'{label} mutant did not fail the expected vector assertions')
        decision.write_text(original)
        output = run(command, stage / (label + '-restored.log'))
        if not clean_test(output):
            raise RuntimeError(f'{label} restored: unexpected test inventory')
    print('77 vectors passed in debug and speed; inventory, live, rollback, mark, split-overlap and premature-retirement mutants rejected; restored passed')

if __name__ == '__main__':
    try:
        main(Path(sys.argv[1]))
    except (ValueError, RuntimeError, IndexError) as error:
        print('FAIL:', error, file=sys.stderr)
        sys.exit(1)
