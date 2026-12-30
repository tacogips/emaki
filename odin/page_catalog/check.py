"""Fail-closed gate for odin/page_catalog.

    mise run build:port-raven
    mise exec -- python -B odin/page_catalog/check.py [--seed N] [--promote-regressions]

Scope: this package only. It never runs the repository-wide `mise run test` and
never rebuilds bin/raven. Every command is a foreground subprocess started
from an argument array and waited through terminal exit. Per-run evidence
(manifest.json, combined.log and one log per stage with command, cwd, seed,
exit status and completion marker) goes to a fresh exclusive
page-catalog-run.* in the Raven output directory. The gate never reads, writes or truncates
page-catalog-check.log in the Raven output directory: the calling workflow owns that file and may hold
it open while this process runs (all gate output goes to stdout and the run
directory). Scratch space is a private run directory under
$ODIN_BUILD_ROOT/<checkout>-<hash> (resolved by scripts/odin_paths.py with
ODIN_BUILD_ROOT pinned below the Raven output directory) that is removed on exit. HOME is
preserved so offline tool caches resolve.

Stages, in order (a failure stops the run and the verdict is "fail"):
  preflight   tool versions, pinned Raven digest, cached Quint Rust evaluator
  boundary    compiler source closure allowlist, #+test discipline, vetted
              checks and builds, native tests in debug (and speed in the release check) with memory
              tracking, named required tests, consumer linkage
  compare     public Odin procedures, evaluated Lean definitions and an
              independent Python reference on one boundary corpus
  lean        proof audit, olean build, oracle evaluation
  quint       typecheck, directed runs, seeded random generation, replay
  staging     the clean result reproduced in an isolated staged copy
  mutants     single-edit production mutants, each killed for the intended
              reason; only after every baseline stage is green
Exit status 0 only when every stage and control succeeded. Sampling is bounded
evidence, not a proof of all event histories; the Lean theorems cover integer
arithmetic only (see implementation.md for the scope split).
"""

import argparse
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

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
from catalog_capture import run_capture
import check_modes  # noqa: E402
PKG = ROOT / "odin" / "page_catalog"
def raven_output():
    return raven_home.output_dir()

EVALUATOR = Path.home() / ".quint" / "rust-evaluator-v0.8.0" / "quint_evaluator"
MODES = check_modes.select(("debug", ["-debug", "-o:none"]), ("speed", ["-o:speed"]))
M = 2**32 - 1
FORBIDDEN_FLAGS = ("-disable-assert", "-no-bounds-check")
PRODUCTION = {"range.odin", "grid.odin", "gesture.odin"}
LIBSYSTEM = "/usr/lib/libSystem.B.dylib"

DIRECTED = [
    "activeNoneTest", "browseReleaseTest", "enterActivateTest", "lassoCrossPageTest", "escapeTest",
    "modeCancelTest", "documentCancelTest", "frameCancelTest", "replacementStaleTest", "invalidTest",
    "overflowDownTest", "overflowMoveTest", "overflowUpTest", "exactFillTest",
]
DIRECTED_WITNESSES = [
    "Active_None", "Down_Miss", "Browse_Activate", "Browse_Miss_Release", "Enter_Activate", "Enter_Retires_Press",
    "Enter_Ignored", "Lasso_Done", "Lasso_Clamped", "Sample_Appended", "Escape_Cancel", "Mode_Cancel",
    "Document_Cancel", "Frame_Cancel", "Replacement", "Stale_Up", "Invalid_Bad_Layout", "Invalid_Document_Mismatch",
    "Invalid_Bad_Aspect_Count", "Invalid_Bad_Point_Down", "Invalid_Bad_Point_Move", "Invalid_Bad_Point_Up",
    "Invalid_Bad_Document", "Invalid_Bad_Mode", "Overflow_Down", "Overflow_Move", "Overflow_Up",
    "Inert_After_Overflow",
]
RANDOM_CORE_WITNESSES = ["Active_None", "Down_Miss", "Replacement", "Sample_Appended"]
REQUIRED_TESTS = [
    "test_storage_exhaustion", "test_hot_path_never_allocates", "test_two_pow_32_pages", "test_seam_and_fractional_scroll",
    "test_aspect_collapse_after_translation", "test_to_norm_dyadic_table", "test_nil_zero_and_copied_owner",
    "test_down_precedence",
]
REQUIRED_THEOREMS = [
    "canon_valid", "absolute_isSome_iff", "absolute_in_range", "local_of_absolute", "absolute_of_local",
    "absolute_none_beyond", "local_none_outside", "empty_rejects", "endpoint_product_le", "clipped_add_le",
    "rowsOf_cover", "rowsOf_minimal", "rowsOf_le", "pagesForRows_bounds", "rowPages_bounds", "rowPages_last",
    "expand_encloses", "expand_length", "visibleRows_empty", "visibleRows_bounds", "visibleRows_covers",
    "sat_bounds", "sat_id", "sat_low", "sat_high", "satPt_bounds", "norm_floor", "norm_bounds",
    "norm_witness_low", "norm_witness_interior", "norm_witness_endpoint", "norm_witness_high", "satPt_witness_mixed",
]


class Fail(Exception):
    pass


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def file_sha(path):
    return sha256(Path(path).read_bytes())


