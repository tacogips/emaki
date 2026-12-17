#!/usr/bin/env python3
"""Run available production checks; fail closed until the full audit exists."""
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
RAVEN = ROOT / '.raven'
STAGES = ('lean', 'vectors', 'quint', 'replay', 'debug', 'speed', 'deps', 'native', 'mutations', 'editor')
# Deliberate coverage inventory: changes to either suite require reviewing this
# count, so a silently omitted test cannot produce acceptance evidence.
ODIN_TEST_COUNTS = (16, 19)
QUINT_WITNESSES = ('sharingAndStale', 'editFailureAndRetire',
                   'oldFramePreservesDamage', 'outOfOrderPublication',
                   'cancelPhases', 'stalePreparation', 'generationExhaustion',
                   'uploadFailureRollback')
MISSING = {
    'lean': 'full geometry and text contracts and their proofs remain missing; the arithmetic bounds proof is only partial',
    'vectors': 'differential Lean vectors against production in both builds are missing',
    'quint': 'the reduced cache model does not cover the full presenter protocol or production replay',
    'replay': 'production replay adapter and directed and random traces are missing',
    'native': 'public Gekko pixel fixtures and native cache and lifetime verification under Metal validation are missing',
    'mutations': 'pristine, precisely failing mutant and restored controls are missing',
    'editor': 'rendered native Vim window assertions and complete input, geometry and lifecycle coverage are missing',
}

def bad_diagnostics(output):
    """Reject explicit failures and skipped checks even after a zero exit."""
    patterns = (
        r'gputest\.init:.*Unavailable',
        r'(?:gt|gputest)\.init\([^\n]*\).*Unavailable',
        r'\bno metal device\b',
        r'(?<!no )memory leak|leaked allocation|native test.*failed',
        r'\b[1-9][0-9]*\s+(?:memory\s+)?leaks?\b',
        r'\b(?:leaks?|bad frees?)\s*[:=]\s*[1-9][0-9]*\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\s+failed\b',
        r'\b(?:tests?|checks?)\s+failed\s*[:=]\s*[1-9][0-9]*\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\(s\)\s+failed\b',
        r'\bvalidation error\b|\bmetal validation\b[^\n]*(?:error|failed)',
        r'(?<!0 )\b(?:tests?|checks?)\s+skipped\b(?!\s*[:=]\s*0\b)',
        r'\b[1-9][0-9]*\s+(?:tests?\s+)?skipped\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\s+(?:was|were)\s+skipped\b',
        r'\b(?:tests?|checks?)\s+skipped\s*[:=]\s*[1-9][0-9]*\b',
        r'\b(?:skip|skipping)\s*[:\[]',
        r'\[\s*(?:skip|skipped)\s*\]',
        r'(?<!tests )(?<!checks )\bskipped\s*[:\[]',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\(s\)\s+skipped\b',
        r'\b[1-9][0-9]*\s+(?:tests?|checks?)\(s\)\s+(?:was|were)\s+skipped\b',
        r'\bskipped\s+[1-9][0-9]*\s+(?:tests?|checks?)(?:\(s\))?\b',
        r'\b0\s+(?:tests?|checks?)\s+(?:run|executed|passed)\b',
        r'\b0\s+(?:tests?|checks?)\(s\)\s+(?:run|executed|passed)\b',
        r'\b(?:tests?|checks?)\s*[:=]\s*0\b',
    )
    return any(re.search(pattern, output, re.IGNORECASE) for pattern in patterns)

def exact_odin_test_counts(output):
    counts = re.findall(r'Finished\s+(\d+)\s+tests?\s+in\s+[^\n]*All tests were successful\.', output)
    return tuple(map(int, counts)) == ODIN_TEST_COUNTS

def evidence_path():
    raw = os.environ.get('EMAKI_VIM_STATUS_EVIDENCE', '')
    p = Path(raw)
    if not raw or not p.is_absolute() or '..' in p.parts:
        raise ValueError('EMAKI_VIM_STATUS_EVIDENCE must be an absolute path under .raven')
    # Reject symlinks at every existing component, including .raven itself.
    for parent in (p, *p.parents):
        if parent.is_symlink():
            raise ValueError(f'symlink in evidence path: {parent}')
    if not p.is_relative_to(RAVEN) or p == RAVEN or not p.is_dir() or any(p.iterdir()):
        raise ValueError('evidence must be a fresh empty directory under .raven')
    return p

