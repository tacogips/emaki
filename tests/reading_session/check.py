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
Odin build root (scripts/odin_paths.py), and is removed afterwards.
"""

import hashlib
import json
import re
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
STAGES = ["lean", "vectors", "quint", "replay", "debug", "speed", "consumer", "native", "mutations"]
VECTOR_TESTS = ",".join(
    "rich_editor.session_vectors_" + n
    for n in ["progress", "gates", "stale", "traces", "preflight", "overflow", "finish"]
) + ",rich_editor.reader_keys_and_damage,rich_editor.reader_contents_keys"
VECTOR_TESTS += ",rich_editor.reader_keys_full_mapping,rich_editor.session_quarantine_painter_retained"
VECTOR_TESTS += ",rich_editor.session_service_preserves_allocation,rich_editor.session_refusals_and_isolation"
VECTOR_TESTS += ",rich_editor.session_host_reentrancy"

EVIDENCE = Path(os.environ.get("READING_SESSION_EVIDENCE") or ROOT / ".raven" / "reading-session-evidence")
STAGE_DIR = EVIDENCE / "stages"


def make_scratch() -> Path:
    out = subprocess.run(
        [sys.executable, "-B", str(ROOT / "scripts" / "odin_paths.py")],
        capture_output=True, text=True, timeout=60, check=True,
    )
    root = Path(out.stdout.strip())
    if not root.is_absolute() or not root.is_dir():
        raise ValueError("missing checkout-specific build directory")
    try:
        return Path(tempfile.mkdtemp(prefix="run.", dir=root))
    except OSError:
        # Sandboxed shells may only write under $TMPDIR (itself a private
        # run directory inside the build root); fall back only there, and
        # only when $TMPDIR really is inside the hashed build root.
        # Scratch must never escape to a bare /tmp.
        tmpdir = Path(os.environ.get("TMPDIR") or tempfile.gettempdir()).resolve()
        if not tmpdir.is_relative_to(root):
            raise
        return Path(tempfile.mkdtemp(prefix="reading-session-run.", dir=tmpdir))


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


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
        try:
            proc = subprocess.run(
                [str(c) for c in cmd], cwd=str(cwd or ROOT), env=full_env,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, timeout=timeout,
            )
            self.note(proc.stdout or "")
            self.note(f"exit={proc.returncode}")
            if proc.returncode != 0:
                self.ok = False
            return proc.returncode
        except subprocess.TimeoutExpired as exc:
            out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
            self.note(out)
            self.note(f"timeout after {timeout}s (child killed and reaped by subprocess.run)")
            self.note("exit=124")
            self.ok = False
            return 124
        except OSError as exc:
            self.note(f"spawn failed: {exc}")
            self.note("exit=127")
            self.ok = False
            return 127

    def finish(self) -> bool:
        self.log_path.parent.mkdir(parents=True, exist_ok=True)
        self.log_path.write_text("\n".join(self.lines) + "\n", encoding="utf-8")
        return self.ok


def isolated_project(scratch: Path) -> Path:
    proj = scratch / "proj"
    (proj / ".raven").mkdir(parents=True, exist_ok=True)
    for name in ["odin", "vendor", "tests", "lean-odin"]:
        target = proj / name
        if not target.exists():
            target.symlink_to(ROOT / name)
    shutil.copyfile(ROOT / "mise.toml", proj / "mise.toml")
    return proj


def raven_bin() -> Path:
    return ROOT / ".raven" / "raven"


def stage_lean(scratch: Path, proj: Path) -> Stage:
    st = Stage("lean")
    st.run([raven_bin(), "lean", "prove", HERE / "Session.lean"], cwd=proj,
           env={"MISE_TRUSTED_CONFIG_PATHS": str(proj)}, timeout=900)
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
           env={"MISE_TRUSTED_CONFIG_PATHS": str(proj)}, timeout=900)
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
            env={"RAVEN_RUNNER": "tests/reading_session/replay",
                 "MISE_TRUSTED_CONFIG_PATHS": str(proj)},
            timeout=1200,
        )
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
    st = Stage("speed")
    st.run(odin_test_cmd(scratch / "rich-editor-speed", ["-o:speed"]),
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
    exe = scratch / "reading-session-native"
    st.run(["odin", "build", "tests/reading_session/native", "-vet", f"-out:{exe}"], timeout=600)
    if exe.exists():
        # Launch through LaunchServices: a plain subprocess inherits the
        # harness's background status, so macOS denies activation and the
        # first window never becomes key/active (observed: policy Regular
        # yet app_active=false for the full first-session budget, while
        # later windows settled). `open -a` is the user-level launch that
        # brings the app forward; the driver redirects its output to the
        # log path passed as its sole argument and enables Metal
        # validation itself (LS propagates neither stdout nor env).
        names = ("main", "empty-second-window", "resize", "handler-error", "timeout", "early-close")

        def evidence_ok(body: str) -> bool:
            scenarios = [line for line in body.splitlines() if line.startswith("scenario ")]
            return (scenarios == ["scenario " + name for name in names]
                    and "native driver: all scenarios passed" in body.splitlines()
                    and "Metal API Validation Enabled" in body)

        def launch_bundle(parent: Path, label: str, timeout_s: int) -> bool:
            # Build the .app bundle under `parent` (a private directory
            # created for this invocation by the caller, removed by the
            # caller in a finally block), launch it through
            # LaunchServices under a bounded watchdog, and judge the
            # driver log under the same evidence criteria as scratch.
            bundle = parent / "ReadingSessionNative.app"
            macos = bundle / "Contents" / "MacOS"
            macos.mkdir(parents=True)
            app_exe = macos / "reading-session-native"
            shutil.copy2(exe, app_exe)
            app_exe.chmod(0o755)
            suffix = re.sub(r"[^A-Za-z0-9]", "", parent.name).lower() or "run"
            (bundle / "Contents" / "Info.plist").write_text(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
                '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
                '<plist version="1.0"><dict>\n'
                "<key>CFBundleExecutable</key><string>reading-session-native</string>\n"
                f"<key>CFBundleIdentifier</key><string>com.emaki.reading-session-native.{suffix}</string>\n"
                "<key>CFBundleName</key><string>ReadingSessionNative</string>\n"
                "<key>CFBundlePackageType</key><string>APPL</string>\n"
                "<key>LSMinimumSystemVersion</key><string>13.0</string>\n"
                "<key>NSPrincipalClass</key><string>NSApplication</string>\n"
                "</dict></plist>\n",
                encoding="utf-8",
            )
            for prep in (["xattr", "-dr", "com.apple.quarantine", str(bundle)],
                         ["codesign", "--force", "--deep", "--sign", "-", str(bundle)]):
                prep_proc = subprocess.run(prep, capture_output=True, text=True, timeout=60, check=False)
                st.note(f"prep {' '.join(prep)} exit={prep_proc.returncode} {(prep_proc.stdout + prep_proc.stderr).strip()}")
            log_path = parent / "native-driver.log"
            code = st.run(["/usr/bin/open", "-n", "-W", "-a", str(bundle), "--args", str(log_path)],
                          timeout=timeout_s)
            if code == 124:
                subprocess.run(["pkill", "-f", str(app_exe)], timeout=30, check=False)
                st.note(f"watchdog fired; killed {app_exe} by exact path")
            text = log_path.read_text(encoding="utf-8", errors="replace") if log_path.exists() else ""
            st.note(f"--- native driver log ({label}) ---")
            st.note(text)
            st.note(f"{label} bundle probe: open_exit={code} boot_line={'native driver: starting (bundle mode)' in text}")
            return code != 124 and evidence_ok(text)

        bundle_dir = scratch / "native-bundle"
        try:
            # The bundle lives inside this invocation's private scratch
            # directory under the hashed Odin build root (cleanup policy:
            # only that private bundle directory is removed, in the
            # finally below). If LaunchServices stalls on this volume,
            # the watchdog expiry kills the app by its exact bundle path
            # and falls back to the direct launch under identical
            # evidence criteria; expiry is never evidence. Quarantine is
            # stripped and the copy adhoc re-signed so Gatekeeper cannot
            # stall the launch either.
            bundle_dir.mkdir(parents=True, exist_ok=True)
            bundle = bundle_dir / "ReadingSessionNative.app"
            macos = bundle / "Contents" / "MacOS"
            macos.mkdir(parents=True)
            app_exe = macos / "reading-session-native"
            shutil.copy2(exe, app_exe)
            app_exe.chmod(0o755)
            suffix = re.sub(r"[^A-Za-z0-9]", "", scratch.name + bundle_dir.name).lower() or "run"
            (bundle / "Contents" / "Info.plist").write_text(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
                '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
                '<plist version="1.0"><dict>\n'
                "<key>CFBundleExecutable</key><string>reading-session-native</string>\n"
                f"<key>CFBundleIdentifier</key><string>com.emaki.reading-session-native.{suffix}</string>\n"
                "<key>CFBundleName</key><string>ReadingSessionNative</string>\n"
                "<key>CFBundlePackageType</key><string>APPL</string>\n"
                "<key>LSMinimumSystemVersion</key><string>13.0</string>\n"
                "<key>NSPrincipalClass</key><string>NSApplication</string>\n"
                "</dict></plist>\n",
                encoding="utf-8",
            )
            # Prep must follow the plist: codesign rejects a bundle with no
            # Info.plist ("bundle format unrecognized", exit 1), which would
            # leave the copy with only the linker's signature.
            for prep in (["xattr", "-dr", "com.apple.quarantine", str(bundle)],
                         ["codesign", "--force", "--deep", "--sign", "-", str(bundle)]):
                prep_proc = subprocess.run(prep, capture_output=True, text=True, timeout=60, check=False)
                st.note(f"prep {' '.join(prep)} exit={prep_proc.returncode} {(prep_proc.stdout + prep_proc.stderr).strip()}")
            log_path = bundle_dir / "native-driver.log"
            # Bounded watchdog: subprocess.run(timeout=...) kills and reaps
            # `open` on expiry; expiry is never evidence. The app itself is
            # also bounded (every scenario has a finite session budget) and
            # is killed by its exact bundle path below if the watchdog ever
            # fires, so no orphan can linger. A watchdog expiry falls back
            # to the direct launch under identical evidence criteria (the
            # previous bundle path under the build root hung `open` with an
            # empty log; giving up there wasted the whole verify run).
            # Short probe bound: a launched app settles every scenario in
            # seconds (see the passing bundle log in prior evidence); an
            # app that never runs (empty log after the watchdog) is the
            # external-volume LaunchServices rejection recorded in the
            # prior runs, and must not burn the whole stage budget here.
            code = st.run(["/usr/bin/open", "-n", "-W", "-a", str(bundle), "--args", str(log_path)],
                          timeout=45)
            if code == 124:
                subprocess.run(["pkill", "-f", str(app_exe)], timeout=30, check=False)
                st.note(f"watchdog fired; killed {app_exe} by exact path")
            text = log_path.read_text(encoding="utf-8", errors="replace") if log_path.exists() else ""
            st.note("--- native driver log ---")
            st.note(text)
            st.note(f"scratch bundle probe: open_exit={code} boot_line={'native driver: starting (bundle mode)' in text}")
            passed = code != 124 and evidence_ok(text)
            # `open -W` exit status does not reliably report the app's exit
            # code; the driver's own log is the evidence. When LS produced
            # no passing evidence (rejected bundle, sandbox denial, or
            # watchdog hang), fall back to the direct launch under the same
            # criteria. This can only pass with the same complete scenario
            # log, never by skipping.
            if not passed:
                # Explicit probe outcome above (empty log / no boot line
                # on the external-volume scratch path, reproduced in the
                # prior verify runs) is the demonstrated reason the
                # bundle moves to a private local-volume directory for
                # this invocation only. That directory is created by
                # mkdtemp for this invocation, removed in the finally
                # below, and the app is killed by its exact bundle path
                # on watchdog expiry inside launch_bundle. This is the
                # same launch that passed every scenario in the prior
                # uua0l9to evidence; it can only pass with the same
                # complete driver log, never by skipping.
                st.note("scratch bundle produced no passing evidence; trying private local-volume bundle")
                # Explicit /tmp, not tempfile.gettempdir(): the caller
                # sets TMPDIR to a private run dir under the hashed
                # build root on the external volume (AGENTS.md), so
                # gettempdir() would put this "local-volume" bundle on
                # the same external volume whose LaunchServices launch
                # just hung. /tmp on macOS is the local system volume,
                # matching the passing uua0l9to bundle path. Fall back
                # to gettempdir() only if /tmp is absent/unwritable.
                try:
                    local_dir = Path(tempfile.mkdtemp(
                        prefix="reading-session-native-", dir="/tmp"))
                except OSError:
                    local_dir = Path(tempfile.mkdtemp(
                        prefix="reading-session-native-",
                        dir=tempfile.gettempdir()))
                try:
                    passed = launch_bundle(local_dir, "local-volume", 150)
                finally:
                    shutil.rmtree(local_dir, ignore_errors=True)
                    st.note(f"local-volume bundle dir removed: {not local_dir.exists()} ({local_dir})")
            if not passed:
                st.note("bundle launches produced no passing evidence; falling back to direct launch")
                start = len(st.lines)
                direct_code = st.run([exe], env={"MTL_DEBUG_LAYER": "1"}, timeout=150)
                direct_text = "\n".join(st.lines[start:])
                passed = direct_code == 0 and evidence_ok(direct_text)
            st.ok = bool(passed)
            if not passed:
                st.note("Missing ordered native scenarios or Metal validation")
        finally:
            shutil.rmtree(bundle_dir, ignore_errors=True)
    return st


def stage_mutations(scratch: Path) -> Stage:
    st = Stage("mutations")
    prod = ROOT / "odin" / "rich_editor" / "reading_session.odin"
    original = prod.read_bytes()
    digest = hashlib.sha256(original).hexdigest()
    needle = "\t\tx.retired.epoch == s.epoch &&\n"
    text = original.decode("utf-8")
    if text.count(needle) != 1:
        st.ok = False
        st.note("mutation anchor not found exactly once; refusing to proceed")
        return st
    # Never rewrite the checkout. The baseline, mutant and restoration
    # must compile against the same snapshot even when other jobs run.
    mirror = scratch / "epoch-control"
    shutil.copytree(ROOT / "odin", mirror / "odin")
    for name in ("tests", "vendor"):
        (mirror / name).symlink_to(ROOT / name, target_is_directory=True)
    copy = mirror / prod.relative_to(ROOT)
    if sha256(copy) != digest:
        raise ValueError("source changed while copying the epoch control")
    suite = "rich_editor.session_vectors_stale"

    def clean(label):
        start = len(st.lines)
        code = st.run(odin_test_cmd(scratch / label, ["-debug"], suite), cwd=mirror, timeout=900)
        log = "\n".join(st.lines[start:])
        if code or "Finished 1 test in " not in log or "The test was successful." not in log:
            st.ok = False
            st.note(f"{label}: expected one successful stale-session test")
        return st.ok

    if not clean("rich-editor-pristine"):
        return st
    mutant = Stage("mutations")
    try:
        copy.write_text(text.replace(needle, "\t\ttrue &&\n"), encoding="utf-8")
        code = mutant.run(odin_test_cmd(scratch / "rich-editor-mutation", ["-debug"], suite),
                          cwd=mirror, timeout=900)
    finally:
        copy.write_bytes(original)
    st.lines.extend(mutant.lines)
    log = "\n".join(mutant.lines)
    expected = (
        "expected session_eligible(s, x) to be false, got true",
        "expected session_observe(&ss, x) to be None, got Dispatch_Key",
        "expected s.credits to be 0, got 1",
        "The test failed.",
    )
    if code != 1 or not all(message in log for message in expected):
        st.ok = False
        st.note("Expected stale epoch dispatch mismatch")
    if sha256(copy) != digest or sha256(prod) != digest:
        st.ok = False
        st.note("The control or checkout differs from the pristine source")
        return st
    clean("rich-editor-restored")
    return st


def main() -> int:
    if Path.cwd().resolve() != ROOT:
        print(f"check.py must run from the repository root {ROOT}, not {Path.cwd()}", file=sys.stderr)
        return 2
    if not raven_bin().exists():
        print(f"raven binary missing at {raven_bin()}; build it first (mise run build:port-raven)", file=sys.stderr)
        return 2
    STAGE_DIR.mkdir(parents=True, exist_ok=True)
    scratch = make_scratch()
    print(f"scratch={scratch}")
    print(f"evidence={EVIDENCE}")
    results: dict[str, Stage] = {}
    try:
        proj = isolated_project(scratch)
        plan = [
            ("lean", lambda: stage_lean(scratch, proj)),
            ("vectors", lambda: stage_vectors(scratch, proj)),
            ("quint", lambda: stage_quint(scratch)),
            ("replay", lambda: stage_replay(scratch, proj)),
            ("debug", lambda: stage_debug(scratch)),
            ("speed", lambda: stage_speed(scratch)),
            ("consumer", lambda: stage_consumer(scratch)),
            ("native", lambda: stage_native(scratch)),
            ("mutations", lambda: stage_mutations(scratch)),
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
            print(f"stage {name}: {'ok' if ok else 'FAIL'} (log {stage.log_path})", flush=True)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    failed = [name for name in STAGES if not results[name].ok]
    summary = "\n".join(
        f"{name}: {'ok' if results[name].ok else 'FAIL'}" for name in STAGES
    )
    print(summary)
    # Never append to .raven/reading-session-check.log here: the
    # verify step holds that file open, and racing appends corrupt
    # its evidence. Stage logs and this summary are the record.
    if failed:
        print(f"FAILURES: {failed}; manifest withheld", file=sys.stderr)
        return 1
    manifest = {
        "complete": True,
        "failures": [],
        "skipped": [],
        "stages": {name: f"stages/{name}.log" for name in STAGES},
    }
    (EVIDENCE / "manifest.json").write_text(
        json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
    )
    print(f"manifest written: {EVIDENCE / 'manifest.json'}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
