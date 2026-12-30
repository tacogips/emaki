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
  native      odin test of odin/catalog_view, debug -o:none (and -o:speed in the release check), -vet, bounds checks,
              memory tracking and fail-on-bad-memory; expected test count from the sources
  pixels      independent RGBA probes in every selected mode and staged order and clipping controls
  consumer    external consumer built with -collection:emaki=odin -vet and run
  deps        .agents/skills/odin-package-design/scripts/deps.py closure check

The replay stage (stage_replay, also runnable alone via --replay-only) covers the Quint
model, named/random ITF validation, the real gated-worker replay, closure vetting and
precise mutation controls. The full gate also requires native pressure and GPU lifecycle
checks on clean, staged, deliberately changed and restored sources.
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
sys.path.insert(0, str(ROOT / "scripts"))
from catalog_capture import run_capture
import check_modes  # noqa: E402
HERE = ROOT / "tests" / "catalog-view"
PKG = ROOT / "odin" / "catalog_view"
RAVEN = ROOT / ".raven"
SEED = 12345
U32 = 0xFFFFFFFF
U64 = 0xFFFFFFFFFFFFFFFF
BASELINE = "6937479572a8e8fa83aecd514469fa73a44d409d"
REFERENCE = {
    "catalog_grid.rs": "36c7c856620c6172cbe7cb91534e34e33d0b47846ade07403cf14c0e0bb15b62",
    "catalog_view.rs": "ea367f86df111a62a4b539b0d68f232c3c0485aace4c2950e690670d1cf3a0b6",
}
# Pinned Quint 0.35.0 binary (contains the Rust evaluator); verified in
# stage_replay against `mise which quint`.
QUINT_BINARY_SHA256 = "1d4a83e1a13d6b13a35a8b51a952ab16419e372ee7c3507b69e869abd1b0d7aa"
QUINT_FALLBACK_MARKERS = ("falling back", "fallback", "typescript evaluator", "downloaded quint", "fetching quint")
TEST_SOURCES = [
    PKG / "nav_test.odin",
    PKG / "view_test.odin",
    PKG / "regress_test.odin",
    PKG / "gpu_test.odin",
    PKG / "rollback_test.odin",
    HERE / "oracle" / "main.odin",
]
PRODUCTION_IMPORT_ALLOW = {
    "base:runtime", "core:math", "../page_catalog", "../page", "../pdf_cache", "../pdf_reader",
    "../../vendor/gekko/gpu", "../../vendor/gekko/ui",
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
            proc = run_capture([str(a) for a in argv], cwd=cwd, env=env, stdin=stdin, timeout=timeout)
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

def audit_references(directory):
    """Allow a pinned export for shallow clones. Never mask a broken export."""
    digests = {}
    for name, want in REFERENCE.items():
        path = directory / name
        if path.is_symlink() or path.exists():
            if not path.is_file():
                raise Fail(f"invalid catalog reference: {path}")
            data = path.read_bytes()
        else:
            blob = f"{BASELINE}:crates/emaki-pdf-gpui/src/{name}"
            proc = subprocess.run(["git", "cat-file", "blob", blob], cwd=ROOT,
                                  capture_output=True, timeout=30)
            if proc.returncode:
                raise Fail(f"missing {blob}: fetch baseline history or supply {path}")
            data = proc.stdout
        have = sha256(data)
        if have != want:
            raise Fail(f"{name}: sha256 {have} differs from the approved {want}")
        digests[name] = have
    return digests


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
    g.facts["reference_sha256"] = audit_references(RAVEN / "reference" / "page-catalog")
    _, out, _ = g.run("odin-paths", [sys.executable, "-B", "scripts/odin_paths.py"])
    root = Path(out.strip())
    if not root.is_dir():
        raise Fail(f"build root is not a directory: {root}")
    g.scratch = Path(tempfile.mkdtemp(prefix="run.", dir=root))
    for key in ("TMPDIR", "TMP", "TEMP"):
        g.env[key] = str(g.scratch)
    g.facts["scratch"] = str(g.scratch)


def require_replay_guards(path):
    """Every checked-in replay driver needs #+test then exactly #+build darwin."""
    lines = path.read_text().splitlines()
    rel = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
    if not lines or lines[0].strip() != "#+test":
        raise Fail(f"{rel} must start with #+test")
    if len(lines) < 2 or lines[1].strip() != "#+build darwin":
        raise Fail(f"{rel} must have exactly #+build darwin on line 2")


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
    for path in sorted((HERE / "replay").glob("*.odin")):
        require_replay_guards(path)
    for path in TEST_SOURCES:
        lines = path.read_text().splitlines()
        if not lines or lines[0].strip() != "#+test":
            raise Fail(f"{path.relative_to(ROOT)} must start with #+test")
        if path.name != "nav_test.odin" and (len(lines) < 2 or lines[1].strip() != "#+build darwin"):
            raise Fail(f"{path.relative_to(ROOT)} lost its darwin guard")
    prod = [p for p in PKG.glob("*.odin") if not p.name.endswith("_test.odin")]
    if {p.name for p in prod} != {"nav.odin", "publish.odin", "view.odin"}:
        raise Fail(f"unexpected production sources: {sorted(p.name for p in prod)}")
    for path in prod:
        code = strip_comments_odin(path.read_text())
        for imp in re.findall(r'^[ \t]*import[ \t]+(?:\w+[ \t]+)?"([^"]+)"', code, flags=re.M):
            if imp not in PRODUCTION_IMPORT_ALLOW:
                raise Fail(f"{path.name} imports {imp!r}, outside the allowlist")
        if re.search(r"\bpc\s*\.\s*set_demand\b", code):
            raise Fail(f"{path.name} replaces cache demand without the deferral guard (pc.replace_demand)")
        for banned in ("foreign ", "vendor/gekko/window", "gputest", "page_images", "core:sys/darwin"):
            if banned in code:
                raise Fail(f"{path.name} contains {banned!r}")
    g.facts["production_sources"] = sorted(p.name for p in prod)
    g.facts["test_sources"] = [str(p.relative_to(ROOT)) for p in TEST_SOURCES]


def validate_lean_audit(output, minimum):
    reports = re.findall(
        r"^axiom audit ok: tests/catalog-view/proofs/Verified\.lean "
        r"\(([0-9]+) declarations, ([0-9]+) theorems, only propext/Classical\.choice/Quot\.sound\)$",
        output, re.M)
    if len(reports) != 1 or not (int(reports[0][0]) >= int(reports[0][1]) >= minimum > 0):
        raise Fail("expected one complete Raven axiom audit of Verified.lean")
    return int(reports[0][1])


def stage_lean(g, cases_path):
    proofs = HERE / "proofs"
    inputs = {name: (proofs / name).read_bytes() for name in ("Verified.lean", "Oracle.lean")}
    g.facts["lean_sources"] = {name: sha256(data) for name, data in inputs.items()}

    def unchanged():
        for name, data in inputs.items():
            if (proofs / name).read_bytes() != data:
                raise Fail(f"{name} changed between proof and oracle stages")

    text = inputs["Verified.lean"].decode()
    code = re.sub(r"--[^\n]*", "", re.sub(r"/-.*?-/", "", text, flags=re.S))
    if re.search(r"\b(sorry|admit|axiom|unsafe|native_decide|implemented_by|extern)\b|\bIO\b", code):
        raise Fail("Verified.lean uses sorry, admit, axiom, unsafe, native_decide, extern or IO")
    g.facts["lean_theorems"] = len(re.findall(r"^theorem\s", code, re.M))
    olean = g.evidence / "olean"
    olean.mkdir()
    env = {"RAVEN_LEAN_OLEAN": str(olean), "LEAN_PATH": str(olean)}
    _, stdout, stderr = g.run("lean-prove", [RAVEN / "raven", "lean", "prove", "tests/catalog-view/proofs/Verified.lean"], extra_env=env)
    g.facts["lean_audited"] = validate_lean_audit(stdout + "\n" + stderr, g.facts["lean_theorems"])
    unchanged()
    required = {"windowSlot_inverse", "windowSlot_unique", "windowSlot_no_wrap",
                "focusStep_result_row", "focusStep_invalid_iff", "focusStep_down_saturates",
                "nearest_idempotent", "optimal_iff_interval", "nearest_unique",
                "row_products", "viewport_covers_document", "row_reveal_unique",
                "refusal_slot_unique"}
    missing = required - set(re.findall(r"^theorem\s+(\w+)", code, re.M))
    if missing:
        raise Fail(f"missing catalog proofs: {sorted(missing)}")
    g.run("lean-olean", ["lean", "--root=tests/catalog-view/proofs", "-DwarningAsError=true", "-o",
                         olean / "Verified.olean", "tests/catalog-view/proofs/Verified.lean"], extra_env=env)
    unchanged()
    _, out, _ = g.run("lean-oracle", ["lean", "--run", "tests/catalog-view/proofs/Oracle.lean"],
                      stdin_path=cases_path, extra_env=env)
    unchanged()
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
    g.run(f"{tag}-build", ["odin", "build", drv, "-vet", "-o:" + check_modes.product(), f"-out:{binary}",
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
        "test_shared_launch_identity_survives_catalog_close",
        "test_registry_destroy_waits_for_catalog_credit",
        "test_reader_release_wakes_catalog_without_credit",
        "test_incoming_prefetch_survives_catalog_then_yields_to_visible_page",
        "test_unpainted_peer_window_protects_resident",
        "test_failed_thumbnail_yields_to_following_page",
        "test_deferred_cleanup_wakes_blocked_peer",
        "test_catalog_rotation_under_fixed_host_order",
        "test_catalog_turn_withdrawal_wakes_next",
        "test_publication_that_drops_a_resident_keeps_a_peer_deferral",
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


def _live_test_body(code, name, label):
    match = re.search(r"^@\(test\)\s*" + re.escape(name) + r"\s*::\s*proc\s*\([^)]*\)\s*\{", code, re.M)
    if not match:
        raise Fail(f"required {label} {name} is missing")
    depth, end = 1, match.end()
    while end < len(code) and depth:
        depth += (code[end] == "{") - (code[end] == "}")
        end += 1
    body = code[match.end():end - 1]
    body = re.sub(r"\btesting\s*\.\s*expect\s*\(\s*t\s*,\s*true\s*(?=[,)])", "", body)
    body = re.sub(r"\btesting\s*\.\s*expect_value\s*\(\s*t\s*,\s*(true|false)\s*,\s*\1\s*(?=[,)])", "", body)
    if depth or not re.search(r"\btesting\s*\.\s*expect(?:_value)?\s*\(", body):
        raise Fail(f"required {label} {name} has no live assertion")
    return body


def require_rollback_regressions(rollback_source, gpu_source, reader_rollback_source, frames):
    """Keep the failing-allocator sweeps and GPU letterbox/clip probes counted.

    The native inventory counts declarations dynamically, so deleting or
    commenting out one of these tests would otherwise lower the expected
    count and still pass. Name each required case and the live sweep/probe
    markers that make it a rollback or letterbox test at all.
    """
    rollback_code = strip_comments_odin(rollback_source)
    required = {
        "test_init_rollback_sweeps": ("arm(", "did_fail("),
        "test_replace_rollback_sweeps": ("arm(", "did_fail("),
        "test_set_highlights_rollback_sweep": ("arm(", "did_fail("),
        "test_prepare_registry_rollback_sweep": ("arm(", "did_fail("),
        "test_prepare_cache_publish_rollback_sweep": ("arm(", "did_fail(", "job_count("),
        "test_prepare_gpu_rollback_sweep": ("arm(", "did_fail(", "prepare(h, &rig.gpu)"),
        "test_extract_failing_leases_balance_and_stay_consumed": ("fail_text", "fail_regions", "Error.Stale"),
        "test_extract_select_lasso_rollback_sweep": ("arm(", "did_fail(", "Error.Stale"),
    }
    for name, markers in required.items():
        body = _live_test_body(rollback_code, name, "rollback regression")
        for marker in markers:
            if marker not in body:
                raise Fail(f"required rollback regression {name} lost its {marker} sweep")
    reader_code = strip_comments_odin(reader_rollback_source)
    body = _live_test_body(reader_code, "test_frame_submit_inflight_rollback", "rollback regression")
    for marker in ("arm(", "frame_submit(", "frame_abort("):
        if marker not in body:
            raise Fail(f"required rollback regression test_frame_submit_inflight_rollback lost its {marker} sweep")
    gpu_code = strip_comments_odin(gpu_source)
    for marker in ('"letterbox"', '"letterbox-clip"', "landscape = true", "pane.x + 60",
                   "outside the clip stays clear", "clipped portion of fitted image is clear",
                   "inter-card gutter is clear", "top letterbox is clear"):
        if marker not in gpu_code:
            raise Fail(f"GPU letterbox/clip regression lost {marker!r}")
    if "letterbox" not in frames or "letterbox-clip" not in frames:
        raise Fail("GPU letterbox/clip regression lost its capture frames")


def check_window_work(text):
    rows = []
    for line in text.splitlines():
        if not line.startswith("CATALOG_WORK"):
            continue
        fields = line.split()
        if fields[0] != "CATALOG_WORK" or len(fields) != 11 or not all(
                re.fullmatch(r"[0-9]+", field) for field in fields[1:]):
            raise Fail("malformed catalog work sample")
        rows.append(list(map(int, fields[1:])))
    expected = [[count, pos] for count in (100, 1_000_000, 2**32-1) for pos in range(3)]
    if [row[:2] for row in rows] != expected:
        raise Fail("missing, reordered or duplicate catalog work sample")
    for count, pos, slots, keys, worker, renders, allocs, peak, capacity, ns in rows:
        expected_slots = (6, 8, 5 if count % 2 else 6)[pos]
        if not (slots == keys == expected_slots and worker == renders == pos + 1
                and 0 < allocs <= 32 and 0 < peak <= 65536 and slots <= capacity <= 32
                and [allocs, peak, capacity] == rows[0][6:9] and ns > 0):
            raise Fail(f"unexpected window work for {count} pages at position {pos}")
    return rows


TURN_MODEL = "tests/catalog-view/turns.qnt"
TURN_SCENARIOS = {
    "rotationTest": [0, 1, 1, 2, 3, 7, 1, 2, 3, 7, 1, 2, 3],
    "withdrawalTest": [0, 1, 2, 3, 7, 1, 5, 6, 1],
}


def turn_rows(data, number, scenario=None):
    doc = _strict_json_loads(data)
    meta = doc["#meta"]
    states = doc["states"]
    if (meta["format"], meta["status"], meta["source"]) != ("ITF", "ok", TURN_MODEL):
        raise Fail("foreign catalog turn trace")
    if doc["vars"] != ["op", "owner", "queue", "ready"] or not isinstance(states, list):
        raise Fail("bad turn variables")
    operations, rows = [], []
    for step, s in enumerate(states):
        if set(s) != {"#meta", *doc["vars"]} or s["#meta"]["index"] != step:
            raise Fail("missing or reordered turn state")
        values = [s["op"], s["owner"], *s["queue"], *s["ready"]]
        if not all(_is_int(x) for x in values):
            raise Fail("malformed turn integer")
        op, owner = _int(s["op"]), _int(s["owner"])
        queue, ready = list(map(_int, s["queue"])), list(map(_int, s["ready"]))
        if not (0 <= op <= 7 and (op == 0) == (step == 0) and 0 <= owner <= 3
                and len(queue) == len(set(queue)) and set(queue) <= {1, 2, 3}
                and owner not in queue and len(ready) == 3 and all(0 <= n <= 4 for n in ready)):
            raise Fail("invalid catalog turn state")
        operations.append(op)
        order = int("".join(map(str, queue)) or "0")
        rows.append(f"CATALOG_TURN {number} {step} {op} {owner} {order} " + " ".join(map(str, ready)))
    if scenario and operations != TURN_SCENARIOS[scenario]:
        raise Fail(f"wrong turn witness for {scenario}")
    if not scenario and len(operations) != REPLAY_DEPTH + 1:
        raise Fail("truncated turn trace")
    return bytes(operations), rows


def stage_turns(g):
    g.run("turn-check", [RAVEN / "raven", "quint", "check", TURN_MODEL])
    named, random = g.evidence / "turn-named", g.evidence / "turn-random"
    named.mkdir()
    random.mkdir()
    _, out, err = g.run("turn-named", ["quint", "test", TURN_MODEL, "--backend", "rust",
                         "--max-samples=1", "--seed=12345", "--out-itf", named / "{test}.itf.json"])
    reject_fallback_diagnostics(out + err, "turn-named")
    _, out, err = g.run("turn-random", ["quint", "run", TURN_MODEL, "--backend", "rust",
                         "--seed=12346", f"--max-steps={REPLAY_DEPTH}", "--invariant=safe",
                         f"--max-samples={REPLAY_RANDOM_TRACES}", f"--n-traces={REPLAY_RANDOM_TRACES}",
                         "--out-itf", random / "{seq}.itf.json"])
    reject_fallback_diagnostics(out + err, "turn-random")
    if "[ok] No violation found" not in out:
        raise Fail("turn invariant check did not finish")
    files = [(named_trace_path(named, n), n) for n in TURN_SCENARIOS]
    files.extend((p, None) for p in validate_random_trace_dir(random, RAVEN))
    ops, rows = bytearray(), []
    for number, (path, scenario) in enumerate(files):
        actions, states = turn_rows(path.read_bytes(), number, scenario)
        ops.extend(actions)
        rows.extend(states)
    path = g.evidence / "turn-actions.bin"
    path.write_bytes(ops)
    g.facts["turn_actions_sha256"] = sha256(ops)
    return path, rows


def verify_turns(text, expected):
    actual = [s for s in text.splitlines() if s.startswith("CATALOG_TURN")]
    if len(actual) != len(expected):
        raise Fail(f"expected {len(expected)} turn states, observed {len(actual)}")
    for got, want in zip(actual, expected):
        if got != want:
            raise Fail(f"turn mismatch: {got}, expected {want}")
    return len(actual)


def stage_native(g, lean):
    import pixels
    import pixel_controls
    import lifecycle_controls

    sources = [p for p in TEST_SOURCES if p.parent == PKG]
    require_withdrawal_regressions((PKG / "regress_test.odin").read_text())
    require_rollback_regressions((PKG / "rollback_test.odin").read_text(),
                                 (PKG / "gpu_test.odin").read_text(),
                                 (ROOT / "odin" / "pdf_reader" / "rollback_test.odin").read_text(),
                                 pixels.FRAMES)
    expected = native_test_inventory([p.read_text() for p in sources],
                                     (PKG / "gpu_test.odin").read_text())
    g.facts["native_tests_expected"] = expected
    actions, turns = stage_turns(g)
    for mode in check_modes.modes():
        folder = g.evidence / f"pixels-{mode}"
        folder.mkdir()
        out_bin = g.evidence / f"catalog_view_{mode}.test"
        _, out, err = g.run(f"native-{mode}", [
            "odin", "test", PKG, "-vet", "-debug", f"-o:{mode}", "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{out_bin}"],
            extra_env={"MTL_DEBUG_LAYER": "1", "CATALOG_PIXELS": str(folder), "CATALOG_TURNS": str(actions)})
        g.facts[f"native_{mode}_tests"] = validate_native_output(out + err, expected, f"native-{mode}")
        g.facts[f"turn_states_{mode}"] = verify_turns(out + err, turns)
        g.facts[f"window_work_{mode}"] = check_window_work(out + err)
        g.facts[f"snapshots_{mode}"] = check_snapshots(out + err, lean, mode)
        g.facts[f"pixels_{mode}"] = pixels.verify(folder)
    binaries = pixel_controls.Binaries(g)
    pixel_controls.exercise(g, ROOT, validate_native_output, binaries)
    lifecycle_controls.exercise(g, ROOT, binaries)
    return binaries


# Rerun a fixed set from the original checkout after mutation controls.
# Including the GPU case also makes validation of the device mandatory.
PRESSURE_CASES = (
    "test_pressure_launch_has_one_physical_key",
    "test_withdrawn_launch_keeps_credit_until_host_poll",
    "test_registry_catalog_release_preserves_unsubscribed_reader",
    "test_two_entry_pressure_settles_without_relaunch",
    "test_two_image_byte_pressure_settles_without_relaunch",
    "test_reader_republishes_resident_during_catalog_launch",
    "test_failed_catalog_reservation_wakes_waiter",
    "test_reader_release_wakes_catalog_without_credit",
    "test_last_reader_discards_catalog_credit_without_poll",
    "test_incoming_prefetch_survives_catalog_then_yields_to_visible_page",
    "test_unpainted_peer_window_protects_resident",
    "test_failed_thumbnail_yields_to_following_page",
    "test_deferred_cleanup_wakes_blocked_peer",
    "test_catalog_gpu_failure_recovery",
    "test_catalog_generation_replacement",
)


def stage_pressure(g, binaries):
    import pixel_controls

    # The controls' verified checkout binary has the pressure group's flags.
    build = binaries.reuse(ROOT, pixel_controls.sources(ROOT))
    _, out, err = binaries.run(
        "pressure-after-controls", build, ["catalog_view." + name for name in PRESSURE_CASES],
        extra_env={"MTL_DEBUG_LAYER": "1"})
    validate_native_output(out + err, len(PRESSURE_CASES), "pressure-after-controls")
    g.facts["pressure_cases"] = PRESSURE_CASES


def stage_consumer(g):
    run = Path(tempfile.mkdtemp(prefix="catalog-view-consumer.", dir=RAVEN))
    binary = run / "consumer"
    g.run("consumer-build", ["odin", "build", "tests/catalog-view/consumer", "-vet", "-collection:emaki=odin",
                             f"-out:{binary}"])
    import struct
    import zlib

    def chunk(tag, payload):
        return (struct.pack(">I", len(payload)) + tag + payload +
                struct.pack(">I", zlib.crc32(tag + payload)))

    image = run / "page.png"
    rows = (bytes([0]) + bytes([31, 117, 211]) * 12) * 16
    image.write_bytes(bytes.fromhex("89504e470d0a1a0a") +
                      chunk(b"IHDR", struct.pack(">IIBBBBB", 12, 16, 8, 2, 0, 0, 0)) +
                      chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))
    _, out, _ = g.run("consumer-run", [binary, image])
    if out.splitlines().count("consumer: image-ocr=猫 犬") != 1:
        raise Fail("image-deck OCR sentence evidence missing or duplicated")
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
               "vendor/gekko/paths", "vendor/gekko/text", "vendor/gekko/metal", "vendor/gekko/ui"}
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


# ---------------------------------------------------------------------------
# Public catalog replay (stage_replay): Quint model, ITF validation, staged
# Odin driver, worker traces, vetted replay, closure and mutation controls.

REPLAY_MODEL = HERE / "model.qnt"
REPLAY_LEAN = HERE / "replay-spec" / "Replay.lean"
REPLAY_DRIVER = HERE / "replay" / "main.odin"
REPLAY_TESTS = [
    "arrowsTest", "wheelTest", "enterTest", "escapeTest", "reflowTest",
    "selectTest", "fullTest", "replaceTest", "hiddenReplaceTest", "hiddenTest", "emptyTest",
    "abortTest", "reuseTest", "leasedTest", "oldResultTest", "reissueTest",
    "sharedTest", "distinctTest", "lastReleaseTest", "windowTest",
]
REPLAY_WORKER_TESTS = ["oldResultTest", "reissueTest", "sharedTest",
                       "distinctTest", "lastReleaseTest", "windowTest"]
REPLAY_OPS = [
    "init", "card", "range", "viewport", "mode", "visible", "key", "wheel",
    "down", "move", "up", "leave", "cancel", "takdirty", "hit", "prepare",
    "rprepare", "abortf", "submitf", "signalf", "retiref", "close", "replace",
    "deliver", "wpoll", "wrelease", "wdrain", "coop",
]
REPLAY_SEED_NAMED = 12345
REPLAY_SEED_RANDOM = 12346
REPLAY_RANDOM_TRACES = 100
REPLAY_DEPTH = 40
REPLAY_EVIDENCE_STAGES = ["lean", "witnesses", "random", "replay",
                          "worker", "vetted", "closure", "mutations"]
REPLAY_VARS = ["args", "cache", "counters", "frames", "op", "peer",
               "result", "seq", "view", "worker"]
ARGS_A0 = {"hsel": 0, "capsel": 0, "fsel": 0, "point": 0, "key": 0,
           "focused": False, "dy": 0, "unit": 0, "hovered": False,
           "rangesel": 0, "panesel": 0, "modesel": 0, "vis": False,
           "srcsel": 0, "toksel": 0, "succ": False}
# Non-default argument fields each op may carry; every other field must equal
# the canonical A0 default in every row (validated for named and random ITFs).
REPLAY_OP_ARGS = {
    "init": set(), "card": {"hsel"}, "range": {"hsel", "rangesel"},
    "viewport": {"hsel", "panesel"}, "mode": {"hsel", "modesel"},
    "visible": {"hsel", "vis"}, "key": {"hsel", "key", "focused"},
    "wheel": {"hsel", "point", "dy", "unit", "hovered"},
    "down": {"hsel", "point"}, "move": {"hsel", "point", "capsel"},
    "up": {"hsel", "point", "capsel"}, "leave": {"hsel"}, "cancel": {"hsel"},
    "takdirty": {"hsel"}, "hit": {"hsel", "point"},
    "prepare": {"hsel"}, "rprepare": set(), "abortf": {"fsel"},
    "submitf": {"fsel"}, "signalf": {"fsel", "succ"}, "retiref": set(),
    "close": {"hsel"}, "replace": {"hsel", "srcsel"}, "deliver": {"toksel"},
    "wpoll": set(), "wrelease": set(), "wdrain": set(), "coop": set(),
}
# Independent named-trace manifest (design.md): frozen state counts and
# exact input rows (op + relevant args). Generated from the directed
# literals in model.qnt; any model input change must update this manifest
# deliberately. Branch predicates are checked in validate_named_branches.
REPLAY_NAMED_MANIFEST = {
    'arrowsTest': (18, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('key', {'focused': True, 'key': 1}), ('key', {'focused': True, 'key': 3}), ('key', {'focused': True, 'key': 3}), ('key', {'focused': True, 'key': 1}), ('key', {'focused': True, 'key': 2}), ('key', {'focused': True}), ('viewport', {'panesel': 2}), ('key', {'focused': True, 'key': 3}), ('key', {'focused': True, 'key': 2}), ('key', {'focused': True, 'key': 2}), ('key', {'focused': True, 'key': 2}), ('key', {'focused': True, 'key': 3}), ('key', {'focused': True, 'key': 3}), ('key', {'focused': True, 'key': 1})]),
    'wheelTest': (19, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('wheel', {'dy': 1, 'hovered': True, 'point': 30}), ('wheel', {'dy': 2, 'hovered': True, 'point': 30}), ('wheel', {'dy': 1, 'hovered': True, 'point': 30}), ('wheel', {'hovered': True, 'point': 30}), ('wheel', {'dy': 6, 'hovered': True, 'point': 30}), ('wheel', {'dy': 2, 'hovered': True, 'point': 30}), ('viewport', {'panesel': 3}), ('wheel', {'dy': 2, 'hovered': True, 'point': 30}), ('viewport', {}), ('wheel', {'dy': 1, 'hovered': True, 'point': 30}), ('wheel', {'dy': 1, 'hovered': True, 'point': 30, 'unit': 1}), ('wheel', {'dy': 1, 'point': 30}), ('wheel', {'dy': 2, 'hovered': True, 'point': 75}), ('wheel', {'dy': 7, 'hovered': True, 'point': 30}), ('wheel', {'dy': 2, 'hovered': True, 'point': 30, 'unit': 2})]),
    'enterTest': (23, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('down', {'point': 30}), ('key', {'focused': True, 'key': 4}), ('up', {'capsel': 1, 'point': 30}), ('up', {'capsel': 1, 'point': 30}), ('key', {'focused': True, 'key': 4}), ('down', {'point': 30}), ('up', {'capsel': 1, 'point': 71}), ('hit', {'point': 30}), ('hit', {'point': 39}), ('hit', {'point': 48}), ('down', {'point': 30}), ('move', {'capsel': 1, 'point': 71}), ('move', {'capsel': 1, 'point': 30}), ('up', {'capsel': 1, 'point': 30}), ('viewport', {'panesel': 2}), ('down', {'point': 30}), ('up', {'capsel': 1, 'point': 31}), ('down', {'point': 30}), ('up', {'capsel': 1, 'point': 32})]),
    'escapeTest': (21, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('down', {'point': 30}), ('key', {'focused': True, 'key': 5}), ('key', {'focused': True, 'key': 5}), ('up', {'capsel': 2, 'point': 30}), ('down', {'point': 30}), ('leave', {}), ('takdirty', {}), ('down', {'point': 48}), ('down', {'point': 48}), ('down', {'point': 39}), ('up', {'capsel': 1, 'point': 39}), ('viewport', {'panesel': 2}), ('key', {'focused': True, 'key': 3}), ('key', {'focused': True, 'key': 3}), ('down', {'point': 66}), ('hit', {'point': 66}), ('hit', {'point': 30})]),
    'reflowTest': (14, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('down', {'point': 30}), ('mode', {}), ('down', {'point': 30}), ('range', {'rangesel': 1}), ('down', {'point': 30}), ('viewport', {'panesel': 2}), ('up', {'capsel': 1, 'point': 30}), ('range', {'rangesel': 3}), ('range', {'rangesel': 1}), ('viewport', {'panesel': 1})]),
    'selectTest': (13, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('mode', {'modesel': 1}), ('down', {'point': 30}), ('key', {'focused': True, 'key': 4}), ('move', {'capsel': 1, 'point': 69}), ('viewport', {'panesel': 2}), ('up', {'capsel': 1, 'point': 8}), ('wheel', {'dy': 2, 'hovered': True, 'point': 29}), ('down', {'point': 29}), ('up', {'capsel': 1, 'point': 29})]),
    'fullTest': (17, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('mode', {'modesel': 1}), ('down', {'point': 30}), ('move', {'capsel': 1, 'point': 30}), ('move', {'capsel': 1, 'point': 20}), ('up', {'capsel': 1, 'point': 30}), ('down', {'point': 30}), ('move', {'capsel': 1, 'point': 30}), ('move', {'capsel': 1, 'point': 20}), ('move', {'capsel': 1, 'point': 30}), ('down', {'point': 30}), ('move', {'capsel': 1, 'point': 30}), ('move', {'capsel': 1, 'point': 20}), ('move', {'capsel': 1, 'point': 81})]),
    'replaceTest': (14, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('down', {'point': 30}), ('down', {'point': 66}), ('up', {'capsel': 2, 'point': 66}), ('up', {'capsel': 1, 'point': 66}), ('down', {'point': 30}), ('replace', {'srcsel': 1}), ('down', {'point': 30}), ('hit', {'hsel': 1, 'point': 30}), ('up', {'capsel': 2, 'point': 81}), ('up', {'capsel': 1, 'point': 30})]),
    'hiddenReplaceTest': (8, [('init', {}), ('card', {}), ('viewport', {}), ('visible', {}),
                              ('replace', {'srcsel': 2}), ('visible', {'vis': True}),
                              ('range', {'rangesel': 2}), ('prepare', {})]),
    'hiddenTest': (20, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('down', {'point': 30}), ('visible', {}), ('key', {'focused': True, 'key': 4}), ('key', {'focused': True, 'key': 7}), ('wheel', {'dy': 2, 'hovered': True, 'point': 30}), ('down', {'point': 30}), ('move', {'capsel': 1, 'point': 30}), ('up', {'capsel': 1, 'point': 30}), ('prepare', {}), ('visible', {'vis': True}), ('takdirty', {}), ('takdirty', {}), ('deliver', {}), ('replace', {'srcsel': 1}), ('deliver', {'toksel': 1}), ('deliver', {})]),
    'emptyTest': (13, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('prepare', {}), ('viewport', {'panesel': 3}), ('prepare', {}), ('abortf', {}), ('range', {'rangesel': 3}), ('prepare', {}), ('abortf', {}), ('viewport', {'panesel': 4}), ('prepare', {}), ('abortf', {})]),
    'abortTest': (16, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('viewport', {'panesel': 4}), ('prepare', {}), ('prepare', {}), ('replace', {'srcsel': 1}), ('prepare', {}), ('abortf', {}), ('abortf', {}), ('prepare', {}), ('abortf', {}), ('abortf', {'fsel': 1}), ('close', {}), ('close', {})]),
    'reuseTest': (23, [('init', {}), ('card', {}), ('range', {'rangesel': 1}), ('viewport', {}), ('visible', {}), ('prepare', {}), ('submitf', {}), ('signalf', {'succ': True}), ('signalf', {'succ': True}), ('retiref', {}), ('prepare', {}), ('submitf', {}), ('signalf', {'fsel': 2, 'succ': True}), ('retiref', {}), ('signalf', {}), ('retiref', {}), ('retiref', {}), ('prepare', {}), ('submitf', {}), ('submitf', {}), ('abortf', {}), ('signalf', {'succ': True}), ('retiref', {})]),
    'leasedTest': (15, [('init', {}), ('card', {}), ('range', {'rangesel': 2}), ('viewport', {}), ('prepare', {}), ('abortf', {}), ('wdrain', {}), ('prepare', {}), ('prepare', {}), ('abortf', {}), ('submitf', {'fsel': 1}), ('close', {}), ('signalf', {'fsel': 1}), ('signalf', {'fsel': 1}), ('retiref', {})]),
    'oldResultTest': (13, [('init', {}), ('card', {}), ('range', {'rangesel': 2}), ('viewport', {}), ('prepare', {}), ('abortf', {}), ('visible', {}), ('wrelease', {}), ('wdrain', {}), ('visible', {'vis': True}), ('prepare', {}), ('wrelease', {}), ('wdrain', {})]),
    'reissueTest': (14, [('init', {}), ('card', {}), ('range', {'rangesel': 2}), ('viewport', {}), ('prepare', {}), ('abortf', {}), ('visible', {}), ('wrelease', {}), ('rprepare', {}), ('wpoll', {}), ('wrelease', {}), ('wpoll', {}), ('wrelease', {}), ('wdrain', {})]),
    'sharedTest': (13, [('init', {}), ('card', {}), ('range', {'rangesel': 2}), ('viewport', {}), ('prepare', {}), ('abortf', {}), ('rprepare', {}), ('visible', {}), ('close', {}), ('wrelease', {}), ('wpoll', {}), ('wrelease', {}), ('wdrain', {})]),
    'distinctTest': (17, [('init', {}), ('card', {}), ('range', {'rangesel': 2}), ('viewport', {}), ('prepare', {}), ('abortf', {}), ('wdrain', {}), ('replace', {'srcsel': 2}), ('range', {'rangesel': 2}), ('prepare', {}), ('abortf', {}), ('wdrain', {}), ('prepare', {}), ('submitf', {}), ('close', {}), ('signalf', {'succ': True}), ('retiref', {})]),
    'lastReleaseTest': (10, [('init', {}), ('card', {}), ('range', {'rangesel': 2}), ('viewport', {}), ('replace', {'srcsel': 2}), ('range', {'rangesel': 2}), ('coop', {}), ('prepare', {}), ('close', {}), ('wpoll', {})]),
    'windowTest': (15, [('init', {}), ('card', {}), ('range', {'rangesel': 4}),
                        ('viewport', {'panesel': 2}), ('wheel', {'dy': 6, 'hovered': True, 'point': 30})]
                   + [('prepare', {}), ('abortf', {}), ('wdrain', {})] * 3 + [('prepare', {})]),
}


