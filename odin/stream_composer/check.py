#!/usr/bin/env python3
"""Integrated fail-closed verifier for the stream composer.

Standalone stage entries run one stage without publishing. The integrated
path runs every stage and publishes manifest.json atomically only after
all of them pass with complete logs.
"""
import os
import hashlib
import subprocess
from pathlib import Path
import sys
import re
import shutil
import ast
import json
import importlib.util
from collections import Counter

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
        return output + '\ntimed out after ' + str(timeout) + ' seconds\n', None
    except OSError as error:
        return str(error), None

_TOOL_VERSION_CACHE = None

def tool_versions_lines():
    """Resolved tool paths, version commands and first output lines (cached)."""
    global _TOOL_VERSION_CACHE
    if _TOOL_VERSION_CACHE is not None:
        return list(_TOOL_VERSION_CACHE)
    lines = []
    raven = ROOT / '.raven/raven'
    tools = (
        ('odin', ['mise', 'exec', '--', 'odin', 'version']),
        ('lean', ['mise', 'exec', '--', 'lean', '--version']),
        ('quint', ['mise', 'exec', '--', 'quint', '--version']),
        ('raven', [str(raven), '--version']),
        ('python', [sys.executable, '--version']),
        ('mise', ['mise', '--version']),
        ('otool', ['otool', '--version']),
    )
    for name, argv in tools:
        resolved = shutil.which(argv[0]) if name != 'raven' else (str(raven) if raven.is_file() else 'missing')
        try:
            result = subprocess.run(argv, cwd=ROOT, stdout=subprocess.PIPE,
                                    stderr=subprocess.STDOUT, text=True, timeout=60)
            first = result.stdout.strip().splitlines()[0] if result.stdout.strip() else ''
            code = result.returncode
        except Exception as error:
            first, code = str(error), -1
        lines.append('tool ' + name + ': path=' + str(resolved) + ' command=' + repr(argv) +
                     ' output=' + repr(first) + ' exit=' + str(code))
    _TOOL_VERSION_CACHE = tuple(lines)
    return lines

def sublog_summary(path):
    """Size, fingerprint and command/exit lines for one stage sub-log."""
    try:
        data = path.read_bytes()
        text = data.decode('utf-8', errors='replace')
        picked = [ln for ln in text.splitlines()
                  if ln.startswith('command:') or ln.startswith('exit ') or
                  ln.startswith('inputs unchanged') or ln.startswith('artifact valid')]
        return (path.name + ': bytes=' + str(len(data)) + ' sha256=' + hashlib.sha256(data).hexdigest() +
                ' lines=' + repr(picked))
    except OSError as error:
        return path.name + ': unreadable ' + str(error)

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

def notification_evidence(stage):
    """Independently inspect complete proof-control logs and mutant sources."""
    try:
        source = (ROOT / 'odin/stream_composer/proofs/Verified.lean').read_text()
        cases = (
            ('stale', 'Stale.lean', '(committed, observe committed)',
             '(committed, observe s)', 'theorem reset_before_notify ',
             'theorem submission_fresh_id ',
             r'error: unsolved goals\s+s : SubmissionState\s+⊢ False'),
            ('split-mutant', 'Split.lean', '(height / 2, height - height / 2)',
             '(height / 2, height / 2)', 'theorem split_partition ', 'def clampTop ',
             r'error: omega could not prove the goal:\s+a possible counterexample may satisfy the constraints\s+a ≥ 0\s+where\s+a := ↑height / 2'),
        )
        for label in ('baseline', 'restored', 'split-baseline', 'split-restored'):
            path = stage / (label + '.log')
            if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1 or path.read_text() != '\nexit 0\n':
                return False
        for label, filename, old, new, start, end, diagnostic in cases:
            mutant = stage / filename
            log = stage / (label + '.log')
            if any(p.is_symlink() or not p.is_file() or p.stat().st_nlink != 1 for p in (mutant, log)):
                return False
            if source.count(old) != 1 or mutant.read_text() != source.replace(old, new):
                return False
            match = re.fullmatch(re.escape(str(mutant)) + r':(\d+):\d+: ' + diagnostic + r'\s*\nexit 1\n', log.read_text())
            first = source.count('\n', 0, source.index(start)) + 1
            last = source.count('\n', 0, source.index(end, source.index(start))) + 1
            if not match or not first <= int(match[1]) < last:
                return False
        return True
    except (OSError, ValueError, UnicodeError):
        return False

def notification_stage(stage):
    """Require both proof mutation controls and their complete evidence."""
    inputs = [ROOT / 'odin/stream_composer/proofs/Verified.lean',
              ROOT / 'odin/stream_composer/tools/check_notification.py',
              Path(__file__).resolve()]
    def fingerprint():
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    command = ['mise', 'exec', '--', 'python', '-B', str(inputs[1]), str(stage)]
    output, status = run_stage(command, 600)
    unchanged = before == fingerprint()
    expected = [str(stage),
                'reset_before_notify accepted the original and rejected the stale observer',
                'split_partition accepted the original and rejected the odd-height mutant']
    complete = notification_evidence(stage)
    proof_log = stage.parent.parent / 'lean' / 'lean-proof.log'
    if not proof_log.is_file():
        proof_log = stage.parent / 'lean-proof.log'
    (stage.parent.parent / 'lean.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' + output +
        '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) +
        '\ncontrol logs complete: ' + str(complete) + '\n' +
        sublog_summary(proof_log) + '\n' + '\n'.join(tool_versions_lines()) + '\n')
    return status == 0 and output.splitlines() == expected and complete and unchanged

def vector_evidence(stage):
    """Validate the adapter inventory and each completed control, not just filenames."""
    try:
        def module(name):
            spec = importlib.util.spec_from_file_location(name, ROOT / ('odin/stream_composer/tools/' + name + '.py'))
            value = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(value)
            return value
        runner, adapter = module('check_vectors'), module('vector_test')
        vectors = (stage / 'vectors.tsv').read_text()
        adapter.generate(vectors)
        def output(name, status):
            log = (stage / (name + '.log')).read_text()
            first, sep, rest = log.partition('\n')
            suffix = '\nexit ' + str(status) + '\n'
            if not sep or not first.startswith('command: [') or not rest.endswith(suffix):
                raise ValueError('incomplete control log')
            return rest[:-len(suffix)]
        for name in ('compile', 'oracle'):
            if not runner.clean_output(output(name, 0)):
                return False
        if output('oracle', 0) != vectors:
            return False
        for name in ('debug', 'speed'):
            if not runner.clean_test(output(name, 0)):
                return False
        cases = {'live': ['live 6'], 'rollback': ['settle_submit 1'],
                 'mark': ['submit_gate 9', 'submit_gate 10', 'submit_gate 11'],
                 'split-overlap': ['split 1', 'split 3', 'split 4'],
                 'premature-retirement': ['retire 26', 'retire 30']}
        for label, expected in cases.items():
            if not runner.mutant_detected(output(label + '-mutant', 1), 1, expected):
                return False
            if not runner.clean_test(output(label + '-restored', 0)):
                return False
        return True
    except (OSError, ValueError, UnicodeError, ImportError):
        return False

