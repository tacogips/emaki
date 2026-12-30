"""Failure controls for independently reopened benchmark evidence."""
import json
import os
from pathlib import Path
import tempfile
import unittest

from audit import ROOT, TIMEOUT, artifact, unique, validate_command
from inputs import inventory, transcript_hashes

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[4] / "scripts"))
import raven_home


class AuditTests(unittest.TestCase):
    def setUp(self):
        base = raven_home.output_dir()
        base.mkdir(exist_ok=True)
        tmp = tempfile.TemporaryDirectory(dir=base)
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)

    def test_fresh_unique_file(self):
        p = self.path / "samples"
        p.write_text("record")
        stamp = p.stat().st_mtime_ns
        self.assertEqual(artifact(p, stamp, stamp), p)
        for start, end in ((stamp + 1, stamp + 2), (0, stamp - 1)):
            with self.assertRaises(ValueError):
                artifact(p, start, end)
        link = self.path / "alias"
        link.symlink_to(p)
        with self.assertRaises(ValueError):
            artifact(link, stamp, stamp)
        link.unlink()
        os.link(p, link)
        with self.assertRaises(ValueError):
            artifact(p, stamp, stamp)

    def test_commands(self):
        env = dict(PATH="bin", TMPDIR="a", TMP="a", TEMP="a", MTL_DEBUG_LAYER="1")
        record = dict(argv=["run"], cwd=str(ROOT), environment=env,
                      duration_seconds=1, timeout_seconds=TIMEOUT, exit_code=0)
        validate_command(record, ["run"], True)
        for updates in (dict(exit_code=False), dict(exit_code=1), dict(duration_seconds=float("nan")),
                        dict(timeout_seconds=0), dict(argv=["different"]), dict(cwd="/"),
                        dict(environment=dict(env, MTL_DEBUG_LAYER=None)), dict(timed_out=True)):
            with self.assertRaises(ValueError):
                validate_command({**record, **updates}, ["run"], True)

    def test_timing_command_requires_disabled_validation_and_consistent_scratch(self):
        env = dict(PATH="bin", TMPDIR="scratch", TMP="scratch", TEMP="scratch",
                   MTL_DEBUG_LAYER=None)
        record = dict(argv=["timing"], cwd=str(ROOT), environment=env,
                      duration_seconds=1, timeout_seconds=TIMEOUT, exit_code=0)
        validate_command(record, ["timing"], False)
        for changes in (dict(MTL_DEBUG_LAYER="1"), dict(PATH=""), dict(TMPDIR=""),
                        dict(TMP="other"), dict(TEMP="other")):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate_command({**record, "environment": {**env, **changes}}, ["timing"], False)
        for duration in (False, 0, -1, float("inf"), TIMEOUT + 1):
            with self.subTest(duration=duration), self.assertRaises(ValueError):
                validate_command({**record, "duration_seconds": duration}, ["timing"], False)

    def test_empty_artifacts_are_allowed_only_when_explicit(self):
        p = self.path / "stderr"
        p.touch()
        stamp = p.stat().st_mtime_ns
        self.assertEqual(artifact(p, stamp, stamp, empty=True), p)
        with self.assertRaises(ValueError):
            artifact(p, stamp, stamp)

    def test_duplicate_field(self):
        with self.assertRaises(ValueError):
            json.loads('{"exit_code": 1, "exit_code": 0}', object_pairs_hook=unique)

    def test_replacement_changes_digest(self):
        for phase in ("build", "run"):
            for suffix in ("stdout", "stderr", "json"):
                (self.path / f"true-{phase}.{suffix}").write_text("first")
        (self.path / "true-inputs.json").write_text("inventory")
        original = transcript_hashes(self.path, "true")
        self.assertEqual(len(original), 7)
        for name in original:
            p = self.path / name
            content = p.read_bytes()
            p.write_bytes(content[::-1])
            self.assertNotEqual(original, transcript_hashes(self.path, "true"))
            p.write_bytes(content)

    def test_reject_extra_test_source_or_missing_closure(self):
        p = self.path / "inputs.json"
        source = self.path / "odin/document/not_allowed_test.odin"
        source.parent.mkdir(parents=True)
        source.touch()
        for name in (source, source.with_name("allowed.odin")):
            name.touch()
            p.write_text(json.dumps(dict(source_files=[str(name)], load_files=[str(name)])))
            with self.assertRaises(ValueError):
                inventory(p, self.path / "compiler", self.path)


if __name__ == "__main__":
    unittest.main()
