"""Regression checks for the emphasis gate's evidence parsers.

Run from the repository root: python -B -m unittest discover -s odin/terminal/emphasis -p test_check.py
"""

import unittest

import check


class FinishedTests(unittest.TestCase):
    def test_singular_success_from_missing_invalidation_baseline(self):
        output = "Finished 1 test in 283.536ms. The test was successful.\n"
        self.assertEqual(check.finished(output, "baseline", 1), 1)

    def test_plural_success(self):
        self.assertEqual(check.finished("Finished 2 tests in 1ms. All tests were successful.\n", "view", 2), 2)

    def test_rejects_wrong_or_zero_count_and_memory_errors(self):
        output = "Finished 1 test in 1ms. The test was successful.\n"
        for text, count in ((output, 2), (output, 0), (output + "bad free\n", 1), ("", 1)):
            with self.subTest(text=text, count=count), self.assertRaises(check.Fail):
                check.finished(text, "baseline", count)

    def test_rejects_contradictory_test_summaries(self):
        success = "Finished 1 test in 1ms. The test was successful.\n"
        failure = "Finished 1 test in 1ms. 1 test failed.\n"
        for output in (success + failure, failure + success, success + success):
            with self.subTest(output=output), self.assertRaises(check.Fail):
                check.finished(output, "baseline", 1)

    def test_rejects_singular_plural_mismatch(self):
        cases = (
            ("Finished 1 tests in 1ms. All tests were successful.\n", 1),
            ("Finished 2 test in 1ms. The test was successful.\n", 2),
        )
        for output, count in cases:
            with self.subTest(output=output), self.assertRaises(check.Fail):
                check.finished(output, "baseline", count)


class WorkEvidenceTests(unittest.TestCase):
    cold = "EMPHASIS_WORK phase=cold scale=1 rows=4 all=4 raster=4 upload=4 sprites=4 draws=4 max_draws_per_row=1 retired=0 shaped=4"
    warm = "EMPHASIS_WORK phase=warm scale=1 rows=4 all=4 raster=0 upload=0 sprites=0 draws=4 max_draws_per_row=1 retired=0 shaped=0"
    rescale = "EMPHASIS_WORK phase=rescale scale=2 rows=4 all=4 raster=4 upload=4 sprites=4 draws=4 max_draws_per_row=1 retired=4 shaped=0"

    def test_route_evidence(self):
        work = check.parse_work('\n'.join((self.cold, self.warm, self.rescale)), 'work')
        lines = [f"EMPHASIS_ROUTES phase={phase} styled={n} emphasized={n} raster_failed=0 upload_failed=0"
                 for phase, n in (("cold", 2), ("warm", 0), ("rescale", 2))]
        valid = "\n".join(lines)
        self.assertEqual(check.parse_routes(valid, work, 'routes')["cold"]["emphasized"], 2)
        for bad in (valid + "\n" + lines[0], valid + "bad", "\n".join(lines[:-1]),
                    valid.replace("upload_failed=0", "upload_failed=1"),
                    valid.replace("raster_failed=0", "raster_failed=1"),
                    valid.replace("styled=0", "styled=1"),
                    valid.replace("styled=2 emphasized=2", "styled=4 emphasized=0"),
                    valid.replace("styled=2 emphasized=2", "styled=1 emphasized=3", 1)):
            with self.subTest(text=bad), self.assertRaises(check.Fail):
                check.parse_routes(bad, work, 'routes')

    def test_valid_report(self):
        self.assertEqual(set(check.parse_work('\n'.join((self.cold, self.warm, self.rescale)), 'work')), {'cold', 'warm', 'rescale'})

    def test_rejects_disappearing_warm_rows(self):
        warm = self.warm.replace('rows=4', 'rows=3').replace('draws=4', 'draws=3')
        with self.assertRaises(check.Fail):
            check.parse_work('\n'.join((self.cold, warm, self.rescale)), 'work')

    def test_rejects_wrong_rescale_and_duplicate_phase(self):
        for lines in ((self.cold, self.warm, self.rescale.replace('scale=2', 'scale=1')),
                      (self.cold, self.warm, self.warm, self.rescale)):
            with self.subTest(lines=lines), self.assertRaises(check.Fail):
                check.parse_work('\n'.join(lines), 'work')

    def test_rejects_malformed_extra_work_record(self):
        # A damaged or truncated second record must not disappear merely because
        # the complete first record already satisfies the expected phase set.
        for extra in ('EMPHASIS_WORK phase=warm scale=1 rows=4',
                      self.warm.replace('upload=0', 'upload=oops')):
            with self.subTest(extra=extra), self.assertRaises(check.Fail):
                check.parse_work('\n'.join((self.cold, self.warm, self.rescale, extra)), 'work')

    def test_rejects_trailing_garbage_on_work_record(self):
        with self.assertRaises(check.Fail):
            check.parse_work('\n'.join((self.cold + ' corrupted', self.warm, self.rescale)), 'work')

    def test_rejects_inconsistent_counters_in_each_phase(self):
        cases = (
            (self.cold.replace('upload=4', 'upload=3'), self.warm, self.rescale),
            (self.cold, self.warm.replace('raster=0', 'raster=1'), self.rescale),
            (self.cold, self.warm, self.rescale.replace('retired=4', 'retired=3')),
            (self.cold, self.warm, self.rescale.replace('rows=4', 'rows=3').replace('draws=4', 'draws=3')),
        )
        for lines in cases:
            with self.subTest(lines=lines), self.assertRaises(check.Fail):
                check.parse_work('\n'.join(lines), 'work')


class VectorTests(unittest.TestCase):
    def test_requires_complete_unique_keys_and_rgb(self):
        rows = [f"{i:03b}.{kind} 1 0 0 0 0 0"
                for i in range(8) for kind in ("fg", "x", "black", "white")]
        self.assertEqual(check.parse_rows("\n".join(rows), "valid"), sorted(rows))
        for broken in (rows[:-1], rows + ["junk"], rows[:-1] + rows[:1],
                       rows[:-1] + [rows[-1].replace("white", "missing")],
                       rows[:-1] + [rows[-1][:-2]]):
            with self.subTest(last=broken[-1]), self.assertRaises(check.Fail):
                check.parse_rows("\n".join(broken), "broken")


if __name__ == '__main__':
    unittest.main()
