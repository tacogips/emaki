"""Proof, comparison and native-test driver for odin/catalog_view.

Run from the repository root, after `mise run build:port-raven`:

    mise exec -- python -B tests/catalog-view/check.py

Stages (all foreground subprocesses, each with a numeric exit status and a complete log under a
fresh .raven/catalog-view-run.* directory, all failures fail closed):

  harness     exhaustive small scroll oracle and false-evidence controls
  tools       odin dev-2026-12, mise-resolved Lean 4.36.0, pinned .raven/raven, reference hashes
  audit       #+test on every test-only Odin source, production import allowlist
  lean        proof audit (no sorry/admit/axiom/unsafe/IO), `.raven/raven lean prove`, olean
              build with warnings as errors, executable oracle on the case set
  oracle      the SAME case set through the public Odin procedures (-vet), compared with the
              Lean output AND an independent Python reference, line by line
  controls    two numeric negative controls on a staged mirror: matching baseline first, then
              one mutation each, with the exact predicted difference set
  native      odin test of odin/catalog_view, debug -o:none and -o:speed, -vet, bounds checks,
              memory tracking and fail-on-bad-memory; expected test count from the sources
  pixels      independent RGBA probes in both modes and staged order and clipping controls
  consumer    external consumer built with -collection:emaki=odin -vet and run
  deps        .agents/skills/odin-package-design/scripts/deps.py closure check

NOT covered by this driver (see implementation.md, "Outstanding gaps"): Quint model and ITF
replay, deterministic gated-worker stale-completion traces, the
large-document work measurements as a gate, and the cache-pressure protection policy.
"""

import hashlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "tests" / "catalog-view"
PKG = ROOT / "odin" / "catalog_view"
RAVEN = ROOT / ".raven"
SEED = 12345
U32 = 0xFFFFFFFF
U64 = 0xFFFFFFFFFFFFFFFF
REFERENCE = {
    "catalog_grid.rs": "36c7c856620c6172cbe7cb91534e34e33d0b47846ade07403cf14c0e0bb15b62",
    "catalog_view.rs": "ea367f86df111a62a4b539b0d68f232c3c0485aace4c2950e690670d1cf3a0b6",
}
TEST_SOURCES = [
    PKG / "nav_test.odin",
    PKG / "view_test.odin",
    PKG / "regress_test.odin",
    PKG / "gpu_test.odin",
    HERE / "oracle" / "main.odin",
]
PRODUCTION_IMPORT_ALLOW = {
    "base:runtime", "core:math", "../page_catalog", "../page", "../pdf_cache", "../pdf_reader",
    "../../vendor/gekko/gpu",
}


class Fail(Exception):
    pass


def sha256(data):
    return hashlib.sha256(data).hexdigest()


class Gate:
    def __init__(self):
        RAVEN.mkdir(exist_ok=True)
        self.started = time.time()
        self.stages = []
        self.facts = {}
        self.evidence = Path(tempfile.mkdtemp(prefix="catalog-view-run.", dir=RAVEN))
        (self.evidence / "stages").mkdir()
        self.combined = open(self.evidence / "combined.log", "w", encoding="utf-8")
        self.env = os.environ.copy()
        self.scratch = None
        self.say(f"evidence: {self.evidence}")
        self.say(f"combined log: {self.evidence / 'combined.log'}")
        self.say(f"seed: {SEED}")

    def say(self, text):
        print(text, flush=True)
        self.combined.write(text + "\n")
        self.combined.flush()

    def run(self, name, argv, *, cwd=ROOT, ok=(0,), stdin_path=None, extra_env=None, timeout=1800):
        """One foreground command to its exit. Returns (rc, stdout, stderr)."""
        index = len(self.stages)
        log = self.evidence / "stages" / f"{index:03d}-{re.sub(r'[^A-Za-z0-9_.-]+', '_', name)}.log"
        env = dict(self.env)
        env.update(extra_env or {})
        record = {
            "name": name, "argv": [str(a) for a in argv], "cwd": str(cwd), "log": str(log),
            "env_extra": {k: str(v) for k, v in (extra_env or {}).items()},
            "stdin": str(stdin_path) if stdin_path else None, "status": "running",
        }
        self.stages.append(record)
        started = time.time()
        stdin = open(stdin_path, "rb") if stdin_path else subprocess.DEVNULL
        try:
            proc = subprocess.run([str(a) for a in argv], cwd=cwd, env=env, stdin=stdin,
                                  capture_output=True, timeout=timeout)
        except subprocess.TimeoutExpired as exc:
            record.update(status="timeout", exit=None)
            log.write_bytes(b"TIMEOUT\n" + (exc.stdout or b"") + b"\n--- stderr ---\n" + (exc.stderr or b""))
            raise Fail(f"{name}: timeout after {timeout}s")
        except OSError as exc:
            record.update(status="error", exit=None)
            log.write_text(f"cannot start: {exc}\n")
            raise Fail(f"{name}: cannot start {argv[0]}: {exc}")
        finally:
            if stdin_path:
                stdin.close()
        rc, out, err = proc.returncode, proc.stdout, proc.stderr
        log.write_bytes(f"$ {' '.join(record['argv'])}\n(cwd {cwd})\n".encode() + out +
                        b"\n--- stderr ---\n" + err + f"\nexit {rc}\n".encode())
        record.update(exit=rc, elapsed_s=round(time.time() - started, 3), status="ok" if rc in ok else "fail")
        self.say(f"stage {name}: exit {rc} log {log}")
        if rc not in ok:
            self.combined.write((out + b"\n" + err).decode("utf-8", "replace")[-2000:] + "\n")
            raise Fail(f"{name}: exit {rc}, expected {ok}")
        return rc, out.decode("utf-8", "replace"), err.decode("utf-8", "replace")

    def write_manifest(self, verdict, error):
        data = {"verdict": verdict, "error": error, "seed": SEED, "checkout": str(ROOT),
                "elapsed_s": round(time.time() - self.started, 3), "facts": self.facts, "stages": self.stages}
        path = self.evidence / "manifest.json"
        path.write_text(json.dumps(data, indent=2, sort_keys=True, default=str) + "\n")
        return path