def vector_stage(stage):
    """Require the complete vector runner inventory and its fresh evidence."""
    inputs = [ROOT / name for name in (
        'odin/stream_composer/proofs/Verified.lean',
        'odin/stream_composer/proofs/Oracle.lean',
        'odin/stream_composer/decisions/decisions.odin',
        'odin/stream_composer/tools/vector_test.py',
        'odin/stream_composer/tools/check_vectors.py',
        'odin/stream_composer/check.py')]
    def fingerprint():
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    command = ['mise', 'exec', '--', 'python', '-B', str(inputs[-2]), str(stage)]
    output, status = run_stage(command, 1200)
    after = fingerprint()
    labels = ('live', 'rollback', 'mark', 'split-overlap', 'premature-retirement')
    names = ['compile.log', 'oracle.log', 'vectors.tsv', 'debug.log', 'speed.log']
    names += [label + suffix + '.log' for label in labels for suffix in ('-mutant', '-restored')]
    complete = all((stage / name).is_file() and not (stage / name).is_symlink()
                   and (stage / name).stat().st_nlink == 1 and (stage / name).stat().st_size > 0
                   for name in names)
    complete = complete and vector_evidence(stage)
    expected = ('77 vectors passed in debug and speed; inventory, live, rollback, mark, '
                'split-overlap and premature-retirement mutants rejected; restored passed')
    unchanged = before == after
    (stage.parent / 'vectors.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' + output +
        '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) +
        '\ncontrol evidence complete: ' + str(complete) + '\n')
    return status == 0 and unchanged and complete and output.splitlines() == [expected]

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
            valid = status == 1 and bool(re.search(r'(?i)(not exported|private|undeclared name).*Owner|Owner.*(not exported|private|undeclared)', output))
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
        'odin/stream_composer/example': set('''../../../vendor/gekko/gpu ../../../vendor/gekko/ime ../../../vendor/gekko/window base:intrinsics base:runtime core:fmt core:mem core:os core:strings core:sys/darwin/Foundation core:time emaki:editor emaki:stream_composer vendor:darwin/AppKit'''.split()),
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

def deps_stage(stage):
    """Run the complete dependency and external visibility inventory."""
    results = (('dependency_stage', dependency_stage(stage)),
               ('visibility_stage', visibility_stage(stage)),
               ('direct_import_stage', direct_import_stage(stage)),
               ('linked_library_stage', linked_library_stage(stage)))
    lines = []
    for name, ok in results:
        lines.append(name + ' passed: ' + str(ok))
    for sub in ('source-closures.log', 'visibility.log', 'direct-imports.log', 'linked-libraries.log'):
        lines.append(sublog_summary(stage / sub))
    lines += tool_versions_lines()
    (stage.parent / 'deps.log').write_text('\n'.join(lines) + '\n')
    return all(ok for _, ok in results)

def native_compile_stage(stage):
    """Compile the native test inventory without requiring a Metal device."""
    if not stage.is_dir() or any(stage.iterdir()):
        return False
    before = native_mutation_fingerprint()
    binary = stage / 'composer-native-tests'
    command = ['mise', 'exec', '--', 'odin', 'build', 'odin/stream_composer',
               '-build-mode:test', '-collection:emaki=odin', '-vet', '-o:none', '-debug',
               '-define:ODIN_TEST_INLINE=true', '-define:ODIN_TEST_TRACK_MEMORY=true',
               '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true', '-out:' + str(binary)]
    output, status = run_stage(command, 1200)
    unchanged = before == native_mutation_fingerprint()
    artifact = binary.is_file() and not binary.is_symlink() and binary.stat().st_size > 0 and os.access(binary, os.X_OK)
    (stage.parent / 'native-compile.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' + output +
        '\nexit ' + str(status) + '\nartifact valid: ' + str(artifact) +
        '\ninputs unchanged: ' + str(unchanged) + '\n')
    ok = (status == 0 and artifact and unchanged and not
          re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output))
    if ok:
        (stage / 'handoff.json').write_text(json.dumps({
            'sources': before, 'binary': hashlib.sha256(binary.read_bytes()).hexdigest()}))
    return bool(ok)

def native_mutation_fingerprint():
    paths = sorted((ROOT / 'odin').rglob('*.odin')) + sorted((ROOT / 'vendor/gekko').rglob('*.odin'))
    paths += [ROOT / 'mise.toml', Path(__file__).resolve()]
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}

def native_mutation_compile_stage(stage):
    """Build isolated GPU-control variants; never run them on the worker."""
    if not stage.is_dir() or any(stage.iterdir()):
        return False
    cases = (
        ('pixel-clip', 'history_paint.odin',
         'p.quads[0] = {v.viewport,v.clip,{0.96,0.97,0.99,1}}',
         'p.quads[0] = {v.viewport,v.viewport,{0.96,0.97,0.99,1}}',
         'stream_composer.history_gpu_clip_selection_pins_and_budget'),
        ('selection', 'history_paint.odin',
         'p.quads[p.q] = {{x+min(a.x,b.x),top,abs(a.x-b.x),20},clip,{0.63,0.80,1,1}}',
         'p.quads[p.q] = {{x+min(a.x,b.x),top,abs(a.x-b.x),20},clip,{0.96,0.97,0.99,1}}',
         'stream_composer.history_gpu_clip_selection_pins_and_budget'),
        ('selection-clip', 'history_paint.odin',
         'p.quads[p.q] = {{x+min(a.x,b.x),top,abs(a.x-b.x),20},clip,{0.63,0.80,1,1}}',
         'p.quads[p.q] = {{x+min(a.x,b.x),top,abs(a.x-b.x),20},v.viewport,{0.63,0.80,1,1}}',
         'stream_composer.history_gpu_clip_selection_pins_and_budget'),
        ('focus-redraw', 'pointer.odin',
         'r := select_locked(s,anchor,pos)\n\tr.redraw = r.redraw || focus_redraw',
         'r := select_locked(s,anchor,pos)\n\tr.redraw = r.redraw',
         'stream_composer.capture_stays_in_original_pane_until_release_or_resize'),
        ('notification', 'surface.odin',
         's.options.release_frame(s.options.user,k.sequence,executed)',
         's.options.release_frame(s.options.user,k.sequence,false)',
         'stream_composer.same_target_both_editors_with_inflight_sends_and_abandonment'),
    )
    before = native_mutation_fingerprint()
    lines = ['input sha256: ' + repr(before)]
    ok = True
    artifacts = {}
    for name, filename, original_text, mutant_text, test in cases:
        source_text = (ROOT / 'odin/stream_composer' / filename).read_text()
        if source_text.count(original_text) != 1:
            lines.append('FAIL: mutation target inventory: ' + name)
            ok = False
            continue
        for variant in ('clean', 'mutant', 'restored'):
            copy = stage / (name + '-' + variant)
            copy.mkdir()
            shutil.copytree(ROOT / 'odin', copy / 'odin')
            for dependency in ('vendor', 'tests'):
                (copy / dependency).symlink_to(ROOT / dependency, target_is_directory=True)
            source = copy / 'odin/stream_composer' / filename
            if variant == 'mutant':
                source.write_text(source_text.replace(original_text, mutant_text))
            binary = stage / (name + '-' + variant + '-test')
            command = ['mise', 'exec', '--', 'odin', 'build', str(source.parent),
                       '-build-mode:test', '-collection:emaki=' + str(copy / 'odin'),
                       '-vet', '-o:none', '-debug', '-define:ODIN_TEST_THREADS=1',
                       '-define:ODIN_TEST_TRACK_MEMORY=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
                       '-define:ODIN_TEST_NAMES=' + test, '-out:' + str(binary)]
            output, status = run_stage(command, 1200)
            valid = (binary.is_file() and not binary.is_symlink() and binary.stat().st_nlink == 1
                     and binary.stat().st_size > 0 and os.access(binary, os.X_OK))
            clean = not re.search(r'(?i)\b(warning|error|unavailable|skipped)\b|xcodebuild|mise WARN', output)
            lines += ['command: ' + repr(command), output, 'exit ' + str(status),
                      'artifact valid: ' + str(valid),
                      'artifact sha256: ' + (hashlib.sha256(binary.read_bytes()).hexdigest() if valid else 'missing')]
            if valid:
                artifacts[binary.name] = hashlib.sha256(binary.read_bytes()).hexdigest()
            if status != 0 or not valid or not clean:
                ok = False
    unchanged = before == native_mutation_fingerprint()
    lines.append('inputs unchanged: ' + str(unchanged))
    (stage.parent / 'native-mutation-compile.log').write_text('\n'.join(lines) + '\n')
    if ok and unchanged:
        (stage / 'artifacts.json').write_text(json.dumps(artifacts, sort_keys=True) + '\n')
        (stage / 'sources.json').write_text(json.dumps(before, sort_keys=True) + '\n')
    return ok and unchanged

