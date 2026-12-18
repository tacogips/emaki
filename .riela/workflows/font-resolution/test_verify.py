"""Exercise proof admission without accepting or modifying production evidence."""
import contextlib
import io
import json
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

    def test_standalone_isolated_and_exit_status(self):
        base = self.root / '.raven'
        base.mkdir()
        files = [base / ('font-resolution-' + suffix)
                 for suffix in ('contract.json', 'prove.log', 'verify.log')]
        for path in files:
            path.write_text('preserved')
        output = io.StringIO()
        with patch.object(verify, 'prepare_raven', return_value=(base, 'built')), \
             patch.object(verify, 'run') as run, contextlib.redirect_stdout(output):
            self.assertEqual(verify.cli(['--standalone']), 0)
            result = json.loads(output.getvalue())
            self.assertTrue(result['passed'])
            self.assertEqual(Path(result['log']).parent.parent, base)
            commands = [call.args[1] for call in run.call_args_list]
            self.assertEqual(commands[0][1:3], ['lean', 'prove'])
            self.assertEqual(commands[-3][1:3], ['quint', 'test'])
            self.assertEqual(commands[-2], ['mise', 'run', 'test:rich-layout'])
            self.assertIn(verify.PKG + '/controls.py', commands[-1])
            run.side_effect = ValueError('failed proof')
            self.assertEqual(verify.cli(['--standalone']), 1)
            self.assertFalse(json.loads(output.getvalue().splitlines()[-1])['passed'])
        self.assertEqual([p.read_text() for p in files], ['preserved'] * 3)

    def test_invalid_cli_never_touches_logs(self):
        with patch.object(verify, 'prepare_raven') as build, contextlib.redirect_stderr(io.StringIO()):
            for args in (['--standalone', '--prove'], ['--prove'] * 2, ['--unknown']):
                self.assertEqual(verify.cli(args), 2)
            build.assert_not_called()

    def test_proof_must_be_current(self):
        with patch.object(verify, 'run') as run:
            with self.assertRaises(FileNotFoundError):
                verify.verify(self.root, self.log, False)
            verify.verify(self.root, self.log, True)
            self.assertEqual(run.call_count, 2)
            verify.verify(self.root, self.log, False)
            for name in verify.DESIGN:
                path = self.pkg / name
                path.write_text('changed')
                with self.assertRaisesRegex(ValueError, 'contract changed'):
                    verify.verify(self.root, self.log, False)
                path.write_text(name)
            run.side_effect = ValueError('proof failed')
            with self.assertRaisesRegex(ValueError, 'proof failed'):
                verify.verify(self.root, self.log, True)
            self.assertFalse((self.root / 'font-resolution-contract.json').exists())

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
