"""Verification gate for the Scans directory reader.

Run from the repository root:

    mise exec -- python -B tests/scan_reader/check.py

Every child runs in the foreground to terminal exit with an argument array. Each step
writes its complete combined output to its own log inside one unique run directory below
the Raven output directory, and the gate writes a manifest (commands, tool versions, seeds, counts, statuses and
absolute log paths). The gate fails on a missing tool, a timeout, a signal, a partial log, a
missing test or evidence, or any unexpected status. Nothing is downloaded, committed or
published. A summary is also written to scan-reader-check.log. in the Raven output directory

Scope. Lean proves the order, page number, image name and attachment facts of
odin/scan_reader/proofs/Verified.lean. Odin tests, the oracle comparison, the Quint samples
and the replay sample the implementation. The native workspace cases drive the real consumer
binary offscreen with generated images. They never open a frontmost window. Not covered:
text selection by pointer drag, the clipboard, live window input, an image that vanishes
between enumeration and read, and invalid UTF-8 file names (APFS rejects them).
"""

import hashlib
import json
import os
import platform
import re
import secrets
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import fault_controls
import raven_home
import check_modes  # noqa: E402
import lean_tools  # noqa: E402

REPO = Path.cwd().resolve()
PKG = "odin/scan_reader"
TESTS = "tests/scan_reader"
SEED = "2612"
RAVEN = str(raven_home.raven())
TIMEOUT = 3600
MODES = check_modes.modes()
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
THEOREM_RE = re.compile(r"^#print axioms\s+(\S+)", re.M)
RANDOM_TRACES = 50
DIRECTED = ["partialSessionTest", "busyRetirementTest", "singlePageTest", "reopenAfterCloseTest"]
COLORS = {"a": (220, 30, 30), "b": (30, 200, 40), "c": (40, 60, 230)}


def png(w, h, rgb):
    """A tiny real RGB PNG written without Odin, independent of the Odin fixture package."""
    raw = b"".join(b"\x00" + bytes(rgb) * w for _ in range(h))

    def chunk(kind, data):
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def sidecar(w, h, text):
    return json.dumps({"version": 1, "page_width": w, "page_height": h, "blocks": [{"text": text, "words": [{"text": text, "rect": [0.1, 0.1, 0.5, 0.2]}]}]}).encode()


MUTATIONS = (
    ('2-reverse-comparator', f'{PKG}/order.odin', 'return a < b', 'return a > b', ['field layer\\[0\\]\\.text: expected alpha actual gamma']),
    ('3-shift-ocr-index', f'{PKG}/scan_darwin.odin', 'pi.deck_attach_ocr(deck, u32(i), doc.view)', 'pi.deck_attach_ocr(deck, u32(i + 1), doc.view)', ['field layers\\[0\\]: expected true actual false']),
    ('4-suppress-warning', f'{PKG}/scan_darwin.odin', 'if sink.emit == nil {', 'if true {', ['field warnings: expected 1 actual 0']),
    ('5-navigation-boundary', 'odin/workspace_host/decision/navigation.odin', 'if next {return c + 1 if c < last else last}', 'if next {return c + 1}', ['field cur: expected 2 actual 3']),
)


