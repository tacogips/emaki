#!/usr/bin/env python3
"""Fail-closed preflight for the unfinished stream composer verification.

This is not the integrated verifier: it never publishes a success manifest.
See tests.md for the missing implementation and acceptance stages.
"""
import os
import hashlib
import subprocess
from pathlib import Path
import sys
import re
import shutil

ROOT = Path(__file__).resolve().parents[2]
RAVEN = ROOT / '.raven'
REQUIRED = (
    'odin/stream_composer/proofs/Verified.lean',
    'odin/stream_composer/proofs/Oracle.lean',
    'odin/stream_composer/stream_composer.qnt',
    'odin/stream_composer/replay',
    'odin/stream_composer/example',
)

def run_stage(command, timeout, env=None):
    try:
        result = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, timeout=timeout, env=env)
        return result.stdout, result.returncode
    except subprocess.TimeoutExpired as error:
        # TimeoutExpired.output can be bytes even when text=True. Retain the
        # captured prefix: it is useful failure evidence, not a complete run.
        output = error.output or ''
        if isinstance(output, bytes):
            output = output.decode('utf-8', errors='replace')
        return output + '\ntimed out after ' + str(timeout) + ' seconds\n', 1
    except OSError as error:
        return str(error), 1

LEAN_THEOREMS = '''submit_eligible issue_exact stale_inert settle_exact extent_checked
split_partition anchor_bounded release_conditions release_once submission_failure_preserves
submission_success_publishes submission_success_increments_count reset_before_notify
submission_fresh_id submission_preserves_id_bound submission_preserves_unique_ids
submit_many_identity_invariants exhausted_submission_inert checked_submission_preserves_limit
failed_second_commit_recovers recovery_preserves_visible_state'''.split()

def lean_proof_stage(stage):
    """Audit the reviewed theorem inventory and build its importable module."""
    source = ROOT / 'odin/stream_composer/proofs/Verified.lean'
    raven = ROOT / '.raven/raven'
    inputs = [source, raven, ROOT / 'lean-odin/audit_axioms.py', Path(__file__).resolve()]
    def fingerprint():
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    names = re.findall(r'^theorem\s+(\w+)', source.read_text(), re.MULTILINE)
    lines = ['input sha256: ' + repr(before), 'theorems: ' + repr(names)]
    ok = names == LEAN_THEOREMS
    modules = stage / 'modules'
    modules.mkdir()
    env = os.environ.copy()
    env.update(RAVEN_LEAN_SRC=str(source.parent), RAVEN_LEAN_OLEAN=str(modules),
               LEAN_PATH=str(modules), RAVEN_LEAN_OUT=str(stage / 'lean-out'))
    lines.append('environment: ' + repr({k: env[k] for k in
                 ('RAVEN_LEAN_SRC', 'RAVEN_LEAN_OLEAN', 'LEAN_PATH', 'RAVEN_LEAN_OUT')}))
    for action in ('prove', 'olean'):
        command = [str(raven), 'lean', action, str(source)]
        output, status = run_stage(command, 600, env=env)
        lines += ['command: ' + repr(command), output, 'exit ' + str(status)]
        if status != 0 or re.search(r'(?i)\b(warning|error|sorry|admit|unavailable|skipped)\b|xcodebuild|mise WARN', output):
            ok = False
            break
    artifact = modules / 'Verified.olean'
    valid = artifact.is_file() and not artifact.is_symlink() and artifact.stat().st_size > 0
    unchanged = before == fingerprint()
    lines += ['artifact valid: ' + str(valid), 'inputs unchanged: ' + str(unchanged)]
    (stage.parent / 'lean-proof.log').write_text('\n'.join(lines) + '\n')
    return ok and valid and unchanged

