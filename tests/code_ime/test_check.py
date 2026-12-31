"""Build counts and deadlines of the Code IME and Code editor drivers, with every process stubbed.

Nothing is compiled or run: subprocess.run and the probe helpers record argv and deadline and
answer as a clean or a changed runner would.

Usage: test_check.py SCRATCH_DIR. The directory is private to the run.
"""
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace

ROOT = Path.cwd().resolve()
sys.path.insert(0, str(ROOT / "tests"))
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs  # noqa: E402
import check_modes  # noqa: E402
import workspace_silent as silent  # noqa: E402


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tests" / name / "check.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Stub:
    """One driver's process calls. A binary is clean when its source tree was unchanged."""

    def __init__(self, module, out, sources):
        self.module, self.out, self.sources = module, out, sources
        # builds maps an output to its kind for dispatch; events keeps one entry per compilation.
        self.calls, self.builds, self.events, self.replays = [], {}, [], []

    def changed(self):
        tree = self.out / "mutation-tree"
        return [name for name in self.sources if (tree / name).read_text() != (ROOT / name).read_text()]

    def copytree(self, source, target, **_):
        for name in self.sources:
            if name.startswith(str(source) + "/"):
                path = Path(target).parent / Path(target).name / Path(name).relative_to(source)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text((ROOT / name).read_text())

    def build(self, argv, timeout):
        self.calls.append((argv, timeout))
        output = next(a for a in argv if a.startswith("-out:"))[5:]
        self.builds[output] = bool(self.changed()) if "mutation-tree" in argv[2] else False
        self.events.append((output, self.builds[output]))
        # The editor driver hashes its runner, so each simulated replay build leaves its own bytes.
        if argv[2].endswith("odin/code_editor/replay"):
            Path(output).write_bytes(f"stub build {len(self.events)}\n".encode())

    def run(self, argv, **options):
        argv = [str(a) for a in argv]
        self.calls.append((argv, options.get("timeout")))
        done = lambda code=0, out="", err="": subprocess.CompletedProcess(argv, code, out, err)
        if argv[0] == "odin" and argv[1] == "build":
            self.build(argv, options.get("timeout"))
            self.calls.pop()
            report = [a for a in argv if a.startswith("-export-dependencies-file:")]
            if report:
                entry = argv[2]
                files = [str(ROOT / p / "a.odin") for p in (entry, *self.module.REQUIRED)]
                Path(report[0].split(":", 1)[1]).write_text(json.dumps({"source_files": files}))
            return done()
        if argv[0] == "odin":
            names = next(a for a in argv if a.startswith("-define:ODIN_TEST_NAMES=")).split("=", 1)[1]
            return done(out=f"Finished {len(names.split(','))} tests\n")
        if argv[0] == "mise":
            return done()
        label = Path(argv[0]).name
        mutated = self.builds[argv[0]]
        self.replays.append((label, mutated, Path(argv[-1]).name))
        return done(*self.answer(label, mutated, argv))

    def answer(self, label, mutated, argv):
        trace = Path(argv[-1]).name
        if mutated:
            if argv[1:2] == ["--vectors"]:
                return 1, "", "mismatch vector splice c2a2 c4a2 0 2 c4a2 c4a2\n"
            if label == "replay-unadjusted-suffix":
                return 0, "", ""
            field = next(m[5] for m in self.module.MUTATIONS if label == f"replay-{m[0]}")
            return 1, "", f"mismatch {field}\n"
        if trace == "tampered-budget.itf.json":
            return 1, "", "mismatch budget\n"
        if trace == "corrupted.itf.json":
            return 1, "", "mismatch note\n"
        for name, _, index, _, _, field in getattr(self.module, "ALTERED", []):
            if trace == f"altered-{name}.itf.json":
                return 1, "", f"trace step {index} \nmismatch {field}\n"
        return 0, "", ""

    def deadlines(self):
        return [(argv[:3], limit) for argv, limit in self.calls if limit is None or limit < check_jobs.TIMEOUT]


def drive(stub, body):
    kept = subprocess.run, shutil.copytree, silent.build, silent.run_direct, silent.require_inert
    subprocess.run, shutil.copytree, silent.build = stub.run, stub.copytree, stub.build
    try:
        body()
    finally:
        subprocess.run, shutil.copytree, silent.build, silent.run_direct, silent.require_inert = kept


def write_traces(directory, names, states):
    directory.mkdir(parents=True)
    for name in names:
        (directory / f"{name}.itf.json").write_text(json.dumps({"states": states}))


