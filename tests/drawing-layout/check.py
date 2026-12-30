#!/usr/bin/env python3
"""Fail-closed check for the Gekko-backed odin/drawing_window layout.

Run from the checkout root:

    mise exec -- python -B tests/drawing-layout/check.py

Every gate runs in the foreground. Logs, binaries, proof products and vectors live under a
unique drawing-layout-<id> in the Raven output directory; scratch lives under a private run.XXXXXXXX
directory below ODIN_BUILD_ROOT and only that directory is removed. The aggregate result is
published atomically in drawing-layout-check.log. in the Raven output directory Any missing proof, command error,
skipped or truncated comparison fails the check. Gates after the first failure are reported
as not run (unverified).
"""

import hashlib
import json
import math
import os
import re
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import time
from fractions import Fraction
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "tests" / "drawing-layout"
PKG = ROOT / "odin" / "drawing_window"
FIXTURE_SHA = "9c4afd0da02cd25f626dd9283e78ebcbb919d0cba8cf3dd6eb4e02cf3c9cd354"
LEAN_VERSION = "4.36.0"
PUBLISHED = None
DEN = 2**70

NEW_TESTS = [
    "test_gekko_default_single_row",
    "test_gekko_narrow_four_rows",
    "test_gekko_fit_thresholds",
    "test_gekko_domain_raw_size",
    "test_gekko_hits_and_bounds",
    "test_gekko_scale_independent_resize",
    "test_gekko_metrics_limits",
    "test_gekko_precision_controls",
    "test_gekko_zero_allocation",
]
EXISTING_TESTS = [
    "test_layout_default_single_row",
    "test_layout_every_cell_center_hits_itself",
    "test_layout_half_open_edges",
    "test_layout_wraps_and_stays_ordered",
    "test_layout_zero_canvas_and_invalid",
    "test_host_first_resize_coalescing_and_suspend",
    "test_host_nested_resize_is_coalesced_and_applied_once",
]
TESTS = NEW_TESTS + EXISTING_TESTS

THEOREMS = [
    "floor_bounds",
    "threshold_iff",
    "ticks_exact",
    "fit_iff",
    "flow_edges",
    "edge_bounds",
    "visible_iff",
    "residual_iff",
]

# Independent, fully typed statements. Each example applies the named theorem with no extra
# assumptions; a changed or weakened theorem fails to elaborate.
LEAN_EXAMPLES = r"""
example : ∀ N D : Nat, 0 < D → 0 < N → N ≤ 10000000 * D →
    N / D * D ≤ N ∧ N < (N / D + 1) * D ∧ 1 ≤ Adapter.surrogate N D ∧
      Adapter.surrogate N D ≤ 10000000 ∧ (N < D → Adapter.surrogate N D = 1) :=
  Adapter.floor_bounds
example : ∀ N D T : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 2 ≤ T →
    (T ≤ Adapter.surrogate N D ↔ T * D ≤ N) := Adapter.threshold_iff
example : ∀ S : Nat, 1 ≤ S → S ≤ 10000000 →
    Adapter.ticksOf S = 256 * S ∧ Adapter.ticksOf S / 256 = S ∧
      Adapter.ticksOf S ≤ 2560000000 ∧ Adapter.ticksOf S < 9223372036854775808 :=
  Adapter.ticks_exact
example : ∀ N D L : Nat, 0 < D → 0 < N → N ≤ 10000000 * D → 0 < L →
    (256 * L ≤ 256 * Adapter.surrogate N D - 4096 ↔ (L + 16) * D ≤ N) := Adapter.fit_iff
example : ∀ r : Nat, 1 ≤ r → r ≤ 16 →
    Adapter.rowExtent r = 36 * r - 6 ∧ Adapter.statusTop r = 8 + 36 * r ∧
      Adapter.barBottom r = 40 + 36 * r ∧ Adapter.barBottom r ≤ 616 := Adapter.flow_edges
example : ∀ r L Sw Sh : Nat, 1 ≤ r → r ≤ 16 → L ≤ 1082 →
    1 ≤ Sw → Sw ≤ 10000000 → 1 ≤ Sh → Sh ≤ 10000000 →
    8 + L ≤ 1090 ∧ Adapter.barBottom r ≤ 616 ∧ max Sh (Adapter.barBottom r) ≤ 10000000 ∧
      256 * max Sh (Adapter.barBottom r) ≤ 2560000000 ∧
      256 * max Sh (Adapter.barBottom r) < 4294967296 ∧
      max Sh (Adapter.barBottom r) < 16777216 ∧ Sw < 16777216 ∧ 256 * Sw < 4294967296 :=
  Adapter.edge_bounds
example : ∀ E N D : Nat, 0 < D → (256 * E * D ≤ 256 * N ↔ E * D ≤ N) := Adapter.visible_iff
example : ∀ H B D : Nat,
    (H - B * D = 0 ↔ H ≤ B * D) ∧ (0 < H - B * D ↔ B * D < H) := Adapter.residual_iff
#print axioms Adapter.floor_bounds
#print axioms Adapter.threshold_iff
#print axioms Adapter.ticks_exact
#print axioms Adapter.fit_iff
#print axioms Adapter.flow_edges
#print axioms Adapter.edge_bounds
#print axioms Adapter.visible_iff
#print axioms Adapter.residual_iff
"""

ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}

