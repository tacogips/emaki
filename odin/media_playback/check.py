"""Verification gate for odin/media_playback.

Run from the repository root:

    mise exec -- python -B odin/media_playback/check.py

Every child runs in the foreground, in its own process group, to terminal exit with an
argument array and a timeout; a timed-out group is killed and reaped. Each step writes its
complete combined output to a log in one private run directory .raven/media-playback-check-*
and the gate writes a manifest (argv, cwd, tool versions, seed, expected and actual counts,
durations, statuses, absolute log paths, replay commands). .raven/media-playback-check.log
gets a running marker first and is finalized with `GATE COMPLETE status=...`; only a log with
that line and status=PASS is a pass. A missing or refused tool, an unavailable native host, a
timeout, an incomplete log, a missing artifact, a missing required test, a skipped check or
any unexpected status makes the gate fail. Nothing is installed, downloaded, committed or
published, and no scratch is written under HOME (HOME is redirected into the run directory).

Scope: the Lean theorems are universal statements over Nat with machine bounds. The Odin
tests, the Lean vector comparison, the Quint samples and the replay sample the production
code; native tests cover the AVFoundation adapter, FFI and concurrency.
"""

import difflib
import hashlib
import json
import os
import platform
import re
import secrets
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from collections import Counter
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs  # noqa: E402
import check_modes  # noqa: E402
import lean_tools  # noqa: E402
import quint_evaluator  # noqa: E402

REPO = Path.cwd().resolve()
PKG = "odin/media_playback"
SEED = "69374795"
TIMEOUT = 3600
MODES = check_modes.modes()


def mode_flags(mode):
    return ["-vet", "-debug", "-o:none"] if mode == "none" else ["-vet", "-o:speed"]  # check-modes: flags of a mode chosen by the helper

RANDOM_TRACES = 100
MAX_STEPS = "40"
MAX_SAMPLES = "2000"
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
BUILD_PATHS = "scripts/raven_build_paths.py"
ODIN_PATHS = "scripts/odin_paths.py"
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"

PARENT_TESTS = """test_grid_saturates test_next_slot_max test_layout_limits test_native_layout
test_present_decision_boundaries test_drop_if_newer test_rust_last_slot_estimates test_seek_slots
test_paused_one_frame_stop test_paused_final_eof test_pause_resume_from_presented_slot
test_late_frame_drops_only_with_newer test_unpinned_201_shows_only_1 test_pinned_first_survives
test_immediate_eof_recovery test_recovery_failed_reopen test_failed_scan
test_failures_and_rejected_show test_cancellation_after_open test_wake_201_vs_first_sample_201
test_clock_drift_3hz test_discontinuities test_zero_duration test_probe_validation
test_session_play_pause_seek_step test_ended_restart test_step_overflow_rollback
test_ended_step_then_play test_dispose_during_loading test_replace_during_blocked_read
test_stale_publication_rejected test_duplicate_completion test_busy_join
test_release_after_dispose test_allocator_failure test_replacements_stress
test_real_video_row_identity test_lean_vectors
test_backward_clock_clamped test_recovery_with_cache test_stage_barriers_replace_and_pause
test_stage_barriers_dispose_destroy_store test_threaded_dispose_destroy_store_before_unblock
test_threaded_blocked_probe_cancel test_threaded_blocked_open_replace test_threaded_recovery_scan_replace
test_threaded_queued_show_replaced test_threaded_queued_show_disposed test_delayed_old_interrupt
test_repeated_pending_steps test_cancel_while_probing test_cross_thread_release_after_dispose
test_threaded_join_not_spuriously_busy test_malformed_frame_rejected test_threaded_worker_allocation
test_rich_allocation_failures""".split()

ADAPTER_TESTS = """test_rotation_tolerance test_transform_mirror_rejected test_first_pts_nonzero_rejected
test_vfr_selection_a_a_b test_vfr_hold_gap test_rate_rounding test_path_rejection
test_convert_padded_rows test_scale_nearest test_cmtime_checked test_native_layout_bounds
test_rational_overflow_checked""".split()

DIRECTED_TESTS = """playToEndTest pauseResumeTest seekStepTest endedRestartTest endedStepPlayTest
recoveryTest lateEofTest probeFailureTest playFailureTest cancelProbeTest notReadyTest
staleDuplicateTest disposeLoadingTest disposeIdleTest playWhilePlayingTest lateDropTest
recoverySupersededTest""".split()

# Operations and states the directed traces must reach through the production replay.
DIRECTED_OPS = {"bind", "take", "serve", "serveLate", "serveDrop", "fail", "redeliver", "play", "pause", "seek", "step",
                "cancel", "dispose", "join"}
DIRECTED_PHASES = {"Detached", "Probing", "Idle", "Decoding", "Unavailable", "Disposed", "Destroyed"}
DIRECTED_TAGS = {"Unloaded", "Ready", "Playing", "Paused", "Ended", "Loading", "Unavailable"}
RANDOM_OPS = {"play", "seek", "pause", "serve", "cancel", "take", "bind"}

THEOREM_RE = re.compile(r"^#print axioms\s+(\S+)", re.M)
ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
FETCH_RE = re.compile(r"(Fetching|Downloading)\s+(the\s+)?(Rust\s+)?evaluator|api\.github\.com|github\.com/quint", re.I)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


class PlacementError(Exception):
    """The configured Raven placement cannot be established or has drifted."""


def _one_path(flag, proc):
    if proc.returncode != 0:
        raise PlacementError(f"{flag} lookup failed with exit {proc.returncode}: {proc.stderr.strip()}")
    lines = proc.stdout.splitlines()
    if len(lines) != 1 or not lines[0].strip() or not os.path.isabs(lines[0]):
        raise PlacementError(f"{flag} lookup did not print exactly one absolute path: {proc.stdout!r}")
    try:
        path = Path(lines[0]).resolve(strict=True)
    except OSError as err:
        raise PlacementError(f"{flag} lookup names an unusable directory {lines[0]!r}: {err}")
    if not path.is_dir():
        raise PlacementError(f"{flag} lookup names a non-directory {lines[0]!r}")
    return path


def _lookup(repo, env, flag):
    # Use the driver's own interpreter; PATH may resolve python3 to an older build.
    argv = [sys.executable, "-I", "-B", str(repo / BUILD_PATHS), "--project", str(repo), flag]
    try:
        proc = subprocess.run(argv, capture_output=True, text=True, env=env, cwd=repo, check=False, timeout=check_jobs.TIMEOUT)
    except (OSError, subprocess.TimeoutExpired) as err:
        raise PlacementError(f"{flag} lookup could not run: {err}")
    return _one_path(flag, proc)