def native_mutation_execute_stage(stage, binaries):
    """Execute compiled controls on a device and reject unrelated failures."""
    cases = {
        'pixel-clip': ('history_paint_test.odin', 'history_gpu_clip_selection_pins_and_budget', 'history pixels must stay inside the ancestor clip'),
        'selection': ('history_paint_test.odin', 'history_gpu_clip_selection_pins_and_budget', 'history selection pixels must be visible'),
        'selection-clip': ('history_paint_test.odin', 'history_gpu_clip_selection_pins_and_budget', 'history pixels must stay inside the ancestor clip'),
        'focus-redraw': ('pointer_test.odin', 'capture_stays_in_original_pane_until_release_or_resize', 'expected r.err == .Overflow && r.redraw && s.pane == .History to be true'),
        'notification': ('surface_test.odin', 'same_target_both_editors_with_inflight_sends_and_abandonment', 'frame release notifications must distinguish discarded and executed frames'),
    }
    if not stage.is_dir() or any(stage.iterdir()):
        return False
    paths = [binaries / (name + '-' + variant + '-test')
             for name in cases for variant in ('clean', 'mutant', 'restored')]
    inventory = binaries / 'artifacts.json'
    try:
        if inventory.is_symlink() or inventory.stat().st_nlink != 1:
            return False
        expected = json.loads(inventory.read_text())
        if type(expected) is not dict or set(expected) != {p.name for p in paths}:
            return False
    except (OSError, ValueError, UnicodeError):
        return False
    if any(not p.is_file() or p.is_symlink() or p.stat().st_nlink != 1 or
           not os.access(p, os.X_OK) for p in paths):
        return False
    before = {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}
    if any(expected[p.name] != before[str(p)] for p in paths):
        return False
    ok = True
    for name, (filename, test, message) in cases.items():
        for variant in ('clean', 'mutant', 'restored'):
            binary = binaries / (name + '-' + variant + '-test')
            command = [str(binary)]
            output, status = run_stage(command, 300)
            diagnostic = re.search(r'(?i)\b(warning|unavailable|skip(?:ped)?|leak|bad free)\b|xcodebuild|mise WARN', output)
            summaries = re.findall(r'Finished 1 test in .*? The test (?:was successful|failed)\.', output)
            errors = [line for line in output.splitlines() if '[ERROR]' in line]
            if variant == 'mutant':
                valid = (status == 1 and len(summaries) == 1 and
                         summaries[0].endswith('The test failed.') and len(errors) == 2 and
                         all(re.search(r'\[' + re.escape(filename) + r':\d+:' +
                                       re.escape(test) + r'\(\)\] ' +
                                       re.escape(message) + r'$', line) for line in errors))
            else:
                valid = (status == 0 and len(summaries) == 1 and
                         summaries[0].endswith('The test was successful.') and not errors)
            valid = valid and not diagnostic and 'Memory tracking is enabled' in output
            ok = ok and bool(valid)
            (stage / (name + '-' + variant + '.log')).write_text(
                'command: ' + repr(command) + '\nsha256: ' + before[str(binary)] + '\n' +
                output + '\nexit ' + str(status) + '\naccepted: ' + str(bool(valid)) + '\n')
    unchanged = all(p.is_file() and not p.is_symlink() and p.stat().st_nlink == 1 and
                    hashlib.sha256(p.read_bytes()).hexdigest() == before[str(p)] for p in paths)
    (stage.parent / 'native-mutation-execution.log').write_text(
        'binary sha256: ' + repr(before) + '\ninputs unchanged: ' + str(unchanged) +
        '\ncontrols passed: ' + str(ok) + '\n')
    return ok and unchanged

