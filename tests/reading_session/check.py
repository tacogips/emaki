#!/usr/bin/env python3
"""Verification harness for finite reading sessions (design.md).

Run from the repository root after building Raven:

    mise exec -- python -B tests/reading_session/check.py

Stages (each writes a distinct log under $READING_SESSION_EVIDENCE):
lean, vectors, quint, replay, debug, speed, consumer, native, mutations.
No stage is skipped: a missing tool, unavailable Metal device or timeout
is recorded as that stage's failure. manifest.json is published under
$READING_SESSION_EVIDENCE only when every stage passes.

All scratch (binaries, isolated Raven project, traces) lives in one
private temporary directory created for this invocation under the hashed
Odin build root (scripts/odin_paths.py), and is removed afterwards by
owned_scratch.remove_run (shutil.rmtree of that run only, verified); a
cleanup failure fails verification and withholds the manifest. The isolated
project's Raven build root (RAVEN_BUILD_ROOT) is a private subdirectory of
that run, so no proj-<hash> directory outlives the invocation.
"""

from __future__ import annotations

import hashlib
import json
import re
import os
import shutil
import signal
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home

from odin_snapshot import snapshot_odin
import owned_scratch

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "scripts"))
import check_modes  # noqa: E402

HERE = Path(__file__).resolve().parent
STAGES = ["lean", "vectors", "quint", "replay", "debug", *(["speed"] if check_modes.release() else []),
          "consumer", "native", "mutations"]
VECTOR_TESTS = ",".join(
    "rich_editor.session_vectors_" + n
    for n in ["progress", "gates", "stale", "traces", "preflight", "overflow", "finish"]
) + "," + ",".join(
    "rich_editor." + n
    for n in [
        "reader_keys_and_damage", "reader_contents_keys", "reader_key_map_full",
        "session_finish_unsafe_counters", "session_preflight_busy_nested",
        "session_allocator_failure", "session_timer_and_input_suppression",
        "session_reentrant_focus_resize", "session_pinned_teardown_retention",
        "session_drain_pin_damage", "reader_keys_full_mapping", "session_quarantine_painter_retained",
        "session_service_preserves_allocation", "session_refusals_and_isolation", "session_host_reentrancy",
        "session_service_waiting_wakeup", "session_host_draw_busy_deferred",
        "session_service_failed_requests_close", "session_post_handler_waiting_wakeup",
        "session_post_handler_pin_loss_close", "session_inert_decision",
        "session_unattended_focus_violation_latches",
    ]
)

STAGE_DIR: Path


def fresh_evidence(home: Path, requested: str) -> Path:
    home = home.resolve(strict=True)
    if not requested:
        return Path(tempfile.mkdtemp(prefix="reading-session.", dir=home))
    path = Path(requested).expanduser().resolve()
    if home not in path.parents or (path.exists() and any(path.iterdir())):
        raise ValueError(f"READING_SESSION_EVIDENCE must be fresh under Raven home: {path}")
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path


def prepare_evidence() -> Path:
    global STAGE_DIR
    location = subprocess.check_output([raven_bin(), "home"], cwd=ROOT, text=True, timeout=30).strip()
    if not Path(location).is_absolute():
        raise ValueError("raven home did not return an absolute directory")
    directory = fresh_evidence(Path(location), os.environ.get("READING_SESSION_EVIDENCE", ""))
    STAGE_DIR = directory / "stages"
    STAGE_DIR.mkdir(mode=0o700)
    return directory


def make_scratch() -> Path:
    return owned_scratch.make_run(ROOT)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


class Child:
    """Result of one direct, bounded child execution."""

    def __init__(self, code, signaled, timed_out, out, err):
        self.code = code  # exit status, 124 on timeout, 127 when unstartable
        self.signaled = signaled  # terminating signal name, if any
        self.timed_out = timed_out
        self.out = out
        self.err = err

    @property
    def status(self) -> str:
        if self.timed_out:
            return "timeout (child group killed and reaped)"
        if self.signaled:
            return f"killed by signal {self.signaled}"
        return f"exit {self.code}"