INT = "#bigint"


def _is_int(v):
    return isinstance(v, dict) and set(v) == {INT} and isinstance(v[INT], str) \
        and re.fullmatch(r"0|-?[1-9][0-9]*", v[INT]) is not None


def _int(v):
    return int(v[INT])


def _strict_json_loads(data):
    """Strict UTF-8 JSON: duplicate keys, constants and trailing data rejected."""
    if isinstance(data, (bytes, bytearray)):
        text = bytes(data).decode("utf-8")  # strict: malformed UTF-8 raises
    else:
        text = data
    def no_dupes(pairs):
        out = {}
        for k, v in pairs:
            if k in out:
                raise Fail(f"duplicate JSON key {k!r}")
            out[k] = v
        return out
    def no_const(name):
        raise Fail(f"non-standard JSON constant {name}")
    dec = json.JSONDecoder(object_pairs_hook=no_dupes, parse_constant=no_const)
    try:
        obj, end = dec.raw_decode(text)
    except json.JSONDecodeError as exc:
        raise Fail(f"malformed ITF JSON: {exc}") from exc
    if text[end:].strip():
        raise Fail("trailing data after ITF JSON document")
    return obj


def _check_record(obj, fields, where):
    if not isinstance(obj, dict) or set(obj) != set(fields):
        raise Fail(f"{where}: field set {sorted(obj) if isinstance(obj, dict) else type(obj).__name__} != {sorted(fields)}")


