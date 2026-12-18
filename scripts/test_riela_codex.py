import json
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

from riela_codex import prepare, write
from riela_codex_followup import TASKS, VERIFY, generate
from run_riela_codex import check_models, scratch

ROOT = Path(__file__).resolve().parents[1]


class CodexProfile(unittest.TestCase):
    def setUp(self):
        work = scratch(ROOT)
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_external_root_resolved_before_codex(self):
        alias = self.root / 'alias'
        alias.symlink_to(self.root, target_is_directory=True)
        with patch.dict(os.environ, ODIN_BUILD_ROOT=str(alias)):
            with scratch(ROOT) as path:
                self.assertEqual(Path(path), Path(path).resolve())
                self.assertTrue(Path(path).parent.name.startswith(ROOT.name + '-'))
            self.assertFalse(Path(path).exists())

    def test_source_unchanged_and_commands_preserved(self):
        src = ROOT / '.riela/workflows/terminal-emphasis'
        old = (src / 'nodes/node-review.json').read_bytes()
        dest = prepare(src, self.root)
        check_models(dest)
        self.assertEqual((src / 'nodes/node-review.json').read_bytes(), old)
        for name in ('verify', 'accepted'):
            node = f'nodes/node-{name}.json'
            self.assertEqual((src / node).read_bytes(), (dest / node).read_bytes())

    def test_followups_use_only_codex(self):
        for repo in TASKS:
            check_models(self.root / generate(repo, self.root))

    def test_foreign_model_or_approval_bypass_rejected(self):
        dest = self.root / generate('soko', self.root)
        node = dest / 'nodes/node-review.json'
        data = json.loads(node.read_text())
        write(node, dict(data, model='other'))
        with self.assertRaises(ValueError):
            check_models(dest)
        write(node, dict(data, effort='high'))
        with self.assertRaisesRegex(ValueError, 'medium'):
            check_models(dest)
        write(node, data)
        graph = dest / 'workflow.json'
        data = json.loads(graph.read_text())
        review = next(s for s in data['steps'] if s['id'] == 'review')
        review['transitions'][1]['toStepId'] = 'accepted'
        write(graph, data)
        with self.assertRaises(ValueError):
            check_models(dest)

    def test_command_exit_determines_pass(self):
        for code in (0, 1, 124):
            result = subprocess.check_output([sys.executable, '-c', VERIFY, str(self.root),
                       sys.executable, '-c', f'print("passed");raise SystemExit({code})'],
                       env=dict(os.environ, TMPDIR=str(self.root)), text=True)
            data = json.loads(result)
            self.assertEqual(data['passed'], code == 0)
            self.assertEqual(data['exitCode'], code)
            self.assertEqual(Path(data['log']).read_text(), 'passed\n')


if __name__ == '__main__':
    unittest.main()
