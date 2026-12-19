"""Independent controls for the stream composer verification gate."""
import json
import os
import shutil
from pathlib import Path
import subprocess
import tempfile
import unittest
import importlib.util
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
CHECK = ROOT / 'odin/stream_composer/check.py'
RAVEN = ROOT / '.raven'


class PreflightTests(unittest.TestCase):
    def test_standalone_mutation_stage_routes_and_never_publishes(self):
        spec = importlib.util.spec_from_file_location('composer_mutation_entry', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for result in (True, False):
            with self.subTest(result=result), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                evidence = Path(name)
                with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                     mock.patch.object(checker, 'mutation_stage', return_value=result) as stage:
                    self.assertEqual(checker.main(['--mutation-stage']), 0 if result else 1)
                stage.assert_called_once_with(evidence / 'mutations')
                self.assertFalse((evidence / 'manifest.json').exists())
                with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                     mock.patch.object(checker, 'mutation_stage') as stage:
                    self.assertEqual(checker.main(['--mutation-stage']), 1)
                stage.assert_not_called()

    def test_standalone_editor_stage_routes_and_never_publishes(self):
        spec = importlib.util.spec_from_file_location('composer_editor_entry', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for result in (True, False):
            with self.subTest(result=result), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                evidence = Path(name)
                with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                     mock.patch.object(checker, 'editor_stage', return_value=result) as stage:
                    self.assertEqual(checker.main(['--editor-stage']), 0 if result else 1)
                stage.assert_called_once_with(evidence / 'editor')
                self.assertFalse((evidence / 'manifest.json').exists())
                with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                     mock.patch.object(checker, 'editor_stage') as stage:
                    self.assertEqual(checker.main(['--editor-stage']), 1)
                stage.assert_not_called()

    def test_integrated_pass_publishes_manifest_and_incomplete_logs_do_not(self):
        spec = importlib.util.spec_from_file_location('composer_integrated_manifest', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for omit in (None, 'editor'):
            with self.subTest(omit=omit), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                evidence = Path(name)
                def write_log(stage, *rest):
                    if stage.name != omit:
                        (stage.parent / (stage.name + '.log')).write_text('ok\n')
                    return True
                patches = [mock.patch.object(checker, control, side_effect=write_log)
                           for control in ('lean_stage', 'vector_stage', 'quint_stage',
                                           'replay_stage', 'deps_stage', 'native_stage',
                                           'mutation_stage', 'editor_stage')]
                patches.append(mock.patch.object(
                    checker, 'build_stage',
                    side_effect=lambda stage, mode: write_log(stage)))
                for patcher in patches:
                    patcher.start()
                try:
                    with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}):
                        result = checker.main()
                finally:
                    for patcher in patches:
                        patcher.stop()
                manifest = evidence / 'manifest.json'
                if omit is None:
                    self.assertEqual(result, 0)
                    data = json.loads(manifest.read_text())
                    self.assertTrue(data['complete'])
                    self.assertEqual(data['failures'], [])
                    self.assertEqual(data['skipped'], [])
                    self.assertEqual(sorted(data['stages']), sorted(checker.STAGE_LOGS))
                    self.assertEqual(len(set(data['stages'].values())), 10)
                    self.assertFalse((evidence / 'manifest.json.tmp').exists())
                else:
                    self.assertEqual(result, 1)
                    self.assertFalse(manifest.exists())
                    self.assertFalse((evidence / 'manifest.json.tmp').exists())

    def test_replay_evidence_requires_all_results_and_controls(self):
        spec = importlib.util.spec_from_file_location('composer_replay_evidence', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(dir=RAVEN) as name:
            stage = Path(name)
            summary = 'Replayed 106 traces (stream_composer) leaks=0 bad_frees=0'
            output = str(stage) + '\n{}\n' + ''.join(
                f'{mode} {phase} {summary}\n' for mode in ('debug', 'speed')
                for phase in ('clean', 'restored'))
            failures = {'missing': 'step 1 action insert kind DECODE',
                        'unknown': 'step 1 action invalid kind ACTION_REJECTED',
                        'changed': 'step 1 action insert kind STATE_MISMATCH'}
            for mode in ('debug', 'speed'):
                exe = stage / f'replay-{mode}'
                exe.write_text('binary')
                flags = ['-o:none', '-debug'] if mode == 'debug' else ['-o:speed']
                command = ['odin', 'build', str(ROOT / 'odin/stream_composer/replay'),
                           '-collection:emaki=odin', '-vet', *flags, '-out:' + str(exe)]
                def log(command, body, status):
                    return 'command: ' + repr(command) + '\ncwd: ' + str(ROOT) + '\n' + body + '\nexit ' + str(status) + '\n'
                (stage / f'build-{mode}.log').write_text(log(command, '', 0))
                for phase in ('clean', 'restored'):
                    (stage / f'{mode}-{phase}.log').write_text(log([str(exe)], summary, 0))
                for label, diagnostic in failures.items():
                    (stage / f'{mode}-{label}.log').write_text(log([str(exe), str(stage / (label + '.json'))], diagnostic, 1))
            with mock.patch.object(checker, 'quint_evidence', return_value=True):
                self.assertTrue(checker.replay_evidence(stage, output))
                self.assertFalse(checker.replay_evidence(stage, output.replace('106 traces', '105 traces', 1)))
                path = stage / 'debug-missing.log'
                original = path.read_text()
                path.write_text(original.replace('cwd: ' + str(ROOT), 'cwd: /wrong'))
                self.assertFalse(checker.replay_evidence(stage, output))
                for defect in ('exit 0\n', 'unrelated\nexit 1\n', original + 'warning\n'):
                    path.write_text(defect)
                    self.assertFalse(checker.replay_evidence(stage, output))
                path.unlink()
                self.assertFalse(checker.replay_evidence(stage, output))

    def test_quint_evidence_rejects_false_success(self):
        spec = importlib.util.spec_from_file_location('composer_quint_evidence', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(dir=RAVEN) as name:
            stage = Path(name)
            directed = stage / 'directed'
            directed.mkdir()
            import json
            from collections import Counter
            spec = importlib.util.spec_from_file_location('runner_fixture', CHECK.parent / 'tools/verify_replay.py')
            runner = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(runner)
            operations = sorted(runner.OPS - {'init'})
            def trace(length, who=0):
                states = []
                for i in range(length):
                    op = 'init' if i == 0 else operations[(i - 1) % len(operations)]
                    states.append({'steps': i, 'input': {'op': op, 'fault': (i % 2) + 1,
                                   'who': who, 'target': 99},
                                   'outcome': {'failed': True, 'changed': True},
                                   'owners': [{'draft': ''}]})
                return {'states': states}
            paths = []
            for label, length in runner.DIRECTED.items():
                path = directed / (label + '.itf.json')
                path.write_text(json.dumps(trace(length)))
                paths.append((path, length))
            for seed in (42, 137):
                samples = stage / f'sim-{seed}/.raven/traces.1'
                samples.mkdir(parents=True)
                for i in range(50):
                    path = samples / f'{i}.itf.json'
                    path.write_text(json.dumps(trace(41, i % 2)))
                    paths.append((path, 41))
            commands = {
                'check': ([runner.RAVEN, 'quint', 'check', runner.MODEL], ROOT),
                'typecheck': (['quint', 'typecheck', runner.MODEL], ROOT),
                'directed': (['quint', 'test', runner.MODEL, '--backend', 'rust', '--match', 'Test$', '--seed=42', '--out-itf', stage / 'directed/{test}.itf.json'], ROOT),
            }
            for seed in (42, 137):
                commands[f'sim-{seed}'] = ([runner.RAVEN, 'quint', 'simulate', runner.MODEL, 'safe', '50', '40', str(seed)], stage / f'sim-{seed}')
            for label, (command, cwd) in commands.items():
                (stage / (label + '.log')).write_text('command: ' + repr([str(x) for x in command]) + '\ncwd: ' + str(cwd) + '\ncompleted\nexit 0\n')
            original = trace(runner.DIRECTED['atomicTest'])
            for label in ('missing', 'unknown', 'changed', 'truncated'):
                item = json.loads(json.dumps(original))
                if label == 'missing': del item['states'][1]['owners'][0]['draft']
                elif label == 'unknown': item['states'][1]['input']['op'] = 'invalid'
                elif label == 'changed': item['states'][1]['outcome']['changed'] = False
                else: item['states'].pop()
                (stage / (label + '.json')).write_text(json.dumps(item))
            counts = Counter()
            for path, length in paths:
                runner.inspect_trace(path, length, counts)
            summary = f'{stage}\n{dict(counts)!r}\nQuint inventory: {len(paths)} traces; truncated control rejected\n'
            self.assertTrue(checker.quint_evidence(stage, summary))
            sample = paths[-1][0]
            saved = sample.read_text()
            sample.write_text('{}')
            self.assertFalse(checker.quint_evidence(stage, summary))
            sample.write_text(saved)
            control = stage / 'unknown.json'
            saved = control.read_text()
            control.write_text('{}')
            self.assertFalse(checker.quint_evidence(stage, summary))
            control.write_text(saved)
            self.assertFalse(checker.quint_evidence(stage, summary + 'warning\n'))
            self.assertFalse(checker.quint_evidence(stage, summary.replace(str(counts['states']), str(counts['states'] - 2))))
            log = stage / 'sim-42.log'
            good_log = log.read_text()
            for altered in (good_log.replace('exit 0', 'exit 1'),
                            good_log.replace('completed', 'warning: bad'),
                            good_log.replace("'42'", "'137'"),
                            good_log.replace('cwd: ', 'wrong-cwd: ')):
                log.write_text(altered)
                self.assertFalse(checker.quint_evidence(stage, summary))
            log.write_text(good_log)
            self.assertTrue(checker.quint_evidence(stage, summary))
            log.write_text('command\nexit 0\n')
            (stage / 'truncated.json').unlink()
            self.assertFalse(checker.quint_evidence(stage, summary))

    def test_notification_requires_exact_result_and_all_control_logs(self):
        spec = importlib.util.spec_from_file_location('composer_notification', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for defect in (None, 'status', 'diagnostic', 'missing', 'symlink', 'empty'):
            with self.subTest(defect=defect), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                stage = Path(name) / 'lean' / 'notification'
                stage.mkdir(parents=True)
                def run(command, timeout):
                    source = (ROOT / 'odin/stream_composer/proofs/Verified.lean').read_text()
                    for label in ('baseline', 'restored', 'split-baseline', 'split-restored'):
                        (stage / (label + '.log')).write_text('\nexit 0\n')
                    cases = (
                        ('stale', 'Stale.lean', '(committed, observe committed)', '(committed, observe s)',
                         'theorem reset_before_notify ', 'error: unsolved goals\n s : SubmissionState\n ⊢ False'),
                        ('split-mutant', 'Split.lean', '(height / 2, height - height / 2)', '(height / 2, height / 2)',
                         'theorem split_partition ', 'error: omega could not prove the goal:\na possible counterexample may satisfy the constraints\na ≥ 0\nwhere\na := ↑height / 2'),
                    )
                    for label, filename, old, new, theorem, diagnostic in cases:
                        mutant = stage / filename
                        mutant.write_text(source.replace(old, new))
                        line = source.count('\n', 0, source.index(theorem)) + 1
                        path = stage / (label + '.log')
                        if label == 'stale' and defect == 'missing':
                            continue
                        if label == 'stale' and defect == 'symlink':
                            path.symlink_to(stage / 'baseline.log')
                        else:
                            path.write_text('' if label == 'stale' and defect == 'empty' else
                                            f'{mutant}:{line}:1: {diagnostic}\n\nexit 1\n')
                    output = (str(stage) + '\nreset_before_notify accepted the original and rejected the stale observer\n'
                              'split_partition accepted the original and rejected the odd-height mutant\n')
                    return output + ('warning: injected\n' if defect == 'diagnostic' else ''), int(defect == 'status')
                with mock.patch.object(checker, 'run_stage', side_effect=run):
                    self.assertEqual(checker.notification_stage(stage), defect is None)
                self.assertIn('exit ', (Path(name) / 'lean.log').read_text())

    def test_vector_evidence_gate_rejects_incomplete_results(self):
        spec = importlib.util.spec_from_file_location('composer_vectors_gate', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for defect in (None, 'status', 'output', 'missing', 'empty', 'symlink', 'hardlink'):
            with self.subTest(defect=defect), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                stage = Path(name) / 'vectors'
                stage.mkdir()
                def run(command, timeout):
                    names = ['compile.log', 'oracle.log', 'vectors.tsv', 'debug.log', 'speed.log']
                    names += [label + suffix + '.log' for label in
                              ('live', 'rollback', 'mark', 'split-overlap', 'premature-retirement')
                              for suffix in ('-mutant', '-restored')]
                    for item in names:
                        path = stage / item
                        if item == 'live-mutant.log' and defect == 'missing':
                            continue
                        if item == 'live-mutant.log' and defect == 'symlink':
                            path.symlink_to(stage / 'compile.log')
                        elif item == 'live-mutant.log' and defect == 'hardlink':
                            os.link(stage / 'compile.log', path)
                        else:
                            path.write_text('' if item == 'live-mutant.log' and defect == 'empty' else 'evidence')
                    output = ('77 vectors passed in debug and speed; inventory, live, rollback, mark, '
                              'split-overlap and premature-retirement mutants rejected; restored passed\n')
                    return output + ('warning\n' if defect == 'output' else ''), int(defect == 'status')
                with mock.patch.object(checker, 'run_stage', side_effect=run), \
                     mock.patch.object(checker, 'vector_evidence', return_value=True):
                    self.assertEqual(checker.vector_stage(stage), defect is None)
                self.assertIn('exit ', (Path(name) / 'vectors.log').read_text())

    def test_vector_evidence_rejects_fabricated_nonempty_logs(self):
        spec = importlib.util.spec_from_file_location('composer_vector_contents', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(dir=RAVEN) as name:
            stage = Path(name)
            (stage / 'vectors.tsv').write_text('fabricated inventory\n')
            self.assertFalse(checker.vector_evidence(stage))

    def test_native_compile_detects_source_inventory_changes(self):
        spec = importlib.util.spec_from_file_location('composer_freshness', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(dir=ROOT / 'odin') as source_dir:
            source = Path(source_dir) / 'freshness.odin'
            for change in ('add', 'remove'):
                with self.subTest(change=change), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                    if change == 'remove':
                        source.write_text('package freshness\n')
                    stage = Path(name) / 'compile'
                    stage.mkdir()
                    def run(command, timeout):
                        binary = stage / 'composer-native-tests'
                        binary.write_bytes(b'binary')
                        binary.chmod(0o700)
                        if change == 'add':
                            source.write_text('package freshness\n')
                        else:
                            source.unlink()
                        return '', 0
                    with mock.patch.object(checker, 'run_stage', side_effect=run):
                        self.assertFalse(checker.native_compile_stage(stage))
                    self.assertIn('inputs unchanged: False', (Path(name) / 'native-compile.log').read_text())
                    source.unlink(missing_ok=True)

    def test_native_device_execution_rejects_false_success(self):
        spec = importlib.util.spec_from_file_location('composer_native_device', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = 'Memory tracking is enabled\nFinished 68 tests in 1ms. All tests were successful.\n'
        cases = ((good, 0, True), (good, 1, False), (good.replace('68', '67'), 0, False),
                 (good + good, 0, False), (good + 'warning: device\n', 0, False),
                 (good.replace('Memory tracking is enabled', ''), 0, False),
                 ('gputest.init: Unavailable\n', 1, False))
        for output, status, expected in cases:
            with self.subTest(output=output, status=status), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                stage = Path(name) / 'tests'
                stage.mkdir()
                binary = Path(name) / 'binary'
                binary.write_bytes(b'test binary')
                with mock.patch.object(checker, 'run_stage', return_value=(output, status)) as run:
                    self.assertEqual(checker.native_test_stage(stage, binary), expected)
                run.assert_called_once_with([str(binary)], 1200)
                self.assertIn('exit ' + str(status), (Path(name) / 'native-tests.log').read_text())
        with tempfile.TemporaryDirectory(dir=RAVEN) as name:
            stage = Path(name) / 'tests'
            stage.mkdir()
            binary = Path(name) / 'binary'
            binary.write_bytes(b'original')
            def changed(command, timeout):
                binary.write_bytes(b'changed')
                return good, 0
            with mock.patch.object(checker, 'run_stage', side_effect=changed):
                self.assertFalse(checker.native_test_stage(stage, binary))
            self.assertIn('inputs unchanged: False', (Path(name) / 'native-tests.log').read_text())

    def test_compile_native_mode_requires_fresh_evidence_and_never_publishes(self):
        spec = importlib.util.spec_from_file_location('composer_compile_mode', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for success in (False, True):
            with self.subTest(success=success), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                     mock.patch.object(checker, 'native_compile_stage', return_value=success) as compile_stage, \
                     mock.patch.object(checker, 'native_consumer_compile_stage', return_value=True) as consumer:
                    self.assertEqual(checker.main(['--compile-native']), 0 if success else 1)
                compile_stage.assert_called_once_with(Path(name) / 'compile')
                self.assertEqual(consumer.call_count, int(success))
                self.assertFalse((Path(name) / 'manifest.json').exists())
                with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                     mock.patch.object(checker, 'native_compile_stage') as compile_stage:
                    self.assertEqual(checker.main(['--compile-native']), 1)
                compile_stage.assert_not_called()

    def test_lean_proof_requires_both_audited_commands_and_artifact(self):
        spec = importlib.util.spec_from_file_location('composer_lean', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for failure, expected in ((None, True), ('prove', False), ('olean', False),
                                  ('warning', False), ('artifact', False), ('inventory', False)):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                stage = Path(name) / 'proof'
                stage.mkdir()
                calls = []
                def run(command, timeout, env=None):
                    action = command[2]
                    calls.append(action)
                    if action == 'olean' and failure != 'artifact':
                        (Path(env['RAVEN_LEAN_OLEAN']) / 'Verified.olean').write_bytes(b'olean')
                    return ('warning: injected' if failure == 'warning' else '',
                            1 if failure == action else 0)
                inventory = checker.LEAN_THEOREMS[:-1] if failure == 'inventory' else checker.LEAN_THEOREMS
                with mock.patch.object(checker, 'run_stage', side_effect=run), \
                     mock.patch.object(checker, 'LEAN_THEOREMS', inventory):
                    self.assertEqual(checker.lean_proof_stage(stage), expected)
                self.assertEqual(calls, ['prove'] if failure in ('prove', 'warning') else ['prove', 'olean'])
                self.assertIn('inputs unchanged: True', (Path(name) / 'lean-proof.log').read_text())

    def test_native_compile_requires_clean_success_and_executable_artifact(self):
        spec = importlib.util.spec_from_file_location('composer_native_compile', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for output, status, artifact, expected in (
                ('', 0, True, True), ('', 1, True, False),
                ('warning: broken', 0, True, False), ('', 0, False, False)):
            with self.subTest(output=output, status=status, artifact=artifact), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                stage = Path(name) / 'compile'
                stage.mkdir()
                def run(command, timeout):
                    if artifact:
                        binary = stage / 'composer-native-tests'
                        binary.write_bytes(b'executable')
                        binary.chmod(0o700)
                    return output, status
                with mock.patch.object(checker, 'run_stage', side_effect=run):
                    self.assertEqual(checker.native_compile_stage(stage), expected)
                    if artifact:
                        self.assertFalse(checker.native_compile_stage(stage))
                self.assertIn('exit ' + str(status), (Path(name) / 'native-compile.log').read_text())

    def test_native_consumer_compile_rejects_false_success(self):
        spec = importlib.util.spec_from_file_location('composer_consumer_compile', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for failure in (None, 'status', 'warning', 'missing', 'nonexecutable', 'symlink', 'changed'):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                stage = Path(name) / 'consumer'
                stage.mkdir()
                def run(command, timeout):
                    binary = stage / 'composer-consumer'
                    if failure == 'symlink':
                        binary.symlink_to('/bin/sh')
                    elif failure != 'missing':
                        binary.write_bytes(b'binary')
                        binary.chmod(0o600 if failure == 'nonexecutable' else 0o700)
                    if failure == 'changed':
                        (stage / 'added.odin').write_text('changed')
                    return ('warning: injected' if failure == 'warning' else '', 1 if failure == 'status' else 0)
                # Simulate an input change independently of the output directory.
                original = checker.hashlib.sha256
                calls = [0]
                def digest(data):
                    calls[0] += 1
                    return original(data + (b'changed' if failure == 'changed' and calls[0] > count else b''))
                count = len(list((ROOT / 'odin').rglob('*.odin'))) + len(list((ROOT / 'vendor/gekko').rglob('*.odin'))) + 2
                with mock.patch.object(checker, 'run_stage', side_effect=run), \
                     mock.patch.object(checker.hashlib, 'sha256', side_effect=digest):
                    self.assertEqual(checker.native_consumer_compile_stage(stage), failure is None)
                    self.assertFalse(checker.native_consumer_compile_stage(stage))
                self.assertIn('exit ' + str(int(failure == 'status')), (Path(name) / 'native-consumer-compile.log').read_text())

    def test_native_stderr_accepts_only_validation_startup_notice(self):
        program = ROOT / 'odin/stream_composer/tools/native_stderr.awk'
        notice = '2026-12-17 04:28:40.598 Composer[43870:10465838] Metal API Validation Enabled\n'
        for data, expected in (('', 1), (notice, 0),
                               (notice + 'Metal validation error\n', 1),
                               ('Metal API Validation Enabled\n', 1),
                               (notice.replace('Enabled', 'Enabled warning'), 1)):
            with self.subTest(data=data):
                result = subprocess.run(['awk', '-f', str(program)], input=data, text=True)
                self.assertEqual(result.returncode, expected)

    def test_native_smoke_requires_all_ordered_markers_clean_status_and_unchanged_inputs(self):
        spec = importlib.util.spec_from_file_location('composer_native', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = 'NATIVE_OK vim\nNATIVE_OK code\nNATIVE_OK rich\n'
        cases = ((good, 0, True), (good, 2, False),
                 ('NATIVE_OK vim\nNATIVE_OK code\n', 0, False),
                 (good + 'NATIVE_OK rich\n', 0, False),
                 (good + 'warning: device issue\n', 0, False),
                 ('NATIVE_OK code\nNATIVE_OK vim\nNATIVE_OK rich\n', 0, False))
        for output, status, expected in cases:
            with self.subTest(output=output, status=status), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                stage = Path(name) / 'native'
                stage.mkdir()
                with mock.patch.object(checker, 'run_stage', return_value=(output, status)):
                    self.assertEqual(checker.native_smoke_stage(stage), expected)
                self.assertIn('exit ' + str(status), (Path(name) / 'native.log').read_text())

    def test_linked_library_inventory_rejects_missing_and_unreviewed_libraries(self):
        spec = importlib.util.spec_from_file_location('composer_linked', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        binary = Path('/tmp/example')
        paths = ['/usr/lib/libobjc.A.dylib', '/usr/lib/libSystem.B.dylib']
        paths += [f'/System/Library/Frameworks/{name}.framework/Versions/A/{name}'
                  for name in ('CoreText', 'CoreFoundation', 'CoreGraphics', 'Foundation',
                               'AppKit', 'Metal', 'MetalKit', 'QuartzCore')]
        def listing(entries):
            return str(binary) + ':\n' + ''.join(
                f'\t{p} (compatibility version 1.0.0, current version 1.0.0)\n' for p in entries)
        self.assertTrue(checker.linked_libraries_valid(listing(paths), binary))
        for entries in (paths[:-1], paths + ['/tmp/libunexpected.dylib'], paths + paths[:1]):
            self.assertFalse(checker.linked_libraries_valid(listing(entries), binary))
        self.assertFalse(checker.linked_libraries_valid('diagnostic\n' + listing(paths), binary))

    def test_direct_import_boundary_rejects_unreviewed_and_foreign_imports(self):
        spec = importlib.util.spec_from_file_location('composer_imports', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(dir=RAVEN) as name:
            root = Path(name)
            for directory in ('odin/stream_composer', 'odin/stream_composer/decisions',
                              'odin/stream_composer/example'):
                (root / directory).mkdir(parents=True, exist_ok=True)
                (root / directory / 'main.odin').write_text('package main\n')
            stage = root / 'stage'
            stage.mkdir()
            source = root / 'odin/stream_composer/main.odin'
            with mock.patch.object(checker, 'ROOT', root):
                for line, expected in (('import "../stream"', True),
                                       ('import "vendor:darwin/Metal"', False),
                                       ('foreign import metal "system:Metal.framework"', False),
                                       ('import (', False)):
                    source.write_text('package main\n' + line + '\n')
                    self.assertEqual(checker.direct_import_stage(stage), expected, line)
                    if not expected:
                        self.assertIn('REJECT', (stage / 'direct-imports.log').read_text())

    def test_visibility_requires_public_success_and_specific_private_rejection(self):
        spec = importlib.util.spec_from_file_location('composer_visibility', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        cases = [([('', 0), ('Owner is private', 1)], True),
                 ([('compiler failed', 1)], False),
                 ([('', 0), ('unrelated error', 1)], False),
                 ([('', 0), ('Owner is private', 0)], False),
                 ([('', 0), ('Owner is private\nwarning: issue', 1)], False)]
        for results, expected in cases:
            with self.subTest(results=results), tempfile.TemporaryDirectory(prefix='visibility-', dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.visibility_stage(Path(name)), expected)
                self.assertIn('inputs unchanged: True', (Path(name) / 'visibility.log').read_text())

    def test_dependency_closures_reject_failures_and_diagnostics(self):
        spec = importlib.util.spec_from_file_location('composer_check_deps', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for status, output in ((3, 'compiler failed'), (0, 'warning: unexpected')):
            with self.subTest(status=status, output=output), \
                 tempfile.TemporaryDirectory(prefix='deps-control-', dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', return_value=(output, status)) as run:
                    self.assertFalse(checker.dependency_stage(Path(name)))
                self.assertEqual(run.call_count, 1)
                self.assertIn('exit ' + str(status), (Path(name) / 'source-closures.log').read_text())

    def test_dependency_closures_cover_three_entries(self):
        spec = importlib.util.spec_from_file_location('composer_check_deps_good', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='deps-control-', dir=RAVEN) as name:
            with mock.patch.object(checker, 'run_stage', return_value=('source list', 0)) as run:
                self.assertTrue(checker.dependency_stage(Path(name)))
            self.assertEqual(run.call_count, 3)
            commands = [call.args[0] for call in run.call_args_list]
            self.assertIn('odin/stream_composer/decisions', commands[0])
            self.assertIn('vendor/gekko', commands[0])
            self.assertIn('odin/stream_composer', commands[1])
            self.assertIn('odin/stream_composer/example', commands[2])
            self.assertIn('vendor/gekko/window', commands[2])
            self.assertIn('inputs unchanged: True', (Path(name) / 'source-closures.log').read_text())

    def run_check(self, path):
        env = os.environ.copy()
        if path is None:
            env.pop('EMAKI_STREAM_COMPOSER_EVIDENCE', None)
        else:
            env['EMAKI_STREAM_COMPOSER_EVIDENCE'] = str(path)
        return subprocess.run(['python3', '-B', str(CHECK)], cwd=ROOT, env=env,
                              capture_output=True, text=True, check=False)

    def test_rejects_missing_relative_and_outside_paths(self):
        for path, diagnostic in ((None, 'absolute'), ('relative', 'absolute'),
                                 ('/private/tmp', 'fresh empty directory')):
            with self.subTest(path=path):
                result = self.run_check(path)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(diagnostic, result.stderr)

    def test_empty_directory_fails_without_publishing_manifest(self):
        with tempfile.TemporaryDirectory(prefix='check-test-', dir=RAVEN) as name:
            path = Path(name)
            result = self.run_check(path)
            self.assertNotEqual(result.returncode, 0)
            stage_failures = ('Lean proof audit or mutation controls failed',
                              'vector control failed or inputs changed',
                              'Quint inventory failed or inputs changed',
                              'detached replay failed or inputs changed',
                              'test stage failed, had diagnostics, or inventory changed',
                              'dependency or visibility checks failed',
                              'native compilation, tests, or window smoke failed',
                              'production mutation inventory incomplete or controls failed',
                              'editor regression stage failed, had diagnostics, or inventory changed',
                              'stage logs incomplete; no manifest published')
            self.assertTrue(any(message in result.stderr for message in stage_failures),
                            result.stderr)
            if 'Lean proof audit or mutation controls failed' in result.stderr:
                self.assertTrue((path / 'lean/lean-proof.log').is_file())
                self.assertFalse((path / 'manifest.json').exists())
                return
            if 'vector control failed' in result.stderr:
                self.assertTrue((path / 'vectors.log').is_file())
                self.assertFalse((path / 'manifest.json').exists())
                return
            for name in ('stream_composer.qnt', 'replay', 'example'):
                diagnostic = 'MISSING: odin/stream_composer/' + name
                self.assertEqual(diagnostic in result.stderr,
                                 not (ROOT / 'odin/stream_composer' / name).exists())
            self.assertNotIn('MISSING: odin/stream_composer/proofs/Oracle.lean', result.stderr)
            self.assertTrue((path / 'lean.log').is_file())
            self.assertFalse((path / 'manifest.json').exists())

    def test_stage_nonzero_status_fails_closed(self):
        spec = importlib.util.spec_from_file_location('composer_check', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-stage-', dir=RAVEN) as name:
            result = subprocess.CompletedProcess([], 7, 'injected failure')
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker.subprocess, 'run', return_value=result):
                self.assertEqual(checker.main(), 1)
            log = (Path(name) / 'lean/lean-proof.log').read_text()
            self.assertIn('injected failure', log)
            self.assertIn('exit 7', log)
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_vector_stage_nonzero_fails_closed(self):
        spec = importlib.util.spec_from_file_location('composer_check_vector', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-vector-', dir=RAVEN) as name:
            results = [subprocess.CompletedProcess([], 9, 'vector failure')]
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
                 mock.patch.object(checker, 'notification_stage', return_value=True), \
                 mock.patch.object(checker.subprocess, 'run', side_effect=results):
                self.assertEqual(checker.main(), 1)
            self.assertIn('exit 9', (Path(name) / 'vectors.log').read_text())
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_stage_timeout_fails_closed(self):
        spec = importlib.util.spec_from_file_location('composer_check_timeout', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-timeout-', dir=RAVEN) as name:
            error = subprocess.TimeoutExpired(['lean-control'], 600, output=b'partial output\n')
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker.subprocess, 'run', side_effect=error):
                self.assertEqual(checker.main(), 1)
            log = (Path(name) / 'lean/lean-proof.log').read_text()
            self.assertIn('partial output', log)
            self.assertIn('timed out', log)
            self.assertIn('exit None', log)
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_changed_lean_input_fails_even_when_stage_succeeds(self):
        spec = importlib.util.spec_from_file_location('composer_check_changed', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-changed-', dir=RAVEN) as name:
            digests = [mock.Mock(hexdigest=mock.Mock(return_value=value))
                       for value in ('before', 'control', 'checker', 'after', 'control', 'checker')]
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
                 mock.patch.object(checker.subprocess, 'run',
                                   return_value=subprocess.CompletedProcess([], 0, 'passed')), \
                 mock.patch.object(checker.hashlib, 'sha256', side_effect=digests):
                self.assertEqual(checker.main(), 1)
            self.assertIn('exit 0', (Path(name) / 'lean.log').read_text())
            self.assertFalse((Path(name) / 'vectors.log').exists())
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_quint_stage_nonzero_fails_closed(self):
        spec = importlib.util.spec_from_file_location('composer_check_quint', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-quint-', dir=RAVEN) as name:
            results = [subprocess.CompletedProcess([], 8, 'quint failure')]
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
                 mock.patch.object(checker, 'notification_stage', return_value=True), \
                 mock.patch.object(checker, 'vector_stage', return_value=True), \
                 mock.patch.object(checker.subprocess, 'run', side_effect=results):
                self.assertEqual(checker.main(), 1)
            self.assertIn('exit 8', (Path(name) / 'quint.log').read_text())
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_replay_stage_nonzero_fails_closed(self):
        spec = importlib.util.spec_from_file_location('composer_check_replay', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-replay-', dir=RAVEN) as name:
            results = [subprocess.CompletedProcess([], 0, 'passed')]
            results.append(subprocess.CompletedProcess([], 6, 'replay failure'))
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
                 mock.patch.object(checker, 'notification_stage', return_value=True), \
                 mock.patch.object(checker, 'vector_stage', return_value=True), \
                 mock.patch.object(checker, 'quint_evidence', return_value=True), \
                 mock.patch.object(checker.subprocess, 'run', side_effect=results):
                self.assertEqual(checker.main(), 1)
            self.assertIn('exit 6', (Path(name) / 'replay.log').read_text())
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_build_stages_reject_failure_and_false_success(self):
        spec = importlib.util.spec_from_file_location('composer_check_builds', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = 'Memory tracking is enabled\nFinished 68 tests in 1ms. All tests were successful.\n'
        for prior, result, failed in (
                (4, subprocess.CompletedProcess([], 7, 'test failed'), 'debug'),
                (4, subprocess.CompletedProcess([], 0, 'Finished 0 tests'), 'debug'),
                (4, subprocess.CompletedProcess([], 0, good + 'warning: diagnostic'), 'debug'),
                (5, subprocess.CompletedProcess([], 4, 'speed failed'), 'speed')):
            with self.subTest(failed=failed, prior=prior, output=result.stdout):
                with tempfile.TemporaryDirectory(prefix='check-build-', dir=RAVEN) as name:
                    results = []
                    if prior == 5:
                        results.extend([subprocess.CompletedProcess([], 0, good),
                                        subprocess.CompletedProcess([], 0, good.replace('68 tests', '3 tests')),
                                        subprocess.CompletedProcess([], 0, good.replace('68 tests', '10 tests')),
                                        subprocess.CompletedProcess([], 0, good.replace('68 tests', '6 tests'))])
                    results.extend([result, subprocess.CompletedProcess([], 0, good.replace('68 tests', '3 tests')),
                                    subprocess.CompletedProcess([], 0, good.replace('68 tests', '10 tests')),
                                    subprocess.CompletedProcess([], 0, good.replace('68 tests', '6 tests'))])
                    with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                         mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
                 mock.patch.object(checker, 'notification_stage', return_value=True), \
                 mock.patch.object(checker, 'vector_stage', return_value=True), \
                         mock.patch.object(checker, 'quint_stage', return_value=True), \
                         mock.patch.object(checker, 'replay_stage', return_value=True), \
                         mock.patch.object(checker.subprocess, 'run', side_effect=results):
                        self.assertEqual(checker.main(), 1)
                    self.assertTrue((Path(name) / (failed + '.log')).exists())
                    self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_build_stage_requires_both_exact_inventories(self):
        spec = importlib.util.spec_from_file_location('composer_build_stage', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        def good(count):
            return (f'Memory tracking is enabled\nFinished {count} tests in 1ms. All tests were successful.\n', 0)
        baseline = [good(68), good(3), good(10), good(6)]
        with tempfile.TemporaryDirectory(prefix='build-stage-stale-', dir=RAVEN) as name:
            stage = Path(name) / 'debug'
            stage.mkdir()
            with mock.patch.object(checker, 'run_stage', side_effect=[good(37)] + baseline[1:]):
                self.assertFalse(checker.build_stage(stage, 'debug'))
        for second, expected in [(baseline[1], True), (good(0), False), (good(5), False),
                                 (('failed', 1), False), ((good(3)[0] * 2, 0), False),
                                 ((good(3)[0] + 'warning: bad', 0), False)]:
            with tempfile.TemporaryDirectory(prefix='build-stage-', dir=RAVEN) as name:
                stage = Path(name) / 'debug'
                stage.mkdir()
                with mock.patch.object(checker, 'run_stage', side_effect=[baseline[0], second] + baseline[2:]):
                    self.assertEqual(checker.build_stage(stage, 'debug'), expected)
                self.assertIn('inputs unchanged: True', (Path(name) / 'debug.log').read_text())

    def test_missing_pane_control_requires_specific_failure_and_restoration(self):
        spec = importlib.util.spec_from_file_location('composer_pane_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [history_paint_test.odin:22:history_empty_prepares_background()] visible history must admit a frame\nFinished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, (bad[0] + 'timed out', None), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(prefix='pane-control-', dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.missing_pane_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'pane-restored.log').is_file())

    def test_gutter_control_requires_specific_failure_and_restoration(self):
        spec = importlib.util.spec_from_file_location('composer_gutter_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [owner_test.odin:177:fractional_gutter_suspends_submission()] '
               'fractional gutter must suspend submission\n'
               'Finished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(prefix='gutter-control-', dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.gutter_boundary_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'gutter-restored.log').is_file())

    def test_pixel_clip_control_requires_readback_failure_and_restoration(self):
        spec = importlib.util.spec_from_file_location('composer_pixel_clip', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        error = '[ERROR] history pixels must stay inside the ancestor clip\n'
        bad = (error * 2 + 'Finished 1 test in 1ms. The test failed.\n'
               ' - stream_composer.history_gpu_clip_selection_pins_and_budget history pixels must stay inside the ancestor clip\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('Unavailable', 1), good], False),
                                  ([good, bad, ('failed', 1)], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.history_pixel_clip_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'pixel-clip-restored.log').is_file())

    def test_frame_notification_control_requires_lifecycle_failure(self):
        spec = importlib.util.spec_from_file_location('composer_frame_notification', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Memory tracking is enabled\nFinished 1 test in 1ms. The test was successful.\n', 0)
        error = ('[ERROR] [surface_test.odin:1:same_target_both_editors_with_inflight_sends_and_abandonment()] '
                 'frame release notifications must distinguish discarded and executed frames\n')
        bad = ('Memory tracking is enabled\n' + error * 2 + 'Finished 1 test in 1ms. The test failed.\n'
               ' - stream_composer.same_target_both_editors_with_inflight_sends_and_abandonment '
               'frame release notifications must distinguish discarded and executed frames\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('Unavailable', 1), good], False),
                                  ([good, (bad[0] + 'warning', 1), good], False),
                                  ([good, bad, ('failed', 1)], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.frame_notification_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'notification-restored.log').is_file())

    def test_retirement_control_requires_specific_failure_and_restoration(self):
        spec = importlib.util.spec_from_file_location('composer_retirement_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [surface_test.odin:17:discard_callback_is_not_submission()] pending frame must remain held\nFinished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.retirement_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'retirement-restored.log').is_file())

    def test_key_equivalent_control_rejects_unrelated_failures(self):
        spec = importlib.util.spec_from_file_location('composer_equivalent_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [native_input_test.odin:1:unhandled_key_equivalent_reaches_inherited_implementation()] inherited result must be returned\n'
               '[ERROR] [native_input_test.odin:2:unhandled_key_equivalent_reaches_inherited_implementation()] inherited handler must be called once\n'
               'Finished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.key_equivalent_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'equivalent-restored.log').is_file())

    def test_candidate_control_rejects_unrelated_failures(self):
        spec = importlib.util.spec_from_file_location('composer_candidate_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [native_input_test.odin:1:code_candidate_rect_clips_to_text_content()] wrong value\n'
               '[ERROR] [native_input_test.odin:2:code_candidate_rect_clips_to_text_content()] candidate bottom must be clipped\n'
               'Finished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.candidate_clip_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'candidate-restored.log').is_file())

    def test_native_candidate_validation_control_rejects_false_evidence(self):
        spec = importlib.util.spec_from_file_location('composer_native_candidate_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [native_input_test.odin:84:native_candidate_rejects_invalid_measurements_before_clipping()] native candidate negative width must be rejected\n'
               'Finished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.native_candidate_validation_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'native-candidate-restored.log').is_file())

    def test_command_composition_control_requires_specific_failure(self):
        spec = importlib.util.spec_from_file_location('composer_command_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        prefix = '[ERROR] [delivery_test.odin:97:unrecognized_command_preserves_active_composition()] '
        bad = (2 * (prefix + 'expected !r.handled && after.marked && after.text == before.text\n' +
                    prefix + 'expected !after.marked && after.text == ""\n') +
               'Finished 1 test in 1ms. The test failed.\n', 1)
        cases = [([good, bad, good], True), ([good, good, good], False),
                 ([good, ('compiler error', 1), good], False),
                 ([good, bad, ('failed', 1)], False),
                 ([good, (bad[0] + 'warning: unexpected', 1), good], False)]
        for results, expected in cases:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.command_composition_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'command-restored.log').is_file())

    def test_terminal_control_rejects_unrelated_failures(self):
        spec = importlib.util.spec_from_file_location('composer_terminal_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [main_test.odin:1:completed_probe_is_terminal()] expected h.phase to be 9, got 10\n'
               '[ERROR] [main_test.odin:2:completed_probe_is_terminal()] expected h.phase to be 9, got 11\n'
               'Finished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.terminal_probe_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'terminal-restored.log').is_file())

    def test_restored_frame_control_rejects_false_evidence(self):
        spec = importlib.util.spec_from_file_location('composer_frame_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [main_test.odin:1:restored_viewport_requires_new_frame()] expected !ready_to_advance(&h)\n'
               'Finished 1 test in 1ms. The test failed.\n', 1)
        for results, expected in [([good, bad, good], True), ([good, good, good], False),
                                  ([good, ('compiler error', 1), good], False),
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.restored_frame_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'frame-restored.log').is_file())

    def test_incomplete_mutation_stage_never_passes(self):
        spec = importlib.util.spec_from_file_location('composer_mutation_stage', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for output, status in (('controls passed', 0), ('failed', 1), ('warning', 0)):
            with tempfile.TemporaryDirectory(prefix='mutation-stage-', dir=RAVEN) as name:
                stage = Path(name) / 'mutations'
                stage.mkdir()
                with mock.patch.object(checker, 'run_stage', return_value=(output, status)), \
                     mock.patch.object(checker, 'owner_rollback_control', return_value=True), \
                     mock.patch.object(checker, 'finished_stream_control', return_value=True), \
                     mock.patch.object(checker, 'wrong_id_control', return_value=True), \
                     mock.patch.object(checker, 'whitespace_control', return_value=True), \
                     mock.patch.object(checker, 'missing_pane_control', return_value=True), \
                     mock.patch.object(checker, 'gutter_boundary_control', return_value=True), \
                     mock.patch.object(checker, 'native_mutation_compile_stage', return_value=True), \
                     mock.patch.object(checker, 'native_mutation_execute_stage', return_value=True), \
                     mock.patch.multiple(checker, history_pixel_clip_control=mock.Mock(return_value=False), frame_notification_control=mock.Mock(return_value=True)) as controls, \
                     mock.patch.object(checker, 'retirement_control', return_value=True), \
                     mock.patch.object(checker, 'key_equivalent_control', return_value=True), \
                     mock.patch.object(checker, 'candidate_clip_control', return_value=True), \
                     mock.patch.object(checker, 'native_candidate_validation_control', return_value=True), \
                     mock.patch.object(checker, 'command_composition_control', return_value=True), \
                     mock.patch.object(checker, 'terminal_probe_control', return_value=True), \
                     mock.patch.object(checker, 'restored_frame_control', return_value=True), \
                     mock.patch.multiple(checker, empty_history_focus_control=mock.Mock(return_value=True), caret_reveal_control=mock.Mock(return_value=True), visible_history_frame_control=mock.Mock(return_value=True), final_release_control=mock.Mock(return_value=True)):
                    self.assertFalse(checker.mutation_stage(stage))
                    checker.history_pixel_clip_control.assert_called_once_with(stage)
                    checker.frame_notification_control.assert_called_once_with(stage)
                log = (Path(name) / 'mutations.log').read_text()
                self.assertIn('history pixel clip control passed: False', log)
                self.assertIn('frame notification control passed: True', log)
                self.assertIn('native pixel and lifecycle mutation acceptance remains unverified', log)
                self.assertIn('exit ' + str(status), log)

    def test_mutation_stage_passes_when_every_control_passes(self):
        spec = importlib.util.spec_from_file_location('composer_mutation_stage_pass', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='mutation-stage-pass-', dir=RAVEN) as name:
            stage = Path(name) / 'mutations'
            stage.mkdir()
            summary = ('77 vectors passed in debug and speed; inventory, live, rollback, mark, '
                       'split-overlap and premature-retirement mutants rejected; restored passed')
            control_names = ('owner_rollback_control', 'finished_stream_control',
                             'wrong_id_control', 'whitespace_control', 'missing_pane_control',
                             'gutter_boundary_control', 'history_pixel_clip_control',
                             'frame_notification_control', 'retirement_control',
                             'key_equivalent_control', 'candidate_clip_control',
                             'native_candidate_validation_control', 'terminal_probe_control',
                             'command_composition_control', 'restored_frame_control',
                             'empty_history_focus_control', 'caret_reveal_control',
                             'visible_history_frame_control', 'final_release_control',
                             'editor_focus_redraw_control', 'strip_cache_control')
            patches = [mock.patch.object(checker, control, return_value=True)
                       for control in control_names]
            patches += [mock.patch.object(checker, 'run_stage', return_value=(summary, 0)),
                        mock.patch.object(checker, 'vector_evidence', return_value=True),
                        mock.patch.object(checker, 'native_mutation_compile_stage', return_value=True),
                        mock.patch.object(checker, 'native_mutation_execute_stage', return_value=True)]
            for patcher in patches:
                patcher.start()
            try:
                self.assertTrue(checker.mutation_stage(stage))
            finally:
                for patcher in patches:
                    patcher.stop()
            log = (Path(name) / 'mutations.log').read_text()
            self.assertIn('native pixel and lifecycle mutation acceptance passed', log)
            self.assertIn('inputs unchanged: True', log)

    def test_mutation_stage_detects_dependency_changes(self):
        spec = importlib.util.spec_from_file_location('composer_mutation_inputs', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        for change in ('add', 'modify', 'remove'):
            with self.subTest(change=change), tempfile.TemporaryDirectory(dir=RAVEN) as name:
                root = Path(name)
                shutil.copytree(ROOT / 'odin/stream_composer', root / 'odin/stream_composer')
                dependency = root / 'odin/stream/dependency.odin'
                dependency.parent.mkdir(parents=True)
                if change != 'add':
                    dependency.write_text('original')
                stage = root / 'mutations'
                stage.mkdir()
                def run(*args):
                    if change == 'remove':
                        dependency.unlink()
                    else:
                        dependency.write_text('changed')
                    return ('controls passed', 0)
                control_names = ('owner_rollback_control', 'finished_stream_control',
                                 'wrong_id_control', 'whitespace_control',
                                 'missing_pane_control', 'gutter_boundary_control',
                                 'history_pixel_clip_control', 'frame_notification_control',
                                 'retirement_control', 'key_equivalent_control',
                                 'candidate_clip_control', 'native_candidate_validation_control',
                                 'terminal_probe_control', 'command_composition_control',
                                 'restored_frame_control', 'empty_history_focus_control',
                                 'caret_reveal_control', 'visible_history_frame_control',
                                 'final_release_control', 'editor_focus_redraw_control',
                                 'strip_cache_control')
                patchers = [mock.patch.object(checker, 'ROOT', root),
                            mock.patch.object(checker, 'run_stage', side_effect=run),
                            mock.patch.object(checker, 'native_mutation_compile_stage', return_value=True),
                            mock.patch.object(checker, 'native_mutation_execute_stage', return_value=True)]
                patchers += [mock.patch.object(checker, name, return_value=True)
                             for name in control_names]
                for patcher in patchers:
                    patcher.start()
                try:
                    self.assertFalse(checker.mutation_stage(stage))
                finally:
                    for patcher in reversed(patchers):
                        patcher.stop()
                self.assertIn('inputs unchanged: False', (root / 'mutations.log').read_text())

    def test_editor_stage_requires_all_clean_exact_summaries(self):
        spec = importlib.util.spec_from_file_location('composer_check_editor', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        def good(count):
            return ('Memory tracking is enabled\nFinished %s tests in 1ms. All tests were successful.\n' % count, 0)
        def good_document_view(count):
            return (good(count)[0] + 'document_view vectors: compared extend=900 localize=700 anchor=2100\n', 0)
        # Call order: document_view olean, oracle, then ten test inventories
        # (document-view first in each build).
        preamble = [('olean ok\n', 0), ('extend 1 2 3\nlocalize 1 2 3\nanchor 1 2 3\n', 0)]
        counts = (69, 31, 92, 102, 6) * 2
        baseline = [good_document_view(counts[0])] + [good(n) for n in counts[1:5]] + \
                   [good_document_view(counts[5])] + [good(n) for n in counts[6:]]
        cases = [(preamble + baseline, True)]
        for index in range(len(baseline)):
            for bad in [('failed', 1), good(0),
                        (baseline[index][0] + 'warning: bad\n', 0),
                        (baseline[index][0] * 2, 0), ('timed out', 1)]:
                results = baseline.copy()
                results[index] = bad
                cases.append((preamble + results, False))
        # A document-view run without the vector comparison marker fails
        # even when its count, status and tracking are clean.
        for index in (0, 5):
            results = baseline.copy()
            results[index] = good(counts[index])
            cases.append((preamble + results, False))
            results = baseline.copy()
            results[index] = (good(counts[index])[0] + 'document_view vectors: not provided\n', 0)
            cases.append((preamble + results, False))
        # Oracle generation failures fail closed in every form.
        for bad_oracle in [('oracle failed\n', 1), ('timed out', None),
                           ('extend 1\nlocalize 1\n', 0),
                           ('extend 1\nextend 1\nlocalize 1\nanchor 1\n', 0)]:
            cases.append(([preamble[0], bad_oracle] + baseline, False))
        for bad_olean in [('olean failed\n', 1), ('timed out', None)]:
            cases.append(([bad_olean, preamble[1]] + baseline, False))
        for results, expected in cases:
            with self.subTest(results=results):
                with tempfile.TemporaryDirectory(prefix='editor-stage-', dir=RAVEN) as name:
                    stage = Path(name) / 'editor'
                    stage.mkdir()
                    with mock.patch.object(checker, 'run_stage', side_effect=results) as run:
                        self.assertEqual(checker.editor_stage(stage), expected)
                    self.assertEqual(run.call_count, 12)
                    self.assertTrue(all('-define:ODIN_TEST_INLINE=true' in call.args[0]
                                        for call in run.call_args_list[2:]))
                    self.assertIn('inputs unchanged: True', (Path(name) / 'editor.log').read_text())

    def test_rejects_nonempty_and_symlinked_evidence(self):
        with tempfile.TemporaryDirectory(prefix='check-test-', dir=RAVEN) as name:
            parent = Path(name)
            target = parent / 'target'
            target.mkdir()
            link = parent / 'link'
            link.symlink_to(target, target_is_directory=True)
            result = self.run_check(link)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('fresh empty directory', result.stderr)
            (target / 'existing').write_text('keep')
            result = self.run_check(target)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('fresh empty directory', result.stderr)
            self.assertEqual((target / 'existing').read_text(), 'keep')
            self.assertFalse((target / 'manifest.json').exists())

    def test_rejects_traversal_and_symlinked_ancestor(self):
        with tempfile.TemporaryDirectory(prefix='check-test-', dir=RAVEN) as name:
            parent = Path(name)
            target = parent / 'target'
            target.mkdir()
            child = target / 'child'
            child.mkdir()
            link = parent / 'link'
            link.symlink_to(target, target_is_directory=True)
            for path, diagnostic in ((str(target) + '/../target/child', 'traversal'),
                                     (link / 'child', 'fresh empty directory'),
                                     (parent / 'missing', 'fresh empty directory')):
                with self.subTest(path=path):
                    result = self.run_check(path)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(diagnostic, result.stderr)
                    self.assertEqual(list(child.iterdir()), [])

    def test_rejects_raven_root_and_regular_file(self):
        with tempfile.TemporaryDirectory(prefix='check-test-', dir=RAVEN) as name:
            marker = Path(name) / 'marker'
            marker.write_text('preserve')
            for path in (RAVEN, marker):
                with self.subTest(path=path):
                    result = self.run_check(path)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn('fresh empty directory', result.stderr)
                    self.assertEqual(marker.read_text(), 'preserve')

    def test_rejects_sibling_with_raven_name_prefix(self):
        # Lexical prefix matching must not mistake a sibling for a child.
        with tempfile.TemporaryDirectory(prefix='.raven-sibling-', dir=ROOT) as name:
            path = Path(name)
            result = self.run_check(path)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('fresh empty directory', result.stderr)
            self.assertEqual(list(path.iterdir()), [])

    def test_rejects_dangling_evidence_symlink_without_creating_target(self):
        with tempfile.TemporaryDirectory(prefix='check-test-', dir=RAVEN) as name:
            parent = Path(name)
            target = parent / 'missing'
            link = parent / 'evidence'
            link.symlink_to(target, target_is_directory=True)
            result = self.run_check(link)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('fresh empty directory', result.stderr)
            self.assertTrue(link.is_symlink())
            self.assertFalse(target.exists())


if __name__ == '__main__':
    unittest.main()