class Gate:
    def __init__(self):
        self.failures = []
        self.steps = []
        stamp = time.strftime("%Y%m%d-%H%M%S")
        self.run = (raven_home.output_dir() / f"scan-reader-check-{stamp}-{secrets.token_hex(4)}").resolve()
        self.run.mkdir(parents=True)
        self.logs = self.run / "logs"
        self.logs.mkdir()
        self.env = dict(os.environ)
        # Resolve the build root before any scratch variable changes.
        root = subprocess.run(["python3", "-B", "scripts/odin_paths.py"], capture_output=True, text=True, cwd=REPO, env=self.env, check=False)
        if root.returncode != 0 or not root.stdout.strip():
            raise SystemExit(f"cannot resolve the Odin build root: {root.stderr}")
        self.build_root = Path(root.stdout.strip())
        self.scratch = Path(tempfile.mkdtemp(prefix="run.", dir=self.build_root))
        for name in ("TMPDIR", "TMP", "TEMP"):
            self.env[name] = str(self.scratch)
        self.env["SCAN_READER_TMP"] = str(self.scratch)
        self.versions = {}
        self.test_bins = {}
        self.counts = {}

    # -- infrastructure -------------------------------------------------------------

    def fail(self, name, message):
        self.failures.append(f"{name}: {message}")
        print(f"FAIL {name}: {message}", flush=True)

    def need(self, condition, name, message):
        if not condition:
            self.fail(name, message)
        return condition

    def run_step(self, name, argv, env_extra=None, expect=0, timeout=TIMEOUT, cwd=None):
        """Run one foreground child; returns (returncode, log text). Fails on unexpected status."""
        log = self.logs / f"{len(self.steps):03d}-{re.sub(r'[^A-Za-z0-9_.-]+', '-', name)}.log"
        env = dict(self.env)
        env.update(env_extra or {})
        started = time.time()
        code = None
        with open(log, "w", encoding="utf-8") as out:
            out.write("$ " + " ".join(argv) + "\n")
            out.flush()
            try:
                proc = subprocess.run(argv, stdout=out, stderr=subprocess.STDOUT, env=env, cwd=cwd or REPO, timeout=timeout, check=False)
                code = proc.returncode
            except subprocess.TimeoutExpired:
                out.write(f"\ntimeout after {timeout}s\n")
                code = "timeout"
            except OSError as err:
                out.write(f"\ncannot start: {err}\n")
                code = "unstartable"
            out.write(f"\nexit status: {code}\n")
        text = log.read_text(encoding="utf-8", errors="replace")
        complete = text.rstrip().endswith(f"exit status: {code}")
        self.steps.append({"step": name, "argv": argv, "expected_exit": expect, "exit": code, "log": str(log), "seconds": round(time.time() - started, 2), "complete_log": complete})
        status = "ok" if code == expect and complete else "FAILED"
        print(f"{status:6} {name} exit={code} log={log}", flush=True)
        if code != expect:
            self.fail(name, f"exit status {code}, expected {expect} (log {log})")
        if not complete:
            self.fail(name, f"incomplete log {log}")
        return code, text

    def capture(self, argv):
        try:
            return subprocess.run(argv, capture_output=True, text=True, env=self.env, cwd=REPO, check=False, timeout=120).stdout.strip()
        except (OSError, subprocess.TimeoutExpired):
            return ""

    # -- environment ------------------------------------------------------------------

    def check_environment(self):
        if platform.system() != "Darwin":
            self.fail("environment", "scan_reader requires macOS")
            return False
        try:
            compiler = lean_tools.pin(self.env, lean_tools.from_mise(REPO, self.env, 120))
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            self.fail("environment", f"cannot pin Lean: {error}")
            return False
        for tool in ("quint", "odin"):
            if shutil.which(tool, path=self.env.get("PATH")) is None and shutil.which("mise"):
                found = self.capture(["mise", "which", tool])
                if found and Path(found).exists():
                    self.env["PATH"] = str(Path(found).parent) + os.pathsep + self.env.get("PATH", "")
        odin = self.capture(["odin", "version"])
        lean = self.capture([compiler, "--version"])
        quint = self.capture(["quint", "--version"])
        self.versions = {"odin": odin, "lean": lean, "quint": quint, "python": sys.version.split()[0]}
        ok = self.need("dev-2026-12" in odin, "environment", f"Odin dev-2026-12 required, found {odin!r}")
        ok &= self.need(bool(lean), "environment", "lean is unavailable (run under mise exec)")
        ok &= self.need(bool(quint), "environment", "quint is unavailable")
        ok &= self.need(shutil.which("otool") is not None, "environment", "otool is unavailable")
        ok &= self.need((REPO / RAVEN).exists(), "environment", f"{RAVEN} is missing")
        for need in (f"{PKG}/order.odin", f"{PKG}/scan_darwin.odin", f"{PKG}/proofs/Verified.lean", f"{PKG}/scan.qnt", f"{TESTS}/scan_test.odin", "odin/page_images", "odin/page"):
            ok &= self.need((REPO / need).exists(), "environment", f"missing {need}")
        return bool(ok)

    # -- imports and dependency audit ---------------------------------------------------

    def import_lines(self, path):
        text = path.read_text(encoding="utf-8")
        return [m.group(1) for m in re.finditer(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', text, re.M)], re.findall(r'^\s*foreign\s+import\s+\w+\s+"([^"]+)"', text, re.M)

    def audit_imports(self):
        name = "import-audit"
        allowed = re.compile(r'^(core|base):[A-Za-z0-9_/]+$|^\.\./(?:page|page_images)$')
        problems = []
        count = 0
        for path in sorted((REPO / PKG).glob("*.odin")):
            if path.name.endswith("_test.odin"):
                problems.append(f"test source inside the production package: {path.name}")
                continue
            imports, foreign = self.import_lines(path)
            for imp in imports:
                count += 1
                if not allowed.match(imp):
                    problems.append(f"{path.name}: unexpected import {imp!r}")
            for lib in foreign:
                if lib != "system:System":
                    problems.append(f"{path.name}: unexpected foreign import {lib!r}")
            text = path.read_text(encoding="utf-8")
            for banned in ("workspace_host", "gekko", "strip_window", "pdf_reader"):
                if banned in re.sub(r"//.*", "", text):
                    problems.append(f"{path.name}: mentions {banned}")
        # The workspace host must not import the scans reader. Only the consumer does.
        for path in sorted((REPO / "odin/workspace_host").rglob("*.odin")):
            if "scan_reader" in " ".join(self.import_lines(path)[0]) and "consumer" not in path.parts:
                problems.append(f"{path}: host package imports scan_reader")
        consumer = [p for p in sorted((REPO / "odin/workspace_host/consumer").glob("*.odin")) if "emaki:scan_reader" in " ".join(self.import_lines(p)[0])]
        if not consumer:
            problems.append("workspace consumer does not import emaki:scan_reader")
        for p in problems:
            self.fail(name, p)
        self.steps.append({"step": name, "imports_checked": count, "problems": problems})
        print(f"{'ok' if not problems else 'FAILED':6} {name} imports={count}", flush=True)

    def audit_dependencies(self):
        """Compiler dependency lists: scan_reader needs only itself, page_images and page."""
        name = "dependency-audit"
        want = {
            "scan_reader": (PKG, ["-build-mode:obj", "-no-entry-point"], {PKG, "odin/page_images", "odin/page", "vendor/gekko/image_codec", "vendor/gekko/image_codec/container"}),
        }
        for mode in MODES:
            for label, (entry, extra, allowed) in want.items():
                prefix = self.run / f"deps-{label}-{mode}"
                code, _ = self.run_step(
                    f"deps-{label}-{mode}",
                    ["odin", "build", entry, "-vet", f"-o:{mode}", *extra, f"-out:{prefix}.o", "-export-dependencies:json", f"-export-dependencies-file:{prefix}.json"],
                )
                dep_file = Path(f"{prefix}.json")
                if code != 0 or not dep_file.exists():
                    self.fail(name, f"no dependency file for {label}/{mode}")
                    continue
                files = json.loads(dep_file.read_text(encoding="utf-8")).get("source_files", [])
                paths = [Path(f if isinstance(f, str) else f.get("name") or f.get("path") or "").resolve() for f in files]
                local = [p for p in paths if str(p).startswith(str(REPO) + os.sep) and not p.is_relative_to(raven_home.output_dir())]
                dirs = {str(p.parent.relative_to(REPO)) for p in local}
                self.need(not (dirs - allowed), name, f"{label}/{mode}: unexpected local directories {sorted(dirs - allowed)}")
                self.need(PKG in dirs and "odin/page_images" in dirs and "odin/page" in dirs, name, f"{label}/{mode}: expected packages absent")
                self.need(not any(p.name.endswith("_test.odin") and str(p.parent.relative_to(REPO)).startswith(PKG) for p in local), name, f"{label}/{mode}: test files under scan_reader")
                for p in local:
                    rel = p.relative_to(REPO).as_posix()
                    self.need("/replay/" not in rel and "fixtures" not in rel, name, f"{label}/{mode}: fixture or replay source in production build: {rel}")
                self.steps.append({"step": f"{name}:{label}:{mode}", "local_dirs": sorted(dirs)})
        # The linked consumer resolves scan_reader through the collection and never links tests.
        for mode in MODES:
            prefix = self.run / f"deps-consumer-{mode}"
            code, _ = self.run_step(
                f"deps-consumer-{mode}",
                ["odin", "build", "odin/workspace_host/consumer", "-collection:emaki=odin", "-vet", f"-o:{mode}", "-build-mode:obj", "-no-entry-point", f"-out:{prefix}.o", "-export-dependencies:json", f"-export-dependencies-file:{prefix}.json"],
            )
            dep_file = Path(f"{prefix}.json")
            if code != 0 or not dep_file.exists():
                self.fail(name, f"no consumer dependency file for {mode}")
                continue
            files = json.loads(dep_file.read_text(encoding="utf-8")).get("source_files", [])
            paths = [Path(f if isinstance(f, str) else f.get("name") or f.get("path") or "").resolve() for f in files]
            rels = {p.relative_to(REPO).as_posix() for p in paths if str(p).startswith(str(REPO) + os.sep) and not p.is_relative_to(raven_home.output_dir())}
            self.need(any(r.startswith(f"{PKG}/") for r in rels), name, f"consumer/{mode}: scan_reader is not linked")
            # The consumer package keeps its own pre-existing *_test.odin files in its directory, which
            # odin lists as sources of the package. Only scan_reader and its tests must stay unlinked.
            self.need(not any(r.endswith("_test.odin") and (r.startswith(f"{PKG}/") or r.startswith(f"{TESTS}/")) for r in rels), name, f"consumer/{mode}: test sources linked")
            self.need(not any(r.startswith(f"{TESTS}/") for r in rels), name, f"consumer/{mode}: tests/scan_reader linked")
            self.need(not any("/replay/" in r or "/fixtures" in r for r in rels if r.startswith(PKG)), name, f"consumer/{mode}: replay or fixtures linked")

    def private_access(self):
        """An external package cannot reach package-private declarations."""
        name = "private-access"
        probe = self.scratch / "probe"
        probe.mkdir(exist_ok=True)
        src = probe / "probe.odin"
        src.write_text('package probe\nimport scans "emaki:scan_reader"\nmain :: proc() {\n\t_ = scans.valid_path("x")\n}\n', encoding="utf-8")
        code, text = self.run_step(name, ["odin", "check", str(src), "-file", "-collection:emaki=odin", "-vet"], expect=1)
        self.need("valid_path" in text, name, "private declaration was not rejected by name")
        ok_src = probe / "public.odin"
        ok_src.write_text('package probe\nimport scans "emaki:scan_reader"\nmain :: proc() {\n\t_ = scans.is_image_name("x.png")\n}\n', encoding="utf-8")
        self.run_step(f"{name}-public-control", ["odin", "check", str(ok_src), "-file", "-collection:emaki=odin", "-vet"])

    # -- Lean --------------------------------------------------------------------------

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
        self.need(len(theorems) >= 20, name, f"expected at least 20 audited theorems, found {len(theorems)}")
        olean = self.run / "olean"
        olean.mkdir()
        lean = self.env["RAVEN_TOOL_LEAN"]
        lean_env = {"RAVEN_LEAN_SRC": f"{PKG}/proofs", "LEAN_PATH": str(olean)}
        formal_part.proved(f"{PKG}/proofs/Verified.lean")
        code, text = self.run_step("lean-axioms", [lean, "-o", str(olean / "Verified.olean"), f"{PKG}/proofs/Verified.lean"], lean_env)
        self.need((olean / "Verified.olean").exists(), name, "Verified.olean was not produced")
        reported = {}
        for m in re.finditer(r"'([^']+)' (?:depends on axioms: \[([^\]]*)\]|does not depend on any axioms)", text):
            reported[m.group(1)] = {a.strip() for a in (m.group(2) or "").split(",") if a.strip()}
        for t in theorems:
            if t not in reported:
                self.fail(name, f"no axiom report for {t}")
            elif not reported[t] <= ALLOWED_AXIOMS:
                self.fail(name, f"{t} depends on unexpected axioms {sorted(reported[t] - ALLOWED_AXIOMS)}")
        for line in ("sorryAx", "error:"):
            self.need(line not in text, name, f"lean output contains {line!r}")
        oracle = self.run / "oracle.txt"
        code, text = self.run_step("lean-oracle", [lean, "--run", f"{PKG}/proofs/Oracle.lean"], lean_env)
        if code == 0:
            body = text.split("\n", 1)[1] if "\n" in text else ""
            oracle.write_text(re.sub(r"\nexit status: \d+\s*$", "\n", body), encoding="utf-8")
        self.need(oracle.exists() and oracle.stat().st_size > 0, name, "oracle rows missing")
        self.oracle = oracle
        self.counts["audited_theorems"] = len(reported)

    # -- Odin tests and builds -----------------------------------------------------------

    def count_tests(self, directory):
        total = 0
        for path in (REPO / directory).glob("*_test.odin"):
            total += len(re.findall(r"^@\(test\)", path.read_text(encoding="utf-8"), re.M))
        return total

    def parse_finished(self, text):
        m = re.search(r"Finished (\d+) tests?", text)
        return int(m.group(1)) if m else None

    def odin_tests(self):
        expected = self.count_tests(TESTS)
        self.need(expected >= 12, "tests", f"expected at least 12 @(test) cases, found {expected}")
        for mode in MODES:
            binary = self.run / f"scan-test-{mode}"
            report = self.run / f"oracle-report-{mode}.txt"
            code, text = self.run_step(
                f"test-scan-reader-{mode}",
                ["odin", "test", TESTS, "-collection:emaki=odin", "-keep-executable", "-vet", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1", f"-out:{binary}"],
                {"SCAN_READER_ORACLE": str(self.oracle), "SCAN_READER_ORACLE_REPORT": str(report)},
            )
            finished = self.parse_finished(text)
            self.need(finished == expected, f"test-{mode}", f"expected {expected} finished tests, saw {finished}")
            self.need("successful" in text, f"test-{mode}", "no success statement in test output")
            rep = report.read_text(encoding="utf-8") if report.exists() else ""
            self.need(rep.startswith("ORACLE OK"), f"test-{mode}", f"oracle report not ok: {rep!r}")
            if self.need(binary.is_file(), f"test-{mode}", "missing retained binary"):
                self.test_bins[mode] = binary
        self.counts["scan_reader_tests"] = expected
        # Repeat the retained binaries: descriptor and allocation tests must be stable.
        for mode, n in check_modes.select(("none", 2), ("speed", 3)):
            binary = self.test_bins.get(mode)
            if binary is None:
                continue
            for i in range(n):
                _, text = self.run_step(f"stress-{mode}-{i}", [str(binary)], {"SCAN_READER_ORACLE": str(self.oracle)})
                self.need("successful" in text, f"stress-{mode}-{i}", "no success statement")

    def oracle_control(self):
        """A one-row change to the Lean rows must be rejected at that row and then pass again."""
        name = "control-1-oracle-row"
        lines = self.oracle.read_text(encoding="utf-8").splitlines()
        target = [i for i, l in enumerate(lines) if l == "ext a.png = 1"]
        if not self.need(len(target) == 1, name, "row 'ext a.png = 1' not found exactly once"):
            return
        mutated = list(lines)
        mutated[target[0]] = "ext a.png = 0"
        copy = self.run / "oracle-mutant.txt"
        copy.write_text("\n".join(mutated) + "\n", encoding="utf-8")
        for mode in MODES:
            if mode not in self.test_bins:
                continue
            report = self.run / f"oracle-mutant-report-{mode}.txt"
            report.unlink(missing_ok=True)
            self.run_step(f"{name}-{mode}", [str(self.test_bins[mode])], {"SCAN_READER_ORACLE": str(copy), "SCAN_READER_ORACLE_REPORT": str(report)}, expect=1)
            rep = report.read_text() if report.exists() else ""
            self.need(rep.strip() == "ORACLE MISMATCH first=ext a.png = 0", name, f"{mode}: diagnostic {rep!r}")
        for mode in MODES:
            report = self.run / f"oracle-restored-report-{mode}.txt"
            self.run_step(f"{name}-restored-{mode}", [str(self.test_bins[mode])], {"SCAN_READER_ORACLE": str(self.oracle), "SCAN_READER_ORACLE_REPORT": str(report)})
            self.need(report.exists() and report.read_text().startswith("ORACLE OK"), name, f"{mode}: restored oracle not ok")

    def host_regressions(self):
        """Affected host packages: decision, options, reading, workspace host and the consumer."""
        p = "odin/workspace_host"
        for mode in MODES:
            for package in ("decision", "consumer/options", "reading", ".", "consumer"):
                label = package.replace("/", "-").replace(".", "host")
                code, text = self.run_step(
                    f"host-test-{label}-{mode}",
                    ["odin", "test", f"{p}/{package}", "-collection:emaki=odin", "-vet", f"-o:{mode}", "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{self.run}/host-{label}-{mode}"],
                    {"MTL_DEBUG_LAYER": "1"},
                )
                self.need("successful" in text, f"host-test-{label}-{mode}", "no success statement")

    # -- Quint model and replay ------------------------------------------------------------

    def quint(self):
        name = "quint"
        model = f"{PKG}/scan.qnt"
        self.model = model
        self.itf = self.run / "itf"
        self.itf.mkdir()
        self.run_step("quint-typecheck", ["quint", "typecheck", model])
        _, text = self.run_step(
            "quint-random",
            ["quint", "run", model, "--backend=rust", "--invariant=safe", "--max-samples=2000", "--max-steps=30", f"--n-traces={RANDOM_TRACES}", f"--seed={SEED}", f"--out-itf={self.itf}/random_{{seq}}.itf.json"],
        )
        self.need("[ok] No violation found" in text, name, "random run reported no invariant summary")
        self.run_step(
            "quint-directed",
            ["quint", "test", model, "--backend=rust", "--match=Test$", "--max-samples=1", f"--seed={SEED}", f"--out-itf={self.itf}/directed_{{test}}_{{seq}}.itf.json"],
        )
        randoms = sorted(self.itf.glob("random_*.itf.json"))
        directed = sorted(self.itf.glob("directed_*.itf.json"))
        self.need(len(randoms) == RANDOM_TRACES, name, f"expected exactly {RANDOM_TRACES} random traces, found {len(randoms)}")
        for t in DIRECTED:
            self.need(any(t in p.name for p in directed), name, f"no ITF trace for directed test {t}")
        self.need(len(directed) == len(DIRECTED), name, f"expected {len(DIRECTED)} directed traces, found {len(directed)}")
        directed_ops, random_ops, statuses = set(), set(), set()
        for p in randoms + directed:
            states = json.loads(p.read_text(encoding="utf-8")).get("states", [])
            if not states or states[0].get("op") != "init" or len(states) < 2:
                self.fail(name, f"trace {p.name} lacks init plus an action")
            for st in states:
                (directed_ops if p in directed else random_ops).add(st["op"])
                statuses.add((st["op"], st["status"]))
        for op in ("init", "open", "key", "hide", "show", "submit", "settle", "close"):
            self.need(op in directed_ops, name, f"directed runs never witness {op}")
            self.need(op in random_ops, name, f"random runs never witness {op}")
        for want in (("open", "missing"), ("open", "empty"), ("open", "ok"), ("close", "busy"), ("close", "ok")):
            self.need(want in statuses, name, f"traces never witness {want}")
        self.randoms, self.directed = randoms, directed
        self.counts["random_traces"] = len(randoms)
        self.counts["directed_traces"] = len(directed)

    def build_replay(self):
        self.replay_bins = {}
        for mode in MODES:
            binary = self.run / f"replay-{mode}"
            self.run_step(f"build-replay-{mode}", ["odin", "build", f"{PKG}/replay", "-collection:emaki=odin", "-vet", "-vet-packages:main,scan_reader,page_images,page,fixtures", f"-o:{mode}", f"-out:{binary}"])
            self.replay_bins[mode] = binary

    def replay(self, binary, traces, name, expect=0):
        return self.run_step(name, [str(binary), *[str(t) for t in traces]], expect=expect)

    def run_replays(self):
        for mode in MODES:
            _, text = self.replay(self.replay_bins[mode], self.randoms + self.directed, f"replay-{mode}")
            m = re.search(r"Replayed (\d+) traces", text)
            total = int(m.group(1)) if m else None
            self.need(total == RANDOM_TRACES + len(DIRECTED), f"replay-{mode}", f"replayed {total} traces")
            self.counts["replayed_traces_per_mode"] = total
        traces = sorted((REPO / TESTS / "regressions").glob("*.itf.json"))
        self.counts["regression_traces"] = len(traces)
        if traces:
            for mode in MODES:
                self.replay(self.replay_bins[mode], traces, f"regression-replay-{mode}")

    # -- mutation controls on isolated copies ---------------------------------------------------

    COPY_TREES = ("odin/scan_reader", "odin/page_images", "odin/page", "vendor/gekko/image_codec", "vendor/gekko/tests/image_codec/fixtures", "odin/workspace_host/decision", "vendor/gekko/ui", "vendor/raven/quint-odin")

    def make_copy(self, label):
        root = self.run / f"copy-{label}"
        for tree in self.COPY_TREES:
            shutil.copytree(REPO / tree, root / tree, ignore=shutil.ignore_patterns("*.itf.json", "__pycache__"))
        return root

    @staticmethod
    def digest(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def mutation(self, label, relfile, old, new, patterns):
        name = f"control-{label}"
        copy = self.make_copy(label)
        target = copy / relfile
        original = target.read_bytes()
        text = original.decode("utf-8")
        if not self.need(text.count(old) == 1, name, f"mutation point {old!r} not found exactly once in {relfile}"):
            return
        for mode in MODES:
            binary = self.run / f"mutant-{label}-{mode}"
            target.write_bytes(text.replace(old, new).encode("utf-8"))
            # A build failure is not detection.
            code, _ = self.run_step(f"{name}-build-{mode}", ["odin", "build", str(copy / PKG / "replay"), "-collection:emaki=" + str(copy / "odin"), "-vet", f"-o:{mode}", f"-out:{binary}"])
            if code != 0:
                continue
            _, out = self.run_step(f"{name}-replay-{mode}", [str(binary), *[str(t) for t in self.directed]], expect=1)
            for pattern in patterns:
                self.need(re.search(pattern, out) is not None, name, f"{mode}: diagnostic lacks {pattern!r}")
            self.need("step " in out and "action " in out, name, f"{mode}: diagnostic lacks step and action")
            self.need("Segmentation" not in out and "timeout" not in out, name, f"{mode}: crash or timeout is not detection")
            # Restore byte for byte, rebuild and replay the identical traces.
            target.write_bytes(original)
            self.need(self.digest(target) == self.digest(REPO / relfile), name, f"{mode}: restored file differs from the repository")
            restored = self.run / f"restored-{label}-{mode}"
            self.run_step(f"{name}-rebuild-{mode}", ["odin", "build", str(copy / PKG / "replay"), "-collection:emaki=" + str(copy / "odin"), "-vet", f"-o:{mode}", f"-out:{restored}"])
            self.replay(restored, self.directed, f"{name}-restored-replay-{mode}")

    def controls(self):
        for row in MUTATIONS:
            self.mutation(*row)

    # -- native consumer ------------------------------------------------------------------

    def build_consumer(self):
        self.consumers = {}
        for mode in MODES:
            binary = self.run / f"consumer-{mode}"
            self.run_step(f"build-consumer-{mode}", ["odin", "build", "odin/workspace_host/consumer", "-collection:emaki=odin", "-vet", f"-o:{mode}", f"-out:{binary}"])
            self.consumers[mode] = binary
            _, links = self.run_step(f"otool-{mode}", ["otool", "-L", str(binary)])
            self.need("Metal" in links, f"otool-{mode}", "consumer does not link Metal")

    def make_dir(self, label, files):
        d = self.scratch / f"native-{label}"
        d.mkdir()
        for rel, data in files:
            p = d / rel
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_bytes(data)
        return d

    def native_cases(self):
        name = "native"
        w, h = 24, 32
        # Created in reverse of the expected order a, b, c. Page b has a malformed sidecar.
        multi = self.make_dir("multi", [
            ("c.png", png(w, h, COLORS["c"])),
            ("c.ocr.json", sidecar(w, h, "gamma")),
            ("b.PNG", png(w, h, COLORS["b"])),
            ("b.ocr.json", b'{"version":1,'),
            ("a.png", png(w, h, COLORS["a"])),
            ("a.ocr.json", sidecar(w, h, "alpha")),
            ("notes.txt", b"not an image"),
        ])
        order = [COLORS["a"], COLORS["b"], COLORS["c"]]
        # initial page, three moves down (the last at the endpoint is a no-op), then back up
        steps = [0, 1, 2, 2, 1, 0, 0]
        source = self.make_dir("file", [("main.rs", b"fn main() {}\n")]) / "main.rs"
        for mode in MODES:
            binary = str(self.consumers[mode])
            cases = [
                ("scans-only", ["--offscreen", "--images", str(multi), "--focus", "Scans"]),
                ("scans-file-vim", ["--offscreen", "--images", str(multi), "--focus", "Scans", "--vim", "--", str(source)]),
                ("scans-with-pdf", ["--offscreen", "--images", str(multi), "--focus", "Reader"]),
            ]
            for label, argv in cases:
                _, text = self.run_step(f"{name}-{label}-{mode}", [binary, *argv], {"MTL_DEBUG_LAYER": "1"})
                self.check_scans_output(f"{name}-{label}-{mode}", text, order, steps)
                self.need("WORKSPACE_HOST_CONSUMER_OK" in text, f"{name}-{label}-{mode}", "missing consumer success line")
                warnings = re.findall(r"^emaki: warning: .*/b\.ocr\.json", text, re.M)
                self.need(len(warnings) == 1, f"{name}-{label}-{mode}", f"expected one b.ocr.json warning, saw {len(warnings)}")
                if label == "scans-with-pdf":
                    self.need("PDF Reader page=0" in text and "PDF Catalog" in text, f"{name}-{label}-{mode}", "PDF reader evidence missing next to Scans")
            self.failure_cases(mode, binary, multi)
        # control: the no-option offscreen run still passes unchanged
        self.run_step(f"{name}-no-option-control", [str(self.consumers["none"]), "--offscreen"], {"MTL_DEBUG_LAYER": "1"})

    def check_scans_output(self, name, text, order, steps):
        pages = re.findall(r"^SCANS_PAGE scale=(\d) step=(\d+) index=(\d+) count=(\d+) rgb=(\d+),(\d+),(\d+)$", text, re.M)
        self.need(len(pages) == 2 * len(steps), name, f"expected {2 * len(steps)} SCANS_PAGE rows, saw {len(pages)}")
        for scale, step, index, count, r, g, b in pages:
            step, index = int(step), int(index)
            if step >= len(steps):
                self.fail(name, f"unexpected step {step}")
                continue
            self.need(int(count) == 3 and index == steps[step], name, f"scale {scale} step {step}: index {index}, count {count}")
            want = order[steps[step]]
            got = (int(r), int(g), int(b))
            self.need(all(abs(a - b2) <= 14 for a, b2 in zip(got, want)), name, f"scale {scale} step {step}: color {got} differs from {want}")
        self.need("SCANS_FAIL" not in text, name, "consumer reported a step failure")

    def failure_cases(self, mode, binary, multi):
        name = f"native-failures-{mode}"
        empty = self.make_dir(f"empty-{mode}", [("notes.txt", b"text")])
        corrupt = self.make_dir(f"corrupt-{mode}", [("a.png", png(8, 8, (1, 2, 3))), ("b.png", b"not an image"), ("c.png", png(8, 8, (3, 2, 1)))])
        plain = self.make_dir(f"plain-{mode}", [("file.txt", b"x")]) / "file.txt"
        missing = self.scratch / f"no-such-dir-{mode}"
        cases = [
            ("missing", ["--offscreen", "--images", str(missing)], 1, ["emaki: cannot open page images", str(missing), "Missing"]),
            ("empty", ["--offscreen", "--images", str(empty)], 1, ["emaki: no page images found in", str(empty)]),
            ("regular-file", ["--offscreen", "--images", str(plain)], 1, ["emaki: cannot open page images", "Not_Directory"]),
            ("corrupt-middle", ["--offscreen", "--images", str(corrupt)], 1, ["emaki: cannot open page images", "b.png", "page 1"]),
            ("no-value", ["--images"], 2, ["usage:"]),
            ("duplicate", ["--images", str(multi), "--images", str(multi)], 2, ["usage:"]),
            ("equals-form", [f"--images={multi}"], 2, ["usage:"]),
            ("option-valued", ["--images", "--vim"], 2, ["usage:"]),
        ]
        for label, argv, code, wants in cases:
            _, text = self.run_step(f"{name}-{label}", [binary, *argv], expect=code)
            for want in wants:
                self.need(want in text, f"{name}-{label}", f"diagnostic lacks {want!r}")
            self.need("WORKSPACE_HOST_CONSUMER_OK" not in text, f"{name}-{label}", "a failed request reached the success path")

    # -- driver --------------------------------------------------------------------------------

    def finish(self):
        manifest = {
            "run_dir": str(self.run),
            "scratch": str(self.scratch),
            "versions": self.versions,
            "seed": SEED,
            "counts": self.counts,
            "steps": self.steps,
            "failures": self.failures,
            "proof_scope": "universal over lists of byte strings and Nat (Verified.lean)",
            "sampled": "package tests, oracle rows, Quint samples, replay traces, native offscreen cases",
        }
        path = self.run / "manifest.json"
        path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        digest = hashlib.sha256(path.read_bytes()).hexdigest()[:16]
        summary = [
            f"scan_reader check: {'PASS' if not self.failures else 'FAIL'}",
            f"manifest: {path} sha256:{digest}",
            f"run dir: {self.run}",
            f"versions: {self.versions}",
            f"seed: {SEED}",
            f"counts: {self.counts}",
            "failures:",
            *(f"  {f}" for f in self.failures),
        ]
        out = "\n".join(summary) + "\n"
        (raven_home.output_dir() / "scan-reader-check.log").write_text(out, encoding="utf-8")
        print(out, flush=True)
        shutil.rmtree(self.scratch, ignore_errors=True)
        return 1 if self.failures else 0


def main():
    enabled = fault_controls.wanted("verify:scan-reader", [row[:3] for row in MUTATIONS])
    gate = Gate()
    try:
        if gate.check_environment():
            gate.audit_imports()
            gate.audit_dependencies()
            gate.private_access()
            gate.lean()
            gate.odin_tests()
            gate.oracle_control()
            gate.quint()
            gate.build_replay()
            gate.run_replays()
            if enabled:
                gate.controls()
            gate.host_regressions()
            gate.build_consumer()
            gate.native_cases()
    finally:
        code = gate.finish()
    return code


if __name__ == "__main__":
    sys.exit(main())