def run_child(argv, *, cwd, env, timeout, merge=True) -> Child:
    """Run argv directly as a supervised child: stdin closed, own session,
    stdout and stderr captured, the whole group killed and reaped on timeout.
    No launcher, no activation helper, no terminal."""
    try:
        proc = subprocess.Popen(
            [str(a) for a in argv], cwd=str(cwd), env=env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT if merge else subprocess.PIPE,
            start_new_session=True)
    except OSError as exc:
        return Child(127, None, False, f"spawn failed: {exc}", "")
    timed_out = False
    try:
        out, err = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        out, err = proc.communicate()
    rc = proc.returncode
    signaled = signal.Signals(-rc).name if rc is not None and rc < 0 else None
    code = 124 if timed_out else (128 + -rc if signaled else rc)
    decode = lambda b: (b or b"").decode("utf-8", errors="replace")
    return Child(code, signaled, timed_out, decode(out), decode(err))


class Stage:
    def __init__(self, name: str):
        self.name = name
        self.log_path = STAGE_DIR / f"{name}.log"
        self.lines: list[str] = []
        self.ok = True

    def note(self, text: str) -> None:
        self.lines.append(text)

    def run(self, cmd, *, cwd=None, env=None, timeout=600) -> int:
        shown = " ".join(str(c) for c in cmd)
        self.note(f"$ {shown}")
        self.note(f"cwd={cwd or ROOT}")
        full_env = dict(os.environ)
        if env:
            full_env.update(env)
        child = run_child(cmd, cwd=cwd or ROOT, env=full_env, timeout=timeout)
        self.note(child.out)
        self.note(f"status: {child.status}")
        self.note(f"exit={child.code}")
        self.note(f"log={self.log_path.name}")
        if child.code != 0:
            self.ok = False
        return child.code

    def finish(self) -> bool:
        self.log_path.parent.mkdir(parents=True, exist_ok=True)
        self.log_path.write_text("\n".join(self.lines) + "\n", encoding="utf-8")
        return self.ok


def isolated_project(scratch: Path) -> Path:
    proj = scratch / "proj"
    proj.mkdir(parents=True, exist_ok=True)
    for name in ["odin", "vendor", "tests"]:
        target = proj / name
        if not target.exists():
            target.symlink_to(ROOT / name)
    shutil.copyfile(ROOT / "mise.toml", proj / "mise.toml")
    return proj


def raven_bin() -> Path:
    return raven_home.raven()


def proj_env(scratch: Path, proj: Path, **extra: str) -> dict[str, str]:
    """Environment for the disposable project only: its Raven build root is a
    private directory of the owned scratch. Nothing global is changed."""
    env = {"MISE_TRUSTED_CONFIG_PATHS": str(proj), **owned_scratch.raven_env(scratch), **extra}
    assert Path(env["RAVEN_BUILD_ROOT"]).is_absolute() and Path(env["RAVEN_BUILD_ROOT"]).parent == scratch
    return env


def check_link(st: Stage, scratch: Path, proj: Path) -> None:
    problem = owned_scratch.link_problem(proj, scratch)
    st.note(f"disposable Raven output placement: {problem or 'under owned scratch'}")
    if problem:
        st.ok = False


def stage_lean(scratch: Path, proj: Path) -> Stage:
    st = Stage("lean")
    formal_part.proved(HERE / "Session.lean")
    if st.run([raven_bin(), "lean", "audit", HERE / "Session.lean"], cwd=proj,
              env=proj_env(scratch, proj), timeout=900) == 0:
        check_link(st, scratch, proj)
    return st


def stage_vectors(scratch: Path, proj: Path) -> Stage:
    st = Stage("vectors")
    concat = scratch / "Vectors.lean"
    concat.write_text(
        (HERE / "Session.lean").read_text(encoding="utf-8")
        + "\n"
        + (HERE / "Vectors.lean.fragment").read_text(encoding="utf-8"),
        encoding="utf-8",
    )
    st.run([raven_bin(), "lean", "prove", concat], cwd=proj,
           env=proj_env(scratch, proj), timeout=900)
    out = scratch / "rich-editor-vectors"
    st.run(
        [shutil.which("odin") or "odin", "test", "odin/rich_editor", "-vet",
         "-define:ODIN_TEST_INLINE=true", "-debug",
         "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
         f"-define:ODIN_TEST_NAMES={VECTOR_TESTS}", f"-out:{out}"],
        timeout=900,
    )
    return st


