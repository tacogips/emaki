"""Verify odin/document_pdf: boundaries, proof, model, native tests, public consumer and replay.

Run through `mise run verify:document-pdf`, which supplies RAVEN_RUN_DIR and the pinned tools by
wrapping `bin/raven builds run`. Every step runs in the foreground with a timeout. Complete
output goes to RAVEN_RUN_DIR/document-pdf.log. Binaries and temporary files live in
RAVEN_RUN_DIR/document-pdf and every executable gets a private TMPDIR there. A missing tool, an
unexpected status, a timeout, a missing or extra native test or an incomplete result fails the
gate. All steps run, then the gate fails on the first problem it meets, naming the log.

Steps
  1. boundaries  declared test inventory, direct imports of production, tests and consumers,
                 the compiler closure through the package-design helper, no new imports between
                 pdf_embed and document_host/native and no native or PDF import in headless owners
  2. proof       Lean proofs/Verified.lean without escape hatches and every required theorem
  3. model       quint check, directed witnesses and the safe invariant of host.qnt
  4. native      odin test of odin/document_pdf, odin/document_host/native and odin/pdf_embed
                 in debug, plus -o:speed in the release check, with bad-memory failure and tracked memory
  5. consumer    the public non-test consumer, built and run in every selected mode
  6. replay      tests/document_pdf/replay/check.py: ITF replay through the production Panel,
                 tamper controls and compiled production mutations

This gate covers a read-only native panel receiving Markdown snapshots. Live editor history,
window presentation and interactive parity stay open, as does an allocation fault sweep of
the panel (see design.md).
"""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part
import raven_home
import check_modes  # noqa: E402
import lean_tools  # noqa: E402

PKG = Path("odin/document_pdf")
CONSUMER = Path("tests/document_pdf/consumer")
SUPPORT = Path("tests/document_pdf/support")
REPLAY_SCRIPT = Path("tests/document_pdf/replay/check.py")
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
RAVEN = raven_home.raven()
MODEL = PKG / "host.qnt"
LEAN = PKG / "proofs/Verified.lean"
COLL = "-collection:emaki=odin"
CHECKS = ("-vet", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
          "-define:ODIN_TEST_THREADS=1")
