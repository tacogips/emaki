#!/usr/bin/env python3
"""Run available production checks; fail closed until the full audit exists."""
import hashlib
import json
import os
import re
import signal
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / 'scripts'))
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

def raven_output():
    return (raven_home.output_dir()).resolve()

STAGES = ('lean', 'vectors', 'quint', 'replay', 'debug', *(('speed',) if check_modes.release() else ()),
          'deps', 'native', 'mutations', 'editor')
# Deliberate coverage inventory: changes to either suite require reviewing this
# count, so a silently omitted test cannot produce acceptance evidence.
ODIN_TEST_COUNTS = (23, 24)
MUTANT_NAMES = ('search-backward-prefix', 'split-quarter-edge', 'lease-release-generation',
                'cache-find-scale', 'suffix-pen-clamp', 'bounded-text-control-space',
                'seam-rounding', 'victim-reader-protection', 'admission-publish-before-callback',
                'utf8-suffix-cut', 'lease-generation-reuse', 'editor-status-stats-drop',
                'editor-actual-emission-drop', 'editor-equal-revision-damage-drop',
                'bar-background-fill-swap')
PIXEL_TESTS = ('test_vim_status_bar_pixels', 'test_vim_status_bar_pixels_narrow',
               'test_vim_status_bar_pixels_prompt_custom_and_baseline',
               'test_vim_status_bar_pixels_scales',
               'test_vim_status_bar_pixels_unchanged_zero_churn',
               'test_vim_status_bar_pixels_bounded_cache_stress',
               'test_vim_status_bar_pixels_too_large_fallbacks',
               'test_vim_status_bar_pixels_duplicate_sharing_and_stale',
               'test_vim_status_bar_pixels_independent_ink_mask',
               'test_vim_status_bar_pixels_edges',
               'test_vim_status_bar_pixels_roles_and_gaps')
# Windowless native-host Vim tests (odin/mac/hop_native_test.odin). They run
# inside test:mac, but only this separately filtered exact-count slice proves
# each named test executed rather than merely compiling.
HOST_TESTS = ('test_native_vim_status_host_exclusions', 'test_native_vim_status_lifecycle',
              'test_native_vim_status_caret_hit_and_overlay',
              'test_native_vim_status_reveal_and_failed_key',
              'test_native_vim_status_equal_revision_damage',
              'test_native_vim_status_abandonment_retires',
              'test_native_vim_status_combined_pixels')
PASS_HOOK_TESTS = ('test_pass_hook_real_encode',)
QUINT_WITNESSES = ('sharingAndStale', 'editFailureAndRetire',
                   'oldFramePreservesDamage', 'outOfOrderPublication',
                   'cancelPhases', 'stalePreparation', 'generationExhaustion',
                   'uploadFailureRollback', 'staleSubmissionAndRetirement', 'fourSlotPressure',
                   'capacityPressure')
# Coverage splits reviewed against design.md and accepted by the test node:
# * lean: Bounds.lean proves the exact rational projection (projEdge_*) and
#   UTF-8 width ranges (utf8Width_*); IEEE f32 narrowing and the Odin decoder
#   stay outside the theorems by design and are covered independently by
#   proofs/vectors.py (IEEE-754 f64 with explicit f32 narrowing, strict
#   scalar validation) asserted against production in every selected build.
# * quint: cache.qnt models a reduced two-page / generation<=3 domain; the
#   physical sixteen pages and max(u64) exhaustion are covered by the
#   production Odin lease/cache tests, and replay_test.odin enforces the
#   reduced bound and asserts pages 2..15 stay invalid.
MISSING = {}

