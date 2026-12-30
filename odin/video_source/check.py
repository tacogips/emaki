#!/usr/bin/env python3
"""Run the video-source evidence gate from the Riela verification node."""
import json
import re
import shutil
import subprocess
import tempfile
import time
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
import fault_controls
import check_modes  # noqa: E402
import quint_evaluator  # noqa: E402
import check_jobs  # noqa: E402
import lean_tools  # noqa: E402
sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_mutations
import verify_lifecycle  # noqa: E402


ROOT = Path(__file__).resolve().parents[2]
REQUIRED = {
    "lean": ("odin/video_source/proofs/Verified.lean", "odin/video_source/proofs/Oracle.lean"),
    "vectors": ("odin/video_source/vectors/",),
    "quint": ("odin/video_source/lifecycle.qnt",),
    "replay": ("odin/video_source/replay/",),
    "debug": ("odin/video_source/decisions/",),
    **({"speed": ("odin/video_source/decisions/",)} if check_modes.release() else {}),
    "deps": ("odin/video_source/deps.py",),
    "native": ("odin/video_source/native/",),
    "mutations": ("odin/video_source/mutations/",),
    **({"benchmark": ("odin/video_source/benchmark/",)} if check_modes.release() else {}),
}


sys.path.insert(0, str(ROOT / "vendor/raven/cli"))

PKG = ROOT / "odin/video_source"
PYTHON = [sys.executable, "-B"]


def under_raven(path, *, direct=False):
    # A checkout can link its evidence root to per-checkout SSD storage.
    import raven_home
    base = raven_home.active_dir(ROOT)
    actual = path.resolve(strict=True)
    return actual.parent == base if direct else base in actual.parents


def require(ok, message):
    if not ok:
        raise ValueError(message)


def require_region_evidence(output):
    cases = (("true", "false", "false"), ("false", "false", "false"),
             ("false", "true", "false"), ("true", "false", "true"), ("false", "false", "true"))
    expected = [f"PASS regions direct={direct} alpha={alpha} decoded={decoded} orientations=8 pairs=4 rejected=1"
                for direct, alpha, decoded in cases]
    expected.extend(f"PASS motion {route} slots=8 samples=4 readbacks=24"
                    for route in ("direct", "software", "resize", "rotate"))
    observed = [line for line in output.splitlines() if line.startswith(("PASS regions ", "PASS motion "))]
    require(sorted(observed) == sorted(expected), "incomplete region composition evidence")


def require_lifecycle_evidence(output):
    for marker in ("PASS active pause, worker closed, reacquired",
                   "PASS disposed veto, held pixels, input/full/target/unbound device"):
        require(output.splitlines().count(marker) == 1, f"native missing or duplicate lifecycle evidence: {marker}")


def lean_evidence(work, name, command):
    record = json.loads((work / (name + ".json")).read_text())
    require(isinstance(record, dict) and record.get("argv") == list(map(str, command))
            and record.get("cwd") == str(ROOT)
            and type(record.get("exit")) is int and record["exit"] == 0
            and type(record.get("duration_ns")) is int and record["duration_ns"] > 0
            and (work / (name + ".status")).read_text().strip() == "exit 0",
            f"invalid Lean execution record: {name}")
    output = (work / name).read_text()
    require(output.strip(), f"empty Lean output: {name}")
    return json.dumps(record) + "\n" + output


def configured_raven_root(env=None):
    """Read the configured Raven build root before changing HOME."""
    return raven_home.configured_dir(ROOT, env).parent


def environment(run):
    raven_root = configured_raven_root()
    def resolve(*args):
        return Path(subprocess.check_output(["mise", *args], cwd=ROOT, text=True, timeout=check_jobs.TIMEOUT).strip())

    lean = resolve("where", "github:leanprover/lean4") / "bin/lean"
    tools = [resolve("which", "odin"), resolve("which", "quint")]
    for tool in tools:
        require(tool.is_absolute() and tool.is_file(), f"missing pinned tool {tool}")
    home = run / "home"
    home.mkdir()
    quint_home = quint_evaluator.stage(tools[1], os.environ, home / ".quint")
    env = dict(os.environ, HOME=str(home), QUINT_HOME=str(quint_home), TMPDIR=str(run), TMP=str(run), TEMP=str(run),
               XDG_CACHE_HOME=str(home / ".cache"), XDG_CONFIG_HOME=str(home / ".config"),
               MISE_OFFLINE="1", MISE_TRUSTED_CONFIG_PATHS=str(ROOT), RAVEN_BUILD_ROOT=str(raven_root),
               PATH=os.pathsep.join([str(t.parent) for t in tools] + [os.environ["PATH"]]))
    lean_tools.pin(env, lean)
    env.pop("MTL_DEBUG_LAYER", None)
    return env