def admit_placement(repo, env):
    """Prove that the checkout's .raven is the configured directory, without writing anything.

    Returns the canonical directory. Raises PlacementError on any mismatch, dangling link,
    missing slot or failed lookup; nothing is repaired or migrated."""
    configured = _lookup(repo, env, "--print-path")
    active = _lookup(repo, env, "--print-home")
    slot = repo / ".raven"
    try:
        local = slot.resolve(strict=True)
    except OSError as err:
        raise PlacementError(f"{slot.name} is missing or dangling: {err}")
    if not local.is_dir():
        raise PlacementError(f"{slot.name} does not resolve to a directory")
    if not (os.path.samefile(configured, active) and os.path.samefile(configured, local)):
        raise PlacementError(
            "configured placement, active home and .raven disagree; inspect with raven home and raven builds path")
    return local


def _configured_leaf(env):
    """Absolute build-dir setting of the user's Raven config, or None."""
    import tomllib
    home = env.get("HOME")
    base = env.get("XDG_CONFIG_HOME") or (home and str(Path(home) / ".config"))
    if not base:
        return None
    config = Path(base) / "raven" / "config.toml"
    if not config.is_file():
        return None
    with config.open("rb") as stream:
        build = tomllib.load(stream).get("build", {})
    pattern = build.get("build-dir") if isinstance(build, dict) else None
    if not isinstance(pattern, str) or not pattern.strip():
        return None
    if pattern == "~" or pattern.startswith("~/"):
        if not home:
            return None
        pattern = str(Path(home) / pattern[2:])
    path = Path(pattern)
    if not path.is_absolute() or ".." in path.parts:
        return None
    return path.parent.resolve() / path.name


def sterile_env(repo, admitted, env, home, scratch=None):
    """Copy env into a sterile HOME while preserving the admitted Raven placement."""
    home = Path(home)
    (home / ".config").mkdir(parents=True, exist_ok=True)
    new = dict(env)
    new["HOME"] = str(home)
    new["XDG_CACHE_HOME"] = str(home / ".cache")
    new["XDG_CONFIG_HOME"] = str(home / ".config")
    if scratch is not None:
        for var in ("TMPDIR", "TMP", "TEMP"):
            new[var] = str(scratch)

    def holds(candidate):
        try:
            return os.path.samefile(admit_placement(repo, candidate), admitted)
        except (PlacementError, OSError):
            return False

    pinned = dict(new)
    pinned["RAVEN_BUILD_ROOT"] = str(admitted.parent)
    if holds(pinned):
        return pinned
    # A custom leaf template cannot be expressed by a root alone: carry it in a private config.
    leaf = _configured_leaf(env)
    new.pop("RAVEN_BUILD_ROOT", None)
    if leaf is not None:
        config = home / ".config" / "raven" / "config.toml"
        config.parent.mkdir(parents=True, exist_ok=True)
        config.write_text(f"[build]\nbuild-dir = {json.dumps(str(leaf))}\n", encoding="utf-8")
        if holds(new):
            return new
    raise PlacementError("the configured Raven placement does not survive the sterile HOME")


def allocate_scratch(repo, build_root, env):
    """Create unique run.* scratch inside the hashed Odin build directory for this checkout."""
    probe = dict(env)
    probe["ODIN_BUILD_ROOT"] = str(build_root)
    argv = [sys.executable, "-I", "-B", str(repo / ODIN_PATHS)]
    try:
        proc = subprocess.run(argv, capture_output=True, text=True, env=probe, cwd=repo, check=False, timeout=check_jobs.TIMEOUT)
    except (OSError, subprocess.TimeoutExpired) as err:
        raise PlacementError(f"cannot resolve the Odin build directory: {err}")
    if proc.returncode != 0:
        raise PlacementError(f"cannot resolve the Odin build directory: {proc.stderr.strip()}")
    lines = proc.stdout.splitlines()
    if len(lines) != 1 or not os.path.isabs(lines[0]) or not Path(lines[0]).is_dir():
        raise PlacementError(f"invalid Odin build directory result: {proc.stdout!r}")
    directory = Path(lines[0]).resolve(strict=True)
    if directory.parent != Path(build_root).resolve():
        raise PlacementError(f"Odin build directory {directory} is outside the build root")
    return Path(tempfile.mkdtemp(prefix="run.", dir=directory))


