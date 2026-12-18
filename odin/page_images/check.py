"""Verification gate for odin/page_images.

Run from the repository root:

    mise exec -- python -B odin/page_images/check.py

Every child runs in the foreground to terminal exit with an argument array. Each step
writes its complete combined output to its own log inside one unique run directory below
.raven, and the gate writes a manifest (commands, tool versions, seeds, counts, statuses and
absolute log paths). The gate fails on a missing tool, a timeout, a signal, a partial log, a
missing test or evidence, or any unexpected status. Nothing is downloaded, committed or
published. A summary is also written to .raven/page-images-check.log.

Proof scope and sampled checks are reported separately: the Lean theorems are universal
statements about naturals with stated machine bounds; the Odin tests, the oracle
comparison, the Quint samples and the replay sample the implementation.
"""

import hashlib
import json
import os
import platform
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path.cwd().resolve()
PKG = "odin/page_images"
SEED = "165"
RAVEN = ".raven/raven"
TIMEOUT = 3600
MODES = ("none", "speed")
REQUIRED_FRAMEWORKS = {
    "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
    "/System/Library/Frameworks/ImageIO.framework/Versions/A/ImageIO",
    "/System/Library/Frameworks/CoreGraphics.framework/Versions/A/CoreGraphics",
}
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
THEOREM_RE = re.compile(r"^#print axioms\s+(\S+)", re.M)
RANDOM_TRACES = 50
DIRECTED = [
    "twoLeasesFailedThenSuccessTest",
    "unleasedReplacementTest",
    "cancelInvalidThenFreshTest",
    "renderOutcomesTest",
    "closeThenReleaseTest",
]