class Gate:
    def __init__(self, evidence, env, enabled=True):
        self.base = evidence
        self.env = env
        self.controls_enabled = enabled
        self.logs = {}

    def log(self, stage, text):
        name = self.logs.setdefault(stage, stage + ".log")
        with (self.base / name).open("a") as stream:
            print(text, file=stream)

    def run(self, stage, args, *markers, metal=False, timeout=check_jobs.TIMEOUT):
        env = self.env.copy()
        if metal:
            env["MTL_DEBUG_LAYER"] = "1"
        args = list(map(str, args))
        print(stage, args, flush=True)
        self.log(stage, json.dumps(dict(argv=args, cwd=str(ROOT), metal=metal, timeout=timeout)))
        start = time.monotonic()
        try:
            p = subprocess.run(args, cwd=ROOT, env=env, timeout=timeout, capture_output=True, text=True)
        except subprocess.TimeoutExpired as error:
            self.log(stage, f"timeout stdout={error.stdout!r} stderr={error.stderr!r} exit=timeout")
            raise
        except OSError as error:
            self.log(stage, f"launch failed: {error!r} exit=launch-failed")
            raise
        self.log(stage, f"{p.stdout}\n{p.stderr}\nexit={p.returncode} duration={time.monotonic()-start:.3f}s")
        p.check_returncode()
        for marker in markers:
            require(marker in p.stdout, f"{stage} missing {marker}")
        if metal:
            require("Metal API Validation Enabled" in p.stderr + p.stdout, "Metal validation disabled")
            require(not re.search(r"validation error|failed assertion|GPU fault|command buffer error",
                                  p.stderr + p.stdout, re.I), "Metal validation failure")
        return p.stdout, p.stderr

    def helper(self, stage, name, *markers):
        out, _ = self.run(stage, [*PYTHON, PKG / f"verify_{name}.py"], *markers, timeout=3600)
        work = Path(out.splitlines()[0])
        require(work.is_dir() and not work.is_symlink() and under_raven(work, direct=True), "invalid helper directory")
        return work.resolve(strict=True), out

    def logic(self):
        self.run("lean", ["odin", "version"], "dev-2026-12")
        self.log("lean", {k: self.env[k] for k in ("PATH", "HOME", "TMPDIR", "RAVEN_TOOL_LEAN")})
        for name in ("lifecycle", "mutations"):
            self.run("debug", [*PYTHON, PKG / f"verify_{name}_test.py"])
        work, _ = self.helper("vectors", "vectors", "Lean 26 theorems audited",
                              *(f"{mode} matched 11328 vectors across 8 families"
                                for mode in check_modes.modes()))
        proof = "odin/video_source/proofs/Verified.lean"
        for name, command in (
            ("version", [self.env["RAVEN_TOOL_LEAN"], "--version"]),
            ("prove", [str(raven_home.raven()), "lean", "prove", proof]),
            ("axioms", [self.env["RAVEN_TOOL_LEAN"], "-DwarningAsError=true", "-o", work / "Verified.olean", proof]),
        ):
            self.log("lean", lean_evidence(work, name, command))
        self.run("vectors", [*PYTHON, PKG / "verify_vectors_test.py", work], "9 negative controls rejected")
        markers = ("pending mutation at step 7, outstanding expected 1 actual 0, clean restoration",)
        work, out = self.helper("quint", "lifecycle", *(markers if self.controls_enabled else ()))
        traces, states = verify_lifecycle.audit(work, check_modes.modes())
        require(f"{traces} traces, {states} states," in out, "lifecycle totals differ from the replayed inputs")
        for name in ("version", "typecheck", "directed", "random-69374795", "random-69374796"):
            data = (work / (name + ".log")).read_text()
            require(not re.search(r"fetching|downloading", data, re.I), "unexpected download")
            self.log("quint", data)
        for mode in check_modes.modes():
            self.log("replay", (work / f"replay-{mode}.log").read_text())
        if self.controls_enabled:
            self.log("mutations", out)
            self.helper("mutations", "mutations", "missing-surface 1 route expected=Software actual=Native restored=Software",
                        "same-slot 2 acquire expected=Empty actual=OK restored=Empty",
                        "bound-pending 1 outstanding expected=1 actual=0 restored=1",
                        "emit 1 refs expected=2 actual=1 restored=2")

    def build(self, stage, name, flags):
        exe = self.base / f"{name}-{flags[0].split(':')[1]}"
        self.run(stage, ["odin", "build", PKG / name, *flags, f"-out:{exe}"])
        return exe

    def smoke(self, stage, flags):
        guards = [f"PASS guards direct={d} discards=2 readbacks=1" for d in ("true", "false")]
        guards.extend(f"PASS ordered direct={d} pixels=24 issued=2 skipped=1" for d in ("true", "false"))
        off = self.base / f"bridge-smoke-disabled-{stage}"
        disabled = [flag for flag in flags if not flag.startswith("-define:VIDEO_SOURCE_COUNTERS=")]
        self.run(stage, ["odin", "build", PKG / "bridge_smoke", *disabled,
                         "-define:VIDEO_SOURCE_COUNTERS=false", "-define:PIXEL_BUFFER_COUNTERS=false", f"-out:{off}"])
        output, _ = self.run(stage, [off, self.base / f"{stage}-disabled.mov"], *guards,
                             "uploads=0 locks=0 events=0", metal=True)
        require_region_evidence(output)
        smoke = self.build(stage, "bridge_smoke", [*flags, "-define:PIXEL_BUFFER_COUNTERS=true"])
        output, _ = self.run(stage, [smoke, self.base / f"{stage}.mov"], *guards,
                 *(f"PASS decoded={d} route={r} frames=4 readbacks=3 discards=1"
                   for d in ("true", "false") for r in ("Native_Direct", "Software_Copy")),
                 *(f"PASS repeat scaled={s} slots=2 backing=1 live=0" for s in ("true", "false")), metal=True)

        require_region_evidence(output)

    def units(self, stage, flags):
        common = [f for f in flags if not f.startswith("-define:VIDEO_SOURCE_COUNTERS=")]
        on = [*flags, "-define:PIXEL_BUFFER_COUNTERS=true"]
        off = [*common, "-define:VIDEO_SOURCE_COUNTERS=false", "-define:PIXEL_BUFFER_COUNTERS=false"]
        for file, test in (
            (PKG / "faults_test.odin", "test_bridge_refusal_and_retry"),
            (ROOT / "odin/media_playback/avfoundation/faults_test.odin", "test_decoder_failure_recovery"),
        ):
            require(re.search(r"^@\(test\)\s+" + test + r"\s*::", file.read_text(), re.M),
                    f"missing regression test {test}")
        for package, options, tag in (
            (PKG, on, "bridge"), (PKG, off, "bridge-disabled"),
            (PKG / "consumer", common, "consumer"), (PKG / "decisions", common, "decisions"),
            (ROOT / "odin/media_playback/avfoundation", flags, "avfoundation"),
        ):
            count = sum(len(re.findall(r"^@\(test\)", f.read_text(), re.M)) for f in package.glob("*.odin"))
            out, err = self.run(stage, ["odin", "test", package, *options, "-define:ODIN_TEST_THREADS=1",
                                        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                                        f"-out:{self.base}/test-{stage}-{tag}"], metal=package == PKG)
            clean = re.sub(r"\x1b\[[0-9;]*m", "", out + err)
            success = "The test was successful" if count == 1 else "All tests were successful"
            require(count and re.search(rf"Finished {count} tests?\b", clean) and success in clean
                    and not re.search("leaked|bad free|panic|FAILED", clean, re.I), f"{package} expected {count} tests")

    def runtime(self, stage, mode):
        flags = ["-o:"+mode, "-vet", "-strict-style", "-warnings-as-errors", "-define:VIDEO_SOURCE_COUNTERS=true"]
        if mode == "none":
            flags.append("-debug")
        self.units(stage, flags)
        self.smoke(stage, flags)
        enabled = [*flags, "-define:PIXEL_BUFFER_COUNTERS=true"]
        consumer = self.build(stage, "consumer", enabled)
        self.run(stage, [consumer], "PASS external consumer rollback and retry")
        native = self.build("native", "native", enabled)
        fixtures = self.base / ("clips-"+stage)
        fixtures.mkdir()
        out, _ = self.run("native", [native, fixtures], "PASS threaded lifetime=true imports=1 peak=1",
                          "PASS threaded lifetime=false", "PASS 12 AVC cases 96 readbacks", metal=True)
        require_lifecycle_evidence(out)
        require(out.count("VALIDATION device_class=MTLDebugDevice command_class=MTLDebugCommandBuffer") == 12
                and len(re.findall(r"^PATH .* frames=8 ", out, re.M)) == 12
                and re.search(r"THREADED shown=[1-8] repeated=\d+ last=7", out), "incomplete native run")
        if mode == "speed":
            bench = self.build("benchmark", "benchmark", enabled)
            raw = self.base / "measurements.txt"
            out, _ = self.run("benchmark", [bench, self.base / "benchmark.mov"])
            raw.write_text(out)
            self.run("benchmark", [*PYTHON, PKG / "benchmark/report.py", raw], "throughput_fps=")
            self.run("benchmark", [*PYTHON, PKG / "benchmark/report_test.py", raw], "PASS baseline and 10 negative controls")

    def verify(self):
        self.run("debug", [*PYTHON, PKG / "check_test.py"])
        self.logic()
        self.run("deps", [*PYTHON, PKG / "deps.py"], "bridge exit 0", "consumer exit 0")
        self.run("deps", [*PYTHON, PKG / "verify_deps.py"], "PASS 9 compiler closures, bridge bindings, linked libraries")
        self.runtime("debug", "none")
        if check_modes.release():
            self.runtime("speed", "speed")
        required = REQUIRED.keys() if self.controls_enabled else REQUIRED.keys() - {"mutations"}
        require(self.logs.keys() == required, "incomplete stage coverage")
        for stage, name in self.logs.items():
            log = self.base / name
            require(name == stage + ".log" and not log.is_symlink() and log.is_file()
                    and log.read_text().strip(), f"missing evidence: {stage}")
        temporary = self.base / "manifest.partial"
        temporary.write_text(json.dumps(dict(complete=True, failures=[], skipped=[] if self.controls_enabled else ["mutations"], stages=self.logs,
                                             release=check_modes.release())))
        temporary.replace(self.base / "manifest.json")


