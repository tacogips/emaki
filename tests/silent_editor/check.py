#!/usr/bin/env python3
"""Verification harness for hidden native editor delivery (tests/silent_editor/design.md).

Run from the repository root after building Raven (the mise task verify:silent-editor
does this):

    python -B tests/silent_editor/check.py

Stages, each with its own log under silent-editor in the Raven output directory/ (paths are printed relative
to the checkout): policy, lean, quint, replay, editors, native. No stage is skipped:
a missing tool, an unavailable Metal device or a timeout is that stage's failure.
Every child is a direct, bounded child with stdin closed; no launcher, no `open`, no
terminal and no activation helper. The native stage runs separate processes whose windows
are never ordered, shown, key or active. All artifacts stay under the Raven output directory; the isolated
Raven project used for random replay lives in an owned run directory that is removed
afterwards (same convention as tests/reading_session).
"""

from __future__ import annotations

import os
import shutil
import signal
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / "tests" / "reading_session"))
import owned_scratch  # noqa: E402  (shared runner convention: owned, self-cleaning scratch)

OUT = None
RAVEN = None
QNT = HERE / "silent.qnt"
MODES = ["edit", "stop", "range", "reject"]
TRACES = [
    "delivery", "duplicate", "nested", "wrongWindow", "stopInCallback",
    "failureDuringService", "quiesce", "retryProgress", "retryGpuFailure",
    "retryStop", "denials",
]


class Child:
    def __init__(self, code, signaled, timed_out, out):
        self.code, self.signaled, self.timed_out, self.out = code, signaled, timed_out, out

    @property
    def status(self) -> str:
        if self.timed_out:
            return "timeout (child group killed and reaped)"
        if self.signaled:
            return f"killed by signal {self.signaled}"
        return f"exit {self.code}"


def run_child(argv, *, cwd, env, timeout) -> Child:
    try:
        proc = subprocess.Popen([str(a) for a in argv], cwd=str(cwd), env=env,
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, start_new_session=True)
    except OSError as exc:
        return Child(127, None, False, f"spawn failed: {exc}")
    timed_out = False
    try:
        out, _ = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        timed_out = True
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        out, _ = proc.communicate()
    rc = proc.returncode
    signaled = signal.Signals(-rc).name if rc is not None and rc < 0 else None
    code = 124 if timed_out else (128 + -rc if signaled else rc)
    return Child(code, signaled, timed_out, (out or b"").decode("utf-8", errors="replace"))


class Stage:
    def __init__(self, name: str):
        self.name = name
        self.path = OUT / f"{name}.log"
        self.lines: list[str] = []
        self.ok = True

    def note(self, text: str) -> None:
        self.lines.append(text)

    def run(self, cmd, *, cwd=None, env=None, timeout=600, expect=0) -> Child:
        self.note("$ " + " ".join(str(c) for c in cmd))
        full = dict(os.environ)
        full.update(env or {})
        child = run_child(cmd, cwd=cwd or ROOT, env=full, timeout=timeout)
        self.note(child.out)
        self.note(f"status: {child.status}")
        self.note(f"exit={child.code}")
        if child.code != expect:
            self.ok = False
        return child

    def finish(self) -> bool:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text("\n".join(self.lines) + "\n", encoding="utf-8")
        return self.ok


def odin_build(st: Stage, package: str, out: Path) -> bool:
    return st.run(["mise", "exec", "--", "odin", "build", package, "-vet", "-vet-packages:main",
                   f"-out:{out}"], timeout=900).code == 0