def stage_quint(scratch: Path) -> Stage:
    st = Stage("quint")
    qnt = HERE / "session.qnt"
    st.run([raven_bin(), "quint", "check", qnt], timeout=300)
    trace_dir = scratch / "quint-traces"
    trace_dir.mkdir(parents=True, exist_ok=True)
    st.run(
        ["mise", "exec", "--", "quint", "test", str(qnt), "--match", "Test$",
         "--backend", "rust", "--seed=12345", "--out-itf", str(trace_dir / "{test}.itf.json")],
        timeout=600,
    )
    traces = sorted(trace_dir.glob("*Test.itf.json"))
    st.note(f"named traces: {len(traces)}")
    from replay_controls import REQUIRED
    missing = REQUIRED - {t.name for t in traces}
    if missing:
        st.ok = False
        st.note(f"missing named traces: {sorted(missing)}")
    return st


def stage_replay(scratch: Path, proj: Path) -> Stage:
    st = Stage("replay")
    exe = scratch / "reading-session-replay"
    st.run(["odin", "build", "tests/reading_session/replay", "-vet",
            "-vet-packages:main", f"-out:{exe}"], timeout=600)
    traces = sorted((scratch / "quint-traces").glob("*Test.itf.json"))
    if traces and exe.exists():
        if st.run([exe, *[str(t) for t in traces]], timeout=300) == 0:
            st.run([sys.executable, "-B", HERE / "replay_controls.py", exe,
                    scratch / "quint-traces"], timeout=400)
    elif exe.exists():
        st.ok = False
        st.note("no named traces from the quint stage")
    if exe.exists():
        st.run(
            [raven_bin(), "quint", "test", "tests/reading_session/session.qnt",
             "safe", "100", "60", "12345"],
            cwd=proj,
            env=proj_env(scratch, proj, RAVEN_RUNNER="tests/reading_session/replay"),
            timeout=1200,
        )
        if st.ok:
            check_link(st, scratch, proj)
    return st