DELTAS512 = [0, 2, -2, 1, -1, 256, -256, 128, -128]
CELL_W = [56] * 6 + [74] * 3 + [68] * 4 + [54] * 3
WIDTH_EXTRAS = [16, 1098, 61, 62, 63, 64, 71, 72, 75, 76, 81, 82]
DIRECTED_WIDTHS = [1100, 1098, 700, 500, 360, 280, 240, 200, 180, 166, 160, 150, 138, 132, 64]
REACHABLE_ROWS = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 15, 16]
DOMAIN_NAMES = ["sub512", "tick256", "one", "two", "p23", "p23p1", "max"]

FORBIDDEN_SUBTREES = [
    "vendor/gekko/layout/scene",
    "vendor/gekko/layout/bench",
    "vendor/gekko/layout/replay",
    "vendor/gekko/ui",
    "vendor/gekko/gputest",
    "tests",
]


class Fail(Exception):
    pass


def f64_bits(x):
    return struct.unpack("<Q", struct.pack("<d", x))[0]


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class Run:
    def __init__(self):
        self.started = time.time()
        self.evidence = Path(tempfile.mkdtemp(prefix="drawing-layout-", dir=raven_home.output_dir()))
        self.logs = self.evidence / "logs"
        self.logs.mkdir()
        self.bin = self.evidence / "bin"
        self.bin.mkdir()
        self.log_path = self.evidence / "check.log"
        self.log = open(self.log_path, "w")
        self.step = 0
        self.results = []  # (gate, status, detail)
        self.stats = {}
        self.status = 1  # failure by default
        self.tmp = None
        self.base_env = None

    def say(self, text):
        self.log.write(text + "\n")
        self.log.flush()

    def gate(self, name, status, detail=""):
        self.results.append((name, status, detail))
        self.say(f"GATE {name}: {status} {detail}".rstrip())

    def command(self, name, argv, cwd=None, env=None, expect=0, timeout=3600):
        """Run one foreground command to terminal exit; streams go to separate files."""
        self.step += 1
        stem = f"{self.step:02d}-{name}"
        out_p = self.logs / f"{stem}.stdout"
        err_p = self.logs / f"{stem}.stderr"
        self.say(f"CMD {stem}: {' '.join(str(a) for a in argv)} (cwd={cwd or ROOT})")
        t0 = time.time()
        with open(out_p, "wb") as out, open(err_p, "wb") as err:
            try:
                proc = subprocess.run(
                    [str(a) for a in argv],
                    cwd=str(cwd or ROOT),
                    env=env or self.base_env,
                    stdout=out,
                    stderr=err,
                    timeout=timeout,
                )
                code = proc.returncode
            except subprocess.TimeoutExpired:
                code = -999
        self.say(f"EXIT {stem}: {code} elapsed={time.time() - t0:.1f}s stdout={out_p} stderr={err_p}")
        if expect is not None and code != expect:
            raise Fail(f"{stem} exited {code}, expected {expect} (see {err_p})")
        return code, out_p.read_text(errors="replace"), err_p.read_text(errors="replace")


def mise(run, *argv):
    # Nested mise may reapply a parent checkout's TMPDIR after the hash is
    # resolved. Restore this run's private directory at the child boundary.
    return ["mise", "exec", "--", "/usr/bin/env",
            *(f"{key}={run.tmp}" for key in ("TMPDIR", "TMP", "TEMP")), *argv]


# ---- independent expectations ----------------------------------------------------------------


def run_sums():
    sums = []
    for i in range(16):
        total = 0
        for j in range(i, 16):
            total += CELL_W[j] + (6 if j > i else 0)
            sums.append(total)
    return sums


def width_thresholds():
    ls = set(run_sums())
    ts = set()
    for l in ls:
        ts.add(l + 16)
        ts.add(l + 8)
    ts.update(WIDTH_EXTRAS)
    return sorted(ts)


def lean_keys():
    keys = set()
    for t in width_thresholds():
        for k in DELTAS512:
            for tag in "pcs":
                keys.add(f"w:{t}:{k}:{tag}")
    for w in DIRECTED_WIDTHS:
        for r in range(1, 17):
            for k in DELTAS512:
                for tag in "pcs":
                    keys.add(f"h:{w}:{40 + 36 * r}:{k}:{tag}")
    for n in DOMAIN_NAMES:
        for tag in "pcs":
            for kind in ("dw", "dh", "db"):
                keys.add(f"{kind}:{n}:{tag}")
    return keys



def expected_compare_counts():
    ts = len(width_thresholds())
    special = 7 + 4 + 7 + 21
    return {
        "witness": 1,
        "defaults": 2,
        "dense": 1200 * 4 * 3,
        "width_decisions": ts * 2 * 27,
        "height_decisions": len(DIRECTED_WIDTHS) * 16 * 27,
        "domain": special * 5 + 1,
        "hits": 18,
        "display": 18 * 2,
    }