def native_mutation_handoff_stage(stage, binaries):
    """Execute worker artifacts only against the unchanged checkout that built them."""
    try:
        if not binaries.is_absolute() or '..' in binaries.parts:
            return False
        binaries.relative_to(RAVEN)
        cur = Path(binaries.anchor)
        for part in binaries.parts[1:]:
            cur /= part
            if cur.is_symlink():
                return False
        sources = binaries / 'sources.json'
        if sources.is_symlink() or not sources.is_file() or sources.stat().st_nlink != 1:
            return False
        before = native_mutation_fingerprint()
        if json.loads(sources.read_text()) != before:
            return False
        ok = native_mutation_execute_stage(stage, binaries)
        unchanged = before == native_mutation_fingerprint()
        with (stage.parent / 'native-mutation-execution.log').open('a') as log:
            log.write('checkout inputs unchanged: ' + str(unchanged) + '\n')
        return ok and unchanged
    except (OSError, ValueError, UnicodeError):
        return False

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
    def fingerprint():
        inputs = (sorted((ROOT / 'odin').rglob('*.odin')) +
              sorted((ROOT / 'vendor/gekko').rglob('*.odin')) +
              [ROOT / 'odin/stream_composer/tools/native_smoke.sh',
               ROOT / 'odin/stream_composer/tools/native_stderr.awk'])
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
    def fingerprint():
        inputs = (sorted((ROOT / 'odin').rglob('*.odin')) +
              sorted((ROOT / 'vendor/gekko').rglob('*.odin')) +
              [ROOT / 'mise.toml', Path(__file__).resolve(), binary])
        return {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    command = [str(binary)]
    output, status = run_stage(command, 1200)
    unchanged = before == fingerprint()
    summaries = re.findall(r'Finished (\d+) tests in .*? All tests were successful\.', output)
    (stage.parent / 'native-tests.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' +
        output + '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) + '\n')
    return (status == 0 and unchanged and summaries == ['67'] and
            'Memory tracking is enabled' in output and not
            re.search(r'(?i)\b(skip(?:ped)?|warning|error|unavailable|leak|bad free)\b|xcodebuild|mise WARN', output))

def native_test_handoff_stage(stage, worker):
    """Run a worker-built native inventory only with matching source and binary hashes."""
    try:
        if not worker.is_absolute() or '..' in worker.parts:
            return False
        worker.relative_to(RAVEN)
        current = Path(worker.anchor)
        for part in worker.parts[1:]:
            current /= part
            if current.is_symlink():
                return False
        inventory, binary = worker / 'handoff.json', worker / 'composer-native-tests'
        for path in (inventory, binary):
            if path.is_symlink() or not path.is_file() or path.stat().st_nlink != 1:
                return False
        record = json.loads(inventory.read_text())
        before = native_mutation_fingerprint()
        digest = hashlib.sha256(binary.read_bytes()).hexdigest()
        if record != {'sources': before, 'binary': digest} or not os.access(binary, os.X_OK):
            return False
        ok = native_test_stage(stage, binary)
        unchanged = (before == native_mutation_fingerprint() and
                     not binary.is_symlink() and binary.is_file() and
                     binary.stat().st_nlink == 1 and hashlib.sha256(binary.read_bytes()).hexdigest() == digest)
        with (stage.parent / 'native-tests.log').open('a') as log:
            log.write('handoff inputs unchanged: ' + str(unchanged) + '\n')
        return ok and unchanged
    except (OSError, ValueError, UnicodeError):
        return False

def build_stage(stage, mode):
    """Run both reviewed package inventories with checked memory tracking."""
    def fingerprint():
        inputs = (sorted((ROOT / 'odin').rglob('*.odin')) +
              sorted((ROOT / 'vendor/gekko').rglob('*.odin')) +
              [ROOT / 'mise.toml', Path(__file__).resolve()])
        return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    before = fingerprint()
    lines = ['input sha256: ' + repr(before)]
    options = ['-o:none', '-debug'] if mode == 'debug' else ['-o:speed']
    flags = ['-collection:emaki=odin', '-vet', '-define:ODIN_TEST_THREADS=1', '-define:ODIN_TEST_INLINE=true',
             '-define:ODIN_TEST_TRACK_MEMORY=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
             '-define:ODIN_TEST_RANDOM_SEED=137']
    ok = True
    for name, package, count in (('composer', 'odin/stream_composer', 67),
                                 ('decisions', 'odin/stream_composer/decisions', 3),
                                 ('rows', 'odin/stream_composer/rows', 10),
                                 ('example', 'odin/stream_composer/example', 4)):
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
    lines += tool_versions_lines()
    (stage.parent / (mode + '.log')).write_text('\n'.join(lines) + '\n')
    return ok and unchanged

def editor_fingerprint():
    paths = (list((ROOT / 'odin').rglob('*.odin')) +
             list((ROOT / 'tests/editor_integration').rglob('*.odin')) +
             list((ROOT / 'vendor/gekko').rglob('*.odin')) +
             [ROOT / 'mise.toml', Path(__file__).resolve()])
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(paths)}


def editor_stage(stage):
    """Run the reviewed component and integration inventories in both builds."""
    before = editor_fingerprint()
    lines = ['input sha256: ' + repr(before)]
    ok = True
    # Generate the document_view Lean oracle vectors in this stage and pass
    # them to the document_view tests. A run that reports vectors as not
    # provided, or with a zero family count, fails below; the comparison is
    # never silently skipped.
    dv_proofs = ROOT / 'odin/document_view/proofs'
    dv_olean = stage / 'document-view-olean'
    dv_olean.mkdir(exist_ok=True)
    dv_env = os.environ.copy()
    dv_env.update(RAVEN_LEAN_SRC=str(dv_proofs), RAVEN_LEAN_OLEAN=str(dv_olean),
                  LEAN_PATH=str(dv_olean), RAVEN_LEAN_OUT=str(stage / 'document-view-lean-out'))
    olean_command = [str(ROOT / '.raven/raven'), 'lean', 'olean', str(dv_proofs / 'Verified.lean')]
    output, status = run_stage(olean_command, 1200, env=dv_env)
    lines += ['command: ' + repr(olean_command), output, 'exit ' + str(status)]
    if status != 0 or re.search(r'(?i)\b(warning|error|sorry|admit|unavailable|skipped)\b|xcodebuild|mise WARN', output):
        ok = False
    oracle_command = ['mise', 'exec', '--', 'lean', '-DwarningAsError=true', '--run', str(dv_proofs / 'Oracle.lean')]
    output, status = run_stage(oracle_command, 1200, env=dv_env)
    lines += ['command: ' + repr(oracle_command), output, 'exit ' + str(status)]
    vector_rows = [ln for ln in output.splitlines()
                   if ln.split(' ', 1)[0] in ('extend', 'localize', 'anchor')]
    vectors_path = stage / 'document-view-vectors.txt'
    vectors_ok = (status == 0 and len(vector_rows) == len(output.splitlines()) and
                  {ln.split(' ', 1)[0] for ln in vector_rows} == {'extend', 'localize', 'anchor'} and
                  len(set(vector_rows)) == len(vector_rows) and
                  not re.search(r'(?i)\b(warning|error|sorry|admit|unavailable|skipped)\b|xcodebuild|mise WARN', output))
    if vectors_ok:
        vectors_path.write_text('\n'.join(vector_rows) + '\n')
        lines.append('document_view vectors: rows=' + str(len(vector_rows)) +
                     ' sha256=' + hashlib.sha256(vectors_path.read_bytes()).hexdigest())
    else:
        lines.append('document_view vectors: generation failed')
        ok = False
    test_env = os.environ.copy()
    if vectors_ok:
        test_env['DOCUMENT_VIEW_VECTORS'] = str(vectors_path)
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
            output, status = run_stage(command, 1200,
                                       env=test_env if name == 'document-view' else None)
            lines += ['command: ' + repr(command), output, 'exit ' + str(status)]
            summaries = re.findall(r'Finished (\d+) tests in .*? All tests were successful\.', output)
            valid = (status == 0 and summaries == [str(count)] and
                     'Memory tracking is enabled' in output and
                     not re.search(r'(?i)\b(skip(?:ped)?|warning|error|unavailable|leak|bad free)\b|xcodebuild|mise WARN', output))
            if name == 'document-view':
                compared = re.search(r'document_view vectors: compared extend=(\d+) localize=(\d+) anchor=(\d+)', output)
                valid = (valid and vectors_ok and compared is not None and
                         all(int(n) > 0 for n in compared.groups()) and
                         'document_view vectors: not provided' not in output)
            if not valid:
                ok = False
    unchanged = before == editor_fingerprint()
    lines.append('inputs unchanged: ' + str(unchanged))
    lines += tool_versions_lines()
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

def gutter_boundary_control(stage):
    """Reject admitting a fractional-width gutter with no usable text pixel."""
    copy = stage / 'gutter-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/controls.odin'
    original = source.read_text()
    target = 'lower.width >= inset+1 && lower.height >= 1'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.fractional_gutter_suspends_submission',
               '-out:' + str(stage / 'gutter-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'lower.width > inset && lower.height >= 1') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('gutter-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and
                     output.count('[ERROR]') == 1 and
                     ':fractional_gutter_suspends_submission()] fractional gutter must suspend submission' in output)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def history_pixel_clip_control(stage):
    """Require real GPU readback to reject a history background clip fault."""
    copy = stage / 'pixel-clip-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/history_paint.odin'
    original = source.read_text()
    target = 'p.quads[0] = {v.viewport,v.clip,{0.96,0.97,0.99,1}}'
    if original.count(target) != 1:
        return False
    replacement = 'p.quads[0] = {v.viewport,v.viewport,{0.96,0.97,0.99,1}}'
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_TRACK_MEMORY=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
               '-define:ODIN_TEST_NAMES=stream_composer.history_gpu_clip_selection_pins_and_budget',
               '-out:' + str(stage / 'pixel-clip-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, replacement) if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('pixel-clip-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 2 and
                     sum('history pixels must stay inside the ancestor clip' in line
                         for line in output.splitlines() if '[ERROR]' in line) == 2)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def frame_notification_control(stage):
    """Reject incorrect completion notifications using the real frame lifecycle."""
    copy = stage / 'notification-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/surface.odin'
    original = source.read_text()
    target = 's.options.release_frame(s.options.user,k.sequence,executed)'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_TRACK_MEMORY=true', '-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true',
               '-define:ODIN_TEST_NAMES=stream_composer.same_target_both_editors_with_inflight_sends_and_abandonment',
               '-out:' + str(stage / 'notification-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 's.options.release_frame(s.options.user,k.sequence,false)') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('notification-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 2 and
                     sum('frame release notifications must distinguish discarded and executed frames' in line
                         for line in output.splitlines() if '[ERROR]' in line) == 2 and
                     output.count(':same_target_both_editors_with_inflight_sends_and_abandonment()]') == 2)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic and 'Memory tracking is enabled' in output)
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

