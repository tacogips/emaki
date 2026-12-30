"""Exercise bootstrap failure before any verification log can be opened."""
from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time
import tomllib
import unittest
from unittest.mock import patch

import raven_workflow as workflow

# The shared floor, written out: a 1,799 s limit is refused although the child takes only that long.
SHARED = 1800
CHILD_SECONDS = 1799

# Starts a grandchild that keeps the output pipe, records both ids, then waits for it.
PARENT = """import os, subprocess, sys
child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(120)"])
with open(sys.argv[1], "w") as out:
    out.write(f"{os.getpid()} {child.pid}")
child.wait()
"""


# Two children that keep the output pipe: one in the command's group and one in its own, as
# `mise run` starts each task. With "forwards" the parent passes SIGTERM on as mise does; with
# "stubborn" the second ignores it, so only the listing can reach it.
TWO = """import os, signal, subprocess, sys
sleep = "import signal, sys, time; sys.argv[1:] and signal.signal(signal.SIGTERM, signal.SIG_IGN); print(flush=True); time.sleep(60)"
one = subprocess.Popen([sys.executable, "-c", sleep], stdout=subprocess.PIPE)
two = subprocess.Popen([sys.executable, "-c", sleep, *[a for a in sys.argv[2:] if a == "stubborn"]], stdout=subprocess.PIPE, process_group=0)
one.stdout.readline(), two.stdout.readline()
if "registers" in sys.argv:
    sys.path.insert(0, sys.argv[-1])
    import raven_workflow
    getattr(raven_workflow, "register_group", lambda group: None)(two.pid)
if "forwards" in sys.argv:
    signal.signal(signal.SIGTERM, lambda *_: (os.killpg(two.pid, signal.SIGTERM), sys.exit(1)))
with open(sys.argv[1], "w") as out:
    out.write(f"{os.getpid()} {one.pid} {two.pid}")
two.wait()
"""

# A nested run: the command itself bounds a pipe-holding tree, as video-source does under video-region.
NESTED = """import sys
sys.path.insert(0, sys.argv[1])
import raven_workflow
raven_workflow.run_bounded([sys.executable, "-c", sys.argv[2], sys.argv[3]], timeout=60)
"""


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


