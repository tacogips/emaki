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

    @patch.object(verify.foreground, 'build')
    @patch.object(verify, 'check_live')
    def test_proof_must_be_current(self, live, build):
        with patch.object(verify, 'run') as run:
            with self.assertRaises(FileNotFoundError):
                verify.verify(self.root, self.log, False)
            verify.verify(self.root, self.log, True)
            self.assertEqual(run.call_count, 2)
            verify.verify(self.root, self.log, False)
            self.assertEqual(build.call_count, 1)
            self.assertEqual([str(Path(*call.args[2].parts[-2:])) for call in live.call_args_list],
                             ['none/workspace', 'speed/workspace'])
            for name in verify.DESIGN:
                path = self.pkg / name
                path.write_text('changed')
                with self.assertRaisesRegex(ValueError, 'contract changed'):
                    verify.verify(self.root, self.log, False)
                path.write_text(name)
            run.side_effect = ValueError('proof failed')
            with self.assertRaisesRegex(ValueError, 'proof failed'):
                verify.verify(self.root, self.log, True)
            self.assertFalse((self.root / 'workspace-host-contract.json').exists())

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

    def test_native_validation(self):
        ok = "Metal API Validation Enabled\nWORKSPACE_HOST_CONSUMER_OK\n"
        for text in (ok, ok.splitlines()[1], ok + "GPU fault", ok + ok, ok + "Failed assertion"):
            with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 0, text)):
                args = self.log, ["odin", "run"], "^WORKSPACE_HOST_CONSUMER_OK$"
                if text == ok:
                    verify.run(*args)
                else:
                    with self.assertRaises(ValueError):
                        verify.run(*args)

    def test_live_evidence(self):
        ok = b'WORKSPACE_LIVE_OK panes=5 submitted=9 finished=9 failed=0 released=5\n'
        validation = b"""2026-12-20 01:02:03.456 workspace[123:456] Metal API Validation Enabled
workspace interaction passed for Code
workspace interaction passed for Document
workspace IME rejected stale queries during pinned blur and resize, then recovered
workspace IME passed mark, replace, cancel, commit, undo and malformed UTF-16
workspace interaction passed for Rich
workspace interaction passed for Draw
workspace Diagram Space Up passed immediate, deferred, unmatched forwarding, nested duplicate mouse Up and fresh press
workspace interaction passed for Diagram
"""
        for code, out, err in [(0, ok, validation), (1, ok, validation), (0, ok, b''),
                               (0, ok, validation.splitlines(keepends=True)[0]),
                               (0, ok, validation.replace(b"nested duplicate mouse Up", b"missing")),
                               (0, ok + ok, validation), (0, ok, validation + b'GPU fault'),
                               (0, ok.replace(b'finished=9', b'finished=8'), validation),
                               (0, ok.replace(b'released=5', b'released=4'), validation)]:
            result = subprocess.CompletedProcess([], code, out, err)
            with patch.object(verify.foreground, 'run', return_value=result):
                if (code, out, err) == (0, ok, validation):
                    verify.check_live(self.log, None, 'test')
                else:
                    with self.assertRaises(ValueError):
                        verify.check_live(self.log, None, 'test')

    def test_marker_and_status(self):
        for code, text in ((1, 'ok'), (0, ''), (0, 'not ok')):
            with patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], code, text)):
                with self.assertRaises(ValueError):
                    verify.run(self.log, ['test'], '^ok$')


if __name__ == '__main__':
    unittest.main()
