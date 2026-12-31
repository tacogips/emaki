"""The gekko checks keep the worker budget, run every job once and build each test binary once.

Nothing is compiled: the pool records its bound and jobs, and subprocess.run records its commands.
"""
import concurrent.futures
import contextlib
import importlib.util
import io
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "scripts"))
import check_jobs
import check_modes  # noqa: E402


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tests" / name / "check.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


geometry, text_input, image_codec = (load(n) for n in ("gekko_geometry", "gekko_text_input", "gekko_image_codec"))


class Pool:
    seen: list = []

    def __init__(self, max_workers=None):
        self.max_workers, self.jobs = max_workers, 0
        Pool.seen.append(self)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def submit(self, job, *args):
        self.jobs += 1
        future = concurrent.futures.Future()
        future.set_result(job(*args))
        return future


def recorded(calls, kind, result):
    def job(*args, **options):
        calls.append((kind, *map(str, args), *sorted(f"{k}={v}" for k, v in options.items())))
        return result
    return job


class Budget(unittest.TestCase):
    def run_main(self, budget, main, patches, jobs, controls=True):
        calls, Pool.seen = [], []
        env = dict(os.environ, MISE_JOBS=budget)
        env.pop(check_modes.ENV, None)
        env.pop(check_modes.CONTROLS_ENV, None)
        if controls:
            env[check_modes.CONTROLS_ENV] = "1"
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(concurrent.futures, "ThreadPoolExecutor", Pool), \
                contextlib.redirect_stdout(io.StringIO()):
            stack = [mock.patch.object(owner, name, recorded(calls, name, result)) for owner, name, result in patches]
            for patch in stack:
                patch.start()
            try:
                main()
            finally:
                for patch in reversed(stack):
                    patch.stop()
        self.assertEqual([p.max_workers for p in Pool.seen], [min(2, int(budget))])
        self.assertEqual(Pool.seen[0].jobs, jobs)
        self.assertEqual(len(calls), jobs)
        self.assertEqual(len(set(calls)), jobs, "a job ran twice")
        return calls

    def test_geometry(self):
        scratch = Path(tempfile.mkdtemp(prefix="check-jobs."))
        for budget in ("1", "2", "8"):
            with self.subTest(budget), mock.patch.object(geometry, "ROOT", scratch), \
                    mock.patch.object(geometry, "scan", lambda: None):
                self.run_main(budget, geometry.main, [(geometry, "clean", "ok"), (geometry, "mutant", "ok")], 9)

    def test_geometry_default(self):
        with mock.patch.object(geometry, "scan", lambda: None):
            self.run_main("2", geometry.main, [(geometry, "clean", "ok")], len(geometry.TESTS), controls=False)

    def test_text_input(self):
        scratch = Path(tempfile.mkdtemp(prefix="check-jobs."))
        for budget in ("1", "2", "8"):
            with self.subTest(budget), mock.patch.object(text_input, "ROOT", scratch), \
                    mock.patch.object(text_input, "scan", lambda root: ([], 1, 0)), \
                    mock.patch.object(text_input, "planted", lambda out: 0):
                jobs = len(text_input.TESTS) + len(text_input.MUTANTS) + 2
                calls = self.run_main(budget, text_input.main, [(text_input, "clean", "ok"),
                                                                (text_input, "mutant", "ok"),
                                                                (text_input, "fixture", "ok")], jobs)
                fixtures = [call[2:] for call in calls if call[0] == "fixture"]
                self.assertEqual(fixtures, [("none",), ("none", "True")])

    def test_image_codec(self):
        for budget in ("1", "2", "8"):
            with self.subTest(budget), mock.patch.object(image_codec, "boundary", lambda root: []), \
                    mock.patch.object(image_codec.Gate, "boundary_controls", lambda self: None):
                gate = image_codec.Gate()
                self.run_main(budget, gate.main, [(image_codec.Gate, n, (n, None)) for n in
                                                  ("passing", "coexist", "float_properties", "control")], 8)


class Commands(unittest.TestCase):
    """One compile at one thread per source, then the tests are selected when the binary runs."""

    def record(self, call, shared):
        commands = []

        def fake(argv, **options):
            commands.append((list(map(str, argv)), options))
            if "stdout" in options and hasattr(options["stdout"], "write"):
                return subprocess.CompletedProcess(argv, 0)
            return subprocess.CompletedProcess(argv, 0, "" if options.get("text") else b"")

        with mock.patch.object(subprocess, "run", fake):
            call()
        if shared:
            self.assertEqual(len(commands), 1)
            argv, options = commands[0]
            self.assertEqual(argv[:4], [str(ROOT / "bin/raven"), "builds", "odin", "test"])
            self.assertIn("-thread-count:1", argv)
            self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", argv)
            self.assertGreaterEqual(options["timeout"], 1800)
            split = argv.index("--")
            self.assertFalse(any(flag.startswith("-define:ODIN_TEST_RANDOM_SEED=") for flag in argv[:split]))
            self.assertEqual(argv[split + 1], "-threads:1")
            return argv[split + 2:]
        build, run = commands
        self.assertEqual(build[0][:2], ["odin", "build"])
        self.assertIn("-build-mode:test", build[0])
        self.assertIn("-thread-count:1", build[0])
        self.assertFalse([a for a in build[0] if a.startswith("-define:ODIN_TEST_NAMES")])
        self.assertIn("-define:ODIN_TEST_THREADS=1", build[0])
        self.assertIn("-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", build[0])
        for _, options in commands:
            self.assertGreaterEqual(options["timeout"], 1800)
        return run[0]

    def test_checks(self):
        out = Path(tempfile.mkdtemp(prefix="check-jobs."))
        run = self.record(lambda: geometry.test(ROOT, "odin/terminal/app", ("main.a", "main.b"), "none", out, "g"), shared=True)
        self.assertEqual(run, ["-tests:main.a,main.b"])
        run = self.record(lambda: text_input.test(ROOT, "odin/mac", ("a", "b"), "none", out, "t"), shared=True)
        self.assertEqual(run, ["-tests:main.a,main.b", "-seed:12345"])
        gate = image_codec.Gate()
        run = self.record(lambda: gate.tests("one", ROOT, test="test_x"), shared=True)
        self.assertEqual(run, ["-tests:page_images.test_x"])

    def test_private_builds(self):
        with tempfile.TemporaryDirectory() as scratch:
            out = Path(scratch)
            link = out / "linked-package"
            link.symlink_to(ROOT / "odin/mac", target_is_directory=True)
            binary = out / "test"
            for package, keep in ((out, False), (link, False), (ROOT / "odin/mac", True)):
                with self.subTest(package=package, keep=keep):
                    run = self.record(lambda: check_jobs.test_binary(
                        package, binary, ("main.a",), ["-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"],
                        keep=keep), shared=False)
                    self.assertEqual(run, [str(binary), "-tests:main.a"])


if __name__ == "__main__":
    unittest.main()