def frac_to_f64(n, d):
    f = float(Fraction(n, d))
    if Fraction(f) != Fraction(n, d):
        raise Fail(f"{n}/{d} is not exactly binary64")
    return f


# ---- gates --------------------------------------------------------------------------------------


def gate_sources(run):
    """Static checks of the production source and the frozen fixture."""
    fixture = HERE / "fixture" / "layout.odin"
    if sha256(fixture) != FIXTURE_SHA:
        raise Fail("fixture digest mismatch")
    src = (PKG / "layout.odin").read_text()
    need = [
        'import layout "../../vendor/gekko/layout"',
        "layout.update(",
        "layout.view(",
        "layout.publication_make(",
        "math.floor(w)",
        "math.floor(h)",
    ]
    for n in need:
        if n not in src:
            raise Fail(f"production layout.odin lacks {n!r}")
    if src.count("math.floor(w)") != 1 or src.count("math.floor(h)") != 1:
        raise Fail("expected exactly one math.floor(w) and one math.floor(h) site")
    for bad in ("samples", "gekko/ui", "y += CELL_H + GAP", "x += cw + GAP", "context.allocator"):
        if bad in src:
            raise Fail(f"production layout.odin contains forbidden {bad!r}")
    if re.search(r"\b(make|new|append|delete|free)\(", src):
        raise Fail("production layout.odin allocates")
    for i, line in enumerate(src.splitlines(), 1):
        if re.match(r"^[A-Za-z_]\w*\s*:(?!:)", line):
            raise Fail(f"package-level state at layout.odin:{i}")
    siblings = sorted(PKG.glob("layout_gekko*_test.odin"))
    if not siblings:
        raise Fail("no layout_gekko*_test.odin siblings")
    for s in siblings:
        first = s.read_text().splitlines()[0]
        if first.strip() != "#+test":
            raise Fail(f"{s.name} must start with #+test")
    names = set()
    for s in siblings:
        names.update(re.findall(r"^(test_\w+) :: proc\(t: \^testing\.T\)", s.read_text(), re.M))
    missing = set(NEW_TESTS) - names
    extra = names - set(NEW_TESTS)
    if missing or extra:
        raise Fail(f"new test names differ: missing={sorted(missing)} extra={sorted(extra)}")
    run.stats["fixture_sha256"] = FIXTURE_SHA
    run.stats["production_sha256"] = sha256(PKG / "layout.odin")
    run.gate("sources", "PASS", f"fixture={FIXTURE_SHA[:12]} siblings={len(siblings)} tests={len(names)}")


def gate_deps(run):
    deps = run.evidence / "deps.json"
    run.command(
        "deps-build",
        mise(run, "odin", "build", "odin/drawing_window", "-build-mode:obj", f"-out:{run.evidence / 'entry.o'}",
             "-export-dependencies:json", f"-export-dependencies-file:{deps}"),
    )
    data = json.loads(deps.read_text())
    files = set()
    for item in data["source_files"]:
        p = item if isinstance(item, str) else item.get("path", "")
        files.add(os.path.realpath(p))
    root_real = os.path.realpath(ROOT)

    def rel(p):
        return os.path.relpath(p, root_real)

    rels = {rel(p) for p in files if p.startswith(root_real + os.sep)}
    for need in ("vendor/gekko/layout/layout.odin", "odin/drawing_window/layout.odin"):
        if need not in rels:
            raise Fail(f"dependency closure lacks {need}")
    for r in rels:
        for sub in FORBIDDEN_SUBTREES:
            if r == sub or r.startswith(sub + "/"):
                raise Fail(f"forbidden dependency {r}")
        if r.startswith("odin/drawing_window/") and r.endswith("_test.odin"):
            raise Fail(f"local test file in the production closure: {r}")
    upstream = sorted(r for r in rels if r.endswith("_test.odin"))
    (run.evidence / "upstream-untagged-tests.txt").write_text("\n".join(upstream) + "\n")
    run.stats["closure_files"] = len(rels)
    run.stats["upstream_untagged_tests"] = len(upstream)
    if upstream:
        raise Fail(f"test sources in production drawing dependencies: {upstream}")
    run.gate("dependencies", "PASS", f"closure={len(rels)} upstream_untagged_tests={len(upstream)}")


def lean_env(run, lean_root):
    env = dict(run.base_env)
    env["PATH"] = f"{lean_root}/bin:{env['PATH']}"
    env["RAVEN_TOOL_LEAN"] = f"{lean_root}/bin/lean"
    return env


def strip_lean_comments(text):
    text = re.sub(r"/-.*?-/", "", text, flags=re.S)
    return re.sub(r"--[^\n]*", "", text)


