"""Negative controls for the Lean vector to Odin assertion adapter."""
import importlib.util
from pathlib import Path
import unittest

TOOL = Path(__file__).resolve().parents[1] / 'tools/vector_test.py'
spec = importlib.util.spec_from_file_location('vector_test', TOOL)
vector_test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(vector_test)


class VectorAdapterTests(unittest.TestCase):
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