class Budgets(unittest.TestCase):
    def clock(self, answers, seen):
        def run(command, *, timeout=None, **kwargs):
            seen.append((command, timeout))
            if timeout is None or timeout < SHARED:
                raise subprocess.TimeoutExpired(command, timeout or 0)
            return subprocess.CompletedProcess(command, 0, stdout=answers.pop(0), stderr="")
        return run

    def test_setup_children_get_the_shared_limit(self):
        with workflow.scratch_run() as directory:
            for requested in (600, 6500):
                seen = []
                with patch("subprocess.run", self.clock(["built", directory + "\n"], seen)):
                    workflow.prepare_raven(requested)
                self.assertEqual([limit for _, limit in seen], [max(requested, SHARED), SHARED])
            seen = []
            previous = Path.cwd()
            try:
                os.chdir(directory)
                with patch("subprocess.run", self.clock(["", directory + "\n"], seen)):
                    workflow.prepare_storage()
                self.assertEqual([limit for _, limit in seen], [SHARED, SHARED])
            finally:
                os.chdir(previous)

    def test_setup_expiry_is_incomplete(self):
        expired = subprocess.TimeoutExpired("setup", SHARED)
        output = io.StringIO()
        with patch("subprocess.run", side_effect=expired), redirect_stdout(output), \
                self.assertRaises(SystemExit):
            workflow.prepare_storage()
        report = json.loads(output.getvalue())
        self.assertIs(report["passed"], False)
        self.assertIn("timed out", report.get("incomplete", ""))

    def expire(self, script, *extra, path=None, count=3):
        """Expire a real tree and return once every recorded process is gone."""
        with workflow.scratch_run() as directory:
            ids = Path(directory) / "ids"
            environment = {}
            if path is not None:
                listing = Path(directory) / "bin"
                listing.mkdir()
                if path:
                    (listing / "ps").write_text(path)
                    (listing / "ps").chmod(0o755)
                environment["PATH"] = str(listing)
            sibling = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
            recorded = []
            try:
                started = time.monotonic()
                with patch.dict(os.environ, environment), patch.object(workflow, "GRACE", 2), \
                        self.assertRaises(subprocess.TimeoutExpired):
                    workflow.run_bounded([sys.executable, "-c", script, *extra, str(ids), *self.flags],
                                         timeout=15, stdout=subprocess.PIPE, text=True)
                self.assertLess(time.monotonic() - started, 55)
                recorded = list(map(int, ids.read_text().split()))
                self.assertEqual(len(recorded), count)
                for pid in recorded:
                    for _ in range(100):
                        if not alive(pid):
                            break
                        time.sleep(0.1)
                    self.assertFalse(alive(pid), pid)
                self.assertIsNone(sibling.poll(), "an unrelated child of the caller was signalled")
            finally:
                for pid in recorded:
                    if alive(pid):
                        os.kill(pid, signal.SIGKILL)
                sibling.kill()
                sibling.wait()

    flags = ()

    def test_expiry_reaches_a_separate_group(self):
        self.flags = ("stubborn",)
        self.expire(TWO)

    def test_expiry_needs_no_listing(self):
        """Neither PATH's ps nor the system one: only forwarding reaches the separate group."""
        self.flags = ("forwards",)
        listed, real = [], workflow.process_rows

        def rows():
            listed.append(real())
            return listed[-1]

        with patch.object(workflow, "SYSTEM_PS", "/nonexistent/ps"), \
                patch.object(workflow, "process_rows", rows):
            self.expire(TWO, path="")
        self.assertTrue(listed)
        self.assertEqual(listed, [None] * len(listed))

    def test_no_path_lookup_still_reaches_a_separate_group(self):
        for flags in ((), ("stubborn",)):
            with self.subTest(flags=flags):
                self.flags = flags
                self.expire(TWO, path="")

    def test_total_discovery_loss_reaches_registered_groups(self):
        scripts = str(Path(__file__).resolve().parent)
        for flags in (("registers",), ("stubborn", "registers")):
            with self.subTest(flags=flags), patch.object(workflow, "groups_of", lambda child: {child}):
                self.flags = (*flags, scripts)
                self.expire(TWO)

    def test_total_discovery_loss_reaches_a_nested_run(self):
        scripts = str(Path(__file__).resolve().parent)
        with patch.object(workflow, "groups_of", lambda child: {child}):
            self.expire(NESTED, scripts, PARENT, count=2)

    def test_a_listing_that_works_only_once_strands_nothing(self):
        self.flags = ("stubborn",)
        self.expire(TWO, path='#!/bin/sh\n/bin/rm "$0"\nexec /bin/ps "$@"\n')

    def test_nested_run_cannot_escape(self):
        scripts = str(Path(__file__).resolve().parent)
        for path in (None, ""):
            with self.subTest(listing=path):
                self.expire(NESTED, scripts, PARENT, path=path, count=2)

    def test_a_later_error_still_kills_and_reaps(self):
        class Child:
            pid, reaped = 1000000, False
            def poll(self):
                raise KeyboardInterrupt
            def wait(self):
                self.reaped = True
        for listed in ({1000000, 1000001, 1000002}, set()):
            sent, child = [], Child()
            with patch.object(workflow, "groups_of", return_value=listed), \
                    patch("os.killpg", lambda group, number: sent.append((group, number))), \
                    self.assertRaises(KeyboardInterrupt):
                workflow.end_tree(child, 1)
            for group in listed | {child.pid}:
                self.assertIn((group, signal.SIGTERM), sent)
                self.assertIn((group, signal.SIGKILL), sent)
            self.assertEqual({group for group, _ in sent}, listed | {child.pid})
            self.assertTrue(child.reaped)

    def test_a_lookup_failure_retries_the_system_listing(self):
        tried = []

        def listing(command, **options):
            tried.append(command[0])
            raise FileNotFoundError(command[0])

        with patch.object(workflow, "Popen", listing):
            self.assertEqual(workflow.groups_of(10), {10})
        self.assertEqual(tried, ["ps", "/bin/ps"])

    def test_listing_status_and_scope(self):
        rows = "10 1 10\n11 10 10\n12 11 12\n20 1 20\n%d 12 %d\n" % (os.getpid(), os.getpgrp())

        class Listing:
            def __init__(self, status):
                self.returncode = status
            def __enter__(self):
                return self
            def __exit__(self, *error):
                return False
            def communicate(self, timeout):
                return rows, None

        for status, expected in ((0, {10, 12}), (1, {10})):
            with patch.object(workflow, "Popen", return_value=Listing(status)):
                self.assertEqual(workflow.groups_of(10), expected)

    def test_expiry_leaves_no_child(self):
        with workflow.scratch_run() as directory:
            ids = Path(directory) / "ids"
            started = time.monotonic()
            with self.assertRaises(subprocess.TimeoutExpired):
                workflow.run_bounded([sys.executable, "-c", PARENT, str(ids)], timeout=15,
                                     stdout=subprocess.PIPE, text=True)
            # The grandchild holds the pipe: only its death lets the call return this soon.
            self.assertLess(time.monotonic() - started, 60)
            for pid in map(int, ids.read_text().split()):
                for _ in range(100):
                    if not alive(pid):
                        break
                    time.sleep(0.1)
                self.assertFalse(alive(pid), pid)

    def test_finished_child_keeps_its_status(self):
        result = workflow.run_bounded([sys.executable, "-c", "raise SystemExit(7)"], timeout=60)
        self.assertEqual(result.returncode, 7)


