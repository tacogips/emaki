"""Exercise proof admission without accepting or modifying production evidence."""
import contextlib
import io
import json
import subprocess
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

import verify
from raven_workflow import scratch_run


class Admission(unittest.TestCase):
    def setUp(self):
        work = scratch_run()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.pkg = self.root / verify.PKG
        (self.pkg / 'proofs').mkdir(parents=True)
        for name in (*verify.DESIGN, 'implementation.md', 'tests.md', 'design-review.md'):
            (self.pkg / name).write_text(name)
        self.log = (self.root / 'checks.log').open('w')
        self.addCleanup(self.log.close)
        context = patch.multiple(verify, ROOT=self.root, INPUTS=(verify.PKG,))
        context.start()
        self.addCleanup(context.stop)

    def test_standalone_protects_workflow_and_runs_full_suite(self):
        (self.root / '.raven').mkdir()
        base = self.root / '.raven'
        evidence = [base / ('video-host-' + f) for f in ('contract.json', 'prove.log', 'verify.log')]
        for p in evidence:
            p.write_text('preserved')
        output = io.StringIO()
        with patch.object(verify, 'prepare_raven', return_value=(base, 'build')), \
             patch.object(verify, 'run') as run, patch.object(verify, 'consumer') as launch, \
             contextlib.redirect_stdout(output):
            self.assertEqual(verify.cli(['--standalone']), 0)
            log = Path(json.loads(output.getvalue())['log'])
            self.assertEqual(log.parent.parent, base)
            self.assertTrue(log.is_file())
            self.assertEqual([c.args[2] for c in launch.call_args_list], [False, True] * 2)
            commands = [c.args[1] for c in run.call_args_list]
            self.assertEqual(commands[0][1:3], ['lean', 'prove'])
            self.assertEqual(commands[-2][1:3], ['quint', 'test'])
            self.assertIn(verify.PKG + '/controls.py', commands[-1])
            run.side_effect = ValueError('proof failed')
            self.assertEqual(verify.cli(['--standalone']), 1)
            self.assertEqual(launch.call_count, 4)
            self.assertEqual(json.loads(output.getvalue().splitlines()[-1])['passed'], False)
        self.assertEqual([p.read_text() for p in evidence], ['preserved'] * 3)

    def test_cli_rejects_mixed_or_unknown_flags(self):
        with patch.object(verify, 'prepare_raven') as prepare, contextlib.redirect_stderr(io.StringIO()):
            for args in (['--standalone', '--prove'], ['--prove'] * 2, ['--typo']):
                self.assertEqual(verify.cli(args), 2)
            prepare.assert_not_called()

    def test_proof_must_be_current(self):
        with patch.object(verify, 'run') as run, patch.object(verify, 'consumer') as launch:
            with self.assertRaises(FileNotFoundError):
                verify.verify(self.root, self.log, False)
            verify.verify(self.root, self.log, True)
            self.assertEqual(run.call_count, 2)
            verify.verify(self.root, self.log, False)
            self.assertEqual([call.args[2] for call in launch.call_args_list], [False, True, False, True])
            self.assertEqual(launch.call_args_list[0].args[1], launch.call_args_list[1].args[1])
            self.assertEqual(launch.call_args_list[2].args[1], launch.call_args_list[3].args[1])
            for name in verify.DESIGN:
                path = self.pkg / name
                path.write_text('changed')
                with self.assertRaisesRegex(ValueError, 'contract changed'):
                    verify.verify(self.root, self.log, False)
                path.write_text(name)
            run.side_effect = ValueError('proof failed')
            with self.assertRaisesRegex(ValueError, 'proof failed'):
                verify.verify(self.root, self.log, True)
            self.assertFalse((self.root / 'video-host-contract.json').exists())

    def test_proof_marker_names_exact_source(self):
        with patch.object(verify, 'run') as run:
            verify.verify(self.root, self.log, True)
        _, command, pattern = run.call_args_list[0].args
        expected = verify.PKG + '/' + verify.DESIGN[1]
        self.assertEqual(command[-1], expected)
        line = 'axiom audit ok: ' + expected + ' (21 declarations, 4 theorems, only standard axioms)'
        self.assertRegex(line, pattern)
        self.assertNotRegex(line.replace(expected, 'odin/space/proofs/Space.lean'), pattern)
        self.assertNotRegex(line.replace('4 theorems', '0 theorems'), pattern)

    def test_mid_run_change(self):
        with patch.object(verify, 'run', side_effect=lambda *_args: (self.pkg / 'file').touch()):
            with self.assertRaisesRegex(ValueError, 'inputs changed'):
                verify.verify(self.root, self.log, True)

    def test_live_window_requires_fresh_presentations_and_drain(self):
        banner = "Metal API Validation Enabled\n"
        line = "VIDEO_HOST_WINDOW_OK first=0 second=6 submitted=4 finished=4 failed=0 detached=1"
        ok = banner + line
        for code, text in ((0, ok), (1, ok), (0, line), (0, banner + "VIDEO_HOST_CONSUMER_OK"),
                           (0, ok + "\n" + line), (0, ok.replace("second=6", "second=0")),
                           (0, ok.replace("finished=4", "finished=3")),
                           (0, ok.replace("=4", "=1")), (0, ok.replace("failed=0", "failed=1")),
                           (0, ok.replace("detached=1", "detached=0")), (0, ok + "\nGPU Fault"),
                           (0, ok + " junk"), (0, ok.replace("finished=4", "finished=5")),
                           (0, ok.replace("second=6", f"second={2**64}")),
                           (0, ok.replace("=4", f"={2**32}")), (0, ok + "\nGPU Address Fault Error")):
            with self.subTest(code=code, text=text), patch.object(
                    verify, "supervised", return_value=subprocess.CompletedProcess([], code, text)) as launch:
                if code == 0 and text == ok:
                    verify.consumer(self.log, "consumer", True, Path("Focus.app"))
                    self.assertEqual(launch.call_args.args[1], ["consumer", "--live"])
                    self.assertEqual(launch.call_args.args[2], 60)
                    self.assertEqual(launch.call_args.kwargs["launcher"], Path("Focus.app"))
                    self.assertEqual(launch.call_args.kwargs["MTL_DEBUG_LAYER"], "1")
                else:
                    with self.assertRaises(ValueError):
                        verify.consumer(self.log, "consumer", True, Path("Focus.app"))

    def test_consumer_requires_gpu_validation(self):
        ok = "Metal API Validation Enabled\nVIDEO_HOST_CONSUMER_OK\n"
        for status, output in ((0, ok), (1, ok), (0, "VIDEO_HOST_CONSUMER_OK\n"),
                               (0, ok + "Command buffer execution failed\n"),
                               (0, ok + "Execution of the command buffer was aborted due to an error during execution\n"),
                               (0, ok + "GPU Hang Error\n"), (0, ok + "GPU Timeout Error\n"),
                               (0, ok + "failed assertion\n")):
            result = subprocess.CompletedProcess([], status, output)
            with patch.object(verify, "supervised", return_value=result):
                args = (self.log, "consumer", False)
                if status == 0 and output == ok:
                    verify.consumer(*args)
                else:
                    with self.assertRaises(ValueError):
                        verify.consumer(*args)

    def test_timeout_preserves_output_and_kills_group(self):
        child = "import time; time.sleep(15)"
        program = ("import subprocess,sys,time; "
                   f"subprocess.Popen([sys.executable, '-c', {child!r}]); "
                   "sys.stdout.buffer.write(b'partial\\xff'); sys.stdout.flush(); time.sleep(15)")
        with patch.object(verify.os, 'killpg', wraps=verify.os.killpg) as kill:
            with self.assertRaises(subprocess.TimeoutExpired):
                verify.supervised(self.log, [sys.executable, '-c', program], 1)
            kill.assert_called_once()
            self.assertEqual(kill.call_args.args[1], verify.signal.SIGKILL)
        self.assertIn("partial\ufffd\nchild timeout 0.", Path(self.log.name).read_text())

    def test_handoff_preserves_child_exit_and_cleans_up_on_error(self):
        app = self.root / 'Focus.app'
        with patch.object(subprocess, 'run') as handoff:
            child = [sys.executable, '-c', 'print("child"); raise SystemExit(37)']
            result = verify.supervised(self.log, child, 5, launcher=app)
            self.assertEqual((result.returncode, result.stdout.strip()), (37, 'child'))
            self.assertEqual(handoff.call_count, 1)
            self.assertEqual(handoff.call_args.args[0][:-1], ['/usr/bin/open', '-W', '-n', app, '--args'])
            handoff.side_effect = subprocess.CalledProcessError(1, 'open')
            with self.assertRaises(subprocess.CalledProcessError):
                verify.supervised(self.log, [sys.executable, '-c', 'import time;time.sleep(15)'], 5, launcher=app)
            with self.assertRaises(ChildProcessError):
                verify.os.waitpid(int(handoff.call_args.args[0][-1]), verify.os.WNOHANG)

    def test_handoff_output_and_actual_deadline(self):
        def fail(cmd, **kw):
            kw['stdout'].write(b'helper diagnostic')
            raise subprocess.TimeoutExpired(cmd, 2)
        with patch.object(subprocess, 'run', side_effect=fail):
            with self.assertRaises(subprocess.TimeoutExpired):
                verify.supervised(self.log, [sys.executable, '-c', 'pass'], 60, launcher='Focus.app')
        text = Path(self.log.name).read_text()
        self.assertIn('helper diagnostic', text)
        self.assertIn('activation timeout 2', text)

    def test_child_can_write_before_activation(self):
        flag = self.root / 'ready'
        child = [sys.executable, '-c', 'import sys,pathlib; print("x"*262144,flush=True); pathlib.Path(sys.argv[1]).touch()', str(flag)]
        def activate(cmd, **kw):
            for _ in range(200):
                if flag.exists():
                    kw['stdout'].write(b'helper success')
                    return
                verify.time.sleep(0.01)
            self.fail('child stalled before activation')
        with patch.object(subprocess, 'run', side_effect=activate):
            result = verify.supervised(self.log, child, 5, launcher='Focus.app')
        self.assertEqual(result.stdout.strip(), 'x' * 262144)
        self.assertIn('helper success', Path(self.log.name).read_text())

    def test_replay_requires_a_single_clean_host_summary(self):
        summary = 'Replayed 100 traces (video_host) leaks=0 bad_frees=0'
        def attempt(text, code=0):
            result = subprocess.CompletedProcess([], code, '[ok] No violation found\n' + text + '\n')
            with patch.object(verify, 'supervised', return_value=result):
                verify.run(self.log, ['test'], RAVEN_RUNNER=verify.PKG+'/replay')
        attempt(summary)
        for invalid in ('', 'Replayed 100 traces', summary.replace('100', '99'),
                        summary.replace('video_host', 'other'), summary.replace('leaks=0', 'leaks=1'),
                        summary.replace('bad_frees=0', 'bad_frees=1'), summary+'\n'+summary,
                        'Replayed 1 traces\n'+summary):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                attempt(invalid)
        with self.assertRaises(ValueError):
            attempt(summary, 1)

    def test_marker_and_status(self):
        for code, text in ((1, 'ok'), (0, ''), (0, 'not ok')):
            with patch.object(verify, 'supervised', return_value=subprocess.CompletedProcess([], code, text)):
                with self.assertRaises(ValueError):
                    verify.run(self.log, ['test'], '^ok$')


if __name__ == '__main__':
    unittest.main()
