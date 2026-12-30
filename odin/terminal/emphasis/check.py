"""Fail-closed gate for terminal row emphasis.

    mise exec -- python -B odin/terminal/emphasis/check.py [--seed N]

Run from the repository root after `mise run build:port-raven`. Scope: odin/terminal/view and
odin/terminal/emphasis only. It never runs the repository-wide `mise run test`, never rebuilds
bin/raven and never edits a shared source: every negative control works on a private copy of
the source closure under a unique the Raven output directory run directory. Each command is a foreground
subprocess started from an argument array and waited to exit. Evidence (manifest.json,
combined.log, one log per command) goes to a fresh emphasis-run.* in the Raven output directory; scratch
space is a private run directory under the root printed by scripts/odin_paths.py and is
removed on exit.

Stages, in order (the first failure stops the run, verdict "fail"):
  preflight   macOS, pinned tool versions, vendored Gekko emphasis hash, MTL_DEBUG_LAYER=1
  boundary    package helper closure, GPU and Gekko boundary scripts, source hashes
  tests       view tests in debug (and speed in the release check) with vet and tracked memory, app build,
              named pixel tests (1x, 2x), per-row work counts
  consumer    external consumer of row_ink against evaluated Lean vectors
  lean        proof (no admit, sorry or axiom), olean build, evaluated definitions
  quint       typecheck, directed traces, seeded Rust-backend runs, replay against
              production, exact-field tamper rejection
  controls    pristine baseline, one intended edit, specific failing assertion, restored
              byte-identical source and a passing rerun, for each negative control
Exit status 0 only when every stage and every control succeeded.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import fault_controls
import formal_part
import raven_home
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]
PKG = ROOT / "odin" / "terminal" / "emphasis"
VIEW = ROOT / "odin" / "terminal" / "view"
def raven_output():
    return raven_home.output_dir()

EMPHASIS_SHA256 = "3c020569d6a504b762b6db945ea924577566f488ecf231731fab32acadfa69a8"
EMPHASIS_COMMIT = "0582489755ec7d68949e891acf6c941ce485fa49"
MODES = dict(check_modes.select(("none", ["-debug", "-o:none"]), ("speed", ["-o:speed"])))
TRACK = ["-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
DIRECTED = [
    "cold_warm_Test", "style_change_Test", "refused_invalidation_Test", "rescale_Test",
    "failed_rebuild_retry_Test", "fault_retry_chain_Test", "evict_Test", "clear_refusal_Test",
    "close_Test", "unchanged_rows_Test", "generation_Test",
]
PIXEL_TESTS = ["terminal_view.gpu_emphasis_pixels_1x", "terminal_view.gpu_emphasis_pixels_2x"]
WORK_TEST = "terminal_view.gpu_emphasis_per_row_work_counts"
INK_TESTS = ["terminal_view.row_ink_maps_weight_and_slant_over_all_combinations", "terminal_view.row_ink_omits_only_plain_default_ink"]
ATTR_TEST = "terminal_view.gpu_emphasis_attribute_change_invalidates_the_row"
EVALUATOR = Path.home() / ".quint" / "rust-evaluator-v0.8.0" / "quint_evaluator"


class Fail(Exception):
    pass


def sha256(data):
    return hashlib.sha256(data).hexdigest()


class Gate:
    def __init__(self, seed):
        self.seed = seed
        self.started = time.time()
        self.stages = []
        self.facts = {}
        self.verdict = "fail"
        self.error = None
        self.evidence = Path(tempfile.mkdtemp(prefix="emphasis-run.", dir=raven_output()))
        (self.evidence / "stages").mkdir()
        self.combined = open(self.evidence / "combined.log", "w", encoding="utf-8")
        self.env = os.environ.copy()
        self.env["MTL_DEBUG_LAYER"] = "1"
        self.scratch = None
        self.say(f"manifest: {self.evidence / 'manifest.json'}")
        self.say(f"combined log: {self.evidence / 'combined.log'}")
        self.say(f"seed: {seed}")

    def say(self, text):
        print(text, flush=True)
        self.combined.write(text + "\n")
        self.combined.flush()

    def run(self, name, argv, *, cwd=ROOT, timeout=2400, ok=(0,), stdin_path=None, extra_env=None):
        """Runs one foreground command to exit; returns (rc, stdout, stderr)."""
        index = len(self.stages)
        log = self.evidence / "stages" / f"{index:03d}-{re.sub(r'[^A-Za-z0-9_.-]+', '_', name)}.log"
        env = dict(self.env)
        env.update({k: str(v) for k, v in (extra_env or {}).items()})
        record = {
            "name": name, "argv": [str(a) for a in argv], "cwd": str(cwd),
            "env_extra": {k: str(v) for k, v in (extra_env or {}).items()},
            "timeout_s": timeout, "log": str(log), "status": "running",
        }
        self.stages.append(record)
        started = time.time()
        stdin = open(stdin_path, "rb") if stdin_path else subprocess.DEVNULL
        try:
            proc = subprocess.run([str(a) for a in argv], cwd=cwd, env=env, stdin=stdin, capture_output=True, timeout=timeout)
            rc, out, err = proc.returncode, proc.stdout, proc.stderr
        except subprocess.TimeoutExpired as exc:
            record.update(status="timeout", exit=None, elapsed_s=round(time.time() - started, 3))
            log.write_bytes(b"TIMEOUT\n" + (exc.stdout or b"") + b"\n--- stderr ---\n" + (exc.stderr or b""))
            raise Fail(f"{name}: timeout after {timeout}s")
        except OSError as exc:
            record.update(status="error", exit=None, elapsed_s=round(time.time() - started, 3))
            log.write_text(f"cannot start: {exc}\n")
            raise Fail(f"{name}: cannot start {argv[0]}: {exc}")
        finally:
            if stdin_path:
                stdin.close()
        elapsed = round(time.time() - started, 3)
        log.write_bytes(f"$ {' '.join(record['argv'])}\n(cwd {cwd})\n".encode() + out + b"\n--- stderr ---\n" + err + f"\nexit {rc}\n".encode())
        record.update(exit=rc, elapsed_s=elapsed, status="ok" if rc in ok else "fail")
        self.say(f"stage {name}: exit {rc} in {elapsed}s log {log}")
        if rc not in ok:
            self.combined.write((out + b"\n" + err).decode("utf-8", "replace")[-2500:] + "\n")
            raise Fail(f"{name}: exit {rc}, expected {ok}")
        return rc, out.decode("utf-8", "replace"), err.decode("utf-8", "replace")

    def write_manifest(self):
        data = {
            "verdict": self.verdict, "error": self.error, "seed": self.seed, "checkout": str(ROOT),
            "started": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(self.started)),
            "elapsed_s": round(time.time() - self.started, 3), "facts": self.facts, "stages": self.stages,
        }
        path = self.evidence / "manifest.json"
        path.write_text(json.dumps(data, indent=2, sort_keys=True, default=str) + "\n")
        return path


# ---------------------------------------------------------------------------
# Preflight and boundary


def count_tests(directory):
    return sum(len(re.findall(r"^@\(test\)", p.read_text(), re.M)) for p in sorted(directory.glob("*_test.odin")))


def require_tools(g):
    if sys.platform != "darwin":
        raise Fail("macOS is required (real Metal device and debug layer)")
    for tool in ("odin", "lean", "quint", "mise", "git", "otool"):
        if not shutil.which(tool):
            raise Fail(f"missing tool: {tool}")
    cli = raven_home.raven()
    if not (cli.is_file() and os.access(cli, os.X_OK)):
        raise Fail('bin/raven is missing; run `mise run build:port-raven` first')
    g.facts["raven_cli_sha256"] = sha256(cli.read_bytes())
    _, out, err = g.run("version-odin", ["odin", "version"])
    if "dev-2026-12" not in out + err:
        raise Fail(f"Odin is not dev-2026-12: {out.strip()}")
    g.facts["odin"] = (out + err).strip()
    _, out, _ = g.run("which-lean", ["mise", "which", "lean"])
    lean_bin = Path(out.strip())
    if not (lean_bin.is_file() and os.access(lean_bin, os.X_OK)):
        raise Fail(f"mise did not resolve an executable lean: {out.strip()!r}")
    g.env["PATH"] = str(lean_bin.parent) + os.pathsep + g.env.get("PATH", "")
    g.facts["lean_path"] = str(lean_bin)
    _, out, err = g.run("version-lean", [lean_bin, "--version"])
    if "4.36.0" not in out + err:
        raise Fail(f"Lean is not the pinned 4.36.0: {(out + err).strip()}")
    g.facts["lean"] = (out + err).strip()
    _, out, _ = g.run("version-quint", ["quint", "--version"])
    if out.strip() != "0.35.0":
        raise Fail(f"Quint is not the pinned 0.35.0: {out.strip()}")
    g.facts["quint"] = out.strip()
    _, out, err = g.run("version-mise", ["mise", "--version"])
    g.facts["mise"] = (out + err).strip()
    _, out, err = g.run("version-python", [sys.executable, "-B", "--version"])
    g.facts["python"] = (out + err).strip()
    if not (EVALUATOR.is_file() and os.access(EVALUATOR, os.X_OK)):
        raise Fail(f"Quint Rust evaluator is not cached (no download, no backend switch): {EVALUATOR}")
    g.facts["quint_evaluator"] = str(EVALUATOR)
    emph = ROOT / "vendor" / "gekko" / "text" / "emphasis.odin"
    if sha256(emph.read_bytes()) != EMPHASIS_SHA256:
        raise Fail(f"vendor/gekko/text/emphasis.odin does not match {EMPHASIS_COMMIT} (SHA-256 {EMPHASIS_SHA256})")
    g.facts["gekko_emphasis"] = {"commit": EMPHASIS_COMMIT, "sha256": EMPHASIS_SHA256}
    g.facts["mtl_debug_layer"] = g.env["MTL_DEBUG_LAYER"]


def scratch_dir(g):
    _, out, _ = g.run("odin-paths", [sys.executable, "-B", "scripts/odin_paths.py"])
    root = Path(out.strip())
    base = Path(g.env.get("ODIN_BUILD_ROOT") or Path.home() / ".builds" / "odin")
    expected = base.expanduser().resolve() / f"{ROOT.name}-{sha256(os.fsencode(ROOT))[:12]}"
    if not root.is_dir() or root != expected:
        raise Fail(f"unexpected checkout build root: {root}")
    g.scratch = Path(tempfile.mkdtemp(prefix="run.", dir=root))
    for key in ("TMPDIR", "TMP", "TEMP"):
        g.env[key] = str(g.scratch)
    g.facts["scratch"] = str(g.scratch)


def hash_sources(g):
    files = []
    for base in (PKG, VIEW):
        for p in sorted(base.rglob("*")):
            if p.is_file() and p.suffix in {".odin", ".lean", ".qnt", ".py"}:
                files.append(p)
    files.append(ROOT / "vendor" / "gekko" / "text" / "emphasis.odin")
    g.facts["source_sha256"] = {str(p.relative_to(ROOT)): sha256(p.read_bytes()) for p in files}
    return {str(p.relative_to(ROOT)): sha256(p.read_bytes()) for p in files}


DEPS = ROOT / ".agents" / "skills" / "odin-package-design" / "scripts" / "deps.py"


def closure(g, name, entry):
    _, out, _ = g.run(
        name,
        [sys.executable, "-B", DEPS, entry, "--collection", "emaki=odin", "--forbid-tests-under", "odin"],
    )
    dirs = sorted({line.strip() for line in out.splitlines() if line.strip()})
    if not dirs:
        raise Fail(f"{name}: empty closure")
    return dirs


def stage_boundary(g):
    g.facts["closure"] = {}
    for label, entry in (
        ("view", "odin/terminal/view"),
        ("app", "odin/terminal/app"),
        ("consumer", "odin/terminal/emphasis/consumer"),
    ):
        g.facts["closure"][label] = closure(g, f"deps-{label}", entry)
    g.run("gpu-boundary", [sys.executable, "-B", "tests/gpu_boundary.py"])
    g.run("gekko-boundary", [sys.executable, "-B", "tests/gekko_boundary.py"])
    src = (VIEW / "ink.odin").read_text()
    if re.search(r"foreign|vendor:darwin|core:sys/darwin", src):
        raise Fail("ink.odin must not use native APIs")
    for p in sorted(PKG.rglob("*.odin")):
        text = p.read_text()
        if re.search(r"vendor:darwin|framework:|core:sys/darwin/Metal", text):
            raise Fail(f"{p.relative_to(ROOT)} references a native backend")


# ---------------------------------------------------------------------------
# Odin tests


def odin_test(g, name, package, mode, *, names=None, root_env=None, cwd=ROOT, ok=(0,)):
    bin_dir = g.evidence / "bin"
    bin_dir.mkdir(exist_ok=True)
    argv = ["odin", "test", package, "-vet", *MODES[mode], *TRACK, f"-out:{bin_dir / name}"]
    if names:
        argv.append(f"-define:ODIN_TEST_NAMES={','.join(names)}")
    return g.run(name, argv, cwd=cwd, ok=ok, extra_env=root_env)


def finished(text, label, expect):
    summaries = [line.strip() for line in text.splitlines() if line.strip().startswith("Finished ")]
    noun, verdict = ("test", "The test was successful.") if expect == 1 else ("tests", "All tests were successful.")
    pattern = rf"Finished {expect} {noun} in [^ ]+ {re.escape(verdict)}"
    if expect <= 0 or len(summaries) != 1 or not re.fullmatch(pattern, summaries[0]):
        raise Fail(f"{label}: expected {expect} executed tests, output tail: {text[-500:]!r}")
    if re.search(r"leaked|bad free|memory leak", text, re.I):
        raise Fail(f"{label}: memory report in output")
    return expect


WORK_RE = re.compile(
    r"EMPHASIS_WORK phase=(\w+) scale=(\S+) rows=(\d+) all=(\d+) raster=(\d+) upload=(\d+) sprites=(\d+) "
    r"draws=(\d+) max_draws_per_row=(\d+) retired=(\d+) shaped=(\d+)"
)


def parse_work(text, label):
    found = {}
    for line in text.splitlines():
        if "EMPHASIS_WORK" not in line:
            continue
        m = WORK_RE.fullmatch(line.strip())
        if not m:
            raise Fail(f"{label}: malformed work record {line!r}")
        phase = m.group(1)
        if phase in found:
            raise Fail(f"{label}: duplicate work phase {phase}")
        keys = ("scale", "rows", "all", "raster", "upload", "sprites", "draws", "max_per_row", "retired", "shaped")
        found[phase] = dict(zip(keys, [m.group(2)] + [int(x) for x in m.groups()[2:]]))
    if set(found) != {"cold", "warm", "rescale"}:
        raise Fail(f"{label}: expected cold, warm and rescale work lines, got {sorted(found)}")
    c, w, r = found["cold"], found["warm"], found["rescale"]
    if (c["scale"], w["scale"], r["scale"]) != ("1", "1", "2"):
        raise Fail(f"{label}: unexpected work scales")
    if w["rows"] != c["rows"] or r["rows"] != c["rows"] or r["all"] != c["all"]:
        raise Fail(f"{label}: rows changed between work phases")
    if not (c["rows"] >= 4 and c["all"] >= c["rows"]):
        raise Fail(f"{label}: cold work covers too few rows: {c}")
    for phase, d in found.items():
        if d["max_per_row"] != 1 or d["draws"] != d["rows"]:
            raise Fail(f"{label}: {phase} draws per row differ from one: {d}")
    if not (c["raster"] == c["upload"] == c["sprites"] == c["all"] and c["retired"] == 0):
        raise Fail(f"{label}: cold is not 1/1/1/1 per row: {c}")
    if not (w["raster"] == w["upload"] == w["sprites"] == 0 and w["retired"] == 0 and w["shaped"] == 0 and w["all"] == c["all"]):
        raise Fail(f"{label}: warm is not 0/0/0/1 per row: {w}")
    if not (r["raster"] == r["upload"] == r["sprites"] == c["all"] and r["retired"] == c["rows"] and r["shaped"] == 0):
        raise Fail(f"{label}: rescale is not 1/1/1/1 per row with one retirement per image: {r}")
    return found


ROUTE_RE = re.compile(
    r"EMPHASIS_ROUTES phase=(cold|warm|rescale) styled=(\d+) emphasized=(\d+) "
    r"raster_failed=(\d+) upload_failed=(\d+)"
)


def parse_routes(text, work, label):
    seen = {}
    for line in text.splitlines():
        if "EMPHASIS_ROUTES" not in line:
            continue
        m = ROUTE_RE.fullmatch(line.strip())
        if not m or m[1] in seen:
            raise Fail(f"{label}: invalid or repeated route report {line!r}")
        phase = m[1]
        styled, emphasized, raster_fail, upload_fail = map(int, m.groups()[1:])
        if raster_fail or upload_fail or styled + emphasized != work[phase]["raster"]:
            raise Fail(f"{label}: failed or unaccounted raster route {line!r}")
        seen[phase] = {"styled": styled, "emphasized": emphasized}
    if set(seen) != {"cold", "warm", "rescale"} or seen["rescale"] != seen["cold"]:
        raise Fail(f"{label}: missing or changed route counts {seen}")
    if min(seen["cold"].values()) == 0:
        raise Fail(f"{label}: expected both styled and emphasized rows")
    return seen


def stage_tests(g):
    g.run("test-check-parser", [sys.executable, "-B", "-m", "unittest", "discover", "-s", "odin/terminal/emphasis", "-p", "test_check.py"])
    expected = count_tests(VIEW)
    g.facts["view_test_count"] = expected
    work = {}
    for mode in MODES:
        _, out, err = odin_test(g, f"test-view-{mode}", "odin/terminal/view", mode)
        g.facts[f"view_tests_{mode}"] = finished(out + err, f"test-view-{mode}", expected)
        work[mode] = parse_work(out + err, f"test-view-{mode}")
        g.facts[f"routes_{mode}"] = parse_routes(out + err, work[mode], mode)
    if check_modes.release():
        if work["none"] != work["speed"] or g.facts["routes_none"] != g.facts["routes_speed"]:
            raise Fail("debug and speed disagree on terminal row work")
    else:
        print("terminal row work: one mode ran (-o:none), nothing to compare")
    g.facts["row_work"] = work
    for mode in MODES:
        _, out, err = odin_test(g, f"test-pixels-{mode}", "odin/terminal/view", mode, names=PIXEL_TESTS)
        g.facts[f"pixel_tests_{mode}"] = finished(out + err, f"test-pixels-{mode}", len(PIXEL_TESTS))
    bin_dir = g.evidence / "bin"
    bin_dir.mkdir(exist_ok=True)
    g.run("build-app", ["odin", "build", "odin/terminal/app", "-vet", "-o:" + check_modes.product(), f"-out:{bin_dir / 'terminal-app'}"])


# ---------------------------------------------------------------------------
# Consumer, Lean


def parse_rows(text, label):
    rows = text.splitlines()
    keys = {f"{i:03b}.{kind}" for i in range(8) for kind in ("fg", "x", "black", "white")}
    if len(rows) != len(keys) or {r.partition(" ")[0] for r in rows} != keys:
        raise Fail(f"{label}: expected each of the 32 vector keys exactly once")
    for row in rows:
        if not re.fullmatch(r"[01]{3}\.[a-z]+ [01] [0-3] [01](?: [0-9]+){3}", row):
            raise Fail(f"{label}: invalid result {row!r}")
    return sorted(rows)


def build_consumer(g, tag, root, mode, vet=True):
    out_bin = g.evidence / "bin" / f"consumer-{tag}-{mode}"
    out_bin.parent.mkdir(exist_ok=True)
    argv = ["odin", "build", root / "odin" / "terminal" / "emphasis" / "consumer", f"-out:{out_bin}", *MODES[mode]]
    if vet:
        argv += ["-vet", "-vet-packages:main"]
    g.run(f"build-consumer-{tag}-{mode}", argv)
    return out_bin


def stage_consumer_and_lean(g):
    olean = g.evidence / "olean"
    olean.mkdir()
    env = {"RAVEN_LEAN_OLEAN": str(olean), "LEAN_PATH": str(olean)}
    text = (PKG / "Mapping.lean").read_text()
    code = re.sub(r"/-.*?-/", "", text, flags=re.S)
    code = re.sub(r"--[^\n]*", "", code)
    if re.search(r"\b(sorry|admit|axiom)\b", code):
        raise Fail("Mapping.lean uses sorry, admit or axiom")
    g.facts["lean_theorems"] = len(re.findall(r"^theorem\s", code, re.M))
    formal_part.proved(PKG / "Mapping.lean")
    g.run("lean-olean", ["lean", "--root=odin/terminal/emphasis", "-o", olean / "Mapping.olean", "odin/terminal/emphasis/Mapping.lean"], extra_env=env)
    _, out, _ = g.run("lean-oracle", ["lean", "--run", "odin/terminal/emphasis/Oracle.lean"], extra_env=env)
    lean_rows = parse_rows(out, "lean-oracle")
    if len(lean_rows) != 32:
        raise Fail(f"Lean produced {len(lean_rows)} vectors, expected 32")
    for mode in MODES:
        binary = build_consumer(g, "base", ROOT, mode)
        _, out, err = g.run(f"consumer-{mode}", [binary])
        rows = parse_rows(out, f"consumer-{mode}")
        if err.splitlines() != ["session=ok", "vectors=64 failures=0"]:
            raise Fail(f"consumer-{mode}: unexpected summary {err.strip()!r}")
        if rows != lean_rows:
            diff = [(a, b) for a, b in zip(lean_rows, rows) if a != b][:4]
            raise Fail(f"consumer-{mode}: Odin disagrees with evaluated Lean: {diff}")
        g.facts[f"vectors_{mode}"] = {"lean": len(lean_rows), "odin": len(rows), "incoming_alpha_passes": 2}
    g.facts["lean_vectors"] = lean_rows
    return lean_rows, env


# ---------------------------------------------------------------------------
# Quint and replay


def build_replay(g, tag, root, mode):
    out_bin = g.evidence / "bin" / f"replay-{tag}-{mode}"
    out_bin.parent.mkdir(exist_ok=True)
    g.run(
        f"build-replay-{tag}-{mode}",
        ["odin", "build", root / "odin" / "terminal" / "emphasis" / "replay", "-define:TERMINAL_TRACK_IMAGES=true", "-vet", "-vet-packages:main", f"-out:{out_bin}", *MODES[mode]],
    )
    return out_bin


def trace_ops(path):
    states = json.loads(Path(path).read_text())["states"]
    return [s["op"] for s in states], states


def stage_quint(g):
    spec = "odin/terminal/emphasis/cache.qnt"
    g.run("quint-check", [raven_home.raven(), "quint", "check", spec])
    itf = g.evidence / "itf"
    (itf / "test").mkdir(parents=True)
    (itf / "run").mkdir()
    g.run(
        "quint-test",
        ["quint", "test", spec, "--match", "Test$", "--backend", "rust", f"--seed={g.seed}", "--out-itf", str(itf / "test" / "{test}.itf.json")],
    )
    directed = []
    for name in DIRECTED:
        path = itf / "test" / f"{name}.itf.json"
        if not path.is_file() or path.stat().st_size == 0:
            raise Fail(f"missing ITF trace for {name}")
        directed.append(path)
    sampled = []
    limits = {"max_samples": 300, "max_steps": 30, "runs": 6}
    for k in range(limits["runs"]):
        path = itf / "run" / f"sample-{k}.itf.json"
        g.run(
            f"quint-run-{k}",
            ["quint", "run", spec, "--invariant=safe", f"--max-samples={limits['max_samples']}", f"--max-steps={limits['max_steps']}",
             f"--seed={g.seed + k}", "--backend", "rust", "--out-itf", str(path), "--verbosity=1"],
        )
        if not path.is_file() or path.stat().st_size == 0:
            raise Fail(f"quint run {k} wrote no trace")
        sampled.append(path)
    coverage = {}
    steps = 0
    for p in sampled:
        ops, states = trace_ops(p)
        steps += len(states)
        for op in ops:
            coverage[op] = coverage.get(op, 0) + 1
        if len(states) < 2:
            raise Fail(f"seeded trace {p} is empty")
    if len(coverage) < 5:
        raise Fail(f"seeded replay covers too few operations: {coverage}")
    refused = 0
    for p in directed + sampled:
        for s in json.loads(p.read_text())["states"]:
            refused += 0 if s["ok"] else 1
    if refused == 0:
        raise Fail("no refused or failed step was ever recorded")
    g.facts["quint_traces"] = {
        "seed": g.seed, "limits": limits, "directed": [str(p) for p in directed], "sampled": [str(p) for p in sampled],
        "sampled_steps": steps, "sampled_ops": coverage, "refused_or_failed_steps": refused,
        "directed_steps": sum(len(json.loads(p.read_text())["states"]) for p in directed),
    }
    return directed, sampled


def stage_replay(g, directed, sampled):
    result = {}
    for mode in MODES:
        binary = build_replay(g, "base", ROOT, mode)
        _, out, err = g.run(f"replay-directed-{mode}", [binary, *directed])
        _, out2, err2 = g.run(f"replay-sampled-{mode}", [binary, *sampled])
        result[mode] = {"directed": (out + err).strip()[-200:], "sampled": (out2 + err2).strip()[-200:]}
        g.facts[f"replay_binary_{mode}"] = str(binary)
    g.facts["replay"] = result
    binary = g.evidence / "bin" / "replay-base-none"
    # Tamper one output at a time: the replay must reject it at the exact step and field.
    base = json.loads((g.evidence / "itf" / "test" / "fault_retry_chain_Test.itf.json").read_text())
    last = len(base["states"]) - 1
    cases = [("created", "int"), ("ink0", "bool"), ("geom0", "int"), ("faults", "int")]
    tampered = []
    for field, kind in cases:
        trace = json.loads(json.dumps(base))
        state = trace["states"][last]
        if kind == "int":
            old = int(state[field]["#bigint"])
            state[field]["#bigint"] = str(old + 1)
            want = rf"field {field}: expected {old + 1} actual {old}"
        else:
            old = state[field]
            state[field] = not old
            want = rf"field {field}: expected {str(not old).lower()} actual {str(old).lower()}"
        path = g.evidence / "itf" / f"tamper-{field}.itf.json"
        path.write_text(json.dumps(trace))
        _, out, err = g.run(f"tamper-{field}", [binary, path], ok=(1,))
        text = out + err
        if not re.search(rf"step {last} action \w+ kind STATE_MISMATCH", text) or not re.search(want, text, re.I):
            raise Fail(f"tamper {field}: diagnostic does not name step {last} and {want!r}: {text[-400:]!r}")
        tampered.append({"field": field, "step": last})
    # At step 7 every image count is correct. Only the generation is wrong.
    # Keep set cardinality unchanged and replace one member with a different owner.
    source = g.evidence / "itf" / "test" / "generation_Test.itf.json"
    for field, old, wrong in (("gid0", 4, 3), ("gid1", 3, 4), ("pin", 2, 3),
                              ("freed", 1, 2), ("pinned", 2, 3)):
        trace = json.loads(source.read_text())
        row = trace["states"][7]
        item = row[field]
        if "#set" in item:
            item, = [x for x in item["#set"] if x["#bigint"] == str(old)]
        if row["op"] != "build" or item["#bigint"] != str(old):
            raise Fail(f"generation control fixture changed for {field}")
        item["#bigint"] = str(wrong)
        path = g.evidence / "itf" / f"tamper-{field}.itf.json"
        path.write_text(json.dumps(trace))
        for mode in MODES:
            exe = g.evidence / "bin" / f"replay-base-{mode}"
            _, out, err = g.run(f"tamper-{field}-{mode}", [exe, path], ok=(1,))
            lines = [line.strip() for line in (out + err).splitlines()]
            mismatch = f"field {field}: expected {wrong} actual {old}"
            if (not any(line.endswith(" step 7 action build kind STATE_MISMATCH") for line in lines)
                    or [line for line in lines if line.startswith("field ")] != [mismatch]):
                raise Fail(f"expected only {mismatch} at generation step 7, got {lines[-8:]}")
            tampered.append({"field": field, "step": 7, "mode": mode, "expected": wrong, "actual": old})
    # A malformed trace (a variable is missing) is rejected, not skipped.
    trace = json.loads(json.dumps(base))
    del trace["states"][1]["moved"]
    path = g.evidence / "itf" / "tamper-missing.itf.json"
    path.write_text(json.dumps(trace))
    g.run("tamper-missing-field", [binary, path], ok=(1,))
    g.facts["tamper"] = tampered + [{"field": "moved", "kind": "missing"}]


# ---------------------------------------------------------------------------
# Negative controls: private copies of the source closure, one intended edit each.


def copy_closure(g, tag, dirs):
    tree = g.scratch / "mut" / tag
    for d in dirs:
        if d == "vendor" or d.startswith("vendor/"):
            continue  # vendored packages are shared read-only through the symlink below
        dest = tree / d
        dest.mkdir(parents=True, exist_ok=True)
        for p in (ROOT / d).iterdir():
            if p.is_file() and p.suffix == ".odin":
                shutil.copyfile(p, dest / p.name)
    for extra in ("odin/terminal/emphasis/replay", "odin/terminal/emphasis/consumer"):
        (tree / extra).mkdir(parents=True, exist_ok=True)
        for p in (ROOT / extra).glob("*.odin"):
            shutil.copyfile(p, tree / extra / p.name)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    return tree


def edit_once(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        raise Fail(f"{path.name}: the edited text occurs {text.count(old)} times, expected exactly once")
    path.write_text(text.replace(old, new, 1))


def must_fail(g, name, argv, patterns, *, extra_env=None):
    rc, out, err = g.run(name, argv, ok=(1, 2, 3, 4, 5, 101, 255, -6, -11, -9, -4, -5), extra_env=extra_env)
    text = out + err
    # A compile error, missing device or timeout cannot satisfy a control: every pattern
    # below names a diagnostic only the intended running check can print.
    for pat in patterns:
        if not re.search(pat, text):
            raise Fail(f"{name}: expected diagnostic {pat!r} in {text[-1200:]!r}")
    return text


MUTANTS = [
    {
        "id": "ignore-italic", "file": "odin/terminal/view/ink.odin",
        "old": "\t\tif s.italic {\n\t\t\tflags += {.Oblique}\n\t\t}\n",
        "new": "\t\tif s.italic && false {\n\t\t\tflags += {.Oblique}\n\t\t}\n",
        "tests": INK_TESTS + PIXEL_TESTS,
        "diag": [r"row_ink_maps_weight_and_slant_over_all_combinations", r"gpu_emphasis_pixels_1x[^\n]*italic slant", r"gpu_emphasis_pixels_2x[^\n]*italic slant"],
        "consumer": True,
    },
    {
        "id": "lose-weight", "file": "odin/terminal/view/ink.odin",
        "old": "\t\tif s.bold {\n\t\t\tflags += {.Bold}\n\t\t}\n",
        "new": "\t\tif s.bold && false {\n\t\t\tflags += {.Bold}\n\t\t}\n",
        "tests": INK_TESTS + PIXEL_TESTS,
        "diag": [r"row_ink_maps_weight_and_slant_over_all_combinations", r"gpu_emphasis_pixels_1x[^\n]*bold mass", r"gpu_emphasis_pixels_2x[^\n]*bold mass"],
        "consumer": True,
    },
    {
        "id": "missing-invalidation", "file": "odin/terminal/view/rowcache.odin",
        "old": "if !e.invalid && e.line_ok && e.from == from && e.sig == sig && e.epoch == epoch && e.src == src && entry_matches(v, e, spans, mark_from, mark_to) {",
        "new": "if !e.invalid && e.line_ok && e.from == from && e.epoch == epoch && e.src == src {",
        "tests": [ATTR_TEST],
        "diag": [r"gpu_emphasis_attribute_change_invalidates_the_row", r"rebuilt pieces carry the new attributes|reshaped exactly the changed row|stale italic ink survived"],
        "replay": "style_change_Test", "replay_diag": r"field (style0|shaped|ink0|live0|retired|moved|created|raster|upload):",
    },
    {
        # Each image must be retired once: counting a move twice breaks the model's
        # one-retirement-per-image conservation at the first retirement.
        "id": "double-retirement", "file": "odin/terminal/view/rowcache.odin",
        "old": "\tsp^ = {}\n\tv.stats.sprites_retired += 1\n",
        "new": "\tsp^ = {}\n\tv.stats.sprites_retired += 2\n",
        "tests": None,
        "replay": "rescale_Test", "replay_diag": r"field moved:",
    },
    {
        "id": "warm-churn", "file": "odin/terminal/view/rowcache.odin",
        "old": "\tif e.sprite_ok && e.scale == v.scale {\n\t\treturn true\n\t}\n",
        "new": "\tif false && e.sprite_ok && e.scale == v.scale {\n\t\treturn true\n\t}\n",
        "tests": [WORK_TEST],
        "diag": [r"gpu_emphasis_per_row_work_counts"],
        "replay": "cold_warm_Test", "replay_diag": r"field (created|raster|upload|moved|retired):",
    },
]


LEAN_SLANT = "(if s.italic then oblique else 0)"


def stage_controls(g, lean_rows, lean_env):
    before = hash_sources(g)
    dirs = sorted(set(g.facts["closure"]["view"]) | set(g.facts["closure"]["app"]) | set(g.facts["closure"]["consumer"]))
    needed = {"odin/terminal/view", "odin/terminal"}
    if not needed <= set(dirs):
        raise Fail(f"closure lacks {needed - set(dirs)}")
    records = []
    for m in MUTANTS:
        tree = copy_closure(g, m["id"], dirs)
        target = tree / m["file"]
        original = (ROOT / m["file"]).read_bytes()
        if target.read_bytes() != original:
            raise Fail(f"{m['id']}: private copy differs from the source before editing")
        record = {"id": m["id"], "file": m["file"], "old": m["old"], "new": m["new"], "tree": str(tree)}
        # 1. pristine baseline on the private copy
        if m.get("tests"):
            _, out, err = odin_test(g, f"control-{m['id']}-baseline", str(tree / "odin/terminal/view"), "none", names=m["tests"])
            finished(out + err, f"control-{m['id']}-baseline", len(m["tests"]))
        if m.get("replay"):
            base_bin = build_replay(g, f"{m['id']}-base", tree, "none")
            g.run(f"control-{m['id']}-replay-baseline", [base_bin, g.evidence / "itf" / "test" / f"{m['replay']}.itf.json"])
        # 2. one intended edit, rebuilt, must fail the specific assertion
        edit_once(target, m["old"], m["new"])
        if target.read_bytes() == original:
            raise Fail(f"{m['id']}: the edit changed nothing")
        record["mutated_sha256"] = sha256(target.read_bytes())
        if m.get("tests"):
            text = must_fail(
                g, f"control-{m['id']}-mutant", ["odin", "test", tree / "odin/terminal/view", "-vet", *MODES["none"], *TRACK,
                                                   f"-out:{g.evidence / 'bin' / ('mutant-' + m['id'])}", f"-define:ODIN_TEST_NAMES={','.join(m['tests'])}"], m["diag"],
            )
            record["diagnostic"] = [line for line in text.splitlines() if re.search(m["diag"][-1], line)][:2]
        if m.get("consumer"):
            binary = build_consumer(g, m["id"], tree, "none")
            _, out, _ = g.run(f"control-{m['id']}-consumer", [binary], ok=(0, 1))
            rows = parse_rows(out, f"{m['id']} consumer")
            changed = [(a, b) for a, b in zip(lean_rows, rows) if a != b]
            if rows == lean_rows or not changed:
                raise Fail(f"{m['id']}: the vector comparison did not detect the mutation")
            record["vector_mismatches"] = len(changed)
        if m.get("replay"):
            mut_bin = build_replay(g, f"{m['id']}-mut", tree, "none")
            text = must_fail(g, f"control-{m['id']}-replay", [mut_bin, g.evidence / "itf" / "test" / f"{m['replay']}.itf.json"],
                             [r"STATE_MISMATCH", m["replay_diag"]])
            record["replay_diagnostic"] = [line for line in text.splitlines() if re.search(m["replay_diag"], line)][:2]
        # 3. restore byte-identical source and rerun green
        target.write_bytes(original)
        if sha256(target.read_bytes()) != sha256(original):
            raise Fail(f"{m['id']}: restore is not byte-identical")
        if m.get("tests"):
            _, out, err = odin_test(g, f"control-{m['id']}-restored", str(tree / "odin/terminal/view"), "none", names=m["tests"])
            finished(out + err, f"control-{m['id']}-restored", len(m["tests"]))
        if m.get("replay"):
            restored = build_replay(g, f"{m['id']}-restored", tree, "none")
            g.run(f"control-{m['id']}-replay-restored", [restored, g.evidence / "itf" / "test" / f"{m['replay']}.itf.json"])
        records.append(record)
    # Lean: mutate only the mapping so the slant theorem must fail; baseline passed above.
    lean_dir = g.scratch / "mut" / "lean"
    lean_dir.mkdir(parents=True)
    src = (PKG / "Mapping.lean").read_text()
    old = LEAN_SLANT
    if src.count(old) != 1:
        raise Fail("Mapping.lean: slant term does not occur exactly once")
    mutant = lean_dir / "Mapping.lean"
    mutant.write_text(src.replace(old, "0", 1))
    lines = mutant.read_text().splitlines()
    start = next(i for i, l in enumerate(lines, 1) if l.startswith("theorem oblique_iff_visible_and_italic"))
    end = next((i for i, l in enumerate(lines, 1) if i > start and (l.startswith("theorem ") or l.startswith("end "))), len(lines)) - 1
    text = must_fail(g, "control-lean-mutant", [raven_home.raven(), "lean", "prove", mutant], [r"Mapping\.lean:\d+:\d+"], extra_env=lean_env)
    hit = sorted({int(n) for n in re.findall(r"Mapping\.lean:(\d+):\d+: error: unsolved goals", text)})
    if not any(start <= n <= end for n in hit):
        raise Fail(f"Lean mutant failed, but not in the slant theorem lines {start}-{end}: errors at {hit}")
    g.run("control-lean-restored", [raven_home.raven(), "lean", "prove", "odin/terminal/emphasis/Mapping.lean"], extra_env=lean_env)
    records.append({"id": "lean-drop-oblique", "theorem": "oblique_iff_visible_and_italic", "error_lines": hit, "theorem_lines": [start, end]})
    after = hash_sources(g)
    if before != after:
        raise Fail("production, test or model sources changed during the controls")
    g.facts["controls"] = records


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--seed", type=int, default=20261216)
    args = parser.parse_args(argv)
    os.chdir(ROOT)
    g = Gate(args.seed)
    try:
        anchors = [(m["id"], m["file"], m["old"]) for m in MUTANTS]
        anchors.append(("lean-drop-oblique", PKG / "Mapping.lean", LEAN_SLANT))
        enabled = fault_controls.wanted("verify:terminal-emphasis", anchors)
        require_tools(g)
        scratch_dir(g)
        hash_sources(g)
        stage_boundary(g)
        stage_tests(g)
        lean_rows, lean_env = stage_consumer_and_lean(g)
        directed, sampled = stage_quint(g)
        stage_replay(g, directed, sampled)
        if enabled:
            # Prove the pristine source in this run before testing the mutated proof.
            g.run("control-lean-baseline", [raven_home.raven(), "lean", "prove", PKG / "Mapping.lean"], extra_env=lean_env)
            stage_controls(g, lean_rows, lean_env)
        g.verdict = "pass"
    except Fail as exc:
        g.error = str(exc)
        g.say(f"FAIL: {exc}")
    except Exception as exc:  # fail closed on anything unexpected
        g.error = f"unexpected {type(exc).__name__}: {exc}"
        g.say(f"FAIL: {g.error}")
    finally:
        if g.scratch and g.scratch.is_dir():
            shutil.rmtree(g.scratch, ignore_errors=True)
        manifest = g.write_manifest()
        g.say(f"verdict: {g.verdict} elapsed {round(time.time() - g.started, 1)}s")
        g.say(f"manifest: {manifest}")
        g.combined.close()
    return 0 if g.verdict == "pass" else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
