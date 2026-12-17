import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from raven_workflow import scratch_run

from evidence import GROUPS, audit


class EvidenceTests(unittest.TestCase):
    def test_reject_partial_success(self):
        with scratch_run() as tmp:
            root = Path(tmp)
            with self.assertRaises(ValueError):
                audit(root, "exit 0")
            report = root / "complete.json"
            report.write_text(json.dumps(dict(passed=True, skipped=[])))
            for name in GROUPS:
                (root / (name + ".log")).write_text(f"$ test {name}\nexit 0\nPASS {name}\n")
            audit(root, "exit 0")
            for partial in ('GATE PASSED (partial)\nexit 0', '  "UNEXECUTED": [\n    "lean"\n  ]'):
                with self.assertRaisesRegex(ValueError, "partial"):
                    audit(root, partial)
            for name in GROUPS:
                p = root / (name + ".log")
                clean = p.read_text()
                for broken in ("", f"PASS {name}", clean[:-3], clean.replace("exit 0", "exit 1"), clean.replace("exit", "\0")):
                    p.write_text(broken)
                    with self.assertRaises(ValueError):
                        audit(root, "exit 0")
                p.write_text(clean)
            report.write_text(json.dumps(dict(passed=True, skipped=["lean"])))
            with self.assertRaises(ValueError):
                audit(root, "exit 0")


if __name__ == "__main__":
    unittest.main()
