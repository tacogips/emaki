"""Exercise evidence admission without invoking Odin or accepting old logs."""
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from raven_workflow import scratch_run

from evidence import GROUPS, audit


class Evidence(unittest.TestCase):
    def setUp(self):
        directory = scratch_run()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name).resolve()
        self.log = self.base / "document-view-test" / "commands.log"
        self.log.parent.mkdir()
        self.report = dict(status="complete", pending=[], skipped=[], passed=sorted(GROUPS),
                           log=str(self.log), commands=2)

    def report_text(self, *, modes=("none", "speed"), **changes):
        text = "".join(f"exit 0 (expected 0) in 1.0s [end of command]\n"
                       f"tests -o:{mode}: 42 tests; vectors ('876', '628', '2304')\n"
                       for mode in modes)
        text += json.dumps({**self.report, **changes}, indent=2) + "\n"
        self.log.write_text(text)
        return text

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

    def test_controls_off_requires_explicit_skip(self):
        modes = ("none",)
        passed = sorted(GROUPS - {"mutations"})
        text = self.report_text(modes=modes, skipped=["mutations"], passed=passed, commands=1)
        audit(self.base, set(), text, modes=modes, controls=False)
        for skipped, groups in (([], passed), (["mutations"], sorted(GROUPS))):
            text = self.report_text(modes=modes, skipped=skipped, passed=groups, commands=1)
            with self.assertRaises(ValueError):
                audit(self.base, set(), text, modes=modes, controls=False)

    def test_partial_and_missing(self):
        for changes in [dict(status="partial"), dict(pending=["replay"]), dict(skipped=["lean"]),
                        dict(commands=3), dict(passed=None),
                        *(dict(passed=sorted(GROUPS - {name})) for name in GROUPS)]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                audit(self.base, set(), self.report_text(**changes))


if __name__ == "__main__":
    unittest.main()