def main():
    try:
        out = evidence_path()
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
    metadata = {'inputs_sha256': inputs, 'seed': 12345, 'commands': {}, 'command_statuses': {}, 'statuses': {}, 'skipped': []}
    failures = []
    for stage in STAGES:
        log = out / (stage + '.log')
        if stage in MISSING and stage not in ('lean', 'quint', 'native', 'editor'):
            log.write_text('FAIL: ' + MISSING[stage] + '\nexit status: 1\n')
            metadata['commands'][stage] = []
            metadata['command_statuses'][stage] = []
            metadata['statuses'][stage] = 1
            failures.append(stage + ': ' + MISSING[stage])
            continue
        if stage == 'lean':
            commands = [['mise', 'exec', '--', 'raven-lean', 'prove',
                         'odin/vim_status/proofs/Bounds.lean']]
        elif stage == 'quint':
            commands = [['mise', 'exec', '--', 'raven-quint', 'check', 'odin/vim_status/cache.qnt'],
                        ['mise', 'exec', '--', 'quint', 'test', 'odin/vim_status/cache.qnt', '--backend', 'rust', '--seed=12345', '--match', '^(' + '|'.join(QUINT_WITNESSES) + ')$'],
                        ['mise', 'exec', '--', 'raven-quint', 'simulate', 'odin/vim_status/cache.qnt', 'safe', '100', '60', '12345']]
        elif stage in ('debug', 'speed'):
            mode = 'none' if stage == 'debug' else 'speed'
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
        else:
            commands = [['mise', 'run', task] for task in
                        ('test:vim-route', 'smoke:mac', 'smoke:mac-vim', 'smoke:mac-hop')]
        metadata['commands'][stage] = commands
        metadata['command_statuses'][stage] = []
        status = 0
        with log.open('w') as f:
            for cmd in commands:
                f.write('$ ' + ' '.join(cmd) + '\n'); f.flush()
                try:
                    env = dict(os.environ)
                    if stage in ('native', 'editor'):
                        env['MTL_DEBUG_LAYER'] = '1'
                        f.write('MTL_DEBUG_LAYER=1\n'); f.flush()
                    result = subprocess.run(cmd, stdout=f, stderr=subprocess.STDOUT, check=False, env=env)
                    rc = result.returncode
                except OSError as exc:
                    f.write(str(exc) + '\n'); rc = 127
                f.write('exit status: ' + str(rc) + '\n'); f.flush()
                metadata['command_statuses'][stage].append(rc)
                if rc: status = 1
        diagnostics = log.read_text(errors='replace')
        if stage in ('debug', 'speed') and not exact_odin_test_counts(diagnostics):
            status = 1
            with log.open('a') as f:
                f.write('FAIL: Odin suite counts or success summaries do not match the reviewed inventory\n')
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
    metadata['failures'] = failures
    metadata['tools'] = {'python': sys.version}
    for name, command in [('mise', ['mise', '--version']), ('odin', ['mise', 'exec', '--', 'odin', 'version']),
                          ('lean', ['mise', 'exec', '--', 'lean', '--version']),
                          ('quint', ['mise', 'exec', '--', 'quint', '--version'])]:
        try:
            result = subprocess.run(command, capture_output=True, text=True, check=False)
            metadata['tools'][name] = {'command': command, 'status': result.returncode, 'output': result.stdout + result.stderr}
            if result.returncode:
                failures.append(name + ': version command failed')
        except OSError as exc:
            metadata['tools'][name] = {'command': command, 'status': 127, 'output': str(exc)}
            failures.append(name + ': version command failed')
    final_inputs = fingerprint()
    for name in sorted(inputs.keys() | final_inputs.keys()):
        if inputs.get(name) != final_inputs.get(name):
            failures.append('input changed during audit: ' + name)
    (out / 'report.json').write_text(json.dumps(metadata, indent=2) + '\n')
    for failure in failures:
        print('FAIL:', failure)
    if failures:
        print('Incomplete audit; no manifest published. Logs:', out)
        return 1
    # This process is run by the verify node. Publish only after all checks,
    # freshness checks and tool probes have succeeded.
    manifest = dict(metadata, complete=True,
                    stages={stage: stage + '.log' for stage in STAGES})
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

if __name__ == '__main__':
    sys.exit(main())