def bad_diagnostics(output):
    """Reject explicit failures and skipped checks even after a zero exit."""
    patterns = (
        r'(?m)^\s*\[(?:FAIL(?:ED)?|ERROR)\](?:\s|$)',
        r'(?m)^\s*(?:FAIL(?:ED)?|ERROR)\s*[:\[]',
        r'(?m)^\s*FAILED\s*\(',
        r'(?m)^\s*(?:FAIL|FAILED|ERROR|SKIP|SKIPPED)\s*$',
        r'(?m)^\s*(?:panic|fatal error)\s*:',
        r'(?m)^\s*(?:SKIP|SKIPPED|SKIPPING)\s+\S',
        r'gputest\.init:.*Unavailable',
        r'(?:gt|gputest)\.init\([^\n]*\).*Unavailable',
        r'\bno metal device\b',
        r'(?<!no )memory leak|(?<!0 )leaked allocation|native test.*failed',
        r'\b[1-9][0-9]*\s+(?:memory\s+)?leaks?\b',
        r'\b[1-9][0-9]*\s+leak\(s\)(?!\w)',
        r'\b[1-9][0-9]*\s+(?:bytes?|blocks?)\s+leaked\b',
        r'\b[1-9][0-9]*\s+leaked\s+(?:bytes?|blocks?)\b',
        r'\b[1-9][0-9]*\s+(?:allocations?|resources?|objects?)\s+leaked\b',
        r'\b[1-9][0-9]*\s+leaked\s+(?:allocations?|resources?|objects?)\b',
        r'\b(?:leaks?|bad frees?)\s*[:=]\s*[1-9][0-9]*\b',
        r'\b[1-9][0-9]*\s+bad frees?\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\s+failed\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\s+(?:were|was)\s+failed\b',
        r'\b(?:failed|errors?)\s*[:=]\s*[1-9][0-9]*\b',
        r'\b[1-9][0-9]*\s+(?:errors?|failures?)\b',
        r'\b(?:tests?|checks?)\s+failed\s*[:=]\s*[1-9][0-9]*\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\(s\)\s+failed\b',
        r'\bvalidation error\b|\bmetal validation\b[^\n]*(?:error|failed)',
        r'(?<!0 )\b(?:tests?|checks?)\s+skipped\b(?!\s*[:=]\s*0\b)',
        r'\b[1-9][0-9]*\s+(?:tests?\s+)?skipped\b',
        r'\b[1-9][0-9]*\s+skipped\s+(?:tests?|checks?)\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\s+(?:was|were)\s+skipped\b',
        r'\b(?:tests?|checks?)\s+skipped\s*[:=]\s*[1-9][0-9]*\b',
        r'\bskipped\s*=\s*[1-9][0-9]*\b',
        r'\b(?:skip|skipping)\s*[:\[]',
        r'\[\s*(?:skip|skipped)\s*\]',
        r'(?<!tests )(?<!checks )\bskipped\s*[:\[]',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\(s\)\s+skipped\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\(s\)\s+(?:was|were)\s+skipped\b',
        r'\bskipped\s+[1-9][0-9]*\s+(?:tests?|checks?)(?:\(s\))?\b',
        r'\b0\s+(?:tests?|checks?)\s+(?:run|executed|passed)\b',
        r'\b0\s+(?:tests?|checks?)\(s\)\s+(?:run|executed|passed)\b',
        r'\b0\s+(?:tests?|checks?)\s+(?:was|were)\s+(?:run|executed|passed)\b',
        r'\b(?:ran|executed)\s+0\s+(?:tests?|checks?)(?:\(s\))?\b',
        r'\b(?:tests?|checks?)\s*[:=]\s*0\b',
    )
    return any(re.search(pattern, output, re.IGNORECASE) for pattern in patterns)

def check_test_inventory(package):
    # Both suites use unconditional, top-level @(test) declarations. Catch
    # drift early without deriving the acceptance threshold from the checkout.
    for folder, expected in zip((package, package / 'consumer'), ODIN_TEST_COUNTS):
        actual = sum(len(re.findall(r'^@\(test\)[ \t]*$', path.read_text(), re.M))
                     for path in folder.glob('*.odin'))
        if actual != expected:
            raise ValueError(f'{folder.name}: expected {expected} reviewed tests, found {actual} declarations')


