"""Regression tests for the media-playback gate's placement admission and child setup.

Run from the repository root:

    mise exec -- python -B odin/media_playback/check_placement_test.py

Every case builds a synthetic checkout and HOME under TMPDIR (or the hashed Odin scratch
when TMPDIR is unset) with an explicit environment, so no real user setting, storage or
override is read or written. The positive cases call the driver's real admission, sterile
environment and scratch functions in a child process that starts in a checkout alias; the
negative cases run the real check.py and compare complete fixture trees before and after.
A `python3` that records its use sits first on PATH throughout.
"""
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402

HERE = Path(__file__).resolve().parent
REAL = HERE.parents[1]
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"


def scratch_base():
    configured = os.environ.get("TMPDIR")
    if configured and Path(configured).is_dir():
        return Path(configured)
    proc = subprocess.run([sys.executable, "-I", "-B", str(REAL / "scripts/odin_paths.py")],
                          capture_output=True, text=True, check=True, timeout=check_jobs.TIMEOUT)
    return Path(proc.stdout.strip())


def snapshot(root):
    """Complete record of a tree: entry types, link targets, contents and modes."""
    seen = {}
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            path = Path(directory) / name
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                value = ("link", os.readlink(path))
            elif stat.S_ISDIR(mode):
                value = ("dir",)
            else:
                value = ("file", path.read_bytes(), stat.S_IMODE(mode))
            seen[str(path.relative_to(root))] = value
    return seen