MODES = check_modes.select(("checked", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
SEED = 20261222
TIMEOUT = 3600

EXPECTED_TESTS = {
    "geometry_test.odin": (
        "geometry_translation_commutes_with_intersection_vectors",
        "geometry_admission_edges_and_inverse_points",
        "geometry_generation_never_wraps_and_excludes_receipts",
    ),
    "panel_test.odin": (
        "panel_draws_real_pdf_beside_text_at_1x_and_2x",
        "panel_origin_and_pane_clip_place_the_pdf_and_guard_its_edges",
        "panel_edit_delete_undo_and_changed_bytes_replace_pixels",
        "panel_invalid_resources_fall_back_and_recover",
        "panel_refuses_stale_frames_and_input_after_invalidation",
        "panel_pointer_selection_carries_identity_and_text_handoff",
        "panel_hide_show_release_and_close_retire_resources",
        "panel_book_navigation_wheel_and_bounded_readiness",
        "panel_upload_failure_falls_back_then_recovers_without_leaks",
        "panel_scale_resize_and_pan_invalidate_and_redraw_pixels",
    ),
    "rig_test.odin": (),
}
EXPECTED_TOTAL = sum(len(v) for v in EXPECTED_TESTS.values())

REQUIRED_THEOREMS = (
    "mem_inter", "mem_shift", "shift_inter", "admit_inverse", "admit_in_pane", "shared_edge_exclusive",
    "advance_exhausted", "advance_strict", "advance_ne", "advance_excludes_prior", "release_excludes",
    "released_receipt_never_valid",
)
DIRECTED = ("delayedCompletionTest", "hideShowAndGestureTest", "editDeleteUndoTest", "releaseTest",
            "inputBeforeDocumentTest")

PROD_STD = ("base:runtime", "core:math", "core:strings")
PROD_SIBLINGS = ("../document_host", "../document_host/native", "../element_host", "../page", "../pdf_cache",
                 "../pdf_embed", "../pdf_reader", "../rich", "../../vendor/gekko/gpu", "../../vendor/gekko/text")
TEST_STD = ("core:fmt", "core:mem", "core:os", "core:strings", "core:testing", "core:time",
            "core:sys/darwin/Foundation", "base:runtime")
TEST_SIBLINGS = PROD_SIBLINGS + ("../pdf_source", "../../vendor/gekko/gputest", "../../vendor/gekko/paths",
                                 "../../vendor/gekko/gputest/frame")
CONSUMER_IMPORTS = ("emaki:document_host", "emaki:document_pdf", "emaki:page", "../support")
SUPPORT_IMPORTS = ("emaki:document_host/native", "emaki:document_pdf", "emaki:element_host", "emaki:pdf_cache",
                   "emaki:pdf_reader", "emaki:pdf_source", "../../../vendor/gekko/gpu",
                   "../../../vendor/gekko/gputest", "../../../vendor/gekko/paths", "../../../vendor/gekko/text",
                   "../../../vendor/gekko/gputest/frame")
CONSUMER_CALLS = ("replace", "pointer", "wheel", "set_visible", "close", "has_frame", "displayed_slot", "generation",
                  "set_tool")
SUPPORT_CALLS = ("open", "configure", "draw", "submit", "committed", "settle", "discard", "poll", "close")
IMPORT = re.compile(r'^\s*import\s+(?:[A-Za-z_]\w*\s+)?"([^"]+)"', re.M)
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
CRASH = re.compile(r"\[FATAL\]|Caught signal|panic|Segmentation|Assertion failed|Illegal instruction", re.I)
FORBIDDEN_DIRS = ("vendor/gekko/gputest", "vendor/raven", "odin/pdf_bridge", "odin/rich_editor")
REQUIRED_DIRS = ("odin/document_host", "odin/document_host/native", "odin/document_view", "odin/element_host",
                 "odin/pdf_embed", "odin/pdf_reader", "odin/page", "odin/pdf_cache")

RUN_ENV = os.environ.get("RAVEN_RUN_DIR")
if not RUN_ENV:
    print("GATE FAILED: RAVEN_RUN_DIR is not set; run through mise run verify:document-pdf")
    raise SystemExit(1)
RUN = Path(RUN_ENV).resolve()
WORK = RUN / "document-pdf"
LOG = RUN / "document-pdf.log"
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


def run(*args, expect=0, label=None, timeout=TIMEOUT, env=None):
    argv = [str(a) for a in args]
    name = label or Path(argv[0]).name
    log_write("$ " + " ".join(argv) + "\n")
    merged = dict(ENV)
    merged.update(env or {})
    try:
        proc = subprocess.run(argv, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout,
                              env=merged)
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


def which(tool):
    return shutil.which(tool, path=ENV.get("PATH"))


def capture(*args):
    try:
        proc = subprocess.run([str(a) for a in args], text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env=ENV, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return proc.stdout.strip() if proc.returncode == 0 else ""


def tools():
    try:
        lean = ENV.get("RAVEN_TOOL_LEAN") or lean_tools.from_mise(Path.cwd(), ENV, 120)
        lean_tools.pin(ENV, lean)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        fail(f"cannot pin Lean: {error}")
    for tool in ("odin", "quint"):
        if which(tool) is None:
            found = capture("mise", "which", tool)
            if found and Path(found).is_file():
                ENV["PATH"] = str(Path(found).parent) + os.pathsep + ENV.get("PATH", "")
        if which(tool) is None:
            fail(f"pinned tool {tool} is missing; run through mise")
    need(RAVEN)


def no_vet_warning(out, name):
    if re.search(r"\bWarning:", out):
        fail(f"vet warning in {name}")


# ---------------------------------------------------------------------------
# Boundaries

def declared(directory):
    found = {}
    for path in sorted(Path(directory).glob("*_test.odin")):
        text = path.read_text()
        names = tuple(re.findall(r"@\(test\)\s*\n(\w+) :: proc\(t: \^testing\.T\)", text))
        if len(names) != text.count("@(test)"):
            fail(f"{path} has a test attribute that is not followed by a standard test procedure")
        if re.search(r"testing\.skip|@\(disabled|ODIN_TEST_SKIP", text):
            fail(f"{path} skips or disables tests")
        found[path.name] = names
    return found


def inventory():
    found = declared(PKG)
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
    total = sum(len(v) for v in found.values())
    if total != EXPECTED_TOTAL:
        problems.append(f"{total} native tests are declared, expected exactly {EXPECTED_TOTAL}")
    if problems:
        fail("native test inventory differs: " + "; ".join(problems))
    print(f"+ inventory {total} native tests in {len(found)} files", flush=True)


def audit_imports(files, label, std, siblings):
    for f in files:
        for path in IMPORT.findall(f.read_text()):
            if path.startswith(("core:", "base:")):
                if std is not None and path not in std:
                    fail(f"{label} {f} imports {path}, which is not in the allowed set")
            elif path not in siblings:
                fail(f"{label} {f} imports {path}, which is outside the allowed packages")
            if re.search(r"metal|window|vendor:", path, re.I) and path not in siblings:
                fail(f"{label} {f} reaches a native backend directly: {path}")


def audit_isolation():
    """Headless owners stay free of native and PDF embed imports. The two hook owners do not
    import each other."""
    def imports(directory, deep=False):
        files = Path(directory).rglob("*.odin") if deep else Path(directory).glob("*.odin")
        for f in files:
            if f.name.endswith("_test.odin"):
                continue
            for path in IMPORT.findall(f.read_text()):
                yield f, path
    for directory in ("odin/document_view", "odin/element_host", "odin/page", "odin/pdf_reader"):
        for f, path in imports(directory):
            if re.search(r"document_pdf|document_host/native|pdf_embed", path):
                fail(f"headless owner {f} imports {path}")
    for f, path in imports("odin/document_host"):
        if re.search(r"document_pdf|pdf_embed|/native$", path):
            fail(f"the headless Host {f} imports {path}")
    for f, path in imports("odin/document_host/native"):
        if re.search(r"document_pdf|pdf_embed", path):
            fail(f"native Surface {f} imports {path}")
    for f, path in imports("odin/pdf_embed"):
        if re.search(r"document_pdf|document_host", path):
            fail(f"pdf_embed {f} imports {path}")


def boundaries():
    inventory()
    for p in (MODEL, LEAN, REPLAY_SCRIPT, CONSUMER / "main.odin", SUPPORT / "support.odin", PKG / "design.md"):
        need(p)
    production = [f for f in sorted(PKG.glob("*.odin")) if not f.name.endswith("_test.odin")]
    if not production:
        fail("no production sources")
    audit_imports(production, "production", PROD_STD, PROD_SIBLINGS)
    audit_imports(sorted(PKG.glob("*_test.odin")), "test", TEST_STD, TEST_SIBLINGS)
    audit_imports(sorted(CONSUMER.glob("*.odin")), "consumer", None, CONSUMER_IMPORTS)
    audit_imports(sorted(SUPPORT.glob("*.odin")), "support", None, SUPPORT_IMPORTS)
    if any("_test" in f.name or "main" in f.name for f in production):
        fail("production sources include a test or an app entry")
    prod_text = "\n".join(f.read_text() for f in production)
    for banned in ("package main", "@(test)", "gputest", "window.", "metalview"):
        if banned in prod_text:
            fail(f"production sources mention {banned}")
    consumer_text = "\n".join(f.read_text() for f in CONSUMER.glob("*.odin"))
    support_text = "\n".join(f.read_text() for f in SUPPORT.glob("*.odin"))
    for call in CONSUMER_CALLS:
        if not re.search(rf"\bdp\.{call}\b", consumer_text):
            fail(f"the consumer never calls dp.{call}")
    for call in SUPPORT_CALLS:
        if not re.search(rf"\bdp\.{call}\b", support_text):
            fail(f"the consumer support never calls dp.{call}")
    audit_isolation()
    common = ["--collection", "emaki=odin", "--forbid-tests-under", "odin"]
    prod = list(common)
    for d in FORBIDDEN_DIRS:
        prod += ["--forbid", d]
    for d in REQUIRED_DIRS:
        prod += ["--require", d]
    _, out = run(sys.executable, "-B", DEPS, PKG, *prod, label="deps package")
    if not out.strip() or str(PKG) not in out:
        fail("deps package printed no closure")
    # The offscreen support package legitimately reaches vendor/gekko/gputest, so the consumer
    # closure forbids only the dependencies that no test may reach.
    cons = list(common)
    for d in FORBIDDEN_DIRS:
        if d != "vendor/gekko/gputest":
            cons += ["--forbid", d]
    for d in ("odin/document_pdf", "odin/document_host/native", "odin/document_view", "odin/element_host",
              "odin/pdf_embed"):
        cons += ["--require", d]
    _, out = run(sys.executable, "-B", DEPS, CONSUMER, *cons, label="deps consumer")
    if not out.strip() or str(PKG) not in out:
        fail("deps consumer printed no closure")


# ---------------------------------------------------------------------------
# Proofs and model

def proofs():
    src = LEAN.read_text()
    code = re.sub(r"/-.*?-/", "", src, flags=re.S)
    if re.search(r"\b(sorry|admit|axiom|native_decide)\b", code):
        fail("proof contains a forbidden escape hatch")
    for name in REQUIRED_THEOREMS:
        if not re.search(rf"^theorem {re.escape(name)}\b", src, re.M):
            fail(f"theorem {name} is missing from Verified.lean")
    formal_part.proved(LEAN)


def model():
    run(RAVEN, "quint", "check", MODEL, label="quint check")
    run("quint", "test", MODEL, "--backend", "rust", "--match", "Test$", f"--seed={SEED}", label="quint directed")
    run("quint", "run", MODEL, "--invariant=safe", "--max-steps=20", "--max-samples=200", f"--seed={SEED}",
        label="quint safe")


# ---------------------------------------------------------------------------
# Native tests and consumer

def private_tmp(name):
    path = WORK / "tmp" / name
    shutil.rmtree(path, ignore_errors=True)
    path.mkdir(parents=True)
    return {"TMPDIR": str(path), "TMP": str(path), "TEMP": str(path), "MTL_DEBUG_LAYER": "1"}


def passed(out, count):
    ok = r"The test was successful\." if count == 1 else r"All tests were successful\."
    return (re.search(rf"Finished {count} tests? in [^\n]*{ok}", out) is not None
            and "[ERROR]" not in out and not CRASH.search(out))


def count_tests(directory):
    return sum(f.read_text().count("@(test)") for f in Path(directory).glob("*_test.odin"))


def tests():
    # The native hook test runs alone: the whole native suite needs the draw traces that
    # verify:document-host generates, and that gate runs all of it.
    hook = "document_host_native.published_panel_frame_origin_clip_and_target_reach_the_provider"
    if hook.split(".")[1] not in (Path("odin/document_host/native/frame_test.odin")).read_text():
        fail("the native hook test is missing")
    for directory, label, names in ((PKG, "document_pdf", None), (Path("odin/document_host/native"), "document_host_native", hook),
                                    (Path("odin/pdf_embed"), "pdf_embed", None)):
        want = count_tests(directory) if names is None else 1
        if label == "document_pdf" and want != EXPECTED_TOTAL:
            fail(f"{want} tests declared in document_pdf, expected {EXPECTED_TOTAL}")
        if want == 0:
            fail(f"{directory} declares no tests")
        for name, flags in MODES:
            extra = (f"-define:ODIN_TEST_NAMES={names}",) if names else ()
            status, out = run("odin", "test", directory, COLL, *CHECKS, *flags, *extra,
                              f"-out:{WORK / f'tests-{label}-{name}'}", expect=None, label=f"odin test {label} {name}",
                              env=private_tmp(f"{label}-{name}"))
            no_vet_warning(out, f"odin test {label} {name}")
            if status != 0 or not passed(out, want):
                print(out[-4000:])
                fail(f"{label} {name}: expected exactly {want} passing native tests")


def consumer():
    for name, flags in MODES:
        exe = WORK / f"consumer-{name}"
        _, out = run("odin", "build", CONSUMER, COLL, "-vet", *flags, f"-out:{exe}", label=f"consumer build {name}")
        no_vet_warning(out, f"consumer build {name}")
        _, out = run(exe, label=f"consumer run {name}", env=private_tmp(f"consumer-{name}"))
        if "document_pdf consumer: ok" not in out or "FAILED" in out:
            fail(f"consumer {name} did not report a clean run")
        for scale in (1, 2):
            if f"document_pdf consumer: scale={scale} ok" not in out:
                fail(f"consumer {name} did not finish scale {scale}")


def replay():
    status, out = run(sys.executable, "-B", REPLAY_SCRIPT, label="replay", timeout=7200)
    if "document_pdf replay check complete" not in out:
        fail("the replay check did not complete")
    for mode, _ in MODES:
        for name in DIRECTED:
            if f"+ {mode} replay {name} -> 0" not in out:
                fail(f"{mode} replay of {name} did not run")
        if f"+ {mode} replay all -> 0" not in out:
            fail(f"{mode} replay of all traces did not run")
    for name in ("gen", "capture", "shown", "stale", "closed"):
        if len(re.findall(rf"^\+ control {name} -> 1$", out, re.M)) != 2:
            fail(f"replay tamper control {name} did not fail twice with exit 1")
    if check_modes.controls():
        for name in ("freshness", "origin", "release"):
            if f"+ mutation {name} detected" not in out:
                fail(f"the compiled mutation {name} was not detected")
    else:
        notice = ("verify:document-pdf: 3 fault controls left out; run them with "
                  f"{check_modes.CONTROLS_ENV}=1 mise run verify:document-pdf")
        if notice not in out.splitlines() or re.search(r"^\+ mutation", out, re.M):
            fail("the replay check did not report the compiled mutations as skipped")


def main():
    if sys.platform != "darwin":
        print("GATE FAILED: the mounted panel needs macOS")
        raise SystemExit(1)
    shutil.rmtree(WORK, ignore_errors=True)
    WORK.mkdir(parents=True)
    LOG.write_text("")
    try:
        tools()
        boundaries()
        proofs()
        model()
        tests()
        consumer()
        replay()
    except Failure:
        raise SystemExit(1)
    print(f"document_pdf gate complete; log {LOG}", flush=True)


if __name__ == "__main__":
    main()
