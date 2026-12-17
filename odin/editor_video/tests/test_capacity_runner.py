"""Independent controls for capacity trace validation and runner failures."""
import copy
import importlib.util
import io
from contextlib import redirect_stdout, redirect_stderr
from pathlib import Path
import types
import unittest
from unittest import mock

spec = importlib.util.spec_from_file_location("capacity_check", Path(__file__).resolve().parents[1] / "check.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)


class CapacityRunnerTests(unittest.TestCase):
    def test_trace_baseline_mutants_and_restored_control(self):
        rows = [dict(op="init", live=0, draining=0, accepted=False),
                dict(op="admit", live=1, draining=0, accepted=True),
                dict(op="admit", live=2, draining=0, accepted=True),
                dict(op="revoke", live=1, draining=1, accepted=True),
                dict(op="admit", live=1, draining=1, accepted=False),
                dict(op="retire", live=1, draining=0, accepted=True),
                dict(op="admit", live=2, draining=0, accepted=True)]
        for row in rows:
            for field in ("live", "draining"):
                row[field] = {"#bigint": str(row[field])}
        check.validate_capacity_trace({"states": rows}, 6)
        for index, field, value in ((4, "accepted", True), (3, "draining", {"#bigint": "0"}),
                                    (5, "op", "admit"), (1, "live", True)):
            mutant = copy.deepcopy(rows)
            mutant[index][field] = value
            with self.subTest(index=index, field=field), self.assertRaises(ValueError):
                check.validate_capacity_trace({"states": mutant}, 6)
        with self.assertRaises(ValueError):
            check.validate_capacity_trace({"states": rows[:-1]}, 6)
        check.validate_capacity_trace({"states": rows}, 6)

    def test_runner_rejects_failure_missing_summary_and_missing_traces(self):
        good = "ok drainingOccupiesCapacity passed 1 test(s)\n1 passing\n"
        for output, code in ((good, 1), ("1 passing\n", 0), (good, 0)):
            with self.subTest(output=output, code=code), mock.patch.object(
                    check.subprocess, "run", return_value=types.SimpleNamespace(stdout=output, returncode=code)):
                with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
                    self.assertFalse(check.capacity_model())


if __name__ == "__main__":
    unittest.main()
