"""Regression tests for the ffmpeg-source gate's admission, tool choice and cleanup.

Run from the repository root:

    mise exec -- python -B tests/ffmpeg_source/check_placement_test.py

Every case builds a synthetic checkout, HOME, Odin build root and stand-in tools
under TMPDIR with an explicit environment. No user setting or file is read or
written. The real check.py runs in a child process. Positive cases replace only
the verification stages.
"""

import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

REAL = Path(__file__).resolve().parents[2]
sys.path.append(str(REAL / "scripts"))
import check_jobs  # noqa: E402

GATE = "tests/ffmpeg_source/check.py"
COPIED = (GATE, "odin/media_playback/check.py", "scripts/raven_build_paths.py", "scripts/odin_paths.py",
          "scripts/check_modes.py", "scripts/check_jobs.py", "scripts/quint_evaluator.py", "scripts/lean_tools.py",
          "mise.toml")
# Runs in a child that imported the copied gate. Every launch and wait is replaced,
# so nothing is started and each limit is only recorded.
LIMIT_PROBE = """
import json, os, pathlib, signal, subprocess
seen, killed = {}, []
base = pathlib.Path(BASE)

class Done:
    returncode, stdout, stderr = 0, "/bin/sh\\n", ""

def launch(label, expire):
    def run(argv, **options):
        seen.setdefault(label, []).append(options.get("timeout"))
        if expire:
            raise subprocess.TimeoutExpired(argv, options.get("timeout"))
        return Done()
    check.subprocess.run = run

def expired(label, action):
    try:
        action()
    except subprocess.TimeoutExpired:
        return
    raise SystemExit(label + " swallowed its expiry")

shim = base / "shim bin"
shim.mkdir()
(shim / "ffmpeg").symlink_to(MISE)
shim_env = {"PATH": str(shim)}
for expire in (False, True):
    launch("capture", expire)
    capture = lambda: check.capture(["tool"], {})
    expired("capture", capture) if expire else capture()
    launch("shim", expire)
    lookup = lambda: check.real_program("ffmpeg", MISE, shim_env)
    expired("shim", lookup) if expire else lookup()

class Child:
    pid = 424242

    def __init__(self, expire):
        self.expire = expire

    def wait(self, timeout=None):
        seen.setdefault("reap" if self.expire is None else "stage", []).append(timeout)
        if self.expire:
            self.expire = None
            raise subprocess.TimeoutExpired("stage", timeout)
        return 0

def stage(expire):
    def popen(argv, **options):
        options["stdout"].write(b"stage output\\n")
        return Child(expire)
    check.subprocess.Popen = popen

run = base / "gate run"
(run / "logs").mkdir(parents=True)
check.os.killpg = lambda pid, sig: killed.append([pid, int(sig)])
gate = check.Gate(run, base, {}, {})
stage(False)
gate.step("default", ["tool"])
gate.step("longer", ["tool"], timeout=7200)
gate.step("shorter", ["tool"], timeout=5)
try:
    gate.step("unexpected", ["tool"], expect=1)
except check.Failed:
    pass
else:
    raise SystemExit("an unexpected exit passed")
stage(True)
expired("stage", lambda: gate.step("expiry", ["tool"]))
logs = {p.name: p.read_text() for p in sorted((run / "logs").iterdir())}
print(json.dumps({"seen": seen, "killed": killed, "logs": logs}))
"""

# A release no real Quint carries, so a hardcoded one cannot pass.
RELEASE = "v99.98.97"
OUTPUTS = {"odin": "odin version dev-2026-12-nightly:709b1cf", "quint": "0.35.0",
           "lean": "Lean (version 4.36.0, test, Release)"}

REPORT = """
def report(gate):
    print(json.dumps({"tools": gate.tools, "env": gate.env, "scratch": str(gate.scratch),
                      "run": str(gate.run)}))
check.stages = report
"""


def scratch_base():
    configured = os.environ.get("TMPDIR")
    if configured and Path(configured).is_dir():
        return Path(configured)
    proc = subprocess.run([sys.executable, "-I", "-B", str(REAL / "scripts/odin_paths.py")],
                          capture_output=True, text=True, check=True, timeout=check_jobs.TIMEOUT)
    return Path(proc.stdout.strip())


def snapshot(root):
    """Entry types, link targets, contents and modes of a whole tree."""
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


def script(path, body, mode=0o755):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
    path.chmod(mode)
    return path