def dependency_stage(stage):
    """Run source closure checks; other dependency controls remain mandatory."""
    tool = '.agents/skills/odin-package-design/scripts/deps.py'
    common = ['--collection', 'emaki=odin', '--forbid-tests-under', 'odin',
              '--forbid', 'vendor/gekko/gputest', '--forbid', 'odin/stream_composer/replay']
    commands = [
        ['mise', 'exec', '--', 'python', '-B', tool, 'odin/stream_composer/decisions',
         *common, '--forbid', 'vendor/gekko'],
        ['mise', 'exec', '--', 'python', '-B', tool, 'odin/stream_composer', *common],
        ['mise', 'exec', '--', 'python', '-B', tool, 'odin/stream_composer/example',
         *common, *sum((['--require', name] for name in (
             'odin/stream', 'odin/document_view', 'odin/editor_scene',
             'odin/rich_editor', 'odin/rich_paint', 'vendor/gekko/window')), [])],
    ]
    def fingerprint():
        inputs = sorted((ROOT / 'odin').rglob('*.odin')) + sorted((ROOT / 'vendor/gekko').rglob('*.odin')) + [ROOT / tool]
        return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in inputs}
    before = fingerprint()
    lines = ['input sha256: ' + repr(before)]
    for command in commands:
        output, status = run_stage(command, 1200)
        lines += ['command: ' + repr(command), output, 'exit ' + str(status)]
        if status != 0 or re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output):
            (stage / 'source-closures.log').write_text('\n'.join(lines) + '\n')
            return False
    unchanged = before == fingerprint()
    lines.append('inputs unchanged: ' + str(unchanged))
    (stage / 'source-closures.log').write_text('\n'.join(lines) + '\n')
    return unchanged

def visibility_stage(stage):
    """Compile an external public consumer, then require a specific private error."""
    inputs = sorted((ROOT / 'odin').rglob('*.odin')) + sorted((ROOT / 'vendor/gekko').rglob('*.odin'))
    def fingerprint():
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    lines = ['input sha256: ' + repr(before)]
    cases = (('public', 'x: sc.Composer\n\t_, _ = sc.history_count(&x)', False),
             ('private', '_ = sc.Owner{}', True))
    ok = True
    for name, body, negative in cases:
        directory = stage / name
        directory.mkdir()
        (directory / 'main.odin').write_text('package main\nimport sc "emaki:stream_composer"\nmain :: proc() {\n\t' + body + '\n}\n')
        command = ['mise', 'exec', '--', 'odin', 'check', str(directory), '-collection:emaki=odin']
        output, status = run_stage(command, 1200)
        lines += ['command: ' + repr(command), output, 'exit ' + str(status)]
        if negative:
            # An unrelated compiler error, timeout or diagnostic is not proof
            # that the private declaration was rejected.
            valid = status != 0 and bool(re.search(r'(?i)(not exported|private|undeclared name).*Owner|Owner.*(not exported|private|undeclared)', output))
            valid = valid and not re.search(r'(?i)timed out|xcodebuild|mise WARN|\bwarning\b', output)
        else:
            valid = status == 0 and not re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output)
        if not valid:
            ok = False
            break
    unchanged = before == fingerprint()
    lines.append('inputs unchanged: ' + str(unchanged))
    (stage / 'visibility.log').write_text('\n'.join(lines) + '\n')
    return ok and unchanged

def direct_import_stage(stage):
    """Audit direct production imports against the reviewed package boundary."""
    allowed = {
        'odin/stream_composer': set('''../../vendor/gekko/gpu ../../vendor/gekko/ime ../../vendor/gekko/text ../../vendor/gekko/ui ../../vendor/gekko/window ../document ../document_view ../editor ../editor_scene ../element_host ../heightmap ../mac/sync ../mac/vim_route ../metalview ../rich ../rich_editor ../rich_layout ../rich_paint ../stream ./decisions base:intrinsics base:runtime core:math core:strings core:sys/darwin/Foundation core:sys/darwin/ObjectiveC core:unicode/utf8'''.split()),
        'odin/stream_composer/decisions': set(),
        'odin/stream_composer/example': set('''../../../vendor/gekko/gpu ../../../vendor/gekko/ime ../../../vendor/gekko/window base:intrinsics base:runtime core:fmt core:os core:strings core:sys/darwin/Foundation core:time emaki:editor emaki:stream_composer vendor:darwin/AppKit'''.split()),
    }
    lines = []
    ok = True
    pattern = re.compile(r'^\s*import\s+(?:[A-Za-z_]\w*\s+)?"([^"\n]+)"\s*(?://.*)?$')
    for directory, permitted in allowed.items():
        paths = sorted(p for p in (ROOT / directory).glob('*.odin') if not p.name.endswith('_test.odin'))
        if not paths:
            lines.append('missing production sources: ' + directory)
            ok = False
        for path in paths:
            content = path.read_bytes()
            lines.append(str(path.relative_to(ROOT)) + ' sha256 ' + hashlib.sha256(content).hexdigest())
            for number, line in enumerate(content.decode('utf-8').splitlines(), 1):
                if re.match(r'^\s*(?:foreign\s+)?import\b', line):
                    match = pattern.fullmatch(line)
                    if not match or match.group(1) not in permitted:
                        lines.append(f'REJECT {path.relative_to(ROOT)}:{number}: {line}')
                        ok = False
                    else:
                        lines.append(f'import {path.relative_to(ROOT)}:{number}: {match.group(1)}')
    (stage / 'direct-imports.log').write_text('\n'.join(lines) + '\n')
    return ok

