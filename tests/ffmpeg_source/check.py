"""Verification gate for the opt-in odin/ffmpeg_source package.

Run from the repository root:

    mise run --jobs 1 verify:ffmpeg-source

ffmpeg and ffprobe are found on the operator PATH here, in the coordinator, and
passed to the provider as absolute paths. Odin, Quint and Lean come from mise and
must report the versions pinned in mise.toml. Nothing is written until Raven confirms
the configured output directory. A missing tool, codec, test or artifact fails the
gate. Binaries, vectors, traces and logs stay in one Raven run directory.
Fixtures, isolated source copies and a private HOME live in a temporary run that
this script removes. A failed removal fails the gate.

Scope: the Lean theorems cover the rate arithmetic only. Tests, vectors, Quint
and replay sample the production code on this host.
"""

import hashlib
import importlib.util
import json
import mmap
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home
import check_jobs  # noqa: E402
import check_modes  # noqa: E402
import lean_tools  # noqa: E402
from mise_versions import quint_version, tool_versions  # noqa: E402

REPO = Path.cwd().resolve()
PKG = "odin/ffmpeg_source"
SPAWN_ATTRS = "vendor/gekko/spawn_attrs"  # the only Gekko package the provider imports
PARENT = "odin/media_playback"
HERE = "tests/ffmpeg_source"
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
SEED = "69374795"
MODES = check_modes.modes()
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
THEOREMS = {"rate_zero", "rate_nonzero", "rate_lower", "rate_upper", "rate_threshold"}
DIRECTED = ("eofTest", "truncatedTest", "decodeTest", "truncatedBeatsFailureTest",
            "cancelTest", "closeEarlyTest", "emptySeekTest")
RANDOM_TRACES = 100
TESTS = """test_probe_duration test_probe_rate test_probe_dimensions test_probe_structure
test_read_precedence test_frame_cap test_paths_rejected test_child_probe_and_argv test_probe_limits
test_child_frames test_child_short_and_failed test_child_fragmented_and_flood test_child_timeouts
test_cancel_before_and_between test_cancel_blocked_read test_cancel_blocked_probe
test_close_blocked_producer test_frame_limit test_allocation_failures test_missing_tools
test_session_retirement test_cfr_seek test_vfr_gap_suffix test_vfr_off_grid test_resume_rate_three
test_audio_tail test_real_rejections test_path_metadata test_spawn_attributes
test_find_tools test_seek_plan test_rotation_probe test_common_argv test_memory_limit""".split()
PLACEMENT_TESTS = """test_admits_alias_and_pinned_tools test_looks_through_mise_shims test_refuses_forged_placement
test_refuses_drift_under_private_home test_refuses_wrong_versions test_refuses_unresolved_tools
test_refuses_bad_evaluator test_failed_stage_removes_scratch test_cleanup_failure_fails_gate
test_child_limits_share_the_floor""".split()
# The release constant inside the installed Quint names its evaluator cache.
EVALUATOR_RELEASE = re.compile(rb"""QUINT_EVALUATOR_VERSION\s*=\s*["'](v\d+\.\d+\.\d+)["']""")
CONSUMER_PASSES = ("source", "buffer", "video element", "session_init", "bind", "probe", "play",
                   "playback ends", "natural end", "acquire", "final frame", "join thread",
                   "join_destroy", "every child reaped", "every pipe closed", "interrupts balanced",
                   "no child remains")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
# Odin words the summary of a one test run differently from a longer run.
ONE_TEST_PASSED = re.compile(r"^Finished 1 test in .*The test was successful\.", re.M)


