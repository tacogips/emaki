import unittest

from run import ARMS, execution_env, read, summarize


class BenchEvidence(unittest.TestCase):
    def test_validation_environment_is_isolated(self):
        inherited = {"MTL_DEBUG_LAYER": "1", "PATH": "example"}
        self.assertEqual(execution_env(inherited, "true"), inherited)
        self.assertEqual(execution_env(inherited, "false"), {"PATH": "example"})
        self.assertEqual(inherited["MTL_DEBUG_LAYER"], "1")
        with self.assertRaises(ValueError):
            execution_env(inherited, "invalid")

    def setUp(self):
        self.lines = [
            "DEVICE Fixture pitch=5120 queue=1 depth=1 coverage=921600,921600,518400 counters=true",
            "AUDIT wrappers=2379 released=2379 calls=0 temp=0",
            "MEMORY device_rss before=[10, 12] peak=[11, 18] drained=[5, 9]",
        ]
        self.lines.extend(
            f"FRAME {r} {arm} {i} 1 2 {(i+3)*(a+1)}"
            for r in range(6) for a, arm in enumerate(ARMS) for i in range(120)
        )

    def test_nearest_rank_and_pairing(self):
        report = summarize(read("\n".join(self.lines), "true")[2])
        for row in report.values():
            self.assertEqual(row["Legacy"]["cycle"]["p50_ns"], 62)
            self.assertEqual(row["Legacy"]["cycle"]["p95_ns"], 116)
            self.assertEqual(row["Clip"]["cycle"]["p50_ratio"], 3)
            self.assertTrue(row["Full"]["cycle"]["p95_slower"])
        self.assertEqual(report["pooled"]["Legacy"]["count"], 720)

    def test_timing_transcript_has_no_accounting_record(self):
        timing = self.lines.copy()
        timing[0] = timing[0].replace("counters=true", "counters=false")
        del timing[1]
        device, memory, samples = read("\n".join(timing), "false")
        self.assertIn("counters=false", device)
        self.assertTrue(memory.startswith("MEMORY "))
        self.assertEqual(len(samples), 6 * len(ARMS) * 120)
        with self.assertRaises(ValueError):
            read("\n".join(self.lines), "false")
        timing.insert(1, self.lines[1])
        with self.assertRaises(ValueError):
            read("\n".join(timing), "false")
        del timing[1]
        with self.assertRaises(ValueError):
            read("\n".join(timing), "true")

    def test_corruption(self):
        for index, replacement in [
            (0, self.lines[0].replace("true", "false")),
            (0, self.lines[0].replace("pitch=5120", "pitch=0")),
            (0, self.lines[0].replace("pitch=5120", "pitch=5119")),
            (0, self.lines[0].replace("pitch=5120", "pitch=５１２０")),
            (0, self.lines[0].replace("pitch=5120", "pitch=18446744073709551616")),
            (1, self.lines[1].replace("temp=0", "temp=1")),
            (2, self.lines[2].replace("5, 9", "11, 9")),
            (2, self.lines[2].replace("5, 9", "5, 19")),
            (2, self.lines[2].replace("[10, 12]", "[１０, 12]")),
            (2, self.lines[2].replace("peak=[11, 18]", "peak=[18446744073709551616, 18]")),
            (3, self.lines[4]),
            (3, "FRAME 0 Legacy 0 1 0 3"),
            (3, "FRAME 0 Legacy 0 1 3 3"),
            (3, "FRAME 0 Legacy 0 +1 2 3"),
            (3, "FRAME 0 Legacy 0 1_0 2 12"),
            (3, "FRAME 0 Legacy 0 1 2 18446744073709551616"),
            (-1, ""),
        ]:
            lines = self.lines.copy()
            lines[index] = replacement
            with self.subTest(index=index, replacement=replacement), self.assertRaises(ValueError):
                read("\n".join(lines), "true")
        with self.assertRaises(ValueError):
            read("\n".join(self.lines + [self.lines[-1]]), "true")
        with self.assertRaises(ValueError):
            read("\n".join(self.lines), ".*")


if __name__ == "__main__":
    unittest.main()
