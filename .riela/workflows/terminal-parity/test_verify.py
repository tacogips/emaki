import json
"""Regression checks for stale sources and incomplete terminal oracle logs."""
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import verify


class Inputs(unittest.TestCase):
    def test_verify_step_covers_serial_tasks_and_image_checks(self):
        graph = json.loads(Path(__file__).with_name("workflow.json").read_text())
        step = next(s for s in graph["steps"] if s["id"] == "verify")
        seconds = sum(map(verify.task_timeout, verify.GATES))
        seconds += len(verify.IMAGE_MODES) * verify.IMAGE_TIMEOUT
        self.assertGreater(step["timeoutMs"], seconds * 1000)
        self.assertGreater(graph["loop"]["budget"]["maxWallClockMs"], step["timeoutMs"])

    def test_changes_between_tasks(self):
        with tempfile.TemporaryDirectory(dir=".raven") as tmp:
            cwd = Path.cwd()
            os.chdir(tmp)
            try:
                Path("mise.toml").touch()
                folder = Path("odin/terminal")
                folder.mkdir(parents=True)
                src = folder / "session.odin"
                src.write_text("initial")
                with patch.object(verify.subprocess, "check_output", return_value="pin"):
                    saved = verify.inputs()
                    for change in ("rewrite", "remove", "add", "symlink"):
                        with self.subTest(change=change):
                            src.write_text("initial")
                            extra = folder / "new.odin"
                            extra.unlink(missing_ok=True)
                            verify.check_inputs(saved)
                            if change == "rewrite":
                                src.write_text("changed")
                            elif change == "remove":
                                src.unlink()
                            elif change == "add":
                                extra.touch()
                            else:
                                extra.symlink_to(src.name)
                            with self.assertRaisesRegex(ValueError, "inputs changed"):
                                verify.check_inputs(saved)
            finally:
                os.chdir(cwd)

    def test_vector_counts(self):
        rows = [f"{label}{mode} matched {count} Lean decisions"
                for mode in ("none", "speed")
                for label, count in (("HopCells ", 3072), ("Parity ", 6561), ("Parity ", 243),
                                     ("Parity tied-", 102), ("Parity revision-", 12), ("Parity row-", 4096))]
        verify.validate_vectors("\n".join(rows))
        for row in rows:
            for invalid in (rows + [row], [other for other in rows if other != row]):
                with self.assertRaisesRegex(ValueError, "boundary comparison"):
                    verify.validate_vectors("\n".join(invalid))


class TrackedImages(unittest.TestCase):
    def test_requires_the_instrumented_path(self):
        evidence = [
            "Metal API Validation Enabled", "Memory tracking is enabled.",
            "EMPTY_ROW_IMAGES created=4 retired=2 released=4",
            "Finished 1 test in 45ms. The test was successful.",
        ]
        valid = "\n".join(evidence)
        verify.validate_tracked(valid)
        for invalid in [valid.replace("released=4", "released=3"),
                        valid.replace("retired=2", "retired=0"),
                        valid.replace("created=4", "created=2"), valid + "\n" + evidence[2],
                        *[valid.replace(line, "") for line in evidence]]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                verify.validate_tracked(invalid)


class FinalEvidence(unittest.TestCase):
    def test_evidence_from_both_build_modes_and_each_control(self):
        for task in ("verify:terminal-view-replay", "verify:terminal-host-replay",
                     "verify:terminal-sensitivity", "test"):
            lines = verify.GATES[task]
            verify.validate(task, "\n".join(lines), 0)
            for line in lines:
                with self.assertRaises(ValueError):
                    verify.validate(task, "\n".join(x for x in lines if x != line), 0)
                if task != "test":
                    with self.assertRaises(ValueError):
                        verify.validate(task, "\n".join((*lines, line)), 0)


if __name__ == "__main__":
    unittest.main()