def gate_lean(run):
    code, out, _ = run.command("lean-root", ["mise", "where", "github:leanprover/lean4"])
    lean_root = Path(out.strip().splitlines()[-1]).resolve() if out.strip() else None
    if lean_root is None or not (lean_root / "bin" / "lean").exists():
        raise Fail("lean root missing or bin/lean not executable")
    lean = lean_root / "bin" / "lean"
    _, vout, _ = run.command("lean-version", [lean, "--version"])
    run.say(f"lean={lean} {vout.strip()}")
    if LEAN_VERSION not in vout:
        raise Fail(f"Lean version is not {LEAN_VERSION}: {vout.strip()}")
    env = lean_env(run, lean_root)

    run.command("raven-build", mise(run, "odin", "build", "vendor/raven/cli", f"-out:{run.bin / 'raven'}"))
    wd = run.evidence / "lean"
    wd.mkdir()
    adapter_src = HERE / "Adapter.lean"
    adapter = wd / "Adapter.lean"
    shutil.copyfile(adapter_src, adapter)
    if sha256(adapter) != sha256(adapter_src):
        raise Fail("staged Adapter.lean digest differs")
    olean = run.evidence / "olean"
    olean.mkdir()
    env["RAVEN_BUILD_ROOT"] = str(run.evidence / "raven")
    env["RAVEN_LEAN_SRC"] = "."
    env["RAVEN_LEAN_OLEAN"] = str(olean)
    env["LEAN_PATH"] = str(olean)
    text = adapter_src.read_text()
    code_only = strip_lean_comments(text)
    for bad in (r"\bsorry\b", r"\badmit\b", r"^\s*axiom\b", r"native_decide", r"implemented_by", r"@\[extern", r"csimp",
                r"\bunsafe\b", r"\bopaque\b"):
        if re.search(bad, code_only, re.M):
            raise Fail(f"Adapter.lean contains forbidden construct {bad}")
    for t in THEOREMS:
        if not re.search(rf"^theorem {t}\b", code_only, re.M):
            raise Fail(f"Adapter.lean lacks theorem {t}")
    pinned = ["env", f"PATH={env['PATH']}"]  # mise exec must not put another lean first
    run.command("lean-prove", mise(run, *pinned, run.bin / "raven", "lean", "prove", "Adapter.lean"), cwd=wd, env=env)
    run.command("lean-audit", mise(run, *pinned, run.bin / "raven", "lean", "audit", "Adapter.lean"), cwd=wd, env=env)
    run.command("lean-kernel-replay",
                mise(run, *pinned, run.bin / "raven", "lean", "audit-file", "axioms", "Adapter.lean"),
                cwd=wd, env=env)

    checked = wd / "Checked.lean"
    checked.write_text(text + "\n" + LEAN_EXAMPLES)
    _, cout, _ = run.command("lean-checked", [lean, "-DwarningAsError=true", "Checked.lean"], cwd=wd, env=env)
    seen = {}
    for m in re.finditer(r"'Adapter\.(\w+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", cout, re.S):
        axioms = set() if m.group(3) is None else {a.strip() for a in m.group(3).replace("\n", " ").split(",") if a.strip()}
        seen[m.group(1)] = axioms
    for t in THEOREMS:
        if t not in seen:
            raise Fail(f"no axiom report for {t}")
        if not seen[t] <= ALLOWED_AXIOMS:
            raise Fail(f"{t} depends on disallowed axioms {sorted(seen[t] - ALLOWED_AXIOMS)}")
    _, vecs, _ = run.command("lean-run", [lean, "-DwarningAsError=true", "--run", "Adapter.lean"], cwd=wd, env=env)
    (run.evidence / "vectors.lean.txt").write_text(vecs)
    run.stats["theorems"] = len(THEOREMS)
    run.gate("lean-proofs", "PASS", f"theorems={len(THEOREMS)} axioms={sorted(set().union(*seen.values()))}")
    return vecs


def parse_vectors(vecs):
    lines = vecs.splitlines()
    if not lines or not lines[0].startswith("HEADER|adapter-vectors|1|"):
        raise Fail("Lean vectors lack the header")
    if lines[0].split("|")[3] != str(DEN):
        raise Fail("unexpected vector denominator")
    if not lines[-1].startswith("END|"):
        raise Fail("Lean vectors are truncated (no END)")
    count = int(lines[-1].split("|")[1])
    rows = {}
    for line in lines[1:-1]:
        parts = line.split("|")
        key = parts[1]
        if key in rows:
            raise Fail(f"duplicate vector key {key}")
        rows[key] = parts
    expected = lean_keys()
    if set(rows) != expected:
        raise Fail(
            f"vector key set differs: missing={len(expected - set(rows))} extra={len(set(rows) - expected)}"
        )
    if count != len(rows):
        raise Fail(f"END count {count} != {len(rows)} vector rows")
    return rows


