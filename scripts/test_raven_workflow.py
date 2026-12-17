"""Exercise bootstrap failure before any verification log can be opened."""
from contextlib import redirect_stdout
import io
import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import raven_workflow as workflow


class WorkflowStorage(unittest.TestCase):
    def test_storage_precedes_output(self):
        for code in (0, 1):
            with self.subTest(code=code), workflow.scratch_run() as directory:
                previous = Path.cwd()
                try:
                    os.chdir(directory)
                    output = io.StringIO()
                    with patch("subprocess.run", return_value=subprocess.CompletedProcess(
                            [], code, stdout="", stderr="setup refused" if code else "")) as run, \
                            redirect_stdout(output), self.assertRaises(SystemExit):
                        workflow.prepare_storage()
                    self.assertEqual(run.call_args.args[0], ["mise", "run", "builds:prepare"])
                    self.assertIs(json.loads(output.getvalue())["passed"], False)
                    self.assertFalse(Path(".raven").exists())
                finally:
                    os.chdir(previous)

    def test_shared_home_is_not_a_scratch_directory(self):
        with workflow.scratch_run() as directory:
            home = Path(directory) / "with spaces"
            home.mkdir()
            def run(command, **kwargs):
                self.assertEqual(command, ["mise", "run", "builds:prepare"])
                Path(".raven").symlink_to(home, target_is_directory=True)
                return subprocess.CompletedProcess(command, 0)

            previous = Path.cwd()
            try:
                os.chdir(directory)
                with patch("subprocess.run", run):
                    workflow.prepare_storage()
                self.assertTrue(Path(".raven").samefile(home))
                with workflow.scratch_run() as other:
                    self.assertNotEqual(directory, other)
                    self.assertEqual(Path(other).parent, home.parent.parent)
                self.assertTrue(home.is_dir())
            finally:
                os.chdir(previous)

    def test_invalid_home_response(self):
        for answer in ("", "relative", "/one\n/two\n", __file__):
            with self.subTest(answer=answer), patch("subprocess.run", side_effect=[
                subprocess.CompletedProcess([], 0, stdout="built"),
                subprocess.CompletedProcess([], 0, stdout=answer),
            ]), self.assertRaises(ValueError):
                workflow.prepare_raven()
