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
        with patch.object(verify, 'run') as run:
            with self.assertRaises(FileNotFoundError):
                verify.verify(self.root, self.log, False)
            verify.verify(self.root, self.log, True)
            self.assertEqual(run.call_count, 2)
            with self.assertRaisesRegex(FileNotFoundError, 'pairs.json'):
                verify.verify(self.root, self.log, False)
            def fake_checker(log, command, *args, **kwargs):
                if command[0] == 'python':
                    (Path(command[-1]) / 'pairs.json').write_text('[]')
            run.side_effect = fake_checker
            with self.assertRaisesRegex(ValueError, 'incomplete row'):
                verify.verify(self.root, self.log, False)
            with patch.object(verify, 'require_pairs') as pairs:
                verify.verify(self.root, self.log, False)
                pairs.assert_called_once_with('[]')
            for name in verify.DESIGN:
                path = self.pkg / name
                path.write_text('changed')
                with self.assertRaisesRegex(ValueError, 'contract changed'):
                    verify.verify(self.root, self.log, False)
                path.write_text(name)
            run.side_effect = ValueError('proof failed')
            with self.assertRaisesRegex(ValueError, 'proof failed'):
                verify.verify(self.root, self.log, True)
            self.assertFalse((self.root / 'row-offsets-contract.json').exists())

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

    def test_marker_and_status(self):
        for code, text in ((1, 'ok'), (0, ''), (0, 'not ok')):
            with patch.object(subprocess, 'run', return_value=subprocess.CompletedProcess([], code, text)):
                with self.assertRaises(ValueError):
                    verify.run(self.log, ['test'], '^ok$')


if __name__ == '__main__':
    unittest.main()

class Comparisons(unittest.TestCase):
    def test_real_matrix_required(self):
        import json
        rows = [dict(build=b, case=c, start16=4, stops=4097, equal=True, bulk_called=True)
                for b in ('debug', 'speed')
                for c in ('ascii4096','nonzero','cjk','rtl','mixed','emoji','combining','styled')]
        verify.require_pairs(json.dumps(rows))
        for broken in (rows[:-1], rows + rows[:1], rows[8:]*2, [], {}):
            with self.assertRaises(ValueError):
                verify.require_pairs(json.dumps(broken))
        for i, change in [(0,dict(stops=4096)), (1,dict(start16=0)), (4,dict(equal=1)),
                          (15,dict(bulk_called=False)), (8,dict(stops=True))]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                verify.require_pairs(json.dumps(rows[:i] + [dict(rows[i], **change)] + rows[i+1:]))