def directed_vector_checks(rows):
    """A few values known from the contract independently of the join."""

    def get(key):
        r = rows[key]
        return int(r[4]), int(r[5]), int(r[6]), int(r[7])

    rows_, status, bar, cv = get("w:1098:0:c")
    if (rows_, status, bar) != (1, 44, 76):
        raise Fail("Lean at width 1098 must give one row and toolbar 76")
    rows_, status, bar, _ = get("w:1098:0:p")
    # the predecessor of 1098 is at 1098 - 2^-42 from the center (key: p of the exact center)
    if rows_ != 2 or bar != 112:
        raise Fail("Lean just below 1098 must wrap Save onto row two")
    rows_, status, bar, cv = get("h:360:184:0:c")
    if (rows_, bar, cv) != (4, 184, 0):
        raise Fail("Lean at 360 x 184 must have four rows and an empty canvas")
    rows_, status, bar, cv = get("h:360:184:0:s")
    if cv != 1:
        raise Fail("Lean just above the canvas start must be positive")


def gate_native_tests(run):
    names = ",".join(f"emaki_drawing_window.{n}" for n in TESTS)
    for mode, flag in check_modes.select(("debug", "-debug"), ("speed", "-o:speed")):
        argv = mise(run,
            "odin", "test", "odin/drawing_window", "-vet", flag, f"-out:{run.bin / ('test-' + mode)}",
            "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true", f"-define:ODIN_TEST_NAMES={names}",
        )
        _, out, err = run.command(f"odin-test-{mode}", argv)
        text = out + "\n" + err
        if "No test found for the name:" in text:
            raise Fail(f"{mode}: an allowlisted test was not found")
        got = set()
        for m in re.finditer(r"\)\s*::\s*emaki_drawing_window\.(\w+)\s*$", text, re.M):
            got.add(m.group(1))
        if got != set(TESTS):
            raise Fail(f"{mode}: reported tests differ: missing={sorted(set(TESTS) - got)} extra={sorted(got - set(TESTS))}")
        m = re.search(r"Finished (\d+) tests?", text)
        if not m or int(m.group(1)) != len(TESTS):
            raise Fail(f"{mode}: expected 'Finished {len(TESTS)} tests'")
        run.stats[f"tests_{mode}"] = len(TESTS)
        run.gate(f"native-tests-{mode}", "PASS", f"tests={len(TESTS)} leak-tracking=on")


def stage_mirror(run, mirror_root):
    """<mirror>/fixture/layout.odin differs from the fixture only in line 2."""
    fixture_bytes = (HERE / "fixture" / "layout.odin").read_bytes()
    lines = fixture_bytes.split(b"\n")
    if lines[1].rstrip(b"\r") != b"package emaki_drawing_window":
        raise Fail("fixture line 2 is not the original package declaration")
    renamed = list(lines)
    nl = b"\r" if lines[1].endswith(b"\r") else b""
    renamed[1] = b"package emaki_drawing_window_ref" + nl
    (mirror_root / "fixture").mkdir(parents=True)
    staged = mirror_root / "fixture" / "layout.odin"
    staged.write_bytes(b"\n".join(renamed))
    back = staged.read_bytes().split(b"\n")
    back[1] = b"package emaki_drawing_window" + nl
    if b"\n".join(back) != fixture_bytes:
        raise Fail("staged mirror does not reverse to the fixture bytes")
    run.say(f"mirror fixture sha256={sha256(staged)} original={FIXTURE_SHA}")
    os.symlink(ROOT / "odin" / "drawing", mirror_root / "drawing")
    os.symlink(ROOT / "odin" / "drawing_input", mirror_root / "drawing_input")
    # drawing imports ../history_cursor. The compiler resolves that from whichever of the two
    # drawing paths it parses first, so the mirror needs the sibling too.
    os.symlink(ROOT / "odin" / "history_cursor", mirror_root / "history_cursor")
    (mirror_root / "driver").mkdir()
    shutil.copyfile(HERE / "compare" / "main.odin", mirror_root / "driver" / "main.odin")


def isolated_copy(run, name):
    """A copy of odin/ and vendor/ links so relative imports resolve as in the checkout."""
    base = run.evidence / name
    odin = base / "odin"
    odin.mkdir(parents=True)
    for entry in sorted((ROOT / "odin").iterdir()):
        if entry.name == "drawing_window":
            shutil.copytree(entry, odin / "drawing_window", symlinks=False)
        else:
            os.symlink(entry, odin / entry.name)
    os.symlink(ROOT / "vendor", base / "vendor")
    return base


def parse_compare(out, code, expect_pass=True):
    groups = {}
    for m in re.finditer(r"^GROUP name=(\w+) cases=(\d+) checks=(\d+) hit_checks=(\d+) mismatches=(\d+)$", out, re.M):
        groups[m.group(1)] = tuple(int(m.group(i)) for i in range(2, 6))
    total = re.search(r"^TOTAL groups=(\d+) cases=(\d+) mismatches=(\d+) display_resizes=(\d+) display_skipped=(\d+)$", out, re.M)
    end = re.search(r"^END compare (PASS|FAIL)$", out, re.M)
    first = re.search(r"^MISMATCH .*$", out, re.M)
    return groups, total, end, first