class Gate:
    def __init__(self, seed, promote):
        self.seed = seed
        self.promote = promote
        self.started = time.time()
        self.stages = []
        self.facts = {}
        self.verdict = "fail"
        self.error = None
        self.evidence = Path(tempfile.mkdtemp(prefix="page-catalog-run.", dir=raven_output()))
        (self.evidence / "stages").mkdir()
        (self.evidence / "bin").mkdir()
        self.combined = open(self.evidence / "combined.log", "w", encoding="utf-8")
        self.env = os.environ.copy()
        self.env["ODIN_BUILD_ROOT"] = str(raven_output() / "odin-build")
        self.scratch = None
        self.say(f"manifest: {self.evidence / 'manifest.json'}")
        self.say(f"combined log: {self.evidence / 'combined.log'}")
        self.say(f"seed: {seed}")

    def say(self, text):
        print(text, flush=True)
        self.combined.write(text + "\n")
        self.combined.flush()

    def run(self, name, argv, *, cwd=ROOT, env=None, timeout=1800, ok=(0,), stdin_path=None, extra_env=None):
        """Runs one foreground command to exit; returns (rc, stdout, stderr)."""
        argv = [str(a) for a in argv]
        for flag in FORBIDDEN_FLAGS:
            if flag in argv:
                raise Fail(f"{name}: forbidden flag {flag}")
        index = len(self.stages)
        log = self.evidence / "stages" / f"{index:03d}-{re.sub(r'[^A-Za-z0-9_.-]+', '_', name)}.log"
        use_env = dict(env or self.env)
        use_env.update({k: str(v) for k, v in (extra_env or {}).items()})
        record = {
            "name": name, "argv": argv, "cwd": str(cwd), "seed": self.seed,
            "env_extra": {k: str(v) for k, v in (extra_env or {}).items()},
            "stdin": str(stdin_path) if stdin_path else None, "timeout_s": timeout, "log": str(log), "status": "running",
        }
        self.stages.append(record)
        started = time.time()
        stdin = open(stdin_path, "rb") if stdin_path else subprocess.DEVNULL
        try:
            proc = run_capture(argv, cwd=cwd, env=use_env, stdin=stdin, timeout=timeout)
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
        log.write_bytes(
            f"$ {' '.join(argv)}\n(cwd {cwd})\n".encode() + out + b"\n--- stderr ---\n" + err
            + f"\nexit {rc}\nCOMPLETE\n".encode()
        )
        record.update(exit=rc, elapsed_s=elapsed, status="ok" if rc in ok else "fail", complete=True)
        self.say(f"stage {name}: exit {rc} in {elapsed}s log {log}")
        if rc not in ok:
            tail = (out + b"\n" + err).decode("utf-8", "replace")[-1800:]
            self.combined.write(tail + "\n")
            raise Fail(f"{name}: exit {rc}, expected {ok} (log {log})")
        return rc, out.decode("utf-8", "replace"), err.decode("utf-8", "replace")

    def write_manifest(self):
        data = {
            "verdict": self.verdict, "error": self.error, "seed": self.seed, "checkout": str(ROOT), "cwd": str(ROOT),
            "started": time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(self.started)),
            "elapsed_s": round(time.time() - self.started, 3), "facts": self.facts, "stages": self.stages,
            "environment": {k: self.env.get(k) for k in ("HOME", "ODIN_BUILD_ROOT", "TMPDIR", "TMP", "TEMP", "PATH")},
        }
        path = self.evidence / "manifest.json"
        path.write_text(json.dumps(data, indent=2, sort_keys=True, default=str) + "\n")
        return path


# ---------------------------------------------------------------------------
# Preflight

def require_tools(g):
    for tool in ("odin", "lean", "quint", "mise", "otool"):
        if not shutil.which(tool):
            raise Fail(f"missing tool: {tool}")
    cli = raven_home.raven()
    if not (cli.is_file() and os.access(cli, os.X_OK)):
        raise Fail('bin/raven is missing; run `mise run build:port-raven` first')
    g.facts["raven_cli"] = str(cli)
    g.facts["raven_cli_sha256"] = file_sha(cli)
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
    g.facts["quint_evaluator_sha256"] = file_sha(EVALUATOR)


def scratch_dir(g):
    _, out, _ = g.run("odin-paths", [sys.executable, "-B", "scripts/odin_paths.py"])
    # odin_paths resolves the checkout's output link before adding its hash.
    root = Path(out.strip()).resolve()
    if not root.is_dir() or root.parent != raven_output().resolve() / "odin-build":
        raise Fail(f"build root is not below the Raven output directory: {root}")
    g.scratch = Path(tempfile.mkdtemp(prefix="run.", dir=root))
    for key in ("TMPDIR", "TMP", "TEMP"):
        g.env[key] = str(g.scratch)
    g.facts["scratch"] = str(g.scratch)


# ---------------------------------------------------------------------------
# Independent Python reference (written from design.md; shares nothing with
# the Odin package or with Verified.lean)

def canon(count, s, e):
    end = min(e, count)
    return min(s, end), end