def exact_odin_test_counts(outputs):
    # Require one summary from each test process and none from the standalone run.
    if len(outputs) != 3:
        return False
    for text, count in zip(outputs, (*ODIN_TEST_COUNTS, None)):
        lines = re.findall(r'^Finished .*$', text, re.M)
        if count is None:
            return not lines
        if len(lines) != 1 or not re.fullmatch(
                rf'Finished {count} tests in \S+\. All tests were successful\.', lines[0]):
            return False
    return True


def validate_stage_logs(out, stages, required=STAGES):
    """Check the files that a successful manifest would actually name."""
    if set(stages) != set(required) or len(set(stages.values())) != len(required):
        raise ValueError('stage log inventory is incomplete or duplicated')
    for name in stages.values():
        path = Path(name)
        if path.is_absolute() or len(path.parts) != 1 or path.name != name:
            raise ValueError('stage log must be a relative filename')
        log = out / path
        if log.is_symlink() or not log.is_file() or log.stat().st_size == 0 or log.stat().st_nlink != 1:
            raise ValueError('stage log missing, empty, or aliased: ' + name)

def evidence_path():
    raw = os.environ.get('EMAKI_VIM_STATUS_EVIDENCE', '')
    p = Path(raw)
    if not raw or not p.is_absolute() or '..' in p.parts:
        raise ValueError('EMAKI_VIM_STATUS_EVIDENCE must be an absolute path under the Raven output directory')
    # The runner resolves the configured Raven home. Reject aliases below it.
    for parent in (p, *p.parents):
        if parent.is_symlink():
            raise ValueError(f'symlink in evidence path: {parent}')
    if not p.is_relative_to(raven_output()) or p == raven_output() or not p.is_dir() or any(p.iterdir()):
        raise ValueError('evidence must be a fresh empty directory under the Raven output directory')
    return p

# One mise graph builds the optimized editor once for all three launches.
# Each task still owns its independent process timeout.
SMOKES = ['mise', 'run', 'smoke:mac', ':::', 'smoke:mac-vim', ':::', 'smoke:mac-hop']


def command_timeout(stage, cmd):
    # Every budget has the shared floor; a longer one of its own is kept.
    return max(check_jobs.TIMEOUT, stage_budget(stage, cmd))


def stage_budget(stage, cmd):
    # test:mac includes two Lean checks, multiple Odin builds and two
    # independent Quint runs. Keep individual window smoke deadlines intact.
    if stage == 'native' and cmd == ['mise', 'run', 'test:mac']:
        return 900
    if stage == 'editor' and cmd == SMOKES:
        return 540
    if stage == 'editor' and cmd == ['mise', 'run', 'test:vim-route']:
        return 300
    # Mutations run 20+ isolated builds; the 900s budget was exhausted in
    # the final unit phase on the verify desktop. 1500s bounds the stage
    # while covering the full baseline/mutant/restored sequence.
    return 1500 if stage == 'mutations' else 180


def editor_smokes_passed(text):
    frames = re.findall(r'^emaki: smoke passed \([1-9]\d* steps, [1-9]\d* frames\)$', text, re.MULTILINE)
    uploads = re.findall(r'^emaki: smoke-vim status bar rendered: uploads=[1-9]\d* '
                         r'textures=[1-9]\d* cells=[1-9]\d* leases=0 readers=0$', text, re.MULTILINE)
    return len(frames) == 3 and len(uploads) == 1


def replay_inventory(directory):
    """Require every run and named witness before invoking either Odin build."""
    random = {f'{i}.itf.json' for i in range(100)}
    directed = set(QUINT_WITNESSES)
    hashes = {}
    for item in directory.glob('*.itf.json'):
        if item.is_symlink() or not item.is_file() or item.stat().st_nlink != 1:
            raise ValueError('aliased trace ' + item.name)
        name = item.name
        if name in random:
            random.remove(name)
            required = 61
        else:
            match = re.fullmatch(r'directed_(\w+)_\d+\.itf\.json', name)
            if not match or match[1] not in directed:
                raise ValueError('unknown or repeated trace ' + name)
            directed.remove(match[1])
            required = None
        raw = item.read_bytes()
        trace = json.loads(raw)
        states = trace.get('states') if isinstance(trace, dict) else None
        if not isinstance(states, list) or len(states) < 2 or (required and len(states) != required):
            raise ValueError('incomplete trace ' + name)
        hashes[name] = hashlib.sha256(raw).hexdigest()
    if random or directed:
        raise ValueError('missing traces ' + ', '.join(sorted(random | directed)))
    return hashes


