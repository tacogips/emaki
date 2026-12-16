"""Controls for the private bridge test verdict parser."""
import unittest
import contextlib
import io
import subprocess
from unittest import mock

from run import audit_protocol, check_output, run_test_command, test_inventory


class VerdictTests(unittest.TestCase):
    def test_required_inventory_cannot_shrink_or_duplicate(self):
        guard = "@(test)\nregion_guard_ownership_and_reentry :: proc(t: ^testing.T) {}\n"
        receipt = "@(test)\nregion_receipt_rejection_preserves_sibling :: proc(t: ^testing.T) {}\n"
        refusal = "@(test)\nregion_cancel_refusal_preserves_receipts :: proc(t: ^testing.T) {}\n"
        recovery = "@(test)\nregion_import_failure_recovery :: proc(t: ^testing.T) {}\n"
        real = "@(test)\nregion_real_ticket_cancel_retry :: proc(t: ^testing.T) {}\n"
        self.assertEqual(test_inventory([guard, receipt, refusal, real, recovery]), 5)
        self.assertEqual(test_inventory([guard + receipt + refusal + real + recovery + "@(test)\nextra :: proc() {}\n"]), 6)
        for sources in ([guard, receipt, refusal, real], [guard, receipt, refusal, recovery],
                        [guard, refusal, real, recovery], [receipt, refusal, real, recovery],
                        [guard, receipt, refusal, real, recovery, guard],
                        [guard, receipt.replace("@(test)", "// @(test)"), refusal, real, recovery]):
            with self.subTest(sources=sources), self.assertRaises(ValueError):
                test_inventory(sources)

    def test_commented_or_quoted_declarations_do_not_count(self):
        guard = '@(test)\nregion_guard_ownership_and_reentry :: proc(t: ^testing.T) {}\n'
        receipt = '@(test)\nregion_receipt_rejection_preserves_sibling :: proc(t: ^testing.T) {}\n'
        refusal = '@(test)\nregion_cancel_refusal_preserves_receipts :: proc(t: ^testing.T) {}\n'
        recovery = '@(test)\nregion_import_failure_recovery :: proc(t: ^testing.T) {}\n'
        real = '@(test)\nregion_real_ticket_cancel_retry :: proc(t: ^testing.T) {}\n'
        for hidden in ('/*\n' + refusal + '*/',
                       '/* outer /* nested */\n' + refusal + '*/',
                       '`\n' + refusal + '`'):
            with self.subTest(hidden=hidden), self.assertRaises(ValueError):
                test_inventory([guard, receipt, hidden, real, recovery])
        self.assertEqual(test_inventory([guard, receipt, refusal, real, recovery, '/* ' + refusal + ' */']), 5)
        for broken in ('/* unfinished', '"unfinished'):
            with self.subTest(broken=broken), self.assertRaises(ValueError):
                test_inventory([guard, receipt, refusal, real, recovery, broken])

    def test_named_memory_and_validation_transcript(self):
        info = "[INFO ] --- [2026-12-16 10:32:17] "
        rows = [
            info + "Starting test runner with 1 thread.",
            info + "The random seed sent to every test is: 73.",
            info + "Memory tracking is enabled. Tests will log their memory usage when complete.",
            info + "< Final Mem/ Total Mem> <  Peak Mem> (#Free/Alloc) :: [package.test_name]",
            "2026-12-16 19:11:10.020 private-none[1:2] Metal API Validation Enabled",
            info + "< 0B/ 12B> < 12B> ( 1/ 1) :: video_source.a",
            info + "< 0B/ 0B> < 0B> ( 0/ 0) :: video_source.b",
            "Finished 2 tests in 1ms. All tests were successful.",
        ]
        names = {"video_source.a", "video_source.b"}
        good = "\n".join(rows)
        audit_protocol("", good, 0, names, "private-none")
        for bad in (good.replace("source.a", "source.b"), good.replace("source.a", "source.c"),
                    good.replace(" 1/ 1", " 0/ 1"), good.replace("0B/", "1B/"),
                    good.replace("private-none", "private-speed"), good.replace("73.", "72."),
                    good + "\nwarning", good + "\n" + rows[-1],
                    good + "\n" + rows[4],
                    "\n".join(rows[:5] + [rows[-1]] + rows[5:-1]),
                    good.replace("( 1/ 1)", "( 1/ 2)"),
                    *[good.replace(line, "") for line in rows]):
            with self.assertRaises(ValueError):
                audit_protocol("", bad, 0, names, "private-none")
        for stdout, status in (("unexpected stdout", 0), ("", 1), ("", False), ("", None)):
            with self.subTest(stdout=stdout, status=status), self.assertRaises(ValueError):
                audit_protocol(stdout, good, status, names, "private-none")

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

    def test_metal_validation_is_required_and_diagnostics_fail(self):
        success = "Finished 2 tests in 1ms. All tests were successful.\n"
        banner = "Metal API Validation Enabled\n"
        cases = ((success + banner, "", False),
                 (success, banner, False),
                 (success, "2026-12-16 16:59:14.788 private-none[40079:4775768] " + banner, False),
                 (success, "", True),
                 (success, "unexpected diagnostic " + banner, True),
                 (success, "2026-12-16 16:59:14.788 private-none[40079:4775768] warning " + banner, True),
                 (success + banner, "validation warning: bad resource\n", True),
                 (success + banner + "GPU fault\n", "", True),
                 (success, banner + "MTLDebugDevice invalid resource\n", True),
                 (success + banner, "command buffer error\n", True))
        for stdout, stderr, rejected in cases:
            result = subprocess.CompletedProcess(["odin"], 0, stdout, stderr)
            with self.subTest(stdout=stdout, stderr=stderr), \
                    mock.patch("run.subprocess.run", return_value=result), \
                    contextlib.redirect_stdout(io.StringIO()):
                if rejected:
                    with self.assertRaises(ValueError):
                        run_test_command(["odin"], ".", 2)
                else:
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
                                      ("diagnostic: " + success, 2, 0),
                                      (success.replace("successful.", "successful. extra"), 2, 0),
                                      (success, 2, None), (success, 2, False),
                                      (success + "memory leaked\n", 2, 0),
                                      (success + "bad free\n", 2, 0),
                                      (success + "panic\n", 2, 0)):
            with self.subTest(output=output, count=count, status=status):
                with self.assertRaises(ValueError):
                    check_output(output, count, status)


if __name__ == "__main__":
    unittest.main()