def rows_of(n, c):
    return -(-n // c)


def ref_abs(count, s, e, i, mut=None):
    st, en = canon(count, s, e)
    n = en - st
    limit = n + 1 if mut == "abs-off-by-one" else n
    return str(st + i) if i < limit else "-"


def ref_loc(count, s, e, p, mut=None):
    st, en = canon(count, s, e)
    return str(p - st) if st <= p < en else "-"


def ref_pages(count, s, e, c, a, b, mut=None):
    st, en = canon(count, s, e)
    n = en - st
    if c == 0 or a > b or b > rows_of(n, c):
        return "-"
    base = 0 if mut == "no-range-base" else st
    return f"{base + min(n, a * c)} {base + min(n, b * c)}"


def ref_row(count, s, e, c, r, mut=None):
    st, en = canon(count, s, e)
    n = en - st
    if c == 0 or r >= rows_of(n, c):
        return "-"
    return f"{st + min(n, r * c)} {st + min(n, (r + 1) * c)}"


def v_valid(count, s, e, c, scroll, h):
    st, en = canon(count, s, e)
    rows = rows_of(en - st, c) if c else 0
    return 1 <= c <= M and 120 * c <= 2**52 and scroll + h <= 2**52 and rows * 160 <= 2**52


def ref_visible(count, s, e, c, scroll, h, mut=None):
    st, en = canon(count, s, e)
    n = en - st
    rows = rows_of(n, c)
    if h == 0 or rows == 0:
        f, l = 0, 0
    else:
        a = min(rows, scroll // 160)
        b = min(rows, -(-(scroll + h) // 160))
        f = a - min(1, a)
        l = b if mut == "no-upper-overscan" else b + min(1, rows - b)
    base = 0 if mut == "no-range-base" else st
    lo, hi = base + min(n, f * c), base + min(n, l * c)
    return f"{f} {l} {lo} {hi}"


def sat(z):
    return max(0, min(10000, z))


def ref_norm(k, mut=None):
    x, y = sat(k * 10000 // 1024), sat((1024 - k) * 10000 // 1024)
    if mut == "norm-endpoint" and k >= 1024:
        x = 9999
    return f"{x} {y}"


class Cases:
    """Deterministic, versioned boundary corpus. Every case has a unique readable id."""

    VERSION = 1

    def __init__(self, seed):
        self.items = {}
        self.build(random.Random(seed))

    def add(self, fam, args, line_args, expected):
        cid = fam + "." + ".".join(str(a) for a in args)
        if cid in self.items:
            return
        # Every u32 operand must fit u32 (the producer parses exactly); index is u64, k is signed.
        u32_args = args[:-1] if fam == "A" else (args[:-1] if fam == "N" else args)
        if fam == "N":
            u32_args = ()
        if fam == "V":
            u32_args = args[:4]
        if fam == "A":
            u32_args = args[:3]
        if any(not (0 <= a <= M) for a in u32_args) or (fam == "A" and not 0 <= args[3] < 2**64):
            return
        if fam == "V" and (args[4] < 0 or args[5] < 0):
            return
        self.items[cid] = {"line": f"{fam} {cid} " + " ".join(str(a) for a in line_args), "fam": fam,
                           "args": args, "expected": expected}

    def a(self, count, s, e, i):
        self.add("A", (count, s, e, i), (count, s, e, i), ref_abs(count, s, e, i))

    def l(self, count, s, e, p):
        self.add("L", (count, s, e, p), (count, s, e, p), ref_loc(count, s, e, p))

    def p(self, count, s, e, c, a, b):
        self.add("P", (count, s, e, c, a, b), (count, s, e, c, a, b), ref_pages(count, s, e, c, a, b))

    def w(self, count, s, e, c, r):
        self.add("W", (count, s, e, c, r), (count, s, e, c, r), ref_row(count, s, e, c, r))

    def v(self, count, s, e, c, scroll, h):
        if v_valid(count, s, e, c, scroll, h):
            self.add("V", (count, s, e, c, scroll, h), (count, s, e, c, scroll, h), ref_visible(count, s, e, c, scroll, h))

    def n(self, k):
        self.add("N", (k,), (k,), ref_norm(k))

    def build(self, rng):
        docs = [(0, 0, 0), (1, 0, 1), (1, 0, 0), (10, 0, 10), (10, 3, 8), (10, 8, 3), (10, 5, 50), (10, 20, 30),
                (7, 2, 7), (12, 4, 7), (12, 6, 6), (M, 0, M), (M, M - 1, M), (M, M, M), (M, 0, 1), (M, M - 5, M),
                (M - 1, 0, M - 1), (M, 1, M), (5, 0, 5), (6, 1, 6)]
        for count, s, e in docs:
            st, en = canon(count, s, e)
            n = en - st
            for i in sorted({0, 1, 2, n - 1, n, n + 1, M - 1, M, M + 1, 2**63, 2**64 - 1}):
                if i >= 0:
                    self.a(count, s, e, i)
            for pid in sorted({0, 1, max(st - 1, 0), st, st + 1, en - 1, en, en + 1, M - 1, M}):
                if 0 <= pid <= M:
                    self.l(count, s, e, pid)
            for c in (1, 2, 3, 7, M):
                rows = rows_of(n, c)
                for a in sorted({0, 1, rows - 1, rows, rows + 1}):
                    for b in sorted({0, 1, 2, rows - 1, rows, rows + 1}):
                        if a >= 0 and b >= 0:
                            self.p(count, s, e, c, a, b)
                for r in sorted({0, 1, rows - 1, rows, rows + 1, M}):
                    if 0 <= r <= M:
                        self.w(count, s, e, c, r)
            self.p(count, s, e, 0, 0, 0)
            self.w(count, s, e, 0, 0)
            for c in (1, 2, 3, 5, 7):
                for scroll in (0, 1, 159, 160, 161, 479, 480, 1440, 10**6, 2**40):
                    for h in (0, 1, 159, 160, 161, 320, 1000):
                        self.v(count, s, e, c, scroll, h)
        # Last-row and last-page boundaries of the largest document.
        self.v(M, 0, M, 1, (M - 1) * 160, 160)
        self.v(M, 0, M, 1, (M - 2) * 160 + 40, 300)
        self.v(M, M - 5, M, 2, 160, 320)
        self.v(M, 0, M, M, 0, 160)
        self.v(M, 0, M, 3, 2**50, 1000)
        for k in [-1024, -1] + list(range(0, 1025)) + [1025, 2048, -5000, 5000]:
            self.n(k)
        for _ in range(250):
            count = rng.choice([0, 1, 2, 9, 10, 100, M - 1, M, rng.randrange(M + 1)])
            s, e = rng.choice([0, 1, count, rng.randrange(M + 1)]), rng.choice([0, count, count + 1, rng.randrange(M + 1)])
            st, en = canon(count, s, e)
            n = en - st
            c = rng.choice([1, 2, 3, 4, 8, M, rng.randrange(1, 50)])
            rows = rows_of(n, c)
            self.a(count, s, e, rng.choice([0, n - 1, n, n + 1, rng.randrange(2**64)]) % 2**64 if n >= 0 else 0)
            self.l(count, s, e, rng.choice([st, en - 1, en, rng.randrange(M + 1)]) % (M + 1))
            self.p(count, s, e, c, rng.randint(0, rows + 1), rng.randint(0, rows + 1))
            self.w(count, s, e, c, rng.randint(0, rows + 1))
            self.v(count, s, e, rng.choice([1, 2, 3, 4, 5, 9]), rng.randrange(0, 50000), rng.randrange(0, 2000))
        for need in ("V.10.0.10.1.480.160", "P.10.3.8.2.1.2", "N.1024", "A.10.3.8.5"):
            if need not in self.items:
                raise Fail(f"corpus misses the designated witness case {need}")

    def write(self, path):
        text = "".join(i["line"] + "\n" for i in self.items.values())
        Path(path).write_text(text)
        return sha256(text.encode())


def expected_for(item, mut=None):
    fam, a = item["fam"], item["args"]
    if fam == "A":
        return ref_abs(*a, mut=mut)
    if fam == "L":
        return ref_loc(*a, mut=mut)
    if fam == "P":
        return ref_pages(*a, mut=mut)
    if fam == "W":
        return ref_row(*a, mut=mut)
    if fam == "V":
        return ref_visible(*a, mut=mut)
    return ref_norm(*a, mut=mut)


def parse_rows(text, cases, label):
    """Rows must be keyed `ID RESULT`, exactly the manifest ids, in manifest order, no extras."""
    rows = []
    for line in text.splitlines():
        parts = line.split(" ", 1)
        if len(parts) != 2 or not parts[0] or not parts[1]:
            raise Fail(f"{label}: malformed row {line!r}")
        rows.append((parts[0], parts[1]))
    ids = [r[0] for r in rows]
    if len(set(ids)) != len(ids):
        raise Fail(f"{label}: duplicate case ids")
    if ids != list(cases.items):
        raise Fail(f"{label}: key set, cardinality or order differs from the manifest ({len(ids)} rows, {len(cases.items)} cases)")
    return dict(rows)


def disagreements(cases, rows, mut=None):
    return [(cid, expected_for(cases.items[cid], mut), got) for cid, got in rows.items()
            if got != expected_for(cases.items[cid], mut)]


# ---------------------------------------------------------------------------
# Odin helpers

def odin_vet_args():
    # Vet the package under test, its consumers and the entry packages; the shared
    # odin/page dependency and vendor code keep their own vet policy.
    return ["-vet", "-vet-packages:main,page_catalog,consumer"]


def odin_build(g, name, package, out, mode_args, *, vet=True, extra=(), env_extra=None):
    argv = ["odin", "build", package, *mode_args, f"-out:{out}", *extra]
    if vet:
        argv += odin_vet_args()
    g.run(name, argv, extra_env=env_extra)


def otool_libs(g, binary):
    _, out, _ = g.run(f"otool-{Path(binary).name}", ["otool", "-L", binary])
    libs = [line.strip().split(" (")[0] for line in out.splitlines()[1:] if line.strip()]
    if set(libs) != {LIBSYSTEM}:
        raise Fail(f"{binary}: links {libs}, expected only {LIBSYSTEM}")
    return libs


def test_only(path):
    text = Path(path).read_text()
    return bool(re.search(r"^@\(test\)", text, re.M))


def stage_discipline(g):
    """#+test on every test-only source; no test source in production; production allowlist."""
    problems = []
    tests = 0
    for p in sorted(PKG.rglob("*.odin")):
        text = p.read_text()
        head = [l for l in text.splitlines() if l.strip() and not l.startswith("//")]
        has_tag = bool(head) and head[0].strip() == "#+test"
        named_test = p.name.endswith("_test.odin")
        has_test = test_only(p)
        if (named_test or has_test) and not has_tag:
            problems.append(f"{p.relative_to(ROOT)}: test-only source without #+test")
        if has_test and not named_test:
            problems.append(f"{p.relative_to(ROOT)}: @(test) outside a *_test.odin file")
        if has_tag:
            tests += 1
    if problems:
        raise Fail("; ".join(problems))
    top = {p.name for p in PKG.glob("*.odin") if not p.name.endswith("_test.odin")}
    if top != PRODUCTION:
        raise Fail(f"production source set {sorted(top)} differs from the allowlist {sorted(PRODUCTION)}")
    for name in PRODUCTION:
        code = re.sub(r"//[^\n]*", "", (PKG / name).read_text())
        imports = re.findall(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', code, re.M)
        if re.search(r"^\s*foreign\b", code, re.M) or any(i not in ("core:math", "../page") for i in imports):
            raise Fail(f"{name}: unexpected import or foreign block: {imports}")
    g.facts["test_only_sources"] = tests
    g.facts["production_sources"] = sorted(top)


def compiler_sources(g, name, entry, extra=()):
    deps_file = g.evidence / "bin" / f"{name}.deps.json"
    g.run(name, ["odin", "build", entry, *extra, "-build-mode:obj", "-no-entry-point", *odin_vet_args(),
                 f"-out:{g.evidence / 'bin' / (name + '.o')}", "-export-dependencies:json",
                 f"-export-dependencies-file:{deps_file}"])
    return [Path(f).resolve() for f in json.loads(deps_file.read_text())["source_files"]]


def stage_boundary(g):
    stage_discipline(g)
    deps = ROOT / ".agents/skills/odin-package-design/scripts/deps.py"
    _, out, _ = g.run("deps-production", [sys.executable, "-B", deps, "odin/page_catalog", "--require", "odin/page",
                                          "--forbid-tests-under", "odin", "--forbid", "vendor/gekko",
                                          "--forbid", "vendor/raven"])
    got = {line.strip() for line in out.splitlines() if line.strip()}
    if got != {"odin/page_catalog", "odin/page"}:
        raise Fail(f"deps production: local directories {sorted(got)}")
    g.facts["deps_production"] = sorted(got)
    sources = compiler_sources(g, "closure-production", "odin/page_catalog")
    local = sorted(str(p.relative_to(ROOT)) for p in sources if ROOT in p.parents)
    allowed_page = {p for p in local if p.startswith("odin/page/")}
    mine = {p for p in local if p.startswith("odin/page_catalog/")}
    if mine != {f"odin/page_catalog/{n}" for n in PRODUCTION}:
        raise Fail(f"production compiler inputs of the package: {sorted(mine)}")
    if any(p.endswith("_test.odin") for p in local) or set(local) != mine | allowed_page:
        raise Fail(f"production compiler inputs contain tests or unexpected files: {local}")
    g.facts["production_closure"] = local
    g.facts["production_closure_sha256"] = {p: file_sha(ROOT / p) for p in local}
    # External consumer sees only the public contract.
    sources = compiler_sources(g, "closure-consumer", "odin/page_catalog/consumer", ("-collection:emaki=odin",))
    cons = sorted(str(p.relative_to(ROOT)) for p in sources if ROOT in p.parents)
    if any("replay" in p or "compare" in p or "proofs" in p for p in cons):
        raise Fail(f"consumer closure reaches replay or oracle sources: {cons}")
    g.facts["consumer_closure"] = cons
    binaries = []
    total = 0
    for label, package, extra in (("package", "odin/page_catalog", ()),
                                  ("consumer", "odin/page_catalog/consumer", ("-collection:emaki=odin",))):
        expected = sum(len(re.findall(r"^@\(test\)", p.read_text(), re.M)) for p in sorted((ROOT / package).glob("*_test.odin")))
        for mode, mode_args in MODES:
            out_bin = g.evidence / "bin" / f"{label}-tests-{mode}"
            _, out, err = g.run(f"test-{label}-{mode}", [
                "odin", "test", package, *odin_vet_args(), *mode_args, *extra, "-define:ODIN_TEST_TRACK_MEMORY=true",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-keep-executable", f"-out:{out_bin}"])
            text = out + err
            m = re.search(r"Finished (\d+) tests? in [^\n]*All tests were successful", text)
            if not m or int(m.group(1)) != expected or expected == 0:
                raise Fail(f"test-{label}-{mode}: expected {expected} executed tests, output: {text[-500:]!r}")
            if re.search(r"leak|bad free", text, re.I):
                raise Fail(f"test-{label}-{mode}: memory report in output")
            g.facts[f"tests_{label}_{mode}"] = int(m.group(1))
            total += int(m.group(1))
            if not out_bin.is_file():
                raise Fail(f"test-{label}-{mode}: kept test executable {out_bin} is missing")
            binaries.append(out_bin)
    names = ",".join(f"page_catalog.{n}" for n in REQUIRED_TESTS)
    for mode, mode_args in MODES:
        _, out, err = g.run(f"test-required-{mode}", [
            "odin", "test", "odin/page_catalog", *odin_vet_args(), *mode_args, "-define:ODIN_TEST_TRACK_MEMORY=true",
            "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-define:ODIN_TEST_NAMES={names}",
            f"-out:{g.evidence / 'bin' / ('required-' + mode)}"])
        m = re.search(r"Finished (\d+) tests? in [^\n]*All tests were successful", out + err)
        if not m or int(m.group(1)) != len(REQUIRED_TESTS):
            raise Fail(f"test-required-{mode}: expected {len(REQUIRED_TESTS)} named tests, got {m.group(0) if m else None}")
    g.facts["tests_total"] = total
    g.facts["required_tests"] = REQUIRED_TESTS
    return binaries


def build_native(g, mode, mode_args, tree=None, tag="base", vet=True, planned=None):
    base = (tree / "odin" / "page_catalog") if tree else PKG
    bins = {}
    for sub in ("compare", "replay"):
        out_bin = g.evidence / "bin" / f"{sub}-{tag}-{mode}"
        deps_file = g.evidence / "bin" / f"{sub}-{tag}-{mode}.deps.json"
        odin_build(g, f"build-{sub}-{tag}-{mode}", str(base / sub), out_bin, mode_args, vet=vet,
                   extra=["-export-dependencies:json", f"-export-dependencies-file:{deps_file}"])
        files = {str(Path(f).resolve()) for f in json.loads(deps_file.read_text())["source_files"]}
        mine_dir = str((base).resolve())
        original_dir = str(PKG.resolve())
        if tree:
            stray = [f for f in files if f.startswith(original_dir + os.sep)]
            if stray:
                raise Fail(f"{sub}-{tag}-{mode}: compiler sources include the original package: {stray[:3]}")
            stage_root = str((g.evidence / "stage").resolve()) + os.sep
            others = [f for f in files if f.startswith(stage_root) and not f.startswith(str(tree.resolve()) + os.sep)]
            if others:
                raise Fail(f"{sub}-{tag}-{mode}: compiler sources include another stage: {others[:3]}")
        for name in PRODUCTION:
            if str((base / name).resolve()) not in files:
                raise Fail(f"{sub}-{tag}-{mode}: compiler inputs miss {base / name}")
        for rel, digest in (planned or {}).items():
            path = str((base / rel).resolve())
            if path not in files or file_sha(path) != digest:
                raise Fail(f"{sub}-{tag}-{mode}: changed file {rel} is not the planned single change")
        if any(f.startswith(mine_dir + os.sep) and f.endswith("_test.odin") for f in files):
            raise Fail(f"{sub}-{tag}-{mode}: test sources among compiler inputs")
        bins[sub] = out_bin
    return bins


def run_compare(g, name, binary, cases_path, cases):
    _, out, err = g.run(name, [binary, "run", cases_path])
    if f"compare: cases={len(cases.items)} bad=0" not in err:
        raise Fail(f"{name}: producer did not finish every case: {err[-300:]!r}")
    return parse_rows(out, cases, name)


def stage_compare(g, cases, bins):
    cases_dir = g.evidence / "cases"
    cases_dir.mkdir()
    cases_path = cases_dir / "cases.txt"
    digest = cases.write(cases_path)
    fams = {f: sum(1 for i in cases.items.values() if i["fam"] == f) for f in "ALPWVN"}
    g.facts["corpus"] = {"version": Cases.VERSION, "sha256": digest, "cases": len(cases.items), "families": fams,
                         "path": str(cases_path)}
    if min(fams.values()) < 20:
        raise Fail(f"corpus family counts too small: {fams}")
    results = {}
    for mode, _ in MODES:
        results[mode] = run_compare(g, f"odin-compare-{mode}", bins[mode]["compare"], cases_path, cases)
        bad = disagreements(cases, results[mode])
        if bad:
            raise Fail(f"odin-compare-{mode}: {len(bad)} cases disagree with the Python reference: {bad[:5]}")
    if any(results[mode] != results["debug"] for mode, _ in MODES):
        raise Fail("Odin results differ between builds")
    print(f"page catalog comparison, modes run: {', '.join(mode for mode, _ in MODES)}")
    return results["debug"], cases_path


# ---------------------------------------------------------------------------
# Lean

def strip_lean(text):
    text = re.sub(r"/-.*?-/", "", text, flags=re.S)
    return re.sub(r"--[^\n]*", "", text)


def stage_lean(g, cases, cases_path):
    verified = PKG / "proofs" / "Verified.lean"
    oracle = PKG / "proofs" / "Oracle.lean"
    digest = file_sha(verified)
    code = strip_lean(verified.read_text())
    if re.search(r"\b(sorry|admit|axiom|native_decide|unsafe|implemented_by|extern|csimp)\b|#eval|\bIO\b|\bmain\b", code):
        raise Fail("Verified.lean is not strictly pure (sorry/admit/axiom/IO/#eval/main/native_decide)")
    theorems = set(re.findall(r"^theorem\s+(\w+)", code, re.M))
    missing = [t for t in REQUIRED_THEOREMS if t not in theorems]
    if missing:
        raise Fail(f"Verified.lean misses required theorems: {missing}")
    g.facts["lean_theorems"] = sorted(theorems)
    g.facts["verified_lean_sha256"] = digest
    formal_part.proved("odin/page_catalog/proofs/Verified.lean")
    run = g.evidence / "olean"
    run.mkdir()
    env = {"LEAN_PATH": str(run)}
    if file_sha(verified) != digest:
        raise Fail("Verified.lean changed between audit and olean build")
    g.run("lean-olean", ["lean", f"--root={PKG / 'proofs'}", "-DwarningAsError=true", "-o", run / "Verified.olean",
                         verified], extra_env=env)
    g.facts["verified_olean_sha256"] = file_sha(run / "Verified.olean")
    _, out, err = g.run("lean-oracle", ["lean", "--run", oracle, cases_path], extra_env=env, timeout=3600)
    if f"oracle: cases={len(cases.items)} bad=0" not in err:
        raise Fail(f"lean-oracle: did not evaluate every case: {err[-300:]!r}")
    rows = parse_rows(out, cases, "lean-oracle")
    bad = disagreements(cases, rows)
    if bad:
        raise Fail(f"lean-oracle: {len(bad)} cases disagree with the Python reference: {bad[:5]}")
    return rows


# ---------------------------------------------------------------------------
# Quint and replay

def trace_states(path):
    return len(json.loads(Path(path).read_text())["states"])


def witness_counts(text):
    counts = {}
    for line in text.splitlines():
        m = re.fullmatch(r"WITNESS (\w+) (\d+)", line.strip())
        if m:
            counts[m.group(1)] = int(m.group(2))
    return counts


def totals(text):
    m = re.search(r"^COUNTS inits=(\d+) steps=(\d+)$", text, re.M)
    if not m:
        raise Fail(f"replay did not report COUNTS: {text[-300:]!r}")
    return int(m.group(1)), int(m.group(2))


def stage_quint(g):
    spec = "odin/page_catalog/gesture.qnt"
    runner = {"RAVEN_RUNNER": "odin/page_catalog/replay"}
    g.facts["quint_spec_sha256"] = file_sha(ROOT / spec)
    g.run("quint-check", [raven_home.raven(), "quint", "check", spec])
    itf = g.evidence / "itf" / "test"
    itf.mkdir(parents=True)
    directed_seed = 12345 if g.seed == 20261216 else g.seed
    g.run("quint-test", ["quint", "test", spec, "--backend", "rust", "--match", "Test$", "--max-samples=1",
                         f"--seed={directed_seed}", f"--out-itf={itf}/{{test}}.itf.json"])
    directed = []
    for name in DIRECTED:
        path = itf / f"{name}.itf.json"
        if not path.is_file() or path.stat().st_size == 0 or trace_states(path) < 2:
            raise Fail(f"missing or init-only ITF trace for {name}")
        directed.append(path)
    extra = sorted(p.name for p in itf.glob("*.itf.json") if p.name not in {f"{n}.itf.json" for n in DIRECTED})
    if extra:
        raise Fail(f"unexpected directed traces (new run not named in DIRECTED): {extra}")
    _, g.raven_directed_out, _ = g.run("raven-replay-directed", [raven_home.raven(), "quint", "replay", *directed],
                                       extra_env=runner)
    random_seed = 12346 if g.seed == 20261216 else g.seed + 1
    traces, steps = 100, 40
    _, out, _ = g.run("raven-test-random", [raven_home.raven(), "quint", "test", spec, "safe", str(traces), str(steps),
                                            str(random_seed)], extra_env={**runner, "RAVEN_QUINT_KEEP_ALL": "1"})
    g.raven_random_out = out
    m = re.search(r"ITF directory ([^\r\n]+) \(seed (\d+)\)", out)
    if not m or int(m.group(2)) != random_seed:
        raise Fail(f"cannot read the ITF directory of the random run: {out[-300:]!r}")
    rdir = (ROOT / m.group(1)).resolve()
    sampled = sorted(rdir.glob("*.itf.json"))
    if len(sampled) != traces:
        raise Fail(f"random run produced {len(sampled)} traces, expected {traces}")
    sizes = [trace_states(p) for p in sampled]
    if min(sizes) < 2 or max(sizes) > steps + 1:
        raise Fail(f"random trace lengths out of bounds: {min(sizes)}..{max(sizes)}")
    g.facts["quint_limits"] = {"directed_seed": directed_seed, "random_seed": random_seed, "traces": traces,
                               "max_steps": steps, "backend": "rust"}
    g.facts["traces"] = {"directed": [str(p) for p in directed], "random_dir": str(rdir),
                         "random_steps_total": sum(s - 1 for s in sizes), "directed_steps_total": sum(trace_states(p) - 1 for p in directed)}
    return directed, sampled


def stage_replay(g, replays, directed, sampled):
    regressions = sorted((PKG / "tests").glob("*.itf.json")) if (PKG / "tests").is_dir() else []
    d_steps = sum(trace_states(p) - 1 for p in directed)
    r_steps = sum(trace_states(p) - 1 for p in sampled)
    summary = {}
    for mode, _ in MODES:
        binary = replays[mode]["replay"]
        _, out, _ = g.run(f"replay-directed-{mode}", [binary, *directed])
        if f"Replayed {len(directed)} traces" not in out or "leaks=0 bad_frees=0" not in out:
            raise Fail(f"replay-directed-{mode}: incomplete replay: {out[-300:]!r}")
        inits, steps = totals(out)
        if inits != len(directed) or steps != d_steps:
            raise Fail(f"replay-directed-{mode}: matched {inits} inits / {steps} steps, expected {len(directed)} / {d_steps}")
        counts = witness_counts(out)
        missing = [w for w in DIRECTED_WITNESSES if counts.get(w, 0) <= 0]
        if missing:
            raise Fail(f"replay-directed-{mode}: witnesses never replayed: {missing}")
        _, out2, _ = g.run(f"replay-random-{mode}", [binary, *sampled])
        if f"Replayed {len(sampled)} traces" not in out2 or "leaks=0 bad_frees=0" not in out2:
            raise Fail(f"replay-random-{mode}: incomplete replay")
        inits2, steps2 = totals(out2)
        if inits2 != len(sampled) or steps2 != r_steps or steps2 <= 0:
            raise Fail(f"replay-random-{mode}: matched {inits2} inits / {steps2} steps, expected {len(sampled)} / {r_steps}")
        rc = witness_counts(out2)
        low = [w for w in RANDOM_CORE_WITNESSES if rc.get(w, 0) <= 0]
        if low:
            raise Fail(f"replay-random-{mode}: random exploration never reached {low}")
        summary[mode] = {"directed": counts, "random": rc, "directed_steps": steps, "random_steps": steps2}
        if regressions:
            g.run(f"replay-regressions-{mode}", [binary, *[str(p) for p in regressions]])
    if any(summary[mode] != summary["debug"] for mode, _ in MODES):
        raise Fail("replay observations differ between builds")
    print(f"page catalog replay, modes run: {', '.join(mode for mode, _ in MODES)}")
    # The pinned Raven CLI replays the same traces through its own runner build: it must report
    # the same trace count, step total and witnesses as the vetted runs, with no leaks.
    for label, text, traces_n, key in (("directed", g.raven_directed_out, len(directed), "directed"),
                                       ("random", g.raven_random_out, len(sampled), "random")):
        if f"Replayed {traces_n} traces" not in text or "leaks=0 bad_frees=0" not in text:
            raise Fail(f"raven {label} replay: incomplete or leaking: {text[-300:]!r}")
        want_steps = summary["debug"][f"{key}_steps"]
        if totals(text) != (traces_n, want_steps):
            raise Fail(f"raven {label} replay: COUNTS {totals(text)} differ from the vetted replay {(traces_n, want_steps)}")
        if witness_counts(text) != summary["debug"][key]:
            raise Fail(f"raven {label} replay: witnesses differ from the vetted replay")
    g.facts["witnesses"] = summary
    g.facts["regressions"] = [str(p) for p in regressions]
    return summary


# ---------------------------------------------------------------------------
# Staging and mutants

MUTANTS = [
    {"id": "omit-upper-overscan", "file": "range.odin", "old": "u32(b + min(u64(1), rows - b))", "new": "u32(b)",
     "how": "compare", "mut": "no-upper-overscan", "witness": ("V.10.0.10.1.480.160", "2 5 2 5", "2 4 2 4")},
    {"id": "omit-range-base", "file": "range.odin", "old": "base := u64(d.pages.start)\n\tlo := min(n, u64(rows.first) * u64(cols))",
     "new": "base := u64(0)\n\tlo := min(n, u64(rows.first) * u64(cols))", "how": "compare", "mut": "no-range-base",
     "witness": ("P.10.3.8.2.1.2", "5 7", "2 4")},
    {"id": "normalization-endpoint", "file": "grid.odin", "old": "x := min(max(local.x, 0), 1)",
     "new": "x := min(max(local.x, 0), 0.9999)", "how": "compare", "mut": "norm-endpoint",
     "witness": ("N.1024", "10000 0", "9999 0")},
    {"id": "absolute-off-by-one", "file": "range.odin", "old": "if index >= document_len(d) {",
     "new": "if index > document_len(d) {", "how": "compare", "mut": "abs-off-by-one",
     "witness": ("A.10.3.8.5", "-", "8")},
    {"id": "skip-release-sample", "file": "gesture.odin", "old": "n := g.length + 1", "new": "n := g.length",
     "how": "replay", "trace": "lassoCrossPageTest", "step": 3, "action": "up",
     "diff": r"field out\.pts\.len: expected 3 actual 2", "shrink": True},
    {"id": "silent-finish-full-stroke", "file": "gesture.odin",
     "old": "\t\tretire(g)\n\t\treturn Outcome{kind = .Overflow, serial = c.serial, reason = .Storage_Full}\n",
     "new": "\t\tkept := g.length\n\t\tretire(g)\n\t\treturn Outcome{kind = .Lasso_Done, page = c.page, points = g.storage[:kept], serial = c.serial}\n",
     "how": "replay", "trace": "overflowUpTest", "step": 3, "action": "up",
     "diff": r"field out\.k: expected 4 actual 2"},
    {"id": "ignore-frame-change", "file": "gesture.odin", "old": "if c.frame != current_frame {",
     "new": "if false && c.frame != current_frame {", "how": "replay", "trace": "frameCancelTest", "step": 2,
     "action": "up", "diff": r"field out\.k: expected 3 actual 1"},
    {"id": "open-release-edge", "file": "gesture.odin", "old": "return p.x >= r.left && p.x <= r.right",
     "new": "return p.x >= r.left && p.x < r.right", "how": "replay", "trace": "browseReleaseTest", "step": 3,
     "action": "up", "diff": r"field out\.k: expected 1 actual 0"},
]


def stage_tree(g, name, mutant=None):
    tree = g.evidence / "stage" / name
    pkg = tree / "odin" / "page_catalog"
    for sub in ("", "replay", "compare"):
        (pkg / sub).mkdir(parents=True, exist_ok=True)
        for p in sorted((PKG / sub).glob("*.odin")):
            if p.name.endswith("_test.odin"):
                continue
            shutil.copyfile(p, pkg / sub / p.name)
    (tree / "odin" / "page").symlink_to(ROOT / "odin" / "page")
    (tree / "vendor").symlink_to(ROOT / "vendor")
    planned = None
    if mutant:
        path = pkg / mutant["file"]
        source = (PKG / mutant["file"]).read_text()
        if source.count(mutant["old"]) != 1:
            raise Fail(f"{mutant['id']}: the edited text occurs {source.count(mutant['old'])} times, expected exactly once")
        edited = source.replace(mutant["old"], mutant["new"], 1)
        if edited == source:
            raise Fail(f"{mutant['id']}: edit changed nothing")
        path.write_text(edited)
        planned = {mutant["file"]: sha256(edited.encode())}
    for sub in ("replay", "compare"):
        if file_sha(pkg / sub / "main.odin") != file_sha(PKG / sub / "main.odin"):
            raise Fail("staged driver differs from the original driver")
    return tree, planned


def stage_staging(g, cases, cases_path, base_rows, replays, directed, summary):
    tree, _ = stage_tree(g, "clean")
    bins = build_native(g, "debug", MODES[0][1], tree, "clean", vet=True)
    rows = run_compare(g, "staged-clean-compare", bins["compare"], cases_path, cases)
    if rows != base_rows:
        raise Fail("staged clean compare differs from the baseline")
    _, out, _ = g.run("staged-clean-replay", [bins["replay"], *directed])
    if witness_counts(out) != summary["debug"]["directed"] or totals(out) != (len(directed), summary["debug"]["directed_steps"]):
        raise Fail("staged clean replay differs from the baseline replay")
    return bins


def first(text, pattern, label):
    m = re.search(pattern, text, re.M)
    if not m:
        raise Fail(f"{label}: expected {pattern!r} in {text[-700:]!r}")
    return m


def stage_mutants(g, cases, cases_path, base_rows, clean_bins, directed):
    by_name = {Path(p).name.split(".")[0]: str(p) for p in directed}
    clean_replay = clean_bins["replay"]
    killed = []
    for m in MUTANTS:
        tree, planned = stage_tree(g, m["id"], m)
        bins = build_native(g, "debug", MODES[0][1], tree, m["id"], vet=True, planned=planned)
        record = {"id": m["id"], "file": m["file"], "old": m["old"], "new": m["new"], "how": m["how"], "tree": str(tree),
                  "planned_sha256": planned}
        if m["how"] == "compare":
            rows = run_compare(g, f"mutant-{m['id']}-compare", bins["compare"], cases_path, cases)
            wrong = disagreements(cases, rows, m["mut"])
            if wrong:
                raise Fail(f"{m['id']}: unrelated or missing differences against the predicted mutant: {wrong[:5]}")
            changed = [cid for cid in rows if rows[cid] != base_rows[cid]]
            if not changed:
                raise Fail(f"{m['id']}: surviving mutant, no row changed")
            cid, want_exp, want_act = m["witness"]
            if base_rows.get(cid) != want_exp or rows.get(cid) != want_act or cid not in changed:
                raise Fail(f"{m['id']}: witness {cid} is {base_rows.get(cid)!r} -> {rows.get(cid)!r}, expected {want_exp!r} -> {want_act!r}")
            record.update(changed_rows=len(changed), witness={"case": cid, "expected": want_exp, "actual": want_act})
        else:
            trace = by_name[m["trace"]]
            g.run(f"mutant-{m['id']}-baseline", [clean_replay, trace])
            _, out, err = g.run(f"mutant-{m['id']}-replay", [bins["replay"], trace], ok=(1,))
            first(err, rf"{re.escape(trace)} step {m['step']} action {m['action']} kind STATE_MISMATCH", m["id"])
            first(err, m["diff"], m["id"])
            record.update(trace=trace, step=m["step"], diagnostic=[l for l in err.splitlines() if " step " in l][:1])
            if m.get("shrink"):
                record["shrink"] = shrink_control(g, bins["replay"], clean_replay, trace, m)
        killed.append(record)
    g.facts["mutants"] = killed
    return killed


def shrink_control(g, mutant_replay, clean_replay, trace, m):
    """Minimizes the failing trace with the pinned CLI against the failing mutant, then replays it
    against the mutant (must still fail) and the clean runner (must pass)."""
    reduced = g.evidence / "shrunk" / "skip-release.itf.json"
    reduced.parent.mkdir(exist_ok=True)
    g.run("shrink", [raven_home.raven(), "quint", "shrink", trace, reduced, "--runner", mutant_replay])
    if not reduced.is_file():
        raise Fail("shrink produced no trace")
    g.run("shrink-replay-clean", [clean_replay, reduced])
    _, _, err = g.run("shrink-replay-mutant", [mutant_replay, reduced], ok=(1,))
    first(err, m["diff"], "shrunk trace")
    steps = trace_states(reduced)
    full = trace_states(trace)
    if steps > full:
        raise Fail("shrunk trace is larger than the original")
    kept = None
    if g.promote:
        dest = PKG / "tests" / "skip-release.itf.json"
        dest.parent.mkdir(exist_ok=True)
        if not dest.exists():
            shutil.copyfile(reduced, dest)
        kept = str(dest)
    return {"states": steps, "original_states": full, "path": str(reduced), "promoted": kept}


# ---------------------------------------------------------------------------

def main(argv):
    enabled = fault_controls.wanted("verify:page-catalog", [(m["id"], PKG / m["file"], m["old"]) for m in MUTANTS])
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--seed", type=int, default=20261216)
    parser.add_argument("--promote-regressions", action="store_true",
                        help="copy a confirmed minimized trace into odin/page_catalog/tests (never the repository tests/)")
    args = parser.parse_args(argv)
    os.chdir(ROOT)
    g = Gate(args.seed, args.promote_regressions)
    try:
        require_tools(g)
        scratch_dir(g)
        test_binaries = stage_boundary(g)
        bins = {}
        for mode, mode_args in MODES:
            bins[mode] = build_native(g, mode, mode_args)
        cases = Cases(args.seed)
        odin_rows, cases_path = stage_compare(g, cases, bins)
        lean_rows = stage_lean(g, cases, cases_path)
        if lean_rows != odin_rows:
            raise Fail("Lean and Odin results differ")
        for mode, _ in MODES:
            for sub in ("compare", "replay"):
                g.facts.setdefault("linked", {})[f"{sub}-{mode}"] = otool_libs(g, bins[mode][sub])
        for binary in test_binaries:
            g.facts.setdefault("linked", {})[Path(binary).name] = otool_libs(g, binary)
        directed, sampled = stage_quint(g)
        summary = stage_replay(g, bins, directed, sampled)
        clean = stage_staging(g, cases, cases_path, odin_rows, bins, directed, summary)
        if enabled:
            stage_mutants(g, cases, cases_path, odin_rows, clean, directed)
        # Rerun the clean checks after the controls: the baseline must be unchanged.
        rows = run_compare(g, "rerun-clean-compare", bins["debug"]["compare"], cases_path, cases)
        if rows != odin_rows:
            raise Fail("clean compare changed after the controls")
        g.run("rerun-clean-replay", [bins["debug"]["replay"], *directed])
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
