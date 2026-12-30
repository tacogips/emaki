import unittest
import io
import json
import subprocess
import tempfile
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "scripts"))
import raven_home
from unittest.mock import MagicMock, patch

from run import ARMS, execution_env, read, recorded_command, summarize


class BenchEvidence(unittest.TestCase):
    def test_recorded_files_preserve_child_output_on_all_outcomes(self):
        root = raven_home.output_dir()
        for outcome in ("success", "failure", "timeout", "oserror"):
            with self.subTest(outcome=outcome), tempfile.TemporaryDirectory(dir=root) as folder:
                out = Path(folder)
                def child(argv, **kwargs):
                    kwargs["stdout"].write("child stdout\n")
                    kwargs["stderr"].write("child stderr\n")
                    if outcome == "timeout":
                        raise subprocess.TimeoutExpired(argv, 3)
                    if outcome == "oserror":
                        raise OSError("cannot execute child")
                    return subprocess.CompletedProcess(argv, 0 if outcome == "success" else 7)
                env = {"PATH": "test", "TMPDIR": "scratch", "MTL_DEBUG_LAYER": "1"}
                with patch("run.subprocess.run", side_effect=child):
                    if outcome == "success":
                        recorded_command(["child"], out, "case", env, timeout=3)
                    else:
                        with self.assertRaises(RuntimeError):
                            recorded_command(["child"], out, "case", env, timeout=3)
                self.assertEqual((out / "case.stdout").read_text(), "child stdout\n")
                self.assertEqual((out / "case.stderr").read_text(), "child stderr\n")
                record = json.loads((out / "case.json").read_text())
                self.assertEqual(record["exit_code"], {"success": 0, "failure": 7}.get(outcome))
                self.assertEqual(record.get("timed_out", False), outcome == "timeout")
                self.assertEqual(record.get("error"), "cannot execute child" if outcome == "oserror" else None)
                self.assertEqual(record["environment"]["MTL_DEBUG_LAYER"], "1")
                self.assertEqual(record["environment"]["TMPDIR"], "scratch")
                self.assertEqual(record["argv"], ["child"])

    def test_command_records_success_failure_and_timeout(self):
        for result, expected, fails in ((subprocess.CompletedProcess([], 0), 0, False),
                                        (subprocess.CompletedProcess([], 7), 7, True),
                                        (subprocess.TimeoutExpired(["child"], 3), None, True)):
            out = MagicMock()
            files = {}
            def child(name):
                if name not in files:
                    files[name] = MagicMock()
                    files[name].open.side_effect = lambda *args: io.StringIO()
                return files[name]
            out.__truediv__.side_effect = child
            with patch("run.subprocess.run", side_effect=result if fails and expected is None else None,
                       return_value=result) as runner:
                if fails:
                    with self.assertRaises(RuntimeError):
                        recorded_command(["child"], out, "case", {"PATH": "test"}, timeout=3)
                else:
                    recorded_command(["child"], out, "case", {"PATH": "test"}, timeout=3)
            record = json.loads(files["case.json"].write_text.call_args.args[0])
            self.assertEqual(record["exit_code"], expected)
            self.assertEqual(record["argv"], ["child"])
            self.assertEqual(record["timeout_seconds"], 3)
            self.assertGreaterEqual(record["duration_seconds"], 0)
            self.assertEqual(record.get("timed_out", False), expected is None)
            self.assertEqual(runner.call_args.kwargs["timeout"], 3)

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
            *(f"BLOCK {r} {ARMS[(r + offset) % 3]} samples=120 accounting=ok allocations=0 "
                "consumers=120/120 mappings=120 wrappers=120/120 inputs=120/120 commands=120/120 "
                "primitives=120 encoders=120/120 submits=120 polls=120 peak=1 upload_bytes=0"
              for r in range(6) for offset in range(3)),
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
        del timing[1:20]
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

    def test_each_measured_counter_is_required(self):
        for item in self.lines[1].split()[6:]:
            field, values = item.split("=")
            for index, value in enumerate(values.split("/")):
                changed = values.split("/")
                changed[index] = str(int(value) + 1)
                lines = self.lines.copy()
                lines[1] = lines[1].replace(item, field + "=" + "/".join(changed))
                with self.subTest(field=field, index=index), self.assertRaises(ValueError):
                    read("\n".join(lines), "true")

    def test_each_accounting_block_is_required_and_ordered(self):
        for index in range(1, 19):
            variants = {}
            missing = self.lines.copy()
            del missing[index]
            variants["missing"] = missing
            duplicate = self.lines.copy()
            duplicate.insert(index, duplicate[index])
            variants["duplicate"] = duplicate
            altered = self.lines.copy()
            altered[index] = altered[index].replace("accounting=ok", "accounting=failed")
            variants["failed accounting"] = altered
            allocated = self.lines.copy()
            allocated[index] = allocated[index].replace("allocations=0", "allocations=1")
            variants["allocation"] = allocated
            swapped = self.lines.copy()
            other = index + 1 if index < 18 else index - 1
            swapped[index], swapped[other] = swapped[other], swapped[index]
            variants["reordered"] = swapped
            for corruption, lines in variants.items():
                with self.subTest(block=index, corruption=corruption):
                    with self.assertRaises(ValueError):
                        read("\n".join(lines), "true")

    def test_paired_ratios_are_not_ratios_of_percentiles(self):
        samples = read("\n".join(self.lines), "true")[2]
        for r in range(6):
            for i in range(120):
                base = 1 if i < 60 else 100
                samples[r, "Legacy", i] = (base, base, base)
                samples[r, "Full", i] = (100 if i < 60 else 1,) * 3
        stats = summarize(samples)["pooled"]["Full"]["cycle"]
        self.assertEqual(stats["p95_ratio"], 1)
        self.assertEqual(stats["paired_ratio_p50"], 0.01)
        self.assertEqual(stats["paired_ratio_p95"], 100)
        self.assertGreater(stats["paired_ratio_sd"], 0)

    def test_corruption(self):
        for index, replacement in [
            (0, self.lines[0].replace("true", "false")),
            (0, self.lines[0].replace("pitch=5120", "pitch=0")),
            (0, self.lines[0].replace("pitch=5120", "pitch=5119")),
            (0, self.lines[0].replace("pitch=5120", "pitch=５１２０")),
            (0, self.lines[0].replace("pitch=5120", "pitch=18446744073709551616")),
            (1, self.lines[2]),
            (1, self.lines[1].replace("allocations=0", "allocations=1")),
            (19, self.lines[19].replace("temp=0", "temp=1")),
            (20, self.lines[20].replace("5, 9", "11, 9")),
            (20, self.lines[20].replace("5, 9", "5, 19")),
            (20, self.lines[20].replace("[10, 12]", "[１０, 12]")),
            (20, self.lines[20].replace("peak=[11, 18]", "peak=[18446744073709551616, 18]")),
            (21, self.lines[22]),
            (21, "FRAME 0 Legacy 0 1 0 3"),
            (21, "FRAME 0 Legacy 0 1 3 3"),
            (21, "FRAME 0 Legacy 0 +1 2 3"),
            (21, "FRAME 0 Legacy 0 1_0 2 12"),
            (21, "FRAME 0 Legacy 0 1 2 18446744073709551616"),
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
