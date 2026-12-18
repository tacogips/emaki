import importlib.util
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from contextlib import ExitStack
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('composer_check_compile_mutants', ROOT / 'odin/stream_composer/check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)

class NativeMutationCompileTests(unittest.TestCase):
    def test_handoff_rejects_stale_sources_and_symlinks(self):
        with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
            parent = Path(name)
            binaries = parent / 'binaries'
            binaries.mkdir()
            stage = parent / 'execution'
            stage.mkdir()
            source = binaries / 'sources.json'
            source.write_text(json.dumps({'source': 'original'}))
            def execute(stage, binaries):
                (stage.parent / 'native-mutation-execution.log').write_text('device result\n')
                return True
            with mock.patch.object(checker, 'native_mutation_fingerprint', return_value={'source': 'original'}), \
                 mock.patch.object(checker, 'native_mutation_execute_stage', side_effect=execute) as run:
                self.assertTrue(checker.native_mutation_handoff_stage(stage, binaries))
                source.write_text(json.dumps({'source': 'stale'}))
                self.assertFalse(checker.native_mutation_handoff_stage(stage, binaries))
                source.unlink()
                source.symlink_to(parent / 'other')
                self.assertFalse(checker.native_mutation_handoff_stage(stage, binaries))
                self.assertFalse(checker.native_mutation_handoff_stage(stage, Path('relative')))
                self.assertEqual(run.call_count, 1)
            source.unlink()
            source.write_text(json.dumps({'source': 'original'}))
            with mock.patch.object(checker, 'native_mutation_fingerprint', side_effect=[{'source': 'original'}, {'source': 'changed'}]), \
                 mock.patch.object(checker, 'native_mutation_execute_stage', side_effect=execute):
                self.assertFalse(checker.native_mutation_handoff_stage(stage, binaries))
                self.assertIn('checkout inputs unchanged: False', (parent / 'native-mutation-execution.log').read_text())

    def test_integrated_mutations_route_compiled_controls(self):
        controls = ('owner_rollback_control', 'finished_stream_control', 'wrong_id_control',
                    'whitespace_control', 'missing_pane_control', 'gutter_boundary_control',
                    'history_pixel_clip_control', 'frame_notification_control', 'retirement_control', 'key_equivalent_control', 'candidate_clip_control',
                    'native_candidate_validation_control', 'terminal_probe_control',
                    'command_composition_control', 'restored_frame_control', 'empty_history_focus_control', 'visible_history_frame_control', 'caret_reveal_control', 'final_release_control')
        for compiled, executed in ((False, False), (True, False), (True, True)):
            with self.subTest(compiled=compiled, executed=executed), \
                 tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name, ExitStack() as stack:
                stage = Path(name) / 'mutations'
                stage.mkdir()
                stack.enter_context(mock.patch.object(checker, 'run_stage', return_value=('ok', 0)))
                for control in controls:
                    stack.enter_context(mock.patch.object(checker, control, return_value=True))
                vector = stack.enter_context(mock.patch.object(checker, 'vector_evidence', return_value=True))
                build = stack.enter_context(mock.patch.object(checker, 'native_mutation_compile_stage', return_value=compiled))
                run = stack.enter_context(mock.patch.object(checker, 'native_mutation_execute_stage', return_value=executed))
                self.assertFalse(checker.mutation_stage(stage))
                vector.assert_not_called()  # The deliberately wrong subprocess summary is rejected.
                build.assert_called_once_with(stage / 'native-binaries')
                if compiled:
                    run.assert_called_once_with(stage / 'native-execution', stage / 'native-binaries')
                else:
                    run.assert_not_called()
                log = (Path(name) / 'mutations.log').read_text()
                self.assertIn('vector mutation evidence passed: False', log)
                self.assertIn('empty history focus control passed: True', log)
                self.assertIn('visible history frame control passed: True', log)
                self.assertIn('native mutation compilation passed: ' + str(compiled), log)
                self.assertIn('native mutation device controls passed: ' + str(compiled and executed), log)

    def test_vector_mutation_result_requires_complete_evidence(self):
        summary = ('77 vectors passed in debug and speed; inventory, live, rollback, mark, '
                   'split-overlap and premature-retirement mutants rejected; restored passed')
        controls = ('owner_rollback_control', 'finished_stream_control', 'wrong_id_control',
                    'whitespace_control', 'missing_pane_control', 'gutter_boundary_control',
                    'history_pixel_clip_control', 'frame_notification_control', 'retirement_control',
                    'key_equivalent_control', 'candidate_clip_control', 'native_candidate_validation_control',
                    'terminal_probe_control', 'command_composition_control', 'restored_frame_control', 'empty_history_focus_control', 'visible_history_frame_control', 'caret_reveal_control', 'final_release_control',
                    'native_mutation_compile_stage', 'native_mutation_execute_stage')
        for status, output, evidence, expected in ((0, summary + '\n', True, True),
                                                    (1, summary + '\n', True, False),
                                                    (0, summary + '\nextra\n', True, False),
                                                    (0, summary + '\n', False, False)):
            with self.subTest(status=status, output=output, evidence=evidence), \
                 tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name, ExitStack() as stack:
                stage = Path(name) / 'mutations'
                stage.mkdir()
                stack.enter_context(mock.patch.object(checker, 'run_stage', return_value=(output, status)))
                stack.enter_context(mock.patch.object(checker, 'vector_evidence', return_value=evidence))
                for control in controls:
                    stack.enter_context(mock.patch.object(checker, control, return_value=True))
                self.assertFalse(checker.mutation_stage(stage))
                self.assertIn('vector mutation evidence passed: ' + str(expected),
                              (Path(name) / 'mutations.log').read_text())

    def test_device_controls_reject_false_evidence(self):
        messages = ('history pixels must stay inside the ancestor clip',
                    'history selection pixels must be visible',
                    'history pixels must stay inside the ancestor clip',
                    'expected r.err == .Overflow && r.redraw && s.pane == .History to be true',
                    'frame release notifications must distinguish discarded and executed frames')
        locations = ('history_paint_test.odin:124:history_gpu_clip_selection_pins_and_budget()',
                     'history_paint_test.odin:125:history_gpu_clip_selection_pins_and_budget()',
                     'history_paint_test.odin:124:history_gpu_clip_selection_pins_and_budget()',
                     'pointer_test.odin:60:capture_stays_in_original_pane_until_release_or_resize()',
                     'surface_test.odin:112:same_target_both_editors_with_inflight_sends_and_abandonment()')
        good = 'Memory tracking is enabled\nFinished 1 test in 1ms. The test was successful.\n'
        for fault in ('none', 'status', 'diagnostic', 'wrong-error', 'wrong-test', 'wrong-file', 'changed', 'substituted', 'missing-inventory', 'extra-inventory'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                parent = Path(name)
                binaries = parent / 'binaries'
                binaries.mkdir()
                stage = parent / 'execution'
                stage.mkdir()
                for label in ('pixel-clip', 'selection', 'selection-clip', 'focus-redraw', 'notification'):
                    for variant in ('clean', 'mutant', 'restored'):
                        path = binaries / (label + '-' + variant + '-test')
                        path.write_text('binary')
                        path.chmod(0o755)
                inventory = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in binaries.iterdir()}
                if fault == 'extra-inventory':
                    inventory['unexpected'] = '0' * 64
                if fault != 'missing-inventory':
                    (binaries / 'artifacts.json').write_text(json.dumps(inventory))
                if fault == 'substituted':
                    (binaries / 'pixel-clip-clean-test').write_text('replacement')
                calls = []
                def run(command, timeout):
                    calls.append(command)
                    index = len(calls) - 1
                    if fault == 'changed' and index == 1:
                        Path(command[0]).write_text('changed')
                    if index % 3 == 1:
                        msg = 'unrelated' if fault == 'wrong-error' else messages[index // 3]
                        location = locations[index // 3]
                        if fault == 'wrong-test':
                            location = location.replace('()', '_unrelated()')
                        if fault == 'wrong-file':
                            location = 'unrelated.odin:1:' + location.split(':', 2)[2]
                        output = 'Memory tracking is enabled\n' + ('[ERROR] [' + location + '] ' + msg + '\n') * 2 + 'Finished 1 test in 1ms. The test failed.\n'
                        return output, 0 if fault == 'status' else 1
                    return good + ('warning: bad\n' if fault == 'diagnostic' else ''), 0
                with mock.patch.object(checker, 'run_stage', side_effect=run):
                    self.assertEqual(checker.native_mutation_execute_stage(stage, binaries), fault == 'none')
                rejected_before_execution = fault in ('substituted', 'missing-inventory', 'extra-inventory')
                self.assertEqual(len(calls), 0 if rejected_before_execution else 15)
                self.assertEqual((parent / 'native-mutation-execution.log').is_file(), not rejected_before_execution)

    def test_compile_failures_are_rejected(self):
        for fault in ('none', 'status', 'artifact', 'warning', 'changed'):
            with self.subTest(fault=fault), tempfile.TemporaryDirectory(dir=ROOT / '.raven') as name:
                root = Path(name)
                src = root / 'odin/stream_composer'
                src.mkdir(parents=True)
                (src / 'history_paint.odin').write_text('p.quads[0] = {v.viewport,v.clip,{0.96,0.97,0.99,1}}\np.quads[p.q] = {{x+min(a.x,b.x),top,abs(a.x-b.x),20},clip,{0.63,0.80,1,1}}')
                (src / 'pointer.odin').write_text('r := select_locked(s,anchor,pos)\n\tr.redraw = r.redraw || focus_redraw')
                (src / 'surface.odin').write_text('s.options.release_frame(s.options.user,k.sequence,executed)')
                (root / 'vendor/gekko').mkdir(parents=True)
                (root / 'tests').mkdir()
                (root / 'mise.toml').write_text('')
                (src / 'check.py').write_text('checker')
                stage = root / 'stage'
                stage.mkdir()
                calls = []
                def run(command, timeout):
                    calls.append(command)
                    if fault != 'artifact' or len(calls) != 2:
                        binary = Path(command[-1][5:])
                        binary.write_text('test binary')
                        binary.chmod(0o755)
                    if fault == 'changed' and len(calls) == 2:
                        (root / 'odin/new.odin').write_text('changed')
                    return ('warning: bad' if fault == 'warning' and len(calls) == 2 else '',
                            1 if fault == 'status' and len(calls) == 2 else 0)
                with mock.patch.object(checker, 'ROOT', root), mock.patch.object(checker, '__file__', str(src / 'check.py')), mock.patch.object(checker, 'run_stage', side_effect=run):
                    self.assertEqual(checker.native_mutation_compile_stage(stage), fault == 'none')
                self.assertEqual(len(calls), 15)
                self.assertTrue(all('-build-mode:test' in c for c in calls))
                self.assertIn('inputs unchanged: ' + str(fault != 'changed'),
                              (root / 'native-mutation-compile.log').read_text())
                self.assertEqual((stage / 'artifacts.json').exists(), fault == 'none')
                self.assertFalse(checker.native_mutation_compile_stage(stage))

if __name__ == '__main__':
    unittest.main()