def native_candidate_validation_control(stage):
    """Reject clipping a malformed candidate before validating its width."""
    copy = stage / 'native-candidate-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/native_geometry.odin'
    original = source.read_text()
    target = '!valid_box(box) || !valid_box(clip)'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.native_candidate_rejects_invalid_measurements_before_clipping',
               '-out:' + str(stage / 'native-candidate-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, '!valid_box(clip)') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('native-candidate-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            errors = [line for line in output.splitlines() if '[ERROR]' in line]
            valid = (status == 1 and 'Finished 1 test in ' in output and 'The test failed.' in output
                     and any('native candidate negative width must be rejected' in line
                             and ':native_candidate_rejects_invalid_measurements_before_clipping()]' in line
                             for line in errors))
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic)
    return all(results)

def command_composition_control(stage):
    """Reject resolving marked input for a shortcut owned by the host."""
    copy = stage / 'command-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/controls.odin'
    original = source.read_text()
    target = 'if !shortcut {return {}}'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.unrecognized_command_preserves_active_composition',
               '-out:' + str(stage / 'command-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'if !shortcut {resolve_mark(s); return {}}') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('command-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            errors = [line for line in output.splitlines() if '[ERROR]' in line]
            valid = (status == 1 and 'Finished 1 test in ' in output and 'The test failed.' in output
                     and len(errors) == 4 and all('unrecognized_command_preserves_active_composition()]' in line for line in errors)
                     and sum('&& after.marked &&' in line for line in errors) == 2
                     and sum('after.text == ""' in line for line in errors) == 2)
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
    target = 'if h.phase >= 8 {return true}'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=main.completed_probe_is_terminal',
               '-out:' + str(stage / 'terminal-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'if h.phase >= 8 {h.phase += 1; return true}') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('terminal-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 2 and
                     output.count(':completed_probe_is_terminal()]') == 2 and
                     'expected h.phase to be 8, got 9' in output and
                     'expected h.phase to be 8, got 10' in output)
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

def empty_history_focus_control(stage):
    """Reject a history click that leaves an empty pane's editor focused."""
    copy = stage / 'empty-focus-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/pointer.odin'
    original = source.read_text()
    target = 'if event.kind == .Down {return focus_locked(s,.History)}'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.detached_panes_route_focus_and_wheel_independently',
               '-out:' + str(stage / 'empty-focus-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'if event.kind == .Down {return {}}') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('empty-focus-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and
                     all(len(re.findall(r'\[owner_test\.odin:\d+:detached_panes_route_focus_and_wheel_independently\(\)\] ' + re.escape(message), output)) == 2
                         for message in ('expected pointer(&c, {kind = .Down, x = 15, y = 10}).handled to be true',
                                         'expected !d.focused && d.text == \"送る\" to be true',
                                         'expected !insert_text(&c, \"bad\").changed && !key(&c, \"enter\", {.Command}).submitted to be true')) and
                     output.count('[ERROR]') == 6)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic and 'Memory tracking is enabled' in output)
    return all(results)

def caret_reveal_control(stage):
    """Require the multiline insertion test to detect a missing caret reveal."""
    copy = stage / 'caret-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/controls.odin'
    original = source.read_text()
    target = 'if e == .None && changed {ed.engine_scroll_to_caret(engine)}'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.code_multiline_insertion_reveals_caret',
               '-out:' + str(stage / 'caret-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, '') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('caret-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 1 and
                     bool(re.search(r'\[delivery_test\.odin:\d+:code_multiline_insertion_reveals_caret\(\)\] expected ed\.engine_scroll_top\(&s\.input\.code\) > 0 to be true', output)))
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic and 'Memory tracking is enabled' in output)
    return all(results)

def visible_history_frame_control(stage):
    """Detect dropping frames when only clipped history is visible."""
    copy = stage / 'visible-frame-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/surface.odin'
    original = source.read_text()
    target = 'return s.usable || (clip.width > 0 && clip.height > 0)'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.history_empty_prepares_background',
               '-out:' + str(stage / 'visible-frame-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'return s.usable') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('visible-frame-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 1 and
                     bool(re.search(r'\[history_paint_test\.odin:\d+:history_empty_prepares_background\(\)\] visible history must admit a frame', output)))
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic and 'Memory tracking is enabled' in output)
    return all(results)

def final_release_control(stage):
    """Detect loss of the reentry guard during final owner release."""
    copy = stage / 'final-release-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/owner.odin'
    original = source.read_text()
    target = 'c.state = &guard'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.final_release_reentry_is_guarded_after_owner_is_freed',
               '-out:' + str(stage / 'final-release-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, '_ = guard; c.state = nil') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('final-release-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 2 and
                     len(re.findall(r'\[release_independent_test\.odin:\d+:final_release_reentry_is_guarded_after_owner_is_freed\(\)\]', output)) == 2 and
                     'expected p.read_error to be Busy, got Closed' in output and
                     'expected p.destroy_error to be Busy, got None' in output)
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic and 'Memory tracking is enabled' in output)
    return all(results)

def editor_focus_redraw_control(stage):
    """Require a redraw when editor focus changes before pointer failure."""
    copy = stage / 'editor-focus-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/pointer.odin'
    original = source.read_text()
    target = 'r := editor_pointer_focused(s,event,clip)\n\tr.redraw = r.redraw || focus_redraw'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.history_hit_position_rejects_overflow',
               '-out:' + str(stage / 'editor-focus-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'r := editor_pointer_focused(s,event,clip)\n\t_ = focus_redraw') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('editor-focus-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 1 and
                     bool(re.search(r'\[pointer_test\.odin:\d+:history_hit_position_rejects_overflow\(\)\] expected r.redraw to be true', output)))
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic and 'Memory tracking is enabled' in output)
    return all(results)

def strip_cache_control(stage):
    """Detect retained cached sprites when only the history role strip is visible."""
    copy = stage / 'strip-cache-copy'
    copy.mkdir()
    shutil.copytree(ROOT / 'odin', copy / 'odin')
    for name in ('vendor', 'tests'):
        (copy / name).symlink_to(ROOT / name, target_is_directory=True)
    source = copy / 'odin/stream_composer/history_paint.odin'
    original = source.read_text()
    target = 'line.sprite.scale != scale || text_clip.width == 0 || text_clip.height == 0'
    if original.count(target) != 1:
        return False
    command = ['mise', 'exec', '--', 'odin', 'test', str(source.parent),
               '-collection:emaki=' + str(copy / 'odin'), '-define:ODIN_TEST_THREADS=1',
               '-define:ODIN_TEST_NAMES=stream_composer.history_strip_only_clip_does_not_prepare_text',
               '-out:' + str(stage / 'strip-cache-test')]
    results = []
    for label in ('clean', 'mutant', 'restored'):
        source.write_text(original.replace(target, 'line.sprite.scale != scale || (text_clip.width < 0 && text_clip.height < 0)') if label == 'mutant' else original)
        output, status = run_stage(command, 300)
        (stage / ('strip-cache-' + label + '.log')).write_text(
            'command: ' + repr(command) + '\n' + output + '\nexit ' + str(status) + '\n')
        diagnostic = re.search(r'(?i)\b(warning|unavailable|skipped|leak|bad free)\b|xcodebuild|mise WARN', output)
        if label == 'mutant':
            valid = (status == 1 and 'Finished 1 test in ' in output and
                     'The test failed.' in output and output.count('[ERROR]') == 1 and
                     bool(re.search(r'\[history_paint_test\.odin:\d+:history_strip_only_clip_does_not_prepare_text\(\)\] expected p\.q == 2 && p\.n == 0 && p\.records == 0 && p\.bytes == 0 && p\.uploads == 0 && line\.sprite == nil to be true', output)))
        else:
            valid = status == 0 and bool(re.search(r'Finished 1 test in .*? The test was successful\.', output))
        results.append(valid and not diagnostic and 'Memory tracking is enabled' in output)
    return all(results)

