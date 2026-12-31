"""Exercise the shared control switch, anchor checks, job limit, and timing verdict."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stderr, redirect_stdout
import io
import json
from itertools import product
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import check_modes
import fault_controls
import formal_part
import suite_times
from test_compiler import Compiler


def flags(controls=None, release=None):
    env = dict(os.environ)
    for name, value in ((check_modes.CONTROLS_ENV, controls), (check_modes.ENV, release)):
        env.pop(name, None)
        if value is not None:
            env[name] = value
    return env


class Switch(unittest.TestCase):
    def shell(self, env):
        return subprocess.run([sys.executable, "-B", ROOT / "scripts/check_modes.py", "controls"],
                              env=env, text=True, capture_output=True, timeout=1800)

    def test_flags(self):
        for left, right in product((None, "", "1"), repeat=2):
            with self.subTest(left=left, right=right):
                env = flags(left, right)
                expected = "1" in (left, right)
                with patch.dict(os.environ, env, clear=True):
                    self.assertIs(check_modes.controls(), expected)
                done = self.shell(env)
                self.assertEqual((done.returncode, done.stdout), (0, "1\n" if expected else "\n"))

    def test_invalid_flags(self):
        for bad, other, index in product(("0", "true", " 1", "2"), (None, "1"), (0, 1)):
            with self.subTest(bad=bad, other=other, index=index):
                names = (check_modes.CONTROLS_ENV, check_modes.ENV)
                env = flags(bad, other) if index == 0 else flags(other, bad)
                stderr = io.StringIO()
                with patch.dict(os.environ, env, clear=True), redirect_stderr(stderr):
                    with self.assertRaises(SystemExit) as exit_info:
                        check_modes.controls()
                    self.assertEqual(exit_info.exception.code, 2)
                self.assertIn(names[index], stderr.getvalue())
                done = self.shell(env)
                self.assertEqual((done.returncode, done.stdout), (2, ""))
                self.assertIn(names[index], done.stderr)


class Anchors(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        (self.root / "sample").write_text("ab ab b")

    def test_exact_counts(self):
        for n in (1, 3):
            with self.assertRaisesRegex(fault_controls.AnchorError, f"occurs 2 times.*expected {n}"):
                fault_controls.anchors([("count", "sample", "ab", n)], self.root)
        self.assertEqual(fault_controls.anchors([("count", "sample", "ab", 2)], self.root), 1)

    def test_collect_failures(self):
        table = [("first", "sample", "z"), ("second", "sample", "q"), ("missing", "file", "a")]
        with self.assertRaises(fault_controls.AnchorError) as error:
            fault_controls.anchors(table, self.root)
        self.assertEqual(len(str(error.exception).splitlines()), 3)
        for table in ([], [("bad", "sample", "")], [("bad", "sample", "b", 0)],
                      [("dup", "sample", "ab", 2)] * 2):
            with self.assertRaises(fault_controls.AnchorError):
                fault_controls.anchors(table, self.root)

    def test_wanted(self):
        valid = [("x", "sample", "ab", 2)]
        for on in (None, "1"):
            output = io.StringIO()
            with patch.dict(os.environ, flags(on), clear=True), redirect_stdout(output):
                self.assertIs(fault_controls.wanted("sample", valid, self.root), on == "1")
            if on:
                self.assertEqual(output.getvalue(), "")
            else:
                self.assertEqual(len(output.getvalue().splitlines()), 1)
                self.assertIn(f"1 fault controls left out; run them with {check_modes.CONTROLS_ENV}=1 mise run sample",
                              output.getvalue())
        with patch.dict(os.environ, flags(), clear=True), self.assertRaises(fault_controls.AnchorError):
            fault_controls.wanted("sample", [("stale", "sample", "missing")], self.root)


class Formal(unittest.TestCase):
    def test_coverage(self):
        with redirect_stdout(io.StringIO()):
            formal_part.proved("odin/diagram_watch/Watch.lean")
        # macOS hands out /var/..., a link; the real ROOT is always resolved.
        with tempfile.TemporaryDirectory() as directory, \
             patch.object(formal_part, "ROOT", Path(directory).resolve()):
            root = formal_part.ROOT
            (root / "raven.json").write_text('{"skip": {"skipped": "reason"}}')
            mise = root / "mise.toml"
            mise.write_text('[tasks.test]\ndepends = ["verify:formal"]\n')
            (root / "empty.lean").touch()
            (root / "skipped").mkdir()
            theorem = "theorem truth : True := trivial\n"
            (root / "skipped/proof.lean").write_text(theorem)
            for path in ("missing.lean", "empty.lean", "skipped/proof.lean"):
                with self.subTest(path=path), self.assertRaises(ValueError):
                    formal_part.proved(path)
            mise.write_text("[tasks.test]\n")
            (root / "proof.lean").write_text(theorem)
            with self.assertRaisesRegex(ValueError, "verify:formal"):
                formal_part.proved("proof.lean")


    def model_fixture(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name).resolve()
        scope = patch.object(formal_part, "ROOT", root)
        scope.start()
        self.addCleanup(scope.stop)
        (root / "scripts").mkdir()
        (root / "mise.toml").write_text('[tasks.test]\ndepends = ["verify:formal"]\n')
        model = root / "model.qnt"
        model.write_text("run one = true\nrun two = true\nrun refusal = true\n")
        row = {"replay": "replay", "replayed": {"samples": 1000, "steps": 60, "traces": 100},
               "simulate": [{"samples": 1000, "steps": 60}], "runs": ["one"], "min_runs": 2,
               "tested": ["refusal"]}
        table = root / formal_part.TABLE
        table.write_text(json.dumps({model.name: row}))
        config = root / "raven.json"
        config.write_text("{}")
        return model, row, table, config

    def test_models(self):
        model, row, table, config = self.model_fixture()
        formal_part.modelled(model.name, report=lambda _: None)
        for overrides in (
            {"skip": {"model.qnt": "skipped"}}, {"skip": {"replay": "skipped"}},
            *({"models": {model.name: weak}} for weak in (
                {"samples": 999}, {"steps": 59}, {"traces": 99}, {"seed": 17},
                {"invariant": "wrong"}, {"init": "other"}, {"step": "other"}, [{"traces": 99}, {}], {"runs": "^(two|refusal)$"},
                {"runs": "^one$"}, {"runs": "^(one|two)$"},
            )),
        ):
            with self.subTest(overrides=overrides):
                config.write_text(json.dumps(overrides))
                with self.assertRaises(ValueError):
                    formal_part.modelled(model.name)
        config.write_text("{}")
        for change in ({"runs": ["missing"]}, {"min_runs": 4}, {"tested": ["missing"]}):
            table.write_text(json.dumps({model.name: row | change}))
            with self.assertRaises(ValueError):
                formal_part.modelled(model.name)
        table.write_text("{}")
        with self.assertRaises(ValueError):
            formal_part.modelled(model.name)
        table.write_text(json.dumps({model.name: row}))
        source = model.read_text()
        model.unlink()
        with self.assertRaises(ValueError):
            formal_part.modelled(model.name)
        model.write_text(source)
        (model.parent / "mise.toml").write_text("[tasks.test]\n")
        with self.assertRaisesRegex(ValueError, "verify:formal"):
            formal_part.modelled(model.name)

    def test_plan(self):
        self.model_fixture()
        model = "model  model.qnt (simulate 1000x60 safe)\n"
        replay = "replay replay (model.qnt)\n"
        self.assertEqual(formal_part.planned(model + replay), [])
        self.assertEqual(len(formal_part.planned(model)), 1)
        self.assertEqual(len(formal_part.planned(model.replace("1000", "999") + replay)), 1)


class JobLimit(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.patches = patch.multiple(check_jobs, UNITS=4, build_dir=lambda _: self.root)
        self.patches.start()
        self.addCleanup(self.patches.stop)

    def command(self, body):
        script = (f"import sys; sys.path.insert(0, {str(ROOT / 'scripts')!r})\n"
                  "import check_jobs, time\nfrom pathlib import Path\n"
                  f"check_jobs.UNITS = 4\ncheck_jobs.build_dir = lambda _: Path({str(self.root)!r})\n"
                  + body)
        return [sys.executable, "-B", "-c", script]

    def test_processes(self):
        log = self.root / "events"
        cmd = self.command(f"""
