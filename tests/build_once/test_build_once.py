"""The Raven build task under overlap, replacement and failure.

The run lines come from mise.toml and run in a disposable project against a fake
compiler, which writes its output in place and slowly, as a linker may. Overlap is
observed, not timed: the first compiler holds its half-written image until the second
build has found the lock held.
"""
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "scripts"))
from check_jobs import TIMEOUT  # noqa: E402

TASKS = {"build:cli": "bin/raven"}


class BuildInputs(unittest.TestCase):
    def test_cli_tracks_pinned_raven_build_inputs(self):
        task = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]["build:cli"]
        raven_task = tomllib.loads((ROOT / "vendor/raven/mise.toml").read_text())["tasks"]["build:raven"]
        sources = set(task["sources"])
        self.assertEqual(
            {pattern for pattern in sources if pattern.startswith("vendor/")},
            {f"vendor/raven/{pattern}" for pattern in raven_task["sources"]},
        )
        args = shlex.split(task["run"])
        build_args = args[:args.index("--")]
        self.assertEqual(
            {build_args[index + 1] for index, arg in enumerate(build_args) if arg == "--input"},
            sources - {"scripts/build_once.py"},
        )


# The fake compiler logs each call, writes half an image, waits for the gate and
# writes the rest. The image is a script that can install and link itself.
FAKE_ODIN = r'''#!{python}
import os, sys, time
from pathlib import Path
if sys.argv[1] == "version":
    print("fake 1")
    sys.exit(0)
state = Path(os.environ["FAKE_STATE"])
out = next(a[5:] for a in sys.argv if a.startswith("-out:"))
package = sys.argv[2]
with open(state / "calls", "a") as log:
    log.write(package + "\n")
source = Path(package, "main.odin").read_text().strip()
image = """#!/bin/sh
case "$1" in
  install) mkdir -p "$2" && cp "$0" "$2/raven.new.$$" && mv "$2/raven.new.$$" "$2/raven" && "$2/raven" self-link "$2" ;;
  self-link) for a in raven-ir raven-lean raven-quint; do ln -sf raven "$2/$a"; done ;;
  wait) touch "$2.ready"; while [ ! -e "$2" ]; do sleep 0.02; done; echo "waited VERSION" ;;
  *) echo VERSION ;;
esac
""".replace("VERSION", source)
with open(out, "w") as stream:
    stream.write(image[:40])
    stream.flush()
    (state / "half").touch()
    deadline = time.time() + {timeout}
    while (state / "hold").exists():
        if time.time() > deadline:
            sys.exit("fake compiler: the hold was never released")
        time.sleep(0.02)
    if os.environ.get("FAKE_FAIL"):
        sys.exit(3)
    stream.write(image[40:])
os.chmod(out, 0o755)
'''

# Loaded by the Python of every build: it reports a lock that another process holds
# and then waits for it as the caller asked.
OBSERVE_LOCK = r'''
import fcntl, os
from pathlib import Path
_flock = fcntl.flock
def flock(file, operation):
    if operation == fcntl.LOCK_EX:
        try:
            return _flock(file, operation | fcntl.LOCK_NB)
        except BlockingIOError:
            (Path(os.environ["FAKE_STATE"]) / "contended").touch()
    return _flock(file, operation)
fcntl.flock = flock
'''