def mutation_stage(stage):
    """Run every isolated control; pass only when all controls and inputs pass."""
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
    vector_summary = ('77 vectors passed in debug and speed; inventory, live, rollback, mark, '
                      'split-overlap and premature-retirement mutants rejected; restored passed')
    vector_ok = status == 0 and output.splitlines() == [vector_summary] and vector_evidence(stage)
    owner_ok = owner_rollback_control(stage)
    finish_ok = finished_stream_control(stage)
    wrong_id_ok = wrong_id_control(stage)
    whitespace_ok = whitespace_control(stage)
    pane_ok = missing_pane_control(stage)
    gutter_ok = gutter_boundary_control(stage)
    native_binaries = stage / 'native-binaries'
    native_binaries.mkdir()
    native_compile_ok = native_mutation_compile_stage(native_binaries)
    native_execution = stage / 'native-execution'
    native_execution.mkdir()
    native_device_ok = (native_compile_ok and
                        native_mutation_execute_stage(native_execution, native_binaries))
    pixel_clip_ok = history_pixel_clip_control(stage)
    notification_ok = frame_notification_control(stage)
    retirement_ok = retirement_control(stage)
    equivalent_ok = key_equivalent_control(stage)
    candidate_ok = candidate_clip_control(stage)
    native_candidate_ok = native_candidate_validation_control(stage)
    terminal_ok = terminal_probe_control(stage)
    command_ok = command_composition_control(stage)
    frame_ok = restored_frame_control(stage)
    empty_focus_ok = empty_history_focus_control(stage)
    caret_ok = caret_reveal_control(stage)
    visible_frame_ok = visible_history_frame_control(stage)
    final_release_ok = final_release_control(stage)
    editor_focus_ok = editor_focus_redraw_control(stage)
    strip_cache_ok = strip_cache_control(stage)
    unchanged = before == fingerprint()
    ok = (vector_ok and owner_ok and finish_ok and wrong_id_ok and whitespace_ok and
          pane_ok and gutter_ok and native_compile_ok and native_device_ok and
          pixel_clip_ok and notification_ok and retirement_ok and equivalent_ok and
          candidate_ok and native_candidate_ok and terminal_ok and command_ok and
          frame_ok and empty_focus_ok and caret_ok and visible_frame_ok and
          final_release_ok and editor_focus_ok and strip_cache_ok and unchanged)
    (stage.parent / 'mutations.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' +
        output + '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) +
        '\nvector mutation evidence passed: ' + str(vector_ok) +
        '\nowner rollback control passed: ' + str(owner_ok) +
        '\nfinished stream control passed: ' + str(finish_ok) +
        '\nwrong ID control passed: ' + str(wrong_id_ok) +
        '\nwhitespace control passed: ' + str(whitespace_ok) +
        '\nmissing pane control passed: ' + str(pane_ok) +
        '\ngutter boundary control passed: ' + str(gutter_ok) +
        '\nnative mutation compilation passed: ' + str(native_compile_ok) +
        '\nnative mutation device controls passed: ' + str(native_device_ok) +
        '\nhistory pixel clip control passed: ' + str(pixel_clip_ok) +
        '\nframe notification control passed: ' + str(notification_ok) +
        '\nretirement control passed: ' + str(retirement_ok) +
        '\nkey equivalent control passed: ' + str(equivalent_ok) +
        '\ncandidate clip control passed: ' + str(candidate_ok) +
        '\nnative candidate validation control passed: ' + str(native_candidate_ok) +
        '\nterminal probe control passed: ' + str(terminal_ok) +
        '\ncommand composition control passed: ' + str(command_ok) +
        '\nrestored frame control passed: ' + str(frame_ok) +
        '\nempty history focus control passed: ' + str(empty_focus_ok) +
        '\ncaret reveal control passed: ' + str(caret_ok) +
        '\nvisible history frame control passed: ' + str(visible_frame_ok) +
        '\nfinal release reentry control passed: ' + str(final_release_ok) +
        '\neditor focus redraw control passed: ' + str(editor_focus_ok) +
        '\nstrip cache control passed: ' + str(strip_cache_ok) +
        '\nnative pixel and lifecycle mutation acceptance ' +
        ('passed\n' if ok else 'remains unverified\n'))
    return ok

def replay_fingerprint():
    """Re-enumerate replay's conservative source inventory on every call."""
    paths = set()
    for directory in ('odin', 'vendor/gekko', 'vendor/raven'):
        paths.update((ROOT / directory).rglob('*.odin'))
    paths.update(ROOT / name for name in (
        'odin/stream_composer/stream_composer.qnt',
        'odin/stream_composer/tools/verify_replay.py',
        'odin/stream_composer/check.py', 'scripts/odin_paths.py', '.raven/raven'))
    return {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted(paths)}


