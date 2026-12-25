"""Fail-closed gate for odin/list_nav.

    mise exec -- python -B odin/list_nav/check.py [--seed N] [--promote-regressions]

Scope: this package only. It never runs the repository-wide `mise run test` and
never rebuilds .raven/raven. Every command is a foreground subprocess started
from an argument array. Per-run evidence (manifest.json, combined.log and one
log per stage) goes to a fresh .raven/list-nav-run.* directory; scratch space is
a private run directory under $ODIN_BUILD_ROOT/<checkout>-<hash> (resolved by
scripts/odin_paths.py, ODIN_BUILD_ROOT pinned below .raven) that is removed on
exit. HOME is preserved so offline tool caches resolve.

Stages, in order (a failure stops the run and the verdict is "fail"):
  preflight   tool versions, evaluator cache, pinned Rust source object
  boundary    zero imports, deps.py closure sets, native tests, binaries
  compare     Rust, Lean and Odin evaluated case by case against an
              independent Python reference
  lean        proof audit, olean build, evaluated definitions
  quint       typecheck, directed runs, seeded exploration, replay, witnesses
  mutants     fourteen single-condition production mutants, each killed for the
              intended reason; only after every baseline stage is green
Exit status 0 only when every stage and control succeeded.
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
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PKG = ROOT / "odin" / "list_nav"
RAVEN = ROOT / ".raven"
PINNED_COMMIT = "6937479572a8e8fa83aecd514469fa73a44d409d"
PINNED_PATH = "crates/emaki-gpui/src/kit/list_nav.rs"
PINNED_SHA256 = "dbebf0db817f0b320bee16ea5a70fa4a716bd6f59117e4335328ce00709b417c"
FROZEN_INPUT = ROOT / ".riela" / "workflows" / "list-nav" / "list_nav.rs.in"
EVALUATOR = Path.home() / ".quint" / "rust-evaluator-v0.8.0" / "quint_evaluator"
MODES = check_modes.modes()
DIRECTED = ["composingTest", "staleEnterTest", "outdatedTest", "blankTest", "stepTest", "shrinkTest"]
WITNESSES = [
    "Composing_Modified_Enter", "Composing_Plain_Arrow", "Modified_Arrow_Pass", "Modified_Enter_Hit",
    "Edit_Then_Denied_Enter", "Same_Text_Outdated_Denial", "Republish_Then_Success", "Clear_Then_Fallback",
    "Blank_Miss", "Explicit_Blank_Hit", "Initial_Down", "Initial_Up", "Clamp_Top", "Clamp_Bottom",
    "Shrink_Then_Repair", "Empty_List_Miss",
]
LIBSYSTEM = "/usr/lib/libSystem.B.dylib"


class Fail(Exception):
    pass


def sha256(data):
    return hashlib.sha256(data).hexdigest()


class Gate:
    def __init__(self, seed, promote):
        RAVEN.mkdir(exist_ok=True)
        self.seed = seed
        self.promote = promote
        self.started = time.time()
        self.stages = []
        self.facts = {}
        self.verdict = "fail"
        self.error = None
        self.evidence = Path(tempfile.mkdtemp(prefix="list-nav-run.", dir=RAVEN))
        (self.evidence / "stages").mkdir()
        self.combined = open(self.evidence / "combined.log", "w", encoding="utf-8")
        self.env = os.environ.copy()
        self.env["ODIN_BUILD_ROOT"] = str(RAVEN / "odin-build")
        self.scratch = None
        self.say(f"manifest: {self.evidence / 'manifest.json'}")
        self.say(f"combined log: {self.evidence / 'combined.log'}")
        self.say(f"seed: {seed}")

    def say(self, text):
        print(text, flush=True)
        self.combined.write(text + "\n")
        self.combined.flush()

    def run(self, name, argv, *, cwd=ROOT, env=None, timeout=1500, ok=(0,), stdin_path=None, extra_env=None):
        """Runs one foreground command to exit; returns (rc, stdout, stderr)."""
        index = len(self.stages)
        log = self.evidence / "stages" / f"{index:03d}-{re.sub(r'[^A-Za-z0-9_.-]+', '_', name)}.log"
        use_env = dict(env or self.env)
        use_env.update(extra_env or {})
        record = {
            "name": name, "argv": [str(a) for a in argv], "cwd": str(cwd), "seed": self.seed,
            "env_extra": {k: str(v) for k, v in (extra_env or {}).items()}, "stdin": str(stdin_path) if stdin_path else None,
            "timeout_s": timeout, "log": str(log), "status": "running",
        }
        self.stages.append(record)
        started = time.time()
        stdin = open(stdin_path, "rb") if stdin_path else subprocess.DEVNULL
        try:
            proc = subprocess.run([str(a) for a in argv], cwd=cwd, env=use_env, stdin=stdin, capture_output=True, timeout=timeout)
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
            f"$ {' '.join(record['argv'])}\n(cwd {cwd})\n".encode() + out + b"\n--- stderr ---\n" + err + f"\nexit {rc}\n".encode()
        )
        record.update(exit=rc, elapsed_s=elapsed, status="ok" if rc in ok else "fail")
        self.say(f"stage {name}: exit {rc} in {elapsed}s log {log}")
        if rc not in ok:
            tail = (out + b"\n" + err).decode("utf-8", "replace")[-1500:]
            self.combined.write(tail + "\n")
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


def require_tools(g):
    for tool in ("odin", "lean", "quint", "mise", "git", "otool"):
        if not shutil.which(tool):
            raise Fail(f"missing tool: {tool}")
    cli = RAVEN / "raven"
    if not (cli.is_file() and os.access(cli, os.X_OK)):
        raise Fail(".raven/raven is missing; the workflow builds it (build:port-raven)")
    g.facts["raven_cli_sha256"] = sha256(cli.read_bytes())
    _, out, err = g.run("version-odin", ["odin", "version"])
    if "dev-2026-12" not in out + err:
        raise Fail(f"Odin is not dev-2026-12: {out.strip()}")
    g.facts["odin"] = (out + err).strip()
    # Lean must come from the repository mise pin, never an elan shim: an elan
    # `lean` on PATH without a default toolchain exits 1. Ask mise for the real
    # binary and put its directory first so `raven lean` and direct calls agree.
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
    _, out, err = g.run("version-quint", ["quint", "--version"])
    if out.strip() != "0.35.0":
        raise Fail(f"Quint is not the pinned 0.35.0: {out.strip()}")
    g.facts["quint"] = out.strip()
    _, out, err = g.run("version-rustc", ["mise", "x", "rust@1.100.1", "--", "rustc", "--version"])
    if "1.100.1" not in out:
        raise Fail(f"rustc is not 1.100.1: {out.strip()}")
    g.facts["rustc"] = out.strip()
    _, out, err = g.run("version-mise", ["mise", "--version"])
    g.facts["mise"] = (out + err).strip()
    _, out, err = g.run("version-python", [sys.executable, "-B", "--version"])
    g.facts["python"] = (out + err).strip()
    if not (EVALUATOR.is_file() and os.access(EVALUATOR, os.X_OK)):
        raise Fail(f"Quint Rust evaluator is not cached (no download, no backend switch): {EVALUATOR}")
    g.facts["quint_evaluator"] = str(EVALUATOR)


def scratch_dir(g):
    _, out, _ = g.run("odin-paths", [sys.executable, "-B", "scripts/odin_paths.py"])
    # odin_paths resolves the checkout's output link before adding its hash.
    root = Path(out.strip()).resolve()
    if not root.is_dir() or root.parent != RAVEN.resolve() / "odin-build":
        raise Fail(f"build root is not below .raven: {root}")
    g.scratch = Path(tempfile.mkdtemp(prefix="run.", dir=root))
    for key in ("TMPDIR", "TMP", "TEMP"):
        g.env[key] = str(g.scratch)
    g.facts["scratch"] = str(g.scratch)


def pinned_source(g):
    """Resolves the original from history, never from a fallback."""
    _, out, _ = g.run("git-commit", ["git", "rev-parse", "--verify", f"{PINNED_COMMIT}^{{commit}}"])
    if out.strip() != PINNED_COMMIT:
        raise Fail("pinned commit did not resolve to itself")
    _, out, _ = g.run("git-blob", ["git", "rev-parse", "--verify", f"{PINNED_COMMIT}:{PINNED_PATH}"])
    blob = out.strip()
    proc = subprocess.run(["git", "cat-file", "blob", blob], cwd=ROOT, capture_output=True)
    if proc.returncode != 0:
        raise Fail("cannot read the pinned blob")
    data = proc.stdout
    frozen = FROZEN_INPUT.read_bytes()
    if sha256(data) != PINNED_SHA256 or sha256(frozen) != PINNED_SHA256 or data != frozen:
        raise Fail("pinned object and frozen workflow input differ or do not match the pinned SHA-256")
    g.facts["original"] = {"commit": PINNED_COMMIT, "blob": blob, "path": PINNED_PATH, "sha256": PINNED_SHA256,
                           "frozen_input": str(FROZEN_INPUT), "bytes": len(data)}
    return data.decode("utf-8")


def source_item(src, marker):
    if src.count(marker) != 1:
        raise Fail(f"original does not contain {marker!r} exactly once")
    idx = src.index(marker)
    start = src.rfind("\n", 0, idx) + 1
    while start > 0:
        prev_start = src.rfind("\n", 0, start - 1) + 1
        line = src[prev_start:start - 1].strip()
        if line.startswith("///") or line.startswith("#["):
            start = prev_start
        else:
            break
    end = src.index("\n}\n", idx) + 3
    return src[start:end]


# ---------------------------------------------------------------------------
# Cases and the independent Python reference

def ref_step(cur, n, fwd):
    if n <= 0:
        return None
    last = n - 1
    if cur is None or cur < 0:
        return 0 if fwd else last
    return max(0, min(last, cur + (1 if fwd else -1)))


def ref_act(q, shown, sel, n):
    if q != shown or n <= 0:
        return None
    if sel is not None and 0 <= sel < n:
        return sel
    return 0 if len(q) > 0 else None


def ref_flags(matches, nonempty, sel, n):
    if not matches or n <= 0:
        return None
    if sel is not None and 0 <= sel < n:
        return sel
    return 0 if nonempty else None


def ref_key(name, mask, composing):
    if composing:
        return "P"
    if name == "enter":
        return "A"
    if name == "up" and mask == 0:
        return "U"
    if name == "down" and mask == 0:
        return "D"
    return "P"


QUERIES = [b"", b" ", b"lean", b"Lean", b" lean", b"lean ", b"leans", "検索".encode(), "検 索".encode(),
           b"a\x00b", b"a\x00c", b"\x00", "é".encode(), "é".encode()]
KEYS = ["up", "down", "enter", "left", "right", "a", "f13"]
# The two last entries must really be composed and decomposed forms, whatever an
# editor did to the literals above. Index 12 and 13 are pinned by byte value.
assert len(QUERIES) == 14 and {QUERIES[12], QUERIES[13]} == {b"\xc3\xa9", b"e\xcc\x81"}, "QUERIES lost its composed/decomposed pair"
assert len(set(QUERIES)) == len(QUERIES), "QUERIES must be pairwise distinct byte strings"


def hexq(b):
    return b.hex() if b else "."


def show(v):
    return "-" if v is None else str(v)


class Cases:
    def __init__(self, bits, seed):
        self.bits = bits
        self.lo, self.hi = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
        self.items = {}
        self.build(random.Random(seed))

    def add(self, cid, line, fam, desc, expected):
        if cid in self.items:
            return
        self.items[cid] = {"line": line, "fam": fam, "desc": desc, "expected": expected}

    def step(self, cur, n, fwd):
        cid = f"s.{show(cur)}.{n}.{int(fwd)}"
        self.add(cid, f"S {cid} {show(cur)} {n} {int(fwd)}", "S", {"cur": cur, "n": n, "fwd": fwd}, show(ref_step(cur, n, fwd)))

    def flags(self, m, ne, sel, n):
        cid = f"f.{int(m)}{int(ne)}.{show(sel)}.{n}"
        self.add(cid, f"F {cid} {int(m)} {int(ne)} {show(sel)} {n}", "F",
                 {"matches": m, "nonempty": ne, "sel": sel, "n": n}, show(ref_flags(m, ne, sel, n)))

    def act(self, qi, si, sel, n):
        q, s = QUERIES[qi], QUERIES[si]
        cid = f"a.{qi}.{si}.{show(sel)}.{n}"
        self.add(cid, f"A {cid} {hexq(q)} {hexq(s)} {show(sel)} {n}", "A",
                 {"q": q, "shown": s, "sel": sel, "n": n}, show(ref_act(q, s, sel, n)))

    def key(self, name, mask, comp):
        cid = f"k.{name}.{mask}.{int(comp)}"
        self.add(cid, f"K {cid} {name} {mask} {int(comp)}", "K", {"key": name, "mask": mask, "comp": comp},
                 ref_key(name, mask, comp))

    def build(self, rng):
        sels = [None] + list(range(-2, 8))
        for n in range(-2, 6):
            for cur in sels:
                for fwd in (False, True):
                    self.step(cur, n, fwd)
                for m in (False, True):
                    for ne in (False, True):
                        self.flags(m, ne, cur, n)
                for qi in range(len(QUERIES)):
                    for si in range(len(QUERIES)):
                        self.act(qi, si, cur, n)
        for name in KEYS:
            for mask in range(16):
                for comp in (False, True):
                    self.key(name, mask, comp)
        # Upstream's stale-high example and neighbours (the documented correction).
        for cur in (3, 9, 100):
            for fwd in (False, True):
                self.step(cur, 3, fwd)
        ends = sorted({self.lo, -1, 0, 1, 2, self.hi - 2, self.hi - 1, self.hi})
        for n in ends:
            for cur in [None] + ends:
                for fwd in (False, True):
                    self.step(cur, n, fwd)
                for m, ne in ((True, True), (True, False), (False, True)):
                    self.flags(m, ne, cur, n)
                self.act(2, 2, cur, n)
                self.act(0, 0, cur, n)
                self.act(6, 2, cur, n)
        # Seeded wide samples.
        wide = [None, self.lo, self.hi] + [rng.randint(self.lo, self.hi) for _ in range(40)] + list(range(-3, 12))
        for _ in range(1500):
            cur, n = rng.choice(wide), rng.choice(wide[1:])
            self.step(cur, n, rng.random() < 0.5)
            self.flags(rng.random() < 0.5, rng.random() < 0.5, cur, n)
            self.act(rng.randrange(len(QUERIES)), rng.randrange(len(QUERIES)), cur, n)

    def rust_defined(self, item):
        d, fam = item["desc"], item["fam"]
        if fam == "K":
            return True
        if d["n"] < 0:
            return False
        sel = d.get("cur", d.get("sel"))
        if fam == "S":
            if sel is None:
                return True
            return sel >= 0 and (d["n"] == 0 or sel < d["n"] or d["fwd"])
        return sel is None or sel >= 0

    def write(self, directory):
        directory.mkdir(parents=True, exist_ok=True)
        allp, rustp = directory / "all.txt", directory / "rust.txt"
        allp.write_text("".join(i["line"] + "\n" for i in self.items.values()))
        rust_ids = [cid for cid, i in self.items.items() if self.rust_defined(i)]
        rustp.write_text("".join(self.items[c]["line"] + "\n" for c in rust_ids))
        return allp, rustp, set(rust_ids)


def parse_results(text, ids, label):
    out = {}
    for line in text.splitlines():
        parts = line.split(" ")
        if len(parts) != 2:
            raise Fail(f"{label}: malformed result line {line!r}")
        if parts[0] in out:
            raise Fail(f"{label}: duplicate case {parts[0]}")
        out[parts[0]] = parts[1]
    if set(out) != set(ids):
        missing, extra = set(ids) - set(out), set(out) - set(ids)
        raise Fail(f"{label}: case set differs (missing {len(missing)}, extra {len(extra)})")
    return out


def mismatches(cases, results):
    return [(cid, cases.items[cid]["expected"], got) for cid, got in results.items() if got != cases.items[cid]["expected"]]


def require_equal(cases, results, label, ids=None):
    bad = mismatches(cases, results)
    if bad:
        shown = ", ".join(f"{c}: expected {e} actual {a}" for c, e, a in bad[:8])
        raise Fail(f"{label}: {len(bad)} of {len(results)} cases disagree with the reference ({shown})")


# ---------------------------------------------------------------------------
# Stages

def odin_build(g, name, package, out, mode, *, vet=True, extra=(), env_extra=None):
    argv = ["odin", "build", package, f"-o:{mode}", f"-out:{out}", *extra]
    if vet:
        argv += ["-vet", "-vet-packages:main"]
    g.run(name, argv, extra_env=env_extra)


def otool_libs(g, binary):
    _, out, _ = g.run(f"otool-{Path(binary).name}", ["otool", "-L", binary])
    libs = [line.strip().split(" (")[0] for line in out.splitlines()[1:] if line.strip()]
    if set(libs) != {LIBSYSTEM}:
        raise Fail(f"{binary}: links {libs}, expected only {LIBSYSTEM}")
    return libs


def stage_boundary(g):
    src = (PKG / "list_nav.odin").read_text()
    code = re.sub(r"//[^\n]*", "", src)
    if re.search(r"^\s*(import|foreign)\b", code, re.M):
        raise Fail("list_nav.odin must have no imports or foreign blocks")
    g.facts["production_imports"] = 0
    deps = ROOT / ".agents/skills/odin-package-design/scripts/deps.py"
    for label, entry, want in (
        ("production", "odin/list_nav", {"odin/list_nav"}),
        ("consumer", "odin/list_nav/consumer", {"odin/list_nav", "odin/list_nav/consumer"}),
    ):
        _, out, _ = g.run(f"deps-{label}", [sys.executable, "-B", deps, entry, "--collection", "emaki=odin",
                                            "--forbid", "vendor/gekko", "--forbid-tests-under", "odin"])
        got = {line.strip() for line in out.splitlines() if line.strip()}
        if got != want:
            raise Fail(f"deps {label}: local directories {sorted(got)} != {sorted(want)}")
        g.facts[f"deps_{label}"] = sorted(got)
    binaries = []
    for label, package, extra in (("package", "odin/list_nav", ()), ("consumer", "odin/list_nav/consumer", ("-collection:emaki=odin",))):
        sources = sorted((ROOT / package).glob("*_test.odin"))
        expected = sum(len(re.findall(r"^@\(test\)", p.read_text(), re.M)) for p in sources)
        for mode in MODES:
            out_bin = g.evidence / "bin" / f"{label}-tests-{mode}"
            out_bin.parent.mkdir(exist_ok=True)
            _, out, err = g.run(f"test-{label}-{mode}", ["odin", "test", package, "-vet", f"-o:{mode}", *extra,
                                                       "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-keep-executable", f"-out:{out_bin}"])
            text = out + err
            m = re.search(r"Finished (\d+) tests? in [^\n]*All tests were successful", text)
            if not m or int(m.group(1)) != expected or expected == 0:
                raise Fail(f"test-{label}-{mode}: expected {expected} executed tests, output: {text[-400:]!r}")
            if re.search(r"leak|bad free", text, re.I):
                raise Fail(f"test-{label}-{mode}: memory report in output")
            g.facts[f"tests_{label}_{mode}"] = int(m.group(1))
            if not out_bin.is_file():
                raise Fail(f"test-{label}-{mode}: kept test executable {out_bin} is missing")
            binaries.append(out_bin)
    return binaries


def build_native(g, mode, tree=None, tag="base", vet=True):
    base = (tree / "odin" / "list_nav") if tree else PKG
    bins = {}
    for sub in ("compare", "replay"):
        out_bin = g.evidence / "bin" / f"{sub}-{tag}-{mode}"
        out_bin.parent.mkdir(exist_ok=True)
        deps_file = g.evidence / "bin" / f"{sub}-{tag}-{mode}.deps.json"
        odin_build(g, f"build-{sub}-{tag}-{mode}", str(base / sub), out_bin, mode, vet=vet,
                   extra=["-export-dependencies:json", f"-export-dependencies-file:{deps_file}"])
        files = {str(Path(f).resolve()) for f in json.loads(deps_file.read_text())["source_files"]}
        mine = str((base / "list_nav.odin").resolve())
        original = str((PKG / "list_nav.odin").resolve())
        if mine not in files or (tree and original in files):
            raise Fail(f"{sub}-{tag}-{mode}: compiler source list does not match the intended list_nav.odin")
        bins[sub] = out_bin
    return bins


def run_compare(g, name, binary, cases_path, cases, ids):
    _, out, err = g.run(name, [binary, "run", cases_path])
    return parse_results(out, ids, name)


def stage_compare(g, cases, bins):
    allp, rustp, rust_ids = cases.write(g.evidence / "cases")
    all_ids = set(cases.items)
    g.facts["cases"] = {"total": len(all_ids), "rust_subset": len(rust_ids), "bits": cases.bits,
                        "families": {f: sum(1 for i in cases.items.values() if i["fam"] == f) for f in "KSAF"}}
    results = {}
    for mode in MODES:
        results[mode] = run_compare(g, f"odin-compare-{mode}", bins[mode]["compare"], allp, cases, all_ids)
        require_equal(cases, results[mode], f"odin-compare-{mode}")
    original = pinned_source(g)
    items = [source_item(original, m) for m in ("pub enum ListKey {", "pub fn list_key(", "pub fn step_index(", "pub fn activation_target(")]
    template = (PKG / "compare" / "rust_driver.rs.in").read_text()
    if template.count("// @@ORIGINAL@@") != 1:
        raise Fail("rust_driver.rs.in must contain the original marker once")
    rust_src = g.evidence / "rust" / "oracle.rs"
    rust_src.parent.mkdir(exist_ok=True)
    rust_src.write_text(template.replace("// @@ORIGINAL@@", "\n".join(items)))
    g.facts["original"]["extracted_items_sha256"] = [sha256(i.encode()) for i in items]
    rust_bin = g.evidence / "rust" / "oracle"
    g.run("rustc-oracle", ["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024", "-C", "overflow-checks=on",
                           "-Adead_code", rust_src, "-o", rust_bin])
    _, out, err = g.run("rust-oracle", [rust_bin, rustp])
    rust_results = parse_results(out, rust_ids, "rust-oracle")
    require_equal(cases, rust_results, "rust-oracle")
    for cid in rust_ids:
        if rust_results[cid] != results["none"][cid]:
            raise Fail(f"Rust and Odin disagree on {cid}: {rust_results[cid]} vs {results['none'][cid]}")
    g.facts["rust_compared"] = len(rust_ids)
    return results["none"], allp


def stage_lean(g, cases, allp):
    olean = g.evidence / "olean"
    olean.mkdir()
    env = {"RAVEN_LEAN_OLEAN": str(olean), "LEAN_PATH": str(olean)}
    text = (PKG / "ListNav.lean").read_text()
    code = re.sub(r"/-.*?-/", "", text, flags=re.S)
    code = re.sub(r"--[^\n]*", "", code)
    if re.search(r"\b(sorry|admit|axiom)\b", code):
        raise Fail("ListNav.lean uses sorry, admit or axiom")
    g.facts["lean_theorems"] = len(re.findall(r"^theorem\s", code, re.M))
    g.run("lean-prove", [RAVEN / "raven", "lean", "prove", "odin/list_nav/ListNav.lean"], extra_env=env)
    g.run("lean-olean", ["lean", "--root=odin/list_nav", "-DwarningAsError=true", "-o", olean / "ListNav.olean",
                         "odin/list_nav/ListNav.lean"], extra_env=env)
    _, out, err = g.run("lean-oracle", ["lean", "--run", "odin/list_nav/Oracle.lean", str(cases.bits)], stdin_path=allp,
                        extra_env=env, timeout=1800)
    results = parse_results(out, set(cases.items), "lean-oracle")
    require_equal(cases, results, "lean-oracle")
    return results


def stage_quint(g):
    spec = "odin/list_nav/list_nav.qnt"
    g.run("quint-check", [RAVEN / "raven", "quint", "check", spec])
    itf = g.evidence / "itf"
    (itf / "test").mkdir(parents=True)
    (itf / "run").mkdir()
    g.run("quint-test", ["quint", "test", spec, "--match", "Test$", "--backend", "rust", f"--seed={g.seed}",
                         "--out-itf", str(itf / "test" / "{test}.itf.json")])
    directed = []
    for name in DIRECTED:
        path = itf / "test" / f"{name}.itf.json"
        if not path.is_file() or path.stat().st_size == 0:
            raise Fail(f"missing ITF trace for {name}")
        directed.append(path)
    sampled = []
    limits = {"max_samples": 200, "max_steps": 40, "runs": 6}
    for k in range(limits["runs"]):
        path = itf / "run" / f"sample-{k}.itf.json"
        g.run(f"quint-run-{k}", ["quint", "run", spec, "--invariant=safe", f"--max-samples={limits['max_samples']}",
                                 f"--max-steps={limits['max_steps']}", f"--seed={g.seed + k}", "--backend", "rust",
                                 "--out-itf", str(path), "--verbosity=1"])
        if not path.is_file() or path.stat().st_size == 0:
            raise Fail(f"quint run {k} wrote no trace")
        sampled.append(path)
    g.facts["quint_limits"] = limits
    g.facts["traces"] = {"directed": [str(p) for p in directed], "sampled": [str(p) for p in sampled]}
    return directed, sampled


def witness_counts(text):
    counts = {}
    for line in text.splitlines():
        m = re.fullmatch(r"witness (\w+) (\d+)", line.strip())
        if m:
            counts[m.group(1)] = int(m.group(2))
    return counts


def replay(g, name, binary, traces, ok=(0,)):
    rc, out, err = g.run(name, [binary, *traces], ok=ok)
    return rc, out, err


def stage_replay(g, replays, directed, sampled):
    regressions = sorted((PKG / "tests").glob("*.itf.json")) if (PKG / "tests").is_dir() else []
    summary = {}
    for mode in MODES:
        binary = replays[mode]["replay"]
        _, out, _ = replay(g, f"replay-directed-{mode}", binary, directed)
        counts = witness_counts(out)
        if f"Replayed {len(directed)} traces" not in out or "leaks=0 bad_frees=0" not in out:
            raise Fail(f"replay-directed-{mode}: incomplete replay: {out[-300:]!r}")
        missing = [w for w in WITNESSES if counts.get(w, 0) <= 0]
        if missing:
            raise Fail(f"replay-directed-{mode}: witnesses never replayed: {missing}")
        _, out2, _ = replay(g, f"replay-sampled-{mode}", binary, sampled)
        if f"Replayed {len(sampled)} traces" not in out2:
            raise Fail(f"replay-sampled-{mode}: incomplete replay")
        summary[mode] = {"directed": counts, "sampled": witness_counts(out2)}
        if regressions:
            replay(g, f"replay-regressions-{mode}", binary, [str(p) for p in regressions])
    g.facts["witnesses"] = summary
    g.facts["regressions"] = [str(p) for p in regressions]


# ---------------------------------------------------------------------------
# Controls

def first(text, pattern, label):
    m = re.search(pattern, text, re.M)
    if not m:
        raise Fail(f"{label}: expected {pattern!r} in {text[-600:]!r}")
    return m


def pred_key(keys, nonzero_mask):
    return lambda d: d["key"] in keys and (d["mask"] != 0) == nonzero_mask and not d["comp"]


def valid_sel(d):
    return d["sel"] is not None and 0 <= d["sel"] < d["n"]


MUTANTS = [
    {"id": "skip-composition-guard", "old": "\tif composing {\n\t\treturn .Pass\n\t}\n",
     "new": "\tif composing && false {\n\t\treturn .Pass\n\t}\n", "how": "replay", "trace": "composingTest",
     "diff": r"field res\.cmd: expected 0 actual 3", "action": "key", "step": 5},
    {"id": "enter-requires-unmodified", "old": "\tcase .Enter:\n\t\treturn .Activate\n",
     "new": "\tcase .Enter:\n\t\tif !modified {\n\t\t\treturn .Activate\n\t\t}\n", "how": "compare", "fam": "K",
     "pred": pred_key({"enter"}, True), "witness": ("k.enter.1.0", "A", "P")},
    {"id": "remove-plain-arrow-guard", "old": "\t\tif modified {\n\t\t\treturn .Pass\n\t\t}\n",
     "new": "\t\tif modified && false {\n\t\t\treturn .Pass\n\t\t}\n", "how": "compare", "fam": "K",
     "pred": pred_key({"up", "down"}, True), "witness": ("k.up.8.0", "P", "U"), "witness2": ("k.down.1.0", "P", "D")},
    {"id": "remove-stale-high-repair", "old": "\tif i >= n {\n\t\treturn last, true\n\t}\n",
     "new": "\tif i >= n && forward {\n\t\treturn last, true\n\t}\n", "how": "compare", "fam": "S",
     "pred": lambda d: d["n"] > 0 and d["cur"] is not None and d["cur"] > d["n"] and not d["fwd"],
     "witness": ("s.9.3.0", "2", "8"), "lean": True},
    {"id": "drop-matches-guard", "old": "\tif !matches || n <= 0 {\n", "new": "\tif n <= 0 {\n", "how": "replay",
     "trace": "outdatedTest", "diff": r"field res\.has: expected false actual true", "action": "key", "step": 5},
    {"id": "fallback-before-selection",
     "old": "if i, present := selected.?; present && i >= 0 && i < n {",
     "new": "if i, present := selected.?; present && i >= 0 && i < n && !nonempty {", "how": "compare", "fam": "FA",
     "pred": lambda d: ("matches" not in d or d["matches"]) and d.get("nonempty", len(d.get("q", b"")) > 0) and d["n"] > 0
     and valid_sel(d) and d["sel"] != 0,
     "witness": ("f.11.2.3", "2", "0")},
    {"id": "drop-nonempty-guard", "old": "\tif nonempty {\n\t\treturn 0, true\n\t}\n", "new": "\tif true {\n\t\treturn 0, true\n\t}\n",
     "how": "compare", "fam": "FA",
     "pred": lambda d: ("matches" not in d or d["matches"]) and not d.get("nonempty", len(d.get("q", b"")) > 0) and d["n"] > 0
     and not valid_sel(d),
     "witness": ("f.10.-.3", "-", "0")},
    # Added by the test review: each targets a branch no mutant above reaches.
    {"id": "forward-without-last-clamp", "old": "\t\tif i == last {\n\t\t\treturn last, true\n\t\t}\n",
     "new": "\t\tif i == last && false {\n\t\t\treturn last, true\n\t\t}\n", "how": "compare", "fam": "S",
     "pred": lambda d: d["fwd"] and d["n"] > 0 and d["cur"] is not None and d["cur"] == d["n"] - 1,
     "witness": ("s.2.3.1", "2", "3")},
    {"id": "backward-without-zero-clamp", "old": "\tif i == 0 {\n\t\treturn 0, true\n\t}\n",
     "new": "\tif i == 0 && false {\n\t\treturn 0, true\n\t}\n", "how": "compare", "fam": "S",
     "pred": lambda d: not d["fwd"] and d["n"] > 0 and d["cur"] == 0,
     "witness": ("s.0.3.0", "0", "-1")},
    {"id": "negative-index-is-selected", "old": "\tif !present || i < 0 {\n", "new": "\tif !present {\n",
     "how": "compare", "fam": "S",
     "pred": lambda d: d["n"] > 0 and d["cur"] is not None and d["cur"] < 0,
     "witness": ("s.-2.3.1", "0", "-1")},
    {"id": "stale-selection-activates",
     "old": "if i, present := selected.?; present && i >= 0 && i < n {",
     "new": "if i, present := selected.?; present && i >= 0 {", "how": "compare", "fam": "FA",
     "pred": lambda d: ("matches" not in d or d["matches"]) and d["n"] > 0 and d["sel"] is not None and d["sel"] >= d["n"],
     "witness": ("f.11.5.3", "0", "5")},
    {"id": "empty-list-allowed", "old": "\tif !matches || n <= 0 {\n", "new": "\tif !matches {\n",
     "how": "compare", "fam": "FA",
     "pred": lambda d: ("matches" not in d or d["matches"]) and d["n"] <= 0
     and d.get("nonempty", len(d.get("q", b"")) > 0),
     "witness": ("f.11.-.0", "-", "0")},
    {"id": "length-only-equality", "old": "query == shown_query", "new": "len(query) == len(shown_query)",
     "how": "compare", "fam": "A", "driver_disagree": True,
     "pred": lambda d: d["n"] > 0 and len(d["q"]) == len(d["shown"]) and d["q"] != d["shown"],
     "witness": ("a.2.3.-.3", "-", "0")},
    {"id": "up-maps-to-down", "old": "\t\tif key == .Up {\n\t\t\treturn .Up\n\t\t}\n",
     "new": "\t\tif key == .Up {\n\t\t\treturn .Down\n\t\t}\n", "how": "compare", "fam": "K",
     "pred": pred_key({"up"}, False), "witness": ("k.up.0.0", "U", "D")},
]


def mutant_tree(g, m):
    tree = g.evidence / "mut" / m["id"]
    pkg = tree / "odin" / "list_nav"
    for sub in ("replay", "compare"):
        (pkg / sub).mkdir(parents=True)
        shutil.copyfile(PKG / sub / "main.odin", pkg / sub / "main.odin")
        if sha256((pkg / sub / "main.odin").read_bytes()) != sha256((PKG / sub / "main.odin").read_bytes()):
            raise Fail("driver copy differs from the original driver")
    source = (PKG / "list_nav.odin").read_text()
    if source.count(m["old"]) != 1:
        raise Fail(f"{m['id']}: the mutated condition occurs {source.count(m['old'])} times, expected exactly once")
    mutant = source.replace(m["old"], m["new"], 1)
    if mutant == source:
        raise Fail(f"{m['id']}: replacement changed nothing")
    (pkg / "list_nav.odin").write_text(mutant)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    return tree


def stage_mutants(g, cases, allp, lean_results, directed):
    by_name = {Path(p).name.split(".")[0]: str(p) for p in directed}
    killed = []
    for m in MUTANTS:
        tree = mutant_tree(g, m)
        bins = build_native(g, "none", tree, m["id"], vet=False)
        record = {"id": m["id"], "old": m["old"], "new": m["new"], "how": m["how"], "tree": str(tree)}
        if m["how"] == "compare":
            if m.get("driver_disagree"):
                # The mutant changes only the string procedure, so the driver's own
                # string/flag cross-check must reject exactly the predicted cases.
                _, out, err = g.run(f"mutant-{m['id']}-compare", [bins["compare"], "run", allp], ok=(1,))
                summary = first(err, r"^compare: cases=(\d+) bad=(\d+)$", m["id"])
                done, bad_n = int(summary.group(1)), int(summary.group(2))
                if done + bad_n != len(cases.items):
                    raise Fail(f"{m['id']}: summary cases={done} bad={bad_n} does not cover {len(cases.items)} cases")
                rows = re.findall(r"^compare: string and flag procedures disagree for (\S+) string=(\S+) flags=(\S+)$",
                                  err, re.M)
                disagreed = {cid: (flags, string) for cid, string, flags in rows}
                if len(rows) != len(disagreed) or bad_n != len(rows) or not rows:
                    raise Fail(f"{m['id']}: {len(rows)} disagreement lines for bad={bad_n}")
                if len(re.findall(r"^compare: rejected line: ", err, re.M)) != bad_n:
                    raise Fail(f"{m['id']}: rejected-line count differs from bad={bad_n}")
                unknown = [c for c in disagreed if c not in cases.items]
                if unknown:
                    raise Fail(f"{m['id']}: unknown case ids {unknown[:5]}")
                wrong = [c for c in disagreed
                         if not (cases.items[c]["fam"] in m["fam"] and m["pred"](cases.items[c]["desc"]))]
                if wrong:
                    raise Fail(f"{m['id']}: unintended disagreements: {wrong[:5]}")
                predicted = {c for c, it in cases.items.items() if it["fam"] in m["fam"] and m["pred"](it["desc"])}
                if predicted != set(disagreed):
                    raise Fail(f"{m['id']}: {len(predicted - set(disagreed))} predicted cases were not detected")
                remaining = parse_results(out, set(cases.items) - set(disagreed), f"mutant-{m['id']}-compare")
                stray = mismatches(cases, remaining)
                if stray:
                    raise Fail(f"{m['id']}: unrelated cases changed: {stray[:5]}")
                wit, want_exp, want_act = m["witness"]
                if disagreed.get(wit) != (want_exp, want_act) or cases.items[wit]["expected"] != want_exp:
                    raise Fail(f"{m['id']}: witness {wit} is {disagreed.get(wit)}, expected {(want_exp, want_act)}")
                record.update(detected=len(disagreed), witness_cases=[wit])
                killed.append(record)
                continue
            results = run_compare(g, f"mutant-{m['id']}-compare", bins["compare"], allp, cases, set(cases.items))
            bad = mismatches(cases, results)
            if not bad:
                raise Fail(f"{m['id']}: surviving mutant, no case disagrees")
            wrong = [(c, e, a) for c, e, a in bad if not (cases.items[c]["fam"] in m["fam"] and m["pred"](cases.items[c]["desc"]))]
            if wrong:
                raise Fail(f"{m['id']}: unintended failures: {wrong[:5]}")
            found = {c: (e, a) for c, e, a in bad}
            for key in ("witness", "witness2"):
                if key in m:
                    cid, want_exp, want_act = m[key]
                    exp_ok = cases.items[cid]["expected"] if cid in cases.items else None
                    if cid not in found or found[cid][1] != want_act or (want_exp is not None and found[cid][0] != want_exp):
                        raise Fail(f"{m['id']}: witness {cid} not detected as {want_exp} -> {want_act} (found {found.get(cid)}, reference {exp_ok})")
            if m.get("lean"):
                cid, want_exp, _ = m["witness"]
                if lean_results[cid] != want_exp:
                    raise Fail(f"{m['id']}: Lean result for {cid} is {lean_results[cid]}, expected {want_exp}")
            record.update(detected=len(bad), witness_cases=[c for c, _, _ in bad[:5]])
        else:
            trace = by_name[m["trace"]]
            _, out, err = g.run(f"mutant-{m['id']}-replay", [bins["replay"], trace], ok=(1,))
            first(err, rf"{re.escape(trace)} step {m['step']} action {m['action']} kind STATE_MISMATCH", m["id"])
            first(err, m["diff"], m["id"])
            record.update(trace=trace, diagnostic=[l for l in err.splitlines() if "step" in l][:1])
            if m["id"] == "skip-composition-guard":
                record["shrink"] = shrink_control(g, bins["replay"], trace, directed)
        killed.append(record)
    g.facts["mutants"] = killed


def shrink_control(g, mutant_replay, trace, directed):
    """Minimizes the failing trace with the pinned CLI, then replays it against
    the failing mutant (must still fail) and the corrected baseline (must pass)."""
    reduced = g.evidence / "shrunk" / "composing-enter.itf.json"
    reduced.parent.mkdir(exist_ok=True)
    g.run("shrink", [RAVEN / "raven", "quint", "shrink", trace, str(reduced), "--runner", str(mutant_replay)])
    if not reduced.is_file():
        raise Fail("shrink produced no trace")
    base = g.evidence / "bin" / "replay-base-none"
    g.run("shrink-replay-baseline", [base, reduced])
    _, _, err = g.run("shrink-replay-mutant", [mutant_replay, reduced], ok=(1,))
    first(err, r"field res\.cmd: expected 0 actual 3", "shrunk trace")
    steps = len(json.loads(reduced.read_text())["states"])
    full = len(json.loads(Path(trace).read_text())["states"])
    if steps >= full:
        raise Fail("shrunk trace is not smaller than the original")
    kept = None
    if g.promote:
        dest = PKG / "tests" / "composing-enter.itf.json"
        dest.parent.mkdir(exist_ok=True)
        if not dest.exists():
            shutil.copyfile(reduced, dest)
        kept = str(dest)
    return {"states": steps, "original_states": full, "path": str(reduced), "promoted": kept}


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--seed", type=int, default=20261216)
    parser.add_argument("--promote-regressions", action="store_true",
                        help="copy a confirmed minimized trace into odin/list_nav/tests (never the repository tests/)")
    args = parser.parse_args(argv)
    os.chdir(ROOT)
    g = Gate(args.seed, args.promote_regressions)
    try:
        require_tools(g)
        scratch_dir(g)
        bins = {mode: None for mode in MODES}
        test_binaries = stage_boundary(g)
        if len(test_binaries) != 2 * len(MODES):
            raise Fail(f"expected {2 * len(MODES)} test executables, got {len(test_binaries)}")
        for mode in MODES:
            bins[mode] = build_native(g, mode)
        _, out, _ = g.run("odin-int-bits", [bins["none"]["compare"], "bits"])
        bits = int(out.strip())
        if bits not in (32, 64):
            raise Fail(f"unexpected int width {bits}")
        cases = Cases(bits, args.seed)
        odin_results, allp = stage_compare(g, cases, bins)
        lean_results = stage_lean(g, cases, allp)
        if lean_results != odin_results:
            raise Fail("Lean and Odin results differ")
        for mode in MODES:
            for sub in ("compare", "replay"):
                g.facts.setdefault("linked", {})[f"{sub}-{mode}"] = otool_libs(g, bins[mode][sub])
        directed, sampled = stage_quint(g)
        stage_replay(g, bins, directed, sampled)
        for binary in test_binaries:
            g.facts.setdefault("linked", {})[Path(binary).name] = otool_libs(g, binary)
        stage_mutants(g, cases, allp, lean_results, directed)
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