class Registry(unittest.TestCase):
    """The group registry under overlapping writers and short writes; every signal is mocked."""

    CHILD = 77001

    def setUp(self):
        scratch = workflow.scratch_run()
        self.addCleanup(scratch.cleanup)
        self.directory = Path(scratch.name)
        self.path = self.directory / "groups"
        self.path.touch()

    def add(self, group, sign=""):
        return workflow.register_group(group, sign, str(self.path))

    def assert_targets(self, *registered):
        """A child that never exits: TERM, then KILL, for exactly it and the registered groups."""
        class Child:
            pid, waited = self.CHILD, 0
            def poll(self):
                return None
            def wait(self):
                self.waited += 1

        sent, child = [], Child()
        with patch.object(workflow, "groups_of", lambda pid: {pid}), \
                patch("os.killpg", lambda group, number: sent.append((group, number))):
            workflow.end_tree(child, 0.1, str(self.path))
        expected = {self.CHILD, *registered}
        for number in (signal.SIGTERM, signal.SIGKILL):
            self.assertEqual(sorted(g for g, n in sent if n == number), sorted(expected))
        self.assertEqual({g for g, _ in sent}, expected)
        self.assertEqual(child.waited, 1)

    def overlap(self, first, second):
        """Run the second writer, on its own handle, when the first has opened its and is to write."""
        pending = [second]

        def interleave():
            if pending:
                pending.pop()()

        real_write, real_open = os.write, open

        def write(handle, data):
            interleave()
            return real_write(handle, data)

        def opened(*args, **options):
            handle = real_open(*args, **options)
            buffered = handle.write
            handle.write = lambda text: (interleave(), buffered(text))[1]
            return handle

        with patch("os.write", write), patch.object(workflow, "open", opened, create=True):
            first()
        self.assertEqual(pending, [], "the second writer never ran")

    def test_overlapping_additions_are_both_kept(self):
        self.overlap(lambda: self.add(77101), lambda: self.add(77102))
        self.assert_targets(77101, 77102)

    def test_an_overlapping_withdrawal_is_kept(self):
        self.add(81423)
        self.overlap(lambda: self.add(731), lambda: self.add(81423, "-"))
        self.assert_targets(731)

    def record(self, group, sign=""):
        self.path.write_bytes(b"")
        self.add(group, sign)
        return self.path.read_bytes()

    def test_a_short_record_names_no_group(self):
        whole, other = self.record(731), self.record(77102)
        for broken in (self.record(81423), self.record(81423, "-")):
            for cut in range(1, len(broken)):
                with self.subTest(broken=broken[:cut]):
                    self.path.write_bytes(broken[:cut])
                    self.assert_targets()
                    self.add(731)
                    self.assert_targets(731)
                    self.path.write_bytes(whole + other + broken[:cut])
                    self.add(731, "-")
                    self.assert_targets(77102)

    def test_a_short_write_is_reported(self):
        real = os.write
        with patch("os.write", lambda handle, data: real(handle, data[:-1])):
            self.assertIs(self.add(81423), False)
        self.assertIs(self.add(731), True)
        self.assert_targets(731)

    def test_reserved_groups_and_a_missing_registry(self):
        for group in (0, 1, os.getpgrp(), 5):
            self.add(group)
        self.assert_targets(5)
        missing = self.directory / "ended"
        self.assertIs(workflow.register_group(5, paths=str(missing)), True)
        self.assertFalse(missing.exists())

    def test_a_failed_publication_ends_the_child(self):
        # A directory cannot be written: the enclosing run would never learn of the group.
        with patch.dict(os.environ, {workflow.REGISTRIES: str(self.directory)}), \
                patch.object(workflow, "GRACE", 1), \
                patch.object(workflow, "end_tree", wraps=workflow.end_tree) as ended:
            with self.assertRaises(OSError):
                workflow.run_bounded([sys.executable, "-c", "import time; time.sleep(60)"], timeout=5)
        child = ended.call_args.args[0]
        self.assertIsNotNone(child.returncode)
        self.assertFalse(alive(child.pid))