def gate_compare(run, binary, label):
    code, out, _ = run.command(f"compare-{label}", [binary, "compare"], expect=None)
    groups, total, end, _ = parse_compare(out, code)
    if code != 0 or not end or end.group(1) != "PASS" or not total or total.group(3) != "0":
        first = re.search(r"^MISMATCH .*$", out, re.M)
        raise Fail(f"frozen comparison {label} failed (exit {code}); first: {first.group(0) if first else 'none'}")
    want = expected_compare_counts()
    if set(groups) != set(want):
        raise Fail(f"compare groups differ: {sorted(set(groups) ^ set(want))}")
    for g, n in want.items():
        cases, checks, hits, mism = groups[g]
        if cases != n or mism != 0 or checks <= 0:
            raise Fail(f"group {g}: cases={cases} expected {n} checks={checks} mismatches={mism}")
    for g in ("witness", "defaults", "domain", "hits", "display"):
        if groups[g][2] <= 0:
            raise Fail(f"group {g} performed no hit checks")
    # 18 sizes x 2 scales, every one executed (refused sizes use a fresh host at scale 1).
    resizes, skipped = int(total.group(4)), int(total.group(5))
    if int(total.group(2)) != sum(want.values()) or skipped != 0 or resizes != 36:
        raise Fail(f"compare totals are incomplete: resizes={resizes} skipped={skipped}")
    seen = {}
    for m in re.finditer(r"^HEIGHT rows=(\d+) canvas_invalid=(\d+) canvas_valid=(\d+)$", out, re.M):
        seen[int(m.group(1))] = (int(m.group(2)), int(m.group(3)))
    reached = sorted(r for r, (a, b) in seen.items() if a > 0 or b > 0)
    if reached != REACHABLE_ROWS:
        raise Fail(f"reached height rows {reached} != {REACHABLE_ROWS}")
    for r in REACHABLE_ROWS:
        if seen[r][0] <= 0 or seen[r][1] <= 0:
            raise Fail(f"row {r} canvas start not exercised on both sides: {seen[r]}")
    run.stats[f"compare_{label}"] = {g: {"cases": v[0], "checks": v[1], "hits": v[2]} for g, v in groups.items()}
    run.gate(f"frozen-compare-{label}", "PASS",
             f"cases={total.group(2)} checks={sum(v[1] for v in groups.values())} hits={sum(v[2] for v in groups.values())}")


def gate_join(run, binary, rows):
    """Join the Lean vectors against actual production output, field for field."""
    cases = run.evidence / "vector-cases.txt"
    with open(cases, "w") as f:
        for key, parts in rows.items():
            n, h = int(parts[2]), int(parts[3])
            for v in (n, h):
                if v <= 0 and parts[0] == "V":
                    raise Fail("non-positive vector value")
            fw = frac_to_f64(n, DEN)
            fh = frac_to_f64(h, DEN)
            f.write(f"{key} {f64_bits(fw):016x} {f64_bits(fh):016x}\n")
    _, out, _ = run.command("vector-join-run", [binary, "vectors", cases])
    actual = {}
    pend = None
    for line in out.splitlines():
        if line.startswith("PEND|"):
            pend = int(line.split("|")[1])
        elif line.startswith("P|"):
            parts = line.split("|")
            if parts[1] in actual:
                raise Fail(f"duplicate actual row {parts[1]}")
            actual[parts[1]] = parts
    if pend != len(rows) or set(actual) != set(rows):
        raise Fail(f"actual vector rows incomplete: {len(actual)} of {len(rows)}")
    valid = invalid = cells_checked = 0
    join_sides = {}
    for key, lp in rows.items():
        ap = actual[key]
        if lp[0] == "I":
            if ap[2] != "invalid":
                raise Fail(f"{key}: Lean invalid but Odin valid")
            invalid += 1
            continue
        if ap[2] != "valid":
            raise Fail(f"{key}: Lean valid but Odin invalid")
        n, h = int(lp[2]), int(lp[3])
        rows_l, status_l, bar_l, cv_l, sp_l = (int(x) for x in lp[4:9])
        cells_l = lp[9].split(",")
        rows_a = int(ap[3])
        status_a, bar_a = float(ap[4]), float(ap[5])
        cv_a = int(ap[6])
        canvas_bits = int(ap[7], 16)
        status_w_bits = int(ap[8], 16)
        cells_a = ap[9].split(",")

        def bad(field, exp, act):
            raise Fail(f"join mismatch key={key} field={field} expected={exp} actual={act}")

        if rows_l != rows_a:
            bad("rows", rows_l, rows_a)
        if status_a != status_l:
            bad("status.y", status_l, status_a)
        if bar_a != bar_l:
            bad("toolbar_h", bar_l, bar_a)
        if cv_l != cv_a:
            bad("canvas_valid", cv_l, cv_a)
        if key.startswith("h:") and int(key.split(":")[2]) == 40 + 36 * rows_a:
            join_sides.setdefault(rows_a, set()).add(cv_a)
        diff = h - bar_l * DEN
        want_canvas = frac_to_f64(0, 1) if diff <= 0 else float(Fraction(diff, DEN))
        if canvas_bits != f64_bits(want_canvas):
            bad("canvas.h bits", f64_bits(want_canvas), canvas_bits)
        sdiff = n - 16 * DEN
        want_sw = 0.0 if sdiff <= 0 else float(Fraction(sdiff, DEN))
        if status_w_bits != f64_bits(want_sw):
            bad("status.w bits", f64_bits(want_sw), status_w_bits)
        if (sp_l == 1) != (want_sw > 0):
            bad("status positive", sp_l, want_sw > 0)
        if len(cells_l) != 16 or len(cells_a) != 16:
            bad("cell count", len(cells_l), len(cells_a))
        for i, (cl, ca) in enumerate(zip(cells_l, cells_a)):
            r_l, x_l, v_l = (int(t) for t in cl.split(":"))
            r_a, x_a, v_a = ca.split(":")
            if float(r_a) != r_l or float(x_a) != x_l or int(v_a) != v_l:
                bad(f"cell[{i}] row:x:visible", cl, ca)
            cells_checked += 1
        valid += 1
    if sorted(join_sides) != REACHABLE_ROWS or any(v != {0, 1} for v in join_sides.values()):
        raise Fail(f"Lean join does not exercise both canvas sides of every reachable row: {join_sides}")
    run.stats["vectors"] = {"valid": valid, "invalid": invalid, "cells": cells_checked}
    run.gate("lean-odin-join", "PASS", f"keys={len(rows)} valid={valid} invalid={invalid} cells={cells_checked}")