class Gate:
    def __init__(self):
        self.failures = []
        self.steps = []
        stamp = time.strftime("%Y%m%d-%H%M%S")
        self.run = (REPO / ".raven" / f"page-images-check-{stamp}-{secrets.token_hex(4)}").resolve()
        self.run.mkdir(parents=True)
        self.logs = self.run / "logs"
        self.logs.mkdir()
        self.env = dict(os.environ)
        # Resolve the build root before any scratch variable changes.
        root = subprocess.run(
            ["python3", "-B", "scripts/odin_paths.py"], capture_output=True, text=True, cwd=REPO, env=self.env, check=False
        )
        if root.returncode != 0 or not root.stdout.strip():
            raise SystemExit(f"cannot resolve the Odin build root: {root.stderr}")
        self.build_root = Path(root.stdout.strip())
        self.scratch = Path(tempfile.mkdtemp(prefix="run.", dir=self.build_root))
        for name in ("TMPDIR", "TMP", "TEMP"):
            self.env[name] = str(self.scratch)
        self.env["PAGE_IMAGES_TMP"] = str(self.scratch)
        self.versions = {}

    # -- infrastructure -------------------------------------------------------------

    def fail(self, name, message):
        self.failures.append(f"{name}: {message}")
        print(f"FAIL {name}: {message}", flush=True)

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
        entry = {"step": name, "argv": argv, "expected_exit": expect, "exit": code, "log": str(log), "seconds": round(time.time() - started, 2), "complete_log": complete}
        self.steps.append(entry)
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

    def need(self, condition, name, message):
        if not condition:
            self.fail(name, message)
        return condition

    # -- environment ------------------------------------------------------------------

    def check_environment(self):
        if platform.system() != "Darwin":
            self.fail("environment", "page_images requires macOS")
            return False
        # Tools pinned in mise.toml may be missing from PATH when the shell was not activated
        # (the gate is documented as `mise exec -- python -B`, but a nested environment can drop
        # the shims). Resolve each missing tool through mise and keep the result in self.env, so
        # every step, including `raven lean`, sees the same pinned binaries.
        # An installed elan shim can resolve in PATH without a selected toolchain.
        # Use the same compiler for Raven, the direct audit and the oracle.
        prefix = self.capture(["mise", "where", "github:leanprover/lean4"])
        compiler = Path(prefix) / "bin" / "lean"
        if not prefix or not compiler.is_file():
            self.fail("environment", "missing mise Lean compiler")
            return False
        self.env["RAVEN_TOOL_LEAN"] = str(compiler)
        self.env["PATH"] = str(compiler.parent) + os.pathsep + self.env.get("PATH", "")
        for tool in ("quint", "odin"):
            if shutil.which(tool, path=self.env.get("PATH")) is None and shutil.which("mise"):
                found = self.capture(["mise", "which", tool])
                if found and Path(found).exists():
                    self.env["PATH"] = str(Path(found).parent) + os.pathsep + self.env.get("PATH", "")
        odin = self.capture(["odin", "version"])
        lean = self.capture(["lean", "--version"])
        quint = self.capture(["quint", "--version"])
        self.versions = {"odin": odin, "lean": lean, "quint": quint, "python": sys.version.split()[0]}
        ok = self.need("dev-2026-12" in odin, "environment", f"Odin dev-2026-12 required, found {odin!r}")
        ok &= self.need(bool(lean), "environment", "lean is unavailable (run under mise exec)")
        ok &= self.need(bool(quint), "environment", "quint is unavailable")
        ok &= self.need(shutil.which("otool") is not None, "environment", "otool is unavailable")
        ok &= self.need((REPO / RAVEN).exists(), "environment", f"{RAVEN} is missing")
        for need in ("odin/page", f"{PKG}/arith.odin", f"{PKG}/proofs/Verified.lean", f"{PKG}/images.qnt"):
            ok &= self.need((REPO / need).exists(), "environment", f"missing {need}")
        return bool(ok)

    # -- imports and dependency audit ---------------------------------------------------

    def audit_imports(self):
        name = "import-audit"
        allowed_prod = re.compile(r'^(core|base):[A-Za-z0-9_/]+$|^\.\./(?:page|mac/imageio)$')
        allowed_foreign = {"system:System", "system:CoreFoundation.framework", "system:ImageIO.framework", "system:CoreGraphics.framework"}
        problems = []
        count = 0
        for path in sorted([*(REPO / PKG).glob("*.odin"), *(REPO / "odin/mac/imageio").glob("*.odin")]):
            if path.name.endswith("_test.odin"):
                continue
            text = path.read_text(encoding="utf-8")
            for m in re.finditer(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', text, re.M):
                count += 1
                if not allowed_prod.match(m.group(1)):
                    problems.append(f"{path.name}: unexpected import {m.group(1)!r}")
            for m in re.finditer(r'^\s*foreign\s+import\s+\w+\s+"([^"]+)"', text, re.M):
                if m.group(1) not in allowed_foreign:
                    problems.append(f"{path.name}: unexpected foreign import {m.group(1)!r}")
        consumer = REPO / PKG / "consumer" / "main.odin"
        for m in re.finditer(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', consumer.read_text(encoding="utf-8"), re.M):
            count += 1
            if m.group(1) not in ("..", "../../page") and not re.match(r"^(core|base):", m.group(1)):
                problems.append(f"consumer/main.odin: unexpected import {m.group(1)!r}")
        for p in problems:
            self.fail(name, p)
        self.steps.append({"step": name, "imports_checked": count, "problems": problems})
        print(f"{'ok' if not problems else 'FAILED':6} {name} imports={count}", flush=True)

    def audit_dependencies(self):
        """Compiler dependency lists for page (baseline), page_images and the consumer."""
        name = "dependency-audit"
        chains = {
            "page": {"odin/page"},
            "page_images": {"odin/page", "odin/mac/imageio", PKG},
            "consumer": {"odin/page", "odin/mac/imageio", PKG, f"{PKG}/consumer"},
        }
        entries = {"page": "odin/page", "page_images": PKG, "consumer": f"{PKG}/consumer"}
        page_tests = {}
        for mode in MODES:
            for label, entry in entries.items():
                prefix = self.run / f"deps-{label}-{mode}"
                code, _ = self.run_step(
                    f"deps-{label}-{mode}",
                    ["odin", "build", entry, "-vet", f"-o:{mode}", "-build-mode:obj", "-no-entry-point", f"-out:{prefix}.o",
                     "-export-dependencies:json", f"-export-dependencies-file:{prefix}.json"],
                )
                dep_file = Path(f"{prefix}.json")
                if code != 0 or not dep_file.exists():
                    self.fail(name, f"no dependency file for {label}/{mode}")
                    continue
                data = json.loads(dep_file.read_text(encoding="utf-8"))
                files = data.get("source_files", [])
                paths = []
                for f in files:
                    raw = f if isinstance(f, str) else f.get("name") or f.get("path") or ""
                    paths.append(Path(raw).resolve())
                local = [p for p in paths if str(p).startswith(str(REPO) + os.sep) and ".raven" not in p.relative_to(REPO).parts]
                dirs = {str(p.parent.relative_to(REPO)) for p in local}
                # vendored or toolchain sources outside the listed local packages are not allowed
                extra = dirs - chains[label]
                missing = chains[label] - dirs
                if extra:
                    self.fail(name, f"{label}/{mode}: unexpected local directories {sorted(extra)}")
                if missing:
                    self.fail(name, f"{label}/{mode}: expected packages absent {sorted(missing)}")
                tests_here = sorted(p.name for p in local if p.name.endswith("_test.odin"))
                bad_tests = [str(p) for p in local if p.name.endswith("_test.odin") and str(p.parent.relative_to(REPO)).startswith(PKG)]
                if bad_tests:
                    self.fail(name, f"{label}/{mode}: test files under page_images: {bad_tests}")
                for p in local:
                    rel = p.relative_to(REPO).as_posix()
                    if rel.startswith(f"{PKG}/fixtures") or rel.startswith(f"{PKG}/replay"):
                        self.fail(name, f"{label}/{mode}: fixture or replay source in production build: {rel}")
                if label == "page":
                    page_tests[mode] = tests_here
                elif mode in page_tests:
                    page_only = [t for t in tests_here if (REPO / "odin/page" / t).exists()]
                    if page_only != page_tests[mode]:
                        self.fail(name, f"{label}/{mode}: inherited page test set differs from the page-only baseline")
                self.steps.append({"step": f"{name}:{label}:{mode}", "local_dirs": sorted(dirs), "page_tests": len(tests_here)})

    # -- Lean --------------------------------------------------------------------------

    def lean(self):
        name = "lean"
        proofs = REPO / PKG / "proofs"
        verified = (proofs / "Verified.lean").read_text(encoding="utf-8")
        for bad in (r"\bsorry\b", r"\badmit\b", r"^\s*axiom\b", r"\bnative_decide\b", r"\bunsafe\b", r"\bpartial\b", r"\bIO\b"):
            body = re.sub(r"/-.*?-/", "", verified, flags=re.S)
            body = re.sub(r"--.*", "", body)
            if re.search(bad, body, re.M):
                self.fail(name, f"Verified.lean contains forbidden construct {bad}")
        theorems = THEOREM_RE.findall(verified)
        self.need(len(theorems) >= 25, name, f"expected at least 25 audited theorems, found {len(theorems)}")
        olean = self.run / "olean"
        out = self.run / "lean"
        olean.mkdir()
        out.mkdir()
        # Only RAVEN_LEAN_SRC is a documented raven variable (see the mise tasks); the olean
        # needed by the oracle is produced by plain `lean -o`, which is standard Lean.
        lean_env = {"RAVEN_LEAN_SRC": f"{PKG}/proofs", "LEAN_PATH": str(olean)}
        self.run_step("lean-prove", [RAVEN, "lean", "prove", f"{PKG}/proofs/Verified.lean"], lean_env)
        # Independent elaboration: writes Verified.olean and prints the axiom report of every theorem.
        code, text = self.run_step("lean-axioms", ["lean", "-o", str(olean / "Verified.olean"), f"{PKG}/proofs/Verified.lean"], lean_env)
        self.need((olean / "Verified.olean").exists(), name, "Verified.olean was not produced")
        reported = {}
        for m in re.finditer(r"'([^']+)' (?:depends on axioms: \[([^\]]*)\]|does not depend on any axioms)", text):
            axioms = {a.strip() for a in (m.group(2) or "").split(",") if a.strip()}
            reported[m.group(1)] = axioms
        for t in theorems:
            if t not in reported:
                self.fail(name, f"no axiom report for {t}")
            elif not reported[t] <= ALLOWED_AXIOMS:
                self.fail(name, f"{t} depends on unexpected axioms {sorted(reported[t] - ALLOWED_AXIOMS)}")
        for line in ("sorryAx", "error:"):
            if line in text:
                self.fail(name, f"lean output contains {line!r}")
        oracle = self.run / "oracle.txt"
        code, text = self.run_step("lean-oracle", ["lean", "--run", f"{PKG}/proofs/Oracle.lean"], lean_env)
        if code == 0:
            body = text.split("\n", 1)[1] if "\n" in text else ""
            body = re.sub(r"\nexit status: \d+\s*$", "\n", body)
            oracle.write_text(body, encoding="utf-8")
        self.need(oracle.exists() and oracle.stat().st_size > 0, name, "oracle rows missing")
        self.oracle = oracle
        self.proved = len(theorems)
        self.audited = len(reported)

    # -- Odin tests and builds -------------------------------------------------------------

    def count_tests(self, directory):
        total = 0
        for path in (REPO / directory).glob("*_test.odin"):
            total += len(re.findall(r"^@\(test\)", path.read_text(encoding="utf-8"), re.M))
        return total

    def parse_finished(self, text):
        m = re.search(r"Finished (\d+) tests?", text)
        return int(m.group(1)) if m else None

    def odin_tests(self):
        self.test_bins = {}
        for label, directory in (("package", PKG), ("consumer", f"{PKG}/consumer")):
            expected = self.count_tests(directory)
            self.need(expected > 0, f"test-{label}", "no @(test) cases found")
            for mode in MODES:
                binary = self.run / f"{label}-test-{mode}"
                report = self.run / f"oracle-report-{label}-{mode}.txt"
                env = {"PAGE_IMAGES_ORACLE": str(self.oracle), "PAGE_IMAGES_ORACLE_REPORT": str(report)} if label == "package" else {}
                code, text = self.run_step(
                    f"test-{label}-{mode}",
                    ["odin", "test", directory, "-keep-executable", "-vet", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}"],
                    env,
                )
                finished = self.parse_finished(text)
                self.need(finished == expected, f"test-{label}-{mode}", f"expected {expected} finished tests, saw {finished}")
                self.need("successful" in text, f"test-{label}-{mode}", "no success statement in test output")
                if label == "package":
                    rep = report.read_text(encoding="utf-8") if report.exists() else ""
                    self.need(rep.startswith("ORACLE OK"), f"test-{label}-{mode}", f"oracle report not ok: {rep!r}")
                    if (code == 0 and finished == expected and "successful" in text
                            and rep.startswith("ORACLE OK")
                            and self.need(binary.is_file(), f"test-{label}-{mode}", "missing retained binary")):
                        self.test_bins[mode] = binary
                    self.oracle_report = rep

    def builds(self):
        gen_dir = self.run / "fixtures"
        gen_dir.mkdir()
        self.fixture_dir = gen_dir
        for mode in MODES:
            gen = self.run / f"gen-{mode}"
            self.run_step(f"build-gen-{mode}", ["odin", "build", f"{PKG}/fixtures/gen", "-vet", f"-o:{mode}", f"-out:{gen}"])
            self.run_step(f"run-gen-{mode}", [str(gen), str(gen_dir)])
            consumer = self.run / f"consumer-{mode}"
            self.run_step(f"build-consumer-{mode}", ["odin", "build", f"{PKG}/consumer", "-vet", f"-o:{mode}", f"-out:{consumer}"])
            images = [str(gen_dir / n) for n in ("page.png", "page.jpg", "page.webp")]
            code, text = self.run_step(f"run-consumer-{mode}", [str(consumer), *images])
            for want in (
                "pages=3",
                "page 0 12x16 ocr=false",
                "render bytes=3072 first=12,34,56,255",
                "search matches=2 ranges=0-3,4-7",
            ):
                self.need(want in text, f"consumer-{mode}", f"missing output line {want!r}")
            self.need(re.search(r"select text=\S*猫", text) is not None, f"consumer-{mode}", "selection text missing")
            _, links = self.run_step(f"otool-{mode}", ["otool", "-L", str(consumer)])
            libs = set(re.findall(r"^\s+(\S+) \(", links, re.M))
            for lib in libs:
                if lib == "/usr/lib/libSystem.B.dylib" or lib in REQUIRED_FRAMEWORKS:
                    continue
                self.fail(f"otool-{mode}", f"unexpected link {lib}")
            for lib in REQUIRED_FRAMEWORKS:
                self.need(lib in libs, f"otool-{mode}", f"missing link {lib}")

    # -- evidence inventory, malformed inputs, repetition ------------------------------------

    REQUIRED_TESTS = {
        "arith_test.odin": ["test_target_admit_directed", "test_pixel_offsets", "test_thumbnail_edge_directed", "test_unpremultiply_exhaustive",
                            "test_word_step_directed", "test_refcount_decisions", "test_lean_oracle"],
        "ocr_test.odin": ["test_exhaustive_round_trip", "test_reference_validation", "test_strict_grammar", "test_depth_limits",
                          "test_japanese_search_and_selection_on_layer", "test_two_column_selection_on_layer", "test_alloc_failure_parse",
                          "test_alloc_failure_serialize", "test_zero_destroy_is_safe"],
        "native_test.odin": ["test_deck_search_and_selection", "test_japanese_search_and_lasso_through_deck", "test_exif_orientations_are_exact",
                             "test_alpha_gray_and_scaling", "test_formats_decode", "test_render_precedence", "test_open_failures",
                             "test_fifo_symlink_and_duplicates", "test_in_place_change_is_detected", "test_replacement_after_open_has_no_effect",
                             "test_native_acquisition_faults_at_open", "test_native_acquisition_faults_at_render",
                             "test_attach_precedence_and_failed_replacement", "test_lease_reclamation_is_exact",
                             "test_alloc_failure_open_attach", "test_alloc_failure_render_and_queries"],
        "thumb_test.odin": ["test_thumbnail_requests_on_real_images", "test_thumbnail_request_per_format",
                            "test_copy_blend_replaces_nonzero_destination"],
        "threads_test.odin": ["test_cancellation_at_every_barrier", "test_cancellation_beats_native_failure",
                              "test_alloc_failure_ocr_replacement", "test_concurrent_readers_and_writers"],
        "malformed_test.odin": ["test_truncation_sweep_all_formats", "test_corrupted_headers_never_crash", "test_unicode_and_space_paths",
                                "test_garbage_after_valid_image_is_safe"],
    }

    def audit_native_source(self):
        """Static facts about the production CoreGraphics / ImageIO use (not a substitute for the tests)."""
        name = "native-source-audit"
        native = (REPO / PKG / "native_darwin.odin").read_text(encoding="utf-8")
        m = re.search(r"^BLEND_COPY :: i32\((\d+)\)", native, re.M)
        self.need(m is not None and m.group(1) == "17", name, "BLEND_COPY must be kCGBlendModeCopy (17) from CGContext.h")
        prod = {p.name: p.read_text(encoding="utf-8") for p in (REPO / PKG).glob("*.odin") if not p.name.endswith("_test.odin")}
        # The thumbnail request is the only decode path: no full-image decode or fallback API.
        for api in ("CGImageSourceCreateImageAtIndex", "CGImageSourceCreateWithURL", "CGImageSourceCreateIncremental",
                    "kCGImageSourceCreateThumbnailFromImageIfAbsent"):
            for fname, text in prod.items():
                self.need(api not in text, name, f"{fname} references the full-image decode API {api}")
        render = prod["render_darwin.odin"]
        self.need(len(re.findall(r"CGImageSourceCreateThumbnailAtIndex\(", render)) == 1, name, "render must call CGImageSourceCreateThumbnailAtIndex exactly once")
        self.need("kCGImageSourceCreateThumbnailFromImageAlways" in render and "kCGImageSourceThumbnailMaxPixelSize" in render, name, "thumbnail options missing")
        for seam in ("thumb_obs.requests", "thumb_obs.max_pixel", "dest_prefill !="):
            idx = render.find(seam)
            self.need(idx >= 0 and "when ODIN_TEST" in render[max(0, idx - 200):idx], name, f"test seam {seam!r} is not guarded by when ODIN_TEST")
        self.steps.append({"step": name})
        print(f"{'ok' if not self.failures else 'check':6} {name}", flush=True)

    def audit_test_inventory(self):
        """Missing evidence fails the gate: every required test must exist as an @(test) proc."""
        name = "test-inventory"
        for fname, procs in self.REQUIRED_TESTS.items():
            path = REPO / PKG / fname
            if not self.need(path.exists(), name, f"missing test file {fname}"):
                continue
            text = path.read_text(encoding="utf-8")
            for proc in procs:
                if not re.search(r"^@\(test\)\s*\n" + re.escape(proc) + r" :: proc\(t: \^testing\.T\)", text, re.M):
                    self.fail(name, f"{fname}: required test {proc} is absent or not marked @(test)")
        consumer = REPO / PKG / "consumer" / "consumer_test.odin"
        self.need(consumer.exists() and len(re.findall(r"^@\(test\)", consumer.read_text(encoding="utf-8"), re.M)) >= 4, name, "consumer tests missing")
        self.steps.append({"step": name, "files": sorted(self.REQUIRED_TESTS)})
        print(f"{'ok' if not self.failures else 'check':6} {name}", flush=True)

    def stress_repeats(self):
        """Run each compiled package test binary repeatedly: concurrency and lease tests must be stable."""
        counts = {"none": 3, "speed": 5}
        for mode, n in counts.items():
            binary = self.test_bins.get(mode)
            if binary is None:
                self.fail("stress", f"no test binary for {mode}")
                continue
            for i in range(n):
                _, text = self.run_step(f"stress-{mode}-{i}", [str(binary)], {"PAGE_IMAGES_ORACLE": str(self.oracle)})
                self.need("successful" in text, f"stress-{mode}-{i}", "no success statement")

    def malformed_consumer_runs(self):
        """The compiled consumer must reject malformed inputs with a specific status and index."""
        name = "consumer-malformed"
        work = self.run / "malformed"
        work.mkdir()
        good = self.fixture_dir / "page.png"
        if not self.need(good.exists(), name, "fixture page.png missing"):
            return
        data = good.read_bytes()
        (work / "empty.png").write_bytes(b"")
        (work / "junk.png").write_bytes(b"this is not an image at all")
        (work / "header_only.png").write_bytes(data[:8])
        (work / "cut_in_signature.png").write_bytes(data[:3])
        (work / "dir").mkdir()
        fifo = work / "pipe.png"
        os.mkfifo(fifo)
        unicode_name = work / "猫 の ページ.png"
        unicode_name.write_bytes(data)
        cases = [
            ("empty", [work / "empty.png"], 1, ["open failed", "Invalid_Image", "index = 0"]),
            ("junk", [work / "junk.png"], 1, ["open failed", "Invalid_Image", "index = 0"]),
            ("header-only", [work / "header_only.png"], 1, ["open failed", "Invalid_Image"]),
            ("cut-in-signature", [work / "cut_in_signature.png"], 1, ["open failed", "Invalid_Image"]),
            ("directory", [work / "dir"], 1, ["open failed", "Not_Regular"]),
            ("fifo", [fifo], 1, ["open failed", "Not_Regular"]),
            ("missing", [work / "missing.png"], 1, ["open failed", "IO"]),
            ("good-then-junk", [good, work / "junk.png"], 1, ["open failed", "Invalid_Image", "index = 1"]),
            ("unicode-name", [unicode_name], 0, ["pages=1", "page 0 12x16 ocr=false", "render bytes=3072 first=12,34,56,255"]),
        ]
        for mode in MODES:
            consumer = self.run / f"consumer-{mode}"
            self.run_step(f"{name}-{mode}-usage", [str(consumer)], expect=2)
            for label, paths, expect, wants in cases:
                _, text = self.run_step(f"{name}-{mode}-{label}", [str(consumer), *[str(p) for p in paths]], expect=expect)
                for want in wants:
                    self.need(want in text, f"{name}-{mode}-{label}", f"diagnostic lacks {want!r}")

    def replay_regressions(self):
        """Checked-in minimized traces under odin/page_images/tests are replayed in both modes."""
        name = "regressions"
        traces = sorted((REPO / PKG / "tests").glob("*.itf.json"))
        self.steps.append({"step": name, "traces": [t.name for t in traces]})
        if not traces:
            print(f"{'ok':6} {name} none checked in (no divergence has been observed)", flush=True)
            return
        for mode in MODES:
            self.replay(mode, traces, f"regression-replay-{mode}")

    # -- Quint model and replay ------------------------------------------------------------

    def quint(self):
        name = "quint"
        model = f"{PKG}/images.qnt"
        self.model = model
        self.itf = self.run / "itf"
        self.itf.mkdir()
        self.run_step("quint-typecheck", ["quint", "typecheck", model])
        _, text = self.run_step(
            "quint-random",
            ["quint", "run", model, "--backend=rust", "--invariant=safe", "--max-samples=2000", "--max-steps=40",
             f"--n-traces={RANDOM_TRACES}", f"--seed={SEED}", f"--out-itf={self.itf}/random_{{seq}}.itf.json"],
        )
        self.need("[ok] No violation found" in text, name, "random run reported no invariant summary")
        _, lease_text = self.run_step("quint-leasestable", ["quint", "run", model, "--backend=rust", "--invariant=leaseStable", "--max-samples=2000", "--max-steps=40", f"--seed={SEED}"])
        self.need("[ok] No violation found" in lease_text, name, "leaseStable run reported no invariant summary")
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
        ops, statuses = set(), set()
        for p in randoms + directed:
            states = json.loads(p.read_text(encoding="utf-8")).get("states", [])
            if not states or states[0].get("op") != "init" or len(states) < 2:
                self.fail(name, f"trace {p.name} lacks init plus an action")
        for p in directed:
            for st in json.loads(p.read_text(encoding="utf-8"))["states"]:
                ops.add(st["op"])
                statuses.add((st["op"], st["status"], st["in_kind"]))
        for op in ("init", "publish", "acquire", "read", "release", "cancel", "fresh", "render", "close", "idle"):
            self.need(op in ops, name, f"directed runs never witness {op}")
        for want in (("publish", "ok", "ok"), ("publish", "invalid", "invalid"), ("publish", "oom", "oom"), ("acquire", "absent", ""),
                     ("render", "cancelled", ""), ("render", "range", ""), ("render", "backend", ""), ("render", "overflow", ""), ("render", "ok", "")):
            self.need(want in statuses, name, f"directed runs never witness {want}")
        self.randoms, self.directed = randoms, directed

    def build_replay(self):
        self.replay_bins = {}
        for mode in MODES:
            binary = self.run / f"replay-{mode}"
            self.run_step(
                f"build-replay-{mode}",
                ["odin", "build", f"{PKG}/replay", "-vet", "-vet-packages:main,page_images,page,fixtures", f"-o:{mode}", f"-out:{binary}"],
            )
            self.replay_bins[mode] = binary

    def replay(self, mode, traces, name, expect=0):
        return self.run_step(name, [str(self.replay_bins[mode]), *[str(t) for t in traces]], expect=expect)

    def run_replays(self):
        for mode in MODES:
            _, text = self.replay(mode, self.randoms + self.directed, f"replay-{mode}")
            m = re.search(r"Replayed (\d+) traces", text)
            total = int(m.group(1)) if m else None
            self.need(total == RANDOM_TRACES + len(DIRECTED), f"replay-{mode}", f"replayed {total} traces")
            self.replay_total = total

    # -- negative controls -------------------------------------------------------------------

    def clean_baselines(self, label):
        """The comparator and the replay pass on clean inputs, in both modes."""
        for mode in MODES:
            report = self.run / f"oracle-clean-{label}-{mode}.txt"
            self.run_step(f"clean-oracle-{label}-{mode}", [str(self.test_bins[mode])],
                          {"PAGE_IMAGES_ORACLE": str(self.oracle), "PAGE_IMAGES_ORACLE_REPORT": str(report)})
            self.need(report.exists() and report.read_text().startswith("ORACLE OK"), f"clean-oracle-{label}-{mode}", "clean oracle report not ok")
            self.replay(mode, self.directed, f"clean-replay-{label}-{mode}")

    def control_oracle(self):
        name = "control-1-oracle-byte-count"
        lines = self.oracle.read_text(encoding="utf-8").splitlines()
        target = [i for i, l in enumerate(lines) if re.match(r"^admit-\d+ admit 32 24 = ok 3072$", l)]
        if not self.need(len(target) == 1, name, "admitted 32x24 row not found exactly once"):
            return
        case_id = lines[target[0]].split()[0]
        mutated = list(lines)
        mutated[target[0]] = lines[target[0]].replace("= ok 3072", "= ok 3073")
        copy = self.run / "oracle-mutant-1.txt"
        copy.write_text("\n".join(mutated) + "\n", encoding="utf-8")
        differing = [i for i, (a, b) in enumerate(zip(lines, mutated)) if a != b]
        self.need(len(differing) == 1, name, "mutant must differ in exactly one row")
        for mode in MODES:
            report = self.run / f"oracle-mutant-report-{mode}.txt"
            report.unlink(missing_ok=True)
            self.run_step(f"{name}-{mode}", [str(self.test_bins[mode])],
                          {"PAGE_IMAGES_ORACLE": str(copy), "PAGE_IMAGES_ORACLE_REPORT": str(report)}, expect=1)
            rep = report.read_text() if report.exists() else ""
            want = f"ORACLE MISMATCH case={case_id} field=bytes expected=3073 actual=3072"
            self.need(rep.strip() == want, name, f"{mode}: diagnostic {rep!r} != {want!r}")
        self.clean_baselines("after-1")

    def mutate_itf(self, source_name, mutate):
        src = next(p for p in self.directed if source_name in p.name)
        data = json.loads(src.read_text(encoding="utf-8"))
        before = json.dumps(data, sort_keys=True)
        step = mutate(data["states"])
        self.need(step is not None, "itf-mutation", f"mutation point not reached in {source_name}")
        self.need(json.dumps(data, sort_keys=True) != before, "itf-mutation", "mutation changed nothing")
        copy = self.run / f"mutant-{src.name}"
        copy.write_text(json.dumps(data), encoding="utf-8")
        return copy, step

    @staticmethod
    def bigint(n):
        return {"#bigint": str(n)}

    def control_itf_lease(self):
        name = "control-2-itf-lease-generation"

        def mutate(states):
            for i, st in enumerate(states):
                if st["op"] == "publish" and st["in_kind"] == "ok" and int(st["in_gen"]["#bigint"]) == 4:
                    for entry in st["leases"]["#map"]:
                        if int(entry[0]["#bigint"]) == 0 and int(entry[1]["gen"]["#bigint"]) == 1:
                            entry[1]["gen"] = self.bigint(4)  # only the expected held lease; frozen record untouched
                            return i
            return None

        copy, step = self.mutate_itf("twoLeasesFailedThenSuccessTest", mutate)
        for mode in MODES:
            _, text = self.replay(mode, [copy], f"{name}-{mode}", expect=1)
            for want in (str(copy), f"step {step}", "action publish", "field leases[0].content_is_gen_4: expected true actual false"):
                self.need(want in text, name, f"{mode}: diagnostic lacks {want!r}")
        self.clean_baselines("after-2")

    def control_itf_cancel(self):
        name = "control-3-itf-cancelled-status"

        def mutate(states):
            for i, st in enumerate(states):
                if st["op"] == "render" and st["status"] == "cancelled" and int(st["in_tok"]["#bigint"]) == 1:
                    st["status"] = "ok"
                    return i
            return None

        copy, step = self.mutate_itf("cancelInvalidThenFreshTest", mutate)
        for mode in MODES:
            _, text = self.replay(mode, [copy], f"{name}-{mode}", expect=1)
            for want in (str(copy), f"step {step}", "action render", "field status: expected ok actual cancelled"):
                self.need(want in text, name, f"{mode}: diagnostic lacks {want!r}")
        self.clean_baselines("after-3")

    def control_quint_mutant(self):
        name = "control-4-quint-mutant"
        src = (REPO / self.model).read_text(encoding="utf-8")
        marker = "    val publishLeases = leases\n"
        self.need(src.count(marker) == 1, name, "mutation point not found exactly once")
        replacement = (
            "    val publishLeases = leases.keys().mapBy(s => "
            "if (ok and cur.get(pg) != 0 and leases.get(s).gen == cur.get(pg)) { gen: g, page: pg } else leases.get(s))\n"
        )
        mutant = self.run / "images_mutant.qnt"
        # the module name must match the file name for the default main module
        mutant.write_text(src.replace(marker, replacement).replace("module images {", "module images_mutant {"), encoding="utf-8")
        self.need(mutant.read_text() != src, name, "mutant identical to the model")
        self.run_step(f"{name}-typecheck", ["quint", "typecheck", str(mutant)])
        _, text = self.run_step(
            f"{name}-run",
            ["quint", "run", str(mutant), "--backend=rust", "--invariant=leaseStable", "--max-samples=2000", "--max-steps=40", f"--seed={SEED}"],
            expect=1,
        )
        self.need("[violation]" in text, name, "no [violation] in the mutant run")
        self.need("leaseStable" in text, name, "violation does not name leaseStable")
        # clean standalone command passes again
        self.run_step(f"{name}-clean-after", ["quint", "run", self.model, "--backend=rust", "--invariant=leaseStable", "--max-samples=2000", "--max-steps=40", f"--seed={SEED}"])
        self.clean_baselines("after-4")

    def control_replay_audit(self):
        """Mutant replay builds corrupt the tracker the way production reclamation bugs would;
        the per-serial audit must name the violated rule. Each is followed by clean baselines."""
        mutants = [
            ("5a-partial-free", "partial_free", r"field serial\[\d+\]\.leased_unchanged\.(frees|live_allocs|live_bytes|freed_bytes): expected \d+ actual \d+"),
            ("5b-failed-attach-leak", "failed_leak", r"field serial\[\d+\]\.failed_attach\.live_allocs: expected 0 actual 1"),
            ("5c-close-base-leak", "close_leak", r"field serial\[0\]\.close_base\.live_allocs: expected 0 actual 1"),
        ]
        for label, mutant, pattern in mutants:
            name = f"control-{label}"
            for mode in MODES:
                binary = self.run / f"replay-mutant-{mutant}-{mode}"
                self.run_step(f"{name}-build-{mode}", ["odin", "build", f"{PKG}/replay", "-vet", "-vet-packages:main,page_images,page,fixtures",
                                                       f"-o:{mode}", f"-define:PAGE_IMAGES_REPLAY_MUTANT={mutant}", f"-out:{binary}"])
                _, text = self.run_step(f"{name}-{mode}", [str(binary), *[str(t) for t in self.directed]], expect=1)
                self.need(re.search(pattern, text) is not None, name, f"{mode}: diagnostic does not match {pattern!r}")
                self.need("action " in text and "step " in text, name, f"{mode}: diagnostic lacks step and action")
            self.clean_baselines(f"after-{label}")

    # -- driver --------------------------------------------------------------------------------

    def finish(self):
        manifest = {
            "run_dir": str(self.run),
            "scratch": str(self.scratch),
            "versions": self.versions,
            "seed": SEED,
            "counts": {
                "audited_theorems": getattr(self, "audited", 0),
                "random_traces": len(getattr(self, "randoms", [])),
                "directed_traces": len(getattr(self, "directed", [])),
                "replayed_traces_per_mode": getattr(self, "replay_total", 0),
            },
            "oracle_report": getattr(self, "oracle_report", ""),
            "steps": self.steps,
            "failures": self.failures,
            "proof_scope": "universal over Nat with stated machine bounds (Verified.lean)",
            "sampled": "package tests, oracle rows, Quint samples, replay traces",
        }
        manifest_path = self.run / "manifest.json"
        manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        digest = hashlib.sha256(manifest_path.read_bytes()).hexdigest()[:16]
        summary = [
            f"page_images check: {'PASS' if not self.failures else 'FAIL'}",
            f"manifest: {manifest_path} sha256:{digest}",
            f"run dir: {self.run}",
            f"versions: {self.versions}",
            f"seed: {SEED}",
            f"counts: {manifest['counts']}",
            f"oracle: {manifest['oracle_report']}",
        ] + [f"failure: {f}" for f in self.failures]
        (self.run / "summary.log").write_text("\n".join(summary) + "\n", encoding="utf-8")
        print("\n".join(summary), flush=True)
        shutil.rmtree(self.scratch, ignore_errors=True)  # only this run's private scratch
        return 0 if not self.failures else 1


def main():
    if not (REPO / PKG).is_dir():
        print(f"run from the repository root: {PKG} not found in {REPO}", file=sys.stderr)
        return 2
    gate = Gate()
    try:
        if gate.check_environment():
            gate.audit_imports()
            gate.audit_dependencies()
            gate.audit_native_source()
            gate.audit_test_inventory()
            gate.lean()
            if getattr(gate, "oracle", None) and gate.oracle.exists():
                gate.odin_tests()
                if len(getattr(gate, "test_bins", {})) == len(MODES):
                    gate.stress_repeats()
            else:
                gate.fail("gate", "no oracle rows: Odin package tests were not run")
            gate.builds()
            if hasattr(gate, "fixture_dir"):
                gate.malformed_consumer_runs()
            gate.quint()
            if hasattr(gate, "randoms"):
                gate.build_replay()
                gate.replay_regressions()
                gate.run_replays()
                if not gate.failures and hasattr(gate, "test_bins") and len(gate.test_bins) == len(MODES):
                    gate.control_oracle()
                if not gate.failures:
                    gate.control_itf_lease()
                if not gate.failures:
                    gate.control_itf_cancel()
                if not gate.failures:
                    gate.control_quint_mutant()
                if not gate.failures:
                    gate.control_replay_audit()
    except Exception as err:  # a crash of the gate itself is a failure, never a pass
        gate.fail("gate", f"{type(err).__name__}: {err}")
    return gate.finish()


if __name__ == "__main__":
    sys.exit(main())
