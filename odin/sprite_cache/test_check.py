#!/usr/bin/env python3
"""Command-recording regressions of the suite, reference and GPU builds and runs.

Run from the repository root. Every command is replaced: nothing is compiled or executed."""
import hashlib
from pathlib import Path
import sys
import tempfile
import types
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check  # noqa: E402

BANNER = "Metal API Validation Enabled\n"
APP_OUTPUT = "consumer: hits=5 admissions=7 evictions=3 live=4 bytes=300\nconsumer: ok\n"
OTOOL_OUTPUT = "app:\n\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1.0.0)\n"


def finished(count):
    if count == 1:
        return "Finished 1 test in 1ms. The test was successful.\n"
    return f"Finished {count} tests in 1ms. All tests were successful.\n"


class Recorder:
    """Stands in for check.run. A test build writes a distinct binary and runs it; an app build only writes."""

    def __init__(self, after=None):
        self.builds, self.runs, self.after = [], [], after
        self.app_runs, self.linkage, self.checks = [], [], []

    def __call__(self, *args, expect_fail=False, **env):
        argv = [str(a) for a in args]
        output, code = "", 0
        if argv[0] == "odin" and argv[1] in ("test", "build"):
            exe = next(a for a in argv if a.startswith("-out:"))[5:]
            names = [a.split("=", 1)[1] for a in argv if a.startswith("-define:ODIN_TEST_NAMES=")]
            self.builds.append((argv[2], exe, argv, names))
            Path(exe).write_text(f"binary {len(self.builds)}\n")
            if argv[1] == "test":
                self.runs.append((exe, names[0] if names else "", env))
                output = BANNER + finished(len(names[0].split(",")) if names else 9)
        elif argv[0] == "otool":
            assert argv[1] == "-L" and len(argv) == 3, argv
            self.linkage.append(argv[2])
            output = OTOOL_OUTPUT
        elif argv[:2] == ["odin", "check"]:
            self.checks.append((argv[2], expect_fail))
            if expect_fail:
                output, code = "Error: 'bucket_of' is not exported by 'sc'\n", 1
        elif argv[0] != "odin" and len(argv) == 1:
            self.app_runs.append(argv[0])
            output = APP_OUTPUT
        elif argv[0] != "odin":
            selected = [a[7:] for a in argv[1:] if a.startswith("-tests:")]
            assert len(selected) == 1 and len(argv) == 2, argv
            self.runs.append((argv[0], selected[0], env))
            output = BANNER + finished(len(selected[0].split(",")))
        if self.after:
            self.after(self)
        return types.SimpleNamespace(stdout=output, returncode=code)