def gate_mutant(run, mirror_root):
    base = isolated_copy(run, "mutant")
    layout = base / "odin" / "drawing_window" / "layout.odin"
    orig = (PKG / "layout.odin").read_bytes()
    if orig.count(b"math.floor(w)") != 1:
        raise Fail("expected exactly one math.floor(w) site")
    mutated = orig.replace(b"math.floor(w)", b"math.ceil(w)")
    layout.write_bytes(mutated)
    diffs = [
        (a, b) for a, b in zip(orig.splitlines(), mutated.splitlines()) if a != b
    ]
    if len(diffs) != 1 or len(orig.splitlines()) != len(mutated.splitlines()):
        raise Fail("mutant differs from production by more than one line")
    for f in (PKG).rglob("*"):
        if f.is_file() and f.name != "layout.odin":
            cf = base / "odin" / "drawing_window" / f.relative_to(PKG)
            if cf.read_bytes() != f.read_bytes():
                raise Fail(f"mutant copy differs in {f.name}")
    exe = run.bin / "compare-mutant"
    run.command("build-mutant", mise(run, "odin", "build", mirror_root / "driver", f"-collection:prod={base / 'odin'}",
                                     "-o:" + check_modes.product(), f"-out:{exe}"))
    code, out, _ = run.command("run-mutant-witness", [exe, "witness"], expect=None)
    first = re.search(r"^MISMATCH .*$", out, re.M)
    if code != 1 or not first:
        raise Fail(f"mutant witness did not fail as required (exit {code})")
    want = (
        f"MISMATCH group=witness case=1 w={f64_bits(math.nextafter(1098.0, 0.0)):016x} "
        f"h={f64_bits(720.0):016x} field=cell.x index=15 expected={f64_bits(8.0):016x} actual={f64_bits(1036.0):016x}"
    )
    if first.group(0) != want:
        raise Fail(f"mutant witness mismatch record differs:\n  got  {first.group(0)}\n  want {want}")
    code, out, _ = run.command("run-mutant-compare", [exe, "compare"], expect=None)
    first = re.search(r"^MISMATCH .*$", out, re.M)
    end = re.search(r"^END compare (PASS|FAIL)$", out, re.M)
    if code != 1 or not first or not end or end.group(1) != "FAIL" or first.group(0) != want:
        raise Fail("mutant survived or failed for an unrelated reason in the full comparison")
    run.gate("semantic-mutant", "PASS", f"math.floor(w)->math.ceil(w) detected at {want.split(' w=')[1].split(' ')[0]}")
    gate_mutant_height(run, mirror_root)


def gate_mutant_height(run, mirror_root):
    """Second mutant: the residual canvas height loses its raw f64 height (h -> floor(h)).

    The viewport floor(h) site is output-equivalent (no returned field reads the viewport
    height), so ceil(h) there is not a valid mutant. The residual height must stay raw.
    """
    base = isolated_copy(run, "mutant-h")
    layout = base / "odin" / "drawing_window" / "layout.odin"
    orig = (PKG / "layout.odin").read_bytes()
    site = b"canvas_h := h - l.toolbar_h"
    if orig.count(site) != 1:
        raise Fail("expected exactly one canvas_h residual-height site")
    mutated = orig.replace(site, b"canvas_h := math.floor(h) - l.toolbar_h")
    layout.write_bytes(mutated)
    diffs = [(a, b) for a, b in zip(orig.splitlines(), mutated.splitlines()) if a != b]
    if len(diffs) != 1 or len(orig.splitlines()) != len(mutated.splitlines()):
        raise Fail("height mutant differs from production by more than one line")
    exe = run.bin / "compare-mutant-h"
    run.command("build-mutant-h", mise(run, "odin", "build", mirror_root / "driver", f"-collection:prod={base / 'odin'}",
                                       "-o:" + check_modes.product(), f"-out:{exe}"))
    code, out, _ = run.command("run-mutant-h-compare", [exe, "compare"], expect=None)
    first = re.search(r"^MISMATCH .*$", out, re.M)
    end = re.search(r"^END compare (PASS|FAIL)$", out, re.M)
    if code != 1 or not first or not end or end.group(1) != "FAIL":
        raise Fail("residual-height mutant survived the full comparison")
    run.gate("semantic-mutant-height", "PASS", f"canvas_h h->floor(h) detected: {first.group(0)[:120]}")