# ---------------------------------------------------------------------------
# Independent reference (Python, written from the design, shares nothing with Odin or Lean)

def ref_window(start, stop, i, length):
    if start <= i < stop <= U32 and length == stop - start:
        return f"S {i - start}"
    return "N"


def ref_focus(start, stop, cols, focus, d):
    if not (cols > 0 and start <= focus < stop <= U32):
        return "N"
    n, i = stop - start, focus - start
    k = 1 if d in (0, 1) else cols
    j = max(0, i - k) if d in (0, 2) else min(n - 1, i + k)
    return f"S {start + j}"


def clamp(lo, hi, x):
    return min(hi, max(lo, x))


def ref_nearest(s, r, d, h, m, mutant=None):
    a, b = r * d, (r + 1) * d
    if mutant == "top":
        return clamp(0, m, a)
    lo = clamp(0, m, min(a, b - h))
    hi = clamp(0, m, max(a, b - h))
    return clamp(lo, hi, s)  # min hi (max lo s)


def dedupe(seq):
    seen, out = set(), []
    for x in seq:
        if x not in seen:
            seen.add(x)
            out.append(x)
    return out


def make_cases():
    """Returns (case lines, expected result text per case from the Python reference)."""
    cases = []
    for start in (0, 1, 7, 100, U32 - 5):
        for ln in (0, 1, 2, 5, 9):
            stop = min(start + ln, U32)
            ids = [x for x in (start - 1, start, start + 1, stop - 1, stop, stop + 1) if 0 <= x <= U32]
            lens = [stop - start, stop - start + 1, stop - start - 1, 0, U64]
            for i in dedupe(ids):
                for length in dedupe([x for x in lens if x >= 0]):
                    cases.append(f"W {start} {stop} {i} {length}")
    cases += ["W 10 5 7 0", "W 10 5 10 4294967291", "W 0 4294967295 4294967294 4294967295",
              "W 0 4294967295 0 4294967295", "W 3 4 3 1", "W 3 3 3 0"]
    for start in (0, 7, U32 - 20):
        for ln in (0, 1, 2, 5, 9, 20):
            stop = min(start + ln, U32)
            for cols in (0, 1, 2, 3, U32):
                for focus in dedupe([x for x in (start - 1, start, start + 1, stop - 2, stop - 1, stop) if 0 <= x <= U32]):
                    for d in range(4):
                        cases.append(f"F {start} {stop} {cols} {focus} {d}")
    cases += ["F 10 5 2 7 0", "F 10 5 2 10 3", "F 7 12 2 8 3", "F 7 12 2 10 3", "F 7 12 2 11 1", "F 7 12 2 11 2"]
    for d in (3, 24, 168):
        for h in (0, 3, 100, 200, 600):
            for rows in (1, 2, 3, 4):
                m = max(0, rows * d - h)
                for r in range(rows):
                    a, b = r * d, (r + 1) * d
                    for s in dedupe([-5, 0, a - 1, a, a + 1, b - h - 1, b - h, b - h + 1, m - 1, m, m + 1, m + 5]):
                        cases.append(f"N {s} {r} {d} {h} {m}")
    rng = random.Random(SEED)
    for _ in range(1500):
        start = rng.randrange(0, 50)
        stop = start + rng.randrange(0, 40)
        cases.append(f"W {start} {stop} {rng.randrange(0, 100)} {rng.choice([stop - start, rng.randrange(0, 60)])}")
        cases.append(f"F {start} {stop} {rng.randrange(0, 8)} {rng.randrange(0, 100)} {rng.randrange(4)}")
        d = rng.randrange(1, 300)
        h = rng.randrange(0, 700)
        rows = rng.randrange(1, 8)
        cases.append(f"N {rng.randrange(-50, rows * d + 50)} {rng.randrange(rows)} {d} {h} {max(0, rows * d - h)}")
    cases = dedupe(cases + list(DIRECTED) + snapshot_path()[0])
    return cases, {c: reference_of(c) for c in cases}


def reference_of(line, mutant=None):
    f = line.split()
    n = [int(x) for x in f[1:]]
    if f[0] == "W":
        if mutant == "span":
            start, stop, i, length = n
            base = ref_window(start, stop, i, length)
            if base == "N":
                return base
            return f"S {i}" if i < stop - start else "N"
        return ref_window(*n)
    if f[0] == "F":
        return ref_focus(*n)
    return str(ref_nearest(*n, mutant=mutant))