class Placement(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="placement ", dir=scratch_base())
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        self.work = self.base / "check out" / "work tree"
        for rel in COPIED:
            (self.work / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(REAL / rel, self.work / rel)
        self.alias = self.base / "alias"
        self.alias.symlink_to(self.work, target_is_directory=True)
        self.home = self.base / "user home"
        (self.home / ".config").mkdir(parents=True)
        (self.base / "external volume").mkdir()
        (self.home / ".builds").symlink_to(self.base / "external volume", target_is_directory=True)
        self.odin_root = self.home / ".builds" / "odin"

        self.operator = self.base / "operator bin"
        for name in ("ffmpeg", "ffprobe"):
            script(self.operator / name, "exit 0")
        # Competing tools that must never be chosen.
        for name in ("odin", "quint", "lean"):
            script(self.operator / name, "echo wrong")
        self.pinned = {"odin": self.base / "pinned odin" / "odin",
                       "quint": self.base / "pinned quint" / "quint",
                       "lean": self.base / "pinned lean" / "bin" / "lean"}
        for name in self.pinned:
            self.tool(name, OUTPUTS[name])
        self.mise()
        self.evaluator = script(self.home / ".quint" / f"rust-evaluator-{RELEASE}" / "quint_evaluator",
                                "exit 0")

        proc = self.sh([sys.executable, "-I", "-B", self.work / "scripts/raven_build_paths.py",
                        "--project", self.work], self.env())
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.raven = script(self.work / ".raven" / "raven", "exit 0")

    # -- helpers ---------------------------------------------------------------------------

    def tool(self, name, output, release=RELEASE):
        marker = f"# QUINT_EVALUATOR_VERSION = \"{release}\"\n" if name == "quint" else ""
        script(self.pinned[name], f"{marker}echo {shlex.quote(output)}")

    def mise(self, fail=""):
        prefix = self.pinned["lean"].parents[1]
        script(self.operator / "mise", "\n".join([
            f'[ "$2" = {shlex.quote(fail)} ] && exit 1',
            'case "$1 $2" in',
            f'"which odin") echo {shlex.quote(str(self.pinned["odin"]))} ;;',
            f'"which quint") echo {shlex.quote(str(self.pinned["quint"]))} ;;',
            f'"where github:leanprover/lean4") echo {shlex.quote(str(prefix))} ;;',
            '*) exit 2 ;;',
            'esac']))

    def env(self):
        return {
            "PATH": os.pathsep.join([str(self.operator), "/usr/bin", "/bin"]),
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.home / ".config"),
            "RAVEN_BUILD_ROOT": str(self.home / ".builds" / "raven root"),
            "ODIN_BUILD_ROOT": str(self.odin_root),
        }

    def sh(self, argv, env):
        return subprocess.run([str(a) for a in argv], capture_output=True, text=True, env=env,
                              cwd=self.alias, check=False, timeout=check_jobs.TIMEOUT)

    def drive(self, patch):
        """Run the copied gate's main() after applying patch to the module."""
        code = (f"import json, shutil, sys\nsys.path.insert(0, {str(self.work / 'tests/ffmpeg_source')!r})\n"
                f"import check\n{patch}\nraise SystemExit(check.main())\n")
        return self.sh([sys.executable, "-I", "-B", "-c", code], self.env())

    def scratches(self):
        return list(self.odin_root.glob("*/run.*"))

    def refuse(self, reason, env=None):
        before = snapshot(self.base)
        proc = self.sh([sys.executable, "-B", self.work / GATE], env or self.env())
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("gate refused", proc.stderr)
        self.assertIn(reason, proc.stderr)
        self.assertEqual(snapshot(self.base), before, "refusal touched the fixture")

    # -- admission and tool choice ----------------------------------------------------------

    def test_admits_alias_and_pinned_tools(self):
        before = snapshot(self.home / ".quint")
        proc = self.drive(REPORT)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn("status=PASS", proc.stdout)
        report = json.loads(proc.stdout.splitlines()[0])
        tools, env, scratch = report["tools"], report["env"], Path(report["scratch"])
        for name, path in self.pinned.items():
            self.assertEqual(tools[name], str(path))
        for name in ("ffmpeg", "ffprobe"):
            self.assertEqual(tools[name], str(self.operator / name))
        self.assertEqual(env["PATH"].split(os.pathsep)[:2], [str(self.pinned[n].parent) for n in ("odin", "quint")])
        self.assertNotIn(str(self.pinned["lean"].parent), env["PATH"].split(os.pathsep))
        self.assertEqual(env["RAVEN_TOOL_LEAN"], str(self.pinned["lean"]))
        self.assertEqual(env["HOME"], str(scratch / "home"))
        self.assertEqual(env["QUINT_HOME"], str(scratch / "home" / ".quint"))
        self.assertEqual({env[v] for v in ("TMPDIR", "TMP", "TEMP")}, {str(scratch)})
        self.assertTrue(Path(report["run"]).parent.samefile(self.work / ".raven"))
        self.assertFalse(scratch.exists())
        self.assertEqual(snapshot(self.home / ".quint"), before)

    def test_looks_through_mise_shims(self):
        # The shims come first on PATH, as in a shell activated by mise.
        shims, managed = self.base / "shims", script(self.base / "managed" / "ffmpeg", "exit 0")
        shims.mkdir()
        for name in ("ffmpeg", "ffprobe"):
            (shims / name).symlink_to(self.operator / "mise")
        launcher = self.operator / "mise"
        launcher.write_text(launcher.read_text(encoding="utf-8").replace(
            "*) exit 2 ;;", f'"which ffmpeg") echo {shlex.quote(str(managed))} ;;\n*) exit 2 ;;'), encoding="utf-8")
        env = self.env()
        env["PATH"] = os.pathsep.join([str(shims), env["PATH"]])
        code = (f"import json, os, sys\nsys.path.insert(0, {str(self.work / 'tests/ffmpeg_source')!r})\n"
                "import check\nprint(json.dumps(check.resolve_tools(dict(os.environ))))\n")
        proc = self.sh([sys.executable, "-I", "-B", "-c", code], env)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        tools = json.loads(proc.stdout)
        self.assertEqual(tools["ffmpeg"], str(managed))  # mise knows the program
        self.assertEqual(tools["ffprobe"], str(self.operator / "ffprobe"))  # it does not: next on PATH
        for name in ("ffmpeg", "ffprobe"):  # only shims are left
            (self.operator / name).unlink()
        self.refuse("ffprobe is not on PATH", env)

    def test_refuses_forged_placement(self):
        slot = self.work / ".raven"
        target = slot.resolve()
        self.raven.chmod(0o644)
        self.refuse("executable .raven/raven")
        self.raven.unlink()
        self.refuse("executable .raven/raven")
        self.raven.mkdir()
        self.refuse("executable .raven/raven")
        self.raven.rmdir()
        script(self.raven, "exit 0")

        slot.unlink()
        self.refuse("missing or dangling")
        slot.symlink_to(self.base / "gone", target_is_directory=True)
        self.refuse("lookup")
        slot.unlink()
        other = self.base / "other storage"
        script(other / "raven", "exit 0")
        slot.symlink_to(other, target_is_directory=True)
        self.refuse("disagree")
        slot.unlink()
        script(slot / "raven", "exit 0")
        self.refuse("disagree")

        shutil.rmtree(slot)
        slot.symlink_to(target, target_is_directory=True)
        stub = self.work / "scripts/raven_build_paths.py"
        stub.write_text("import sys\n"
                        f"print({str(other)!r} if sys.argv[-1] == '--print-home' else {str(target)!r})\n",
                        encoding="utf-8")
        self.refuse("disagree")
        stub.write_text(f"print({str(target)!r})\nraise SystemExit(1)\n", encoding="utf-8")
        self.refuse("lookup failed")

    def test_refuses_drift_under_private_home(self):
        target = str((self.work / ".raven").resolve())
        (self.work / "scripts/raven_build_paths.py").write_text(
            "import os\n"
            f"same = os.environ['HOME'] == {str(self.home)!r}\n"
            f"print({target!r} if same else {str(self.base)!r})\n", encoding="utf-8")
        proc = self.drive(REPORT)
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("does not survive the sterile HOME", proc.stderr)
        self.assertIn("status=FAIL", proc.stdout)
        self.assertEqual(self.scratches(), [])

    def test_refuses_wrong_versions(self):
        for name, output in (("odin", "odin version dev-2026-11-nightly:abc"),
                             ("odin", "odin version dev-2026-12-rc1:abc"),
                             ("odin", "odin version dev-2026-12-nightlyx:abc"), ("quint", "0.35.1"),
                             ("quint", "10.35.0"), ("lean", "Lean (version 4.36.0-rc1, test)")):
            with self.subTest(name=name, output=output):
                self.tool(name, output)
                self.refuse(f"{name} ")
                self.tool(name, OUTPUTS[name])

    def test_refuses_unresolved_tools(self):
        for fail in ("odin", "quint", "github:leanprover/lean4"):
            with self.subTest(fail=fail):
                self.mise(fail)
                self.refuse("exited 1")
        (self.operator / "mise").unlink()
        self.refuse("mise is unavailable")
        self.mise()
        (self.operator / "ffprobe").unlink()
        env = dict(self.env(), PATH=str(self.operator))
        self.refuse("ffprobe is not on PATH", env)

    def test_refuses_bad_evaluator(self):
        self.evaluator.chmod(0o644)
        self.refuse("missing executable Rust evaluator")
        self.evaluator.unlink()
        self.refuse("missing executable Rust evaluator")
        self.evaluator.mkdir()
        self.refuse("missing executable Rust evaluator")
        self.evaluator.rmdir()
        script(self.evaluator, "exit 0")
        self.tool("quint", OUTPUTS["quint"], release="v99.98.96")
        self.refuse("rust-evaluator-v99.98.96")
        script(self.pinned["quint"], "echo 0.35.0")
        self.refuse("cannot derive one evaluator release")
        script(self.pinned["quint"], '# QUINT_EVALUATOR_VERSION = "v1.0.0"\n'
                                     '# QUINT_EVALUATOR_VERSION = "v2.0.0"\necho 0.35.0')
        self.refuse("cannot derive one evaluator release")

    # -- child limits -------------------------------------------------------------------------

    def test_child_limits_share_the_floor(self):
        floor = check_jobs.TIMEOUT
        self.assertGreaterEqual(floor, 1800)
        mise = str(self.operator / "mise")
        code = (f"import sys\nsys.path.insert(0, {str(self.work / 'tests/ffmpeg_source')!r})\n"
                f"import check\nBASE = {str(self.base)!r}\nMISE = {mise!r}\n{LIMIT_PROBE}")
        proc = self.sh([sys.executable, "-I", "-B", "-c", code], self.env())
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        report = json.loads(proc.stdout.splitlines()[-1])
        seen = report["seen"]
        self.assertEqual(seen["capture"], [floor, floor])
        self.assertEqual(seen["shim"], [floor, floor])
        self.assertEqual(seen["stage"], [floor, 7200, floor, floor, floor])
        self.assertEqual(seen["reap"], [None], "the killed child must be reaped without a limit")
        self.assertEqual(report["killed"], [[424242, int(signal.SIGKILL)]])
        self.assertEqual(len(report["logs"]), 5)
        self.assertEqual(set(report["logs"].values()), {"stage output\n"})

        # The limits of this harness itself: its shell and its scratch lookup.
        for expire in (False, True):
            limits = []

            def run(argv, **options):
                limits.append(options.get("timeout"))
                if expire:
                    raise subprocess.TimeoutExpired(argv, options.get("timeout"))
                return subprocess.CompletedProcess(argv, 0, f"{self.base}\n", "")

            with mock.patch.object(subprocess, "run", run), mock.patch.dict(os.environ, {"TMPDIR": ""}):
                for action in (lambda: self.sh(["tool"], {}), scratch_base):
                    if expire:
                        with self.assertRaises(subprocess.TimeoutExpired):
                            action()
                    else:
                        action()
            self.assertEqual(limits, [floor, floor])

    # -- cleanup ----------------------------------------------------------------------------

    def test_failed_stage_removes_scratch(self):
        proc = self.drive("def broken(gate):\n    raise check.Failed('stage broke')\ncheck.stages = broken")
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("stage broke", proc.stderr)
        self.assertIn("status=FAIL", proc.stdout)
        self.assertEqual(self.scratches(), [])

    def test_cleanup_failure_fails_gate(self):
        before = snapshot(self.home / ".quint")
        proc = self.drive(REPORT + "def refuse(path, *args, **kwargs):\n"
                          "    raise OSError('injected removal failure')\ncheck.shutil.rmtree = refuse")
        self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
        self.assertIn("injected removal failure", proc.stderr)
        self.assertIn("status=FAIL", proc.stdout)
        self.assertEqual(len(self.scratches()), 1)
        self.assertEqual(snapshot(self.home / ".quint"), before)


if __name__ == "__main__":
    unittest.main()
