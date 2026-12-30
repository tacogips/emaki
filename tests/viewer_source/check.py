#!/usr/bin/env python3
"""Fail-closed gate for live source replacement (odin/viewer_source/design.md).

    python -B tests/viewer_source/check.py

Stages, each with a log under viewer-source in the Raven output directory/: boundary, policy, lean, quint,
replay, mutants, native. No stage is skipped. A missing tool, a build error or a
timeout is that stage's failure. Every child is a bounded foreground child with stdin
closed. Mutants run in copies under a private run directory below the checkout's
build root, and only that run is removed afterwards. The native stage uses the hidden
unattended viewer: no window is shown, key, main or active.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import signal
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
PKG = ROOT / "odin" / "viewer_source"
sys.path.insert(0, str(ROOT / "tests" / "reading_session"))
import owned_scratch  # noqa: E402
import check_modes  # noqa: E402

OUT = None
RAVEN = None
QNT = PKG / "viewer_source.qnt"
LEAN = PKG / "ViewerSource.lean"
SEED = "12345"
TRACES = [
    "commit", "ordering", "firstVersion", "nested", "blocked", "metrics", "notLive",
    "quiesceInFlight", "commitWithoutBegin", "failure", "stop", "origin", "scrollCancels",
    "closeDuringCorrection", "capture", "resolve", "refusalAfterCapture", "busyRetry",
    "entryMove", "entryReturn", "staleEntryPublication", "selectionMove", "selectionLost",
]
WITNESSES = [
    "witness_no_commit", "witness_no_stale", "witness_no_duplicate", "witness_no_nested",
    "witness_no_blocked", "witness_no_publish_clear", "witness_no_scroll_clear",
    "witness_no_terminal_refusal", "witness_no_entry_follow", "witness_no_entry_absent",
    "witness_no_selection_kept", "witness_no_selection_cleared",
]
NATIVE_TEST = "refresh_keeps_logical_row_across_live_replacement"
REFUSAL_TEST = "refusal_keeps_published_scroll_state"
# Named native tests as (package, test package name, test, source file of its assertions).
ROW_TARGET = ("tests/document_viewer", "viewer_test", NATIVE_TEST, "refresh_test.odin")
REFUSAL_TARGET = ("odin/document_host/native", "document_host_native", REFUSAL_TEST, "viewer_refresh_test.odin")
# Local packages the replay may reach. The placement rule lives in the portable view.
REPLAY_CLOSURE = {"tests/viewer_source/replay", "odin/viewer_source", "vendor/raven/quint-odin"} | {
    "odin/" + name for name in ("document_view", "decor", "document", "editor", "heightmap",
                                "highlight", "lasso", "rich", "stream", "vim")
}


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
        proc = subprocess.Popen([str(a) for a in argv], cwd=str(cwd), env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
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

    def fail(self, text: str) -> None:
        self.ok = False
        self.note("FAIL " + text)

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


def odin(*args) -> list:
    return ["mise", "exec", "--", "odin", *args]


def policy_tests(st: Stage, directory: Path, tag: str, mode: str, expect=0) -> Child:
    return st.run(odin("test", directory, "-vet", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                       f"-out:{OUT / (tag + '-' + mode)}"), timeout=900, expect=expect)


def count_tests(path: Path) -> int:
    return len(re.findall(r"^@\(test\)", path.read_text(), re.M))


def stage_boundary() -> Stage:
    st = Stage("boundary")
    code = re.sub(r"//[^\n]*", "", (PKG / "policy.odin").read_text())
    imports = re.findall(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', code, re.M)
    if imports != ["core:math"] or re.search(r"\bforeign\b", code):
        st.fail(f"policy imports must be only core:math, found {imports}")
    st.note(f"policy imports: {imports}")
    deps = ROOT / ".agents/skills/odin-package-design/scripts/deps.py"
    cases = (
        ("policy", "odin/viewer_source", {"odin/viewer_source"}, ["--forbid", "odin/document_host", "--forbid", "vendor/gekko"]),
        ("replay", "tests/viewer_source/replay", REPLAY_CLOSURE,
         ["--forbid", "odin/document_host", "--forbid", "vendor/gekko"]),
        ("native", "odin/document_host/native", None, ["--require", "odin/viewer_source"]),
    )
    for label, entry, want, extra in cases:
        child = st.run([sys.executable, "-B", deps, entry, "--collection", "emaki=odin", "--forbid-tests-under", "odin", *extra],
                       timeout=300)
        got = {line.strip() for line in child.out.splitlines() if line.strip() and not line.startswith(("$", "status", "exit"))}
        if want is not None and child.code == 0:
            # Every local directory must be expected, none may be missing.
            local = {g for g in got if (ROOT / g).is_dir()}
            if local != want:
                st.fail(f"{label}: closure {sorted(local)} != {sorted(want)}")
    # Native reaches the policy, and the policy never reaches native: a reverse
    # import would put document_host into the policy closure, which the first case forbids.
    src = (ROOT / "odin/document_host/native/viewer.odin").read_text()
    if 'vsrc "../../viewer_source"' not in src:
        st.fail("native viewer must import the policy")
    child = st.run(odin("build", "tests/viewer_source/replay", "-vet", "-vet-packages:main", f"-out:{OUT / 'replay'}",
                        "-export-dependencies:json", f"-export-dependencies-file:{OUT / 'replay.deps.json'}"), timeout=900)
    if child.code == 0:
        files = json.loads((OUT / "replay.deps.json").read_text())["source_files"]
        # Only checkout files matter: the core library has platform files of its own.
        local = [f for f in files if Path(f).resolve().is_relative_to(ROOT)]
        bad = [f for f in local if any(x in f for x in ("document_host", "vendor/gekko", "_darwin", "_test.odin"))]
        if bad:
            st.fail(f"replay closure leaks platform or test files: {bad[:3]}")
        otool = st.run(["otool", "-L", OUT / "replay"], timeout=60)
        libs = [l.strip().split(" (")[0] for l in otool.out.splitlines() if l.strip().startswith("/") and not l.strip().endswith(":")]
        if set(libs) - {"/usr/lib/libSystem.B.dylib"}:
            st.fail(f"replay links {libs}")
    return st


def stage_policy() -> Stage:
    st = Stage("policy")
    expected = count_tests(PKG / "policy_test.odin")
    for mode in check_modes.modes():
        child = policy_tests(st, PKG, "policy-test", mode)
        m = re.search(r"Finished (\d+) tests? in [^\n]*All tests were successful", child.out)
        if not m or int(m.group(1)) != expected or expected == 0:
            st.fail(f"{mode}: expected {expected} executed tests")
        if re.search(r"leak|bad free", child.out, re.I):
            st.fail(f"{mode}: memory report")
    return st


def stage_lean() -> Stage:
    st = Stage("lean")
    formal_part.proved(LEAN)
    text = LEAN.read_text()
    if re.search(r"\bsorry\b|^\s*axiom\b", re.sub(r"/-.*?-/", "", text, flags=re.S), re.M):
        st.fail("Lean source uses sorry or axiom")
    return st


def stage_quint(traces: Path) -> Stage:
    st = Stage("quint")
    st.run([RAVEN, "quint", "check", QNT], timeout=600)
    traces.mkdir(parents=True, exist_ok=True)
    for old in traces.glob("*.itf.json"):
        old.unlink()
    st.run(["mise", "exec", "--", "quint", "test", QNT, "--match", "Test$", "--backend", "rust",
            f"--seed={SEED}", "--out-itf", str(traces / "{test}.itf.json")], timeout=900)
    present = {p.name for p in traces.glob("*Test.itf.json")}
    missing = {t + "Test.itf.json" for t in TRACES} - present
    if missing:
        st.fail(f"missing named traces: {sorted(missing)}")
    for witness in WITNESSES:
        child = st.run(["mise", "exec", "--", "quint", "run", QNT, f"--invariant={witness}", "--max-steps=40",
                        "--max-samples=20000", f"--seed={SEED}"], timeout=900, expect=1)
        if child.code == 1 and "violation" not in child.out.lower():
            st.fail(f"{witness}: nonzero exit without a reported violation")
    return st


def big(n):
    return {"#bigint": str(n)}


def replay_run(exe, path):
    child = run_child([exe, path], cwd=ROOT, env=dict(os.environ), timeout=120)
    return child.code, child.out.splitlines()


def replay_controls(st: Stage, exe: Path, traces: Path) -> None:
    clean = ["Replayed 1 traces (viewer-source) leaks=0 bad_frees=0"]
    controls = (
        ("commit", "commit", "fx", big(2), big(3), "expected 3 actual 2"),
        ("ordering", "begin", "den", big(5), big(0), "expected 0 actual 5"),
        ("origin", "publish", "pending", False, True, "expected true actual false"),
        ("resolve", "abort", "target", big(27), big(28), "expected 28 actual 27"),
        ("capture", "begin", "capLine", big(3), big(2), "expected 2 actual 3"),
        ("entryMove", "abort", "target", big(67), big(68), "expected 68 actual 67"),
        ("selectionMove", "abort", "selA", big(22), big(23), "expected 23 actual 22"),
    )
    for case, action, field, old, new, mismatch in controls:
        trace = traces / (case + "Test.itf.json")
        pristine = trace.read_bytes()
        code, out = replay_run(exe, trace)
        if code != 0 or any(out.count(l) != 1 for l in clean):
            st.fail(f"{case}: pristine replay failed: {out[-3:]}")
            continue
        data = json.loads(pristine)
        step = next((i for i, s in enumerate(data["states"]) if i > 0 and s["op"] == action and s[field] == old), None)
        if step is None:
            st.fail(f"{case}: no reached {action} step with {field}={old}")
            continue
        data["states"][step][field] = new
        probe = traces / (case + "-" + field + "-control.itf.json")
        probe.write_text(json.dumps(data))
        code, out = replay_run(exe, probe)
        want = [f"{probe} step {step} action {action} kind STATE_MISMATCH", f"  field {field}: {mismatch}"]
        if code != 1 or any(out.count(l) != 1 for l in want):
            st.fail(f"{case}: tampered trace not rejected at the tampered step: exit {code} {out[-4:]}")
        probe.write_bytes(pristine)
        code, out = replay_run(exe, probe)
        if code != 0 or any(out.count(l) != 1 for l in clean):
            st.fail(f"{case}: restored trace failed")
        st.note(f"control {case} step {step} {field} rejected and restored")


def entry_rule_control(st: Stage, traces: Path, scratch: Path) -> None:
    """A wrong production entry decision must fail the entry movement witness."""
    proj = scratch / "entry-rule"
    (proj / "tests" / "viewer_source").mkdir(parents=True)
    shutil.copytree(ROOT / "odin", proj / "odin", symlinks=True, ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copytree(HERE / "replay", proj / "tests" / "viewer_source" / "replay")
    (proj / "vendor").symlink_to(ROOT / "vendor")
    rel = "odin/document_view/model.odin"
    original = (proj / rel).read_text()
    trace = traces / "entryMoveTest.itf.json"
    exe = scratch / "entry-rule-replay"
    for tag in ("pristine", "mutant", "restored"):
        (proj / rel).write_text(original)
        if tag == "mutant" and not mutate(st, "entry rule", proj, rel, "r := min(rel, count - 1)", "r := rel"):
            return
        build = odin("build", proj / "tests" / "viewer_source" / "replay", "-vet", "-vet-packages:main", f"-out:{exe}")
        if st.run(build, timeout=900).code != 0:
            st.fail(f"entry rule {tag}: replay did not build")
            return
        code, out = replay_run(exe, trace)
        if tag == "mutant":
            if code != 1 or not any("STATE_MISMATCH" in l for l in out) or not any("field target:" in l for l in out):
                st.fail(f"entry rule mutant survived: exit {code} {out[-4:]}")
        elif code != 0:
            st.fail(f"entry rule {tag}: replay failed {out[-4:]}")
    st.note("control wrong entry decision rejected and restored")


def selection_rule_control(st: Stage, traces: Path, scratch: Path) -> None:
    """Accepting a shortened endpoint must fail the lost selection witness."""
    proj = scratch / "entry-rule"  # the isolated tree the entry rule control restored
    rel = "odin/document_view/model.odin"
    original = (proj / rel).read_text()
    exe = scratch / "selection-rule-replay"
    for tag in ("mutant", "restored"):
        (proj / rel).write_text(original)
        if tag == "mutant" and not mutate(st, "selection rule", proj, rel, "|| offset > end - start {", "{"):
            return
        build = odin("build", proj / "tests" / "viewer_source" / "replay", "-vet", "-vet-packages:main", f"-out:{exe}")
        if st.run(build, timeout=900).code != 0:
            st.fail(f"selection rule {tag}: replay did not build")
            return
        code, out = replay_run(exe, traces / "selectionLostTest.itf.json")
        if tag == "mutant":
            if code != 1 or not any("field selKept:" in l for l in out):
                st.fail(f"selection rule mutant survived: exit {code} {out[-4:]}")
        elif code != 0:
            st.fail(f"selection rule {tag}: replay failed {out[-4:]}")
    st.note("control shortened endpoint rejected and restored")


def stage_replay(traces: Path, scratch: Path, enabled=True) -> Stage:
    st = Stage("replay")
    exe = OUT / "replay"
    if st.run(odin("build", "tests/viewer_source/replay", "-vet", "-vet-packages:main", f"-out:{exe}"), timeout=900).code != 0:
        return st
    paths = sorted(str(p) for p in traces.glob("*Test.itf.json"))
    if len(paths) < len(TRACES):
        st.fail("named traces missing from the quint stage")
        return st
    child = st.run([exe, *paths], timeout=300)
    m = re.search(r"Replayed (\d+) traces \(viewer-source\)", child.out)
    if not m or int(m.group(1)) != len(paths):
        st.fail(f"expected {len(paths)} directed traces replayed")
    replay_controls(st, exe, traces)
    if enabled:
        entry_rule_control(st, traces, scratch)
        selection_rule_control(st, traces, scratch)
    proj = scratch / "proj"
    proj.mkdir(parents=True, exist_ok=True)
    for name in ["odin", "vendor", "tests"]:
        if not (proj / name).exists():
            (proj / name).symlink_to(ROOT / name)
    shutil.copyfile(ROOT / "mise.toml", proj / "mise.toml")
    env = {"MISE_TRUSTED_CONFIG_PATHS": str(proj), **owned_scratch.raven_env(scratch),
           "RAVEN_RUNNER": "tests/viewer_source/replay"}
    child = st.run([RAVEN, "quint", "test", "odin/viewer_source/viewer_source.qnt", "safe", "100", "60", SEED],
                   cwd=proj, env=env, timeout=1800)
    m = re.search(r"Replayed (\d+) traces \(viewer-source\)", child.out)
    if not m or int(m.group(1)) < 100:
        st.fail("seeded run did not replay at least 100 traces of depth 60 with seed " + SEED)
    st.note(f"seed={SEED} traces=100 depth=60")
    problem = owned_scratch.link_problem(proj, scratch)
    if problem:
        st.fail(problem)
    return st


POLICY_MUTANTS = (
    ("duplicate accepted", "if in_.version == s.version {return .Duplicate}", "if false {return .Duplicate}"),
    ("stale accepted", "if in_.version < s.version {return .Stale}", "if false {return .Stale}"),
    ("recapture after clamp", "case .Resize:\n\t// A pending correction is retained through resize, collapse and remeasure.",
     "case .Resize:\n\tn.pending = false"),
    ("refusal consumes version", "\t\t\tn.refusals = sat_inc(n.refusals)\n",
     "\t\t\tn.refusals = sat_inc(n.refusals)\n\t\t\tn.has_version, n.version = true, in_.version\n"),
    ("nested admitted", "if s.in_call {return .Nested}", "if false {return .Nested}"),
    ("quiesce does not gate", "if n.phase != .Closed {n.phase = .Quiesced}", "if false {n.phase = .Quiesced}"),
    ("newer delivery replaces origin", "if !s.pending {", "if true {"),
    ("bottom threshold", "f64(top) + f64(g.viewport) >= f64(g.total) - 0.5",
     "f64(top) + f64(g.viewport) > f64(g.total) - 0.5"),
    ("entry identity ignored", "rule(found, first, count,", "rule(false && found, first, count,"),
)

# (label, file, old, new, target, expression of the target's assertion that must fail)
NATIVE_MUTANTS = (
    ("restoration ignored", "odin/document_host/native/viewer_refresh.odin",
     "if dh.scroll_to(s.host, target) != .None {return .Staging_Failed}",
     # The discard keeps -vet from rejecting the mutant for an unused target.
     "_ = target\n\tif dh.scroll_to(s.host, 0) != .None {return .Staging_Failed}",
     ROW_TARGET, "p.staged_row"),
    ("client slot not switched", "odin/document_host/native/viewer_refresh.odin", "\ta.client.surface = &cb.s\n", "\n",
     ROW_TARGET, "p.staged_letter"),
    # The old mutating probe: scroll to the end and back to learn the extent.
    ("geometry probes by scrolling", "odin/document_host/native/viewer_refresh.odin",
     "total, hok := dh.total_height(s.host)",
     "dh.scroll_to(s.host, max(f32))\n\thi, hok := dh.scroll_top(s.host)\n\tdh.scroll_to(s.host, t)\n\ttotal := hi + viewport",
     REFUSAL_TARGET, "p.frame_kept"),
)


def mutate(st: Stage, label: str, base: Path, rel: str, old: str, new: str) -> bool:
    path = base / rel
    text = path.read_text()
    if text.count(old) != 1:
        st.fail(f"mutant {label}: pattern occurs {text.count(old)} times")
        return False
    path.write_text(text.replace(old, new))
    return True


def killed(child: Child, needle: str | None) -> bool:
    if child.code in (0, 124, 127) or child.timed_out:
        return False
    if re.search(r"\bError:", child.out) and "Finished" not in child.out:
        return False  # a build error cannot kill a mutant
    return needle is None or needle in child.out


def stage_mutants(scratch: Path) -> Stage:
    st = Stage("mutants")
    base = scratch / "mut"
    for label, old, new in POLICY_MUTANTS:
        d = base / ("p-" + re.sub(r"\W+", "_", label))
        shutil.copytree(PKG, d, ignore=shutil.ignore_patterns("*.md", "*.lean", "*.qnt"))
        pristine = policy_tests(st, d, "mut-pristine", "none")
        if pristine.code != 0:
            st.fail(f"{label}: pristine copy does not pass")
            continue
        if not mutate(st, label, d, "policy.odin", old, new):
            continue
        bad = policy_tests(st, d, "mut", "none", expect=1)
        if not killed(bad, None) or "Finished" not in bad.out:
            st.fail(f"{label}: mutant survived or did not fail observably")
        else:
            st.note(f"killed: {label}")
        # Restore and require the identical inputs to pass again.
        (d / "policy.odin").write_text((PKG / "policy.odin").read_text())
        if policy_tests(st, d, "mut-restored", "none").code != 0:
            st.fail(f"{label}: restored copy does not pass")
    st.ok = st.ok and not any(l.startswith("FAIL") for l in st.lines)
    return st


def copy_project(scratch: Path, tag: str) -> Path:
    proj = scratch / tag
    (proj / "tests").mkdir(parents=True)
    shutil.copytree(ROOT / "odin", proj / "odin", symlinks=True, ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copytree(ROOT / "tests/document_viewer", proj / "tests/document_viewer")
    (proj / "vendor").symlink_to(ROOT / "vendor")
    return proj


def native_test(st: Stage, proj: Path, tag: str, target, expect=0, mode="none") -> Child:
    # mise must run from ROOT (st.run's default), where the pinned toolchain is
    # visible. The absolute package path makes Odin build the copy, and the copy's
    # relative imports keep it there.
    package, owner, name, _ = target
    return st.run(odin("test", proj / package, "-vet", f"-o:{mode}", "-define:ODIN_TEST_INLINE=true",
                       "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-define:ODIN_TEST_NAMES={owner}.{name}",
                       f"-out:{OUT / tag}"), env={"MTL_DEBUG_LAYER": "1"}, timeout=1800, expect=expect)


def one_test_passed(child: Child) -> bool:
    # A filter that selects nothing also exits 0, so require the singular summary.
    return child.code == 0 and re.search(r"Finished 1 test in [^\n]*The test was successful\.", child.out) is not None


def assertion_failed(child: Child, target, expression: str) -> bool:
    _, _, name, source = target
    location = rf"\[{re.escape(source)}:\d+:{name}\(\)\]"
    return re.search(rf"{location}[^\n]*\b{re.escape(expression)}\b", child.out) is not None


def stage_native_mutants(scratch: Path) -> Stage:
    st = Stage("native-mutants")
    for label, rel, old, new, target, expression in NATIVE_MUTANTS:
        proj = copy_project(scratch, "n-" + re.sub(r"\W+", "_", label))
        if not one_test_passed(native_test(st, proj, "nmut-pristine", target)):
            st.fail(f"{label}: pristine copy does not pass exactly one test")
            continue
        original = (proj / rel).read_text()
        if not mutate(st, label, proj, rel, old, new):
            continue
        st.note(f"mutant: {label}")
        bad = native_test(st, proj, "nmut", target, expect=1)
        if (not killed(bad, target[2]) or "Finished 1 test in " not in bad.out
                or not assertion_failed(bad, target, expression)):
            st.fail(f"{label}: mutant survived or failed without the {expression} assertion")
        else:
            st.note(f"killed: {label}")
        (proj / rel).write_text(original)
        if not one_test_passed(native_test(st, proj, "nmut-restored", target)):
            st.fail(f"{label}: restored copy does not pass exactly one test")
    return st


def stage_native() -> Stage:
    st = Stage("native")
    env = {"MTL_DEBUG_LAYER": "1"}
    for mode in check_modes.modes():
        child = st.run(odin("test", "tests/document_viewer", "-vet", f"-o:{mode}", "-define:ODIN_TEST_INLINE=true",
                            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{OUT / ('document-viewer-' + mode)}"),
                       env=env, timeout=3000)
        expected = sum(count_tests(p) for p in (ROOT / "tests/document_viewer").glob("*_test.odin"))
        m = re.search(r"Finished (\d+) tests? in [^\n]*All tests were successful", child.out)
        if not m or int(m.group(1)) != expected:
            st.fail(f"{mode}: expected {expected} document_viewer tests to pass, including {NATIVE_TEST}")
        child = st.run(odin("test", "tests/viewer_source/consumer", "-vet", f"-o:{mode}", "-collection:emaki=odin",
                            "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                            f"-out:{OUT / ('consumer-' + mode)}"), env=env, timeout=1800)
        expected = count_tests(HERE / "consumer" / "consumer_test.odin")
        m = re.search(r"Finished (\d+) tests? in [^\n]*All tests were successful", child.out)
        if not m or int(m.group(1)) != expected:
            st.fail(f"{mode}: expected {expected} consumer tests to pass")
        if not one_test_passed(native_test(st, ROOT, f"refusal-{mode}", REFUSAL_TARGET, mode=mode)):
            st.fail(f"{mode}: {REFUSAL_TEST} did not run and pass exactly once")
        st.run(odin("test", "tests/document_host_contracts", "-vet", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                    f"-out:{OUT / ('contracts-' + mode)}"), env=env, timeout=1800)
    return st


def main() -> int:
    enabled = fault_controls.wanted("verify:viewer-source", [(name, PKG / "policy.odin", old) for name, old, _ in POLICY_MUTANTS]
                                    + [row[:3] for row in NATIVE_MUTANTS]
                                    + [("entry-rule", "odin/document_view/model.odin", "r := min(rel, count - 1)"),
                                       ("selection-rule", "odin/document_view/model.odin", "|| offset > end - start {")])
    global OUT, RAVEN
    OUT = raven_home.output_dir() / "viewer-source"
    RAVEN = raven_home.raven()
    OUT.mkdir(parents=True, exist_ok=True)
    scratch = owned_scratch.make_run(ROOT)
    traces = OUT / "traces"
    failed = []
    cleanup_error = None
    try:
        for name, make in (
            ("boundary", stage_boundary),
            ("policy", stage_policy),
            ("lean", stage_lean),
            ("quint", lambda: stage_quint(traces)),
            ("replay", lambda: stage_replay(traces, scratch, enabled)),
            *([("mutants", lambda: stage_mutants(scratch))] if enabled else []),
            ("native", stage_native),
            *([("native-mutants", lambda: stage_native_mutants(scratch))] if enabled else []),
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
        print("verify:viewer-source failed: " + ", ".join(failed + (["cleanup"] if cleanup_error else [])), file=sys.stderr)
        return 1
    print("verify:viewer-source passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
