import unittest
from unittest.mock import patch

import migration_sources as sources


class MigrationSources(unittest.TestCase):
    def test_body_only_and_multiple_concerns(self):
        body = "Title\nRestart after cancel\n復旧\n\n再起動\n".encode()
        row = sources.gate_row("app", "plan.md", body).split("\t")
        self.assertEqual(row[:3], ["app", "plan.md", "5"])
        concerns = dict(zip(sources.GATES, row[3:]))
        self.assertEqual(concerns["recovery"], "2-3,5")
        self.assertEqual(concerns["lifetime"], "2")
        self.assertEqual(concerns["scope"], "-")

    def test_visuals_retained_and_corrupt_text_rejected(self):
        for path in ("dashboard.png", "demo.mp4"):
            row = sources.gate_row("app", path, b"\x89PNG").split("\t")
            self.assertEqual(row, ["app", path, "visual"] + ["-"] * len(sources.GATES))
        with self.assertRaises(UnicodeDecodeError):
            sources.gate_row("app", "plan.md", b"\x89PNG")

    @patch("migration_sources.subprocess.check_output")
    def test_batch_framing(self, command):
        command.return_value = b"a blob 0\n\nb blob 3\nx\ny\n"
        self.assertEqual(list(sources.read_blobs(["git"], ["a", "b"])), [b"", b"x\ny"])
        for raw in (b"a missing\n", b"a blob 4\nx\n", b"a blob 0\n\nextra"):
            command.return_value = raw
            with self.assertRaises(ValueError):
                list(sources.read_blobs(["git"], ["a"]))


if __name__ == "__main__":
    unittest.main()
