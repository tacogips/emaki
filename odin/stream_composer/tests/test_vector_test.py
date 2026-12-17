"""Negative controls for the Lean vector to Odin assertion adapter."""
import importlib.util
from pathlib import Path
import unittest

TOOL = Path(__file__).resolve().parents[1] / 'tools/vector_test.py'
spec = importlib.util.spec_from_file_location('vector_test', TOOL)
vector_test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vector_test)
control_spec = importlib.util.spec_from_file_location('check_vectors', TOOL.parent / 'check_vectors.py')
check_vectors = importlib.util.module_from_spec(control_spec)
control_spec.loader.exec_module(check_vectors)


class VectorAdapterTests(unittest.TestCase):
    def test_clean_test_requires_one_exact_inventory_and_no_diagnostics(self):
        good = 'Finished 1 test in 1ms. The test was successful.\n'
        self.assertTrue(check_vectors.clean_test(good))
        for output in (good + good, good + 'warning: cache\n',
                       good + 'error: ignored\n',
                       good + 'Finished 2 tests in 1ms. 1 test failed.\n',
                       good + 'Finished 2 tests in 1ms. The tests were successful.\n',
                       'Finished 2 tests in 1ms. The tests were successful.\n'):
            self.assertFalse(check_vectors.clean_test(output))

    def test_mutant_requires_exact_failures_and_status(self):
        summary = 'Finished 1 test in 1ms. The test failed.\n'
        failures = ''.join('[ERROR] --- [time] [vectors_test.odin:15:test_lean_vectors()] submit_gate %d\n' % n for n in (9, 10, 11))
        failures += ' - decisions.test_lean_vectors  submit_gate 9\n'
        expected = ['submit_gate 9', 'submit_gate 10', 'submit_gate 11']
        self.assertTrue(check_vectors.mutant_detected(summary + failures, 1, expected))
        for output, status in ((summary + failures, 0), (summary, 1),
                               (summary + failures + 'warning: bad\n', 1),
                               (summary + failures + failures, 1),
                               ('compiler error\n', 1)):
            self.assertFalse(check_vectors.mutant_detected(output, status, expected))

    def test_geometry_and_retirement_controls_reject_unrelated_failures(self):
        for name, indices in (('split', (1, 3, 4)), ('retire', (26, 30))):
            expected = [f'{name} {index}' for index in indices]
            output = 'Finished 1 test in 1ms. The test failed.\n'
            output += ''.join(f'[ERROR] [vectors_test.odin:15:test_lean_vectors()] {item}\n' for item in expected)
            output += f' - decisions.test_lean_vectors  {expected[0]}\n'
            with self.subTest(name=name):
                self.assertTrue(check_vectors.mutant_detected(output, 1, expected))
                self.assertFalse(check_vectors.mutant_detected(output.replace(expected[-1], 'unrelated'), 1, expected))
                self.assertFalse(check_vectors.mutant_detected(output, 0, expected))

    def test_rejects_out_of_range_enum_results(self):
        for name, values in (
            ('submit_gate', [1, 0, 1, 3]),
            ('settle_submit', [1, 0, 3]),
            ('retire', [1, 1, 1, 1, 1, 3]),
        ):
            with self.subTest(name=name), self.assertRaises(ValueError):
                vector_test.assertion(name, values)

    def test_rejects_invalid_boolean_and_split_overflow(self):
        with self.assertRaises(ValueError):
            vector_test.assertion('live', [2, 1, 1, 1])
        with self.assertRaises(ValueError):
            vector_test.assertion('split', [2**32, 0, 0])

    def test_rejects_incomplete_unknown_and_misindexed_rows(self):
        for source in ('', 'unknown\t0\t1', 'live\t1\t1\t1\t1\t1'):
            with self.subTest(source=source), self.assertRaises(ValueError):
                vector_test.generate(source)

    def test_rejects_repeated_boundary_with_valid_index(self):
        rows = []
        for name, cases in vector_test.INPUTS.items():
            fields = vector_test.SCHEMA[name][1]
            for index, inputs in enumerate(cases):
                values = list(inputs) + [0] * (fields - len(inputs))
                rows.append('\t'.join(map(str, (name, index, *values))))
        vector_test.generate('\n'.join(rows))
        # Keep the index and result schema valid while replacing the maximum ID
        # input with the previous case; counts alone would accept this drift.
        target = next(i for i, row in enumerate(rows) if row.startswith('issue\t3\t'))
        rows[target] = rows[target].replace(str(vector_test.MAX64), str(vector_test.MAX64 - 1), 1)
        with self.assertRaisesRegex(ValueError, 'unexpected inputs'):
            vector_test.generate('\n'.join(rows))


if __name__ == '__main__':
    unittest.main()
