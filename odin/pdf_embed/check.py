"""Verify odin/pdf_embed: dependencies, proofs, model, vectors, replay, memory-checked tests,
the public consumer and isolated negative controls (design.md, Proof and replay gates and
Verification handoff).

Run through `mise run verify:pdf-embed`, which supplies RAVEN_RUN_DIR and the pinned tools by
wrapping `bin/raven builds run`. Every step runs in the foreground with a timeout. Complete
output goes to RAVEN_RUN_DIR/pdf-embed.log. Binaries, mirrors and temporary files live in
RAVEN_RUN_DIR/pdf-embed. A missing tool, an unexpected status, a timeout, a missing or extra
native test or an incomplete result fails the gate. All steps run, then the gate reports every
failed step and exits 1.

Negative controls never write a checkout file. The unmutated mirror "clean" is compiled once and its
binary, checked against its source before every use, gives each baseline and restored run by selecting
the named test. Each mutation is compiled from its own mirror. Each control uses a private mirror below
RAVEN_RUN_DIR/pdf-embed/mirror/<control>: the package directory is copied, every other entry of
the checkout root and of odin/ is a symlink to the real one. The mutation is applied to the copy
only, so an interrupted run leaves the checkout untouched. A control requires
  1. a passing baseline of one named native test on the clean mirror,
  2. exactly one unique match of the mutated text,
  3. the named test, alone, failing with exit 1 and exactly the intended diagnostics and no other
     error line (no compile error, crash, timeout or unrelated failure),
  4. byte-exact restoration of the mirror file, compared with the checkout file, and
  5. the same named test passing again from the clean binary.
Replay tampering controls (exact step and field) are run by tests/pdf_embed/replay/check.py,
which this gate runs and whose results it checks.

The stale-revision-pixels control mutates the freshness guard gpu_fresh of gpu.odin so that a frame
whose binding is gone counts as fresh. The native test
gpu_page_new_revision_never_reads_back_old_pixels then publishes the old pixels of the offscreen
target, and its measured readback fails with "stale revision readback pixel" before any status is
asserted. a_new_revision_drops_old_tokens_and_pixels stays as separate CPU level evidence.
"""
from dataclasses import dataclass
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
import check_modes  # noqa: E402

PKG = Path("odin/pdf_embed")
CONSUMER = Path("tests/pdf_embed/consumer")
REPLAY = Path("tests/pdf_embed/replay")
VECTORS_SCRIPT = PKG / "verify_vectors.py"
REPLAY_SCRIPT = REPLAY / "check.py"
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
RAVEN = raven_home.raven()
PACKAGE_NAME = "pdf_embed"
COLL_NAME = "emaki"
CHECKS = ("-vet", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
          "-define:ODIN_TEST_THREADS=1")