def quint_evidence(stage, output):
    """Require the runner's exact summary and fresh, complete trace evidence."""
    lines = output.splitlines()
    if len(lines) != 3 or lines[0] != str(stage) or lines[2] != 'Quint inventory: 106 traces; truncated control rejected':
        return False
    try:
        counts = ast.literal_eval(lines[1])
        required = {'init', 'mark', 'unmark', 'insert', 'submit', 'start', 'append',
                    'finish', 'focus', 'undo', 'redo', 'close', 'open', 'failure-1', 'select', 'selectrev', 'selectall', 'copy',
                    'failure-2', 'sent-0', 'sent-1', 'unknown-id'}
        if (type(counts) is not dict or counts.get('states') != 4161 or
                any(type(counts.get(k)) is not int or counts[k] <= 0 for k in required)):
            return False
        expected = {'compositionTest', 'atomicTest', 'richTest', 'interleaveTest', 'lifecycleTest', 'selectionTest'}
        directed = list((stage / 'directed').glob('*.itf.json'))
        if {p.name for p in directed} != {name + '.itf.json' for name in expected}:
            return False
        traces = directed[:]
        for seed in (42, 137):
            samples = list((stage / f'sim-{seed}').glob('.raven/traces.*/*.itf.json'))
            if len(samples) != 50:
                return False
            traces.extend(samples)
        logs = [stage / (name + '.log') for name in ('check', 'typecheck', 'directed', 'sim-42', 'sim-137')]
        controls = [stage / (name + '.json') for name in ('missing', 'unknown', 'changed', 'truncated')]
        for path in traces + logs + controls:
            if not path.is_file() or path.is_symlink() or path.stat().st_nlink != 1 or path.stat().st_size == 0:
                return False
        # Recompute the inventory from the evidence rather than trusting the
        # child process's printed summary. Check each negative control against
        # the original trace so unrelated or empty files cannot stand in for it.
        from importlib.util import spec_from_file_location, module_from_spec
        spec = spec_from_file_location('composer_replay_inventory', ROOT / 'odin/stream_composer/tools/verify_replay.py')
        runner = module_from_spec(spec)
        spec.loader.exec_module(runner)
        actual = Counter()
        for path in traces:
            length = runner.DIRECTED[path.name.split('.')[0]] if path in directed else 41
            runner.inspect_trace(path, length, actual)
        if dict(actual) != counts:
            return False
        original = json.loads((stage / 'directed/atomicTest.itf.json').read_text())
        for label in ('missing', 'unknown', 'changed', 'truncated'):
            mutated = json.loads(json.dumps(original))
            if label == 'missing':
                del mutated['states'][1]['owners'][0]['draft']
            elif label == 'unknown':
                mutated['states'][1]['input']['op'] = 'invalid'
            elif label == 'changed':
                mutated['states'][1]['outcome']['changed'] = False
            else:
                mutated['states'].pop()
            if json.loads((stage / (label + '.json')).read_text()) != mutated:
                return False
        commands = [
            ([runner.RAVEN, 'quint', 'check', runner.MODEL], ROOT),
            (['quint', 'typecheck', runner.MODEL], ROOT),
            (['quint', 'test', runner.MODEL, '--backend', 'rust', '--match', 'Test$',
              '--seed=42', '--out-itf', stage / 'directed/{test}.itf.json'], ROOT),
        ] + [([runner.RAVEN, 'quint', 'simulate', runner.MODEL, 'safe', '50', '40', str(seed)],
              stage / f'sim-{seed}') for seed in (42, 137)]
        for log, (command, cwd) in zip(logs, commands):
            content = log.read_text()
            prefix = 'command: ' + repr([str(arg) for arg in command]) + '\ncwd: ' + str(cwd) + '\n'
            if not content.startswith(prefix) or not content.endswith('\nexit 0\n'):
                return False
            body = content[len(prefix):-len('\nexit 0\n')]
            if re.search(r'(?i)\b(warning|unavailable|skipped)\b|xcodebuild|mise WARN', body):
                return False
        return True
    except (OSError, ValueError, SyntaxError, TypeError, KeyError, IndexError, UnicodeError):
        return False


def replay_evidence(stage, output):
    lines = output.splitlines()
    if len(lines) != 6:
        return False
    if not quint_evidence(stage, '\n'.join(lines[:2] +
            ['Quint inventory: 106 traces; truncated control rejected']) + '\n'):
        return False
    summary = 'Replayed 106 traces (stream_composer) leaks=0 bad_frees=0'
    if lines[2:] != [f'{mode} {phase} {summary}' for mode in ('debug', 'speed')
                     for phase in ('clean', 'restored')]:
        return False
    expected = {'missing': 'step 1 action insert kind DECODE',
                'unknown': 'step 1 action invalid kind ACTION_REJECTED',
                'changed': 'step 1 action insert kind STATE_MISMATCH'}
    try:
        paths = sorted((stage / 'directed').glob('*.itf.json'))
        for seed in (42, 137):
            paths.extend(sorted((stage / f'sim-{seed}').glob('.raven/traces.*/*.itf.json')))
        for mode in ('debug', 'speed'):
            exe = stage / ('replay-' + mode)
            if not exe.is_file() or exe.is_symlink() or exe.stat().st_nlink != 1 or exe.stat().st_size == 0:
                return False
            for label in ('build', 'clean', 'restored', *expected):
                name = f'build-{mode}' if label == 'build' else f'{mode}-{label}'
                path = stage / (name + '.log')
                if (not path.is_file() or path.is_symlink() or
                        path.stat().st_nlink != 1 or path.stat().st_size == 0):
                    return False
                data = path.read_text()
                flags = ['-o:none', '-debug'] if mode == 'debug' else ['-o:speed']
                command = (['odin', 'build', str(ROOT / 'odin/stream_composer/replay'),
                            '-collection:emaki=odin', '-vet', *flags, '-out:' + str(exe)]
                           if label == 'build' else
                           [str(exe), *([str(p) for p in paths] if label in ('clean', 'restored')
                                        else [str(stage / (label + '.json'))])])
                prefix = 'command: ' + repr(command) + '\ncwd: ' + str(ROOT) + '\n'
                if not data.startswith(prefix):
                    return False
                if re.search(r'(?i)\b(warning|unavailable|skipped)\b|xcodebuild|mise WARN', data):
                    return False
                if label in expected:
                    if not data.endswith('\nexit 1\n') or data.count(expected[label]) != 1:
                        return False
                elif not data.endswith('\nexit 0\n'):
                    return False
                elif label in ('clean', 'restored') and data.count(summary) != 1:
                    return False
        return True
    except (OSError, UnicodeError):
        return False


def replay_stage(stage):
    before = replay_fingerprint()
    command = ['mise', 'exec', '--', 'python', '-B',
               str(ROOT / 'odin/stream_composer/tools/verify_replay.py'),
               '--replay', str(stage)]
    output, status = run_stage(command, 3600)
    after = replay_fingerprint()
    unchanged = before == after
    evidence_ok = status == 0 and replay_evidence(stage, output)
    (stage.parent / 'replay.log').write_text(
        'command: ' + repr(command) + '\ninput sha256: ' + repr(before) + '\n' +
        output + '\nexit ' + str(status) + '\ninputs unchanged: ' + str(unchanged) + '\n' +
        ('final input sha256: ' + repr(after) + '\n' if not unchanged else '') +
        'evidence complete: ' + str(evidence_ok) + '\n')
    return status == 0 and unchanged and evidence_ok


def quint_stage(stage):
    """Run and validate the complete independent Quint trace inventory."""
    quint_inputs = [ROOT / name for name in (
        'odin/stream_composer/stream_composer.qnt',
        'odin/stream_composer/tools/verify_replay.py', '.raven/raven',
        'odin/stream_composer/check.py')]
    if not all(path.is_file() for path in quint_inputs):
        return False
    before = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
              for path in quint_inputs}
    command = ['mise', 'exec', '--', 'python', '-B', str(quint_inputs[1]),
               '--quint-only', str(stage)]
    output, status = run_stage(command, 1800)
    after = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
             for path in quint_inputs}
    (stage.parent / 'quint.log').write_text('command: ' + repr(command) + '\n' +
                                 'input sha256: ' + repr(before) + '\n' + output +
                                 '\nexit ' + str(status) + '\n')
    evidence_ok = quint_evidence(stage, output) if status == 0 else False
    with (stage.parent / 'quint.log').open('a') as log:
        log.write('inputs unchanged: ' + str(before == after) + '\nevidence complete: ' + str(evidence_ok) + '\n')
    if status != 0 or before != after or not evidence_ok:
        return False
    return True