class TaskConsumer(unittest.TestCase):
    """The report consumer inside verify:video-region, run as the task writes it."""

    def consume(self, report):
        root = Path(__file__).resolve().parents[1]
        task = tomllib.loads((root / "mise.toml").read_text())["tasks"]["verify:video-region"]["run"]
        program = task.split("<<'PY'\n", 1)[1].rsplit("\nPY\n", 1)[0]
        commands = []

        def run(command, **options):
            commands.append(command[2:])
            return subprocess.CompletedProcess(command, 0, stdout=json.dumps(report))

        out, err = io.StringIO(), io.StringIO()
        with patch("subprocess.run", run), redirect_stdout(out), redirect_stderr(err), \
                self.assertRaises(SystemExit) as exit:
            exec(compile(program, "verify:video-region", "exec"), {})
        self.assertEqual(commands, [
            ["scripts/test_raven_workflow.py"],
            [".riela/workflows/video-region/test_verify.py"],
            [".riela/workflows/video-source/test_verify.py"],
            [".riela/workflows/video-region/verify.py"],
        ])
        return exit.exception.code, out.getvalue() + err.getvalue()

    def test_only_a_logged_success_passes(self):
        log = str(Path(__file__).resolve())
        for report, reason in (
                (dict(passed=False, error="setup refused"), "setup refused"),
                (dict(passed=False, incomplete="build timed out"), "build timed out"),
                (dict(passed=True), ""),
                (dict(passed=True, log=log + ".absent"), ""),
                (dict(passed=True, log=log, incomplete="nested timed out"), "nested timed out"),
                (dict(passed=1, log=log), log)):
            with self.subTest(report=report):
                code, said = self.consume(report)
                self.assertEqual(code, 1)
                self.assertIn(reason, said)
        code, said = self.consume(dict(passed=True, log=log))
        self.assertEqual((code, said), (0, log + "\n"))


class WorkflowStorage(unittest.TestCase):
    def test_storage_precedes_output(self):
        for code in (0, 1):
            with self.subTest(code=code), workflow.scratch_run() as directory:
                previous = Path.cwd()
                try:
                    os.chdir(directory)
                    output = io.StringIO()
                    with patch("subprocess.run", return_value=subprocess.CompletedProcess(
                            [], code, stdout="", stderr="setup refused" if code else "")) as run, \
                            redirect_stdout(output), self.assertRaises(SystemExit):
                        workflow.prepare_storage()
                    self.assertEqual(run.call_args_list[0].args[0], ["mise", "run", "builds:prepare"])
                    self.assertIs(json.loads(output.getvalue())["passed"], False)
                    self.assertFalse(Path(".raven").exists())
                finally:
                    os.chdir(previous)

    def test_shared_home_is_not_a_scratch_directory(self):
        with workflow.scratch_run() as directory:
            home = Path(directory) / "with spaces"
            home.mkdir()
            def run(command, **kwargs):
                if command == ["mise", "run", "builds:prepare"]:
                    return subprocess.CompletedProcess(command, 0)
                self.assertEqual(command[1:], ["home", "--project", Path(directory)])
                return subprocess.CompletedProcess(command, 0, stdout=str(home) + "\n")

            previous = Path.cwd()
            try:
                os.chdir(directory)
                with patch("subprocess.run", run):
                    workflow.prepare_storage()
                self.assertFalse(Path(".raven").exists())
                with workflow.scratch_run() as other:
                    self.assertNotEqual(directory, other)
                    self.assertEqual(Path(other).parent, home.parent.parent)
                self.assertTrue(home.is_dir())
            finally:
                os.chdir(previous)

    def test_invalid_home_response(self):
        for answer in ("", "relative", "/one\n/two\n", __file__):
            with self.subTest(answer=answer), patch("subprocess.run", side_effect=[
                subprocess.CompletedProcess([], 0, stdout="built"),
                subprocess.CompletedProcess([], 0, stdout=answer),
            ]), self.assertRaises(ValueError):
                workflow.prepare_raven()


if __name__ == "__main__":
    unittest.main()