def odin_test_cmd(out: Path, mode_args: list[str], names: str | None = None) -> list[str]:
    cmd = ["odin", "test", "odin/rich_editor", "-vet",
           "-define:ODIN_TEST_INLINE=true", *mode_args,
           "-define:ODIN_TEST_TRACK_MEMORY=true",
           "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    if names:
        cmd.append(f"-define:ODIN_TEST_NAMES={names}")
    cmd.append(f"-out:{out}")
    return cmd


def stage_debug(scratch: Path) -> Stage:
    st = Stage("debug")
    st.run(odin_test_cmd(scratch / "rich-editor-debug", ["-debug"]),
           env={"MTL_DEBUG_LAYER": "1"}, timeout=1200)
    return st


def stage_speed(scratch: Path) -> Stage:
    st = Stage("speed")  # check-modes: only the release plan runs this stage
    st.run(odin_test_cmd(scratch / "rich-editor-speed", ["-o:speed"]),  # check-modes: only the release plan runs this stage
           env={"MTL_DEBUG_LAYER": "1"}, timeout=1200)
    return st


def stage_consumer(scratch: Path) -> Stage:
    st = Stage("consumer")
    exe = scratch / "reading-session-consumer"
    st.run(["odin", "build", "tests/reading_session/consumer", "-vet", f"-out:{exe}"], timeout=600)
    if exe.exists():
        st.run([exe], timeout=120)
    return st


def stage_native(scratch: Path) -> Stage:
    st = Stage("native")
    if st.run([sys.executable, "-B", "-m", "unittest", "discover", "-s", HERE,
               "-p", "test_*evidence.py"], timeout=60) != 0:
        return st
    if st.run([sys.executable, "-B", "-m", "unittest", "discover", "-s", HERE,
               "-p", "test_owned_scratch.py"], timeout=60) != 0:
        return st
    if st.run([sys.executable, "-B", "-m", "unittest", "discover", "-s", HERE,
               "-p", "test_run_child.py", "-v"], timeout=120) != 0:
        return st
    # The driver is an unattended, invisible process: it is run directly as a
    # bounded child with stdin closed. Nothing is activated, fronted or opened.
    run_app(st, scratch, ROOT, False)
    if not st.ok:
        return st
    # Keep the deliberately pinned painter inside its own disposable process.
    mirror = scratch / "quarantine"
    snapshot_odin(ROOT, mirror)
    shutil.copytree(HERE / "native", mirror / "tests/reading_session/native")
    host = mirror / "odin/rich_editor/window.odin"
    source = host.read_text()
    anchor = "if rp.painter_destroy(&h.painter) == .None {"
    if source.count(anchor) != 1:
        raise ValueError("missing unique painter teardown")
    hold = """_, reserved := rp.ledger_begin(&h.painter.ledger)
			if reserved != .None || rp.painter_destroy(&h.painter) != .Pinned {
				panic("expected a pinned painter before teardown")
			}
			"""
    host.write_text(source.replace(anchor, hold + anchor))
    st.note(f"quarantine: hold one painter slot before teardown, source={sha256(host)}")
    run_app(st, mirror, mirror, True)
    return st


def run_app(st, scratch, project, pinned):
    from native_evidence import audit_app
    exe = scratch / "EmakiReader"
    if st.run(["odin", "build", project / "tests/reading_session/native", "-vet",
               "-define:EMAKI_TRACE_READING=true", "-define:EMAKI_TEST_SERVICE_POINT=true",
               f"-define:EMAKI_READER_PIN_CONTROL={str(pinned).lower()}",
               f"-out:{exe}"], timeout=600) != 0:
        return
    st.note(f"$ MTL_DEBUG_LAYER=1 {exe} (direct child, stdin closed)")
    child = run_child([exe], cwd=ROOT, env=dict(os.environ, MTL_DEBUG_LAYER="1"),
                      timeout=180, merge=False)
    output, diagnostics = child.out, child.err
    st.note(output)
    st.note(diagnostics)
    st.note(f"status: {child.status}")
    st.note(f"exit={child.code}")
    if child.code != 0 or child.timed_out or child.signaled:
        st.ok = False
        return
    try:
        audit_app(output, diagnostics, pinned)
    except ValueError as exc:
        st.ok = False
        st.note(f"Native evidence rejected: {exc}")


MUTATIONS = [
    ("epoch", "reading_session.odin", "session_vectors_stale",
     "\t\tx.retired.epoch == s.epoch &&\n", "\t\ttrue &&\n",
     ("expected session_eligible(s, x) to be false, got true",
      "expected session_observe(&ss, x) to be None, got Dispatch_Key",
      "expected s.credits to be 0, got 1")),
    ("wake", "window.odin", "session_service_waiting_wakeup",
     "(h.win.dirty && h.win.frame_deferral != .Waiting)", "h.win.dirty",
     ("expected win.frame_deferral to be None, got Waiting",
      "expected ctx.displays to be 1, got 0")),
    ("close", "reading_session.odin", "session_service_failed_requests_close",
     "if !w.stopped {\n\t\t\twindow.request_close(w)\n\t\t}\n\t\tif !sess.state.closed",
     "if !sess.state.closed",
     ("expected win.stopped to be true", "expected win.reason to be Requested")),
]


def stage_mutations(scratch: Path) -> Stage:
    st = Stage("mutations")
    mirror = scratch / "session-controls"
    snapshot_odin(ROOT, mirror)
    (mirror / "tests").symlink_to(ROOT / "tests", target_is_directory=True)
    for label, filename, test, needle, replacement, expected in MUTATIONS:
        rel = Path("odin/rich_editor") / filename
        prod, copy = ROOT / rel, mirror / rel
        original = prod.read_bytes()
        digest = hashlib.sha256(original).hexdigest()
        text = original.decode("utf-8")
        if text.count(needle) != 1 or sha256(copy) != digest:
            st.note(f"{label}: expected a single mutation anchor in an unchanged snapshot")
            st.ok = False
            return st
        suite = "rich_editor." + test
        for variant in ("pristine", "mutation", "restored"):
            name = f"rich-editor-{label}-{variant}"
            probe = Stage("mutations")
            try:
                if variant == "mutation":
                    copy.write_text(text.replace(needle, replacement), encoding="utf-8")
                code = probe.run(odin_test_cmd(scratch / name, ["-debug"], suite),
                                 cwd=mirror, timeout=900)
            finally:
                if variant == "mutation":
                    copy.write_bytes(original)
            st.lines.extend(probe.lines)
            log = "\n".join(probe.lines)
            summaries = re.findall(r"^Finished .*", log, re.MULTILINE)
            valid = len(summaries) == 1 and summaries[0].startswith("Finished 1 test in ")
            if variant == "mutation":
                diagnostics = [line for line in log.splitlines() if line.startswith("[ERROR]")
                               and "[reading_session_test.odin:" in line]
                valid = (valid and code == 1 and summaries[0].endswith("The test failed.")
                         and re.findall(r"^[ \t]*- (rich_editor\.\S+)", log, re.MULTILINE) == [suite]
                         and all(any(msg in line for line in diagnostics) for msg in expected))
            else:
                valid = valid and code == 0 and summaries[0].endswith("The test was successful.")
            if not valid or sha256(copy) != digest or sha256(prod) != digest:
                st.ok = False
                st.note(f"{name}: unexpected test outcome, diagnostic or source change")
                return st
    return st


def main() -> int:
    enabled = fault_controls.wanted("verify:reading-session", [(row[0], Path("odin/rich_editor") / row[1], row[3]) for row in MUTATIONS])
    if Path.cwd().resolve() != ROOT:
        print(f"check.py must run from the repository root {ROOT}, not {Path.cwd()}", file=sys.stderr)
        return 2
    if not raven_bin().exists():
        print(f"raven binary missing at {raven_bin()}; build it first (mise run build:port-raven)", file=sys.stderr)
        return 2
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    evidence = prepare_evidence()
    print(f"evidence: {evidence.name}", flush=True)
    scratch = None
    results: dict[str, Stage] = {}
    try:
        scratch = make_scratch()
        print("scratch: private run created", flush=True)
        proj = isolated_project(scratch)
        plan = [
            ("lean", lambda: stage_lean(scratch, proj)),
            ("vectors", lambda: stage_vectors(scratch, proj)),
            ("quint", lambda: stage_quint(scratch)),
            ("replay", lambda: stage_replay(scratch, proj)),
            ("debug", lambda: stage_debug(scratch)),
            *([("speed", lambda: stage_speed(scratch))] if check_modes.release() else []),
            ("consumer", lambda: stage_consumer(scratch)),
            ("native", lambda: stage_native(scratch)),
            *([("mutations", lambda: stage_mutations(scratch))] if enabled else []),
        ]
        for name, fn in plan:
            print(f"stage {name} ...", flush=True)
            try:
                stage = fn()
            except Exception as exc:  # a crashed stage is a failed stage, never skipped
                stage = Stage(name)
                stage.ok = False
                stage.note(f"stage crashed: {exc!r}")
            results[name] = stage
            ok = stage.finish()
            print(f"stage {name}: {'ok' if ok else 'FAIL'} (log stages/{name}.log)", flush=True)
            if not ok:
                tail = [l for l in "\n".join(stage.lines).splitlines() if l.strip()][-12:]
                print("\n".join("  | " + l[:200] for l in tail), flush=True)
    finally:
        # Self-owned cleanup on every exit path, including gate failures,
        # exceptions and initialization failure; only this run is removed.
        cleanup_error = owned_scratch.remove_run(scratch, owned_scratch.build_root(ROOT))
        print("scratch: removed" if not cleanup_error else f"FAIL cleanup: {cleanup_error}",
              flush=True)
    if cleanup_error:
        print("manifest withheld: scratch cleanup failed", file=sys.stderr)
        return 1
    required = STAGES if enabled else [name for name in STAGES if name != "mutations"]
    for name in required:
        if name not in results:
            missing = Stage(name)
            missing.ok = False
            results[name] = missing
    failed = [name for name in required if not results[name].ok]
    summary = "\n".join(
        f"{name}: {'ok' if results[name].ok else 'FAIL'}" for name in required
    )
    print(summary)
    # Never append to reading-session-check.log in the Raven output directory here: the
    # verify step holds that file open, and racing appends corrupt
    # its evidence. Stage logs and this summary are the record.
    if failed:
        print(f"FAILURES: {failed}; manifest withheld", file=sys.stderr)
        return 1
    manifest = {
        "complete": True,
        "failures": [],
        "skipped": [] if enabled else ["mutations"],
        "stages": {name: f"stages/{name}.log" for name in required},
    }
    (evidence / "manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )
    print("manifest written")
    return 0


if __name__ == "__main__":
    sys.exit(main())