def main_checks(run):
    enabled = fault_controls.wanted("verify:drawing-layout", [
        ("width", PKG / "layout.odin", "math.floor(w)"),
        ("height", PKG / "layout.odin", "canvas_h := h - l.toolbar_h"),
    ])
    gate_sources(run)
    gate_deps(run)
    vecs = gate_lean(run)
    rows = parse_vectors(vecs)
    directed_vector_checks(rows)
    gate_native_tests(run)

    mirror = run.evidence / "mirror"
    mirror.mkdir()
    stage_mirror(run, mirror)
    clean = run.bin / "compare-clean"
    run.command("build-compare", mise(run, "odin", "build", mirror / "driver", f"-collection:prod={ROOT / 'odin'}",
                                      "-o:" + check_modes.product(), f"-out:{clean}"))
    gate_compare(run, clean, "checkout")
    gate_join(run, clean, rows)

    iso = isolated_copy(run, "clean-copy")
    iso_exe = run.bin / "compare-isolated"
    run.command("build-isolated", mise(run, "odin", "build", mirror / "driver", f"-collection:prod={iso / 'odin'}",
                                       "-o:" + check_modes.product(), f"-out:{iso_exe}"))
    gate_compare(run, iso_exe, "isolated")
    if enabled:
        gate_mutant(run, mirror)


def finalize(run, failure):
    status = 1 if failure else 0
    run.status = status
    run.say("")
    for name, st, detail in run.results:
        run.say(f"RESULT {name}: {st} {detail}".rstrip())
    run.say("STATS " + json.dumps(run.stats, sort_keys=True))
    if failure:
        run.say(f"FAILURE {failure}")
        run.say("Gates after the failure were not run and are unverified.")
    run.say(f"elapsed={time.time() - run.started:.1f}s")
    run.say(f"AGGREGATE EXIT {status}")
    run.log.close()


def publish(run):
    tmp = PUBLISHED.with_suffix(".tmp")
    tmp.write_text(f"log={run.log_path}\nstatus={run.status}\n")
    os.replace(tmp, PUBLISHED)


def main():
    global PUBLISHED
    PUBLISHED = raven_home.output_dir() / "drawing-layout-check.log"
    os.chdir(ROOT)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt()))
    prior = PUBLISHED.read_text() if PUBLISHED.exists() else None
    run = Run()
    failure = "check did not complete"
    try:
        run.say(f"prior published log: {prior!r}")
        prior_review = HERE / "design-review.md"
        run.say(f"design review present: {prior_review.exists()}")
        env = dict(os.environ)
        env["ODIN_BUILD_ROOT"] = str(run.evidence / "build")
        # Resolve the private root before anything else changes the environment.
        out = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], cwd=ROOT, env=env, capture_output=True,
                             text=True, check=True).stdout.strip().splitlines()[-1]
        build_root = Path(out)
        run.tmp = Path(tempfile.mkdtemp(prefix="run.", dir=build_root))
        for k in ("TMPDIR", "TMP", "TEMP"):
            env[k] = str(run.tmp)
        run.base_env = env
        run.say(f"evidence={run.evidence} build_root={build_root} tmp={run.tmp}")
        for tool in (["mise", "exec", "--", "odin", "version"],):
            _, o, _ = run.command("tool-version", tool)
            run.say(f"odin: {o.strip()}")
            if "dev-2026-12" not in o:
                raise Fail("Odin is not dev-2026-12")
        main_checks(run)
        failure = None
    except Fail as e:
        failure = str(e)
    except KeyboardInterrupt:
        failure = "interrupted"
    except Exception as e:  # fail closed on anything unexpected
        failure = f"unexpected {type(e).__name__}: {e}"
    finally:
        if run.tmp is not None:
            try:
                shutil.rmtree(run.tmp)
            except OSError as e:
                failure = failure or f"cleanup of {run.tmp} failed: {e}"
        finalize(run, failure)
        publish(run)
    print(f"drawing-layout check: {'PASS' if not failure else 'FAIL'}; log={run.log_path}")
    if failure:
        print(f"failure: {failure}")
    return 0 if not failure else 1


if __name__ == "__main__":
    sys.exit(main())