def suite_passed(text, count):
    # Only a filtered executable slice can supply this evidence. Other
    # test:mac prerequisites may independently have a suite of this size.
    summaries = re.findall(r'^Finished .*$', text, re.MULTILINE)
    if len(summaries) != 1:
        return False
    if count == 1:
        return bool(re.fullmatch(r'Finished 1 test in \S+\. The test was successful\.', summaries[0]))
    return bool(re.fullmatch(
        r'Finished %d tests in \S+\. All tests were successful\.' % count, summaries[0]))

def pixel_suite_passed(text):
    return suite_passed(text, len(PIXEL_TESTS))

# Backwards-compatible name for the earlier two-test pixel pair.
pixel_pair_passed = pixel_suite_passed


def run_bounded(cmd, output, env, timeout):
    """Reap the entire foreground command group if a check exceeds its limit."""
    process = subprocess.Popen(cmd, stdout=output, stderr=subprocess.STDOUT,
                               env=env, preexec_fn=os.setpgrp)
    try:
        return process.wait(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
        output.write('FAIL: command exceeded {} seconds and was terminated\n'.format(timeout))
        output.flush()
        return 124


TOOL_PROBES = (('mise', ['mise', '--version']), ('odin', ['mise', 'exec', '--', 'odin', 'version']),
               ('lean', ['mise', 'exec', '--', 'lean', '--version']),
               ('quint', ['mise', 'exec', '--', 'quint', '--version']))


def finish_audit(out, metadata, failures, inputs, fingerprint, required=STAGES):
    """Probe the tool versions, write report.json and publish the manifest only without failures."""
    metadata['failures'] = failures
    metadata['tools'] = {'python': sys.version}
    for name, command in TOOL_PROBES:
        try:
            result = subprocess.run(command, capture_output=True, text=True, check=False,
                                    timeout=check_jobs.TIMEOUT)
            metadata['tools'][name] = {'command': command, 'status': result.returncode, 'output': result.stdout + result.stderr}
            if result.returncode:
                failures.append(name + ': version command failed')
        except subprocess.TimeoutExpired as exc:
            # Partial output is bytes here even for a text run.
            partial = ''.join(part.decode(errors='replace') if isinstance(part, bytes) else part
                              for part in (exc.stdout, exc.stderr) if part)
            diagnostic = 'command exceeded {} seconds and was terminated'.format(check_jobs.TIMEOUT)
            metadata['tools'][name] = {'command': command, 'status': 124, 'output': partial + '\n' + diagnostic}
            failures.append(name + ': version command timed out')
        except OSError as exc:
            metadata['tools'][name] = {'command': command, 'status': 127, 'output': str(exc)}
            failures.append(name + ': version command failed')
    final_inputs = fingerprint()
    for name in sorted(inputs.keys() | final_inputs.keys()):
        if inputs.get(name) != final_inputs.get(name):
            failures.append('input changed during audit: ' + name)
    stages = {stage: stage + '.log' for stage in required}
    try:
        validate_stage_logs(out, stages, required)
    except ValueError as exc:
        failures.append(str(exc))
    (out / 'report.json').write_text(json.dumps(metadata, indent=2) + '\n')
    for failure in failures:
        print('FAIL:', failure)
    if failures:
        print('Incomplete audit; no manifest published. Logs:', out)
        return 1
    # This process is run by the verify node. Publish only after all checks,
    # freshness checks and tool probes have succeeded.
    manifest = dict(metadata, complete=True, stages=stages)
    fd, temporary = tempfile.mkstemp(prefix='.manifest-', dir=out)
    try:
        with os.fdopen(fd, 'w') as f:
            json.dump(manifest, f, indent=2)
            f.write('\n')
            f.flush()
            os.fsync(f.fileno())
        os.replace(temporary, out / 'manifest.json')
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    print('Audit checks completed; manifest published:', out / 'manifest.json')
    return 0


def main():
    import mutation_check

    enabled = fault_controls.wanted("test:mac", mutation_check.control_texts())
    required = STAGES if enabled else [stage for stage in STAGES if stage != "mutations"]
    try:
        out = evidence_path()
        check_test_inventory(ROOT / 'odin/vim_status')
    except ValueError as exc:
        print(exc, file=sys.stderr)
        return 2
    os.chdir(ROOT)
    bases = ('odin', 'vendor/gekko', 'vendor/raven', 'lean-odin', 'proofs', 'specs',
             'replay', 'scripts', 'tests', 'bin',
             '.riela/workflows/vim-status', '.agents/skills/odin-package-design')
    files = ('mise.toml', 'AGENTS.md', 'ODIN-PACKAGES.md', '.gitmodules')
    def fingerprint():
        paths = [ROOT / name for name in files]
        paths.extend(p for base in bases for p in sorted((ROOT / base).rglob('*')))
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in paths if p.is_file() and not p.is_symlink()}
    inputs = fingerprint()
    metadata = {'inputs_sha256': inputs, 'seed': 12345, 'commands': {}, 'command_statuses': {}, 'statuses': {}, 'skipped': [] if enabled else ['mutations']}
    failures = []
    for stage in required:
        log = out / (stage + '.log')
        if stage in MISSING and stage not in ('lean', 'quint', 'native', 'editor'):
            log.write_text('FAIL: ' + MISSING[stage] + '\nexit status: 1\n')
            metadata['commands'][stage] = []
            metadata['command_statuses'][stage] = []
            metadata['statuses'][stage] = 1
            failures.append(stage + ': ' + MISSING[stage])
            continue
        if stage == 'lean':
            commands = [[sys.executable, '-B', 'scripts/formal_part.py', 'odin/vim_status/proofs/Bounds.lean']]
        elif stage == 'vectors':
            commands = [['python3', '-B', 'odin/vim_status/proofs/vectors.py', '--check'],
                        *[['mise', 'exec', '--', 'odin', 'test', 'odin/vim_status', '-vet', '-o:' + mode,
                         '-define:ODIN_TEST_NAMES=test_differential_vectors',
                         '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-define:ODIN_TEST_RANDOM_SEED=12345',
                         '-out:' + str(out / 'vectors-' + mode)]
                          for mode in check_modes.modes()]]
        elif stage == 'replay':
            trace_dir = out / 'replay-traces'
            trace_dir.mkdir()
            replay_hashes = None
            commands = [['mise', 'exec', '--', 'quint', 'run', 'odin/vim_status/cache.qnt', '--backend', 'rust',
                         '--seed=12345', '--max-steps=60', '--max-samples=100', '--n-traces=100',
                         '--invariants=safe', '--out-itf=' + str(trace_dir / '{seq}.itf.json')],
                        ['mise', 'exec', '--', 'quint', 'test', 'odin/vim_status/cache.qnt', '--backend', 'rust',
                         '--seed=12345', '--out-itf=' + str(trace_dir / 'directed_{test}_{seq}.itf.json'),
                         '--match', '^(' + '|'.join(QUINT_WITNESSES) + ')$'],
                        *[['mise', 'exec', '--', 'odin', 'test', 'odin/vim_status', '-vet', '-o:' + mode,
                         '-define:ODIN_TEST_NAMES=test_replay_directed_traces,test_replay_altered_trace_rejected,test_replay_random_traces',
                         '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-define:ODIN_TEST_RANDOM_SEED=12345',
                         '-out:' + str(out / 'replay-' + mode)]
                          for mode in check_modes.modes()]]
        elif stage == 'quint':
            commands = [['mise', 'exec', '--', str(raven_home.raven()), 'quint', 'check', 'odin/vim_status/cache.qnt'],
                        ['mise', 'exec', '--', 'quint', 'test', 'odin/vim_status/cache.qnt', '--backend', 'rust', '--seed=12345', '--match', '^(' + '|'.join(QUINT_WITNESSES) + ')$'],
                        ['mise', 'exec', '--', str(raven_home.raven()), 'quint', 'simulate', 'odin/vim_status/cache.qnt', 'safe', '100', '60', '12345']]
        elif stage == 'mutations':
            commands = [['python3', '-B', 'odin/vim_status/mutation_check.py',
                         '--work-dir', str(out / 'mutations-work')]]
        elif stage in ('debug', 'speed'):
            mode = 'none' if stage == 'debug' else 'speed'  # check-modes: the speed stage is in STAGES only in release
            commands = [['mise', 'exec', '--', 'odin', 'test', pkg, '-vet', '-o:' + mode,
                         '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-define:ODIN_TEST_RANDOM_SEED=12345',
                         '-out:' + str(out / (stage + '-' + name))]
                        for pkg, name in [('odin/vim_status', 'package'), ('odin/vim_status/consumer', 'consumer')]]
            commands.append(['mise', 'exec', '--', 'odin', 'run', 'odin/vim_status/consumer',
                             '-vet', '-o:' + mode, '-out:' + str(out / (stage + '-standalone'))])
        elif stage == 'deps':
            commands = [['python3', '-B', 'odin/vim_status/test_check.py'],
                        ['mise', 'exec', '--', 'python', '-B', '.agents/skills/odin-package-design/scripts/deps.py',
                         'odin/vim_status/consumer', '--require', 'odin/vim_status', '--forbid-tests-under', 'odin'],
                        ['mise', 'run', 'verify:packages']]
        elif stage == 'native':
            commands = [['mise', 'run', task] for task in ('test:mac', 'test:metalview')]
            commands.append(['mise', 'exec', '--', 'odin', 'test', 'odin/mac', '-vet',
                             '-define:ODIN_TEST_INLINE=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                             '-define:ODIN_TEST_RANDOM_SEED=12345',
                             '-define:ODIN_TEST_NAMES=' + ','.join('main.' + n for n in PIXEL_TESTS),
                             '-out:' + str(out / 'native-status-pixels')])
            commands.append(['mise', 'exec', '--', 'odin', 'test', 'odin/mac', '-vet',
                             '-define:ODIN_TEST_INLINE=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                             '-define:ODIN_TEST_RANDOM_SEED=12345',
                             '-define:ODIN_TEST_NAMES=' + ','.join('main.' + n for n in HOST_TESTS),
                             '-out:' + str(out / 'native-status-host')])
            commands.append(['mise', 'exec', '--', 'odin', 'test', 'odin/metalview', '-vet',
                             '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                             '-define:ODIN_TEST_RANDOM_SEED=12345',
                             '-define:ODIN_TEST_NAMES=' + ','.join('metalview.' + n for n in PASS_HOOK_TESTS),
                             '-out:' + str(out / 'native-pass-hook')])
        else:
            commands = [['mise', 'run', 'test:vim-route'], SMOKES]
        metadata['commands'][stage] = commands
        metadata['command_statuses'][stage] = []
        status = 0
        suite_outputs = []
        native_slices = {}
        with log.open('w+') as f:
            for index, cmd in enumerate(commands):
                f.write('$ ' + ' '.join(cmd) + '\n'); f.flush()
                try:
                    env = dict(os.environ, MISE_JOBS="1")
                    if stage == 'replay':
                        env['VIM_STATUS_REPLAY_DIR'] = str(out / 'replay-traces')
                    if stage in ('native', 'editor'):
                        env['MTL_DEBUG_LAYER'] = '1'
                        f.write('MTL_DEBUG_LAYER=1\n'); f.flush()
                    replay_test = stage == 'replay' and cmd[3:5] == ['odin', 'test']
                    if replay_test:
                        current = replay_inventory(trace_dir)
                        if replay_hashes is not None and current != replay_hashes:
                            raise ValueError('replay inputs changed between builds')
                        replay_hashes = current
                        metadata['replay_sha256'] = current
                    start = f.tell()
                    rc = run_bounded(cmd, f, env, command_timeout(stage, cmd))
                    if stage in ('debug', 'speed'):
                        f.seek(start)
                        suite_outputs.append(f.read())
                        f.seek(0, os.SEEK_END)
                    if replay_test:
                        f.seek(start)
                        result = f.read()
                        f.seek(0, os.SEEK_END)
                        marker = f'Vim replay completed {len(replay_hashes)} traces'
                        if (result.splitlines().count(marker) != 1
                                or not re.search(r'^Finished 3 tests in .*All tests were successful\.$', result, re.M)
                                or replay_inventory(trace_dir) != replay_hashes):
                            f.write('FAIL: replay did not consume the full unchanged trace set\n')
                            status = 1
                    if stage == 'native':
                        f.seek(start)
                        native_slices[index] = (rc, f.read())
                        f.seek(0, os.SEEK_END)
                except (OSError, ValueError) as exc:
                    f.write(str(exc) + '\n'); rc = 127
                f.write('exit status: ' + str(rc) + '\n'); f.flush()
                metadata['command_statuses'][stage].append(rc)
                if rc: status = 1
        diagnostics = log.read_text(errors='replace')
        if stage in ('debug', 'speed') and not exact_odin_test_counts(suite_outputs):
            status = 1
            with log.open('a') as f:
                f.write('FAIL: Odin suite counts or success summaries do not match the reviewed inventory\n')
        if stage == 'mutations':
            for marker in ('BASELINE-PASS', 'RESTORED-PASS') + tuple('MUTANT-KILLED ' + name for name in MUTANT_NAMES):
                if marker not in diagnostics:
                    status = 1
                    with log.open('a') as f:
                        f.write('FAIL: missing mutation-control marker: ' + marker + '\n')
        if stage == 'native':
            # Slice indices follow the native command list above:
            # 2 = filtered pixel suite, 3 = filtered host suite,
            # 4 = filtered metalview pass-hook real-encode test.
            filtered = ((2, len(PIXEL_TESTS), 'GPU status-bar pixel tests did not pass as the reviewed suite'),
                        (3, len(HOST_TESTS), 'native Vim host tests did not pass as the reviewed suite'),
                        (4, len(PASS_HOOK_TESTS), 'metalview real-encode pass-hook test did not pass as the single reviewed test'))
            for index, count, message in filtered:
                rc, text = native_slices.get(index, (1, ''))
                if rc != 0 or not suite_passed(text, count):
                    status = 1
                    with log.open('a') as f:
                        f.write('FAIL: ' + message + '\n')
        if stage == 'editor':
            if not editor_smokes_passed(diagnostics):
                status = 1
                with log.open('a') as f:
                    f.write('FAIL: expected three native smoke runs and one fully retired Vim status bar\n')
        if stage == 'quint':
            for witness in QUINT_WITNESSES:
                if not re.search(r'\bok\s+' + re.escape(witness) + r'\s+passed\s+1\s+test\(s\)', diagnostics):
                    status = 1
                    with log.open('a') as f:
                        f.write('FAIL: missing successful Quint witness: ' + witness + '\n')
        if bad_diagnostics(diagnostics):
            status = 1
            with log.open('a') as f:
                f.write('FAIL: native failure, leak, or skipped-check diagnostic detected\n')
        if status:
            failures.append(stage + ': command or diagnostic failed; see ' + str(log))
        if stage in MISSING:
            with log.open('a') as f:
                f.write('FAIL: ' + MISSING[stage] + '\n')
            failures.append(stage + ': ' + MISSING[stage])
            status = 1
        metadata['statuses'][stage] = status
    return finish_audit(out, metadata, failures, inputs, fingerprint, required)


if __name__ == '__main__':
    sys.exit(main())