with check_jobs.limited(2):
    path = Path({str(log)!r})
    with path.open("a") as events:
        events.write("+\\n")
    time.sleep(0.1)
    with path.open("a") as events:
        events.write("-\\n")
""")
        with ThreadPoolExecutor(max_workers=3) as pool:
            jobs = [pool.submit(subprocess.run, cmd, timeout=1800, check=True) for _ in range(6)]
            for job in jobs:
                job.result()
        events = log.read_text().splitlines()
        self.assertEqual(events.count("+"), 6)
        self.assertEqual(events.count("-"), 6)
        active = 0
        for event in events:
            active += 1 if event == "+" else -1
            self.assertIn(active, (0, 1, 2))
        self.assertEqual(active, 0)

    def test_process_cleanup(self):
        owner = self.command("with check_jobs.limited(4):\n print('ready', flush=True)\n time.sleep(1800)")
        next_job = self.command("print('waiting', flush=True)\nwith check_jobs.limited(4):\n print('acquired', flush=True)")
        with subprocess.Popen(owner, stdout=subprocess.PIPE, text=True) as holder:
            try:
                self.assertEqual(holder.stdout.readline().strip(), "ready")
                with subprocess.Popen(next_job, stdout=subprocess.PIPE, text=True) as waiter:
                    try:
                        self.assertEqual(waiter.stdout.readline().strip(), "waiting")
                        holder.kill()
                        holder.wait(timeout=2)
                        output, _ = waiter.communicate(timeout=2)
                        self.assertEqual((waiter.returncode, output.strip()), (0, "acquired"))
                    finally:
                        if waiter.poll() is None:
                            waiter.kill()
            finally:
                if holder.poll() is None:
                    holder.kill()

    def test_threads_share_units(self):
        requesting = threading.Event()
        acquired = threading.Event()

        def use_unit():
            requesting.set()
            with check_jobs.limited():
                acquired.set()

        with ThreadPoolExecutor(max_workers=1) as pool:
            with check_jobs.limited(4):
                waiter = pool.submit(use_unit)
                self.assertTrue(requesting.wait(2))
                self.assertFalse(acquired.wait(0.1))
            waiter.result(timeout=2)
        self.assertTrue(acquired.is_set())

    def test_misuse(self):
        for count in (0, check_jobs.UNITS + 1):
            with self.assertRaises(ValueError), check_jobs.limited(count):
                pass
        with check_jobs.limited(), self.assertRaises(RuntimeError), check_jobs.limited():
            pass


class Times(unittest.TestCase):
    def test_parse(self):
        self.assertEqual(dict(suite_times.timings([
            "[a] Finished in 1h 2m 3.5s", "[b] Finished in 5m 0.0s",
            "[c] Finished in 5m 0.1s", "[d] Finished in 850ms", "[test] [a:b] Finished in 6m 1s",
        ])), {"a": 3723.5, "b": 300, "c": 300.1, "d": 0.85, "a:b": 361})

    def test_judge(self):
        slow = ["[a] Finished in 5m 0.1s"]
        with patch.dict(os.environ, flags(), clear=True), redirect_stdout(io.StringIO()):
            self.assertEqual(suite_times.judge(slow, {"a"}, {}), 1)
            self.assertEqual(suite_times.judge(slow, {"a"}, {"a": "measured reason"}), 0)
            self.assertEqual(suite_times.judge(slow, {"a"}, {"b": "stale reason"}), 1)
            self.assertEqual(suite_times.judge([], {"a"}, {}), 1)
            self.assertEqual(suite_times.judge(["[a] Finished in 5m"], {"a"}, {}), 0)
        with patch.dict(os.environ, flags("1"), clear=True), redirect_stdout(io.StringIO()):
            self.assertEqual(suite_times.judge(slow, {"a"}, {}), 0)



MUTATION_PLANS = (
    ("ignore-release", "scripts/check_modes.py", "return requested or releasing", "return requested",
     "Switch.test_flags"),
    ("skip-release-validation", "scripts/check_modes.py", "releasing = release()",
     "releasing = False if requested else release()", "Switch.test_invalid_flags"),
    ("allow-extra-anchors", "scripts/fault_controls.py", "if found != expected:", "if found < expected:",
     "Anchors.test_exact_counts"),
    ("skip-default-anchors", "scripts/fault_controls.py", "count = anchors(table, root)",
     "count = anchors(table, root) if check_modes.controls() else len(table)", "Anchors.test_wanted"),
    ("shared-unit-lock", "scripts/check_jobs.py", "fcntl.LOCK_EX | fcntl.LOCK_NB",
     "fcntl.LOCK_SH | fcntl.LOCK_NB", "JobLimit.test_processes"),
    ("ignore-minutes", "scripts/suite_times.py", '"m": 60', '"m": 0', "Times.test_parse"),
    ('weaker-model', 'scripts/formal_part.py', 'config[name] >= need[name]',
     'config[name] >= 0', 'Formal.test_models'),
    ('second-config-replay', 'scripts/formal_part.py', 'not covers(have[0], row.get("replayed", {}))',
     'not any(covers(c, row.get("replayed", {})) for c in have)', 'Formal.test_models'),
    ('ignore-plan', 'scripts/formal_part.py', 'not in replays',
     'in ()', 'Formal.test_plan'),
    ('share-mutants', 'scripts/compiler/odin', 'and inside(package) and',
     'and', 'Compiler.test_outside'),
    ('share-audited', 'scripts/compiler/odin', ', "-warnings-as-errors"', '', 'Compiler.test_direct'),
    ('share-link-out', 'scripts/odin_paths.py', 'path.resolve().is_relative_to(root) and ',
     '', 'Compiler.test_links'),
    ('share-linked-mutant', 'scripts/odin_paths.py', ' and any(p.resolve() == root for p in (path, *path.parents))',
     '', 'Compiler.test_links'),
    ('ignore-vet', 'scripts/compiler/odin', 'if code:',
     'if False:', 'Compiler.test_vet'),
)


class StaticRule(unittest.TestCase):
    def test_planted_sources(self):
        import controls_rule

        path = "tests/driver.py"
        plans = {path: "test:controls"}
        valid = 'MUTANTS = []\nfault_controls.wanted("test:controls", MUTANTS)\n'
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            driver = root / path
            driver.parent.mkdir()
            config = root / "mise.toml"
            command = f'[tasks."test:controls"]\nrun = "{check_modes.CONTROLS_ENV}=1 mise run test"\n'
            config.write_text(command)
            for text in ("MUTANTS = []\n", 'MUTANTS = []\n# fault_controls.wanted("test:controls", MUTANTS)\n'):
                driver.write_text(text)
                self.assertEqual(len(controls_rule.scan(root, [path], plans, {})), 1)
            driver.write_text(valid)
            self.assertEqual(len(controls_rule.scan(root, [path], {}, {})), 1)
            config.write_text(command + f'\n[tasks.example]\nrun = "{check_modes.CONTROLS_ENV}=1 echo example"\n')
            self.assertEqual(len(controls_rule.scan(root, [path], plans, {})), 1)
            config.write_text(command)
            self.assertEqual(controls_rule.scan(root, [path], plans, {}), [])


def verify_mutants():
    if not fault_controls.wanted("verify:check-modes", [row[:3] for row in MUTATION_PLANS]):
        return
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        for name in ("check_modes", "fault_controls", "check_jobs", "odin_paths", "suite_times", "raven_home", "formal_part"):
            path = Path("scripts") / f"{name}.py"
            (root / path).parent.mkdir(exist_ok=True)
            (root / path).write_bytes((ROOT / path).read_bytes())
        script = root / "tests/check_modes/test_controls.py"
        script.parent.mkdir(parents=True)
        script.write_bytes(Path(__file__).read_bytes())
        for name in ("tests/check_modes/test_compiler.py", "scripts/compiler/odin"):
            target = root / name
            target.parent.mkdir(exist_ok=True)
            shutil.copy2(ROOT / name, target)
        (root / formal_part.TABLE).write_text("{}")
        for label, file, old, replacement, test in MUTATION_PLANS:
            path = root / file
            pristine = path.read_text()
            try:
                path.write_text(pristine.replace(old, replacement))
                result = subprocess.run([sys.executable, "-B", script, test], env=flags(),
                                        capture_output=True, text=True, timeout=1800)
                if (result.returncode != 1 or "Ran 1 test " not in result.stderr
                        or "FAIL:" not in result.stderr or "ERROR:" in result.stderr):
                    raise AssertionError(f"{label}: expected the named assertion to fail\n{result.stderr}")
            finally:
                path.write_text(pristine)
            print(f"fault detected: {label} by {test}", flush=True)


if __name__ == "__main__":
    if len(sys.argv) == 1:
        verify_mutants()
    unittest.main()