def stage_policy() -> Stage:
    st = Stage("policy")
    st.run(["mise", "exec", "--", "odin", "test", "odin/silent_policy", "-vet",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{OUT / 'policy-test'}"], timeout=900)
    return st


def stage_lean() -> Stage:
    st = Stage("lean")
    st.run([sys.executable, "-B", ROOT / "scripts/formal_part.py", HERE / "Silent.lean"], timeout=600)
    return st


def stage_quint(traces: Path) -> Stage:
    st = Stage("quint")
    st.run([RAVEN, "quint", "check", QNT], timeout=600)
    traces.mkdir(parents=True, exist_ok=True)
    st.run(["mise", "exec", "--", "quint", "test", QNT, "--match", "Test$", "--backend", "rust",
            "--seed=12345", "--out-itf", str(traces / "{test}.itf.json")], timeout=600)
    present = {p.name for p in traces.glob("*Test.itf.json")}
    missing = {t + "Test.itf.json" for t in TRACES} - present
    if missing:
        st.ok = False
        st.note(f"missing named traces: {sorted(missing)}")
    # Witnesses: delivery and retry progress must each be reachable, so the violation
    # of `witness_*` (exit status 1) is the passing outcome.
    for witness in ("witness_no_delivery", "witness_no_wake"):
        child = st.run(["mise", "exec", "--", "quint", "run", QNT, f"--invariant={witness}",
                        "--max-steps=12", "--max-samples=20000", "--seed=12345"],
                       timeout=600, expect=1)
        if child.code == 1 and "violation" not in child.out.lower():
            st.ok = False
            st.note(f"{witness}: nonzero exit without a reported violation")
    return st


def stage_replay(traces: Path, scratch: Path) -> Stage:
    st = Stage("replay")
    exe = OUT / "replay"
    if not odin_build(st, "tests/silent_editor/replay", exe):
        return st
    paths = sorted(str(p) for p in traces.glob("*Test.itf.json"))
    if not paths:
        st.ok = False
        st.note("no named traces from the quint stage")
        return st
    st.run([exe, *paths], timeout=300)
    if st.ok:
        st.run([sys.executable, "-B", HERE / "replay_controls.py", exe, traces], timeout=400)
    if st.ok:
        proj = scratch / "proj"
        proj.mkdir(parents=True, exist_ok=True)
        for name in ["odin", "vendor", "tests"]:
            if not (proj / name).exists():
                (proj / name).symlink_to(ROOT / name)
        shutil.copyfile(ROOT / "mise.toml", proj / "mise.toml")
        env = {"MISE_TRUSTED_CONFIG_PATHS": str(proj), **owned_scratch.raven_env(scratch),
               "RAVEN_RUNNER": "tests/silent_editor/replay"}
        st.run([RAVEN, "quint", "test", "tests/silent_editor/silent.qnt", "safe", "100", "60", "12345"],
               cwd=proj, env=env, timeout=1200)
        problem = owned_scratch.link_problem(proj, scratch)
        if problem:
            st.ok = False
            st.note(problem)
    return st


def stage_editors() -> Stage:
    """Focused windowless contracts of both adapters (admission before setup, the scoped
    grant, driver ownership). The hidden viewer migration is test:document-viewer."""
    st = Stage("editors")
    names = ",".join("rich_editor." + n for n in (
        "silent_conflicts_rejected_before_native_setup",
        "silent_grant_is_scoped_and_not_focus",
        "silent_driver_ownership_ends_on_quiesce",
    ))
    st.run(["mise", "exec", "--", "odin", "test", "odin/rich_editor", "-vet",
            "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-define:ODIN_TEST_NAMES={names}",
            f"-out:{OUT / 'rich-editor-silent'}"], timeout=1200)
    return st


def stage_native() -> Stage:
    st = Stage("native")
    exe = OUT / "native"
    if not odin_build(st, "tests/silent_editor/native", exe):
        return st
    for mode in MODES:
        child = st.run([exe, mode], env={"MTL_DEBUG_LAYER": "1"}, timeout=180)
        if child.code != 0:
            continue
        lines = child.out.splitlines()
        if "silent editor native: ok" not in lines or any(l.startswith("FAIL") for l in lines):
            st.ok = False
            st.note(f"{mode}: missing success line or a FAIL line")
        # The checks below must each have passed, not merely been absent.
        required = {
            "edit": ["PASS native insertion produced exactly 京都です",
                     "PASS a later completed frame painted the edit before close",
                     "PASS late insertion after teardown changes nothing"],
            "stop": ["PASS stop inside the callback: no edit, no notification"],
            "range": ["PASS invalid range refused, bytes unchanged"],
            "reject": ["PASS mixed unattended and activate rejected before setup",
                       "PASS driver without unattended rejected"],
        }[mode]
        for line in required:
            if lines.count(line) != 1:
                st.ok = False
                st.note(f"{mode}: expected exactly one {line!r}")
        for line in ("PASS window stayed invisible, non-key, non-main; process inert",
                     "PASS no forbidden desktop operation"):
            if mode != "reject" and lines.count(line) != 1:
                st.ok = False
                st.note(f"{mode}: expected exactly one {line!r}")
    return st


def main() -> int:
    global OUT, RAVEN
    OUT = raven_home.output_dir() / "silent-editor"
    RAVEN = raven_home.raven()
    OUT.mkdir(parents=True, exist_ok=True)
    scratch = owned_scratch.make_run(ROOT)
    traces = OUT / "traces"
    if traces.exists():
        for old in traces.glob("*.itf.json"):
            old.unlink()
    failed = []
    cleanup_error = None
    try:
        for name, make in (
            ("policy", stage_policy),
            ("lean", stage_lean),
            ("quint", lambda: stage_quint(traces)),
            ("replay", lambda: stage_replay(traces, scratch)),
            ("editors", stage_editors),
            ("native", stage_native),
        ):
            st = make()
            ok = st.finish()
            print(f"{'PASS' if ok else 'FAIL'} {name} log={st.path}")
            if not ok:
                failed.append(name)
    finally:
        cleanup_error = owned_scratch.remove_run(scratch, owned_scratch.build_root(ROOT))
        print("scratch: removed" if not cleanup_error else f"FAIL cleanup: {cleanup_error}", file=sys.stderr)
    if failed or cleanup_error:
        print("verify:silent-editor failed: " + ", ".join(failed + (["cleanup"] if cleanup_error else [])),
              file=sys.stderr)
        return 1
    print("verify:silent-editor passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