def linked_libraries_valid(output, binary):
    """Accept only the reviewed system libraries and a complete otool listing."""
    lines = output.splitlines()
    if not lines or lines[0] != str(binary) + ':':
        return False
    allowed = {'/usr/lib/libobjc.A.dylib', '/usr/lib/libSystem.B.dylib'}
    frameworks = {'CoreText', 'CoreFoundation', 'CoreGraphics', 'Foundation',
                  'AppKit', 'Metal', 'MetalKit', 'QuartzCore'}
    libraries = []
    for line in lines[1:]:
        match = re.fullmatch(r'\s+([^\s]+) \(compatibility version [^,]+, current version [^)]+\)', line)
        if not match:
            return False
        path = match.group(1)
        framework = re.fullmatch(r'/System/Library/Frameworks/([^/]+)\.framework/Versions/[^/]+/([^/]+)', path)
        if path not in allowed and not (framework and framework.group(1) == framework.group(2)
                                        and framework.group(1) in frameworks):
            return False
        libraries.append(path)
    return (len(libraries) == len(set(libraries)) and allowed.issubset(libraries)
            and all(any('/' + name + '.framework/' in path for path in libraries)
                    for name in frameworks))

def linked_library_stage(stage):
    binary = stage / 'example'
    commands = [
        ['mise', 'exec', '--', 'odin', 'build', 'odin/stream_composer/example',
         '-collection:emaki=odin', '-out:' + str(binary)],
        ['otool', '-L', str(binary)],
    ]
    inputs = sorted((ROOT / 'odin').rglob('*.odin')) + sorted((ROOT / 'vendor/gekko').rglob('*.odin'))
    def fingerprint():
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    lines = ['input sha256: ' + repr(before)]
    ok = True
    for index, command in enumerate(commands):
        output, status = run_stage(command, 1200)
        lines += ['command: ' + repr(command), output, 'exit ' + str(status)]
        if status != 0 or (index == 0 and re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output)):
            ok = False
            break
        if index == 1 and not linked_libraries_valid(output, binary):
            ok = False
            break
    unchanged = before == fingerprint()
    lines.append('inputs unchanged: ' + str(unchanged))
    (stage / 'linked-libraries.log').write_text('\n'.join(lines) + '\n')
    return ok and unchanged

def native_compile_stage(stage):
    """Compile the native test inventory without requiring a Metal device."""
    if not stage.is_dir() or any(stage.iterdir()):
        return False
    inputs = (sorted((ROOT / 'odin').rglob('*.odin')) +
              sorted((ROOT / 'vendor/gekko').rglob('*.odin')) +
              [ROOT / 'mise.toml', Path(__file__).resolve()])
    def fingerprint():
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    binary = stage / 'composer-native-tests'
    command = ['mise', 'exec', '--', 'odin', 'build', 'odin/stream_composer',
               '-build-mode:test', '-collection:emaki=odin', '-vet', '-o:none', '-debug',
               '-define:ODIN_TEST_INLINE=true', '-define:ODIN_TEST_TRACK_MEMORY=true',
               '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:' + str(binary)]
    output, status = run_stage(command, 1200)
    unchanged = before == fingerprint()
    artifact = binary.is_file() and not binary.is_symlink() and binary.stat().st_size > 0 and os.access(binary, os.X_OK)
    (stage.parent / 'native-compile.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' + output +
        '\nexit ' + str(status) + '\nartifact valid: ' + str(artifact) +
        '\ninputs unchanged: ' + str(unchanged) + '\n')
    return (status == 0 and artifact and unchanged and not
            re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output))

def native_consumer_compile_stage(stage):
    """Build the standalone native consumer in the worker, without launching it."""
    if not stage.is_dir() or any(stage.iterdir()):
        return False
    def fingerprint():
        paths = (list((ROOT / 'odin').rglob('*.odin')) +
                 list((ROOT / 'vendor/gekko').rglob('*.odin')) +
                 [ROOT / 'mise.toml', Path(__file__).resolve()])
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in sorted(paths)}
    before = fingerprint()
    binary = stage / 'composer-consumer'
    command = ['mise', 'exec', '--', 'odin', 'build', 'odin/stream_composer/example',
               '-vet', '-collection:emaki=odin', '-debug', '-out:' + str(binary)]
    output, status = run_stage(command, 1200)
    unchanged = before == fingerprint()
    artifact = binary.is_file() and not binary.is_symlink() and binary.stat().st_size > 0 and os.access(binary, os.X_OK)
    (stage.parent / 'native-consumer-compile.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' + output +
        '\nexit ' + str(status) + '\nartifact valid: ' + str(artifact) +
        '\ninputs unchanged: ' + str(unchanged) + '\n')
    return (status == 0 and artifact and unchanged and not
            re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output))