def _check_int(obj, field, where):
    if not _is_int(obj.get(field)):
        raise Fail(f"{where}.{field}: not a canonical ITF integer")


def _check_bool(obj, field, where):
    if not isinstance(obj.get(field), bool):
        raise Fail(f"{where}.{field}: not a boolean")


def _check_pt(obj, where):
    _check_record(obj, ["x", "y"], where)
    _check_int(obj, "x", where)
    _check_int(obj, "y", where)


def _check_key(obj, where):
    _check_record(obj, ["src", "page", "w"], where)
    for f in ("src", "page", "w"):
        _check_int(obj, f, where)
    if _int(obj["src"]) not in (0, 1, 2) or not (0 <= _int(obj["page"]) <= 11) \
            or _int(obj["w"]) not in (0, 120, 600):
        raise Fail(f"{where}: key out of domain {obj}")


def _check_task(obj, where):
    _check_record(obj, ["key", "gen", "ord"], where)
    _check_key(obj["key"], where + ".key")
    _check_int(obj, "gen", where)
    _check_int(obj, "ord", where)


ARGS_DOMAINS = {"hsel": (0, 2), "capsel": (0, 3), "fsel": (0, 4),
                "point": (0, 82), "key": (0, 7), "dy": (0, 7),
                "unit": (0, 2), "rangesel": (0, 4), "panesel": (0, 5),
                "modesel": (0, 2), "srcsel": (0, 2), "toksel": (0, 3)}



def _plain(v):
    """Convert an ITF value (#bigint wrappers) to plain Python ints."""
    if isinstance(v, dict) and set(v) == {INT}:
        return int(v[INT])
    if isinstance(v, dict):
        return {k: _plain(x) for k, x in v.items()}
    if isinstance(v, list):
        return [_plain(x) for x in v]
    return v