class BuildOnce(unittest.TestCase):
    def setUp(self):
        holder = tempfile.TemporaryDirectory(prefix="build once ")
        self.addCleanup(holder.cleanup)
        self.project = Path(holder.name).resolve()
        self.state = self.project / "state"
        for part in ("state", "tools", "scripts"):
            (self.project / part).mkdir()
        if (ROOT / "scripts/build_once.py").exists():
            shutil.copy(ROOT / "scripts/build_once.py", self.project / "scripts")
        tasks = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]
        for pattern in tasks["build:cli"]["sources"]:
            if pattern.startswith("vendor/"):
                source = self.project / pattern.replace("*", "main")
                source.parent.mkdir(parents=True, exist_ok=True)
                source.write_text("raven-v1\n")
        tool = self.project / "tools/odin"
        tool.write_text(FAKE_ODIN.replace("{python}", sys.executable).replace("{timeout}", str(TIMEOUT)))
        tool.chmod(0o755)
        (self.project / "tools/sitecustomize.py").write_text(OBSERVE_LOCK)
        self.env = dict(os.environ, FAKE_STATE=str(self.state), PYTHONPATH=str(tool.parent),
                        PATH=f"{tool.parent}{os.pathsep}{os.environ['PATH']}")
        self.env.pop("FAKE_FAIL", None)
        self.tasks = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]
        self.started = []
        self.addCleanup(self.reap)

    def reap(self):
        """End what a failed case left running: the whole group, build and compiler too."""
        for process in self.started:
            if process.poll() is None:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            process.communicate(timeout=TIMEOUT)

    def start(self, task, **env):
        run = self.tasks[task]["run"]
        script = "\n".join(["set -e", *([run] if isinstance(run, str) else run)])
        process = subprocess.Popen(["sh", "-c", script], cwd=self.project, env=dict(self.env, **env),
                                   stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True, start_new_session=True)
        self.started.append(process)
        return process

    def finish(self, process):
        output, _ = process.communicate(timeout=TIMEOUT)
        return process.returncode, output

    def build(self, task, **env):
        code, output = self.finish(self.start(task, **env))
        self.assertEqual(code, 0, output)

    def calls(self):
        log = self.state / "calls"
        return len(log.read_text().splitlines()) if log.exists() else 0

    def launch(self, dest):
        return subprocess.check_output([str(self.project / dest)], text=True, timeout=TIMEOUT).strip()

    def change(self, task, version):
        (self.project / "vendor/raven/cli/main.odin").write_text(version + "\n")

    def wait_for(self, path):
        deadline = time.time() + TIMEOUT
        while not path.exists():
            self.assertLess(time.time(), deadline, f"{path} never appeared")
            time.sleep(0.02)

    def wait_for_contention(self, second, before):
        """Until the second build finds the lock held. Passing it by or never reaching it fails."""
        deadline = time.time() + TIMEOUT
        while not (self.state / "contended").exists():
            self.assertEqual(self.calls() - before, 1, "the second build reached the compiler beside the first")
            self.assertIsNone(second.poll(), "the second build ended without meeting the held lock")
            self.assertLess(time.time(), deadline, "the second build never met the held lock")
            time.sleep(0.02)

    def test_overlapping_first_builds_compile_once(self):
        for task, dest in TASKS.items():
            with self.subTest(task):
                before = self.calls()
                (self.state / "half").unlink(missing_ok=True)
                (self.state / "hold").touch()
                first = self.start(task)
                self.wait_for(self.state / "half")
                # The image is half written: nothing may be published yet.
                self.assertFalse((self.project / dest).exists())
                (self.state / "contended").unlink(missing_ok=True)
                second = self.start(task)
                self.wait_for_contention(second, before)
                self.assertFalse((self.project / dest).exists())
                (self.state / "hold").unlink()
                for process in (first, second):
                    code, output = self.finish(process)
                    self.assertEqual(code, 0, output)
                self.assertEqual(self.calls() - before, 1)
                self.assertTrue(self.launch(dest).endswith("v1"))

    def test_replacement_keeps_the_running_image_and_reruns_compile_nothing(self):
        for task, dest in TASKS.items():
            with self.subTest(task):
                self.change(task, "raven-v1")  # both tasks compile the same sources
                self.build(task)
                path = self.project / dest
                old_bytes, old_inode = path.read_bytes(), path.stat().st_ino
                gate = self.state / f"release-{path.parent.name}"
                running = subprocess.Popen([str(path), "wait", str(gate)], stdout=subprocess.PIPE, text=True,
                                           start_new_session=True)
                self.started.append(running)
                self.wait_for(Path(f"{gate}.ready"))  # the old image is open and running
                with open(path, "rb") as held:
                    self.change(task, "next-v2")
                    (self.state / "half").unlink(missing_ok=True)
                    (self.state / "hold").touch()
                    update = self.start(task)
                    self.wait_for(self.state / "half")
                    self.assertEqual((path.read_bytes(), path.stat().st_ino), (old_bytes, old_inode))
                    (self.state / "hold").unlink()
                    code, output = self.finish(update)
                    self.assertEqual(code, 0, output)
                    self.assertEqual((os.fstat(held.fileno()).st_ino, held.read()), (old_inode, old_bytes))
                gate.touch()
                self.assertTrue(running.communicate(timeout=TIMEOUT)[0].strip().endswith("v1"))
                self.assertEqual(self.launch(dest), "next-v2")
                before, inode = self.calls(), path.stat().st_ino
                self.build(task)
                self.build(task)
                self.assertEqual((self.calls(), path.stat().st_ino), (before, inode))

    def test_failed_build_preserves_the_old_image(self):
        for task, dest in TASKS.items():
            with self.subTest(task):
                self.change(task, "raven-v1")  # both tasks compile the same sources
                self.build(task)
                path = self.project / dest
                old = path.read_bytes(), path.stat().st_ino
                self.change(task, "next-v2")
                code, output = self.finish(self.start(task, FAKE_FAIL="1"))
                self.assertNotEqual(code, 0, output)
                self.assertEqual((path.read_bytes(), path.stat().st_ino), old)
                self.build(task)
                self.assertEqual(self.launch(dest), "next-v2")

    def test_clean_bootstrap_links_aliases_and_restores_a_missing_one(self):
        self.build("build:cli")
        alias = self.project / "bin/raven-quint"
        self.assertTrue(os.path.samefile(alias, self.project / "bin/raven"))
        alias.unlink()
        before = self.calls()
        self.build("build:cli")
        self.assertTrue(os.path.samefile(alias, self.project / "bin/raven"))
        self.assertEqual(self.calls(), before)


if __name__ == "__main__":
    unittest.main()