def native_smoke_stage(stage):
    """Run the real-window smoke probe; this is not full native acceptance."""
    inputs = (sorted((ROOT / 'odin').rglob('*.odin')) +
              sorted((ROOT / 'vendor/gekko').rglob('*.odin')) +
              [ROOT / 'odin/stream_composer/tools/native_smoke.sh',
               ROOT / 'odin/stream_composer/tools/native_stderr.awk'])
    def fingerprint():
        return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
                for path in inputs}
    before = fingerprint()
    command = ['sh', 'odin/stream_composer/tools/native_smoke.sh', str(stage)]
    output, status = run_stage(command, 1200)
    unchanged = before == fingerprint()
    (stage.parent / 'native.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' +
        output + '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) + '\n')
    markers = re.findall(r'^NATIVE_OK (\w+)\s*$', output, re.MULTILINE)
    return (status == 0 and unchanged and markers == ['vim', 'code', 'rich'] and
            not re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output))

def native_test_stage(stage, binary):
    """Execute the worker-built test binary on the verification device."""
    if not stage.is_dir() or any(stage.iterdir()) or not binary.is_file() or binary.is_symlink():
        return False
    inputs = (sorted((ROOT / 'odin').rglob('*.odin')) +
              sorted((ROOT / 'vendor/gekko').rglob('*.odin')) +
              [ROOT / 'mise.toml', Path(__file__).resolve(), binary])
    def fingerprint():
        return {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    command = [str(binary)]
    output, status = run_stage(command, 1200)
    unchanged = before == fingerprint()
    summaries = re.findall(r'Finished (\d+) tests in .*? All tests were successful\.', output)
    (stage.parent / 'native-tests.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' +
        output + '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) + '\n')
    return (status == 0 and unchanged and summaries == ['45'] and
            'Memory tracking is enabled' in output and not
            re.search(r'(?i)\b(skip(?:ped)?|warning|error|unavailable|leak|bad free)\b|xcodebuild|mise WARN', output))

def build_stage(stage, mode):
    """Run both reviewed package inventories with checked memory tracking."""
    inputs = (sorted((ROOT / 'odin').rglob('*.odin')) +
              sorted((ROOT / 'vendor/gekko').rglob('*.odin')) +
              [ROOT / 'mise.toml', Path(__file__).resolve()])
    def fingerprint():
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    lines = ['input sha256: ' + repr(before)]
    options = ['-o:none', '-debug'] if mode == 'debug' else ['-o:speed']
    flags = ['-collection:emaki=odin', '-vet', '-define:ODIN_TEST_INLINE=true',
             '-define:ODIN_TEST_TRACK_MEMORY=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
             '-define:ODIN_TEST_RANDOM_SEED=137']
    ok = True
    for name, package, count in (('composer', 'odin/stream_composer', 45),
                                 ('decisions', 'odin/stream_composer/decisions', 3)):
        command = ['mise', 'exec', '--', 'odin', 'test', package, *flags, *options,
                   '-out:' + str(stage / name)]
        output, status = run_stage(command, 1200)
        lines += ['command: ' + repr(command), output, 'exit ' + str(status)]
        summaries = re.findall(r'Finished (\d+) tests in .*? All tests were successful\.', output)
        if (status != 0 or summaries != [str(count)] or 'Memory tracking is enabled' not in output or
            re.search(r'(?i)\b(skip(?:ped)?|warning|error|unavailable|leak|bad free)\b|xcodebuild|mise WARN', output)):
            ok = False
    unchanged = before == fingerprint()
    lines.append('inputs unchanged: ' + str(unchanged))
    (stage.parent / (mode + '.log')).write_text('\n'.join(lines) + '\n')
    return ok and unchanged

def editor_stage(stage):
    """Run the reviewed component and integration inventories in both builds."""
    def fingerprint():
        paths = (list((ROOT / 'odin').rglob('*.odin')) +
                 list((ROOT / 'tests/editor_integration').rglob('*.odin')) +
                 list((ROOT / 'vendor/gekko').rglob('*.odin')) +
                 [ROOT / 'mise.toml', Path(__file__).resolve()])
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in sorted(paths)}
    before = fingerprint()
    lines = ['input sha256: ' + repr(before)]
    ok = True
    flags = ['-collection:emaki=odin', '-vet', '-define:ODIN_TEST_THREADS=1',
             '-define:ODIN_TEST_INLINE=true',
             '-define:ODIN_TEST_TRACK_MEMORY=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true']
    for mode, options in (('debug', ['-o:none', '-debug']), ('speed', ['-o:speed'])):
        for name, package, count in (('document-view', 'odin/document_view', 69),
                                     ('stream', 'odin/stream', 31),
                                     ('rich-editor', 'odin/rich_editor', 92),
                                     ('editor', 'odin/editor', 102),
                                     ('integration', 'tests/editor_integration', 6)):
            command = ['mise', 'exec', '--', 'odin', 'test', package, *flags, *options,
                       '-out:' + str(stage / (name + '-' + mode))]
            output, status = run_stage(command, 1200)
            lines += ['command: ' + repr(command), output, 'exit ' + str(status)]
            summaries = re.findall(r'Finished (\d+) tests in .*? All tests were successful\.', output)
            valid = (status == 0 and summaries == [str(count)] and
                     'Memory tracking is enabled' in output and
                     not re.search(r'(?i)\b(skip(?:ped)?|warning|error|unavailable|leak|bad free)\b|xcodebuild|mise WARN', output))
            if not valid:
                ok = False
    unchanged = before == fingerprint()
    lines.append('inputs unchanged: ' + str(unchanged))
    (stage.parent / 'editor.log').write_text('\n'.join(lines) + '\n')
    return ok and unchanged

def owner_rollback_control(stage):
    """Mutate a private source copy and require the specific rollback assertion."""
    copy = stage / 'owner-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/commit.odin'
    original = source.read_text()
    target = 'document.Edit{0, uint(n), ""}'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.test_second_commit_failure_clears_private_draft',
               '-out:' + str(stage / 'owner-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'document.Edit{0, 0, ""}') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('owner-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and
                     '[commit_test.odin:' in output and
                     ':test_second_commit_failure_clears_private_draft()] private draft must be cleared' in output and
                     output.count('[ERROR]') == 1)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def finished_stream_control(stage):
    """Require the public owner regression to reject a missing finish gate."""
    copy = stage / 'finish-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/transcript.odin'
    original = source.read_text()
    target = 'if !assistant_finish_target(s,id) {return false,.None}'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.test_finished_stream_is_inert',
               '-out:' + str(stage / 'finish-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, '') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('finish-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and
                     ':test_finished_stream_is_inert()] finished stream must remain inert' in output and
                     output.count('[ERROR]') == 1)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def wrong_id_control(stage):
    """Require an unknown-ID append to remain inert at the public owner."""
    copy = stage / 'wrong-id-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/transcript.odin'
    original = source.read_text()
    target = 'live,e := assistant_append_target(s,id,chunk)'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.test_unknown_stream_id_is_inert',
               '-out:' + str(stage / 'wrong-id-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'live,e := assistant_append_target(s,0,chunk)') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('wrong-id-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and
                     ':test_unknown_stream_id_is_inert()] unknown stream ID must remain inert' in output and
                     output.count('[ERROR]') == 1)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def whitespace_control(stage):
    """Reject an owner that silently discards a whitespace-only draft."""
    copy = stage / 'whitespace-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/owner.odin'
    original = source.read_text()
    target = '\td := read_draft(s)\n\tif policy.submit_gate('
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.test_whitespace_submission_is_preserved',
               '-out:' + str(stage / 'whitespace-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, '\td := read_draft(s)\n\tif d.text == " \\t" {return r}\n\tif policy.submit_gate(') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('whitespace-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and
                     output.count(':test_whitespace_submission_is_preserved()] whitespace submission must succeed') == 2 and
                     output.count('[ERROR]') == 2)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def missing_pane_control(stage):
    """Reject a frame admission fault that drops the visible history pane."""
    copy = stage / 'pane-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/surface.odin'
    original = source.read_text()
    target = 'return s.usable || (clip.width > 0 && clip.height > 0)'
    if original.count(target) != 1:
        return False
    # Keep clip referenced so the fault remains a valid production build.
    replacement = 'return s.usable || (clip.width > 0 && clip.height > 0 && s.usable)'
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.history_empty_prepares_background',
               '-out:' + str(stage / 'pane-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, replacement) if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('pane-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 1 and
                     ':history_empty_prepares_background()] visible history must admit a frame' in output)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def retirement_control(stage):
    """Reject a production wrapper that retires an unfinished frame."""
    copy = stage / 'retirement-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/surface.odin'
    original = source.read_text()
    target = 'return policy.retire(true,true,discard,false,status != 0 && !discard)'
    if original.count(target) != 1:
        return False
    replacement = 'return policy.retire(true,true,discard,false,!discard)'
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.discard_callback_is_not_submission',
               '-out:' + str(stage / 'retirement-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, replacement) if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('retirement-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 1 and
                     ':discard_callback_is_not_submission()] pending frame must remain held' in output)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def key_equivalent_control(stage):
    """Require the native regression to catch a dropped inherited key event."""
    copy = stage / 'equivalent-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/native_input.odin'
    original = source.read_text()
    target = 'return intrinsics.objc_send(bool,(^NS.Object)(v),"emakiKeyEquivalent:",ev)'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.unhandled_key_equivalent_reaches_inherited_implementation',
               '-out:' + str(stage / 'equivalent-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'return false') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('equivalent-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 2 and
                     'inherited result must be returned' in output and
                     'inherited handler must be called once' in output and
                     output.count(':unhandled_key_equivalent_reaches_inherited_implementation()]') == 2)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def candidate_clip_control(stage):
    """Reject a candidate rectangle extending below the text viewport."""
    copy = stage / 'candidate-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/native_geometry.odin'
    original = source.read_text()
    target = 'f32(clipped.width), f32(clipped.height)}, true'
    if original.count(target) != 1:
        return False
    replacement = 'f32(clipped.width), r.h}, true'
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.code_candidate_rect_clips_to_text_content',
               '-out:' + str(stage / 'candidate-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, replacement) if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('candidate-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 2 and
                     'candidate bottom must be clipped' in output and
                     output.count(':code_candidate_rect_clips_to_text_content()]') == 2)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def terminal_probe_control(stage):
    """Check that a completed native probe cannot advance on another timer."""
    copy = stage / 'terminal-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/example/main.odin'
    original = source.read_text()
    target = 'if h.phase >= 7 {return true}'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=main.completed_probe_is_terminal',
               '-out:' + str(stage / 'terminal-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'if h.phase >= 7 {h.phase += 1; return true}') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('terminal-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 2 and
                     output.count(':completed_probe_is_terminal()]') == 2 and
                     'expected h.phase to be 7, got 8' in output and
                     'expected h.phase to be 7, got 9' in output)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def restored_frame_control(stage):
    """Check that a a stale frame cannot satisfy the restored viewport guard."""
    copy = stage / 'frame-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/example/main.odin'
    original = source.read_text()
    target = 'h.presented_sequence > h.restore_sequence'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=main.restored_viewport_requires_new_frame',
               '-out:' + str(stage / 'frame-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'h.presented_sequence >= h.restore_sequence') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('frame-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 1 and
                     output.count(':restored_viewport_requires_new_frame()]') == 1 and
                     'expected !ready_to_advance(&h)' in output)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def mutation_stage(stage):
    """Run available isolated controls, but reject the incomplete mutation inventory."""
    inputs = [ROOT / name for name in (
        'odin/stream_composer/proofs/Verified.lean',
        'odin/stream_composer/proofs/Oracle.lean',
        'odin/stream_composer/decisions/decisions.odin',
        'odin/stream_composer/tools/vector_test.py',
        'odin/stream_composer/tools/check_vectors.py',
        'odin/stream_composer/check.py',
        'odin/stream_composer/commit.odin',
        'odin/stream_composer/commit_test.odin',
        'odin/stream_composer/owner.odin',
        'odin/stream_composer/transcript.odin',
        'odin/stream_composer/owner_test.odin',
        'odin/stream_composer/surface.odin',
        'odin/stream_composer/history_paint_test.odin')]
    def fingerprint():
        # Controls compile copied packages and Gekko. Re-enumeration detects
        # additions and removals as well as modifications during the stage.
        paths = set(inputs)
        for directory in ('odin', 'vendor/gekko', 'tests/editor_integration'):
            paths.update((ROOT / directory).rglob('*.odin'))
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in sorted(paths)}
    before = fingerprint()
    command = ['mise', 'exec', '--', 'python', '-B', str(inputs[4]), str(stage)]
    output, status = run_stage(command, 1800)
    owner_ok = owner_rollback_control(stage)
    finish_ok = finished_stream_control(stage)
    wrong_id_ok = wrong_id_control(stage)
    whitespace_ok = whitespace_control(stage)
    pane_ok = missing_pane_control(stage)
    retirement_ok = retirement_control(stage)
    equivalent_ok = key_equivalent_control(stage)
    candidate_ok = candidate_clip_control(stage)
    terminal_ok = terminal_probe_control(stage)
    frame_ok = restored_frame_control(stage)
    unchanged = before == fingerprint()
    (stage.parent / 'mutations.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' +
        output + '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) +
        '\nowner rollback control passed: ' + str(owner_ok) +
        '\nfinished stream control passed: ' + str(finish_ok) +
        '\nwrong ID control passed: ' + str(wrong_id_ok) +
        '\nwhitespace control passed: ' + str(whitespace_ok) +
        '\nmissing pane control passed: ' + str(pane_ok) +
        '\nretirement control passed: ' + str(retirement_ok) +
        '\nkey equivalent control passed: ' + str(equivalent_ok) +
        '\ncandidate clip control passed: ' + str(candidate_ok) +
        '\nterminal probe control passed: ' + str(terminal_ok) +
        '\nrestored frame control passed: ' + str(frame_ok) +
        '\nFAIL: native pixel and lifecycle mutation acceptance remains unverified\n')
    # Scalar rollback is not proof that the owning submission path rolls back.
    return False

def main(args=None):
    args = [] if args is None else args
    if args not in ([], ['--compile-native']):
        print('FAIL: expected no arguments or --compile-native', file=sys.stderr)
        return 1
    raw = os.environ.get('EMAKI_STREAM_COMPOSER_EVIDENCE', '')
    p = Path(raw)
    if not raw or not p.is_absolute() or '..' in p.parts:
        print('FAIL: evidence path must be absolute and contain no traversal', file=sys.stderr)
        return 1
    try:
        rel = p.relative_to(RAVEN)
        if not rel.parts:
            raise ValueError()
        cur = Path(p.anchor)
        for part in p.parts[1:]:
            cur = cur / part
            if cur.is_symlink():
                raise ValueError()
        if not p.is_dir() or any(p.iterdir()):
            raise ValueError()
    except (ValueError, OSError):
        print('FAIL: evidence must be a fresh empty directory below .raven with no symlinks', file=sys.stderr)
        return 1
    if args == ['--compile-native']:
        stage = p / 'compile'
        stage.mkdir()
        if not native_compile_stage(stage):
            print('FAIL: native test compilation failed, had diagnostics, or inputs changed', file=sys.stderr)
            return 1
        stage = p / 'consumer'
        stage.mkdir()
        if not native_consumer_compile_stage(stage):
            print('FAIL: native consumer compilation failed, had diagnostics, or inputs changed', file=sys.stderr)
            return 1
        print('Native test and consumer compilation passed; device execution and acceptance remain unverified.')
        return 0
    proof = ROOT / 'odin/stream_composer/proofs/Verified.lean'
    control = ROOT / 'odin/stream_composer/tools/check_notification.py'
    stage = p / 'lean'
    stage.mkdir()
    proof_stage = stage / 'proof'
    proof_stage.mkdir()
    if not lean_proof_stage(proof_stage):
        print('FAIL: Lean proof audit failed, inventory changed, or artifact missing', file=sys.stderr)
        return 1
    notification_stage = stage / 'notification'
    notification_stage.mkdir()
    before = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
              for path in (proof, control)}
    command = ['mise', 'exec', '--', 'python', '-B', str(control), str(notification_stage)]
    output, status = run_stage(command, 600)
    after = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
             for path in (proof, control)}
    (p / 'lean.log').write_text('command: ' + repr(command) + '\n' +
                                'input sha256: ' + repr(before) + '\n' + output +
                                '\nexit ' + str(status) + '\n')
    if status != 0 or before != after:
        print('FAIL: Lean notification control failed or inputs changed', file=sys.stderr)
        return 1
    vector_inputs = [ROOT / name for name in (
        'odin/stream_composer/proofs/Verified.lean',
        'odin/stream_composer/proofs/Oracle.lean',
        'odin/stream_composer/decisions/decisions.odin',
        'odin/stream_composer/tools/vector_test.py',
        'odin/stream_composer/tools/check_vectors.py')]
    stage = p / 'vectors'
    stage.mkdir()
    before = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
              for path in vector_inputs}
    command = ['mise', 'exec', '--', 'python', '-B', str(vector_inputs[-1]), str(stage)]
    output, status = run_stage(command, 1200)
    after = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
             for path in vector_inputs}
    (p / 'vectors.log').write_text('command: ' + repr(command) + '\n' +
                                   'input sha256: ' + repr(before) + '\n' + output +
                                   '\nexit ' + str(status) + '\n')
    if status != 0 or before != after:
        print('FAIL: vector control failed or inputs changed', file=sys.stderr)
        return 1
    quint_inputs = [ROOT / name for name in (
        'odin/stream_composer/stream_composer.qnt',
        'odin/stream_composer/tools/verify_replay.py', '.raven/raven')]
    if not all(path.is_file() for path in quint_inputs):
        print('FAIL: Quint inputs or built Raven executable missing', file=sys.stderr)
        return 1
    stage = p / 'quint'
    stage.mkdir()
    before = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
              for path in quint_inputs}
    command = ['mise', 'exec', '--', 'python', '-B', str(quint_inputs[1]),
               '--quint-only', str(stage)]
    output, status = run_stage(command, 1800)
    after = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
             for path in quint_inputs}
    (p / 'quint.log').write_text('command: ' + repr(command) + '\n' +
                                 'input sha256: ' + repr(before) + '\n' + output +
                                 '\nexit ' + str(status) + '\n')
    if status != 0 or before != after:
        print('FAIL: Quint inventory failed or inputs changed', file=sys.stderr)
        return 1
    # Replay compiles the real detached owner and its transitive local sources.
    # Fingerprint the whole Odin tree conservatively until dependency extraction
    # is integrated; a change in any source invalidates this stage.
    replay_inputs = sorted((ROOT / 'odin').rglob('*.odin')) + quint_inputs
    stage = p / 'replay'
    stage.mkdir()
    before = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
              for path in replay_inputs}
    command = ['mise', 'exec', '--', 'python', '-B', str(quint_inputs[1]),
               '--replay', str(stage)]
    output, status = run_stage(command, 3600)
    after = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
             for path in replay_inputs}
    (p / 'replay.log').write_text('command: ' + repr(command) + '\n' +
                                  'input sha256: ' + repr(before) + '\n' + output +
                                  '\nexit ' + str(status) + '\n')
    if status != 0 or before != after:
        print('FAIL: detached replay failed or inputs changed', file=sys.stderr)
        return 1
    # GPU failures remain failures; compilation alone does not establish a pass.
    for mode in ('debug', 'speed'):
        stage = p / mode
        stage.mkdir()
        if not build_stage(stage, mode):
            print('FAIL: ' + mode + ' test stage failed, had diagnostics, or inventory changed', file=sys.stderr)
            return 1
    stage = p / 'deps'
    stage.mkdir()
    if not dependency_stage(stage):
        print('FAIL: dependency source-closure checks failed or inputs changed', file=sys.stderr)
        return 1
    if not visibility_stage(stage):
        print('FAIL: external public/private visibility controls failed or inputs changed', file=sys.stderr)
        return 1
    if not direct_import_stage(stage):
        print('FAIL: direct import boundary check failed', file=sys.stderr)
        return 1
    if not linked_library_stage(stage):
        print('FAIL: linked-library checks failed or inputs changed', file=sys.stderr)
        return 1
    stage = p / 'native'
    stage.mkdir()
    compile_stage = stage / 'compile'
    compile_stage.mkdir()
    if not native_compile_stage(compile_stage):
        print('FAIL: native test compilation failed, had diagnostics, or inputs changed', file=sys.stderr)
        return 1
    consumer_stage = stage / 'consumer'
    consumer_stage.mkdir()
    if not native_consumer_compile_stage(consumer_stage):
        print('FAIL: native consumer compilation failed, had diagnostics, or inputs changed', file=sys.stderr)
        return 1
    test_stage = stage / 'tests'
    test_stage.mkdir()
    if not native_test_stage(test_stage, compile_stage / 'composer-native-tests'):
        print('FAIL: native test execution failed, had diagnostics, or inventory changed', file=sys.stderr)
        return 1
    smoke_stage = stage / 'smoke'
    smoke_stage.mkdir()
    if not native_smoke_stage(smoke_stage):
        print('FAIL: native window smoke failed, had diagnostics, or inputs changed', file=sys.stderr)
        return 1
    stage = p / 'mutations'
    stage.mkdir()
    if not mutation_stage(stage):
        print('FAIL: production mutation inventory incomplete or controls failed', file=sys.stderr)
        return 1
    stage = p / 'editor'
    stage.mkdir()
    if not editor_stage(stage):
        print('FAIL: editor regression stage failed, had diagnostics, or inventory changed', file=sys.stderr)
        return 1
    print('FAIL: native pixel and lifecycle acceptance and mutation stages are not implemented', file=sys.stderr)
    return 1
if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
