"""Exercise proof admission without accepting or modifying production evidence."""
import subprocess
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

    def test_proof_must_be_current(self):
        with patch.object(verify, 'run') as run, patch.object(verify, 'live_window') as live:
            with self.assertRaises(FileNotFoundError):
                verify.verify(self.root, self.log, False)
            verify.verify(self.root, self.log, True)
            self.assertEqual(run.call_count, 2)
            verify.verify(self.root, self.log, False)
            self.assertEqual(live.call_count, 2)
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
                           (0, ok.replace("detached=1", "detached=0")), (0, ok + "\nGPU Fault")):
            with self.subTest(code=code, text=text), patch.object(
                    subprocess, "run", return_value=subprocess.CompletedProcess([], code, text)) as launch:
                if code == 0 and text == ok:
                    verify.live_window(self.log, "consumer")
                    self.assertEqual(launch.call_args.args[0], ["consumer", "--live"])
                    self.assertEqual(launch.call_args.kwargs["timeout"], 60)
                else:
                    with self.assertRaises(ValueError):
                        verify.live_window(self.log, "consumer")

    def test_consumer_requires_gpu_validation(self):
        ok = "Metal API Validation Enabled\nVIDEO_HOST_CONSUMER_OK\n"
        for status, output in ((0, ok), (1, ok), (0, "VIDEO_HOST_CONSUMER_OK\n"),
                               (0, ok + "Command buffer execution failed\n"),
                               (0, ok + "failed assertion\n")):
            result = subprocess.CompletedProcess([], status, output)
            with patch.object(subprocess, "run", return_value=result):
                args = (self.log, ["odin", "run", "consumer"], "^VIDEO_HOST_CONSUMER_OK$")
                if status == 0 and output == ok:
                    verify.run(*args)
                else:
                    with self.assertRaises(ValueError):
                        verify.run(*args)

    def test_marker_and_status(self):
        for code, text in ((1, 'ok'), (0, ''), (0, 'not ok')):
            with patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], code, text)):
                with self.assertRaises(ValueError):
                    verify.run(self.log, ['test'], '^ok$')


if __name__ == '__main__':
    unittest.main()