class Gate:
    def __init__(self, home):
        self.home = Path(home)
        self.status_log = self.home / "media-playback-check.log"
        self.build_root = None
        self.failures = []
        self.steps = []
        self.facts = {}
        self.stamp = time.strftime("%Y%m%d-%H%M%S")
        self.run = (self.home / f"media-playback-check-{self.stamp}-{secrets.token_hex(4)}").resolve()
        self.run.mkdir(parents=True)
        self.logs = self.run / "logs"
        self.logs.mkdir()
        self.bins = self.run / "bin"
        self.bins.mkdir()
        self.itf = self.run / "itf"
        self.itf.mkdir()
        self.gate_log = self.run / "gate.log"
        self.manifest_path = self.run / "manifest.json"
        self.started = time.time()
        self.env = dict(os.environ)
        self.tools = {}
        self.raven = None
        self.vectors = None
        self.scratch = None
        self.write_status("running")

    # -- status log -----------------------------------------------------------------------

    def write_status(self, status, extra=""):
        lines = [
            f"media-playback gate status: {status}",
            f"run directory: {self.run}",
            f"full log: {self.gate_log}",
            f"manifest: {self.manifest_path}",
            f"started: {time.strftime('%Y-%m-%dT%H:%M:%S', time.localtime(self.started))}",
        ]
        if extra:
            lines.append(extra)
        self.status_log.write_text("\n".join(lines) + "\n", encoding="utf-8")

    def say(self, text):
        print(text, flush=True)
        with open(self.gate_log, "a", encoding="utf-8") as f:
            f.write(text + "\n")

    # -- infrastructure -------------------------------------------------------------------

    def fail(self, name, message):
        self.failures.append(f"{name}: {message}")
        self.say(f"FAIL {name}: {message}")

    def need(self, condition, name, message):
        if not condition:
            self.fail(name, message)
        return bool(condition)

    def run_step(self, name, argv, env_extra=None, expect=0, timeout=TIMEOUT, cwd=None):
        """Run one foreground child in its own process group. Returns (status, text)."""
        argv = [str(a) for a in argv]
        log = self.logs / f"{len(self.steps):03d}-{re.sub(r'[^A-Za-z0-9_.-]+', '-', name)}.log"
        env = dict(self.env)
        env.update({k: str(v) for k, v in (env_extra or {}).items()})
        work = str(cwd or REPO)
        started = time.time()
        code = None
        with open(log, "w", encoding="utf-8") as out:
            out.write("$ " + " ".join(argv) + f"\n# cwd {work}\n")
            out.flush()
            try:
                proc = subprocess.Popen(argv, stdout=out, stderr=subprocess.STDOUT, env=env, cwd=work, start_new_session=True)
            except OSError as err:
                out.write(f"\ncannot start: {err}\n")
                code = "unstartable"
                proc = None
            if proc is not None:
                try:
                    code = proc.wait(timeout=timeout)
                except subprocess.TimeoutExpired:
                    out.write(f"\ntimeout after {timeout}s: killing process group\n")
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except OSError:
                        pass
                    proc.wait()
                    code = "timeout"
                else:
                    # reap stragglers of the group
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except OSError:
                        pass
            out.write(f"\nexit status: {code}\n")
        text = log.read_text(encoding="utf-8", errors="replace")
        complete = text.rstrip().endswith(f"exit status: {code}")
        entry = {
            "step": name,
            "argv": argv,
            "cwd": work,
            "expected_exit": expect,
            "exit": code,
            "log": str(log),
            "seconds": round(time.time() - started, 2),
            "complete_log": complete,
        }
        self.steps.append(entry)
        ok = code == expect and complete
        self.say(f"{'ok' if ok else 'FAILED':6} {name} exit={code} log={log}")
        if code != expect:
            self.fail(name, f"exit status {code}, expected {expect} (log {log})")
        if not complete:
            self.fail(name, f"incomplete log {log}")
        body = text.split("\n", 2)[2] if text.count("\n") >= 2 else text
        body = re.sub(r"\n?exit status: \S+\s*$", "", body)
        return code, body

    def capture(self, argv, env=None):
        try:
            return subprocess.run(
                argv, capture_output=True, text=True, env=env or self.env, cwd=REPO, check=False, timeout=check_jobs.TIMEOUT
            ).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            return ""

    # -- environment ----------------------------------------------------------------------

    def environment(self):
        name = "environment"
        if platform.system() != "Darwin":
            return self.fail(name, "media_playback requires macOS (AVFoundation)")
        mise = shutil.which("mise")
        if mise is None:
            return self.fail(name, "mise is unavailable")
        # Resolve every pinned tool to an absolute path before HOME or scratch change.
        odin = self.capture([mise, "which", "odin"])
        quint = self.capture([mise, "which", "quint"])
        prefix = self.capture([mise, "where", "github:leanprover/lean4"])
        lean = str(Path(prefix) / "bin" / "lean") if prefix else ""
        for tool, path in (("odin", odin), ("quint", quint), ("lean", lean)):
            if not path or not Path(path).is_file():
                return self.fail(name, f"cannot resolve pinned {tool} through mise (got {path!r})")
        self.tools = {"odin": odin, "quint": quint, "lean": lean}
        # Hashed build root inside the private run directory, resolved before changing HOME.
        build_root = self.run / "build-root"
        build_root.mkdir()
        self.env["ODIN_BUILD_ROOT"] = str(build_root)
        try:
            self.scratch = allocate_scratch(REPO, build_root, self.env)
        except PlacementError as err:
            return self.fail(name, str(err))
        self.build_root = self.scratch.parent
        home = self.scratch / "home"
        (home / ".cache").mkdir(parents=True)
        (home / ".config").mkdir()
        # Stage the one evaluator the pinned Quint runs from the configured cache, before
        # HOME changes. A missing or unusable one fails before Quint is invoked.
        try:
            source = quint_evaluator.find(quint, self.env)
            quint_home = quint_evaluator.stage_found(source, home / ".quint")
            self.facts["quint_evaluators"] = [str(source)]
        except quint_evaluator.EvaluatorError as err:
            return self.fail(name, str(err))
        # The placement was admitted before this gate wrote anything; carry it into the
        # sterile HOME (root pin, or a private config for a custom leaf) and recheck it.
        try:
            self.env = sterile_env(REPO, self.home, self.env, home, self.scratch)
        except PlacementError as err:
            return self.fail(name, str(err))
        self.env["QUINT_HOME"] = str(quint_home)
        self.env["PATH"] = os.pathsep.join(
            [str(Path(odin).parent), str(Path(quint).parent), self.env.get("PATH", "")]
        )
        try:
            lean_tools.pin(self.env, lean)
        except (OSError, ValueError) as err:
            return self.fail(name, str(err))
        versions = {
            "odin": self.capture([odin, "version"]),
            "quint": self.capture([quint, "--version"]),
            "lean": self.capture([lean, "--version"]),
            "python": sys.version.split()[0],
        }
        self.facts["versions"] = versions
        self.facts["seed"] = SEED
        self.facts["tools"] = self.tools
        self.facts["build_root"] = str(self.build_root)
        self.facts["scratch"] = str(self.scratch)
        ok = self.need("dev-2026-12" in versions["odin"], name, f"Odin dev-2026-12 required, found {versions['odin']!r}")
        ok &= self.need("0.35.0" in versions["quint"], name, f"Quint 0.35.0 required, found {versions['quint']!r}")
        ok &= self.need("4.36.0" in versions["lean"], name, f"Lean 4.36.0 required, found {versions['lean']!r}")
        ok &= self.need(shutil.which("otool", path=self.env["PATH"]) is not None, name, "otool is unavailable")
        for need in (
            f"{PKG}/source.odin", f"{PKG}/arithmetic.odin", f"{PKG}/scheduler.odin", f"{PKG}/session.odin",
            f"{PKG}/proofs/Verified.lean", f"{PKG}/proofs/Oracle.lean", f"{PKG}/lifecycle.qnt",
            f"{PKG}/replay/main.odin", f"{PKG}/consumer/main.odin", f"{PKG}/avfoundation",
            f"{PKG}/native_smoke", f"{PKG}/fixture_gen", DEPS, "vendor/raven/cli",
        ):
            ok &= self.need((REPO / need).exists(), name, f"missing {need}")
        # Raven: reuse .raven/raven, else bootstrap it from vendor/raven/cli into .raven.
        raven = self.home / "raven"
        if ok and not raven.exists():
            code, _ = self.run_step("build-raven", [odin, "build", "vendor/raven/cli", f"-out:{raven}"])
            ok &= self.need(code == 0 and raven.exists(), name, "cannot bootstrap the Raven executable")
        self.raven = raven
        self.say(f"environment: {json.dumps(versions)} seed={SEED} run={self.run}")
        return ok

    # -- static audits ---------------------------------------------------------------------

    def static_audit(self):
        name = "static-audit"
        forbidden = ("avfoundation", "fixture_gen", "native_smoke", "gekko", "appkit", "metal", "ffmpeg", "vendor:darwin", "vendor:")
        problems = []
        checked = 0
        for path in sorted((REPO / PKG).glob("*.odin")) + sorted((REPO / PKG / "consumer").glob("*.odin")):
            if path.name.endswith("_test.odin"):
                continue
            text = path.read_text(encoding="utf-8")
            for m in re.finditer(r'^\s*(?:foreign\s+)?import\s+(?:\w+\s+)?"([^"]+)"', text, re.M):
                checked += 1
                imp = m.group(1)
                low = imp.lower()
                if any(word in low for word in forbidden):
                    problems.append(f"{path.relative_to(REPO)}: forbidden import {imp!r}")
                if path.parent.name == "media_playback" and not (
                    re.match(r"^(core|base):", imp) or imp in ("../rich", "../document")
                ):
                    problems.append(f"{path.relative_to(REPO)}: unexpected parent import {imp!r}")
            if re.search(r'foreign\s+import', text) and path.parent.name == "media_playback":
                problems.append(f"{path.relative_to(REPO)}: parent has foreign imports")
        for p in problems:
            self.fail(name, p)
        self.steps.append({"step": name, "imports_checked": checked, "problems": problems})
        self.say(f"{'ok' if not problems else 'FAILED':6} {name} imports={checked}")

    def declared_tests(self, directory):
        names = []
        for path in sorted((REPO / directory).glob("*_test.odin")):
            text = path.read_text(encoding="utf-8")
            names += re.findall(r"^@\(test\)\s*\n\s*(\w+)\s*::\s*proc", text, re.M)
        return names

    # -- lean ---------------------------------------------------------------------------------

    def lean(self):
        name = "lean"
        proofs = REPO / PKG / "proofs"
        verified = (proofs / "Verified.lean").read_text(encoding="utf-8")
        body = re.sub(r"/-.*?-/", "", verified, flags=re.S)
        body = re.sub(r"--.*", "", body)
        for bad in (r"\bsorry\b", r"\badmit\b", r"^\s*axiom\b", r"\bnative_decide\b", r"\bunsafe\b", r"\bpartial\b", r"\bIO\b"):
            if re.search(bad, body, re.M):
                self.fail(name, f"Verified.lean contains forbidden construct {bad}")
        theorems = THEOREM_RE.findall(verified)
        declared = set(re.findall(r"^theorem\s+(\w+)", body, re.M))
        audited = {t.split(".")[-1] for t in theorems}
        self.need(declared and declared == audited, name, f"theorems without an axiom audit: {sorted(declared - audited)}")
        required = {
            "grid_saturates", "successor_checked", "estimate_ceil", "seek_floor", "packed_fits", "padded_last_byte",
            "initial_decision_wait", "wake_decision", "drop_requires_newer", "terminal_preserves_candidate",
        }
        self.need(required <= declared, name, f"missing required theorems {sorted(required - declared)}")
        olean = self.run / "olean"
        olean.mkdir()
        lean_env = {"RAVEN_LEAN_SRC": f"{PKG}/proofs", "LEAN_PATH": str(olean)}
        self.run_step("lean-prove", [self.raven, "lean", "prove", f"{PKG}/proofs/Verified.lean"], lean_env)
        # Independent elaboration with the pinned compiler: writes Verified.olean and the axiom report.
        _, text = self.run_step(
            "lean-axioms", [self.tools["lean"], "-o", olean / "Verified.olean", f"{PKG}/proofs/Verified.lean"], lean_env
        )
        self.need((olean / "Verified.olean").exists(), name, "Verified.olean was not produced")
        reported = {}
        for m in re.finditer(r"'([^']+)' (?:depends on axioms: \[([^\]]*)\]|does not depend on any axioms)", text):
            reported[m.group(1)] = {a.strip() for a in (m.group(2) or "").split(",") if a.strip()}
        for t in theorems:
            if t not in reported:
                self.fail(name, f"no axiom report for {t}")
            elif not reported[t] <= ALLOWED_AXIOMS:
                self.fail(name, f"{t} depends on unexpected axioms {sorted(reported[t] - ALLOWED_AXIOMS)}")
        for marker in ("sorryAx", "error:", "declaration uses 'sorry'"):
            if marker in text:
                self.fail(name, f"lean output contains {marker!r}")
        code, out = self.run_step(
            "lean-oracle", [self.tools["lean"], "--run", f"{PKG}/proofs/Oracle.lean"], lean_env
        )
        vectors = self.run / "vectors.txt"
        if code == 0:
            vectors.write_text(out.rstrip("\n") + "\n", encoding="utf-8")
        ok = self.need(vectors.exists() and vectors.stat().st_size > 0, name, "oracle rows missing")
        self.vectors = vectors
        rows = 0
        if ok:
            lines = vectors.read_text(encoding="utf-8").splitlines()
            ids = [ln.split(" ", 1)[0] for ln in lines if ln and not ln.startswith("#")]
            rows = len(ids)
            self.need(len(set(ids)) == rows, name, "duplicate vector IDs")
            self.need(rows >= 256, name, f"only {rows} vectors (256 required)")
            header = lines[0] if lines else ""
            counts = dict((k, int(v)) for k, v in re.findall(r"(\w+)=(\d+)", header))
            self.need(sum(counts.values()) == rows, name, f"header counts {sum(counts.values())} != rows {rows}")
            self.facts["vector_counts"] = counts
        self.facts["theorems_audited"] = len(reported)
        self.facts["theorems_declared"] = len(declared)
        self.facts["vector_rows"] = rows
        self.vector_rows = rows

    # -- odin tests ------------------------------------------------------------------------------

    def odin_test(self, label, package, required):
        declared = self.declared_tests(package)
        self.need(len(declared) == len(set(declared)), f"tests-{label}", "duplicate test names")
        missing = sorted(set(required) - set(declared))
        self.need(not missing, f"tests-{label}", f"required tests not declared: {missing}")
        self.need(len(declared) > 0, f"tests-{label}", "no tests declared")
        for mode in MODES:
            name = f"test-{label}-{mode}"
            report = self.run / f"vectors-report-{label}-{mode}.txt"
            flags = mode_flags(mode)
            env = {"MEDIA_PLAYBACK_VECTORS": str(self.vectors), "MEDIA_PLAYBACK_VECTORS_REPORT": str(report)}
            code, text = self.run_step(
                name,
                [self.tools["odin"], "test", package, *flags, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                 f"-out:{self.bins / f'{label}-test-{mode}'}"],
                env,
            )
            clean = ANSI_RE.sub("", text)
            m = re.search(r"Finished (\d+) tests?", clean)
            count = int(m.group(1)) if m else 0
            self.need(m is not None and count > 0, name, "no test count in output")
            self.need(count == len(declared), name, f"ran {count} tests, declared {len(declared)}")
            self.need("All tests were successful" in clean, name, "not all tests were successful")
            for bad in ("leaked", "Bad free", "bad free", "FAILED", "tests failed", "panic"):
                if bad in clean:
                    self.fail(name, f"output contains {bad!r}")
            self.facts.setdefault("test_counts", {})[f"{label}-{mode}"] = {"ran": count, "declared": len(declared)}
            if label == "parent":
                rep = report.read_text(encoding="utf-8") if report.exists() else ""
                m = re.search(r"VECTORS OK rows=(\d+) unique=(\d+)", rep)
                if self.need(m is not None, name, f"vector report missing or not ok: {rep[:300]!r}"):
                    self.need(int(m.group(1)) == self.vector_rows == int(m.group(2)), name,
                              f"compared {m.group(1)} rows, oracle printed {self.vector_rows}")
                    self.facts.setdefault("vectors_compared", {})[mode] = int(m.group(1))

    # -- dependency audit -----------------------------------------------------------------------

    def dependencies(self):
        base = {PKG, "odin/rich", "odin/document"}
        cases = {
            "parent": (PKG, base),
            "consumer": (f"{PKG}/consumer", base | {f"{PKG}/consumer"}),
            "adapter": (f"{PKG}/avfoundation", base | {f"{PKG}/avfoundation"}),
            "native": (f"{PKG}/native_smoke", base | {f"{PKG}/native_smoke", f"{PKG}/avfoundation", f"{PKG}/fixture_gen"}),
            "fixture": (f"{PKG}/fixture_gen", {f"{PKG}/fixture_gen"}),
        }
        for label, (entry, expected) in cases.items():
            name = f"deps-{label}"
            argv = [sys.executable, "-B", DEPS, entry, "--forbid-tests-under", "odin"]
            if label in ("parent", "consumer", "adapter", "native"):
                argv += ["--require", "odin/rich", "--forbid", "vendor/gekko"]
            if label in ("parent", "consumer", "adapter"):
                argv += ["--forbid", f"{PKG}/fixture_gen"]
            if label in ("parent", "consumer"):
                argv += ["--forbid", f"{PKG}/avfoundation"]
            argv += ["--require", entry]
            code, text = self.run_step(name, argv)
            got = {ln.strip() for ln in text.splitlines() if ln.strip()}
            self.need(got == expected, name, f"directory set {sorted(got)} != {sorted(expected)}")
            self.facts.setdefault("dependency_sets", {})[label] = sorted(got)

    def linkage(self, binary, name, must, must_not):
        code, text = self.run_step(name, ["otool", "-L", binary])
        low = text
        for fw in must:
            self.need(fw in low, name, f"{fw} is not linked")
        for fw in must_not:
            self.need(fw not in low, name, f"{fw} must not be linked")

    # -- builds and runs ----------------------------------------------------------------------------

    def build(self, label, package, mode, extra=()):
        out = self.bins / f"{label}-{mode}"
        flags = mode_flags(mode)
        code, _ = self.run_step(f"build-{label}-{mode}", [self.tools["odin"], "build", package, *flags, *extra, f"-out:{out}"])
        self.need(out.exists(), f"build-{label}-{mode}", f"missing binary {out}")
        return out

    def check_named(self, label, mode, text):
        prefix = label.upper() + " PASS "
        seen = [line[len(prefix):] for line in text.splitlines() if line.startswith(prefix)]
        if label == "native":
            clips = (
                "A all frames", "A seek 5", "A seek 6", "A seek 9", "A overestimated duration",
                "A scaled 50x30", "B resume 1", "VFR [0,140,900]", "VFR [0,140,900] seek 1",
                "VFR [0,100,900]", "VFR [0,100,900] seek 5", "rotation 90", "rotation 180",
                "rotation 270", "padded rows", "fresh playback after cancel",
            )
            required = {f"{clip}: {case}" for clip in clips for case in (
                "open", "frame count", "slots, times and pixels", "ends with EOF", "EOF is sticky")}
            required.update({
                "B session: paused slot 1", "B session: resumed pixels", "B session: exact end",
                "session: playback reaches Ended", "session: exact last slot 9", "session: joined",
                "cancel: next reports cancellation", "cancel: interrupt signalled and released exactly once",
                "cancel: latched token cancels the first read", "cancel: latched registration signalled and released once",
                "cancel: registered case ran", "cancel: latched case ran",
                "cancel: a denied token fails the registered case", "cancel: a denied token fails the latched case",
                "cancel: a denied worker fails without waiting", "cancel: denied cases release what they took",
                "cancel: a denied URL token opens nothing", "cancel: a URL token reaches open once",
                "A: seek past end is immediate EOF", "corrupt file is rejected", "open rejects URLs",
                "tail: estimated slot 21", "tail: recovered frame 9 at 900 ms",
                "tail: cached seek to frame 9", "tail: opens 21 then 0 then 9",
                "audio tail: track durations", "audio tail: video probe",
                "audio tail: final pixels", "audio tail: cached seek",
                "native handles balanced after all streams closed",
            })
        else:
            required = {"frame layout", "frame pixels", "second acquire is Busy", "release zeroes the frame",
                        "no stale publication after pause", "ended outcome", "second row unchanged",
                        "relocated row updated", "removed row is stale", "hold a frame across teardown",
                        "cancel restored the row", "join_destroy succeeded", "session storage released",
                        "every provider frame released exactly once", "every stream closed", "every acquired frame released"}
        # Four take_frame calls precede the separate teardown lease.
        per_frame = {"acquire_frame", "frame slot", "frame layout", "frame pixels",
                     "second acquire is Busy", "release zeroes the frame"} if label == "consumer" else set()
        expected = {name: 1 for name in required}
        expected.update(dict.fromkeys(per_frame, 4))
        for name, count in sorted(expected.items()):
            actual = seen.count(name)
            self.need(actual == count, f"run-{label}-{mode}",
                      f"{name}: expected {count} named passes, got {actual}")
        return len(seen)

    def entries(self):
        for mode in MODES:
            consumer = self.build("consumer", f"{PKG}/consumer", mode)
            code, text = self.run_step(f"run-consumer-{mode}", [consumer])
            self.check_named("consumer", mode, text)
            m = re.search(r"^CONSUMER OK frames=(\d+) releases=\1$", text, re.M)
            self.need(m is not None and int(m.group(1)) > 0, f"run-consumer-{mode}", "consumer did not report frames")
            self.facts.setdefault("consumer_frames", {})[mode] = int(m.group(1)) if m else 0
            if mode == "none":
                self.linkage(consumer, "linkage-consumer", ("libSystem",),
                             ("AVFoundation", "CoreMedia", "CoreVideo", "VideoToolbox"))
        for mode in MODES:
            native = self.build("native_smoke", f"{PKG}/native_smoke", mode)
            fixtures = self.run / f"native-{mode}"
            fixtures.mkdir()
            code, text = self.run_step(f"run-native-{mode}", [native, fixtures])
            m = re.search(r"NATIVE SMOKE OK checks=(\d+)", text)
            total = self.check_named("native", mode, text)
            self.need(m is not None and int(m.group(1)) == total, f"run-native-{mode}", "native count differs from named passes")
            self.facts.setdefault("native_checks", {})[mode] = int(m.group(1)) if m else 0
            if mode == "none":
                self.linkage(native, "linkage-native", ("AVFoundation", "CoreMedia", "CoreVideo"), ())

    def paused_resume_control(self):
        name = "paused-resume-control"
        iso = self.run / name
        for package in ("odin/document", "odin/rich", PKG):
            shutil.copytree(REPO / package, iso / package,
                            ignore=shutil.ignore_patterns("*.o", ".raven"))
        source = iso / PKG / "session.odin"
        pristine = source.read_bytes()
        old = b"\treturn begin_request(impl, &job, nv.position_slot, true)\n"
        new = (b"\tstart := nv.position_slot\n"
               b"\tif view.state == .Paused && nv.rate == 3 {\n"
               b"\t\tstart = u64((u128(start) * 1000 / 3) * 3 / 1000)\n"
               b"\t}\n"
               b"\treturn begin_request(impl, &job, start, true)\n")
        if not self.need(pristine.count(old) == 1, name, "expected one Play request boundary"):
            return
        mutated = pristine.replace(old, new)
        patch = self.run / f"{name}.patch"
        patch.write_bytes(b"".join(difflib.diff_bytes(
            difflib.unified_diff, pristine.splitlines(True), mutated.splitlines(True),
            b"a/odin/media_playback/session.odin", b"b/odin/media_playback/session.odin")))
        facts = {"patch": str(patch.relative_to(self.run)), "pristine_sha256": hashlib.sha256(pristine).hexdigest(),
                 "mutant_sha256": hashlib.sha256(mutated).hexdigest(), "modes": {}}
        self.facts[name] = facts

        for mode in MODES:
            flags = mode_flags(mode)
            before = len(self.failures)
            runs = {}
            try:
                for stage, content, expected in (("pristine", pristine, 0), ("mutant", mutated, 1),
                                                  ("restored", pristine, 0)):
                    source.write_bytes(content)
                    label = f"{name}-{stage}-{mode}"
                    binary = self.bins / label
                    code, _ = self.run_step(f"build-{label}",
                                            [self.tools["odin"], "build", f"{PKG}/native_smoke",
                                             *flags, f"-out:{binary}"], cwd=iso)
                    if code != 0 or not self.need(binary.is_file(), label, "missing native binary"):
                        break
                    fixtures = self.run / label
                    fixtures.mkdir()
                    code, output = self.run_step(label, [binary, fixtures], expect=expected, cwd=iso)
                    if code != expected:
                        break
                    lines = output.splitlines()
                    passes = Counter(line for line in lines if line.startswith("NATIVE PASS "))
                    failures = [line for line in lines if line.startswith("FAIL: ")]
                    summaries = [line for line in lines if line.startswith("NATIVE SMOKE ")]
                    total = passes.total()
                    if expected == 0:
                        self.check_named("native", f"{stage}-{mode}", output)
                        valid = not failures and summaries == [f"NATIVE SMOKE OK checks={total}"]
                    else:
                        valid = (len(failures) == 1
                                 and re.fullmatch(r"FAIL: B session: resumed pixels \(line \d+\)", failures[0])
                                 and summaries == [f"NATIVE SMOKE FAILED failures=1 checks={total + 1}"]
                                 and lines.count("B resume request: expected slot 1, actual slot 0") == 1
                                 and passes == runs["pristine"] - Counter({
                                     "NATIVE PASS B session: resumed pixels": 1,
                                     "NATIVE PASS B session: exact end": 1}))
                    if not self.need(valid, label, "unexpected native checks or summary"):
                        break
                    runs[stage] = passes
            finally:
                source.write_bytes(pristine)
                self.need(source.read_bytes() == pristine, name, "source restoration differs from pristine bytes")
            caught = self.need(
                len(runs) == 3 and runs["restored"] == runs["pristine"] and len(self.failures) == before,
                name, f"{mode}: incomplete pristine, mutant and restored comparison")
            facts["modes"][mode] = {"caught": caught}

    # -- quint ------------------------------------------------------------------------------------------

    def quint(self):
        name = "quint"
        model = f"{PKG}/lifecycle.qnt"
        q = self.tools["quint"]
        text = (REPO / model).read_text(encoding="utf-8")
        static = re.findall(r"^\s*run\s+(\w+Test)\b", text, re.M)
        self.need(sorted(static) == sorted(DIRECTED_TESTS), name, f"model tests {sorted(static)} != expected")
        self.run_step("quint-typecheck", [q, "typecheck", model])
        _, tout = self.run_step(
            "quint-directed",
            [q, "test", model, "--backend=rust", "--match=Test$", f"--seed={SEED}", "--max-samples=1",
             f"--out-itf={self.itf}/directed_{{test}}_{{seq}}.itf.json"],
        )
        clean = ANSI_RE.sub("", tout)
        for t in DIRECTED_TESTS:
            self.need(re.search(rf"(?:✓|ok)\s+{t}\b", clean) is not None, name, f"directed test {t} did not pass")
        m = re.search(r"(\d+) passing", clean)
        self.need(m is not None and int(m.group(1)) == len(DIRECTED_TESTS), name, "directed passing count mismatch")
        self.need("failing" not in clean, name, "quint reports failing tests")
        self.need(not FETCH_RE.search(clean), name, "quint fetched or downloaded a dependency (directed)")
        _, rout = self.run_step(
            "quint-random",
            [q, "run", model, "--backend=rust", "--invariant=safe", f"--seed={SEED}", f"--max-samples={MAX_SAMPLES}",
             f"--max-steps={MAX_STEPS}", f"--n-traces={RANDOM_TRACES}", f"--out-itf={self.itf}/random_{{seq}}.itf.json"],
        )
        rclean = ANSI_RE.sub("", rout)
        self.need("No violation found" in rclean or "[ok]" in rclean, name, "random run did not report invariant success")
        self.need(not FETCH_RE.search(rclean), name, "quint fetched or downloaded a dependency (random)")
        self.need("Invariant violated" not in rclean and "[violation]" not in rclean, name, "invariant violated")
        self.directed = sorted(self.itf.glob("directed_*.itf.json"))
        self.randoms = sorted(self.itf.glob("random_*.itf.json"))
        self.need(len(self.directed) == len(DIRECTED_TESTS), name, f"{len(self.directed)} directed traces, want {len(DIRECTED_TESTS)}")
        self.need(len(self.randoms) == RANDOM_TRACES, name, f"{len(self.randoms)} random traces, want exactly {RANDOM_TRACES}")
        self.facts["quint"] = {
            "directed_traces": len(self.directed), "random_traces": len(self.randoms), "seed": SEED,
            "max_samples": MAX_SAMPLES, "max_steps": MAX_STEPS,
        }

    # -- replay ------------------------------------------------------------------------------------------

    def build_replay(self):
        self.replay_bins = {}
        for mode in MODES:
            self.replay_bins[mode] = self.build("replay", f"{PKG}/replay", mode, ("-vet-packages:main,media_playback",))

    def replay(self, mode, traces, name, expect=0, binary=None):
        argv = [binary or self.replay_bins[mode], *traces]
        return self.run_step(name, argv, expect=expect)

    @staticmethod
    def coverage(text):
        cov = {}
        for key in ("ops", "phases", "pb"):
            m = re.search(rf"^COVERAGE-{key} (.*)$", text, re.M)
            cov[key] = {k: int(v) for k, v in (p.rsplit(":", 1) for p in m.group(1).split(",") if p)} if m else {}
        m = re.search(r"^COVERAGE (.*)$", text, re.M)
        cov["counts"] = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", m.group(1))} if m else {}
        return cov

    def replays(self):
        name = "replay"
        regress = sorted((REPO / PKG / "tests").glob("*.itf.json"))
        for mode in MODES:
            if regress:
                _, text = self.replay(mode, regress, f"regression-replay-{mode}")
                self.need(f"Replayed {len(regress)} traces" in text, name, f"regression replay count in {mode}")
            _, dtext = self.replay(mode, self.directed, f"directed-replay-{mode}")
            self.need(f"Replayed {len(self.directed)} traces" in dtext, name, f"directed replay count in {mode}")
            dc = self.coverage(dtext)
            self.need(DIRECTED_OPS <= set(dc["ops"]), name, f"directed ops missing {sorted(DIRECTED_OPS - set(dc['ops']))}")
            self.need(DIRECTED_PHASES <= set(dc["phases"]), name, f"directed phases missing {sorted(DIRECTED_PHASES - set(dc['phases']))}")
            self.need(DIRECTED_TAGS <= set(dc["pb"]), name, f"directed rich states missing {sorted(DIRECTED_TAGS - set(dc['pb']))}")
            for key in ("accepted", "rejected", "recovery", "late_show", "late_drop", "stale", "duplicate"):
                self.need(dc["counts"].get(key, 0) > 0, name, f"directed coverage: no {key} branch")
            _, rtext = self.replay(mode, self.randoms, f"random-replay-{mode}")
            self.need(f"Replayed {len(self.randoms)} traces" in rtext, name, f"random replay count in {mode}")
            rc = self.coverage(rtext)
            self.need(rc["counts"].get("transitions", 0) >= 1000, name, f"random transitions {rc['counts'].get('transitions', 0)} < 1000")
            self.need(RANDOM_OPS <= set(rc["ops"]), name, f"random ops missing {sorted(RANDOM_OPS - set(rc['ops']))}")
            self.need(rc["counts"].get("rejected", 0) > 0, name, "random traces never rejected a delivery")
            self.need(rc["pb"].get("Playing", 0) >= 20, name, f"random traces reached Playing only {rc['pb'].get('Playing', 0)} times (<20)")
            self.need(len(set(rc["pb"]) & DIRECTED_TAGS) >= 3, name, "random traces reached fewer than three playback states")
            self.facts.setdefault("replay_coverage", {})[mode] = {"directed": dc, "random": rc}
            self.facts.setdefault("replay_commands", {})[mode] = {
                "directed": " ".join(str(a) for a in [self.replay_bins[mode], *self.directed]),
                "random": " ".join(str(a) for a in [self.replay_bins[mode], *self.randoms]),
            }

    # -- negative control -------------------------------------------------------------------------------

    OLD = "\t\tcase .Lookahead:\n\t\t\td.pending = Outcome {\n\t\t\t\tkind = .Ended,\n\t\t\t}\n\t\t\treturn show_candidate(d)\n"
    NEW = "\t\tcase .Lookahead:\n\t\t\td.pending = Outcome {\n\t\t\t\tkind = .Ended,\n\t\t\t}\n\t\t\treturn finish_step(d)\n"

    def negative_control(self):
        name = "negative-control"
        late = [p for p in self.directed if "lateEofTest" in p.name]
        if not self.need(len(late) == 1, name, "no unique lateEofTest ITF trace"):
            return
        trace = late[0]
        states = json.loads(trace.read_text(encoding="utf-8"))["states"]
        steps = [i for i, st in enumerate(states) if st.get("op") == "serveLate"]
        if not self.need(len(steps) == 1, name, "lateEofTest must contain exactly one serveLate step"):
            return
        expected_step = steps[0]
        iso = self.run / "negative-control"
        ignore = shutil.ignore_patterns(
            "avfoundation", "native_smoke", "fixture_gen", "consumer", "tests", "proofs", "*.o", ".raven", "*.itf.json"
        )
        for rel, ign in (("odin/rich", shutil.ignore_patterns("*.o")), ("odin/document", shutil.ignore_patterns("*.o")),
                         ("vendor/raven/quint-odin", shutil.ignore_patterns("*.o")), (PKG, ignore)):
            shutil.copytree(REPO / rel, iso / rel, ignore=ign)
        source = iso / PKG / "scheduler.odin"
        pristine = source.read_text(encoding="utf-8")
        if not self.need(pristine.count(self.OLD) == 1, name, "the lookahead EOF guard was not found exactly once"):
            return
        mutated = pristine.replace(self.OLD, self.NEW)
        patch = "".join(difflib.unified_diff(pristine.splitlines(True), mutated.splitlines(True),
                                             "a/scheduler.odin", "b/scheduler.odin"))
        (self.run / "negative-control.patch").write_text(patch, encoding="utf-8")
        facts = {"patch": str(self.run / "negative-control.patch"), "trace": str(trace), "trace_sha256": sha256(trace),
                 "expected_step": expected_step, "pristine_sha256": hashlib.sha256(pristine.encode()).hexdigest(),
                 "mutant_sha256": hashlib.sha256(mutated.encode()).hexdigest(), "modes": {}}
        for mode in MODES:
            flags = mode_flags(mode)

            def build(tag):
                out = self.bins / f"negctl-{tag}-{mode}"
                self.run_step(
                    f"negctl-build-{tag}-{mode}",
                    [self.tools["odin"], "build", f"{iso / PKG / 'replay'}", *flags, "-vet-packages:main,media_playback", f"-out:{out}"],
                    cwd=iso,
                )
                return out

            source.write_text(pristine, encoding="utf-8")
            before = len(self.failures)
            clean = build("pristine")
            code, baseline = self.replay(mode, [trace], f"negctl-pristine-{mode}", binary=clean)
            if not self.need(len(self.failures) == before and code == 0 and
                             "Replayed 1 traces (media_playback) leaks=0 bad_frees=0" in baseline,
                             name, f"{mode}: pristine EOF replay did not pass"):
                return
            source.write_text(mutated, encoding="utf-8")
            mutant = build("mutant")
            code, text = self.replay(mode, [trace], f"negctl-mutant-{mode}", expect=1, binary=mutant)
            first = text.splitlines()[0] if text.strip() else ""
            ok = self.need(
                re.search(rf"step {expected_step} action serveLate kind STATE_MISMATCH", first) is not None,
                name, f"{mode}: first divergence is not the lookahead EOF step {expected_step}: {first!r}")
            ok &= self.need(code == 1 and re.search(r"field look: expected show:4 actual release:4", text) is not None, name,
                            f"{mode}: expected Show(4) vs actual Release(4) diagnostic missing")
            source.write_text(pristine, encoding="utf-8")
            restored = build("restored")
            restored_code, restored_log = self.replay(mode, [trace], f"negctl-restored-{mode}", binary=restored)
            ok &= self.need(restored_code == 0 and len(self.failures) == before and
                            "Replayed 1 traces (media_playback) leaks=0 bad_frees=0" in restored_log,
                            name, f"{mode}: incomplete EOF control")
            facts["modes"][mode] = {
                "pristine_binary": str(clean), "mutant_binary": str(mutant), "restored_binary": str(restored),
                "mutant_sha256": sha256(mutant), "pristine_sha256": sha256(clean),
                "replay_command": f"{mutant} {trace}", "diverged_as_predicted": bool(ok),
            }
            self.need(sha256(clean) != sha256(mutant), name, f"{mode}: mutant binary equals pristine binary")
        self.facts["negative_control"] = facts

    STALE_OLD = "impl.current.request_gen != 0 && event.id == impl.current && impl.active && impl.active_id == impl.current && "

    def stale_control(self):
        """Isolated stale-publication defect: the identity guard of the publication path is removed.
        The pristine parent suite passed above in the same gate; the mutant must then fail
        test_stale_publication_rejected. A mutant that survives is reported as a gate failure."""
        name = "stale-control"
        iso = self.run / "stale-control"
        for rel in ("odin/rich", "odin/document", "vendor/raven/quint-odin"):
            shutil.copytree(REPO / rel, iso / rel, ignore=shutil.ignore_patterns("*.o"))
        shutil.copytree(REPO / PKG, iso / PKG, ignore=shutil.ignore_patterns(
            "avfoundation", "native_smoke", "fixture_gen", "consumer", "replay", "tests", "proofs", "*.o", ".raven", "*.itf.json"))
        source = iso / PKG / "session.odin"
        pristine = source.read_text(encoding="utf-8")
        if not self.need(pristine.count(self.STALE_OLD) == 1, name, "the publication identity guard was not found exactly once"):
            return
        mutated = pristine.replace(self.STALE_OLD, "")
        patch = "".join(difflib.unified_diff(pristine.splitlines(True), mutated.splitlines(True),
                                             "a/session.odin", "b/session.odin"))
        (self.run / "stale-control.patch").write_text(patch, encoding="utf-8")
        facts = {"patch": str(self.run / "stale-control.patch"), "modes": {}}
        for mode in MODES:
            flags = mode_flags(mode)
            env = {"MEDIA_PLAYBACK_VECTORS": str(self.vectors),
                   "MEDIA_PLAYBACK_VECTORS_REPORT": str(self.run / f"stale-vectors-{mode}.txt")}

            def argv(tag):
                return [self.tools["odin"], "test", str(iso / PKG), *flags, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                        f"-out:{self.bins / f'stale-{tag}-{mode}'}"]

            source.write_text(pristine, encoding="utf-8")
            before = len(self.failures)
            code, baseline = self.run_step(f"stale-pristine-{mode}", argv("pristine"), env, cwd=iso)
            count = re.search(r"Finished ([1-9]\d*) tests .*All tests were successful", baseline)
            if not self.need(code == 0 and count and len(self.failures) == before,
                             name, f"{mode}: stale control requires a successful baseline"):
                return
            source.write_text(mutated, encoding="utf-8")
            code, text = self.run_step(f"stale-mutant-{mode}", argv("mutant"), env, expect=1, cwd=iso)
            clean = ANSI_RE.sub("", text)
            # Removing the guard breaks both direct delivery and queued replacement.
            failures = re.findall(r"^\s*- media_playback\.(\w+)\s+(.+)$", clean, re.M)
            expected = {"test_stale_publication_rejected", "test_stage_barriers_replace_and_pause"}
            caught = self.need(
                code == 1 and len(failures) == 2 and set(dict(failures)) == expected
                and "wrong request accepted at matching sequence" in dict(failures)["test_stale_publication_rejected"]
                and re.search(rf"Finished {count[1]} tests .*2 tests failed\.", clean) is not None,
                name, f"{mode}: expected exactly the identity and queued replacement failures, got {failures}")
            source.write_text(pristine, encoding="utf-8")
            code, restored = self.run_step(f"stale-restored-{mode}", argv("restored"), env, cwd=iso)
            caught &= self.need(code == 0 and len(self.failures) == before and
                                re.search(rf"Finished {count[1]} tests .*All tests were successful", restored) is not None,
                                name, f"{mode}: incomplete stale publication control")
            facts["modes"][mode] = {"predicted": sorted(expected), "caught": caught}
        self.facts["stale_control"] = facts

    # -- finish ----------------------------------------------------------------------------------------------

    def finish(self):
        status = "PASS" if not self.failures else "FAIL"
        manifest = {
            "status": status,
            "failures": self.failures,
            "run_directory": str(self.run),
            "full_log": str(self.gate_log),
            "seconds": round(time.time() - self.started, 1),
            "facts": self.facts,
            "steps": self.steps,
            "scope": "Lean proofs are universal over Nat with machine bounds; tests, vectors, Quint and replay sample the code.",
        }
        self.manifest_path.write_text(json.dumps(manifest, indent=2, default=str), encoding="utf-8")
        summary = (
            f"steps={len(self.steps)} failures={len(self.failures)} seed={SEED} "
            f"vector_rows={self.facts.get('vector_rows', 0)} theorems={self.facts.get('theorems_audited', 0)} "
            f"directed={len(getattr(self, 'directed', []))} random={len(getattr(self, 'randoms', []))}"
        )
        for f in self.failures:
            self.say(f"  - {f}")
        self.say(f"summary: {summary}")
        self.write_status(
            status,
            f"{summary}\nGATE COMPLETE status={status} exit={0 if status == 'PASS' else 1}",
        )
        # Remove only owned compiler scratch, and only after a pass; artifacts and logs stay.
        if status == "PASS" and self.scratch and self.scratch.parent == self.build_root and self.scratch.exists():
            shutil.rmtree(self.scratch, ignore_errors=True)
        return 0 if status == "PASS" else 1


def main():
    # Admit the placement before the gate allocates, logs or bootstraps anything.
    try:
        home = admit_placement(REPO, dict(os.environ))
    except PlacementError as err:
        print(f"media-playback gate refused: {err}", file=sys.stderr)
        return 1
    gate = Gate(home)
    try:
        if gate.environment():
            gate.static_audit()
            gate.lean()
            if gate.vectors is not None and gate.vectors.exists():
                gate.odin_test("parent", PKG, PARENT_TESTS)
                gate.odin_test("adapter", f"{PKG}/avfoundation", ADAPTER_TESTS)
            gate.dependencies()
            gate.entries()
            gate.paused_resume_control()
            gate.quint()
            if getattr(gate, "directed", None):
                gate.build_replay()
                gate.replays()
                gate.negative_control()
            if gate.vectors is not None and gate.vectors.exists():
                gate.stale_control()
    except Exception as err:  # an aborted gate never passes
        gate.fail("gate", f"unexpected {type(err).__name__}: {err}")
    return gate.finish()


if __name__ == "__main__":
    raise SystemExit(main())