def main() -> int:
    check_modes.controls()
    supplied = os.environ.get("RIELA_VIDEO_EVIDENCE")
    if not supplied or not Path(supplied).is_absolute():
        print("FAIL: RIELA_VIDEO_EVIDENCE must name an existing empty absolute directory", file=sys.stderr)
        return 1
    evidence = Path(supplied)
    try:
        valid = not evidence.is_symlink() and evidence.is_dir() and not any(evidence.iterdir())
    except OSError:
        valid = False
    if not valid:
        print("FAIL: RIELA_VIDEO_EVIDENCE must name an existing empty absolute directory", file=sys.stderr)
        return 1
    complete = True
    for stage, paths in REQUIRED.items():
        missing = [path for path in paths if not (
            (ROOT / path).is_dir() if path.endswith("/") else (ROOT / path).is_file()
        )]
        if missing:
            complete = False
            print(f"FAIL {stage}: missing {', '.join(missing)}", file=sys.stderr)
    if not complete or not (PKG / "verify_vectors.py").is_file():
        print("FAIL: verification harness is incomplete", file=sys.stderr)
        return 1
    try:
        enabled = fault_controls.wanted("verify:video-source", [
            (name, Path("odin") / src, old) for name, (src, old, *_) in verify_mutations.CASES.items()
        ] + [("pending-retirement", PKG / "decisions/decisions.odin", verify_lifecycle.PENDING_ANCHOR)])
        require(under_raven(evidence), "use evidence under the Raven output directory")
        root = subprocess.check_output(["python3", "-B", "scripts/odin_paths.py"], cwd=ROOT, text=True, timeout=check_jobs.TIMEOUT).strip()
        with tempfile.TemporaryDirectory(prefix="run.", dir=root) as run:
            Gate(evidence.resolve(strict=True), environment(Path(run)), enabled).verify()
        return 0
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
