"""Exercise evidence admission without invoking Odin or accepting old logs."""
import json
import os
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from raven_workflow import scratch_run

from evidence import GROUPS, audit, snapshot, unchanged


class Evidence(unittest.TestCase):
    def setUp(self):
        directory = scratch_run()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name).resolve()
        self.log = self.base / "document-host-test" / "commands.log"
        self.log.parent.mkdir()
        self.report = dict(status="complete", pending=[], passed=sorted(GROUPS),
                           log=str(self.log), commands=8)

    def report_text(self, **changes):
        text = "".join(f"exit 0 (expected 0) in 1.0s [end of command]\n"
                       f"tests -o:{mode}: 42 tests; vectors ('876', '628', '2304')\n"
                       for mode in ("none", "speed"))
        for model, count in (("input", 110), ("publication", 117), ("interaction", 104)):
            for mode in ("none", "speed"):
                text += (f"$ {self.log.parent}/replay-clean-{mode} --model {model} trace.json\n"
                         f"Replayed {count} traces (document_host_{model}) leaks=0 bad_frees=0\n"
                         "exit 0 (expected 0) in 1.0s [end of command]\n")
        text += json.dumps({**self.report, **changes}, indent=2) + "\n"
        self.log.write_text(text)
        return text

    def test_edit_restore_add_delete_and_redirect(self):
        folder = self.base / "src"
        folder.mkdir()
        source = folder / "main.odin"
        source.write_text("package main")
        facade = folder / "import"
        facade.symlink_to("main.odin")
        def capture():
            return snapshot(self.base, ("src",))
        original = capture()
        (folder / ".raven").mkdir()
        (folder / ".raven" / "log").write_text("new evidence")
        unchanged(original, capture())
        source.write_text("changed")
        with self.assertRaisesRegex(ValueError, "main.odin"):
            unchanged(original, capture())
        source.write_text("package main")
        with self.assertRaisesRegex(ValueError, "main.odin"):
            unchanged(original, capture())
        restored = capture()
        facade.unlink()
        facade.symlink_to("other")
        with self.assertRaisesRegex(ValueError, "import"):
            unchanged(restored, capture())
        missing = capture()
        source.unlink()
        with self.assertRaisesRegex(ValueError, "main.odin"):
            unchanged(missing, capture())
        with self.assertRaisesRegex(ValueError, "main.odin"):
            unchanged(capture(), missing)

    def test_command_status(self):
        for code, expected in [(0, "nonzero"), (1, "0"), (-9, "nonzero"), (1, "nonzero")]:
            text = self.report_text().replace("exit 0 (expected 0)", f"exit {code} (expected {expected})", 1)
            self.log.write_text(text)
            if (code, expected) == (1, "nonzero"):
                audit(self.base, set(), text)
            else:
                with self.assertRaisesRegex(ValueError, "unexpected command status"):
                    audit(self.base, set(), text)

    def test_rejects_duplicate_manifest_fields_and_log_aliases(self):
        text = self.report_text().replace('"status": "complete"', '"status": "failed", "status": "complete"')
        self.log.write_text(text)
        with self.assertRaisesRegex(ValueError, "duplicate manifest field"):
            audit(self.base, set(), text)
        text = self.report_text()
        os.link(self.log, self.log.parent / "alias")
        with self.assertRaisesRegex(ValueError, "fresh commands.log"):
            audit(self.base, set(), text)

    def test_current_log_only(self):
        text = self.report_text()
        audit(self.base, set(), text)
        with self.assertRaises(ValueError):
            audit(self.base, {self.log.parent}, text)
        with self.assertRaises(ValueError):
            audit(self.base, set(), text + "trailing output")
        self.log.write_text("different")
        with self.assertRaises(ValueError):
            audit(self.base, set(), text)

    def test_requires_two_complete_runs_per_model(self):
        for model in ("input", "publication", "interaction"):
            text = self.report_text().replace(f"document_host_{model}) leaks=0", f"document_host_{model}) leaks=1", 1)
            self.log.write_text(text)
            with self.assertRaisesRegex(ValueError, "missing replay evidence"):
                audit(self.base, set(), text)

    def test_rejects_duplicate_mode_and_missing_input_witnesses(self):
        for old, new in [("replay-clean-speed", "replay-clean-none"),
                         ("trace.json", "different.json"),
                         ("Replayed 110", "Replayed 106"),
                         ("--model publication", "--model input")]:
            text = self.report_text().replace(old, new, 1)
            self.log.write_text(text)
            with self.subTest(old=old), self.assertRaisesRegex(ValueError, "missing replay evidence"):
                audit(self.base, set(), text)

    def test_partial_and_missing(self):
        for changes in [dict(status="partial"), dict(pending=["replay"]), dict(skipped=["lean"]),
                        dict(commands=3), dict(passed=None), dict(passed=sorted(GROUPS) + ["lean"]),
                        *(dict(passed=sorted(GROUPS - {name})) for name in GROUPS)]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                audit(self.base, set(), self.report_text(**changes))


if __name__ == "__main__":
    unittest.main()
