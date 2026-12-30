import json
import runpy
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import verify_space as suite


class SpaceSuite(unittest.TestCase):
    def setUp(self):
        scratch = suite.scratch_run()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.home = self.root / "external home"
        self.home.mkdir()
        active = patch.object(suite.raven_home, "active_dir", return_value=self.home)
        active.start()
        self.addCleanup(active.stop)
        self.base = self.home / "standalone-test"
        self.base.mkdir()
        prepared = patch.object(suite, "prepare_raven", return_value=(self.home, ""))
        prepared.start()
        self.addCleanup(prepared.stop)
        self.proof = self.base / "space-core-prove.log"
        self.verify = self.base / "space-core-verify.log"
        root = patch.object(suite, "ROOT", self.root)
        root.start()
        self.addCleanup(root.stop)

    def test_mirrors_keep_vendor_alias_and_isolate_mutations(self):
        source = self.root / "odin"
        source.mkdir()
        vendor = self.root / "vendor/gekko"
        vendor.mkdir(parents=True)
        (vendor / "lean-odin").symlink_to("vendor/raven/lean-odin")
        (source / "gekko").symlink_to("../vendor/gekko")
        (source / "editable.odin").write_text("original")
        (self.root / "mise.toml").touch()
        for package in ("space_editor", "space_paint"):
            controls = Path(__file__).resolve().parents[1] / "odin" / package / "controls.py"
            make = runpy.run_path(str(controls))["make_mirror"]
            with patch.dict(make.__globals__, ROOT=self.root, EVIDENCE=self.base):
                mirror = make(package)
            self.assertTrue((mirror / "odin/gekko").samefile(vendor))
            (mirror / "odin/editable.odin").write_text("mutated")
            self.assertEqual((source / "editable.odin").read_text(), "original")

    @patch("builtins.print")
    def test_private_contract_and_logs(self, output):
        for name in (*suite.WORKFLOWS, "reader-interrupt"):
            stamp = name + "-contract.json"
            live = [self.home / (name + suffix) for suffix in
                    ("-contract.json", "-prove.log", "-verify.log")]
            for path in live:
                path.write_text("reviewed")

            def verify(base, log, prove):
                if prove:
                    (base / stamp).write_text("fresh")
                self.assertEqual((base / stamp).read_text(), "fresh")
                print_text = "proof" if prove else "verification"
                log.write(print_text)

            with patch.object(suite.runpy, "run_path", return_value={"verify": verify}):
                suite.stage(name, self.base, True)
                suite.stage(name, self.base, False)
                with self.assertRaises(FileExistsError):
                    suite.stage(name, self.base, True)
                alias = self.home / ("standalone-alias-" + name)
                alias.symlink_to(self.base, target_is_directory=True)
                for bad in (alias, self.home, self.root):
                    with self.assertRaises(ValueError):
                        suite.stage(name, bad, True)
            for path in live:
                self.assertEqual(path.read_text(), "reviewed")

    def test_reject_other_home(self):
        with patch.object(suite, "prepare_raven", return_value=(self.root, "")):
            with self.assertRaisesRegex(ValueError, "home mismatch"):
                suite.main()

    @patch.object(suite, "command")
    def test_rejects_failed_or_malformed_reports(self, run):
        for stdout in ('', '{}', 'null', '{"passed":false}', '{"passed":"true"}',
                       '{"passed":1}', '{"passed":true}', '{"passed":true,"log":null}'):
            run.return_value.stdout = stdout
            with self.subTest(stdout=stdout), self.assertRaises(ValueError):
                suite.run_gate("space-core", "prove", {}, self.base)

    @patch.object(suite, "command")
    def test_evidence_must_be_fresh_nonempty_and_specific(self, run):
        self.proof.write_text("old proof")
        run.return_value.stdout = json.dumps(dict(passed=True, log=str(self.proof)))
        for phase in ("prove", "verify"):
            with self.assertRaises(ValueError):
                suite.run_gate("space-core", phase, {}, self.base)
        def emit(log, body):
            log.write_text(body)
            return subprocess.CompletedProcess([], 0, json.dumps(dict(passed=True, log=str(log))))
        run.side_effect = lambda *args: emit(self.verify, "")
        with self.assertRaises(ValueError):
            suite.run_gate("space-core", "verify", {}, self.base)
        def wrong(*args):
            self.verify.write_text("verification")
            return emit(self.proof, "not verification")
        run.side_effect = wrong
        with self.assertRaisesRegex(ValueError, "wrong evidence"):
            suite.run_gate("space-core", "verify", {}, self.base)
        for phase, log in (("prove", self.proof), ("verify", self.verify)):
            log.unlink()
            run.side_effect = lambda *args: emit(log, "new evidence")
            suite.run_gate("space-core", phase, {}, self.base)
            self.assertEqual("--prove" in run.call_args.args[0], phase == "prove")

    @patch("builtins.print")
    @patch.object(suite.subprocess, "run")
    @patch.object(suite, "run_gate")
    def test_order_and_failure_propagation(self, gate, run, output):
        events = []
        def launch(cmd, **kwargs):
            self.assertEqual(kwargs["cwd"], self.root)
            self.assertTrue(kwargs["check"])
            env = kwargs["env"]
            self.assertEqual(env["MISE_JOBS"], "1")
            self.assertEqual(env["TMPDIR"], env["TEMP"])
            self.assertEqual(env["TMPDIR"], env["TMP"])
            self.assertTrue(Path(env["TMP"]).is_dir())
            events.append(cmd[-1])
            return subprocess.CompletedProcess(cmd, 0, "", "Ran 3 tests in 0.1s\nOK\n")
        run.side_effect = launch
        gate.side_effect = lambda w, p, env, base: events.append((w, p))
        suite.main()
        self.assertEqual(events, [item for w in ("space-core", "space-editor", "space-paint")
                                 for item in (f".riela/workflows/{w}/test_verify.py",
                                              (w, "prove"), (w, "verify"))])
        gate.reset_mock()
        run.side_effect = subprocess.CalledProcessError(1, "test")
        with self.assertRaises(subprocess.CalledProcessError):
            suite.main()
        gate.assert_not_called()
        run.side_effect = None
        run.return_value = subprocess.CompletedProcess([], 0, "", "Ran 0 tests in 0s\nOK\n")
        with self.assertRaises(ValueError):
            suite.main()
        gate.assert_not_called()
        run.side_effect = launch
        gate.side_effect = ValueError("proof failed")
        with self.assertRaises(ValueError):
            suite.main()
        gate.assert_called_once()


if __name__ == "__main__":
    unittest.main()