class SharedSuiteBinaries(unittest.TestCase):
    def check_modes_run(self, release, recorder, then=None):
        with tempfile.TemporaryDirectory(prefix="sprite-counts.", dir=raven_home.output_dir()) as directory:
            root = Path(directory)
            source = root / "odin" / check.package.name / "fixture.odin"
            source.parent.mkdir(parents=True)
            source.write_text("package fixture\nvalue :: 1\n")
            with patch.object(check, "run", recorder), patch.object(check, "out", root), \
                    patch.object(check, "ROOT", root), patch.object(check, "LOG", None), \
                    patch.object(check.check_modes, "release", lambda: release), \
                    patch.dict(check.BINARIES, clear=True), patch("builtins.print"):
                check.odin_tests()
                check.reference_tests()
                check.gpu_tests()
                if then:
                    then()

    def test_six_builds_serve_suites_references_and_gpu_cases(self):
        for release in (False, True):
            with patch.object(check.check_modes, "release", lambda: release):
                modes = check.check_modes.modes()
            with self.subTest(modes=modes):
                self.assertEqual(len(modes), 1 + release)
                recorder = Recorder()
                self.check_modes_run(release, recorder)
                self.assertEqual(len(recorder.builds), 6 * len(modes))
                self.assertEqual(len({exe for _, exe, *_ in recorder.builds}), 6 * len(modes))
                self.assertFalse(any(names for *_, names in recorder.builds), "tests are selected at run time")
                instrumented = [argv for _, _, argv, _ in recorder.builds
                                if "-define:SPRITE_CACHE_INSTRUMENT=true" in argv]
                self.assertEqual(len(instrumented), 2 * len(modes))
                strip_builds = [(exe, argv) for target, exe, argv, _ in recorder.builds
                                if "-build-mode:test" in argv and target == str(check.strip)]
                self.assertEqual(len(strip_builds), len(modes))
                self.assertEqual({flag for _, argv in strip_builds for flag in argv if flag.startswith("-o:")},
                                 {f"-o:{mode}" for mode in modes})
                unselected = [exe for exe, test, _ in recorder.runs if not test]
                self.assertEqual(len(unselected), 5 * len(modes))
                self.assertTrue(set(unselected).isdisjoint(exe for exe, _ in strip_builds))
                selected = [r for r in recorder.runs if r[1]]
                self.assertEqual(len(selected), 12 * len(modes))
                builds = {exe: (target, argv) for target, exe, argv, _ in recorder.builds}
                reference = ",".join(f"emaki_sprite_cache.{n}" for n in check.REFERENCE_TESTS)
                expected = []
                for mode in modes:
                    expected.append((str(check.package), mode, reference, False))
                for mode in modes:
                    expected += [(str(target), mode, check.GPU_PREFIX[target] + name, True)
                                 for target, names in check.GPU_TESTS.items() for name in names]
                actual = []
                for exe, test, env in selected:
                    target, argv = builds[exe]
                    self.assertNotIn("-define:SPRITE_CACHE_INSTRUMENT=true", argv)
                    mode = next(a[3:] for a in argv if a.startswith("-o:"))
                    self.assertEqual(env, check.GPU_ENV if env else {})
                    actual.append((target, mode, test, bool(env)))
                self.assertEqual(actual, expected)

    def test_the_app_build_leaves_every_test_binary_intact(self):
        for release in (False, True):
            with patch.object(check.check_modes, "release", lambda: release):
                modes = check.check_modes.modes()
            with self.subTest(modes=modes):
                recorder, retained = Recorder(), []

                def consumer():
                    first = len(recorder.builds)
                    check.run_consumer()
                    for mode in modes:
                        exe, digest, _ = check.BINARIES["consumer", mode]
                        retained.append((mode, exe.is_file() and hashlib.sha256(exe.read_bytes()).hexdigest() == digest))
                    self.assertEqual(first, 6 * len(modes))

                self.check_modes_run(release, recorder, consumer)
                apps = [b for b in recorder.builds if b[2][1] == "build" and "-build-mode:test" not in b[2]]
                tests = [b for b in recorder.builds if b not in apps]
                self.assertEqual((len(tests), len(apps)), (6 * len(modes), len(modes)))
                self.assertEqual(sum("-define:SPRITE_CACHE_INSTRUMENT=true" in argv for _, _, argv, _ in tests),
                                 2 * len(modes))
                outputs = [exe for _, exe, *_ in recorder.builds]
                self.assertEqual(len(set(outputs)), len(outputs), "a build overwrote another build's output")
                self.assertEqual([target for target, *_ in apps], [str(check.package / "consumer")] * len(modes))
                self.assertEqual(recorder.app_runs, [exe for _, exe, *_ in apps])
                self.assertEqual(recorder.linkage, [apps[-1][1]])
                self.assertEqual([failing for _, failing in recorder.checks[-2:]], [False, True])
                self.assertEqual(retained, [(mode, True) for mode in modes])

    def test_a_changed_binary_is_not_reused(self):
        def tamper(r):
            if len(r.builds) == 6 and len(r.runs) == 5:
                for _, exe, *_ in r.builds:
                    Path(exe).write_text("replaced\n")
        with self.assertRaisesRegex(SystemExit, "drifted"):
            self.check_modes_run(False, Recorder(tamper))

    def test_a_changed_source_prevents_binary_reuse(self):
        def tamper(recorder):
            if len(recorder.builds) == 6 and len(recorder.runs) == 5:
                (check.ROOT / "odin" / check.package.name / "fixture.odin").write_text(
                    "package fixture\nvalue :: 2\n")

        with self.assertRaisesRegex(SystemExit, "drifted"):
            self.check_modes_run(False, Recorder(tamper))


if __name__ == "__main__":
    unittest.main()
