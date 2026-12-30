#!/usr/bin/env python3
"""Verification gate for embedded media in finite reading sessions.

Run from the repository root after building Raven:

    mise run build:port-raven
    mise exec -- python -B tests/reading_media/check.py

READING_MEDIA_EVIDENCE names the fresh output directory. Every stage writes
a distinct nonempty relative log (command, full output, final exit) inside
it. manifest.json is published only after every stage succeeds, with
complete=true, failures=[] and skipped=[]. A timeout, a missing completion
marker, an unavailable tool, or any unexpected exit fails the gate; no
skip or timeout can count as a pass. Evidence lives under Raven home. All
disposable scratch (staged mutant tree, Lean project, binaries, child TMPDIR)
lives in one private run.XXXXXXXX allocated by owned_scratch.make_run under
the checkout's build root from scripts/odin_paths.py (or a private TMPDIR
inside it). The gate releases that run on every exit path, including setup
failure; the checkout is never modified.
"""

import hashlib
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home

from odin_snapshot import snapshot_odin

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "reading_session"))
import owned_scratch

REPO = Path.cwd().resolve()
import check_modes  # noqa: E402
STAGES = ("lean", "consumer", "debug", *(("speed",) if check_modes.release() else ()),
          "native", "failures", "mutations")
BUILD_TIMEOUT = 600
RUN_TIMEOUT = 60  # bounded child per consumer run (design: e.g. 60 s)
LEAN_TIMEOUT = 600

ALLOWED_IMPORTS = {
    "base:intrinsics",
    "emaki:rich_editor",
    "emaki:rich",
    "emaki:rich_images",
    "emaki:rich_paint",
    "emaki:rich_layout",
    "emaki:typography",
}