DIRECTED = {
    "N 0 1 168 200 304": "136",   # Down from page 8 reaches 10 at 136
    "N 136 2 168 200 304": "304",  # then 11 at 304
    "N 304 1 168 200 304": "168",  # Up reaches 9 at 168
    "W 7 12 8 5": "S 1",
    "W 7 12 12 5": "N",
    "F 7 12 2 8 3": "S 10",
    "F 7 12 2 11 1": "S 11",
    "F 7 12 2 10 3": "S 11",
    # The local focus plus columns exceeds u32; arithmetic must widen before
    # saturating to the last page, including for a nonzero range start.
    "F 0 4294967295 4294967295 4294967294 3": "S 4294967294",
    "F 7 4294967295 4294967295 4294967293 3": "S 4294967294",
    "F 7 4294967295 4294967295 4294967293 2": "S 7",
}


def parse_results(text, name):
    out = {}
    for line in text.splitlines():
        if not line.strip():
            continue
        key, sep, val = line.partition(" = ")
        if (not sep or key in out or
                not re.fullmatch(r"W (?:\d+ ){3}\d+|F (?:\d+ ){4}\d+|N -?\d+ \d+ \d+ \d+ \d+", key) or
                not re.fullmatch(r"(?:N|S \d+)" if key.startswith(("W ", "F ")) else r"\d+", val)):
            raise Fail(f"{name}: malformed or duplicate result line {line!r}")
        out[key] = val
    return out


def require_same(cases, expected, got, name):
    if not cases or len(cases) != len(set(cases)):
        raise Fail(f"{name}: case set is empty or contains duplicates")
    if set(expected) != set(cases):
        raise Fail(f"{name}: expected result set differs from the case set")
    if set(got) != set(cases):
        raise Fail(f"{name}: result set differs from the case set (echo mismatch, "
                   f"{len(set(got) ^ set(cases))} differing keys)")
    if list(got) != list(cases):
        raise Fail(f"{name}: case order changed")
    bad = [(c, expected[c], got[c]) for c in cases if got.get(c) != expected[c]]
    if bad:
        c, want, have = bad[0]
        raise Fail(f"{name}: {len(bad)} mismatches, first {c!r}: expected {want!r}, got {have!r}")


# ---------------------------------------------------------------------------
# Stages

def stage_tools(g):
    cli = RAVEN / "raven"
    if not (cli.is_file() and os.access(cli, os.X_OK)):
        raise Fail(".raven/raven is missing: run `mise run build:port-raven` first")
    g.facts["raven_sha256"] = sha256(cli.read_bytes())
    _, out, err = g.run("version-odin", ["odin", "version"])
    if "dev-2026-12" not in out + err:
        raise Fail(f"Odin is not dev-2026-12: {out.strip()}")
    g.facts["odin"] = (out + err).strip()
    _, out, _ = g.run("which-lean", ["mise", "which", "lean"])
    lean = Path(out.strip())
    if not (lean.is_file() and os.access(lean, os.X_OK)):
        raise Fail(f"mise did not resolve an executable lean: {out.strip()!r}")
    g.env["PATH"] = str(lean.parent) + os.pathsep + g.env.get("PATH", "")
    _, out, err = g.run("version-lean", [lean, "--version"])
    if "4.36.0" not in out + err:
        raise Fail(f"Lean is not the pinned 4.36.0: {(out + err).strip()}")
    g.facts["lean"] = (out + err).strip()
    ref = RAVEN / "reference" / "page-catalog"
    for name, want in REFERENCE.items():
        have = sha256((ref / name).read_bytes())
        if have != want:
            raise Fail(f"{name}: sha256 {have} differs from the approved {want}")
    g.facts["reference_sha256"] = REFERENCE
    _, out, _ = g.run("odin-paths", [sys.executable, "-B", "scripts/odin_paths.py"])
    root = Path(out.strip())
    if not root.is_dir():
        raise Fail(f"build root is not a directory: {root}")
    g.scratch = Path(tempfile.mkdtemp(prefix="run.", dir=root))
    for key in ("TMPDIR", "TMP", "TEMP"):
        g.env[key] = str(g.scratch)
    g.facts["scratch"] = str(g.scratch)


def strip_comments_odin(text, *, mask_literals=False):
    # Odin block comments nest. Preserve line boundaries and quoted literals so
    # comment markers inside strings cannot hide declarations from the audit.
    out = []
    i = 0
    depth = 0
    quote = None
    while i < len(text):
        pair = text[i:i + 2]
        c = text[i]
        if depth:
            if pair == "/*":
                depth += 1
                out.extend("  ")
                i += 2
            elif pair == "*/":
                depth -= 1
                out.extend("  ")
                i += 2
            else:
                out.append("\n" if c == "\n" else " ")
                i += 1
        elif quote:
            out.append("\n" if c == "\n" else " " if mask_literals else c)
            i += 1
            if c == "\\" and quote != "`" and i < len(text):
                out.append("\n" if text[i] == "\n" else " " if mask_literals else text[i])
                i += 1
            elif c == quote:
                quote = None
        elif pair == "/*":
            depth = 1
            out.extend("  ")
            i += 2
        elif pair == "//":
            end = text.find("\n", i)
            end = len(text) if end < 0 else end
            out.extend(" " * (end - i))
            i = end
        else:
            out.append(" " if mask_literals and c in ('"', "'", "`") else c)
            i += 1
            if c in ('"', "'", "`"):
                quote = c
    if depth:
        raise Fail("unterminated Odin block comment")
    if quote:
        raise Fail("unterminated Odin literal")
    return "".join(out)


