"""Exercise per-checkout output links and safe migration in disposable trees."""
import errno
import hashlib
import importlib.util
from types import SimpleNamespace
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "cli"))
from build_paths import active_home, checkout_dir, configured_dir, prepare


class BuildPaths(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="build paths ")
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.root = base / "external volume"
        self.project = base / "one" / "same"
        self.project.mkdir(parents=True)
        self.local = self.project / ".raven"
        self.target = checkout_dir(self.project, self.root)

    def test_shell_oracle_home_before_and_after_bootstrap(self):
        repo = Path(__file__).resolve().parents[1]
        (self.project / "cli").mkdir()
        shutil.copyfile(repo / "cli/build_paths.py", self.project / "cli/build_paths.py")
        command = ["sh", str(repo / "scripts/raven_home.sh")]
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root))
        for bootstrapped in (False, True):
            if bootstrapped:
                # Exercise the CLI branch even on a pristine checkout.
                cli = self.target / "raven"
                cli.write_text('#!/bin/sh\n[ "$1" = home ] || exit 1\ncd .raven && pwd -P\n')
                cli.chmod(0o700)
                (self.project / "cli/build_paths.py").unlink()
            actual = subprocess.check_output(command, cwd=self.project, env=env, text=True)
            self.assertEqual(actual, f"{self.target}\n")
            self.assertTrue(self.local.is_symlink())
        cli.write_text("#!/bin/sh\nexit 1\n")
        self.assertNotEqual(subprocess.run(command, cwd=self.project, env=env).returncode, 0)

    def test_shell_home_uses_project_python_for_configured_cold_start(self):
        repo = Path(__file__).resolve().parents[1]
        (self.project / "cli").mkdir()
        shutil.copyfile(repo / "cli/build_paths.py", self.project / "cli/build_paths.py")
        (self.project / "mise.toml").touch()
        (self.project / "raven").mkdir()
        (self.project / "raven/config.toml").write_text(f'[build]\nbuild-dir = "{self.root}"\n')
        # A shadowed system python3 must not run during the mise bootstrap.
        for name, body in {
            "python3": "exit 91",
            "mise": 'test "$1 $2 $3" = "exec -- python" || exit 92\nshift 3\nexec "$TEST_PYTHON" "$@"',
        }.items():
            tool = self.project / name
            tool.write_text("#!/bin/sh\n" + body + "\n")
            tool.chmod(0o700)
        env = dict(os.environ, XDG_CONFIG_HOME=str(self.project), TEST_PYTHON=sys.executable,
                   PATH=str(self.project) + os.pathsep + os.environ["PATH"])
        env.pop("RAVEN_BUILD_ROOT", None)
        actual = subprocess.check_output(["sh", str(repo / "scripts/raven_home.sh")],
                                         cwd=self.project, env=env, text=True)
        self.assertEqual(actual, f"{self.target}\n")
        self.assertEqual(self.local.resolve(), self.target)

    def test_gate_scratch_under_linked_home(self):
        prepare(self.project, self.root)
        expected = self.target / "odin-build" / "same-123456789abc"
        expected.mkdir(parents=True)
        outside = self.target / "unrelated"
        outside.mkdir()
        link = expected.parent / "escape"
        link.symlink_to(outside, target_is_directory=True)
        for package in ("page_catalog", "list_nav"):
            path = Path(__file__).resolve().parents[1] / "odin" / package / "check.py"
            spec = importlib.util.spec_from_file_location(package, path)
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            module.RAVEN = self.local
            with self.subTest(package=package):
                gate = SimpleNamespace(env={}, facts={}, run=lambda *_: (0, str(expected), ""))
                module.scratch_dir(gate)
                self.assertEqual(gate.scratch.parent, expected)
                for key in ("TMPDIR", "TMP", "TEMP"):
                    self.assertEqual(gate.env[key], str(gate.scratch))
                gate.run = lambda *_: (0, str(link), "")
                with self.assertRaises(module.Fail):
                    module.scratch_dir(gate)
                self.assertFalse(list(outside.iterdir()))

    def test_active_home_is_read_only_and_tracks_actual_storage(self):
        with patch.dict(os.environ, RAVEN_BUILD_ROOT=str(self.root)):
            self.assertEqual(active_home(self.project), self.target)
            self.assertFalse(self.local.exists())
            self.assertFalse(self.target.exists())
            self.local.mkdir()
            self.assertEqual(active_home(self.project), self.local)
            self.assertNotEqual(active_home(self.project), configured_dir(self.project))
            self.local.rmdir()
            self.root.mkdir()
            self.local.symlink_to(os.path.relpath(self.root, self.project))
            self.assertEqual(active_home(self.project), self.root)
            self.root.rmdir()
            with self.assertRaises(FileNotFoundError):
                active_home(self.project)
            self.local.unlink()
            self.local.write_text("not a directory")
            with self.assertRaises(ValueError):
                active_home(self.project)

    def test_checkout_identity(self):
        other = self.project.parents[1] / "two" / "same"
        other.mkdir(parents=True)
        alias = other.parent / "alias"
        alias.symlink_to(self.project)
        for project in (alias, other, self.project):
            prepare(project, self.root)
        digest = hashlib.sha256(os.fsencode(self.project)).hexdigest()[:16]
        self.assertEqual(self.local.resolve(), self.root / f"same-{digest}")
        self.assertEqual(checkout_dir(alias, self.root), self.target)
        self.assertNotEqual((other / ".raven").resolve(), self.target)
        self.assertEqual((alias / "_apalache-out").resolve(), self.target / "_apalache-out")

    def check_move(self):
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            p.mkdir()
            (p / "old").write_text(name)
            (p / "ref").symlink_to("old")
        prepare(self.project, self.root)
        self.assertFalse(self.local.is_symlink())
        prepare(self.project, self.root, migrate=True)
        prepare(self.project, self.root, migrate=True)
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            self.assertTrue(p.is_symlink())
            self.assertTrue((p / "ref").is_symlink())
            self.assertEqual((p / "ref").read_text(), name)

    def test_move(self):
        self.check_move()

    def test_cross_volume(self):
        rename = Path.rename

        def cross_volume(src, dst):
            if src.parent == self.project and dst.is_relative_to(self.root):
                raise OSError(errno.EXDEV, "different device")
            return rename(src, dst)

        with patch.object(Path, "rename", cross_volume):
            self.check_move()

    def test_nonempty_destination(self):
        self.local.mkdir()
        self.target.mkdir(parents=True)
        for p in (self.local, self.target):
            (p / "old").write_text(str(p))
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        for p in (self.local, self.target):
            self.assertEqual((p / "old").read_text(), str(p))

    def test_custom_link_and_invalid_inputs(self):
        self.local.write_text("preserve")
        with self.assertRaises(ValueError):
            prepare(self.project, self.root, migrate=True)
        self.assertEqual(self.local.read_text(), "preserve")
        self.local.unlink()
        with self.assertRaises(ValueError):
            prepare(self.project, self.local)
        custom = self.root / "custom"
        self.local.symlink_to(custom)
        with self.assertRaises(ValueError):
            prepare(self.project, self.root)
        custom.mkdir(parents=True)
        prepare(self.project, self.root, migrate=True)
        self.assertEqual(self.local.resolve(), custom)


if __name__ == "__main__":
    unittest.main()