class Gate:
    def __init__(self):
        self.failures = []
        self.last_problems = []
        self.evidence = self._fresh_evidence()
        self.logs = {}
        for name in STAGES:
            p = self.evidence / f"{name}.log"
            p.write_text(f"# reading-media stage: {name}\n", encoding="utf-8")
            self.logs[name] = p
        self.scratch = self._make_scratch()
        # From here the constructor owns the run: main has no Gate to clean
        # yet, so any setup failure (including KeyboardInterrupt/SystemExit)
        # releases it exactly once and re-raises the original exception.
        try:
            self.tmp = self.scratch / "tmp"
            self.tmp.mkdir(exist_ok=True)
            self.env = dict(os.environ)
            self.env["TMPDIR"] = str(self.tmp)
            self.env["TMP"] = str(self.tmp)
            self.env["TEMP"] = str(self.tmp)
            self.env["MTL_DEBUG_LAYER"] = "1"
        except BaseException:
            try:
                problem = self.cleanup()
            except BaseException as secondary:  # never mask the primary failure
                problem = f"cleanup raised {type(secondary).__name__}: {secondary}"
            if problem:
                print(f"FAIL cleanup after setup failure: {problem}", file=sys.stderr, flush=True)
            raise

    def _make_scratch(self):
        """Private run.XXXXXXXX under the checkout's configured build root,
        resolved by scripts/odin_paths.py. The gate owns it and removes it on
        every exit path (cleanup()); it never lands in the checkout, a bare
        /tmp or the evidence directory."""
        try:
            return owned_scratch.make_run(REPO)
        except ValueError as err:
            raise SystemExit(str(err))

    def cleanup(self):
        """Remove only this gate's run; returns an error string or None."""
        return owned_scratch.remove_run(self.scratch, owned_scratch.build_root(REPO))

    def _fresh_evidence(self):
        home = Path(subprocess.check_output(
            [str(raven_home.raven()), "home"], text=True).strip()).resolve(strict=True)
        env = os.environ.get("READING_MEDIA_EVIDENCE", "").strip()
        if not env:
            return Path(tempfile.mkdtemp(prefix="reading-media.", dir=home))
        path = Path(env).expanduser().resolve()
        if home not in path.parents or (path.exists() and any(path.iterdir())):
            raise SystemExit(f"READING_MEDIA_EVIDENCE must be fresh under Raven home: {path}")
        path.mkdir(parents=True, exist_ok=True)
        return path

    def say(self, text):
        print(text, flush=True)

    def fail(self, stage, message):
        self.failures.append(f"{stage}: {message}")
        self.say(f"FAIL {stage}: {message}")
        with open(self.logs[stage], "a", encoding="utf-8") as f:
            f.write(f"\nFAIL {stage}: {message}\n")

    def need(self, stage, cond, message):
        if not cond:
            self.fail(stage, message)
        return bool(cond)

    def evaluate(self, argv, code, text, expect=0, marker=None, forbid_marker=None):
        """Shared verdict logic for every stage and negative control.

        Returns a list of failure strings (empty means pass): timeouts and
        skip markers always fail, even with exit 0 and a completion marker
        present; exit must match `expect`; `marker` must appear and
        `forbid_marker` must not."""
        problems = []
        shown = " ".join(argv)[:160]
        if code == "timeout":
            problems.append(f"timeout: {shown}")
        if expect != "detect" and code != expect:
            problems.append(f"exit {code}, expected {expect}: {shown}")
        if re.search(r"\bSKIP\b", text or ""):
            problems.append(f"skip marker present: {shown}")
        if marker is not None and marker not in (text or ""):
            problems.append(f"missing completion marker {marker!r}: {shown}")
        if forbid_marker is not None and forbid_marker in (text or ""):
            problems.append(f"forbidden marker {forbid_marker!r} present: {shown}")
        return problems

    def run_step(self, stage, argv, cwd=None, env_extra=None, expect=0,
                 timeout=BUILD_TIMEOUT, marker=None, forbid_marker=None):
        """Run one foreground child; append argv/output/exit to the stage log.

        Returns (exit_code_or_'timeout'/'unstartable', output_text).
        Verdicts come from evaluate(): in real mode (expect is an int) every
        problem is recorded as a gate failure. In 'detect' mode the caller
        asserts a specific expected failure itself, so problems are exposed
        as self.last_problems instead of being recorded."""
        argv = [str(a) for a in argv]
        work = str(cwd or REPO)
        env = dict(self.env)
        env.update({k: str(v) for k, v in (env_extra or {}).items()})
        started = time.time()
        code = None
        out_text = ""
        with open(self.logs[stage], "a", encoding="utf-8") as log:
            log.write("$ " + " ".join(argv) + f"\n# cwd {work}\n")
            if env_extra:
                log.write(f"# env {env_extra}\n")
            log.flush()
            # Every child, including native session binaries, is a direct bounded
            # child: stdin closed, own process group, stdout and stderr captured.
            # Finite sessions are unattended, so nothing is launched or activated.
            try:
                proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                        stderr=subprocess.STDOUT, env=env,
                                        cwd=work, start_new_session=True, text=True)
            except OSError as err:
                log.write(f"\ncannot start: {err}\n")
                code = "unstartable"
                proc = None
            if proc is not None:
                try:
                    out_text, _ = proc.communicate(timeout=timeout)
                    code = proc.returncode
                except subprocess.TimeoutExpired:
                    log.write(f"\ntimeout after {timeout}s: killing process group\n")
                    log.flush()
                    try:
                        os.killpg(proc.pid, signal.SIGKILL)
                    except OSError:
                        pass
                    out_text, _ = proc.communicate()
                    code = "timeout"
                if isinstance(code, int) and code < 0:
                    log.write(f"\nkilled by signal {signal.Signals(-code).name}\n")
            log.write(out_text or "")
            if out_text and not out_text.endswith("\n"):
                log.write("\n")
            log.write(f"\nexit status: {code} ({round(time.time() - started, 2)}s)\n")
        text = out_text or ""
        problems = self.evaluate(argv, code, text, expect=expect, marker=marker,
                                 forbid_marker=forbid_marker)
        self.last_problems = problems
        if expect != "detect":
            for problem in problems:
                self.fail(stage, problem)
        passed = expect == "detect" or not problems
        # Console shows only stage, exit and the relative log reference; the
        # full argv, output and final status are in the stage log.
        self.say(f"{'ok' if passed else 'FAILED':6} {stage}: exit={code} log={self.logs[stage].name}")
        return code, text

    def scratch_gate(self, name):
        """A fresh Gate sharing this gate's runner/verdict/finish logic but
        its own evidence dir and failure list (negative controls)."""
        g = Gate.__new__(Gate)
        g.failures = []
        g.last_problems = []
        g.evidence = self.scratch / name
        g.evidence.mkdir(parents=True, exist_ok=True)
        g.logs = {}
        for stage in STAGES:
            p = g.evidence / f"{stage}.log"
            p.write_text(f"# reading-media stage: {stage}\n$ scratch-probe\nexit status: 0\n",
                         encoding="utf-8")
            g.logs[stage] = p
        g.scratch = self.scratch
        g.tmp = self.tmp
        g.env = dict(self.env)
        return g

    # -- stages ---------------------------------------------------------------

    def stage_lean(self):
        raven = raven_home.raven()
        if not self.need("lean", raven.is_file(), "raven binary missing; run mise run build:port-raven first"):
            return
        proj = self.scratch / "leanproj"
        proj.mkdir(parents=True, exist_ok=True)
        tests = proj / "tests"
        tests.unlink(missing_ok=True)
        tests.symlink_to(REPO / "tests", target_is_directory=True)
        # RAVEN_BUILD_ROOT: the isolated project's Raven output lives in the
        # owned scratch (removed with it); the checkout's Raven home is untouched.
        env = {"RAVEN_LEAN_SRC": str(REPO), "RAVEN_LEAN_OLEAN": str(self.scratch / "lean-olean"),
               **owned_scratch.raven_env(self.scratch)}
        for rel in ("tests/reading_session/Session.lean", "tests/reading_media/Provider.lean"):
            formal_part.proved(rel)
            code, text = self.run_step("lean", [str(raven), "lean", "audit", rel],
                                       cwd=str(proj), env_extra=env, timeout=LEAN_TIMEOUT)
            if code == 0:
                self.need("lean", "only propext/Classical.choice/Quot.sound" in text,
                          f"axiom audit line missing for {rel}")
                problem = owned_scratch.link_problem(proj, self.scratch)
                with open(self.logs["lean"], "a", encoding="utf-8") as f:
                    f.write(f"# disposable Raven output placement: {problem or 'under owned scratch'}\n")
                self.need("lean", problem is None, problem or "")

    def audit_imports(self):
        stage = "consumer"
        src = REPO / "tests" / "reading_media" / "consumer" / "main.odin"
        text = src.read_text(encoding="utf-8")
        imports = re.findall(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', text, re.M)
        with open(self.logs[stage], "a", encoding="utf-8") as f:
            f.write(f"# consumer imports: {imports}\n")
        for imp in imports:
            ok = imp in ALLOWED_IMPORTS or imp.startswith("core:") or imp.startswith("base:")
            self.need(stage, ok, f"forbidden consumer import {imp!r}")
            self.need(stage, "vendor" not in imp and "fixture" not in imp and "test" not in imp.lower(),
                      f"consumer import looks internal/vendor/test: {imp!r}")
        self.need(stage, "type_proc_parameter_type(rp.Media_Proc, 1)" in text,
                  "consumer must derive encoder type via type_proc_parameter_type(rp.Media_Proc, 1)")
        self.need(stage, "run_reading_session" in text and "reading_handler" in text, "consumer entry missing")

    def build_consumer(self, stage, out_name, collection_root, mode_flags):
        out = self.scratch / "bin" / out_name
        out.parent.mkdir(parents=True, exist_ok=True)
        argv = ["mise", "exec", "--", "odin", "build", "tests/reading_media/consumer",
                f"-collection:emaki={collection_root}", "-vet"] + mode_flags + [f"-out:{out}"]
        code, _ = self.run_step(stage, argv, timeout=BUILD_TIMEOUT)
        return out if code == 0 else None

    def stage_consumer(self):
        self.audit_imports()
        self.debug_bin = self.build_consumer("consumer", "consumer-debug", "odin", ["-o:none", "-debug"])
        if check_modes.release():
            self.speed_bin = self.build_consumer("consumer", "consumer-speed", "odin", ["-o:speed"])

    def run_modes(self, stage, binary, modes):
        if binary is None:
            self.fail(stage, "consumer binary missing (build failed)")
            return
        for mode in modes:
            self.run_step(stage, [str(binary), mode], timeout=RUN_TIMEOUT,
                          marker=f"READING_MEDIA_OK mode={mode}")

    def stage_debug(self):
        self.run_modes("debug", getattr(self, "debug_bin", None),
                       ("resize", "happy", "steady", "nilprovider", "observer"))

    def stage_speed(self):
        self.run_modes("speed", getattr(self, "speed_bin", None),  # check-modes: stage runs only in release
                       ("resize", "happy", "steady", "nilprovider", "observer"))

    def stage_native(self):
        # Explicit bounded real-window run on macOS with Metal validation.
        self.need("native", platform.system() == "Darwin", "native stage requires macOS")
        binary = getattr(self, "debug_bin", None)
        if binary is None:
            self.fail("native", "consumer binary missing (build failed)")
            return
        code, text = self.run_step("native", [str(binary), "happy"], timeout=RUN_TIMEOUT,
                                   env_extra={"MTL_DEBUG_LAYER": "1"},
                                   marker="READING_MEDIA_OK mode=happy")
        if code == 0:
            self.need("native", "Metal API Validation" in text,
                      "Metal validation banner missing (MTL_DEBUG_LAYER=1)")

    def stage_failures(self):
        binary = getattr(self, "debug_bin", None)
        if binary is None:
            self.fail("failures", "consumer binary missing (build failed)")
            return
        for item in (binary, self.speed_bin) if check_modes.release() else (binary,):
            if item is None:
                self.fail("failures", "missing resize control binary")
                continue
            code, text = self.run_step("failures", [str(item), "resize-wrong"],
                                       timeout=RUN_TIMEOUT, expect="detect")
            expected = ("FAIL resize slot ev=Rect_S{x = 32, y = 32, width = 564, height = 900} "
                        "exp=Rect_S{x = 32, y = 32, width = 756, height = 900}")
            self.need("failures", code == 1 and text.splitlines() == [
                expected, "READING_MEDIA_FAIL mode=resize-wrong failures=1"],
                "wrong intermediate resize geometry was not detected precisely")
            self.run_modes("failures", item, ("resize",))
        # Forced draw failures: consumer asserts the exact Paint results.
        self.run_modes("failures", binary, ("fail-first", "fail-second"))
        # Ownership of the scratch run during Gate setup and the log/console
        # contract: a required zero-exit step in its own process rooted at
        # this suite's directory (so `check` is this suite's module). Run
        # before, and outside, the expected-failure controls below.
        self.run_step("failures",
                      [sys.executable, "-B", "-m", "unittest", "discover", "-v",
                       "-s", str(Path(__file__).resolve().parent), "-p", "test_ownership.py"],
                      timeout=300, marker="OK",
                      env_extra={"READING_MEDIA_EVIDENCE": ""})
        # Negative controls: route a skip-marker child (exit 0, completion
        # marker present) and a timed-out child through a scratch gate's real
        # verdict logic, then prove its finish() fails and withholds
        # manifest.json. Neither child uses expect='detect'.
        neg = self.scratch_gate("negcontrol")
        neg.run_step("failures",
                     [sys.executable, "-c",
                      "print('SKIP'); print('READING_MEDIA_OK mode=neg')"],
                     timeout=30, marker="READING_MEDIA_OK mode=neg")
        neg.run_step("failures",
                     [sys.executable, "-c", "import time; time.sleep(30)"],
                     timeout=2, marker="READING_MEDIA_OK mode=neg")
        neg_code = neg.finish()
        withheld = not (neg.evidence / "manifest.json").exists()
        with open(self.logs["failures"], "a", encoding="utf-8") as f:
            f.write(f"# negative controls scratch failures={neg.failures}\n")
            f.write(f"# negative controls finish exit={neg_code} manifest_withheld={withheld}\n")
        self.need("failures",
                  neg_code == 1 and len(neg.failures) >= 2 and withheld,
                  "skip/timeout negative controls did not fail the scratch gate verdict or withhold manifest.json")

    def stage_mutations(self):
        stage = "mutations"
        staged = self.scratch / "staged"
        if staged.exists():
            shutil.rmtree(staged)
        snapshot_odin(REPO, staged)
        collection = str(staged / "odin")
        target = staged / "odin" / "rich_editor" / "reading_session.odin"
        original = target.read_bytes()
        orig_hash = hashlib.sha256(original).hexdigest()
        with open(self.logs[stage], "a", encoding="utf-8") as f:
            f.write(f"# staged tree (owned scratch) original sha256={orig_hash}\n")
        # Clean baseline against the staged tree.
        clean_bin = self.build_consumer(stage, "consumer-staged-clean", collection, ["-o:none", "-debug"])
        if clean_bin is not None:
            self.run_step(stage, [str(clean_bin), "happy"], timeout=RUN_TIMEOUT,
                          marker="READING_MEDIA_OK mode=happy")
        # Remove exactly the Client media assignment once.
        text = original.decode("utf-8")
        needle = MEDIA_ANCHOR
        self.need(stage, text.count(needle) == 1, f"mutant needle count={text.count(needle)}, expected 1")
        if text.count(needle) != 1:
            return
        mutant = text.replace(needle, "{user = user, viewport = reading_viewport}")
        target.write_text(mutant, encoding="utf-8")
        with open(self.logs[stage], "a", encoding="utf-8") as f:
            f.write("# mutant: removed Client media assignment in staged reading_session.odin\n")
        mutant_bin = self.build_consumer(stage, "consumer-staged-mutant", collection, ["-o:none", "-debug"])
        if mutant_bin is not None:
            code, out = self.run_step(stage, [str(mutant_bin), "happy"], timeout=RUN_TIMEOUT, expect="detect")
            ok = (code == 1 and "READING_MEDIA_OK" not in out
                  and "READING_MEDIA_PROVIDER_DROPPED no first provider draw before replacement uploads=0" in out.splitlines()
                  and re.search(r"^happy result status=Success err=None ok=true safe=true actions=1 presentations=2 .* draws=0 uploads=0 handler=1 ", out, re.M)
                  and re.search(r"^READING_MEDIA_FAIL mode=happy failures=[1-9][0-9]*$", out, re.M))
            ok = bool(ok)
            with open(self.logs[stage], "a", encoding="utf-8") as f:
                f.write(f"# mutant specific-failure detected={ok} exit={code}\n")
            self.need(stage, ok, "mutant did not fail specifically with READING_MEDIA_PROVIDER_DROPPED")
        # Restore exact bytes and verify against both staged original and checkout.
        target.write_bytes(original)
        restored_hash = hashlib.sha256(target.read_bytes()).hexdigest()
        repo_hash = hashlib.sha256((REPO / "odin" / "rich_editor" / "reading_session.odin").read_bytes()).hexdigest()
        self.need(stage, restored_hash == orig_hash, "staged file not restored byte-exactly")
        self.need(stage, repo_hash == orig_hash, "checkout reading_session.odin changed by staging")
        restored_bin = self.build_consumer(stage, "consumer-staged-restored", collection, ["-o:none", "-debug"])
        if restored_bin is not None:
            self.run_step(stage, [str(restored_bin), "happy"], timeout=RUN_TIMEOUT,
                          marker="READING_MEDIA_OK mode=happy")

    def finish(self, enabled=True):
        required = STAGES if enabled else [name for name in STAGES if name != "mutations"]
        # Every stage log must be a distinct nonempty regular file ending in
        # a complete exit-status line.
        seen = set()
        for name in required:
            p = self.logs[name]
            ok = p.is_file() and p.stat().st_size > 0 and str(p) not in seen
            seen.add(str(p))
            if ok:
                lines = p.read_text(encoding="utf-8", errors="replace").splitlines()
                last_cmd = max((i for i, l in enumerate(lines) if l.startswith("$ ")), default=-1)
                last_exit = max((i for i, l in enumerate(lines) if l.startswith("exit status:")), default=-1)
                ok = last_cmd >= 0 and last_exit > last_cmd
            self.need(name, ok, f"stage log incomplete or not distinct: {p}")
        if self.failures:
            self.say(f"GATE FAIL evidence={self.evidence.name}")
            self.say(f"  logs: {', '.join(n + '.log' for n in STAGES)}")
            for f in self.failures:
                self.say(f"  {f}")
            return 1
        manifest = {
            "complete": True,
            "failures": [],
            "skipped": [] if enabled else ["mutations"],
            "stages": {name: f"{name}.log" for name in required},
        }
        (self.evidence / "manifest.json").write_text(
            json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        self.say(f"GATE PASS evidence={self.evidence.name} manifest=manifest.json")
        return 0


MEDIA_ANCHOR = "{user = user, viewport = reading_viewport, media = media}"


def main():
    enabled = fault_controls.wanted("verify:reading-media", [
        ("drop-media", "odin/rich_editor/reading_session.odin", MEDIA_ANCHOR),
    ])
    if platform.system() != "Darwin":
        print("reading-media gate requires macOS (Metal windows)", file=sys.stderr)
        return 1
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        gate = Gate()
    except SystemExit as err:
        if not isinstance(err.code, str):
            raise  # interrupt/termination exit status passes through unchanged
        print(err.code, file=sys.stderr)
        return 1
    cleanup_error = None
    try:
        print(f"evidence: {gate.evidence.name}", flush=True)
        for stage in (gate.stage_lean, gate.stage_consumer, gate.stage_debug,
                      *((gate.stage_speed,) if check_modes.release() else ()), gate.stage_native, gate.stage_failures,
                      *((gate.stage_mutations,) if enabled else ())):
            try:
                stage()
            except Exception as exc:  # a crashed stage is a failed stage
                gate.fail(stage.__name__.removeprefix("stage_"), f"stage crashed: {exc!r}")
    finally:
        # Self-owned cleanup on every exit path; only this run is removed.
        cleanup_error = gate.cleanup()
        print("scratch: removed" if not cleanup_error else f"FAIL cleanup: {cleanup_error}", flush=True)
    if cleanup_error:
        print("manifest withheld: scratch cleanup failed", file=sys.stderr)
        return 1
    return gate.finish(enabled)


if __name__ == "__main__":
    sys.exit(main())