def stage_audit(g):
    actual = set(PKG.glob("*_test.odin"))
    declared = {p for p in TEST_SOURCES if p.parent == PKG}
    if actual != declared:
        raise Fail(f"native test source inventory differs: {sorted(str(p) for p in actual ^ declared)}")
    # Drivers staged as executables are also test-only, even when their names do
    # not end in _test.odin. Detect new drivers instead of silently shipping one.
    for path in HERE.rglob("*.odin"):
        if path == HERE / "consumer" / "main.odin":
            continue  # The deliberately production-style external consumer.
        lines = path.read_text().splitlines()
        if not lines or lines[0].strip() != "#+test":
            raise Fail(f"{path.relative_to(ROOT)} must start with #+test")
    for path in TEST_SOURCES:
        lines = path.read_text().splitlines()
        if not lines or lines[0].strip() != "#+test":
            raise Fail(f"{path.relative_to(ROOT)} must start with #+test")
        if path.name != "nav_test.odin" and (len(lines) < 2 or lines[1].strip() != "#+build darwin"):
            raise Fail(f"{path.relative_to(ROOT)} lost its darwin guard")
    prod = [p for p in PKG.glob("*.odin") if not p.name.endswith("_test.odin")]
    if {p.name for p in prod} != {"nav.odin", "view.odin"}:
        raise Fail(f"unexpected production sources: {sorted(p.name for p in prod)}")
    for path in prod:
        code = strip_comments_odin(path.read_text())
        for imp in re.findall(r'^[ \t]*import[ \t]+(?:\w+[ \t]+)?"([^"]+)"', code, flags=re.M):
            if imp not in PRODUCTION_IMPORT_ALLOW:
                raise Fail(f"{path.name} imports {imp!r}, outside the allowlist")
        for banned in ("foreign ", "vendor/gekko/window", "gputest", "page_images", "core:sys/darwin"):
            if banned in code:
                raise Fail(f"{path.name} contains {banned!r}")
    g.facts["production_sources"] = sorted(p.name for p in prod)
    g.facts["test_sources"] = [str(p.relative_to(ROOT)) for p in TEST_SOURCES]


def stage_lean(g, cases_path):
    proofs = HERE / "proofs"
    text = (proofs / "Verified.lean").read_text()
    code = re.sub(r"--[^\n]*", "", re.sub(r"/-.*?-/", "", text, flags=re.S))
    if re.search(r"\b(sorry|admit|axiom|unsafe|native_decide|implemented_by|extern)\b|\bIO\b", code):
        raise Fail("Verified.lean uses sorry, admit, axiom, unsafe, native_decide, extern or IO")
    g.facts["lean_theorems"] = len(re.findall(r"^theorem\s", code, re.M))
    olean = g.evidence / "olean"
    olean.mkdir()
    env = {"RAVEN_LEAN_OLEAN": str(olean), "LEAN_PATH": str(olean)}
    g.run("lean-prove", [RAVEN / "raven", "lean", "prove", "tests/catalog-view/proofs/Verified.lean"], extra_env=env)
    g.run("lean-olean", ["lean", "--root=tests/catalog-view/proofs", "-DwarningAsError=true", "-o",
                         olean / "Verified.olean", "tests/catalog-view/proofs/Verified.lean"], extra_env=env)
    _, out, _ = g.run("lean-oracle", ["lean", "--run", "tests/catalog-view/proofs/Oracle.lean"],
                      stdin_path=cases_path, extra_env=env)
    return parse_results(out, "lean-oracle")


def build_oracle(g, tag, root, drv, binary, nav, *, production_alias=False):
    root = root.resolve()
    driver = drv / "main.odin"
    staged = root / "odin/catalog_view/nav.odin"
    expected_staged = (PKG / "nav.odin").resolve() if production_alias else staged
    if drv.resolve().parents[2] != root or staged.resolve() != expected_staged or driver.resolve() != driver:
        raise Fail(f"{tag}: noncanonical driver or implementation")
    original = (HERE / "oracle/main.odin").read_bytes()
    if not original.startswith(b"#+test\n"):
        raise Fail("missing test guard on oracle")
    required = {driver: original.split(b"\n", 1)[1], expected_staged: nav.encode()}
    if root != ROOT and not production_alias:
        for package in ("page", "page_catalog"):
            for path in (ROOT / "odin" / package).glob("*.odin"):
                if not path.name.endswith("_test.odin"):
                    required[root / path.relative_to(ROOT)] = path.read_bytes()
        for path, content in required.items():
            if path.resolve() != path or path.read_bytes() != content:
                raise Fail(f"{tag}: wrong staged source {path}")
            path.chmod(0o444)
    report = g.evidence / f"{tag}-deps.json"
    g.run(f"{tag}-build", ["odin", "build", drv, "-vet", "-o:speed", f"-out:{binary}",
                           "-export-dependencies:json", f"-export-dependencies-file:{report}"])
    files = {Path(name).resolve() for name in json.loads(report.read_text())["source_files"]}
    if not required.keys() <= files:
        raise Fail(f"{tag}: missing compiled sources {required.keys() - files}")
    if root != ROOT and not production_alias:
        mixed = {p for p in files if p.is_relative_to(ROOT) and p not in required}
        if mixed:
            raise Fail(f"{tag}: mixed dependencies {mixed}")
    for path, content in required.items():
        if path.read_bytes() != content:
            raise Fail(f"{tag}: compiled source changed {path}")
    g.facts[f"{tag}_digests"] = {str(path): sha256(data) for path, data in required.items()}