def check_row_safe(st, where="row"):
    """Mirror of model.qnt safeOf for one ITF row (see model.qnt)."""
    v, r = st["view"], st["result"]
    c, f, w = st["counters"], st["frames"], st["worker"]
    cache, peer = st["cache"], st["peer"]
    def iv(o, k):
        return _int(o[k])
    if not (1 <= iv(v, "gen") <= 2):
        raise Fail(f"{where}: gen out of bounds")
    hasfocus = v["hasfocus"]
    if hasfocus != (iv(v, "rstart") < iv(v, "rend")):
        raise Fail(f"{where}: hasfocus iff nonempty violated")
    if hasfocus and not (iv(v, "rstart") <= iv(v, "focus") < iv(v, "rend")):
        raise Fail(f"{where}: focus outside range")
    if not (0 <= iv(v, "scroll") <= iv(v, "maxscroll")):
        raise Fail(f"{where}: scroll out of bounds")
    if len(v["cells"]) > 12:
        raise Fail(f"{where}: cells exceed 12")
    if v["capactive"]:
        if not (1 <= iv(v, "capsym") <= iv(v, "lastserial")):
            raise Fail(f"{where}: capture serial out of bounds")
        if len(v["samples"]) > 3:
            raise Fail(f"{where}: samples exceed 3")
        if iv(v, "mode") == 0 and len(v["samples"]) != 0:
            raise Fail(f"{where}: Browse capture has samples")
    elif len(v["samples"]) != 0:
        raise Fail(f"{where}: idle capture has samples")
    if not v["visible"]:
        if len(v["published"]) != 0 or len(v["wanted"]) != 0 or v["capactive"] or v["hashover"]:
            raise Fail(f"{where}: hidden view retains demand/capture/hover")
    if v["closed"] and (len(v["published"]) != 0 or len(v["wanted"]) != 0):
        raise Fail(f"{where}: closed view retains demand")
    if iv(r, "evkind") != 0:
        if iv(r, "evgen") != iv(v, "gen") or iv(r, "evsrc") != iv(v, "src"):
            raise Fail(f"{where}: terminal event is stale generation/source")
        if v["capactive"]:
            raise Fail(f"{where}: terminal event does not end capture")
        if not (iv(r, "evserial") == 0 or 1 <= iv(r, "evserial") <= iv(v, "lastserial")):
            raise Fail(f"{where}: terminal event serial not issued this generation")
        if len(r["points"]) > 3:
            raise Fail(f"{where}: event points exceed 3")
    else:
        if iv(r, "evgen") != 0 or iv(r, "evsrc") != 0 or iv(r, "evpage") != 0 or iv(r, "evserial") != 0 or len(r["points"]) != 0:
            raise Fail(f"{where}: zero-kind result carries a nonzero event")
    slots = f["slots"]
    live_ids = []
    for sl in slots:
        if sl["present"]:
            live_ids.append(iv(sl, "id"))
            if iv(sl, "id") < 1 or iv(sl, "id") > iv(f, "issuance"):
                raise Fail(f"{where}: frame id outside issuance")
            if iv(sl, "prev") != 0 and iv(sl, "id") == iv(sl, "prev"):
                raise Fail(f"{where}: frame id reused from predecessor")
            if iv(sl, "phase") not in (1, 2):
                raise Fail(f"{where}: live frame phase invalid")
        elif iv(sl, "phase") != 0:
            raise Fail(f"{where}: absent frame phase nonzero")
    if len(live_ids) != len(set(live_ids)) or (len(live_ids) == 2 and 0 in live_ids):
        raise Fail(f"{where}: live frame ids not distinct nonzero")
    ords = []
    for en in cache["entries"]:
        if iv(en, "st") in (1, 2):
            if not (1 <= iv(en, "gen") <= iv(cache, "clock")):
                raise Fail(f"{where}: entry generation not dispatched")
            if not (1 <= iv(en, "ord") < iv(cache, "nextord")):
                raise Fail(f"{where}: entry ordinal out of bounds")
            ords.append(iv(en, "ord"))
        elif iv(en, "st") != 0:
            raise Fail(f"{where}: entry state invalid")
    if len(ords) != len(set(ords)):
        raise Fail(f"{where}: entry ordinals not distinct")
    prepared = sum(1 for sl in slots if sl["present"] and iv(sl, "phase") == 1)
    submitted = sum(1 for sl in slots if sl["present"] and iv(sl, "phase") == 2)
    if iv(c, "tprep") != iv(c, "tabt") + iv(c, "tsub") + prepared:
        raise Fail(f"{where}: tprep conservation violated")
    if iv(c, "tsub") != iv(c, "tret") + submitted:
        raise Fail(f"{where}: tsub conservation violated")
    leases = sum(iv(sl, "leases") for sl in slots if sl["present"])
    if iv(c, "liveleases") != leases:
        raise Fail(f"{where}: liveleases != slot lease sum")
    if iv(c, "acquired") != iv(c, "released") + iv(c, "liveleases"):
        raise Fail(f"{where}: lease conservation violated")
    if iv(cache, "attempts") > iv(c, "processed"):
        raise Fail(f"{where}: attempts exceed processed")
    if sum(1 for en in cache["entries"] if iv(en, "st") == 2) > 25:
        raise Fail(f"{where}: ready entries exceed bound")
    if iv(w, "phase") not in (0, 1) or (iv(w, "phase") == 1 and iv(w["entered"], "ord") < 1):
        raise Fail(f"{where}: worker phase/entered invalid")


def validate_itf_trace(data, *, min_states=2):
    """Validate one ITF document (bytes or parsed) against the model schema."""
    try:
        doc = _strict_json_loads(data) if isinstance(data, (bytes, bytearray, str)) else data
    except Fail:
        raise
    except Exception as exc:
        raise Fail(f"itf: {exc}") from exc
    if not isinstance(doc, dict):
        raise Fail("itf: top level is not an object")
    for key in doc:
        if key not in ("#meta", "vars", "states", "loop"):
            raise Fail(f"itf: unexpected top-level key {key!r}")
    if doc.get("vars") != REPLAY_VARS:
        raise Fail(f"itf: vars {doc.get('vars')!r} != {REPLAY_VARS!r}")
    states = doc.get("states")
    if not isinstance(states, list) or len(states) < min_states:
        raise Fail(f"itf: {len(states) if isinstance(states, list) else 'no'} states, need >= {min_states}")
    if "loop" in doc and doc["loop"] is not None and not _is_int(doc["loop"]):
        raise Fail("itf: loop is not an ITF integer")
    prev_view = None
    for idx, st in enumerate(states):
        where = f"state {idx}"
        if not isinstance(st, dict):
            raise Fail(f"{where}: not an object")
        keys = set(st) - {"#meta"}
        if keys != set(REPLAY_VARS):
            raise Fail(f"{where}: vars mismatch {sorted(keys ^ set(REPLAY_VARS))}")
        if not _is_int(st["seq"]) or _int(st["seq"]) != idx:
            raise Fail(f"{where}: seq is not consecutive state index {idx}")
        op = st["op"]
        if op not in REPLAY_OPS:
            raise Fail(f"{where}: unknown op {op!r}")
        if idx == 0 and op != "init":
            raise Fail("state 0: op is not init")
        if idx > 0 and op == "init":
            raise Fail(f"{where}: repeated init")
        args = st["args"]
        _check_record(args, list(ARGS_A0), where + ".args")
        for f, default in ARGS_A0.items():
            if isinstance(default, bool):
                _check_bool(args, f, where + ".args")
            else:
                _check_int(args, f, where + ".args")
                lo, hi = ARGS_DOMAINS[f]
                if not (lo <= _int(args[f]) <= hi):
                    raise Fail(f"{where}.args.{f}: {_int(args[f])} outside [{lo},{hi}]")
            if f not in REPLAY_OP_ARGS[op] and args[f] != ({"#bigint": str(default)} if isinstance(default, int) and not isinstance(default, bool) else default):
                raise Fail(f"{where}.args.{f}: non-canonical unused argument for op {op}")
        res = st["result"]
        _check_record(res, ["err", "out", "consumed", "reqfocus", "invalidate", "capsym", "releasecap", "reason", "evkind", "evgen", "evsrc", "evpage", "evserial", "points", "hitok", "hitpage", "frameslot"], where + ".result")
        for f in ("err", "out", "capsym", "reason", "evkind", "evgen", "evsrc", "evpage", "evserial", "hitpage", "frameslot"):
            _check_int(res, f, where + ".result")
        for f in ("consumed", "reqfocus", "invalidate", "releasecap", "hitok"):
            _check_bool(res, f, where + ".result")
        if not isinstance(res["points"], list):
            raise Fail(f"{where}.result.points: not a list")
        for j, p in enumerate(res["points"]):
            _check_pt(p, f"{where}.result.points[{j}]")
        view = st["view"]
        _check_record(view, ["gen", "closed", "src", "card", "haspane", "pw", "ph", "clipfull", "rstart", "rend", "mode", "visible", "scroll", "maxscroll", "hasfocus", "focus", "hashover", "hover", "frame", "haslayout", "spans", "spane", "cells", "dirty", "dirtymb", "notif", "layouts", "prepares", "metareads", "metastale", "capactive", "capsym", "cappage", "capl", "capt", "capr", "capb", "capframe", "lastserial", "samples", "wanted", "published", "docid", "laydocid", "laypw", "layph", "laycard"], where + ".view")
        for f in ("gen", "src", "card", "pw", "ph", "rstart", "rend", "mode", "scroll", "maxscroll", "focus", "hover", "frame", "spans", "spane", "notif", "layouts", "prepares", "metareads", "capsym", "cappage", "capl", "capt", "capr", "capb", "capframe", "lastserial", "docid", "laydocid", "laypw", "layph", "laycard"):
            _check_int(view, f, where + ".view")
        for f in ("closed", "haspane", "clipfull", "visible", "hasfocus", "hashover", "haslayout", "dirty", "dirtymb", "metastale", "capactive"):
            _check_bool(view, f, where + ".view")
        for name in ("cells", "samples", "wanted", "published"):
            if not isinstance(view[name], list):
                raise Fail(f"{where}.view.{name}: not a list")
        for j, c in enumerate(view["cells"]):
            cw = f"{where}.view.cells[{j}]"
            _check_record(c, ["page", "ok", "l", "t", "r", "b"], cw)
            for f in ("page", "l", "t", "r", "b"):
                _check_int(c, f, cw)
            _check_bool(c, "ok", cw)
        for j, p in enumerate(view["samples"]):
            _check_pt(p, f"{where}.view.samples[{j}]")
        for j, k in enumerate(view["wanted"] + view["published"]):
            _check_key(k, f"{where}.view.key[{j}]")
        peer = st["peer"]
        _check_record(peer, ["rnotif", "rdirty", "rdemand"], where + ".peer")
        _check_int(peer, "rnotif", where + ".peer")
        _check_bool(peer, "rdirty", where + ".peer")
        if not isinstance(peer["rdemand"], list):
            raise Fail(f"{where}.peer.rdemand: not a list")
        for j, k in enumerate(peer["rdemand"]):
            _check_key(k, f"{where}.peer.rdemand[{j}]")
        cache = st["cache"]
        _check_record(cache, ["entries", "attempts", "clock", "nextord"], where + ".cache")
        for f in ("attempts", "clock", "nextord"):
            _check_int(cache, f, where + ".cache")
        if not isinstance(cache["entries"], list):
            raise Fail(f"{where}.cache.entries: not a list")
        for j, en in enumerate(cache["entries"]):
            ew = f"{where}.cache.entries[{j}]"
            _check_record(en, ["key", "st", "gen", "ord"], ew)
            _check_key(en["key"], ew + ".key")
            for f in ("st", "gen", "ord"):
                _check_int(en, f, ew)
        frames = st["frames"]
        _check_record(frames, ["slots", "issuance"], where + ".frames")
        _check_int(frames, "issuance", where + ".frames")
        if not isinstance(frames["slots"], list) or len(frames["slots"]) != 2:
            raise Fail(f"{where}.frames.slots: arity is not 2")
        for j, sl in enumerate(frames["slots"]):
            sw = f"{where}.frames.slots[{j}]"
            _check_record(sl, ["present", "id", "prev", "phase", "signal", "leases"], sw)
            _check_bool(sl, "present", sw)
            for f in ("id", "prev", "phase", "signal", "leases"):
                _check_int(sl, f, sw)
        counters = st["counters"]
        _check_record(counters, ["deliveries", "stale", "polls", "processed", "tprep", "tsub", "tret", "tabt", "liveleases", "acquired", "released"], where + ".counters")
        for f in counters:
            _check_int(counters, f, where + ".counters")
        worker = st["worker"]
        _check_record(worker, ["phase", "entered", "queue", "returned", "coopnext"], where + ".worker")
        _check_int(worker, "phase", where + ".worker")
        _check_bool(worker, "coopnext", where + ".worker")
        _check_task(worker["entered"], where + ".worker.entered")
        for name in ("queue", "returned"):
            if not isinstance(worker[name], list):
                raise Fail(f"{where}.worker.{name}: not a list")
            for j, t in enumerate(worker[name]):
                _check_task(t, f"{where}.worker.{name}[{j}]")
        check_row_safe(st, where)
        if op == "replace" and prev_view is not None:
            # Excluded second/invalid replacement is rejected before
            # dispatch (design.md); a trace containing it is malformed here.
            hsel = _int(args["hsel"])
            srcsel = _int(args["srcsel"])
            hgen = 1 if hsel == 1 else 0 if hsel == 2 else prev_view["gen"]
            live = (not prev_view["closed"]) and hgen == prev_view["gen"] and prev_view["gen"] != 0
            if live and (prev_view["gen"] >= 2 or srcsel < 1 or srcsel > 2 or prev_view["card"] != 120):
                raise Fail(f"{where}: excluded replace (second/invalid/card) rejected before dispatch")
        prev_view = _plain(st["view"])
    return doc


def _entry(rows, i, src, page, w):
    for en in rows[i]["cache"]["entries"]:
        if en["key"] == {"src": src, "page": page, "w": w}:
            return en
    return None


