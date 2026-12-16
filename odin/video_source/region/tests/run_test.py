"""Controls for the private bridge test verdict parser."""
import unittest
import contextlib
import io
import subprocess
from unittest import mock

from run import check_output, run_test_command, test_inventory


class VerdictTests(unittest.TestCase):
    def test_required_inventory_cannot_shrink_or_duplicate(self):
        guard = "@(test)\nregion_guard_ownership_and_reentry :: proc(t: ^testing.T) {}\n"
        receipt = "@(test)\nregion_receipt_rejection_preserves_sibling :: proc(t: ^testing.T) {}\n"
        self.assertEqual(test_inventory([guard, receipt]), 2)
        self.assertEqual(test_inventory([guard + receipt + "@(test)\nextra :: proc() {}\n"]), 3)
        for sources in ([guard], [receipt], [guard, receipt, guard],
                        [guard, receipt.replace("@(test)", "// @(test)")]):
            with self.subTest(sources=sources), self.assertRaises(ValueError):
                test_inventory(sources)

    def test_command_failure_evidence_is_retained(self):
        cases = ((subprocess.TimeoutExpired(["odin"], 900, output=b"partial out", stderr=b"partial err"),
                  ("partial out", "partial err", "exit: timeout")),
                 (OSError("cannot launch"), ("cannot launch", "exit: not started")))
        for error, expected in cases:
            output = io.StringIO()
            with self.subTest(error=error), mock.patch("run.subprocess.run", side_effect=error), \
                    contextlib.redirect_stdout(output), self.assertRaises(type(error)):
                run_test_command(["odin"], ".", 2)
            for item in expected + ("duration:", "argv:"):
                self.assertIn(item, output.getvalue())

    def test_stream_boundary_does_not_hide_failure(self):
        result = subprocess.CompletedProcess(["odin"], 0,
                    "Finished 2 tests in 1ms. All tests were successful.", "FAILED test\n")
        with mock.patch("run.subprocess.run", return_value=result), \
                contextlib.redirect_stdout(io.StringIO()), self.assertRaises(ValueError):
            run_test_command(["odin"], ".", 2)

    def test_system_diagnostic_does_not_mask_success(self):
        check_output("sysctlbyname for kern.hv_vmm_present failed with status -1\n"
                     "Finished 2 tests in 14ms. All tests were successful.\n", 2, 0)

    def test_rejects_missing_or_failed_evidence(self):
        success = "Finished 2 tests in 14ms. All tests were successful.\n"
        for output, count, status in ((success, 3, 0), (success, 2, 1),
                                      ("Finished 2 tests", 2, 0),
                                      (success + "FAILED test\n", 2, 0),
                                      (success + "[FAIL] test\n", 2, 0),
                                      (success + success, 2, 0),
                                      (success + "Finished 3 tests\n", 2, 0),
                                      (success + "All tests were successful\n", 2, 0),
                                      (success + "memory leaked\n", 2, 0),
                                      (success + "bad free\n", 2, 0),
                                      (success + "panic\n", 2, 0)):
            with self.subTest(output=output, count=count, status=status):
                with self.assertRaises(ValueError):
                    check_output(output, count, status)


if __name__ == "__main__":
    unittest.main()