def validate_oracle_alias(root, driver, package, vendor):
    """Require the staged import to resolve to this checkout, even through .raven."""
    root, driver, package = root.resolve(), driver.resolve(), package.resolve()
    if driver.parents[2] != root or (driver / "../../../odin/catalog_view").resolve() != package:
        raise Fail("staged oracle does not resolve to the checkout package")
    if (root / "vendor").resolve() != vendor.resolve():
        raise Fail("staged oracle does not resolve to the checkout vendor tree")


def stage_oracle(g, cases_path):
    """Stage a driver under .raven with imports bound to the real checkout."""
    run = Path(tempfile.mkdtemp(prefix="catalog-view-oracle.", dir=RAVEN)).resolve()
    (run / "odin").symlink_to(ROOT / "odin", target_is_directory=True)
    # Relative imports may resolve through the lexical staged package path.
    (run / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    drv = run / "x" / "y" / "oracle"
    drv.mkdir(parents=True)
    src = (HERE / "oracle" / "main.odin").read_text().splitlines(keepends=True)
    if src[0].strip() != "#+test":
        raise Fail("oracle/main.odin lost #+test")
    (drv / "main.odin").write_text("".join(src[1:]))
    validate_oracle_alias(run, drv, PKG, ROOT / "vendor")
    binary = run / "oracle.bin"
    build_oracle(g, "oracle", run, drv, binary, (PKG / "nav.odin").read_text(),
                 production_alias=True)
    g.facts["oracle_staged_sha256"] = sha256((drv / "main.odin").read_bytes())
    _, out, _ = g.run("oracle-run", [binary, "run", cases_path])
    return parse_results(out, "odin-oracle")


def stage_controls(g, cases, expected, clean):
    """Matching baseline on a staged mirror, then one mutation at a time with an exact diff."""
    mirror = Path(tempfile.mkdtemp(prefix="catalog-view-mirror.", dir=RAVEN)).resolve()
    for sub in ("odin/page", "odin/page_catalog"):
        shutil.copytree(ROOT / sub, mirror / sub, ignore=shutil.ignore_patterns("*_test.odin", "*.md", "*.py", "*.lean", "*.qnt"))
    cases_path = g.evidence / "cases.txt"
    driver_src = (HERE / "oracle" / "main.odin").read_text().splitlines(keepends=True)[1:]
    nav = (PKG / "nav.odin").read_text()
    mutants = {
        "top": ("return min(max(s, lo), hi)", "return min(max(a, 0), max_scroll)"),
        "span": ("off := u64(id - span.start)", "off := u64(id)"),
    }

    def build(tag, nav_text, kinds):
        root = mirror / tag
        shutil.copytree(mirror / "odin", root / "odin")
        (root / "odin" / "catalog_view").mkdir()
        (root / "odin" / "catalog_view" / "nav.odin").write_text(nav_text)
        drv = root / "x" / "y" / "oracle"
        drv.mkdir(parents=True)
        # The mirror package has no view.odin, so only the nav cases are meaningful.
        (drv / "main.odin").write_text("".join(driver_src))
        binary = root / "oracle.bin"
        build_oracle(g, f"control-{tag}", root, drv, binary, nav_text)
        sub = g.evidence / f"cases-{tag}.txt"
        sub.write_text("\n".join(c for c in cases if c[0] in kinds) + "\n")
        _, out, _ = g.run(f"control-{tag}-run", [binary, "run", sub])
        result = parse_results(out, tag)
        subset = [c for c in cases if c[0] in kinds]
        if list(result) != subset:
            raise Fail(f"{tag}: incomplete, reordered or surplus result rows")
        return result, subset

    base, subset = build("baseline", nav, "WFN")
    require_same(subset, clean, base, "mirror-baseline")
    g.facts["control_baseline_cases"] = len(subset)
    for name, (old, new) in mutants.items():
        if nav.count(old) != 1:
            raise Fail(f"mutation {name}: anchor {old!r} is not unique in nav.odin")
        got, subset = build(name, nav.replace(old, new), "WFN")
        if set(got) != set(subset):
            raise Fail(f"mutation {name}: output case set differs from input")
        predicted = {c for c in subset if reference_of(c, mutant=name) != expected[c]}
        observed = {c for c in subset if got[c] != clean[c]}
        want = {c: reference_of(c, mutant=name) for c in subset}
        if not predicted:
            raise Fail(f"mutation {name}: the predicted difference set is empty (false positive control)")
        if observed != predicted:
            raise Fail(f"mutation {name}: observed {len(observed)} differences, predicted {len(predicted)}")
        for c in subset:
            if got[c] != want[c]:
                raise Fail(f"mutation {name}: {c!r} gave {got[c]!r}, predicted {want[c]!r}")
        g.facts[f"control_{name}_differences"] = len(predicted)


    restored, subset = build("restored", nav, "WFN")
    require_same(subset, clean, restored, "restored")


def snapshot_path(oracle=None):
    # Construct all queries first using the independent reference. After the
    # Lean comparison, rebuild the path using only the verified answer table.
    queries, snapshots = [], []
    focus, scroll = 7, 0
    def query(case):
        queries.append(case)
        return reference_of(case) if oracle is None else oracle[case]

    for cols, height in [(2, 200), (1, 112), (2, 168), (2, 504)]:
        limit = max(0, ((5 + cols - 1) // cols) * 168 - height)
        scroll = min(scroll, limit)
        for op in (-1, 1, 3, 3, 1, 2, 0, 2, 2, 3):
            if op != -1:
                result = query(f"F 7 12 {cols} {focus} {op}")
                focus = int(result.split()[1])
                row = (focus - 7) // cols
                scroll = int(query(f"N {scroll} {row} 168 {height} {limit}"))
            snapshots.append(f"CATALOG_STATE {cols} {height} {op} {focus} {scroll} {limit}")
    return queries, snapshots


def check_snapshots(text, lean, mode):
    _, expected = snapshot_path(lean)
    observed = [line for line in text.splitlines() if line.startswith("CATALOG_STATE ")]
    if len(observed) != len(expected):
        raise Fail(f"{mode}: {len(observed)} snapshots, expected {len(expected)}")
    for index, (actual, want) in enumerate(zip(observed, expected)):
        if actual != want:
            raise Fail(f"{mode}: snapshot {index} expected {want}, got {actual}")
    return len(observed)


def validate_native_output(text, expected, label):
    if re.search(r"^\s*\[(?:ERROR|FATAL)\](?:\s|$)", text, re.M):
        raise Fail(f"{label}: test runner reported an error")
    if not re.search(r"^\[INFO \] --- \[[^\]\n]+\] Memory tracking is enabled\. Tests will log their memory usage if there's an issue\.$", text, re.M):
        raise Fail(f"{label}: memory tracking was not confirmed by the test runner")
    if not re.search(r"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+ \S+\[\d+:\d+\] Metal API Validation Enabled$", text, re.M):
        raise Fail(f"{label}: Metal validation was not confirmed")
    summaries = re.findall(r"^Finished (\d+) tests? in [^\n]+\. All tests were successful\.$", text, re.M)
    if len(summaries) != 1 or int(summaries[0]) != expected:
        raise Fail(f"{label}: expected one successful summary for {expected} tests, got {summaries}")
    if len(re.findall(r"^Finished \d+ tests? in ", text, re.M)) != 1:
        raise Fail(f"{label}: contradictory or duplicate test summaries")
    if re.search(r"\b(skipped|ignored)\b", text, re.I):
        raise Fail(f"{label}: skipped or ignored tests reported")
    return int(summaries[0])


def native_test_inventory(sources, gpu_source):
    """Count live declarations and require both named capture tests."""
    cleaned = [strip_comments_odin(source, mask_literals=True) for source in sources]
    names = [name for source in cleaned for name in re.findall(
        r"^@\(test\)\s*([A-Za-z_][A-Za-z_0-9]*)\s*::\s*proc\b", source, re.M)]
    markers = sum(len(re.findall(r"^@\(test\)", source, re.M)) for source in cleaned)
    if len(names) != markers or len(names) != len(set(names)):
        raise Fail("native test declarations are malformed or duplicated")
    expected = len(names)
    if expected < 10:
        raise Fail(f"only {expected} native tests found")
    gpu_source = strip_comments_odin(gpu_source, mask_literals=True)
    if gpu_source not in cleaned:
        raise Fail("GPU test source is absent from native test inventory")
    for name in ("test_gpu_pixels_1x", "test_gpu_pixels_2x"):
        if not re.search(r"^@\(test\)\s*" + name + r"\s*::\s*proc\b", gpu_source, re.M):
            raise Fail(f"required GPU test {name} is missing")
    return expected


def require_withdrawal_regressions(source):
    """Keep the previously failing shared-deferral cases in the native suite."""
    code = strip_comments_odin(source, mask_literals=True)
    for name in (
        "test_empty_clip_withdraws_exclusive_demand_under_peer_deferral",
        "test_empty_range_withdraws_under_shared_deferral",
        "test_hidden_catalog_withdraws_exclusive_demand_under_peer_deferral",
        "test_nonempty_range_withdraws_exclusive_demand_under_peer_deferral",
        "test_card_resize_withdraws_old_window",
        "test_clip_change_withdraws_old_window",
        "test_dormant_geometry_joins_only_current_pending_key",
        "test_empty_window_removes_dormant_keys_without_disabling_consumer",
        "test_quiescent_catalog_redraw_preserves_reader_age",
    ):
        match = re.search(r"^@\(test\)\s*" + name + r"\s*::\s*proc\s*\([^)]*\)\s*\{", code, re.M)
        if not match:
            raise Fail(f"required shared-deferral regression {name} is missing")
        depth, end = 1, match.end()
        while end < len(code) and depth:
            depth += (code[end] == "{") - (code[end] == "}")
            end += 1
        body = code[match.end():end - 1]
        # A literal true assertion cannot detect a regression. Ignore it when
        # deciding whether the retained case contains any assertion at all.
        body = re.sub(r"\btesting\s*\.\s*expect\s*\(\s*t\s*,\s*true\s*(?=[,)])", "", body)
        # Equal boolean literals cannot detect a regression either.
        body = re.sub(r"\btesting\s*\.\s*expect_value\s*\(\s*t\s*,\s*(true|false)\s*,\s*\1\s*(?=[,)])", "", body)
        if depth or not re.search(r"\btesting\s*\.\s*expect(?:_value)?\s*\(", body):
            raise Fail(f"required shared-deferral regression {name} has no live assertion")


def stage_native(g, lean):
    import pixels
    import pixel_controls

    sources = [p for p in TEST_SOURCES if p.parent == PKG]
    require_withdrawal_regressions((PKG / "regress_test.odin").read_text())
    expected = native_test_inventory([p.read_text() for p in sources],
                                     (PKG / "gpu_test.odin").read_text())
    g.facts["native_tests_expected"] = expected
    for mode in ("none", "speed"):
        folder = g.evidence / f"pixels-{mode}"
        folder.mkdir()
        out_bin = g.evidence / f"catalog_view_{mode}.test"
        _, out, err = g.run(f"native-{mode}", [
            "odin", "test", PKG, "-vet", "-debug", f"-o:{mode}", "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{out_bin}"],
            extra_env={"MTL_DEBUG_LAYER": "1", "CATALOG_PIXELS": str(folder)})
        g.facts[f"native_{mode}_tests"] = validate_native_output(out + err, expected, f"native-{mode}")
        g.facts[f"snapshots_{mode}"] = check_snapshots(out + err, lean, mode)
        g.facts[f"pixels_{mode}"] = pixels.verify(folder)
    pixel_controls.exercise(g, ROOT, validate_native_output)


def stage_consumer(g):
    run = Path(tempfile.mkdtemp(prefix="catalog-view-consumer.", dir=RAVEN))
    binary = run / "consumer"
    g.run("consumer-build", ["odin", "build", "tests/catalog-view/consumer", "-vet", "-collection:emaki=odin",
                             f"-out:{binary}"])
    _, out, _ = g.run("consumer-run", [binary])
    validate_consumer_output(out)
    g.facts["consumer_output"] = out.strip().splitlines()
    _, links, _ = g.run("consumer-linked-libraries", ["otool", "-L", binary])
    g.facts["consumer_linked_libraries"] = validate_linked_libraries(links, binary)


def validate_consumer_output(output):
    """Require exactly one complete success marker as the final output line."""
    lines = output.splitlines()
    if not lines or lines[-1] != "consumer: ok" or lines.count("consumer: ok") != 1:
        raise Fail("consumer did not finish with exactly one success marker")


def validate_linked_libraries(output, binary):
    """Require actual system library evidence from the external executable."""
    lines = output.splitlines()
    if not lines or lines[0] != f"{binary}:":
        raise Fail("otool output has the wrong executable header")
    libraries = []
    for line in lines[1:]:
        match = re.fullmatch(r"\s*(\S+) \(compatibility version [^,]+, current version [^)]+\)\s*", line)
        if not match:
            raise Fail(f"malformed otool library entry: {line!r}")
        path = match.group(1)
        if (not path.startswith(("/usr/lib/", "/System/Library/")) or
                os.path.normpath(path) != path):
            raise Fail(f"unexpected linked library: {path}")
        libraries.append(path)
    if not libraries or len(libraries) != len(set(libraries)):
        raise Fail("otool output has no libraries or duplicate libraries")
    return libraries


def validate_closure(out):
    """Reject missing, duplicate, or noncanonical dependency evidence."""
    dirs = [line.strip() for line in out.splitlines() if line.strip()]
    allowed = {"odin/catalog_view", "odin/page_catalog", "odin/page", "odin/pdf_reader", "odin/pdf_cache",
               "odin/pdf_viewport", "odin/heightmap", "vendor/gekko/gpu", "vendor/gekko/images",
               "vendor/gekko/paths", "vendor/gekko/text", "vendor/gekko/metal"}
    required = {"odin/catalog_view", "odin/page_catalog", "odin/page", "odin/pdf_reader", "odin/pdf_cache",
                "vendor/gekko/gpu", "vendor/gekko/images", "vendor/gekko/paths", "vendor/gekko/text"}
    if len(dirs) != len(set(dirs)):
        raise Fail("production closure contains duplicate directories")
    missing = required - set(dirs)
    if missing:
        raise Fail(f"production closure is missing required directories: {sorted(missing)}")
    for d in dirs:
        if d not in allowed:
            raise Fail(f"production closure contains {d}")
        path = ROOT / d
        if not path.is_dir() or not path.resolve().is_relative_to(ROOT.resolve()):
            raise Fail(f"production closure directory escapes checkout or is missing: {d}")
    return dirs


def validate_source_export(report, closure, root=ROOT, compiler_root=None):
    """Validate the compiler's individual local sources, including symlinks."""
    try:
        data = json.loads(report)
        files = data["source_files"]
    except (ValueError, KeyError, TypeError) as exc:
        raise Fail(f"invalid compiler source export: {exc}") from exc
    if not isinstance(files, list) or not files or any(not isinstance(f, str) or not f for f in files):
        raise Fail("compiler source export has no valid sources")
    lexical_root = Path(os.path.abspath(root))
    root = lexical_root.resolve()
    seen = set()
    external_seen = set()
    local_dirs = set()
    for name in files:
        path = Path(name)
        if not path.is_absolute():
            path = root / path
        lexical = Path(os.path.abspath(path))
        resolved = lexical.resolve()
        # Resolve each ancestor so alternate checkout aliases still identify
        # escapes through either a file or an intermediate directory symlink.
        through_checkout = any(p.resolve().is_relative_to(root) for p in lexical.parents)
        if (lexical.is_relative_to(lexical_root) or lexical.is_relative_to(root) or
                through_checkout) and not resolved.is_relative_to(root):
            raise Fail(f"compiler source symlink escapes checkout: {name}")
        if not resolved.is_relative_to(root):
            if not resolved.is_file() or resolved.suffix != ".odin":
                raise Fail(f"invalid external compiler source: {name}")
            if compiler_root is None or not resolved.is_relative_to(Path(compiler_root).resolve()):
                raise Fail(f"external compiler source outside Odin root: {name}")
            if resolved in external_seen:
                raise Fail(f"duplicate external compiler source: {name}")
            external_seen.add(resolved)
            continue  # Compiler and standard-library sources.
        if not resolved.is_file() or resolved.suffix != ".odin":
            raise Fail(f"invalid local compiler source: {name}")
        if resolved in seen:
            raise Fail(f"duplicate local compiler source: {name}")
        seen.add(resolved)
        rel = resolved.relative_to(root)
        local_dirs.add(str(rel.parent))
        if resolved.name.endswith("_test.odin") or re.search(
                r"(?m)^\s*#\+test\s*$", resolved.read_text()):
            raise Fail(f"test source in production export: {rel}")
    if not seen or local_dirs != set(closure):
        raise Fail(f"compiler source directories differ from dependency closure: {sorted(local_dirs ^ set(closure))}")
    return sorted(str(p.relative_to(root)) for p in seen)


def stage_deps(g):
    args = ["odin/catalog_view"]
    for d in ("odin/page_catalog", "odin/page", "odin/pdf_reader", "odin/pdf_cache", "vendor/gekko/gpu",
              "vendor/gekko/images", "vendor/gekko/paths", "vendor/gekko/text"):
        args += ["--require", d]
    for d in ("vendor/gekko/window", "vendor/gekko/gputest", "odin/page_images", "tests"):
        args += ["--forbid", d]
    args += ["--forbid-tests-under", "odin"]
    _, out, _ = g.run("deps", [sys.executable, "-B", ".agents/skills/odin-package-design/scripts/deps.py", *args])
    closure = validate_closure(out)
    g.facts["production_closure"] = closure
    report = g.evidence / "production-sources.json"
    g.run("deps-source-export", ["odin", "build", "odin/catalog_view", "-build-mode:obj",
          "-no-entry-point", f"-out:{g.evidence / 'production.o'}", "-export-dependencies:json",
          f"-export-dependencies-file:{report}"])
    _, odin_root, _ = g.run("deps-odin-root", ["odin", "root"])
    compiler_root = Path(odin_root.strip())
    if not compiler_root.is_absolute() or not compiler_root.is_dir():
        raise Fail(f"invalid Odin root: {odin_root!r}")
    g.facts["production_sources_compiler"] = validate_source_export(
        report.read_text(), closure, compiler_root=compiler_root)


def main():
    g = Gate()
    verdict, error = "fail", None
    try:
        g.run("harness-selftest", [sys.executable, "-B", "tests/catalog-view/test_gate.py"])
        stage_tools(g)
        stage_audit(g)
        cases, expected = make_cases()
        for line, want in DIRECTED.items():
            if line not in expected or expected[line] != want:
                raise Fail(f"directed case {line!r}: reference {expected.get(line)!r}, literal {want!r}")
        kinds = {k: sum(1 for c in cases if c[0] == k) for k in "WFN"}
        for k, n in kinds.items():
            if n < 100:
                raise Fail(f"too few {k} cases: {n}")
        for k in "WF":
            vals = {expected[c][0] for c in cases if c[0] == k}
            if vals != {"S", "N"}:
                raise Fail(f"{k} cases lack both outcomes: {vals}")
        g.facts["cases"] = {"total": len(cases), **kinds}
        cases_path = g.evidence / "cases.txt"
        cases_path.write_text("\n".join(cases) + "\n")
        g.facts["cases_sha256"] = sha256(cases_path.read_bytes())
        lean = stage_lean(g, cases_path)
        require_same(cases, expected, lean, "lean-oracle")
        native = stage_oracle(g, cases_path)
        require_same(cases, expected, native, "odin-oracle")
        stage_controls(g, cases, expected, native)
        # A control must not accidentally alter the checkout or its clean oracle.
        clean_after_controls = stage_oracle(g, cases_path)
        require_same(cases, expected, clean_after_controls, "odin-oracle-after-controls")
        stage_native(g, lean)
        stage_consumer(g)
        stage_deps(g)
        # These requirements need actual executable checks, not an inventory or a
        # passing partial suite. Remove this failure only when those checks exist.
        raise Fail("acceptance incomplete: Quint public-transition replay, cache-pressure isolation, "
                   "and remaining Lean/closure checks are not gated")
    except Fail as exc:
        error = str(exc)
        g.say(f"FAIL: {error}")
    except Exception as exc:  # fail closed on any harness error
        error = f"{type(exc).__name__}: {exc}"
        g.say(f"ERROR: {error}")
    finally:
        if g.scratch and g.scratch.is_dir():
            shutil.rmtree(g.scratch, ignore_errors=True)
        manifest = g.write_manifest(verdict, error)
        g.say(f"verdict: {verdict} manifest: {manifest}")
    return 0 if verdict == "pass" else 1


if __name__ == "__main__":
    sys.exit(main())