def validate_named_branches(name, rows):
    """Design branch predicates for one named trace (plain-int rows)."""
    def req(cond, what):
        if not cond:
            raise Fail(f"{name}: witness predicate failed: {what}")
    def at(i):
        return rows[i]
    if name == "arrowsTest":
        seq = [(8, 0), (10, 136), (11, 304), (11, 304), (9, 168), (8, 0)]
        for k, (f, s) in enumerate(seq):
            req(at(4 + k)["view"]["focus"] == f and at(4 + k)["view"]["scroll"] == s, f"arrows step {4+k} focus/scroll {(f, s)}")
        req(at(11)["view"]["focus"] == 10 and at(11)["view"]["scroll"] == 168, "oversized-row reveal at height 112")
        req(at(13)["view"]["focus"] == 7 and at(13)["view"]["scroll"] == 56, "top row at height 112")
        req(at(14)["view"]["focus"] == 7 and at(14)["view"]["scroll"] == 56, "top clamp saturated Up")
        req(at(16)["view"]["focus"] == 11 and at(16)["view"]["scroll"] == 336, "bottom clamp at height 112")
    elif name == "wheelTest":
        req(not at(4)["result"]["consumed"] and at(4)["view"]["scroll"] == 0, "top up bubbles")
        req(at(5)["result"]["consumed"] and at(5)["view"]["scroll"] == 1, "top down consumes")
        req(at(6)["result"]["consumed"] and at(6)["view"]["scroll"] == 0, "middle up consumes")
        req(not at(7)["result"]["consumed"], "zero bubbles")
        req(at(8)["result"]["consumed"] and at(8)["view"]["scroll"] == 304, "large down consumes to bottom")
        req(not at(9)["result"]["consumed"] and at(9)["view"]["scroll"] == 304, "bottom down bubbles")
        req(not at(11)["result"]["consumed"], "no extent bubbles")
        req(at(13)["result"]["consumed"] and at(13)["view"]["scroll"] == 303, "up from bottom consumes")
        req(at(14)["result"]["consumed"] and at(14)["view"]["scroll"] == 263 and at(14)["args"]["unit"] == 1, "line conversion")
        req(not at(15)["result"]["consumed"] and at(15)["view"]["scroll"] == 263, "hovered false bubbles")
        req(not at(16)["result"]["consumed"], "clip miss bubbles")
        req(not at(17)["result"]["consumed"] and at(17)["result"]["err"] == 0, "NaN bubbles before unit check")
        req(at(18)["result"]["err"] == 1, "invalid eligible unit Bad_Input")
    elif name == "enterTest":
        req(at(5)["result"]["evkind"] == 1 and at(5)["result"]["evpage"] == 7 and at(5)["result"]["evserial"] == 0 and at(5)["result"]["releasecap"], "Enter activates press page once")
        req(at(6)["result"]["evkind"] == 0 and not at(6)["result"]["consumed"], "matching up after Enter inert")
        req(not at(7)["result"]["consumed"], "duplicate up inert")
        req(at(8)["result"]["evkind"] == 1 and at(8)["result"]["evpage"] == 7, "second Enter fresh keyboard event")
        req(at(10)["result"]["evkind"] == 0 and not at(10)["result"]["consumed"] and at(10)["result"]["releasecap"], "outside up releases without activation")
        req(at(11)["result"]["hitok"] and at(11)["result"]["hitpage"] == 7, "live hit interior")
        req(at(12)["result"]["hitok"] and at(12)["result"]["hitpage"] == 7, "live hit right edge x=120")
        req(not at(13)["result"]["hitok"], "live hit gap x=124 misses")
        req(at(15)["view"]["capactive"] and at(16)["view"]["capactive"], "outside/back Browse moves keep capture")
        req(at(17)["result"]["evkind"] == 1 and at(17)["result"]["evpage"] == 7, "inside up after outside/back activates")
        req(at(20)["result"]["evkind"] == 0 and at(20)["result"]["consumed"] and at(20)["result"]["releasecap"], "up at (60,160) suppressed consumed")
        req(at(22)["result"]["evkind"] == 0 and not at(22)["result"]["consumed"] and at(22)["result"]["releasecap"], "up at (60,168) outside consumed=false")
    elif name == "escapeTest":
        req(at(5)["result"]["consumed"] and at(5)["result"]["releasecap"] and at(5)["result"]["reason"] == 1 and not at(5)["view"]["capactive"], "Escape releases capture")
        req(not at(6)["result"]["consumed"], "idle Escape inert")
        req(not at(7)["result"]["consumed"], "old up inert after Escape")
        req(at(9)["result"]["invalidate"] and not at(9)["view"]["hashover"] and at(9)["view"]["capactive"], "leave during capture clears hover only")
        req(at(11)["result"]["releasecap"] and at(11)["result"]["invalidate"] and not at(11)["result"]["consumed"] and at(11)["view"]["dirty"] and not at(11)["view"]["capactive"], "gap down releases and dirties")
        req(at(12)["result"]["reqfocus"] and not at(12)["result"]["consumed"], "gap down requests focus")
        req(at(13)["view"]["cappage"] == 7 and at(13)["result"]["capsym"] >= 1, "right edge x=120 captures page 7")
        req(at(14)["result"]["evkind"] == 1, "right edge up activates")
        req(at(17)["view"]["focus"] == 11 and at(17)["view"]["scroll"] == 336, "scrolled to last row")
        req(not at(18)["view"]["capactive"] and at(18)["result"]["reqfocus"], "last-row hole down no capture")
        req(not at(19)["result"]["hitok"], "last-row hole hit misses")
        req(at(20)["result"]["hitok"] and at(20)["result"]["hitpage"] == 11, "last row live hit page 11")
    elif name == "reflowTest":
        req(not at(5)["view"]["capactive"], "equal mode cancels press")
        req(not at(7)["view"]["capactive"], "equal range cancels press")
        req(at(10)["result"]["reason"] == 4 and at(10)["result"]["consumed"] and at(10)["result"]["evkind"] == 0, "resize during Browse Stale_Frame")
        req(not at(11)["view"]["hasfocus"], "reversed range removes focus")
        req(at(12)["view"]["hasfocus"] and at(12)["view"]["focus"] == 7, "restore range refocuses start")
        req(at(13)["view"]["pw"] == 120 and len(at(13)["view"]["cells"]) == 3 and at(13)["view"]["cells"][0]["page"] == 7, "one-column resize cells")
    elif name == "selectTest":
        req(at(5)["view"]["samples"] == [{"x": 5000, "y": 5000}], "select down sample")
        req(not at(6)["result"]["consumed"] and at(6)["view"]["capactive"], "Select Enter inert")
        req(at(7)["view"]["samples"][1] == {"x": 10000, "y": 10000}, "select move sample order")
        req(at(9)["result"]["evkind"] == 2 and at(9)["result"]["evpage"] == 7 and at(9)["result"]["points"] == [{"x": 5000, "y": 5000}, {"x": 10000, "y": 10000}, {"x": 0, "y": 10000}], "lasso points in sample order across reflow")
        req(at(10)["result"]["consumed"] and at(10)["view"]["scroll"] == 1, "wheel -1 pixel scrolls to 1")
        req(at(12)["result"]["evkind"] == 2 and at(12)["result"]["points"] == [{"x": 5000, "y": 2562}, {"x": 5000, "y": 2562}], "odd-scroll (5000,2562) samples")
    elif name == "fullTest":
        req(len(at(7)["view"]["samples"]) == 3, "three slots filled")
        req(at(8)["result"]["reason"] == 6 and at(8)["result"]["evkind"] == 0 and at(8)["result"]["consumed"], "fourth sample on up Storage_Full no lasso")
        req(at(12)["result"]["reason"] == 6 and at(12)["result"]["evkind"] == 0 and not at(12)["view"]["capactive"], "move overflow Storage_Full")
        req(at(16)["result"]["reason"] == 13 and at(16)["result"]["evkind"] == 0, "NaN before overflow Bad_Point")
    elif name == "replaceTest":
        req(at(5)["view"]["cappage"] == 8, "superseding down captures page 8")
        req(not at(6)["result"]["consumed"] and at(6)["view"]["capactive"], "old serial up inert, new capture survives")
        req(at(7)["result"]["evkind"] == 1 and at(7)["result"]["evpage"] == 8, "new serial up activates 8")
        req(at(9)["view"]["gen"] == 2 and at(9)["view"]["focus"] == 0 and at(9)["view"]["rstart"] == 0 and not at(9)["view"]["capactive"], "replace resets generation/focus/range/capture")
        req(at(10)["view"]["cappage"] == 0 and at(10)["result"]["capsym"] == 1, "press again on reset page 0 serial restarts")
        req(at(11)["result"]["err"] == 2, "old handle hit Stale")
        req(at(12)["result"]["err"] == 0 and not at(12)["result"]["consumed"] and at(12)["view"]["capactive"], "old capture inert even with NaN")
        req(at(13)["result"]["evkind"] == 1 and at(13)["result"]["evpage"] == 0 and at(13)["result"]["evgen"] == 2, "fresh up activates 0 in generation 2")
    elif name == "hiddenReplaceTest":
        req(not at(3)["view"]["visible"] and not at(4)["view"]["visible"], "replacement stays hidden")
        req(at(4)["view"]["gen"] == 2 and at(4)["view"]["src"] == 2, "new source and generation")
        req(at(5)["view"]["visible"], "show restores visibility")
        req(all(not at(i)["view"]["wanted"] and at(i)["worker"]["phase"] == 0
                for i in range(3, 7)), "no dispatch until visible prepare")
        key = {"src": 2, "page": 7, "w": 120}
        req(at(7)["view"]["wanted"] == [key] and _entry(rows, 7, 2, 7, 120)["st"] == 1,
            "first visible prepare requests exactly the new thumbnail")
        req(at(7)["worker"]["phase"] == 1 and at(7)["worker"]["entered"]["key"] == key,
            "worker started on the replacement source")
    elif name == "hiddenTest":
        req(not at(5)["view"]["capactive"] and not at(5)["view"]["hashover"], "hide during capture clears capture/hover")
        req(not at(6)["result"]["consumed"] and at(6)["result"]["err"] == 0, "hidden key inert")
        req(at(7)["result"]["err"] == 0, "hidden invalid key inert before enum check")
        req(at(12)["result"]["err"] == 0 and at(12)["result"]["out"] == 0 and at(12)["view"]["wanted"] == [], "hidden prepare empty ticket no demand")
        req(at(13)["view"]["wanted"] == [] and at(13)["view"]["dirty"], "show without launch, dirty")
        req(at(14)["result"]["out"] == 1 and at(15)["result"]["out"] == 0, "dirty twice via takdirty")
        req(at(16)["result"]["out"] == 1 and at(16)["view"]["notif"] == 1, "current deliver notifies")
        req(at(17)["view"]["gen"] == 2 and at(17)["view"]["notif"] == 0, "visible replace after show")
        req(at(18)["result"]["out"] == 0 and at(18)["counters"]["stale"] == 1, "obsolete deliver stale only")
        req(at(19)["result"]["out"] == 1 and at(19)["view"]["notif"] == 1, "current deliver after replace notifies")
    elif name == "emptyTest":
        req(at(3)["result"]["err"] == 1 and at(3)["result"]["frameslot"] == -1 and at(3)["view"]["dirty"], "prepare before viewport Bad_Input")
        req(at(5)["result"]["err"] == 0 and at(5)["result"]["out"] == 0 and not at(5)["view"]["dirty"], "zero-height prepare empty ticket")
        req(at(6)["result"]["out"] == 1, "abort zero-height ticket")
        req(at(8)["result"]["err"] == 0 and at(8)["result"]["out"] == 0, "empty-range prepare")
        req(at(10)["result"]["err"] == 0 and at(10)["result"]["out"] == 0, "empty-clip prepare")
    elif name == "abortTest":
        req(at(5)["result"]["frameslot"] == 0 and at(6)["result"]["frameslot"] == 1, "two empty tickets slots 0 and 1")
        req(at(7)["view"]["gen"] == 2 and not at(7)["view"]["clipfull"], "replace keeps empty clip")
        req(at(8)["result"]["err"] == 3, "third prepare Capacity")
        req(at(9)["result"]["out"] == 1 and at(10)["result"]["out"] == 0, "abort twice true then false")
        req(at(11)["result"]["err"] == 0 and at(11)["result"]["frameslot"] == 0, "prepare again slot 0")
        req(at(14)["result"]["out"] == 1 and at(15)["result"]["out"] == 0, "double close true then false")
    elif name == "reuseTest":
        req(at(5)["result"]["frameslot"] == 0, "prepare slot 0")
        req(at(6)["result"]["err"] == 0, "submit Prepared")
        req(at(7)["result"]["out"] == 1 and at(8)["result"]["out"] == 0, "signal once then duplicate rejected")
        req(at(9)["result"]["out"] == 1, "retire one")
        req(at(10)["result"]["frameslot"] == 0, "reuse slot 0 after drain")
        req(at(12)["result"]["out"] == 0, "signal old id rejected")
        req(at(13)["result"]["out"] == 0, "retire zero after rejected old signal")
        req(at(14)["result"]["out"] == 1, "signal new id false accepted")
        req(at(15)["result"]["out"] == 1 and at(16)["result"]["out"] == 0, "retire one then zero")
        req(at(19)["result"]["err"] == 1, "repeated submit Bad_Input")
        req(at(20)["result"]["out"] == 0, "submitted abort rejected")
        req(at(22)["result"]["out"] == 1, "final retire one")
    elif name == "leasedTest":
        req(at(4)["result"]["out"] == 0, "warm prepare leases 0 while pending")
        req(at(6)["result"]["out"] == 1 and at(6)["cache"]["attempts"] == 1, "gated drain installs K")
        req(at(7)["result"]["out"] == 1 and at(7)["result"]["frameslot"] == 0, "leased prepare slot 0 L=1")
        req(at(8)["result"]["out"] == 1 and at(8)["result"]["frameslot"] == 1 and at(8)["counters"]["liveleases"] == 2, "second leased prepare liveleases 2")
        req(at(9)["counters"]["liveleases"] == 1, "abort one liveleases 1")
        req(at(11)["result"]["out"] == 1 and at(11)["counters"]["liveleases"] == 1, "close keeps submitted leases 1")
        req(at(12)["result"]["out"] == 1 and at(13)["result"]["out"] == 0, "signal error once then duplicate rejected")
        req(at(14)["result"]["out"] == 1 and at(14)["counters"]["liveleases"] == 0, "retire liveleases 0")
    elif name == "oldResultTest":
        req(_entry(rows, 4, 1, 7, 120)["st"] == 1 and at(4)["worker"]["phase"] == 1, "K pending entered")
        req(_entry(rows, 6, 1, 7, 120)["st"] == 0, "hide withdraws K to Missing")
        req(len(at(7)["worker"]["returned"]) == 1, "release old returns without polling")
        req(at(8)["cache"]["attempts"] == 0 and _entry(rows, 8, 1, 7, 120)["st"] == 0 and at(8)["peer"]["rnotif"] >= 1, "old drain stale: no attempt/install, reader notified")
        req(at(9)["view"]["published"] == [], "show without launch")
        req(_entry(rows, 10, 1, 7, 120)["st"] == 1 and _entry(rows, 10, 1, 7, 120)["gen"] == 2, "reissue generation g'=2 > g=1")
        req(at(12)["cache"]["attempts"] == 1 and _entry(rows, 12, 1, 7, 120)["st"] == 2 and _entry(rows, 12, 1, 7, 120)["gen"] == 2, "fresh drain installs g' one attempt")
    elif name == "reissueTest":
        req(len(at(7)["worker"]["returned"]) == 1 and _entry(rows, 7, 1, 7, 120)["st"] == 0, "old release without polling, K missing")
        req(_entry(rows, 8, 1, 7, 120)["st"] == 1 and _entry(rows, 8, 1, 7, 120)["gen"] == 2 and _entry(rows, 8, 1, 7, 600)["st"] == 1 and at(8)["worker"]["entered"]["key"] == {"src": 1, "page": 7, "w": 120}, "reader reissue [K,F] both pending g'>g, K entered")
        req(at(9)["result"]["out"] == 1 and at(9)["cache"]["attempts"] == 0 and _entry(rows, 9, 1, 7, 120)["st"] == 1, "exactly one old slot drains, no install")
        req(at(10)["worker"]["entered"]["key"] == {"src": 1, "page": 7, "w": 600}, "F entered held before polling K")
        req(at(11)["result"]["out"] == 1 and at(11)["cache"]["attempts"] == 1 and _entry(rows, 11, 1, 7, 120)["st"] == 2 and at(11)["worker"]["phase"] == 1 and at(11)["worker"]["entered"]["key"] == {"src": 1, "page": 7, "w": 600}, "K drained while F held at entry")
        req(at(12)["result"]["out"] == 1 and at(12)["worker"]["phase"] == 0, "F released independently")
        req(at(13)["result"]["out"] == 1 and at(13)["cache"]["attempts"] == 2 and _entry(rows, 13, 1, 7, 600)["st"] == 2, "F drained independently two attempts")
    elif name == "sharedTest":
        req(_entry(rows, 6, 1, 7, 120)["gen"] == 1 and _entry(rows, 6, 1, 7, 600)["st"] == 1, "shared K generation 1 plus separate F")
        req(_entry(rows, 7, 1, 7, 120)["st"] == 1 and _entry(rows, 8, 1, 7, 120)["st"] == 1, "K survives withdraw and close")
        req(at(10)["result"]["out"] == 1 and _entry(rows, 10, 1, 7, 120)["st"] == 2 and at(10)["cache"]["attempts"] == 1 and at(10)["worker"]["entered"]["key"] == {"src": 1, "page": 7, "w": 600}, "K drained while F held")
        req(at(11)["result"]["out"] == 1 and at(11)["worker"]["phase"] == 0, "F released independently")
        req(at(12)["result"]["out"] == 1 and _entry(rows, 12, 1, 7, 600)["st"] == 2 and at(12)["cache"]["attempts"] == 2, "F drained independently")
    elif name == "distinctTest":
        req(_entry(rows, 6, 1, 7, 120)["st"] == 2, "A K ready before replace")
        req(at(7)["view"]["gen"] == 2 and at(7)["view"]["src"] == 2, "replace by B generation 2")
        req(_entry(rows, 9, 2, 7, 120)["st"] == 1 and _entry(rows, 9, 1, 7, 120)["st"] == 2, "B launches, A K stays ready")
        req(_entry(rows, 11, 2, 7, 120)["st"] == 2, "B drained ready")
        req(at(12)["result"]["out"] == 1, "leased prepare on B")
        b14 = _entry(rows, 14, 2, 7, 120)
        req((b14 is None or b14["st"] == 0) and _entry(rows, 14, 1, 7, 120)["st"] == 2, "last B release removes B resident, A survives")
        req(at(15)["result"]["out"] == 1 and at(16)["result"]["out"] == 1, "signal after close then retire lease")
    elif name == "lastReleaseTest":
        req(at(6)["worker"]["coopnext"], "cooperative cancellation armed")
        req(_entry(rows, 7, 2, 7, 120)["st"] == 1 and at(7)["worker"]["phase"] == 1, "B render held at entry")
        req(at(8)["view"]["closed"] and at(8)["worker"]["phase"] == 0 and _entry(rows, 8, 2, 7, 120)["st"] == 0 and at(8)["cache"]["attempts"] == 0, "close cancels coop callback, zero B work/attempts")
        req(at(9)["result"]["out"] == 0, "subsequent poll zero no delivery slot")
    elif name == "windowTest":
        req(at(4)["result"]["consumed"] and at(4)["view"]["scroll"] == 224, "wheel to bottom scroll 224")
        wanted = [{"src": 1, "page": page, "w": 120} for page in (9, 7, 8)]
        for i, key in enumerate(wanted):
            start = 5 + i * 3
            launch, drained = at(start), at(start + 2)
            req(launch["view"]["wanted"] == wanted and launch["view"]["published"] == [key],
                f"one visible-first launch at {start}")
            req(launch["worker"]["entered"]["key"] == key and launch["worker"]["phase"] == 1
                and not launch["worker"]["queue"], f"worker holds exactly one key at {start}")
            req(_entry(rows, start, 1, key["page"], 120)["gen"] == i + 1
                and _entry(rows, start, 1, key["page"], 120)["st"] == 1, "pending generation")
            req(drained["worker"]["phase"] == 0 and drained["cache"]["attempts"] == i + 1
                and _entry(rows, start + 2, 1, key["page"], 120)["st"] == 2, "worker drained")
        req(at(14)["result"]["out"] == 1 and at(14)["view"]["wanted"] == wanted
            and at(14)["worker"]["phase"] == 0, "warm redraw acquires only page 9")
    else:
        raise Fail(f"{name}: no branch witness defined")


