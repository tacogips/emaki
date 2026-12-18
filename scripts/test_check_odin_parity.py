import unittest

from check_odin_parity import audit


class Inventory(unittest.TestCase):
    row = "- [x] `a.rs` → [code](odin/a/) · [tests](odin/a/a_test.odin) · [review](odin/a/review.md)"
    tracked = {"odin/a/a.odin", "odin/a/a_test.odin", "odin/a/review.md"}

    def test_open_row_does_not_claim_approval(self):
        self.assertEqual(audit(self.row + "\n- [ ] `b.rs`", {"a.rs", "b.rs"}, self.tracked), 1)

    def test_count_cannot_hide_an_omission(self):
        with self.assertRaisesRegex(ValueError, "duplicate entry") as caught:
            audit(self.row + "\n" + self.row, {"a.rs", "b.rs"}, self.tracked)
        self.assertIn("b.rs: absent from inventory", str(caught.exception))

    def test_invalid_references(self):
        for bad, error in [
            (self.row.replace("a.rs", "b.rs"), "absent from Rust tree"),
            (self.row.replace("a_test.odin", "gone.odin"), "missing tracked evidence"),
            (self.row.replace("[review]", "[notes]"), "no review link"),
            (self.row.split(" · [tests]")[0] + " · [review](odin/a/review.md)", "no test link"),
            (self.row.replace("[x]", "[?]"), "malformed inventory entry"),
        ]:
            with self.subTest(row=bad), self.assertRaisesRegex(ValueError, error):
                audit(bad, {"a.rs"}, self.tracked)

    def test_tests_alone_do_not_count_as_implementation(self):
        with self.assertRaisesRegex(ValueError, "no Odin implementation"):
            audit(self.row, {"a.rs"}, self.tracked - {"odin/a/a.odin"})


if __name__ == "__main__":
    unittest.main()