def load_placement():
    """Share the media_playback gate's placement admission and sterile environment."""
    path = REPO / PARENT / "check.py"
    spec = importlib.util.spec_from_file_location("media_playback_check", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


placement = load_placement()


class Failed(Exception):
    pass


REFUSALS = (Failed, placement.PlacementError, OSError, subprocess.SubprocessError)


def need(condition, message):
    if not condition:
        raise Failed(message)


def flags(mode):
    return ["-vet", "-debug", "-o:none"] if mode == "none" else ["-vet", "-o:speed"]  # check-modes: flags of a mode chosen by the helper


def capture(argv, env):
    proc = subprocess.run([str(a) for a in argv], capture_output=True, text=True, env=env, cwd=REPO,
                          check=False, timeout=check_jobs.TIMEOUT)
    need(proc.returncode == 0, f"{argv} exited {proc.returncode}: {proc.stderr.strip()}")
    return proc.stdout.strip()


def executable(path):
    return path.is_file() and os.access(path, os.X_OK)


def admit(env):
    """Return the canonical Raven output directory without writing."""
    try:
        raven_home.raven(REPO)
    except ValueError as error:
        raise Failed(f"expected executable bin/raven: {error}") from error
    return placement.admit_placement(REPO, env)


def real_program(name, mise, env):
    """Return the first program on PATH, looking through mise shims.

    A shim is a link to mise itself. It reads the user's trust settings, so it refuses to run
    under the private HOME of this gate. Ask mise for the program behind it, or go on along PATH
    when mise manages none here.
    """
    for folder in env.get("PATH", "").split(os.pathsep):
        found = Path(os.path.abspath(folder or ".")) / name
        if not executable(found):
            continue
        if not os.path.samefile(found, mise):
            return str(found)
        proc = subprocess.run([mise, "which", name], cwd=REPO, env=env, capture_output=True, text=True,
                              check=False, timeout=check_jobs.TIMEOUT)
        path = proc.stdout.strip()
        if proc.returncode == 0 and os.path.isabs(path) and executable(Path(path)):
            return path
    raise Failed(f"{name} is not on PATH")


def resolve_tools(env):
    mise = shutil.which("mise", path=env.get("PATH", ""))
    need(mise, "mise is unavailable")
    tools = {name: real_program(name, mise, env) for name in ("ffmpeg", "ffprobe")}
    for name in ("odin", "quint"):
        tools[name] = capture([mise, "which", name], env)
    tools["lean"] = str(Path(capture([mise, "where", "github:leanprover/lean4"], env)) / "bin" / "lean")
    for name in ("odin", "quint", "lean"):
        need(os.path.isabs(tools[name]) and executable(Path(tools[name])), f"pinned {name} is missing")
    return tools


def check_versions(tools, env):
    quint = capture([tools["quint"], "--version"], env)
    need(quint == quint_version(REPO), f"quint version differs from the mise pin: {quint!r}")
    pins = tool_versions(REPO)
    wanted = {"odin": (pins["odin"], "version"),
              "lean": (pins["github:leanprover/lean4"]["version"], "--version")}
    for name, (pin, argument) in wanted.items():
        found = capture([tools[name], argument], env)
        # The pinned Odin release reports itself as dev-YYYY-MM-nightly:commit.
        build = "(?:-nightly)?" if name == "odin" else ""
        need(re.search(rf"(?<![\w.]){re.escape(pin)}{build}(?![\w.-])", found),
             f"{name} {pin} required, found {found!r}")


def digest(path):
    with open(path, "rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def find_evaluator(quint, env):
    """Return the cached Rust evaluator that the installed Quint will run."""
    with open(quint, "rb") as stream, mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ) as image:
        releases = set(EVALUATOR_RELEASE.findall(image))
    need(len(releases) == 1, f"cannot derive one evaluator release from {quint}, found {sorted(releases)}")
    home = Path(env.get("QUINT_HOME") or Path(env["HOME"]) / ".quint")
    evaluator = home / f"rust-evaluator-{releases.pop().decode()}" / "quint_evaluator"
    need(executable(evaluator), f"missing executable Rust evaluator: {evaluator}")
    return evaluator


def preflight(env):
    """Every check that can refuse the gate before it writes anything."""
    admitted = admit(env)
    tools = resolve_tools(env)
    check_versions(tools, env)
    return admitted, tools, find_evaluator(tools["quint"], env)


def private_env(admitted, tools, evaluator, env, root, scratch):
    """Move HOME and temporary files into scratch while keeping the admitted placement."""
    home = scratch / "home"
    child = dict(env, ODIN_BUILD_ROOT=str(root.parent))
    child = placement.sterile_env(REPO, admitted, child, home, scratch)
    copy = home / ".quint" / evaluator.parent.name / evaluator.name
    copy.parent.mkdir(parents=True)
    shutil.copy2(evaluator, copy)
    need(executable(copy) and digest(copy) == digest(evaluator), "private evaluator copy differs")
    child["QUINT_HOME"] = str(home / ".quint")
    child["MISE_TRUSTED_CONFIG_PATHS"] = str(REPO)
    pinned = [str(Path(tools[name]).parent) for name in ("odin", "quint")]
    child["PATH"] = os.pathsep.join([*pinned, env.get("PATH", "")])
    lean_tools.pin(child, tools["lean"])
    return child


NATIVE_MUTANTS = (
    ('trim-order', 'source.odin', '"%s,%s,setpts=PTS-STARTPTS,scale=%d:%d", fps, trim,', '"%s,%s,setpts=PTS-STARTPTS,scale=%d:%d", trim, fps,', 'test_vfr_gap_suffix', 'real_test.odin'),
    ('rounding', 'probe.odin', 'half := b / 2\n', 'half := u64(0)\n', 'test_probe_rate', '"5/2" gave 2'),
)

REPLAY_MUTANTS = (
    ('short-precedence', '\tif f.eof && f.got > 0 {\n\t\treturn .Truncated\n\t}\n', '\tif f.eof && f.got > 0 && f.exit != .Running {\n\t\treturn .Truncated if f.exit == .Success else .Decode\n\t}\n', 'truncatedBeatsFailureTest', 'truncated', 'decode'),
    ('cancellation', '\t\treturn {kind = .Cancelled, err = .Cancelled}\n', '\t\treturn {kind = .EOF}\n', 'cancelTest', 'cancelled', 'eof'),
)


class Gate:
    def __init__(self, run, scratch, tools, env):
        self.run = run
        self.scratch = scratch
        self.env = env
        self.count = 0
        self.raven = raven_home.raven()
        self.tools = tools

    def step(self, name, argv, expect=0, cwd=REPO, env=None, timeout=check_jobs.TIMEOUT):
        """Run one foreground child to exit and keep its complete log."""
        self.count += 1
        log = self.run / "logs" / f"{self.count:03d}-{name}.log"
        argv = [str(a) for a in argv]
        with open(log, "wb") as out:
            proc = subprocess.Popen(argv, cwd=cwd, env={**self.env, **(env or {})}, stdout=out,
                                    stderr=subprocess.STDOUT, start_new_session=True)
            try:
                code = proc.wait(timeout=max(timeout, check_jobs.TIMEOUT))
            except BaseException:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()
                raise
        text = ANSI.sub("", log.read_text(encoding="utf-8", errors="replace"))
        print(f"{name}: exit={code} expected={expect} log={log}", flush=True)
        if code != expect:
            print(text[-8000:], flush=True)
            raise Failed(f"{name} exited {code}, expected {expect}, log {log}")
        return text

    def environment(self):
        need(sys.platform == "darwin", "the provider is Darwin only")
        for name in ("ffmpeg", "ffprobe"):
            self.step(f"version-{name}", [self.tools[name], "-version"])
        for name in ("odin", "quint", "lean"):
            self.step(f"version-{name}", [self.tools[name], "version" if name == "odin" else "--version"])
        encoders = self.step("encoders", [self.tools["ffmpeg"], "-hide_banner", "-encoders"])
        for codec in ("ffv1", "pcm_s16le"):
            need(re.search(rf"\s{codec}\s", encoders), f"ffmpeg lacks the {codec} encoder")

    def placement_regressions(self):
        path = REPO / HERE / "check_placement_test.py"
        declared = re.findall(r"^    def (test_\w+)", path.read_text(encoding="utf-8"), re.M)
        need(sorted(declared) == sorted(PLACEMENT_TESTS), "placement tests differ from the required list")
        text = self.step("placement-regressions", [sys.executable, "-B", path, "-v"])
        for name in PLACEMENT_TESTS:
            need(re.search(rf"^{name} \(.*\.\.\. ok$", text, re.M), f"placement test did not pass: {name}")

    def static_audit(self):
        allowed = re.compile(r"^(core:|base:|\.\./media_playback$|\.\./\.\./vendor/gekko/spawn_attrs$|system:System$)")
        sources = [p for p in (REPO / PKG).glob("*.odin") if not p.name.endswith("_test.odin")]
        need(sources, "no production sources")
        for path in sources:
            text = path.read_text(encoding="utf-8")
            for imported in re.findall(r'^\s*(?:foreign\s+)?import\s+(?:\w+\s+)?"([^"]+)"', text, re.M):
                need(allowed.match(imported), f"{path.name} imports {imported}")
        for path in (REPO / PKG).glob("*_test.odin"):
            need("#+test" in path.read_text(encoding="utf-8").split("package", 1)[0],
                 f"{path.name} lacks #+test")

    def lean(self):
        proofs = REPO / PKG / "proofs"
        body = (proofs / "Verified.lean").read_text(encoding="utf-8")
        code = re.sub(r"--.*", "", re.sub(r"/-.*?-/", "", body, flags=re.S))
        for bad in (r"\bsorry\b", r"\badmit\b", r"^\s*axiom\b", r"\bnative_decide\b", r"\bunsafe\b"):
            need(not re.search(bad, code, re.M), f"forbidden proof construct {bad}")
        need(set(re.findall(r"^theorem\s+(\w+)", code, re.M)) == THEOREMS, "theorem set differs")
        olean = self.run / "olean"
        olean.mkdir()
        env = {"RAVEN_LEAN_SRC": f"{PKG}/proofs", "LEAN_PATH": str(olean)}
        formal_part.proved(f"{PKG}/proofs/Verified.lean")
        report = self.step("lean-axioms", [self.tools["lean"], "-o", olean / "Verified.olean",
                                           f"{PKG}/proofs/Verified.lean"], env=env)
        axioms = {}
        for m in re.finditer(r"'([^']+)' (?:depends on axioms: \[([^\]]*)\]|does not depend on any axioms)", report):
            axioms[m.group(1).split(".")[-1]] = {a.strip() for a in (m.group(2) or "").split(",") if a.strip()}
        need(set(axioms) == THEOREMS, f"axiom report covers {sorted(axioms)}")
        need(all(a <= ALLOWED_AXIOMS for a in axioms.values()), f"unexpected axioms {axioms}")
        out = self.step("lean-oracle", [self.tools["lean"], "--run", f"{PKG}/proofs/Oracle.lean"], env=env)
        rows = [line for line in out.splitlines() if line.startswith("rate ")]
        need(len(rows) == 400, f"oracle printed {len(rows)} rows, expected 400")
        vectors = self.run / "vectors.txt"
        vectors.write_text("\n".join(rows) + "\n", encoding="utf-8")
        return vectors

    def fixtures(self):
        out = self.scratch / "fixtures"
        out.mkdir()
        head = [self.tools["ffmpeg"], "-nostdin", "-v", "error", "-y"]

        def lavfi(spec):
            return ["-f", "lavfi", "-i", spec]

        def make(name, args):
            self.step(f"fixture-{re.sub(r'[^A-Za-z0-9]+', '-', name)}", [*head, *args, out / name])

        ten = "testsrc=size=16x16:rate=10:duration=1"
        hundred = "testsrc=size=16x16:rate=100:duration=1"
        three = "testsrc=size=16x16:rate=3:duration=2"
        ffv1 = ["-c:v", "ffv1"]
        raw = ["-f", "rawvideo", "-pix_fmt", "rgba"]
        passthrough = ["-fps_mode", "passthrough"]
        make("cfr.mkv", [*lavfi(ten), *ffv1])
        make("vfr_gap.mkv", [*lavfi(ten), "-vf", r"select=eq(n\,0)+eq(n\,1)+eq(n\,9)", *passthrough, *ffv1])
        make("vfr_off.mkv", [*lavfi(hundred), "-vf", r"select=eq(n\,0)+eq(n\,14)+eq(n\,90)", *passthrough, *ffv1])
        make("rate3.mkv", [*lavfi(three), *ffv1])
        make("tail.mkv", [*lavfi(ten), *lavfi("sine=frequency=440:duration=2.2"), "-map", "0:v:0",
                          "-map", "1:a:0", *ffv1, "-c:a", "pcm_s16le"])
        make("audio_only.mkv", [*lavfi("sine=frequency=440:duration=1"), "-c:a", "pcm_s16le"])
        make("ref10.rgba", [*lavfi(ten), *raw])
        make("ref3.rgba", [*lavfi(three), *raw])
        for n in (0, 14):
            make(f"ref100_{n}.rgba", [*lavfi(hundred), "-vf", rf"select=eq(n\,{n})", "-frames:v", "1", *raw])
        make("scaled.rgba", ["-i", out / "cfr.mkv", "-vf", "scale=8:8", *raw])
        (out / "corrupt.mkv").write_bytes(b"not a matroska file")
        (out / "playlist.mkv").write_text("ffconcat version 1.0\nfile cfr.mkv\n", encoding="utf-8")
        shutil.copyfile(out / "cfr.mkv", out / "odd $(x);'\"%d:[1] *.mkv")
        streams = self.step("fixture-tail-streams", [self.tools["ffprobe"], "-v", "error", "-show_entries",
                                                     "stream=codec_name", "-of", "csv=p=0", out / "tail.mkv"])
        need(streams.split() == ["ffv1", "pcm_s16le"], f"tail fixture streams {streams!r}")
        need((out / "ref10.rgba").stat().st_size == 10 * 1024, "reference frame count")
        return out

    def odin_tests(self, child, fixtures):
        declared = []
        for path in (REPO / PKG).glob("*_test.odin"):
            declared += re.findall(r"^@\(test\)\s*\n\s*(\w+)\s*::\s*proc", path.read_text(encoding="utf-8"), re.M)
        need(sorted(declared) == sorted(TESTS), "declared tests differ from the required list")
        for mode in MODES:
            work = self.scratch / f"work-{mode}"
            work.mkdir()
            text = self.step(f"test-{mode}", [
                self.tools["odin"], "test", PKG, *flags(mode), "-define:ODIN_TEST_THREADS=1",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{self.run / 'bin' / ('test-' + mode)}",
            ], env=self.test_env(child, fixtures, work))
            found = re.search(r"Finished (\d+) tests?", text)
            need(found and int(found.group(1)) == len(TESTS), f"test count differs in {mode}")
            need("All tests were successful" in text, f"tests failed in {mode}")

    def test_env(self, child, fixtures, work):
        return {"FFMPEG_SOURCE_FFMPEG": self.tools["ffmpeg"], "FFMPEG_SOURCE_FFPROBE": self.tools["ffprobe"],
                "FFMPEG_SOURCE_CHILD": str(child), "FFMPEG_SOURCE_FIXTURES": str(fixtures),
                "FFMPEG_SOURCE_WORK": str(work)}

    def build(self, name, package, mode, cwd=REPO, extra=()):
        out = self.run / "bin" / f"{name}-{mode}"
        self.step(f"build-{name}-{mode}", [self.tools["odin"], "build", package, *flags(mode), *extra,
                                           f"-out:{out}"], cwd=cwd)
        need(out.is_file(), f"missing binary {out}")
        return out

    def programs(self, child, fixtures, vectors):
        for mode in MODES:
            consumer = self.build("consumer", f"{HERE}/consumer", mode)
            text = self.step(f"run-consumer-{mode}", [consumer, self.tools["ffmpeg"], self.tools["ffprobe"],
                                                      fixtures / "cfr.mkv"])
            for name in CONSUMER_PASSES:
                need(text.count(f"FFMPEG CONSUMER PASS {name}\n") == 1, f"consumer check missing: {name}")
            need("FFMPEG CONSUMER OK\n" in text, "consumer did not finish")
            linked = self.step(f"linkage-{mode}", ["otool", "-L", consumer])
            need("libSystem" in linked, "libSystem is not linked")
            for bad in ("libav", "libsw", "libpostproc", "AVFoundation", "CoreMedia", "CoreVideo"):
                need(bad not in linked, f"consumer links {bad}")
            runner = self.build("vectors", f"{HERE}/vectors", mode)
            work = self.scratch / f"vectors-{mode}"
            work.mkdir()
            text = self.step(f"run-vectors-{mode}", [runner, child, vectors, work])
            need("VECTORS OK rows=400" in text, "vector comparison incomplete")

    def dependencies(self):
        base = {PARENT, "odin/rich", "odin/document"}
        own = base | {PKG, SPAWN_ATTRS}
        forbidden_provider = [f"{PARENT}/avfoundation", f"{PARENT}/platform", f"{PARENT}/fixture_gen",
                              f"{HERE}/child"]
        cases = {
            "provider": (PKG, own, forbidden_provider),
            "consumer": (f"{HERE}/consumer", own | {f"{HERE}/consumer"}, forbidden_provider),
            "parent": (PARENT, base, [PKG]),
            "platform": (f"{PARENT}/platform", None, [PKG]),
        }
        for label, (entry, expected, forbidden) in cases.items():
            argv = [sys.executable, "-B", DEPS, entry, "--forbid-tests-under", "odin"]
            for path in forbidden:
                argv += ["--forbid", path]
            if label in ("provider", "consumer"):
                argv += ["--require", PKG, "--require", PARENT]
            text = self.step(f"deps-{label}", argv)
            if expected is not None:
                got = {line.strip() for line in text.splitlines() if (REPO / line.strip()).is_dir() and line.strip()}
                need(got == expected, f"{label} closure {sorted(got)} differs from {sorted(expected)}")

    def isolate(self, name):
        iso = self.scratch / name
        nested = shutil.ignore_patterns("avfoundation", "native_smoke", "fixture_gen", "consumer", "replay",
                                        "tests", "proofs", "platform", "reader_guard", "audio_tail", "*.o")
        shutil.copytree(REPO / PKG, iso / PKG)
        shutil.copytree(REPO / PARENT, iso / PARENT, ignore=nested)
        for rel in ("odin/rich", "odin/document", SPAWN_ATTRS, "quint-odin", f"{HERE}/replay"):
            shutil.copytree(REPO / rel, iso / rel, ignore=shutil.ignore_patterns("*.o"))
        return iso

    def private_access(self):
        iso = self.isolate("private")
        for symbol in ("frame_cap", "child_spawn"):
            entry = iso / HERE / f"private_{symbol}"
            entry.mkdir()
            (entry / "main.odin").write_text(
                'package main\n\nimport ff "../../../odin/ffmpeg_source"\n\n'
                f"main :: proc() {{\n\t_ = ff.{symbol}\n}}\n", encoding="utf-8")
            text = self.step(f"private-{symbol}", [self.tools["odin"], "check", entry], expect=1, cwd=iso)
            need(symbol in text, f"{symbol} failed for another reason")

    def quint(self):
        model = f"{PKG}/stream.qnt"
        quint = self.tools["quint"]
        traces = self.run / "itf"
        traces.mkdir()
        self.step("quint-typecheck", [quint, "typecheck", model])
        formal_part.modelled(model)
        text = self.step("quint-directed", [quint, "test", model, "--backend=rust", "--match=Test$",
                                            f"--seed={SEED}", "--max-samples=1",
                                            f"--out-itf={traces}/directed_{{test}}_{{seq}}.itf.json"])
        need(re.search(rf"\b{len(DIRECTED)} passing", text) and "failing" not in text, "directed tests")
        random = self.step("quint-random", [quint, "run", model, "--backend=rust", "--invariant=safe",
                                            f"--seed={SEED}", "--max-samples=2000", "--max-steps=30",
                                            f"--n-traces={RANDOM_TRACES}",
                                            f"--out-itf={traces}/random_{{seq}}.itf.json"])
        for output in (text, random):
            need(not re.search(r"(Fetching|Downloading)", output), "quint fetched a dependency")
        directed = sorted(traces.glob("directed_*.itf.json"))
        sampled = sorted(traces.glob("random_*.itf.json"))
        need(len(directed) == len(DIRECTED), f"{len(directed)} directed traces")
        need(len(sampled) == RANDOM_TRACES, f"{len(sampled)} random traces")
        ops, items = {}, {}
        for path in sampled:
            for state in json.loads(path.read_text(encoding="utf-8"))["states"]:
                ops[state["op"]] = ops.get(state["op"], 0) + 1
                items[state["s"]["item"]] = items.get(state["s"]["item"], 0) + 1
        print(f"random coverage seed={SEED} steps=30 ops={ops} items={items}", flush=True)
        need({"open", "next", "cancel", "release", "close"} <= set(ops), "random operations missing")
        need({"frame", "eof", "cancelled", "truncated", "decode"} <= set(items), "random items missing")
        return directed, sampled

    def generate(self, iso):
        manifest = f"{HERE}/replay/raven.model.json"
        env = {"RAVEN_BUILD_ROOT": str(self.scratch / "raven")}
        for command in ("codegen", "check-codegen"):
            self.step(f"{command}-{iso.name}", [self.raven, "quint", command, manifest], cwd=iso, env=env)

    def replay(self, child, directed, sampled):
        iso = self.isolate("replay")
        self.generate(iso)
        work = self.scratch / "replay-work"
        work.mkdir()
        env = {"FFMPEG_SOURCE_CHILD": str(child), "FFMPEG_SOURCE_REPLAY_DIR": str(work)}
        for mode in MODES:
            runner = self.build("replay", f"{HERE}/replay", mode, cwd=iso, extra=("-vet-packages:main,ffmpeg_source",))
            for label, traces in (("directed", directed), ("random", sampled)):
                text = self.step(f"replay-{label}-{mode}", [runner, *traces], env=env)
                need(f"Replayed {len(traces)} traces (ffmpeg_stream) leaks=0 bad_frees=0" in text,
                     f"{label} replay incomplete")

    def mutate(self, path, old, new):
        source = path.read_text(encoding="utf-8")
        need(source.count(old) == 1, f"mutation site not unique in {path.name}: {old!r}")
        path.write_text(source.replace(old, new), encoding="utf-8")
        return source

    def test_control(self, child, fixtures, name, file, old, new, test, evidence):
        iso = self.isolate(f"control-{name}")
        target = iso / PKG / file
        for mode in MODES:
            def run(stage, expect):
                work = self.scratch / f"{name}-{stage}-{mode}"
                work.mkdir()
                return self.step(f"control-{name}-{stage}-{mode}", [
                    self.tools["odin"], "test", PKG, *flags(mode), "-define:ODIN_TEST_THREADS=1",
                    f"-define:ODIN_TEST_NAMES=ffmpeg_source.{test}",
                    f"-out:{self.run / 'bin' / f'{name}-{stage}-{mode}'}",
                ], expect=expect, cwd=iso, env=self.test_env(child, fixtures, work))

            need(ONE_TEST_PASSED.search(run("pristine", 0)), f"{name} baseline")
            source = self.mutate(target, old, new)
            try:
                text = run("mutant", 1)
                need(test in text and evidence in text, f"{name} mutant failed for another reason")
            finally:
                target.write_text(source, encoding="utf-8")
            need(ONE_TEST_PASSED.search(run("restored", 0)), f"{name} restoration")

    def replay_control(self, child, directed, name, old, new, test, item, actual):
        traces = [p for p in directed if p.name.startswith(f"directed_{test}_")]
        need(len(traces) == 1, f"no unique trace for {test}")
        states = json.loads(traces[0].read_text(encoding="utf-8"))["states"]
        step = next(i for i, state in enumerate(states) if state["s"]["item"] == item)
        iso = self.isolate(f"control-{name}")
        self.generate(iso)
        target = iso / PKG / "decide.odin"
        work = self.scratch / f"{name}-work"
        work.mkdir()
        env = {"FFMPEG_SOURCE_CHILD": str(child), "FFMPEG_SOURCE_REPLAY_DIR": str(work)}
        for mode in MODES:
            def run(stage, expect):
                runner = self.build(f"{name}-{stage}", f"{HERE}/replay", mode, cwd=iso,
                                    extra=("-vet-packages:main,ffmpeg_source",))
                return self.step(f"control-{name}-{stage}-{mode}", [runner, traces[0]], expect=expect, env=env)

            run("pristine", 0)
            source = self.mutate(target, old, new)
            try:
                text = run("mutant", 1)
                need(f"step {step} action next kind STATE_MISMATCH" in text, f"{name} diverged elsewhere")
                need(f"field s.item: expected {item} actual {actual}" in text, f"{name} wrong divergence")
            finally:
                target.write_text(source, encoding="utf-8")
            run("restored", 0)

    def controls(self, child, fixtures, directed):
        for row in NATIVE_MUTANTS:
            self.test_control(child, fixtures, *row)
        for row in REPLAY_MUTANTS:
            self.replay_control(child, directed, *row)


def stages(gate):
    enabled = fault_controls.wanted("verify:ffmpeg-source", [(row[0], Path(PKG) / row[1], row[2]) for row in NATIVE_MUTANTS]
                                    + [(row[0], Path(PKG) / "decide.odin", row[1]) for row in REPLAY_MUTANTS])
    gate.environment()
    gate.placement_regressions()
    gate.static_audit()
    vectors = gate.lean()
    child = gate.build("child", f"{HERE}/child", check_modes.product())
    fixtures = gate.fixtures()
    gate.odin_tests(child, fixtures)
    gate.programs(child, fixtures, vectors)
    gate.dependencies()
    gate.private_access()
    directed, sampled = gate.quint()
    gate.replay(child, directed, sampled)
    if enabled:
        gate.controls(child, fixtures, directed)


def main():
    check_modes.controls()
    need(Path(__file__).resolve() == REPO / HERE / "check.py", "run from the repository root")
    env = dict(os.environ)
    try:
        admitted, tools, evaluator = preflight(env)
        # Resolved before any HOME or temporary directory change.
        root = Path(capture([sys.executable, "-B", "scripts/odin_paths.py"], env))
    except REFUSALS as error:
        print(f"ffmpeg-source gate refused: {error}", file=sys.stderr, flush=True)
        return 1
    stamp = f"{time.strftime('%Y%m%d-%H%M%S')}-{secrets.token_hex(4)}"
    run = admitted / f"ffmpeg-source-{stamp}"
    (run / "logs").mkdir(parents=True)
    (run / "bin").mkdir()
    scratch = Path(tempfile.mkdtemp(prefix="run.", dir=root))
    status = "FAIL"
    try:
        stages(Gate(run, scratch, tools, private_env(admitted, tools, evaluator, env, root, scratch)))
        status = "PASS"
    except REFUSALS as error:
        print(f"FAIL: {error}", file=sys.stderr, flush=True)
    finally:
        try:
            shutil.rmtree(scratch)
        except OSError as error:
            status = "FAIL"
            print(f"FAIL: cannot remove {scratch}: {error}", file=sys.stderr, flush=True)
        print(f"ffmpeg-source GATE COMPLETE status={status} run={run}", flush=True)
    return 0 if status == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