def validate_named_witness(name, doc):
    """Validate one named trace against the frozen manifest + branches."""
    if name not in REPLAY_NAMED_MANIFEST:
        raise Fail(f"named witness {name}: not in manifest")
    want_states, want_rows = REPLAY_NAMED_MANIFEST[name]
    states = doc.get("states") if isinstance(doc, dict) else None
    if not isinstance(states, list) or len(states) != want_states:
        raise Fail(f"named witness {name}: {len(states) if isinstance(states, list) else 'no'} states, manifest expects {want_states} (missing/truncated witness)")
    rows = _plain(states)
    for i, (op, rel) in enumerate(want_rows):
        row = rows[i]
        if row["op"] != op:
            raise Fail(f"named witness {name} state {i}: op {row['op']!r} != manifest {op!r}")
        for f in REPLAY_OP_ARGS[op]:
            want = rel.get(f, ARGS_A0[f])
            if row["args"][f] != want:
                raise Fail(f"named witness {name} state {i}: args.{f} {row['args'][f]!r} != manifest {want!r}")
    validate_named_branches(name, rows)
    for i, st in enumerate(states):
        check_row_safe(st, f"{name} state {i}")
    return doc


def named_trace_path(named_dir, name):
    path = Path(named_dir) / f"{name}.itf.json"
    if path.is_symlink() or not path.is_file():
        raise Fail(f"named trace {name}: missing witness {path}")
    return path


def reject_fallback_diagnostics(text, where):
    low = text.lower()
    for marker in QUINT_FALLBACK_MARKERS:
        if marker in low:
            raise Fail(f"{where}: Rust evaluator fallback diagnostic {marker!r} present")
    if "typescript" in low and "rust" not in low:
        raise Fail(f"{where}: typescript evaluator used without rust evidence")


def require_marker(text, marker, where):
    if marker not in text:
        raise Fail(f"{where}: missing completion marker {marker!r}")


def require_complete_stage_log(text, where):
    lines = [line for line in text.splitlines() if line.strip()]
    if not lines or not re.fullmatch(r"exit -?\d+", lines[-1].strip()):
        raise Fail(f"{where}: partial log without terminal exit line")


def validate_replay_staging(drv, root):
    """Depth-3 staging + every required relative import resolves in-tree."""
    drv, root = Path(drv), Path(root)
    try:
        rel_root = drv.resolve().relative_to(root.resolve())
    except ValueError:
        raise Fail("replay staging: driver outside staging root")
    parts = rel_root.parts
    # Canonical: <root>/.raven/<run>/replay relative to ROOT is 3 deep from
    # ROOT; mirror: <root>/x/y/replay is 3 deep from the mirror root. In
    # both shapes the driver directory itself is exactly 3 levels below
    # its staging root anchor (ROOT resp. mirror root).
    if parts[-1] != "replay" or len(parts) < 1:
        raise Fail(f"replay staging: driver not staged as .../replay: {rel_root}")
    # Depth from the anchor that owns odin/vendor siblings: find it by
    # walking up until a sibling odin/ exists; depth must be exactly 3
    # (anchor/x/y/replay) or 1 under .raven/<run> whose parent chain to
    # ROOT is .raven/<run> (total 3 from ROOT).
    anchor = None
    for cand in [drv.resolve(), *drv.resolve().parents]:
        if (cand / "odin").is_dir() and (cand / "vendor").is_dir():
            anchor = cand
            break
    if anchor is None:
        raise Fail("replay staging: no staging anchor with odin/vendor siblings")
    depth = len(drv.resolve().relative_to(anchor).parts)
    if depth not in (1, 3):
        raise Fail(f"replay staging: driver depth {depth} from anchor {anchor}, expected 1 (.raven) or 3 (mirror x/y)")
    if depth == 1 and anchor.parent.name != ".raven":
        raise Fail("replay staging: depth-1 driver not under .raven/<run>")
    for pkg in ("catalog_view", "page_catalog", "page", "pdf_reader", "pdf_cache"):
        target = drv / "../../../odin" / pkg
        if not target.is_dir():
            raise Fail(f"replay staging: missing ../../..//odin/{pkg} via {target}")
    qo = drv / "../../../vendor/raven/quint-odin"
    if not qo.is_dir():
        raise Fail("replay staging: missing ../../../vendor/raven/quint-odin")
    resolved_qo = qo.resolve()
    if not resolved_qo.is_dir() or resolved_qo.name != "quint-odin":
        raise Fail("replay staging: quint-odin does not resolve to a quint-odin directory")
    return anchor


def validate_random_trace_dir(path, raven_root):
    """Fresh random ITF directory: under .raven, exact regular inventory."""
    path = Path(path)
    root = Path(raven_root).resolve()
    if path.is_symlink() or not path.resolve().is_relative_to(root):
        raise Fail(f"random run: stale or foreign ITF directory {path} is not under .raven")
    if not path.is_dir():
        raise Fail(f"random run: ITF directory {path} missing")
    entries = sorted(p.name for p in path.iterdir())
    files = [path / n for n in entries if n.endswith(".itf.json")]
    if len(entries) != REPLAY_RANDOM_TRACES or len(files) != REPLAY_RANDOM_TRACES:
        raise Fail(f"random run: stale trace directory {path}: {len(entries)} entries, expected {REPLAY_RANDOM_TRACES} traces")
    for f in files:
        if f.is_symlink() or not f.is_file():
            raise Fail(f"random trace {f.name}: not a regular file")
    return files




def validate_replay_manifest(evidence, report):
    """Mirror the coordinator rules for CATALOG_REPLAY_EVIDENCE/manifest.json."""
    if not isinstance(report, dict):
        raise Fail("replay manifest is not an object")
    if report.get("complete") is not True or report.get("failures") != [] or report.get("skipped") != []:
        raise Fail("replay manifest is incomplete")
    stages = report.get("stages")
    if not isinstance(stages, dict) or set(stages) != set(REPLAY_EVIDENCE_STAGES):
        raise Fail("replay manifest stage set differs")
    evidence = Path(evidence)
    seen = set()
    manifest = evidence / "manifest.json"
    if manifest.is_file() and not manifest.is_symlink():
        seen.add(manifest.resolve().stat().st_ino)
    for key, relative in stages.items():
        path = evidence / relative
        if Path(relative).is_absolute() or path.is_symlink() or not path.is_file():
            raise Fail(f"replay evidence {key}: invalid path {relative!r}")
        if not path.resolve().is_relative_to(evidence.resolve()):
            raise Fail(f"replay evidence {key}: path escapes evidence directory")
        info = path.stat()
        if not info.st_size or info.st_ino in seen:
            raise Fail(f"replay evidence {key}: empty or duplicate log")
        seen.add(info.st_ino)


REPLAY_PROD_PACKAGES = ["catalog_view", "page_catalog", "page", "pdf_reader",
                        "pdf_cache", "pdf_viewport", "heightmap"]
REPLAY_VENDOR_PACKAGES = ["gpu", "images", "paths", "text", "metal", "ui"]