def repeated_baselines(build_runner, distinct):
    """A driver that compiles its unchanged runner nine times, to one path or to nine."""
    def build(tree, out, label):
        if label != "baseline":
            return build_runner(tree, out, label)
        for index in range(9):
            binary = build_runner(tree, out, f"baseline{index}" if distinct and index else label)
        return out / "replay-baseline"
    return build


def reject_repeated_builds(scratch):
    """The driver test fails on extra clean builds, whether they share an output path or not."""
    for distinct in (False, True):
        directory = scratch / f"repeated-{int(distinct)}"
        directory.mkdir()
        try:
            code_ime(directory, lambda real: repeated_baselines(real, distinct))
        except AssertionError as err:
            assert str(err) == "clean IME builds: 9", err
        else:
            raise AssertionError(f"nine clean builds passed, distinct outputs {distinct}")
        print("CODE_IME_REPEATED_BUILD_REJECTED", "distinct" if distinct else "same path")


def code_ime(scratch, tamper=None):
    module = load("code_ime")
    if tamper:
        module.build_runner = tamper(module.build_runner)
    sources = sorted({m[1] for m in module.MUTATIONS} | {module.CORE, module.SPLICE})
    out, traces = scratch / "ime", scratch / "ime-traces"
    out.mkdir()
    write_traces(traces, module.TRACES, [{"st": {"budget": {"#bigint": "0"}}}] * 4)
    stub = Stub(module, out, sources)

    def run_direct(argv, timeout):
        stub.calls.append(([str(a) for a in argv], timeout))
        if argv[0] == "odin":
            return silent.Result(0, f"Finished {len(module.PIXEL_TESTS)} tests".encode(), b"", "")
        case = str(argv[1])
        lines = [f"SCENARIO {name}" for name in module.SCENARIOS[case]] + [f"CODE_IME_OK {case}"]
        return silent.Result(0, "\n".join(lines).encode(), b"", "")

    def body():
        silent.run_direct, silent.require_inert = run_direct, lambda *_: None
        module.run_mutations(out, traces)
        module.run_fixtures(out)
        module.run_pixels(out)

    drive(stub, body)
    runner = {label for label, mutated, _ in stub.replays if not mutated}
    clean = [p for p, mutated in stub.events if not mutated and Path(p).name.startswith("replay-")]
    changed = [p for p, mutated in stub.events if mutated]
    baselines = {m[4] for m in module.MUTATIONS}
    replayed = {trace for _, mutated, trace in stub.replays if not mutated}
    assert len(clean) == 1, f"clean IME builds: {len(clean)}"
    assert len(changed) == 14 == len(module.MUTATIONS) + 1, f"changed IME builds: {len(changed)}"
    assert len(baselines) == 10 and {f"{t}.itf.json" for t in baselines} <= replayed, replayed
    assert runner == {Path(clean[0]).name}, f"clean inputs ran on {runner}"
    assert {"tampered-budget.itf.json", "vectors.txt"} <= replayed, replayed
    assert not stub.deadlines(), f"IME deadlines below {check_jobs.TIMEOUT}: {stub.deadlines()}"
    print("CODE_IME_DRIVER_OK 1 clean build, 14 changed builds", len(stub.calls), "calls")


def code_editor(scratch):
    module = load("code_editor")
    out, traces = scratch / "editor", scratch / "editor-traces"
    out.mkdir()
    head = {"beforeHead": {"#bigint": "0"}}
    state = {"st": {"note": False, "lang": {"#bigint": "0"}, "undoStack": [head], "redoStack": [1]}}
    write_traces(traces, module.TRACES, [state] * 4)
    stub = Stub(module, out, sorted({m[1] for m in module.MUTATIONS}))

    def body():
        for entry in module.ENTRIES:
            module.check_closure(out, entry)
        module.run_controls(out, traces)
        module.run_counted(out, "odin/workspace_host", module.HOST_TESTS, "host")
        module.run_counted(out, "odin/workspace_host/consumer", module.PIXEL_TESTS, "pixels")

    drive(stub, body)
    assert len([p for p, mutated in stub.events if mutated]) == len(module.MUTATIONS)
    assert not stub.deadlines(), f"editor deadlines below {check_jobs.TIMEOUT}: {stub.deadlines()}"
    print("CODE_EDITOR_DRIVER_OK", len(stub.calls), "calls")


if __name__ == "__main__":
    base = Path(sys.argv[1]).resolve()
    base.mkdir(parents=True, exist_ok=True)
    scratch = Path(tempfile.mkdtemp(prefix="drivers.", dir=base))
    reject_repeated_builds(scratch)
    code_ime(scratch)
    code_editor(scratch)
    assert check_modes.modes()