class Placement(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="placement ", dir=scratch_base())
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.home = self.base / "user home"
        (self.home / ".config").mkdir(parents=True)
        self.work = self.base / "check out" / "work tree"
        for rel in ("bin/raven", "scripts/odin_paths.py", "scripts/check_modes.py", "scripts/check_jobs.py", "scripts/fault_controls.py", "scripts/lean_tools.py", "scripts/raven_home.py"):
            (self.work / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(REAL / rel, self.work / rel)
        deps = self.work / DEPS
        deps.parent.mkdir(parents=True)
        deps.write_text("import sys\nsys.exit(3)\n", encoding="utf-8")
        self.alias = self.base / "alias"
        self.alias.symlink_to(self.work, target_is_directory=True)
        self.marker = self.base / "python3-used"
        fake = self.base / "bin" / "python3"
        fake.parent.mkdir()
        fake.write_text(f'#!/bin/sh\necho used >> "{self.marker}"\nexit 97\n', encoding="utf-8")
        fake.chmod(0o755)
        self.store = self.base / "external volume"
        self.store.mkdir()
        self.root = self.store / "raven root"

    # -- helpers ---------------------------------------------------------------------------

    def env(self, **extra):
        env = {
            "PATH": f"{self.base / 'bin'}{os.pathsep}/usr/bin{os.pathsep}/bin",
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.home / ".config"),
            "XDG_CACHE_HOME": str(self.home / ".cache"),
        }
        env.update({k: str(v) for k, v in extra.items()})
        return env

    def config(self, text):
        path = self.home / ".config" / "raven" / "config.toml"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def sh(self, argv, env, cwd=None):
        return subprocess.run([str(a) for a in argv], capture_output=True, text=True, env=env,
                              cwd=cwd or self.work, check=False, timeout=check_jobs.TIMEOUT)

    def lookup(self, command, env):
        proc = self.sh([self.work / "bin/raven", *command.split(), "--project", self.work], env)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return Path(proc.stdout.rstrip("\n")).resolve()

    def prepare(self, env):
        proc = self.sh([self.work / "bin/raven", "home", "--create", "--project", self.work], env)
        self.assertEqual(proc.returncode, 0, proc.stderr)

    def probe(self, body, env, cwd):
        code = (f"import json, os, sys\nfrom pathlib import Path\nsys.path.insert(0, {str(HERE)!r})\n"
                f"import check\n{body}\n")
        proc = self.sh([sys.executable, "-I", "-B", "-c", code], env, cwd=cwd)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        return json.loads(proc.stdout.strip().splitlines()[-1])

    SETUP = """
repo = check.REPO
admitted = check.admit_placement(repo, dict(os.environ))
build_root = Path(os.environ["TEST_ODIN_ROOT"]) / "build-root"
build_root.mkdir()
env0 = dict(os.environ)
env0["ODIN_BUILD_ROOT"] = str(build_root)
scratch = check.allocate_scratch(repo, build_root, env0)
env1 = check.sterile_env(repo, admitted, env0, scratch / "home", scratch)
"""

    def admit(self, env, cwd=None):
        """Run the real admission, scratch and sterile steps; verify the shared properties."""
        real_odin = self.base / "odin real"
        real_odin.mkdir(exist_ok=True)
        link = self.base / "odin link"
        if not link.exists():
            link.symlink_to(real_odin, target_is_directory=True)
        env = dict(env, TEST_ODIN_ROOT=str(link))
        result = self.probe(self.SETUP + """
print(json.dumps({"repo": str(repo), "admitted": str(admitted), "scratch": str(scratch), "env": env1}))
""", env, cwd or self.alias)
        canonical = self.work.resolve()
        self.assertEqual(result["repo"], str(canonical))
        admitted, scratch, env1 = Path(result["admitted"]), Path(result["scratch"]), result["env"]
        self.assertTrue(admitted.samefile(self.lookup("home", env)))
        # Hashed Odin scratch: <checkout>-<12 hex of the canonical path>, unique run.* leaf.
        digest = hashlib.sha256(os.fsencode(canonical)).hexdigest()[:12]
        self.assertEqual(scratch.parent.name, f"{canonical.name}-{digest}")
        self.assertEqual(scratch.parent.parent, (real_odin / "build-root").resolve())
        self.assertTrue(scratch.name.startswith("run.") and scratch.is_dir())
        self.assertEqual({env1[v] for v in ("TMPDIR", "TMP", "TEMP")}, {str(scratch)})
        self.assertEqual(env1["HOME"], str(scratch / "home"))
        self.assertEqual(env1["XDG_CONFIG_HOME"], str(scratch / "home" / ".config"))
        # Both lookups still agree after HOME changed.
        self.assertEqual(self.lookup("builds path", env1), admitted)
        self.assertEqual(self.lookup("home", env1), admitted)
        self.assertFalse(self.marker.exists(), "PATH python3 was used")
        return admitted, env1

    # -- admission --------------------------------------------------------------------------

    def test_explicit_root_through_alias_and_symlinked_builds(self):
        builds = self.home / ".builds"
        builds.symlink_to(self.store, target_is_directory=True)
        env = self.env(RAVEN_BUILD_ROOT=builds / "raven root")
        self.prepare(env)
        admitted, env1 = self.admit(env)
        self.assertEqual(admitted.parent, self.root.resolve())
        self.assertEqual(env1["RAVEN_BUILD_ROOT"], str(admitted.parent))

    def test_config_only_root_with_spaces(self):
        self.config(f'[build]\nbuild-dir = "{self.root}"\n')
        env = self.env()
        self.prepare(env)
        admitted, env1 = self.admit(env)
        self.assertEqual(admitted.parent, self.root.resolve())
        self.assertEqual(env1["RAVEN_BUILD_ROOT"], str(admitted.parent))

    def test_config_only_custom_hash_leaf_survives_sterile_home(self):
        builds = self.home / ".builds"
        builds.symlink_to(self.store, target_is_directory=True)
        self.config(f'[build]\nbuild-dir = "{builds}/rv {{workspace-path-hash}}"\n')
        env = self.env()
        self.prepare(env)
        admitted, env1 = self.admit(env)
        digest = hashlib.sha256(os.fsencode(self.work.resolve())).hexdigest()[:16]
        self.assertEqual(admitted, self.store.resolve() / f"rv {digest}")
        # A root alone would lose the custom name; the template travels in a private config.
        self.assertNotIn("RAVEN_BUILD_ROOT", env1)
        private = Path(env1["XDG_CONFIG_HOME"]) / "raven" / "config.toml"
        self.assertIn("{workspace-path-hash}", private.read_text(encoding="utf-8"))
        self.assertTrue(Path(json_leaf(private)).is_absolute())

    def test_tilde_custom_leaf_is_made_absolute(self):
        self.config('[build]\nbuild-dir = "~/vol/rv-{workspace-path-hash}"\n')
        env = self.env()
        self.prepare(env)
        admitted, env1 = self.admit(env)
        self.assertEqual(admitted.parent, (self.home / "vol").resolve())
        self.assertTrue(Path(json_leaf(Path(env1["XDG_CONFIG_HOME"]) / "raven" / "config.toml")).is_absolute())

    # -- python children --------------------------------------------------------------------

    def test_guards_use_driver_interpreter(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.prepare(env)
        calls = self.probe("""
home = check.admit_placement(check.REPO, dict(os.environ))
gate = check.Gate(home)
calls = []
gate.run_step = lambda name, argv, **kw: (calls.append([str(a) for a in argv]) or (0, ""))
gate.dependencies()
print(json.dumps({"calls": calls, "python": sys.executable}))
""", env, self.alias)
        self.assertEqual(len(calls["calls"]), 5)
        for argv in calls["calls"]:
            self.assertEqual(argv[0], calls["python"])
        self.assertFalse(self.marker.exists())

    def test_failing_guard_still_fails_gate(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.prepare(env)
        result = self.probe("""
home = check.admit_placement(check.REPO, dict(os.environ))
gate = check.Gate(home)
gate.dependencies()
print(json.dumps({"failures": gate.failures}))
""", env, self.alias)
        self.assertTrue(any(f.startswith("deps-parent") for f in result["failures"]))
        self.assertEqual(len(result["failures"]) >= 5, True)
        self.assertFalse(self.marker.exists())

    # -- refusal ----------------------------------------------------------------------------

    def refuse(self, env):
        before = snapshot(self.base)
        proc = self.sh([sys.executable, "-B", HERE / "check.py"], env, cwd=self.alias)
        self.assertNotEqual(proc.returncode, 0, proc.stdout)
        self.assertIn("refused", proc.stderr)
        self.assertEqual(snapshot(self.base), before, "refusal touched the fixture")
        self.assertFalse(self.marker.exists())
        self.assertFalse(any("media-playback-check" in key for key in snapshot(self.base)))

    def configured(self, env):
        path = self.lookup("builds path", env)
        path.mkdir(parents=True)
        return path

    def stub_raven(self, source):
        path = self.work / "bin/raven"
        path.unlink(missing_ok=True)
        path.write_text(f"#!{sys.executable}\n" + source, encoding="utf-8")
        path.chmod(0o755)

    def stale_executable(self, directory):
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "sentinel").write_text("keep", encoding="utf-8")
        stale = directory / "raven"
        stale.write_text(f'#!/bin/sh\necho stale >> "{self.base / "stale-ran"}"\n', encoding="utf-8")
        stale.chmod(0o755)

    def test_refuse_nonempty_wrong_local_directory(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.configured(env)
        self.stale_executable(self.work / ".raven")
        self.refuse(env)

    def test_refuse_wrong_link(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.configured(env)
        other = self.base / "other storage"
        self.stale_executable(other)
        (self.work / ".raven").symlink_to(other, target_is_directory=True)
        self.refuse(env)

    def test_refuse_dangling_link(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.configured(env)
        (self.work / ".raven").symlink_to(self.base / "gone", target_is_directory=True)
        self.refuse(env)

    def test_admits_output_without_link(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        target = self.configured(env)
        before = snapshot(self.base)
        admitted = self.probe("print(json.dumps(str(check.admit_placement(check.REPO, dict(os.environ)))))", env, self.alias)
        self.assertEqual(Path(admitted), target)
        self.assertEqual(snapshot(self.base), before)

    def test_refuses_missing_output_directory(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        target = self.lookup("builds path", env)
        self.refuse(env)
        self.assertFalse(target.exists())

    def test_refuse_invalid_config(self):
        for text in ('[build]\nbuild-dir = ""\n', "build = 3\n", "not toml ["):
            with self.subTest(text=text):
                self.config(text)
                self.refuse(self.env())

    def test_refuse_failed_lookup_with_plausible_stdout(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.prepare(env)
        good = self.lookup("builds path", env)
        for failing in ("builds", "home"):
            with self.subTest(failing=failing):
                self.stub_raven(
                    "import sys\n"
                    f"print({str(good)!r})\n"
                    f"sys.exit(1 if sys.argv[1] == {failing!r} else 0)\n")
                self.refuse(env)

    def test_refuse_stale_active_home_when_path_and_slot_agree(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.prepare(env)
        good = self.lookup("builds path", env)
        stale = self.base / "stale home"
        self.stale_executable(stale)
        self.stub_raven(
            "import sys\n"
            f"print({str(stale)!r} if sys.argv[1] == 'home' else {str(good)!r})\n")
        self.refuse(env)

    def test_sterile_env_refuses_drift_from_admitted_placement(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.prepare(env)
        other = self.base / "elsewhere"
        other.mkdir()
        result = self.probe(f"""
try:
    check.sterile_env(check.REPO, Path({str(other)!r}), dict(os.environ), Path(os.environ["HOME"]) / "new")
    print(json.dumps("accepted"))
except check.PlacementError:
    print(json.dumps("refused"))
""", env, self.alias)
        self.assertEqual(result, "refused")
        self.assertFalse(self.marker.exists())

    def test_refuse_empty_or_relative_lookup(self):
        env = self.env(RAVEN_BUILD_ROOT=self.root)
        self.prepare(env)
        for output in ("", "relative/path", "two\nlines"):
            with self.subTest(output=output):
                self.stub_raven(f"print({output!r})\n")
                self.refuse(env)


def json_leaf(config):
    import tomllib
    with config.open("rb") as stream:
        return tomllib.load(stream)["build"]["build-dir"]


if __name__ == "__main__":
    unittest.main()