def _stage_replay_driver(g, tag, root):
    """Stage replay/main.odin at depth 3 under root; return the driver dir.

    root is the staging root: the driver lives at root/replay when the
    canonical .raven layout applies, else root/x/y/replay with root/odin and
    root/vendor resolving to the verified trees (symlinks or mirror copies).
    Only the leading #+test line is stripped; all remaining bytes match.
    """
    root = Path(root)
    if (root / "x").is_dir() and (root / "x" / "y" / "replay").is_dir():
        drv = root / "x" / "y" / "replay"
    else:
        drv = root / "replay"
    drv.mkdir(parents=True, exist_ok=True)
    original = REPLAY_DRIVER.read_bytes()
    if not original.startswith(b"#+test\n"):
        raise Fail("replay driver lost its #+test guard")
    require_replay_guards(REPLAY_DRIVER)
    driver = drv / "main.odin"
    driver.write_bytes(original.split(b"\n", 1)[1])
    if driver.read_bytes() != original.split(b"\n", 1)[1]:
        raise Fail(f"{tag}: staged driver bytes differ")
    g.facts[f"{tag}_driver_sha256"] = sha256(driver.read_bytes())
    return drv


def _replay_stage_layout(g, mirror=False):
    """Return (stage_root, driver_dir) for a pristine staged build."""
    if mirror:
        root = Path(tempfile.mkdtemp(prefix="catalog-replay-mirror.", dir=RAVEN)).resolve()
        (root / "odin").symlink_to(ROOT / "odin", target_is_directory=True)
        (root / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
        drv = root / "x" / "y" / "replay"
        drv.mkdir(parents=True)
        return root, drv
    if RAVEN.resolve().is_relative_to(ROOT.resolve()):
        root = Path(tempfile.mkdtemp(prefix="catalog-replay-stage.", dir=RAVEN)).resolve()
        drv = root / "replay"
        drv.mkdir(parents=True)
        return root, drv
    return _replay_stage_layout(g, mirror=True)


def validate_replay_closure(report_text, driver, roots, compiler_root, changed=None):
    """Validate a compiler dependency export for a staged replay build.

    roots: directories whose odin/ and vendor/ trees are legitimate local
    sources (the checkout ROOT and/or a mirror root). changed: optional
    (path, bytes) of the single mutated file that must be the only staged
    production difference from the checkout.
    """
    try:
        files = json.loads(report_text)["source_files"]
    except Exception as exc:
        raise Fail(f"replay closure: invalid compiler export: {exc}") from exc
    driver = Path(driver).resolve()
    roots = [Path(r).resolve() for r in roots]
    compiler_root = Path(compiler_root).resolve()
    seen, local_dirs = set(), set()
    found_driver = False
    for name in files:
        path = Path(name)
        if not path.is_absolute():
            path = roots[0] / path
        resolved = path.resolve()
        if resolved in seen:
            raise Fail(f"replay closure: duplicate source {name}")
        seen.add(resolved)
        if not resolved.is_file() or resolved.suffix != ".odin":
            raise Fail(f"replay closure: invalid source {name}")
        if resolved == driver:
            found_driver = True
            continue
        if resolved.is_relative_to(compiler_root):
            continue
        matched = None
        for root in roots:
            for base, kind in ((root / "odin", "odin"), (root / "vendor", "vendor")):
                if resolved.is_relative_to(base):
                    matched = (kind, resolved.relative_to(base))
                    break
            if matched:
                break
        if matched is None:
            raise Fail(f"replay closure: unexpected source {name} -> {resolved}")
        kind, rel = matched
        if re.search(r"(?m)^\s*#\+test\s*$", resolved.read_text()):
            raise Fail(f"replay closure: test source in export: {rel}")
        pkg = rel.parts[0] if rel.parts else ""
        if kind == "odin" and pkg not in REPLAY_PROD_PACKAGES:
            raise Fail(f"replay closure: unexpected odin package {rel}")
        if kind == "vendor" and not ((len(rel.parts) > 1 and rel.parts[0] == "gekko" and rel.parts[1] in REPLAY_VENDOR_PACKAGES) or rel.parts[:2] == ("raven", "quint-odin")):
            raise Fail(f"replay closure: unexpected vendor source {rel}")
        if kind == "odin":
            local_dirs.add(f"odin/{pkg}")
        if changed is not None and resolved == Path(changed[0]).resolve():
            if resolved.read_bytes() != changed[1]:
                raise Fail("replay closure: mutated file content differs in export")
    if not found_driver:
        raise Fail("replay closure: staged driver missing from export")
    required = {f"odin/{p}" for p in REPLAY_PROD_PACKAGES} - {"odin/heightmap"}
    if not required <= local_dirs:
        raise Fail(f"replay closure: missing packages {sorted(required - local_dirs)}")
    if changed is not None and Path(changed[0]).resolve() not in seen:
        raise Fail("replay closure: mutated file missing from export")
    return sorted(str(p.relative_to(compiler_root)) if p.is_relative_to(compiler_root) else str(p) for p in seen)


def _build_replay_vetted(g, tag, drv, binary, roots, changed=None):
    before = (drv / "main.odin").read_bytes()
    if before != REPLAY_DRIVER.read_bytes().split(b"\n", 1)[1]:
        raise Fail(f"{tag}: staged replay differs from the checked-in driver")
    if changed is not None and changed[0].read_bytes() != changed[1]:
        raise Fail(f"{tag}: staged source differs before build")
    g.facts[f"{tag}_driver_sha256_before"] = sha256(before)
    report = g.evidence / f"{tag}-deps.json"
    g.run(f"{tag}-build", ["odin", "build", drv, "-vet", "-o:" + check_modes.product(), f"-out:{binary}",
                           "-export-dependencies:json", f"-export-dependencies-file:{report}"])
    _, odin_root, _ = g.run(f"{tag}-odin-root", ["odin", "root"])
    validate_replay_closure(report.read_text(), drv / "main.odin", roots,
                            Path(odin_root.strip()), changed=changed)
    if (Path(drv) / "main.odin").read_bytes() != before:
        raise Fail(f"{tag}: staged driver changed during build")
    g.facts[f"{tag}_driver_sha256_after"] = sha256(before)
    return binary


def _evidence_compose(g, evidence, stage, lines):
    path = evidence / f"{stage}.log"
    path.write_text("".join(lines))
    if not path.is_file() or path.stat().st_size == 0:
        raise Fail(f"replay evidence {stage}: empty log")
    return f"{stage}.log"


def _stage_log_text(g, name):
    for rec in g.stages:
        if rec["name"] == name:
            return Path(rec["log"]).read_text(errors="replace")
    return ""


def _parse_replay_failure(text):
    # The driver prints the trace argv path first; it may contain spaces
    # (e.g. a checkout with spaces), so match up to " step, not \S+.
    m = re.search(r"^(.+) step (\d+) action (\S+) kind STATE_MISMATCH$", text, re.M)
    fields = re.findall(r"^  field (\S+): expected (\S+) actual (.+)$", text, re.M)
    return (m, fields)


def stage_replay(g):
    """Lean proof, named witnesses, random traces, vetted replay, closure
    validation and precise mutation controls for the public catalog replay."""
    evidence_env = os.environ.get("CATALOG_REPLAY_EVIDENCE")
    if evidence_env:
        evidence = Path(evidence_env)
        evidence.mkdir(parents=True, exist_ok=True)
        if not evidence.is_dir():
            raise Fail("CATALOG_REPLAY_EVIDENCE is not a directory")
    else:
        evidence = g.evidence / "replay-evidence"
        evidence.mkdir(parents=True, exist_ok=True)
    logs = {}
    try:
        _stage_replay_inner(g, evidence, logs)
    except Fail as exc:
        manifest = {"complete": False, "failures": [str(exc)], "skipped": [],
                    "stages": {k: v for k, v in logs.items()
                               if (evidence / v).is_file() and (evidence / v).stat().st_size}}
        (evidence / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
        raise
    manifest = {
        "complete": True, "failures": [], "skipped": [],
        "stages": {k: logs[k] for k in REPLAY_EVIDENCE_STAGES},
        "facts": g.facts.get("replay", {}),
    }
    (evidence / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    validate_replay_manifest(evidence, _strict_json_loads((evidence / "manifest.json").read_bytes()))
    g.facts["replay_evidence"] = str(evidence)
    g.say(f"replay evidence: {evidence}")


def _stage_replay_inner(g, evidence, logs):
    facts = g.facts.setdefault("replay", {})
    # --- tools: pinned quint / rust evaluator presence ---
    _, out, _ = g.run("replay-quint-version", ["quint", "--version"])
    if "0.35.0" not in out:
        raise Fail(f"Quint is not the pinned 0.35.0: {out.strip()}")
    facts["quint"] = out.strip().splitlines()[0] if out.strip() else ""
    _, qpath, _ = g.run("replay-quint-which", ["mise", "which", "quint"])
    facts["quint_path"] = qpath.strip()
    qbin = Path(qpath.strip())
    if not (qbin.is_file() and os.access(qbin, os.X_OK)):
        raise Fail(f"quint binary is not an executable file: {qbin}")
    qhash = sha256(qbin.read_bytes())
    facts["quint_binary_sha256"] = qhash
    if qhash != QUINT_BINARY_SHA256:
        raise Fail(f"quint (Rust evaluator) binary sha256 {qhash} != pinned {QUINT_BINARY_SHA256}")
    if "github-quint-co-quint/0.35.0" not in str(qbin.resolve()):
        raise Fail(f"quint binary not from pinned 0.35.0 install: {qbin.resolve()}")

    # --- lean: reviewed Replay.lean proof ---
    lean_text = REPLAY_LEAN.read_text()
    code = re.sub(r"--[^\n]*", "", re.sub(r"/-.*?-/", "", lean_text, flags=re.S))
    if re.search(r"\b(sorry|admit|axiom|unsafe|native_decide|implemented_by|extern)\b|\bIO\b", code):
        raise Fail("Replay.lean uses sorry, admit, axiom, unsafe, native_decide, extern or IO")
    facts["replay_lean_sha256"] = sha256(REPLAY_LEAN.read_bytes())
    facts["replay_lean_theorems"] = len(re.findall(r"^theorem\s", code, re.M))
    olean = g.evidence / "replay-olean"
    olean.mkdir()
    _, lout, lerr = g.run("replay-lean-prove", [RAVEN / "raven", "lean", "prove", "tests/catalog-view/replay-spec/Replay.lean"],
          extra_env={"RAVEN_LEAN_OLEAN": str(olean), "LEAN_PATH": str(olean)})
    require_complete_stage_log(_stage_log_text(g, "replay-lean-prove"), "replay-lean-prove")
    require_marker(lout + lerr, "axiom audit ok", "replay-lean-prove")
    if "standard axioms" not in (lout + lerr) and "propext" not in (lout + lerr):
        raise Fail("replay-lean-prove: axiom audit did not report the standard axioms")
    logs["lean"] = _evidence_compose(g, evidence, "lean", [
        f"sha256 {facts['replay_lean_sha256']} tests/catalog-view/replay-spec/Replay.lean\n",
        _stage_log_text(g, "replay-lean-prove"),
        _stage_log_text(g, "replay-quint-version"),
    ])

    # --- closure: stage the driver and vet-build it (pristine) ---
    stage_root, _drv_mirror = _replay_stage_layout(g)
    drv = _stage_replay_driver(g, "replay", stage_root)
    facts["replay_stage_root"] = str(stage_root)
    # depth-3 + required-import resolution preflight (all relative imports,
    # including vendor/raven/quint-odin, before any build)
    validate_replay_staging(drv, stage_root)
    if (drv / "../../../odin/catalog_view").resolve() != PKG.resolve():
        raise Fail("staged replay does not resolve to the checkout catalog_view")
    binary = g.evidence / "catalog-replay.bin"
    _build_replay_vetted(g, "replay", drv, binary, [stage_root.resolve(), ROOT.resolve()])
    logs["closure"] = _evidence_compose(g, evidence, "closure", [
        f"stage_root {stage_root}\ndriver {drv}\n",
        _stage_log_text(g, "replay-build"),
    ])

    # --- witnesses: quint check + named ITF generation and validation ---
    g.run("replay-quint-check", [RAVEN / "raven", "quint", "check", "tests/catalog-view/model.qnt"])
    named_dir = Path(tempfile.mkdtemp(prefix="catalog-replay-named.", dir=RAVEN)).resolve()
    _, nout, nerr = g.run("replay-named-gen", ["quint", "test", "tests/catalog-view/model.qnt", "--backend", "rust",
                              "--match", "Test$", "--max-samples=1",
                              f"--seed={REPLAY_SEED_NAMED}", "--out-itf", str(named_dir / "{test}.itf.json")])
    require_complete_stage_log(_stage_log_text(g, "replay-named-gen"), "replay-named-gen")
    require_marker(nout + nerr, f"{len(REPLAY_TESTS)} passing", "replay-named-gen")
    reject_fallback_diagnostics(nout + nerr, "replay-named-gen")
    named = {}
    for name in REPLAY_TESTS:
        path = named_trace_path(named_dir, name)
        doc = validate_itf_trace(path.read_bytes())
        validate_named_witness(name, doc)
        if name == "hiddenReplaceTest":
            fixture = HERE / "hidden-replace.itf.json"
            saved = validate_itf_trace(fixture.read_bytes())
            validate_named_witness(name, saved)
            if saved["states"] != doc["states"] or saved["vars"] != doc["vars"]:
                raise Fail("hidden replacement trace diverged from the checked-in regression")
            facts["hidden_replacement_fixture_sha256"] = sha256(fixture.read_bytes())
        named[name] = path
        facts[f"trace_{name}_sha256"] = sha256(path.read_bytes())
        facts[f"trace_{name}_states"] = len(doc["states"])
    extra = {p.name for p in named_dir.iterdir()}
    if extra != {f"{n}.itf.json" for n in REPLAY_TESTS}:
        raise Fail(f"named trace inventory differs: {sorted(extra)}")
    logs["witnesses"] = _evidence_compose(g, evidence, "witnesses", [
        _stage_log_text(g, "replay-quint-check"), _stage_log_text(g, "replay-named-gen"),
        "".join(f"{n} states={facts[f'trace_{n}_states']} sha256={facts[f'trace_{n}_sha256']}\n" for n in REPLAY_TESTS),
    ])

    # --- random: pinned raven runner over the staged driver ---
    _, rout, _ = g.run("replay-random", [RAVEN / "raven", "quint", "test", "tests/catalog-view/model.qnt",
                                         "safe", str(REPLAY_RANDOM_TRACES), str(REPLAY_DEPTH),
                                         str(REPLAY_SEED_RANDOM)],
                       extra_env={"RAVEN_RUNNER": str(drv), "RAVEN_QUINT_KEEP_ALL": "1"})
    require_complete_stage_log(_stage_log_text(g, "replay-random"), "replay-random")
    reject_fallback_diagnostics(rout, "replay-random")
    hits = re.findall(r"^ITF directory (.+) \(seed 12346\)$", rout, re.M)
    if len(hits) != 1:
        raise Fail(f"random run: expected one ITF directory line, got {hits}")
    rand_dir = Path(hits[0])
    if not rand_dir.is_absolute():
        rand_dir = (ROOT / hits[0])
    rand_dir = rand_dir.resolve()
    files = validate_random_trace_dir(rand_dir, RAVEN)
    histogram = {}
    rand_hashes = {}
    for path in files:
        if path.is_symlink() or not path.is_file():
            raise Fail(f"random trace {path.name}: not a regular file")
        doc = validate_itf_trace(path.read_bytes())
        if len(doc["states"]) != REPLAY_DEPTH + 1:
            raise Fail(f"random trace {path.name}: {len(doc['states'])} states, expected {REPLAY_DEPTH + 1}")
        rand_hashes[path.name] = sha256(path.read_bytes())
        for st in doc["states"]:
            histogram[st["op"]] = histogram.get(st["op"], 0) + 1
    facts["random_traces"] = len(files)
    facts["random_histogram"] = histogram
    facts["random_trace_sha256"] = rand_hashes
    logs["random"] = _evidence_compose(g, evidence, "random", [
        rout, _stage_log_text(g, "replay-random"),
        "histogram " + json.dumps(histogram, sort_keys=True) + "\n",
        "".join(f"{n} sha256={h}\n" for n, h in sorted(rand_hashes.items())),
    ])

    def require_replayed(text, where, count):
        require_complete_stage_log(_stage_log_text(g, where), where)
        m = re.search(r"Replayed (\d+) traces \(catalog_view\) leaks=0 bad_frees=0", text)
        if not m or int(m.group(1)) != count:
            raise Fail(f"{where}: expected 'Replayed {count} traces (catalog_view) leaks=0 bad_frees=0', got {text[-400:]!r}")

    # --- replay: vetted binary over every named trace ---
    _, rout2, _ = g.run("replay-named-run", [binary] + [str(named[n]) for n in REPLAY_TESTS])
    require_replayed(rout2, "replay-named-run", len(REPLAY_TESTS))
    # Pinned Raven quint replay on every named trace with the staged driver.
    _, pout, perr = g.run("replay-pinned-run", [RAVEN / "raven", "quint", "replay"] + [str(named[n]) for n in REPLAY_TESTS],
                          extra_env={"RAVEN_RUNNER": str(drv)})
    require_replayed(pout + perr, "replay-pinned-run", len(REPLAY_TESTS))
    logs["replay"] = _evidence_compose(g, evidence, "replay", [
        _stage_log_text(g, "replay-named-run"),
        _stage_log_text(g, "replay-pinned-run"),
        "".join(f"{n} sha256={facts[f'trace_{n}_sha256']}\n" for n in REPLAY_TESTS),
    ])

    # --- worker: vetted binary over the six barrier traces, individually ---
    worker_lines = []
    for name in REPLAY_WORKER_TESTS:
        _, wout, _ = g.run(f"replay-worker-{name}", [binary, str(named[name])])
        require_replayed(wout, f"replay-worker-{name}", 1)
        worker_lines.append(_stage_log_text(g, f"replay-worker-{name}"))
    logs["worker"] = _evidence_compose(g, evidence, "worker", worker_lines)

    # --- vetted: vetted binary re-runs named + random traces ---
    _, vout, _ = g.run("replay-vetted-run", [binary] + [str(named[n]) for n in REPLAY_TESTS] + [str(p) for p in files])
    require_replayed(vout, "replay-vetted-run", len(REPLAY_TESTS) + len(files))
    logs["vetted"] = _evidence_compose(g, evidence, "vetted", [
        _stage_log_text(g, "replay-vetted-run"),
        f"driver_sha256={g.facts.get('replay_driver_sha256')}\n",
        f"named={len(REPLAY_TESTS)} random={len(files)}\n",
    ])

    # Re-hash every input trace after replay: replay must not mutate inputs.
    for name in REPLAY_TESTS:
        if sha256(named[name].read_bytes()) != facts[f"trace_{name}_sha256"]:
            raise Fail(f"named trace {name}: changed during replay (post-replay re-hash mismatch)")
    for path in files:
        if sha256(path.read_bytes()) != rand_hashes[path.name]:
            raise Fail(f"random trace {path.name}: changed during replay (post-replay re-hash mismatch)")

    # --- mutations: pristine / mutated / restored precise controls ---
    logs["mutations"] = _evidence_compose(g, evidence, "mutations",
                                          _replay_mutations(g, named))


def require_control_divergence(text, trace_path, step, op, field, expected, actual):
    match, fields = _parse_replay_failure(text)
    if (not match or match.groups() != (str(trace_path), str(step), op)
            or len(re.findall(r"^.+ step [0-9]+ action \S+ kind ", text, re.M)) != 1
            or not fields or fields[0] != (field, expected, actual)
            or "Replayed " in text or "bad_frees=" in text or "leaks=" in text):
        raise Fail(f"{trace_path}: expected {op} at {step} with {field} {expected} != {actual}")


def require_control_success(stdout, stderr, stage):
    if stdout.strip() != "Replayed 1 traces (catalog_view) leaks=0 bad_frees=0" or stderr.strip():
        raise Fail(f"{stage}: incomplete or contradictory control success")


def _replay_mutations(g, named):
    """Single-anchor semantic mutations with exact first divergences."""
    mirror = Path(tempfile.mkdtemp(prefix="catalog-replay-mirror-src.", dir=RAVEN)).resolve()
    for pkg in REPLAY_PROD_PACKAGES:
        dst = mirror / "odin" / pkg
        dst.mkdir(parents=True)
        for src in (ROOT / "odin" / pkg).glob("*.odin"):
            if not src.name.endswith("_test.odin"):
                shutil.copyfile(src, dst / src.name)
    for pkg in REPLAY_VENDOR_PACKAGES:
        (mirror / "vendor" / "gekko" / pkg).parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(ROOT / "vendor" / "gekko" / pkg, mirror / "vendor" / "gekko" / pkg,
                        ignore=shutil.ignore_patterns("*_test.odin"))
    shutil.copytree(ROOT / "vendor" / "raven" / "quint-odin", mirror / "vendor" / "raven" / "quint-odin")
    drv_root = mirror / "x" / "y"
    drv_root.mkdir(parents=True)
    drv = drv_root / "replay"
    drv.mkdir()
    # Stage via the shared helper by pointing its root at the mirror root.
    original = REPLAY_DRIVER.read_bytes()
    (drv / "main.odin").write_bytes(original.split(b"\n", 1)[1])
    for path in mirror.rglob("*"):
        if path.is_file():
            path.chmod(0o444)
    cases = [
        ("hidden", ROOT / "odin" / "catalog_view" / "view.odin",
         "nv.visible = old.visible",
         "nv.visible = old.visible\n\tif !old.visible {pc.cache_set_visible(nv.cache, nv.consumer, false)}",
         "hiddenReplaceTest", 7, "cache.pending", "true", "false"),
        ("nav", ROOT / "odin" / "catalog_view" / "nav.odin",
         "return min(max(s, lo), hi)", "return min(max(a, 0), max_scroll)",
         "arrowsTest", 5, "view.scroll", "136", "168"),
        ("pages", ROOT / "odin" / "pdf_reader" / "pages.odin",
         "if intrinsics.atomic_load_explicit(&t.gpu_state, .Acquire) != GPU_PENDING {",
         "if false {  // MUTATED duplicate-completion guard bypassed",
         "reuseTest", 8, "result.out", "0", "1"),
    ]
    lines = []
    for tag, src_path, anchor, replacement, trace, step, field, exp, act in cases:
        rel = src_path.relative_to(ROOT)
        original_text = src_path.read_text()
        if original_text.count(anchor) != 1:
            raise Fail(f"mutation {tag}: anchor is not unique in {rel}")
        staged_file = mirror / rel
        if staged_file.read_bytes() != src_path.read_bytes():
            raise Fail(f"mutation {tag}: mirror baseline differs for {rel}")
        def build_run(suffix, text=None):
            expected = (original_text if text is None else text).encode()
            if text is not None:
                staged_file.chmod(0o644)
                staged_file.write_bytes(expected)
                staged_file.chmod(0o444)
            b = g.evidence / f"mutation-{tag}-{suffix}.bin"
            _build_replay_vetted(g, f"mutation-{tag}-{suffix}", drv, b,
                                 [mirror], changed=(staged_file, expected))
            g.facts[f"mutation_{tag}_{suffix}_sha256"] = sha256(expected)
            return b
        trace_path = str(named[trace])
        trace_hash = sha256(named[trace].read_bytes())
        op = REPLAY_NAMED_MANIFEST[trace][1][step][0]
        # pristine baseline
        base_bin = build_run("baseline")
        rc, out, _err = g.run(f"mutation-{tag}-baseline-run", [base_bin, str(named[trace])])
        require_control_success(out, _err, f"{tag} baseline")
        lines.append(_stage_log_text(g, f"mutation-{tag}-baseline-run"))
        lines.append(f"mutation {tag} baseline exit={rc} trace={trace}\n")
        # mutated: expect exit 1 with the exact first divergence
        mut_bin = build_run("mutant", original_text.replace(anchor, replacement))
        try:
            _, stdout, stderr = g.run(f"mutation-{tag}-run", [mut_bin, trace_path], ok=(1,))
            lines.append(_stage_log_text(g, f"mutation-{tag}-run"))
            require_control_divergence(stdout + stderr, trace_path, step, op, field, exp, act)
        finally:
            staged_file.chmod(0o644)
            staged_file.write_bytes(original_text.encode())
            staged_file.chmod(0o444)
        if staged_file.read_bytes() != src_path.read_bytes():
            raise Fail(f"mutation {tag}: restore digest mismatch")
        rest_bin = build_run("restored")
        _, out, err = g.run(f"mutation-{tag}-restored-run", [rest_bin, trace_path])
        require_control_success(out, err, f"{tag} restored")
        if sha256(named[trace].read_bytes()) != trace_hash:
            raise Fail(f"mutation {tag}: witness changed")
        lines.append(_stage_log_text(g, f"mutation-{tag}-restored-run"))
        lines.append(f"mutation {tag} restored ok field={field} expected={exp} actual={act} step={step}\n")
        g.facts.setdefault("replay", {})[f"mutation_{tag}"] = {"step": step, "field": field, "expected": exp, "actual": act}
    return lines


def require_complete_catalog(facts):
    """Only combine evidence produced by this invocation, never a prior manifest."""
    replay = facts.get("replay", {})
    if (replay.get("random_traces") != REPLAY_RANDOM_TRACES or
            not all(replay.get("mutation_" + name) for name in ("hidden", "nav", "pages")) or
            not all(replay.get(f"trace_{name}_sha256") for name in REPLAY_TESTS)):
        raise Fail("incomplete catalog replay")
    if (not facts.get("lean_audited") or not facts.get("production_sources_compiler") or
            not facts.get("consumer_linked_libraries") or facts.get("pressure_cases") != PRESSURE_CASES):
        raise Fail("missing proof, closure, consumer or pressure checks")
    for mode in check_modes.modes():
        if (not facts.get("native_tests_expected") or
                facts.get(f"native_{mode}_tests") != facts["native_tests_expected"] or
                not all(facts.get(f"{item}_{mode}") for item in
                        ("pixels", "snapshots", "turn_states", "window_work"))):
            raise Fail(f"incomplete native evidence for {mode}")
    for tag in ("generation", "partial", "retained", "incoming", "prefetch"):
        phases = [facts.get(f"lifecycle-{tag}-{phase}", {}) for phase in
                  ("clean", "base", "restored", "after", "mutant")]
        clean = phases[0].get("sha256")
        if (not clean or any(row.get("sha256") != clean or row.get("errors") != [] for row in phases[:4])
                or not phases[4].get("errors") or phases[4].get("sha256") in (None, clean)):
            raise Fail(f"incomplete lifecycle evidence for {tag}")


def main():
    argv = sys.argv[1:]
    replay_only = "--replay-only" in argv
    if argv not in ([], ["--replay-only"]):
        print(f"usage: check.py [--replay-only] (got {argv!r})", file=sys.stderr)
        return 2
    g = Gate()
    verdict, error = "fail", None
    try:
        g.run("harness-selftest", [sys.executable, "-B", "tests/catalog-view/test_gate.py"])
        stage_tools(g)
        stage_audit(g)
        if replay_only:
            stage_replay(g)
            verdict = "pass"
            g.say("replay-only: pass (full catalog gate not requested)")
            return 0 if verdict == "pass" else 1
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
        stage_pressure(g, stage_native(g, lean))
        stage_consumer(g)
        stage_deps(g)
        stage_replay(g)
        require_complete_catalog(g.facts)
        verdict = "pass"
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
