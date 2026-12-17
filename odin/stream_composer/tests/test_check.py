"""Independent negative controls for the unfinished verification gate."""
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
    def test_native_device_execution_rejects_false_success(self):
        spec = importlib.util.spec_from_file_location('composer_native_device', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = 'Memory tracking is enabled\nFinished 45 tests in 1ms. All tests were successful.\n'
        cases = ((good, 0, True), (good, 1, False), (good.replace('45', '44'), 0, False),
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
        for data, expected in (('', 0), (notice, 0),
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
            self.assertTrue('integrated verification is not implemented' in result.stderr or
                            'Lean proof audit failed' in result.stderr or
                            'Lean notification control failed or inputs changed' in result.stderr or
                            'vector control failed or inputs changed' in result.stderr or
                            'Quint inventory failed or inputs changed' in result.stderr or
                            'detached replay failed or inputs changed' in result.stderr or
                            'test stage failed, had diagnostics, or inventory changed' in result.stderr or
                            'Quint inputs or built Raven executable missing' in result.stderr)
            if 'Lean proof audit failed' in result.stderr:
                self.assertTrue((path / 'lean/lean-proof.log').is_file())
                self.assertFalse((path / 'manifest.json').exists())
                return
            if 'Lean notification control failed' in result.stderr:
                self.assertIn('exit 1', (path / 'lean.log').read_text())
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
            results = [subprocess.CompletedProcess([], 0, 'lean passed'),
                       subprocess.CompletedProcess([], 9, 'vector failure')]
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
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
            self.assertIn('exit 1', log)
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_changed_lean_input_fails_even_when_stage_succeeds(self):
        spec = importlib.util.spec_from_file_location('composer_check_changed', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-changed-', dir=RAVEN) as name:
            digests = [mock.Mock(hexdigest=mock.Mock(return_value=value))
                       for value in ('before', 'control', 'after', 'control')]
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
            results = [subprocess.CompletedProcess([], 0, 'lean passed'),
                       subprocess.CompletedProcess([], 0, 'vectors passed'),
                       subprocess.CompletedProcess([], 8, 'quint failure')]
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
                 mock.patch.object(checker.subprocess, 'run', side_effect=results):
                self.assertEqual(checker.main(), 1)
            self.assertIn('exit 8', (Path(name) / 'quint.log').read_text())
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_replay_stage_nonzero_fails_closed(self):
        spec = importlib.util.spec_from_file_location('composer_check_replay', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        with tempfile.TemporaryDirectory(prefix='check-replay-', dir=RAVEN) as name:
            results = [subprocess.CompletedProcess([], 0, 'passed') for _ in range(3)]
            results.append(subprocess.CompletedProcess([], 6, 'replay failure'))
            with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                 mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
                 mock.patch.object(checker.subprocess, 'run', side_effect=results):
                self.assertEqual(checker.main(), 1)
            self.assertIn('exit 6', (Path(name) / 'replay.log').read_text())
            self.assertFalse((Path(name) / 'manifest.json').exists())

    def test_build_stages_reject_failure_and_false_success(self):
        spec = importlib.util.spec_from_file_location('composer_check_builds', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = 'Memory tracking is enabled\nFinished 45 tests in 1ms. All tests were successful.\n'
        for prior, result, failed in (
                (4, subprocess.CompletedProcess([], 7, 'test failed'), 'debug'),
                (4, subprocess.CompletedProcess([], 0, 'Finished 0 tests'), 'debug'),
                (4, subprocess.CompletedProcess([], 0, good + 'warning: diagnostic'), 'debug'),
                (5, subprocess.CompletedProcess([], 4, 'speed failed'), 'speed')):
            with self.subTest(failed=failed, prior=prior, output=result.stdout):
                with tempfile.TemporaryDirectory(prefix='check-build-', dir=RAVEN) as name:
                    results = [subprocess.CompletedProcess([], 0, 'passed') for _ in range(4)]
                    if prior == 5:
                        results.extend([subprocess.CompletedProcess([], 0, good),
                                        subprocess.CompletedProcess([], 0, good.replace('45 tests', '3 tests'))])
                    results.extend([result, subprocess.CompletedProcess([], 0, good.replace('45 tests', '3 tests'))])
                    with mock.patch.dict(os.environ, {'EMAKI_STREAM_COMPOSER_EVIDENCE': name}), \
                         mock.patch.object(checker, 'lean_proof_stage', return_value=True), \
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
        baseline = [good(45), good(3)]
        with tempfile.TemporaryDirectory(prefix='build-stage-stale-', dir=RAVEN) as name:
            stage = Path(name) / 'debug'
            stage.mkdir()
            with mock.patch.object(checker, 'run_stage', side_effect=[good(37), baseline[1]]):
                self.assertFalse(checker.build_stage(stage, 'debug'))
        for second, expected in [(baseline[1], True), (good(0), False), (good(4), False),
                                 (('failed', 1), False), ((good(3)[0] * 2, 0), False),
                                 ((good(3)[0] + 'warning: bad', 0), False)]:
            with tempfile.TemporaryDirectory(prefix='build-stage-', dir=RAVEN) as name:
                stage = Path(name) / 'debug'
                stage.mkdir()
                with mock.patch.object(checker, 'run_stage', side_effect=[baseline[0], second]):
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
                                  ([good, bad, ('failed', 1)], False),
                                  ([good, (bad[0] + 'warning: unexpected', 1), good], False)]:
            with self.subTest(results=results), tempfile.TemporaryDirectory(prefix='pane-control-', dir=RAVEN) as name:
                with mock.patch.object(checker, 'run_stage', side_effect=results):
                    self.assertEqual(checker.missing_pane_control(Path(name)), expected)
                self.assertTrue((Path(name) / 'pane-restored.log').is_file())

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

    def test_terminal_control_rejects_unrelated_failures(self):
        spec = importlib.util.spec_from_file_location('composer_terminal_control', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        good = ('Finished 1 test in 1ms. The test was successful.\n', 0)
        bad = ('[ERROR] [main_test.odin:1:completed_probe_is_terminal()] expected h.phase to be 7, got 8\n'
               '[ERROR] [main_test.odin:2:completed_probe_is_terminal()] expected h.phase to be 7, got 9\n'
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
                     mock.patch.object(checker, 'retirement_control', return_value=True), \
                     mock.patch.object(checker, 'key_equivalent_control', return_value=True), \
                     mock.patch.object(checker, 'candidate_clip_control', return_value=True), \
                     mock.patch.object(checker, 'terminal_probe_control', return_value=True), \
                     mock.patch.object(checker, 'restored_frame_control', return_value=True):
                    self.assertFalse(checker.mutation_stage(stage))
                log = (Path(name) / 'mutations.log').read_text()
                self.assertIn('native pixel and lifecycle mutation acceptance remains unverified', log)
                self.assertIn('exit ' + str(status), log)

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
                with mock.patch.object(checker, 'ROOT', root), \
                     mock.patch.object(checker, 'run_stage', side_effect=run), \
                     mock.patch.object(checker, 'owner_rollback_control', return_value=True), \
                     mock.patch.object(checker, 'finished_stream_control', return_value=True), \
                     mock.patch.object(checker, 'wrong_id_control', return_value=True), \
                     mock.patch.object(checker, 'whitespace_control', return_value=True), \
                     mock.patch.object(checker, 'missing_pane_control', return_value=True), \
                     mock.patch.object(checker, 'retirement_control', return_value=True), \
                     mock.patch.object(checker, 'key_equivalent_control', return_value=True), \
                     mock.patch.object(checker, 'candidate_clip_control', return_value=True), \
                     mock.patch.object(checker, 'terminal_probe_control', return_value=True), \
                     mock.patch.object(checker, 'restored_frame_control', return_value=True):
                    self.assertFalse(checker.mutation_stage(stage))
                self.assertIn('inputs unchanged: False', (root / 'mutations.log').read_text())

    def test_editor_stage_requires_all_clean_exact_summaries(self):
        spec = importlib.util.spec_from_file_location('composer_check_editor', CHECK)
        checker = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(checker)
        def good(count):
            return ('Memory tracking is enabled\nFinished %s tests in 1ms. All tests were successful.\n' % count, 0)
        baseline = [good(n) for n in (69, 31, 92, 102, 6) * 2]
        cases = [(baseline, True)]
        for index in range(len(baseline)):
            for bad in [('failed', 1), good(0),
                        (baseline[index][0] + 'warning: bad\n', 0),
                        (baseline[index][0] * 2, 0), ('timed out', 1)]:
                results = baseline.copy()
                results[index] = bad
                cases.append((results, False))
        for results, expected in cases:
            with self.subTest(results=results):
                with tempfile.TemporaryDirectory(prefix='editor-stage-', dir=RAVEN) as name:
                    stage = Path(name) / 'editor'
                    stage.mkdir()
                    with mock.patch.object(checker, 'run_stage', side_effect=results) as run:
                        self.assertEqual(checker.editor_stage(stage), expected)
                    self.assertEqual(run.call_count, 10)
                    self.assertTrue(all('-define:ODIN_TEST_INLINE=true' in call.args[0]
                                        for call in run.call_args_list))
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