def native_stage(stage):
    """Compile and run the complete currently available native inventory."""
    compile_dir = stage / 'compile'
    compile_dir.mkdir()
    if not native_compile_stage(compile_dir):
        return False
    consumer_dir = stage / 'consumer'
    consumer_dir.mkdir()
    if not native_consumer_compile_stage(consumer_dir):
        return False
    test_dir = stage / 'tests'
    test_dir.mkdir()
    if not native_test_stage(test_dir, compile_dir / 'composer-native-tests'):
        return False
    smoke_dir = stage / 'smoke'
    smoke_dir.mkdir()
    if not native_smoke_stage(smoke_dir):
        return False
    # publish_manifest looks for native.log beside the other stage logs in
    # the evidence root; the sub-stages above write one level deeper.
    sublogs = ('native-compile.log', 'native-consumer-compile.log',
               'native-tests.log', 'native.log')
    lines = ['native stage passed: True']
    present = []
    for name in sublogs:
        path = stage / name
        ok = path.is_file() and not path.is_symlink() and path.stat().st_size > 0
        present.append(ok)
        lines.append(name + ': ' + str(ok))
        lines.append(sublog_summary(path))
    lines += tool_versions_lines()
    (stage.parent / 'native.log').write_text('\n'.join(lines) + '\n')
    return all(present)

def lean_stage(stage):
    """Run the audited proof and both independent mutation controls."""
    proof = stage / 'proof'
    proof.mkdir()
    if not lean_proof_stage(proof):
        return False
    notification = stage / 'notification'
    notification.mkdir()
    return notification_stage(notification)

STAGE_LOGS = ('lean', 'vectors', 'quint', 'replay', 'debug', 'speed', 'deps',
              'native', 'mutations', 'editor')

def publish_manifest(evidence):
    """Atomically publish the success manifest after every stage passed."""
    stages = {}
    for name in STAGE_LOGS:
        log = evidence / (name + '.log')
        if log.is_symlink() or not log.is_file() or log.stat().st_size == 0:
            return False
        stages[name] = name + '.log'
    if len(set(stages.values())) != len(stages):
        return False
    manifest = {'complete': True, 'failures': [], 'skipped': [], 'stages': stages}
    temporary = evidence / 'manifest.json.tmp'
    temporary.write_text(json.dumps(manifest, indent=2, sort_keys=True) + '\n')
    os.replace(temporary, evidence / 'manifest.json')
    return True

def main(args=None):
    args = [] if args is None else args
    handoff = len(args) == 2 and args[0] in ('--native-mutation-handoff', '--native-test-handoff')
    if not handoff and args not in ([], ['--lean-stage'], ['--vectors-stage'], ['--compile-native'], ['--editor-stage'], ['--mutation-stage'], ['--compile-native-mutations'], ['--native-mutation-device'], ['--quint-stage'], ['--replay-stage'], ['--deps-stage'], ['--debug-stage'], ['--speed-stage'], ['--native-stage']):
        print('FAIL: unknown stage argument', file=sys.stderr)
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
    if args in (['--lean-stage'], ['--vectors-stage']):
        name = args[0][2:-6]
        stage = p / name
        stage.mkdir()
        if not (lean_stage(stage) if name == 'lean' else vector_stage(stage)):
            print('FAIL: ' + name + ' stage failed or inputs changed', file=sys.stderr)
            return 1
        print(name.capitalize() + ' stage passed; integrated acceptance remains unverified.')
        return 0
    if handoff and args[0] == '--native-test-handoff':
        stage = p / 'native-tests'
        stage.mkdir()
        if not native_test_handoff_stage(stage, Path(args[1])):
            print('FAIL: native test handoff or execution failed', file=sys.stderr)
            return 1
        print('Native tests passed; integrated acceptance remains unverified.')
        return 0
    if handoff:
        stage = p / 'native-mutation-execution'
        stage.mkdir()
        if not native_mutation_handoff_stage(stage, Path(args[1])):
            print('FAIL: native mutation artifact handoff or device controls failed', file=sys.stderr)
            return 1
        print('Native mutation device controls passed; integrated acceptance remains unverified.')
        return 0
    if args in (['--debug-stage'], ['--speed-stage']):
        mode = args[0][2:-6]
        stage = p / mode
        stage.mkdir()
        if not build_stage(stage, mode):
            print('FAIL: ' + mode + ' test stage failed, had diagnostics, or inventory changed', file=sys.stderr)
            return 1
        print(mode.capitalize() + ' tests passed; integrated acceptance remains unverified.')
        return 0
    if args == ['--native-stage']:
        stage = p / 'native'
        stage.mkdir()
        if not native_stage(stage):
            print('FAIL: native compilation, tests, or window smoke failed', file=sys.stderr)
            return 1
        print('Native stage passed; integrated acceptance remains unverified.')
        return 0
    if args == ['--deps-stage']:
        stage = p / 'deps'
        stage.mkdir()
        if not deps_stage(stage):
            print('FAIL: dependency or visibility checks failed', file=sys.stderr)
            return 1
        print('Dependency stage passed; integrated acceptance remains unverified.')
        return 0
    if args in (['--compile-native-mutations'], ['--native-mutation-device']):
        stage = p / 'native-mutations'
        stage.mkdir()
        if not native_mutation_compile_stage(stage):
            print('FAIL: native mutation compilation failed or inputs changed', file=sys.stderr)
            return 1
        if args == ['--native-mutation-device']:
            execution = p / 'native-mutation-execution'
            execution.mkdir()
            if not native_mutation_execute_stage(execution, stage):
                print('FAIL: native mutation device controls failed', file=sys.stderr)
                return 1
            print('Native mutation device controls passed; integrated acceptance remains unverified.')
            return 0
        print('Native mutation variants compiled; device execution remains unverified.')
        return 0
    if args == ['--replay-stage']:
        stage = p / 'replay'
        stage.mkdir()
        if not replay_stage(stage):
            print('FAIL: detached replay failed or inputs changed', file=sys.stderr)
            return 1
        print('Replay stage passed; integrated acceptance remains unverified.')
        return 0
    if args == ['--quint-stage']:
        stage = p / 'quint'
        stage.mkdir()
        if not quint_stage(stage):
            print('FAIL: Quint inventory failed or inputs changed', file=sys.stderr)
            return 1
        print('Quint stage passed; integrated acceptance remains unverified.')
        return 0
    if args == ['--mutation-stage']:
        stage = p / 'mutations'
        stage.mkdir()
        if not mutation_stage(stage):
            print('FAIL: production mutation inventory incomplete or controls failed', file=sys.stderr)
            return 1
        print('Mutation stage passed; integrated acceptance remains unverified.')
        return 0
    if args == ['--editor-stage']:
        stage = p / 'editor'
        stage.mkdir()
        if not editor_stage(stage):
            print('FAIL: editor regression stage failed, had diagnostics, or inventory changed', file=sys.stderr)
            return 1
        print('Editor regression stage passed; integrated acceptance remains unverified.')
        return 0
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
    stage = p / 'lean'
    stage.mkdir()
    if not lean_stage(stage):
        print('FAIL: Lean proof audit or mutation controls failed', file=sys.stderr)
        return 1
    stage = p / 'vectors'
    stage.mkdir()
    if not vector_stage(stage):
        print('FAIL: vector control failed or inputs changed', file=sys.stderr)
        return 1
    stage = p / 'quint'
    stage.mkdir()
    if not quint_stage(stage):
        print('FAIL: Quint inventory failed or inputs changed', file=sys.stderr)
        return 1
    stage = p / 'replay'
    stage.mkdir()
    if not replay_stage(stage):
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
    if not deps_stage(stage):
        print('FAIL: dependency or visibility checks failed', file=sys.stderr)
        return 1
    stage = p / 'native'
    stage.mkdir()
    if not native_stage(stage):
        print('FAIL: native compilation, tests, or window smoke failed', file=sys.stderr)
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
    if not publish_manifest(p):
        print('FAIL: stage logs incomplete; no manifest published', file=sys.stderr)
        return 1
    print('Stream composer verification passed; manifest published.')
    return 0
if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
