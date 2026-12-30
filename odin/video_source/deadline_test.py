"""Every real child of the video and media checks gets at least the shared 1800-second floor.

The inventory half reads the launches from the syntax tree, so a new short deadline or a launch
without one fails here. The recorder half stubs the launch and compares the limit the child
really received with the header its transcript records. No process is started.
"""
import ast
import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
TREES = ("odin/video_source", "odin/media_playback")
FLOOR = 1800
sys.path.append(str(ROOT / "scripts"))
import check_jobs  # noqa: E402

LAUNCHES = {"run", "check_output", "check_call", "call"}


def files():
    for tree in TREES:
        yield from sorted((ROOT / tree).rglob("*.py"))


def assigned(tree):
    return {target.id: node.value for node in tree.body if isinstance(node, ast.Assign)
            for target in node.targets if isinstance(target, ast.Name)}


def defaults(function):
    """Every parameter default of a function, keyword-only ones included."""
    spec = function.args
    positional = spec.args[len(spec.args) - len(spec.defaults):]
    keyword = [(a, d) for a, d in zip(spec.kwonlyargs, spec.kw_defaults) if d is not None]
    return {a.arg: d for a, d in [*zip(positional, spec.defaults), *keyword]}


def seconds(node, names, parameters):
    """The limit this expression can be shown to have, or None."""
    if isinstance(node, ast.Constant) and isinstance(node.value, (int, float)):
        return node.value
    if isinstance(node, ast.Attribute) and ast.unparse(node) == "check_jobs.TIMEOUT":
        return check_jobs.TIMEOUT
    if isinstance(node, ast.Name):
        if node.id in parameters:
            return seconds(parameters[node.id], names, {})
        if node.id in names:
            return seconds(names[node.id], names, {})
    return None


class Inventory(unittest.TestCase):
    def test_every_launch_and_wait_has_the_floor(self):
        short = []
        launched = 0
        for path in files():
            tree = ast.parse(path.read_text(encoding="utf-8"))
            names = assigned(tree)
            imported = {alias.asname or alias.name: node.module for node in ast.walk(tree)
                        if isinstance(node, ast.ImportFrom) for alias in node.names}
            if imported.get("TIMEOUT") == "run":
                names["TIMEOUT"] = assigned(ast.parse((path.parent / "run.py").read_text()))["TIMEOUT"]
            scopes = [(tree, {})]
            for node in ast.walk(tree):
                if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                    scopes.append((node, defaults(node)))
            owner = {}
            for scope, parameters in scopes:
                for node in ast.walk(scope):
                    owner[node] = parameters  # inner scopes come later and win
            for node in ast.walk(tree):
                if not isinstance(node, ast.Call):
                    continue
                function = ast.unparse(node.func)
                launch = function.startswith("subprocess.") and function.split(".")[1] in LAUNCHES
                limits = [k.value for k in node.keywords if k.arg == "timeout"]
                if launch:
                    launched += 1
                    if not limits:
                        short.append((str(path.relative_to(ROOT)), node.lineno, "no limit"))
                # A test's stubbed call may simulate any expiry; a product call may not.
                if not launch and path.name.endswith("_test.py"):
                    continue
                for limit in limits:
                    value = seconds(limit, names, owner.get(node, {}))
                    if value is None or value < FLOOR:
                        short.append((str(path.relative_to(ROOT)), node.lineno, ast.unparse(limit)))
        self.assertGreater(launched, 25)
        self.assertEqual(short, [])

    def test_parameter_defaults_have_the_floor(self):
        short = []
        for path in files():
            tree = ast.parse(path.read_text(encoding="utf-8"))
            names = assigned(tree)
            for node in ast.walk(tree):
                if not isinstance(node, ast.FunctionDef):
                    continue
                for argument, default in defaults(node).items():
                    if argument == "timeout":
                        value = seconds(default, names, {})
                        if value is None or value < FLOOR:
                            short.append((str(path.relative_to(ROOT)), node.name, ast.unparse(default)))
        self.assertEqual(short, [])


def load(name, relative):
    path = ROOT / relative
    sys.path.insert(0, str(path.parent))
    try:
        spec = importlib.util.spec_from_file_location(name, path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module
    finally:
        sys.path.remove(str(path.parent))


class Recorders(unittest.TestCase):
    """The header of a transcript states the limit its child was given."""

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        self.done = subprocess.CompletedProcess(["tool"], 0, "out", "")

    def limit(self, run, header):
        self.assertEqual(run.call_args.kwargs["timeout"], header)
        self.assertGreaterEqual(header, FLOOR)

    def test_video_gate(self):
        check = load("video_check", "odin/video_source/check.py")
        gate = check.Gate(self.work, {})
        with mock.patch.object(check.subprocess, "run", return_value=self.done) as run, \
                mock.patch("sys.stdout", io.StringIO()):
            gate.run("default", ["tool"])
            self.limit(run, json.loads((self.work / "default.log").read_text().splitlines()[0])["timeout"])
            gate.run("long", ["tool"], timeout=3600)
            self.limit(run, 3600)

    def test_region_stage(self):
        check = load("region_check", "odin/video_source/region/check.py")
        with mock.patch.object(check.subprocess, "run", return_value=self.done) as run:
            check.run_stage(self.work, "stage", [["tool"]])
        self.limit(run, json.loads((self.work / "stage.log").read_text().splitlines()[0])["timeout"])

    def test_command_replay(self):
        audit = load("command_audit", "odin/video_source/region/commands/audit.py")
        with mock.patch.object(audit.subprocess, "run", return_value=self.done) as run:
            audit.recorded_replay(["tool"], self.work / "replay.log")
        self.limit(run, json.loads((self.work / "replay.log").read_text().splitlines()[0])["timeout"])

    def test_benchmark_command(self):
        benchmark = load("region_benchmark", "odin/video_source/region/benchmark/run.py")
        with mock.patch.object(benchmark.subprocess, "run", return_value=self.done) as run:
            benchmark.recorded_command(["tool"], self.work, "case", {})
        self.limit(run, json.loads((self.work / "case.json").read_text())["timeout_seconds"])

    def test_lifecycle_expiry_names_the_limit(self):
        lifecycle = load("lifecycle_check", "odin/video_source/verify_lifecycle.py")
        expiry = subprocess.TimeoutExpired(["tool"], FLOOR, output=b"", stderr=b"")
        with mock.patch.object(lifecycle.subprocess, "run", side_effect=expiry) as run, \
                mock.patch("sys.stdout", io.StringIO()):
            with self.assertRaises(subprocess.TimeoutExpired):
                lifecycle.run(self.work, "expiry", ["tool"])
        limit = run.call_args.kwargs["timeout"]
        self.assertGreaterEqual(limit, FLOOR)
        self.assertIn(f"timeout after {limit} seconds", (self.work / "expiry.log").read_text())


if __name__ == "__main__":
    unittest.main()