MODES = check_modes.select(("checked", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
CONTROL_MODE = MODES[0][1]
SEED = 20261221
TIMEOUT = 3600
STEP_TIMEOUT_REPLAY = 7200
VECTOR_ROWS = 280
VECTOR_KINDS = ("axis", "point", "drag", "abs", "valid")
REPLAY_DIRECTED = ("captureLifecycleTest", "lassoSaturationTest", "revisionAndUndoTest", "hideShowAndChoiceTest",
                   "failuresAndRetryTest", "framesAndDelayedCompletionTest", "twoInstancesTest",
                   "staleCaptureAcrossStatesTest")
REPLAY_SEEDS = (17, 83, 211)
REPLAY_CONTROLS = ("emitted", "points", "fresh", "identity", "fallback")

# Every native test by file. The totals are exact: a missing, renamed or added test fails.
EXPECTED_TESTS = {
    "catalog_test.odin": (
        "catalog_book_mounts_the_real_child_with_the_absolute_range",
        "catalog_choose_page_defers_while_hidden_or_unlaid_then_focuses_after_show",
        "catalog_keys_bubble_unless_focused_and_report_the_new_page",
        "catalog_browse_click_forwards_the_activated_absolute_page",
        "catalog_lasso_selection_carries_slot_identity_and_original_source",
        "catalog_hide_and_tool_change_cancel_capture_and_suppress_input",
        "catalog_wheel_bubbles_at_the_top_and_when_the_content_fits",
        "catalog_highlights_are_copied_replaced_and_validated",
        "catalog_and_reader_share_a_source_and_retire_independently",
        "catalog_layout_rejects_bad_geometry_and_keeps_the_slot_usable",
        "catalog_layout_accepts_the_host_target_frame_for_an_offset_slot",
    ),
    "crop_test.odin": (
        "cropped_reader_books_retire_first_range_first",
        "cropped_reader_books_retire_second_range_first",
        "cropped_catalog_books_retire_first_range_first",
        "cropped_catalog_books_retire_second_range_first",
        "full_and_cropped_books_run_simultaneously_without_aliasing",
        "cropped_reader_gesture_extracts_from_the_original_in_full_page_space",
        "cropped_catalog_gesture_extracts_from_the_original_in_full_page_space",
        "crop_conflicts_and_refusals_fail_visibly_without_leaks",
        "cropped_book_without_a_derive_callback_is_an_explicit_fallback",
        "crop_render_honors_cancellation",
        "crop_highlights_and_polygons_map_between_page_and_crop_space",
        "cropped_books_keep_full_page_highlights_for_the_caller",
    ),
    "embed_test.odin": (
        "crop_mapping_endpoints_offsets_and_bounds",
        "sample_mapping_uses_the_uncut_content",
        "resolver_reports_explicit_fallbacks_and_stale_identity",
        "text_drag_selects_with_slot_identity_in_either_direction",
        "lasso_uses_ordered_points_and_image_hits_on_the_absolute_page",
        "gesture_rules_browse_padding_cancel_hide_resize_and_stale_up",
        "a_new_revision_drops_old_tokens_and_pixels",
        "same_revision_deletion_hides_and_undo_gets_fresh_identity",
        "page_frames_show_the_crop_and_matching_highlights_only",
        "two_ids_on_one_source_share_content_only",
        "destroy_closes_hosts_and_a_closed_value_is_inert",
        "book_hosts_a_reader_with_page_choice_visibility_and_scroll_bubbling",
        "book_selection_carries_slot_identity_and_highlights_replace",
    ),
    "failure_test.odin": (
        "lasso_down_out_of_memory_never_starts_a_capture",
        "lasso_move_out_of_memory_after_movement_cancels_the_capture",
        "lasso_up_final_sample_out_of_memory_cancels_the_capture",
        "lasso_up_polygon_copy_out_of_memory_cancels_the_capture",
        "reentrant_source_callback_gets_busy_and_the_selection_is_unchanged",
        "reentrant_provider_acquire_gets_busy_and_the_mount_completes",
        "a_mount_parses_its_spec_once_and_holds_one_lease_per_owner",
        "a_refused_mount_allocation_releases_every_lease_and_the_retry_mounts",
        "a_slot_names_its_child_with_one_state",
        "a_cropped_child_closes_before_its_crop_lease_is_dropped",
        "env_build_failure_releases_every_stage",
    ),
    "fixture_test.odin": (),
    "gpu_test.odin": (
        "gpu_pixel_oracle_controls",
        "gpu_page_readback_at_1x_and_2x",
        "gpu_page_stale_submit_refused_destroy_and_drain",
        "gpu_page_new_revision_never_reads_back_old_pixels",
        "gpu_page_upload_failure_rolls_back_and_retries",
        "gpu_reader_book_readback_at_1x_and_2x",
        "gpu_catalog_book_readback_at_1x_and_2x",
        "gpu_cropped_catalog_book_readback_at_1x_and_2x",
        "gpu_cropped_reader_book_readback_at_1x_and_2x",
        "gpu_cropped_slots_share_an_adapter_through_the_gpu_path",
        "gpu_reader_book_stale_submit_abort_and_destroy_refusal",
        "gpu_catalog_book_stale_submit_abort_and_destroy_refusal",
    ),
    "real_pdf_test.odin": (
        "real_pdf_open_exposes_pages_and_distinct_identity",
        "real_pdf_caller_buffer_is_copied_on_open",
        "real_pdf_page_pixels_match_fixture_at_1x_and_2x",
        "real_pdf_crop_box_clips_bleed_and_sets_dimensions",
        "real_pdf_embed_crop_pixels_are_off_center",
        "real_pdf_embed_crop_maps_slot_points_to_page_points",
        "real_pdf_text_extraction_matches_fixture_per_page",
        "real_pdf_lasso_reports_absolute_page_and_identity",
        "real_pdf_lasso_outside_text_falls_back_to_crop_rect",
        "real_pdf_second_source_has_own_identity_and_content",
    ),
}
EXPECTED_TOTAL = sum(len(v) for v in EXPECTED_TESTS.values())

REQUIRED_THEOREMS = (
    "cropAxis_zero", "cropAxis_end", "cropAxis_mono", "cropAxis_contained", "product_bound", "drag_ordered",
    "drag_bounded", "range_index", "polygon_extrema_inside", "fallback_area_pos", "drag_corners_inside",
    "polygon_both_axes_inside", "fallback_rect_area_pos", "cropAxis_fits_u16", "absRef_in_range",
)
CONSUMER_CALLS = ("init", "open", "report", "resolve", "set_tool", "layout", "down", "up", "release", "poll", "destroy")

# Dependency rules. odin/gekko is a symlink to vendor/gekko, which deps.py resolves.
SIBLINGS = ("../catalog_view", "../element_host", "../page", "../page_catalog", "../pdf_cache", "../pdf_reader",
            "../gekko/gpu", "../gekko/images")
PROD_STD = ("base:runtime", "base:intrinsics", "core:sys/darwin/Foundation")
TEST_SIBLINGS = SIBLINGS + ("../pdf_source", "../gekko/gputest", "../gekko/paths", "../gekko/text")
CONSUMER_IMPORTS = tuple(f"{COLL_NAME}:{n}" for n in ("element_host", "page", "pdf_cache", "pdf_reader", "pdf_embed"))
NATIVE_OR_WINDOW = re.compile(r"metal|window|vendor:", re.I)
IMPORT = re.compile(r'^\s*import\s+(?:[A-Za-z_]\w*\s+)?"([^"]+)"', re.M)
# odin/editor is a legitimate part of the closure (element_host -> document_view -> editor).
FORBIDDEN_DIRS = ("odin/gekko/window", "odin/gekko/gputest", "vendor/raven", "odin/pdf_bridge", "odin/rich_editor")
PROD_REQUIRED_DIRS = ("odin/element_host", "odin/pdf_reader", "odin/catalog_view", "odin/page_catalog",
                      "odin/pdf_cache", "odin/page", "odin/gekko", "odin/gekko/gpu", "odin/gekko/images")

ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
CRASH = re.compile(r"\[FATAL\]|Caught signal|panic|Segmentation|Assertion failed|Illegal instruction", re.I)

RUN_ENV = os.environ.get("RAVEN_RUN_DIR")
if not RUN_ENV:
    print("GATE FAILED: RAVEN_RUN_DIR is not set; run through mise run verify:pdf-embed")
    raise SystemExit(1)
RUN = Path(RUN_ENV).resolve()
WORK = RUN / "pdf-embed"
LOG = RUN / "pdf-embed.log"
ENV = dict(os.environ)


class Failure(Exception):
    pass


def fail(message):
    print(f"GATE FAILED: {message}; log {LOG}", flush=True)
    with LOG.open("a") as log:
        log.write(f"GATE FAILED: {message}\n")
    raise Failure(message)


def log_write(text):
    with LOG.open("a") as log:
        log.write(text)


def run(*args, expect=0, label=None, timeout=TIMEOUT):
    """Run one foreground command. Returns (status, output) with ANSI codes removed."""
    argv = [str(a) for a in args]
    name = label or Path(argv[0]).name
    log_write("$ " + " ".join(argv) + "\n")
    try:
        proc = subprocess.run(argv, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout,
                              env=ENV)
    except subprocess.TimeoutExpired as exc:
        partial = exc.stdout.decode(errors="replace") if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        log_write(f"timeout after {timeout}s\n{partial}\n")
        fail(f"{name} timed out after {timeout}s")
    except FileNotFoundError:
        fail(f"{name}: tool {argv[0]} is missing")
    out = ANSI.sub("", proc.stdout)
    log_write(out + f"exit {proc.returncode}\n")
    print(f"+ {name} -> {proc.returncode}", flush=True)
    if expect == 0 and proc.returncode != 0:
        print(out[-4000:])
        fail(f"{name} exited {proc.returncode}, expected 0")
    return proc.returncode, out


def need(path):
    if not Path(path).exists():
        fail(f"missing required file {path}")


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def tree_digest(directory):
    h = hashlib.sha256()
    for path in sorted(Path(directory).rglob("*")):
        if path.is_file():
            h.update(str(path).encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


def no_vet_warning(out, name):
    if re.search(r"\bWarning:", out):
        fail(f"vet warning in {name}")


# ---------------------------------------------------------------------------
# Static audits

def declared_tests():
    """Returns {file name: tuple of test names} read from the sources."""
    found = {}
    for path in sorted(PKG.glob("*_test.odin")):
        text = path.read_text()
        names = tuple(re.findall(r"@\(test\)\s*\n(\w+) :: proc\(t: \^testing\.T\)", text))
        if len(names) != text.count("@(test)"):
            fail(f"{path} has a test attribute that is not followed by a standard test procedure")
        if re.search(r"testing\.skip|@\(disabled|ODIN_TEST_SKIP", text):
            fail(f"{path} skips or disables tests")
        found[path.name] = names
    return found


def inventory():
    for tool in ("odin", "quint"):
        if not shutil_which(tool):
            fail(f"pinned tool {tool} is not on PATH; run through mise")
    need(RAVEN)
    found = declared_tests()
    problems = []
    for name in sorted(set(found) | set(EXPECTED_TESTS)):
        have, want = found.get(name), EXPECTED_TESTS.get(name)
        if have is None:
            problems.append(f"{name} is missing")
        elif want is None:
            problems.append(f"{name} is not part of the expected inventory")
        else:
            problems.extend(f"{name}: missing test {t}" for t in want if t not in have)
            problems.extend(f"{name}: unexpected test {t}" for t in have if t not in want)
            if len(set(have)) != len(have):
                problems.append(f"{name}: duplicate test names")
    total = sum(len(v) for v in found.values())
    if total != EXPECTED_TOTAL:
        problems.append(f"{total} native tests are declared, expected exactly {EXPECTED_TOTAL}")
    if problems:
        fail("native test inventory differs: " + "; ".join(problems))
    print(f"+ inventory {total} native tests in {len(found)} files", flush=True)


def shutil_which(tool):
    return shutil.which(tool, path=ENV.get("PATH"))


def audit_imports(files, label, std, siblings):
    """Direct imports must come from the allowed set and never reach native Metal or windows."""
    for f in files:
        for path in IMPORT.findall(f.read_text()):
            if NATIVE_OR_WINDOW.search(path) and path not in siblings:
                fail(f"{label} {f} imports native Metal or a window package: {path}")
            if path.startswith(("core:", "base:")):
                if std is not None and path not in std:
                    fail(f"{label} {f} imports {path}, which is not in the allowed set")
            elif path not in siblings:
                fail(f"{label} {f} imports {path}, which is outside the allowed public packages")


def capture(*args):
    try:
        proc = subprocess.run([str(a) for a in args], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env=ENV, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return proc.stdout.strip() if proc.returncode == 0 else ""


def tools():
    """Pins lean, odin and quint. An installed elan shim can win on PATH without a selected
    toolchain, so every step (raven lean, verify_vectors.py) gets the mise compiler explicitly."""
    lean = ENV.get("RAVEN_TOOL_LEAN")
    if not (lean and Path(lean).is_file()):
        prefix = capture("mise", "where", "github:leanprover/lean4")
        lean = str(Path(prefix) / "bin" / "lean") if prefix else ""
    if not lean or not Path(lean).is_file():
        fail("the pinned Lean compiler is missing; run through mise")
    ENV["RAVEN_TOOL_LEAN"] = lean
    ENV["PATH"] = str(Path(lean).parent) + os.pathsep + ENV.get("PATH", "")
    for tool in ("odin", "quint"):
        if shutil_which(tool) is None:
            found = capture("mise", "which", tool)
            if found and Path(found).is_file():
                ENV["PATH"] = str(Path(found).parent) + os.pathsep + ENV.get("PATH", "")
        if shutil_which(tool) is None:
            fail(f"pinned tool {tool} is missing; run through mise")


def deps():
    common = ["--collection", f"{COLL_NAME}=odin", "--forbid-tests-under", "odin"]
    for d in FORBIDDEN_DIRS:
        common += ["--forbid", d]
    prod = [*common]
    for d in PROD_REQUIRED_DIRS:
        prod += ["--require", d]
    _, out = run(sys.executable, "-B", DEPS, PKG, *prod, label="deps package")
    if not out.strip() or str(PKG) not in out:
        fail("deps package printed no closure")
    cons = [*common]
    for d in ("odin/pdf_embed", "odin/element_host", "odin/pdf_reader", "odin/pdf_cache", "odin/page"):
        cons += ["--require", d]
    _, out = run(sys.executable, "-B", DEPS, CONSUMER, *cons, label="deps consumer")
    if not out.strip() or str(PKG) not in out:
        fail("deps consumer printed no closure")
    production = [f for f in sorted(PKG.glob("*.odin")) if not f.name.endswith("_test.odin")]
    if not production:
        fail("no production sources")
    audit_imports(production, "production", PROD_STD, SIBLINGS)
    audit_imports(sorted(PKG.glob("*_test.odin")), "test", None, TEST_SIBLINGS)
    consumer_files = sorted(CONSUMER.glob("*.odin"))
    audit_imports(consumer_files, "consumer", None, CONSUMER_IMPORTS)
    text = "\n".join(f.read_text() for f in consumer_files)
    if f"{COLL_NAME}:pdf_embed" not in text:
        fail("the consumer does not import the public package")
    for call in CONSUMER_CALLS:
        if not re.search(rf"\bpe\.{call}\b", text):
            fail(f"the consumer never calls pe.{call}")


# ---------------------------------------------------------------------------
# Proofs and model

def proofs():
    lean = PKG / "proofs/Embed.lean"
    need(lean)
    src = lean.read_text()
    if re.search(r"\b(sorry|admit|axiom|native_decide)\b", src.replace("No axioms, `sorry` or `native_decide`.", "")):
        fail("proof contains a forbidden escape hatch")
    for name in REQUIRED_THEOREMS:
        if not re.search(rf"^theorem {re.escape(name)}\b", src, re.M):
            fail(f"theorem {name} is missing from Embed.lean")
    _, out = run(RAVEN, "lean", "prove", lean, label="lean prove")
    if not out.strip() or re.search(r"sorry|\berror\b", out, re.I):
        fail("lean prove printed nothing, or reported sorry or an error")


def model():
    need(PKG / "embed.qnt")
    run(RAVEN, "quint", "check", PKG / "embed.qnt", label="quint check")
    run("quint", "test", PKG / "embed.qnt", "--backend", "rust", "--match", "Test$", f"--seed={SEED}", label="quint directed")
    run("quint", "run", PKG / "embed.qnt", "--invariant=safe", "--max-steps=12", "--max-samples=200", f"--seed={SEED}",
        label="quint safe")


def script_run(script, label, timeout):
    status, out = run(sys.executable, "-B", script, label=label, timeout=timeout)
    if not out.strip():
        fail(f"{label} printed nothing")
    return out


def vectors():
    out = script_run(VECTORS_SCRIPT, "vectors", TIMEOUT)
    m = re.search(r"pdf_embed vectors complete: (\d+) rows", out)
    if not m or int(m.group(1)) != VECTOR_ROWS:
        fail(f"the vector run did not complete with exactly {VECTOR_ROWS} rows")
    for kind in VECTOR_KINDS:
        if f"+ control changed {kind} -> 1" not in out:
            fail(f"the vector check did not reject a changed {kind} row")
    for label in ("control missing end row", "control dropped row"):
        if f"+ {label} -> 1" not in out:
            fail(f"the vector check did not run {label}")
    log = RUN / "pdf-embed-vectors" / "pdf-embed-vectors.log"
    if not log.is_file() or log.stat().st_size == 0:
        fail("the vector log is missing or empty")
    ok = re.findall(rf"pdf_embed vectors: ok rows={VECTOR_ROWS} ", log.read_text())
    if len(ok) < len(MODES):
        fail(f"the Odin vector executable reported {len(ok)} complete runs, expected {len(MODES)}")


def replay():
    out = script_run(REPLAY_SCRIPT, "replay", STEP_TIMEOUT_REPLAY)
    if "pdf_embed replay check complete" not in out:
        fail("the replay check did not complete")
    for mode, _ in MODES:
        for name in REPLAY_DIRECTED:
            if f"+ {mode} replay {name} -> 0" not in out:
                fail(f"{mode} replay of {name} did not run")
        for seed in REPLAY_SEEDS:
            if f"+ {mode} replay seed {seed} -> 0" not in out:
                fail(f"{mode} replay of seed {seed} did not run")
        if f"+ {mode} replay all -> 0" not in out:
            fail(f"{mode} replay of all traces did not run")
    for name in REPLAY_CONTROLS:
        if len(re.findall(rf"^\+ control {name} -> 1$", out, re.M)) != 2:
            fail(f"replay tamper control {name} did not fail twice with exit 1")
        if f"+ pristine after {name} -> 0" not in out:
            fail(f"the pristine witness was not replayed after control {name}")
    log = RUN / "pdf-embed-replay" / "replay.log"
    if not log.is_file() or log.stat().st_size == 0:
        fail("the replay log is missing or empty")


# ---------------------------------------------------------------------------
# Native tests and consumer

def odin_test(root_pkg, collection, flags, out, names=None, label=None):
    argv = ["odin", "test", root_pkg, f"-collection:{COLL_NAME}={collection}", *CHECKS, *flags, f"-out:{out}"]
    if names:
        argv.append(f"-define:ODIN_TEST_NAMES={PACKAGE_NAME}.{names}")
    return run(*argv, expect=None, label=label)


def passed(out, count):
    # Odin words the summary differently for one test and for several.
    ok = r"The test was successful\." if count == 1 else r"All tests were successful\."
    return (re.search(rf"Finished {count} tests? in [^\n]*{ok}", out) is not None
            and "[ERROR]" not in out and not CRASH.search(out))


def tests():
    inventory()
    for name, flags in MODES:
        status, out = odin_test(PKG, "odin", flags, WORK / f"tests-{name}", label=f"odin test {name}")
        no_vet_warning(out, f"odin test {name}")
        if status != 0 or not passed(out, EXPECTED_TOTAL):
            print(out[-4000:])
            fail(f"{name}: expected exactly {EXPECTED_TOTAL} passing native tests")


def consumer():
    for name, flags in MODES:
        exe = WORK / f"consumer-{name}"
        _, out = run("odin", "build", CONSUMER, f"-collection:{COLL_NAME}=odin", "-vet", *flags, f"-out:{exe}",
                     label=f"consumer build {name}")
        no_vet_warning(out, f"consumer build {name}")
        _, out = run(exe, label=f"consumer run {name}")
        if "pdf_embed consumer: ok leaks=0 bad_frees=0" not in out:
            fail(f"consumer {name} did not report a clean run")


# ---------------------------------------------------------------------------
# Isolated negative controls

@dataclass(frozen=True)
class Control:
    name: str
    file: str  # package file holding the mutation
    old: str  # must match exactly once
    new: str
    test: str  # the one native test that must detect it
    test_file: str  # source file whose location prefixes the diagnostics
    require: tuple  # message regexes that must each appear
    allow: tuple  # message regexes that are the only others accepted
    leaks: bool = False  # the mutation can leave an unreleased allocation behind


CONTROLS = (
    Control("crop-origin", "coords.odin", "return u16(lo + qq * (hi - lo) / 10000)", "return u16(qq * (hi - lo) / 10000)",
            "crop_mapping_endpoints_offsets_and_bounds", "embed_test.odin",
            (r"expected .+ to be 2500, got 0",), (r"expected .+, got .+", r"monotone and contained")),
    Control("drag-identity", "embed.odin", "embed_id = s.element_id}, s.allocator)", "embed_id = nil}, s.allocator)",
            "text_drag_selects_with_slot_identity_in_either_direction", "embed_test.odin",
            (r"selection carries the slot element id",), (r"selection carries the slot element id",)),
    Control("lasso-identity", "embed.odin", "embed_id = s.element_id}, s.allocator)", "embed_id = nil}, s.allocator)",
            "lasso_uses_ordered_points_and_image_hits_on_the_absolute_page", "embed_test.odin",
            (r"expected .+ to be 5, got 0",), (r"expected .+ to be 5, got 0",)),
    Control("book-identity", "embed.odin", "sel.embed_id = s.element_id", "sel.embed_id = nil",
            "book_selection_carries_slot_identity_and_highlights_replace", "embed_test.odin",
            (r"expected .+ to be 12, got 0",), (r"expected .+ to be 12, got 0",)),
    Control("stale-up", "embed.odin", "c.serial == s.cap_serial && c.serial != 0", "c.serial != 0",
            "gesture_rules_browse_padding_cancel_hide_resize_and_stale_up", "embed_test.odin",
            (r"stale up is ignored",), (r"stale up is ignored", r"expected snap\.capture_active to be true", r"expected has to be true", r"$", r"\d+ leaked allocations"), True),
    Control("lease-drop", "embed.odin", "e.user.drop(e.user.user, handle)", "_ = handle",
            "resolver_reports_explicit_fallbacks_and_stale_identity", "embed_test.odin",
            (r"expected .+ to be 0, got [1-9]\d*",), (r"expected .+ to be 0, got \d+",)),
    Control("outward-wheel-reader", "embed.odin", "out.consumed = res.consumed", "out.consumed = true",
            "book_hosts_a_reader_with_page_choice_visibility_and_scroll_bubbling", "embed_test.odin",
            (r"outward wheel bubbles",), (r"outward wheel bubbles",)),
    Control("outward-wheel-catalog", "catalog.odin", "out.consumed = res.consumed", "out.consumed = true",
            "catalog_wheel_bubbles_at_the_top_and_when_the_content_fits", "catalog_test.odin",
            (r"outward wheel bubbles at the top",), (r"outward wheel bubbles at the top", r"expected !scroll\(.+\)\.consumed to be true", r"$")),
    Control("catalog-overlay", "catalog.odin", "cv.set_highlights(s.catalog, hs)", "cv.set_highlights(s.catalog, hs[:0])",
            "gpu_catalog_book_readback_at_1x_and_2x", "gpu_test.odin",
            (r"the highlight tinted 0 pixels",), (r"the highlight tinted 0 pixels",)),
    Control("page-overlay", "gpu.odin", "for o in fr.overlay {", "for o in fr.overlay[:0] {",
            "gpu_page_readback_at_1x_and_2x", "gpu_test.odin",
            (r"highlight blend \[",), (r"highlight blend \[", r"highlight control: ")),
    Control("cpu-overlay", "embed.odin", "for hl in s.highlights {", "for hl in s.highlights[:0] {",
            "page_frames_show_the_crop_and_matching_highlights_only", "embed_test.odin",
            (r"expected .+ to be 1, got 0",), (r"expected .+ to be 1, got 0",)),
    Control("child-after-crop-lease", "embed.odin", "\tchild_close(s)\n\t// Closing", "\tcrop_release(s)\n\tchild_close(s)\n\t// Closing",
            "a_cropped_child_closes_before_its_crop_lease_is_dropped", "failure_test.odin",
            (r".*leases dropped while the child was live",), (r".*leases dropped while the child was live",)),
    Control("wrong-child-closed", "embed.odin", "\tcase .Reader:\n\t\trd.reader_release(&s.reader)\n", "\tcase .Reader:\n\t\tcatalog_release(s)\n",
            "a_cropped_child_closes_before_its_crop_lease_is_dropped", "failure_test.odin",
            (r".*the child is still open",), (r".*the child is still open", r".*leases dropped while the child was live", r"\d+ leaked allocations", r"$"), True),
    # A frame of the old revision counts as fresh after the same element id got a newer revision,
    # so submit accepts it and the old pixels reach the offscreen target. The measured pixel is the
    # only accepted diagnostic: the status assertions run after it and are skipped on a mismatch.
    Control("stale-revision-pixels", "gpu.odin",
            "return s != nil && effective(s) && s.has_layout && s.paint_gen == f.paint_gen",
            "return s == nil || effective(s) && s.has_layout && s.paint_gen == f.paint_gen",
            "gpu_page_new_revision_never_reads_back_old_pixels", "gpu_test.odin",
            (r"stale revision readback pixel \[",), (r"stale revision readback pixel \[",)),
)


def make_mirror(name):
    """A private copy of the package with every dependency linked to the real one."""
    root = WORK / "mirror" / name
    shutil.rmtree(root, ignore_errors=True)
    (root / "odin").mkdir(parents=True)
    for entry in sorted(Path(".").iterdir()):
        if entry.name not in ("odin", ".git"):
            (root / entry.name).symlink_to(entry.resolve())
    for entry in sorted(Path("odin").iterdir()):
        if entry.name != PKG.name:
            (root / "odin" / entry.name).symlink_to(entry.resolve())
    shutil.copytree(PKG, root / "odin" / PKG.name, symlinks=True)
    return root


def relative_digest(directory):
    """Content and names below `directory`, comparable between a mirror and the checkout."""
    h = hashlib.sha256()
    for path in sorted(Path(directory).rglob("*")):
        if path.is_file():
            h.update(str(path.relative_to(directory)).encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


def build_tests(root, binary, label):
    """Compile the whole native suite of one private mirror. Tests are selected when it runs."""
    pkg = root / "odin" / PKG.name
    if pkg.is_symlink() or pkg.resolve() == PKG.resolve():
        fail(f"{label}: the mirror package is not a private copy")
    binary.unlink(missing_ok=True)
    run("odin", "build", pkg, "-build-mode:test", f"-collection:{COLL_NAME}={root / 'odin'}", *CHECKS, *CONTROL_MODE,
        f"-out:{binary}", label=f"{label} build")
    if not binary.is_file():
        fail(f"{label}: the build produced no test binary")


def native(binary, test, label):
    return run(binary, f"-tests:{PACKAGE_NAME}.{test}", expect=None, label=label)


class CleanControl:
    """The one binary of the unmutated mirror, shared by every baseline and restoration."""

    def __init__(self):
        self.binary = WORK / "bin-clean"
        self.root = None

    def build(self):
        if self.root is None:
            root = make_mirror("clean")
            build_tests(root, self.binary, "clean control")
            self.root, self.digest = root, sha(self.binary)
            self.source = relative_digest(root / "odin" / PKG.name)

    def run(self, test, label):
        if (not self.binary.is_file() or sha(self.binary) != self.digest
                or relative_digest(self.root / "odin" / PKG.name) != self.source
                or relative_digest(PKG) != self.source):
            fail(f"{label}: the clean control binary or its source drifted")
        return native(self.binary, test, label)


def expect_pass(status, out, label):
    if status != 0 or not passed(out, 1):
        print(out[-3000:])
        fail(f"{label}: the named test did not pass cleanly")


def judge(c, status, out):
    label = f"control {c.name}"
    if status != 1:
        fail(f"{label}: exit {status}, expected 1 (a compile error, crash or timeout never qualifies)")
    if not re.search(r"Finished 1 test in", out):
        fail(f"{label}: the named test did not run to completion")
    if CRASH.search(out):
        fail(f"{label}: the run crashed")
    if not re.search(r"\bfail", out, re.I):
        fail(f"{label}: no failure was reported")
    where = rf"{re.escape(c.test_file)}:\d+:[^\]]*\]\s*"
    wanted = [re.compile(where + r) for r in c.require]
    allowed = [re.compile(where + a) for a in (*c.require, *c.allow)]
    allowed.append(re.compile(rf"{PACKAGE_NAME}\.{c.test}\b"))
    if c.leaks:
        allowed.append(re.compile(r"leak|bad free", re.I))
    errors = [line for line in out.splitlines() if "[ERROR]" in line]
    for w in wanted:
        if not any(w.search(line) for line in errors):
            print("\n".join(errors[-20:]))
            fail(f"{label}: the intended diagnostic {w.pattern} was not reported")
    for line in errors:
        if not any(a.search(line) for a in allowed):
            fail(f"{label}: unrelated failure: {line.strip()}")


def run_control(c, clean, baselines):
    label = f"control {c.name}"
    if c.test not in sum(declared_tests().values(), ()):
        fail(f"{label}: the native test {c.test} does not exist; add it as described in check.py")
    source = PKG / c.file
    original = source.read_bytes()
    text = original.decode()
    if text.count(c.old) != 1:
        fail(f"{label}: {c.file} contains {text.count(c.old)} matches of the target, expected exactly 1")
    if c.old == c.new:
        fail(f"{label}: the mutation changes nothing")
    root = make_mirror(c.name)
    target = root / "odin" / PKG.name / c.file
    if target.is_symlink() or target.resolve() == source.resolve() or os.path.samefile(target, source):
        fail(f"{label}: the mutation target is not a private copy")
    if target.read_bytes() != original:
        fail(f"{label}: the mirror differs from the checkout before the mutation")
    clean.build()
    if c.test not in baselines:
        status, out = clean.run(c.test, f"{c.name}-baseline")
        expect_pass(status, out, f"{label} baseline")
        baselines.add(c.test)
    try:
        target.write_bytes(text.replace(c.old, c.new).encode())
        if target.read_bytes() == original:
            fail(f"{label}: the mutation was not applied")
        binary = WORK / f"bin-{c.name}-mutated"
        build_tests(root, binary, f"{c.name}-mutated")
        status, out = native(binary, c.test, f"{c.name}-mutated")
    finally:
        target.write_bytes(original)
    if target.read_bytes() != source.read_bytes() or sha(target) != sha(source):
        fail(f"{label}: the mirror was not restored byte for byte")
    judge(c, status, out)
    status, out = clean.run(c.test, f"{c.name}-restored")
    expect_pass(status, out, f"{label} after restoration")
    print(f"+ {label} detected by {c.test}", flush=True)


def mutations():
    before = tree_digest(PKG)
    problems = []
    baselines = set()
    clean = CleanControl()
    try:
        for c in CONTROLS:
            try:
                run_control(c, clean, baselines)
            except Failure as exc:
                problems.append(f"{c.name}: {exc}")
    finally:
        shutil.rmtree(WORK / "mirror", ignore_errors=True)
    if tree_digest(PKG) != before:
        fail("the package directory changed during the controls")
    if problems:
        fail("negative controls failed: " + "; ".join(problems))


# ---------------------------------------------------------------------------

STEPS = (tools, deps, proofs, model, vectors, replay, tests, consumer, mutations)


def main():
    shutil.rmtree(WORK, ignore_errors=True)
    (WORK / "tmp").mkdir(parents=True)
    LOG.write_text("")
    for var in ("TMPDIR", "TMP", "TEMP"):
        ENV[var] = str(WORK / "tmp")
    ENV["RAVEN_RUN_DIR"] = str(RUN)
    if sys.platform != "darwin":
        print("GATE FAILED: pdf_embed needs the macOS Metal device")
        raise SystemExit(1)
    checkout_before = tree_digest(PKG)
    failed = []
    for step in STEPS:
        try:
            step()
        except Failure as exc:
            failed.append(f"{step.__name__}: {exc}")
    if tree_digest(PKG) != checkout_before:
        failed.append("the package directory changed during the gate")
    if failed:
        print("pdf_embed gate FAILED:", flush=True)
        for item in failed:
            print(f"  {item}", flush=True)
        print(f"log {LOG}", flush=True)
        raise SystemExit(1)
    print(f"pdf_embed gate complete; log {LOG}", flush=True)


if __name__ == "__main__":
    main()
