"""Independent counterexamples for decision-control failure attribution."""
import unittest

from decision_controls import matches_failure


class AttributionTest(unittest.TestCase):
    def test_exact_assertion_and_misattribution(self):
        for name, line in (("stale_focus", 12), ("wrong_visibility", 21), ("early_release", 34)):
            with self.subTest(name=name):
                valid = f"[ERROR] [/tmp/decision/controls_test.odin:{line}:{name}()] {name}"
                self.assertTrue(matches_failure(valid, name))
                for corrupted in (
                    valid.replace("controls_test.odin", "unrelated_test.odin"),
                    valid.replace(f":{line}:", ":999:"),
                    valid.replace(f"{name}()", "other()"),
                    valid + " extra",
                ):
                    self.assertFalse(matches_failure(corrupted, name), corrupted)


if __name__ == "__main__":
    unittest.main()
