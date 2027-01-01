#!/usr/bin/env python3
"""Keep the text client in Gekko (run: mise run verify:gekko-text-input).

1. Scan production Odin for a private text client or method replacement: swapped
   implementations, NSTextInputClient registrations, screen conversion, input context calls
   and private selector tables. ALLOWED names every match that stays, with its count and
   why; an unknown match, a wrong count and an unused entry all fail. Planted violations in
   private copies must each be reported.
2. Run the routed tests of every adopting package in every selected mode.
3. Mutation controls: each edits one line of a private copy, must build, and must fail one
   named test with the listed text.

Builds run at most two at a time, fewer when MISE_JOBS says so, each with its own binary under gekko-text-input.*. in the Raven output directory
No checkout file is edited.
"""
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "vendor/gekko/tests/command_keys"))
from check_key_reads import audit

CLIENT_SELECTORS = (
    "insertText:replacementRange:", "setMarkedText:selectedRange:replacementRange:", "unmarkText",
    "doCommandBySelector:", "selectedRange", "markedRange", "hasMarkedText",
    "attributedSubstringForProposedRange:actualRange:", "validAttributesForMarkedText",
    "firstRectForCharacterRange:actualRange:", "characterIndexForPoint:",
)
EDIT_SELECTORS = (
    "moveLeft:", "moveRight:", "moveUp:", "moveDown:", "moveBackward:", "moveForward:",
    "deleteBackward:", "deleteForward:", "insertNewline:", "insertTab:", "cancelOperation:",
    "selectAll:", "copy:", "cut:", "paste:", "undo:", "redo:",
)
RULES = {
    "replace": re.compile(r"\b(method_setImplementation|class_replaceMethod|method_exchangeImplementations)\b"),
    "client": re.compile(
        r'(NSTextInputClient)|(?:class_addMethod|sel_registerName|objc_name\s*=)[^\n]*?"('
        + "|".join(map(re.escape, CLIENT_SELECTORS)) + r')"'),
    "convert": re.compile(r"\b(convert(?:Rect|Point)(?:To|From)Screen)\b"),
    "follow": re.compile(r"\b(invalidate_coordinates)\b"),
    "activation": re.compile(r"\b(activateIgnoringOtherApps|setActivationPolicy|activation_step)\b"),
    "context": re.compile(r"\b(discardMarkedText|discard_marked_text|invalidateCharacterCoordinates|currentInputContext)\b"),
}
# (rule, file, token) -> (count, why it stays)
WORKSPACE_CLASS = "odin/workspace_host/text_selectors.odin"
ALLOWED = {
    ("activation", "odin/file_window/host_darwin.odin", "setActivationPolicy"):
        (1, "hidden file windows require the Prohibited policy"),
    ("follow", "odin/caret_follow/caret_follow_darwin.odin", "invalidate_coordinates"):
        (1, "only the committed caret coordinator tells Gekko about changed anchors"),
    ("replace", WORKSPACE_CLASS, "method_setImplementation"):
        (1, "pointer methods, keyDown: and acceptsFirstResponder of the strip's own class; no text method"),
    ("replace", "odin/workspace_host/consumer/navigation_probe.odin", "method_setImplementation"):
        (1, "test consumer that observes pointer navigation"),
    ("convert", "odin/composer/journey/layout.odin", "convertRectFromScreen"):
        (1, "journey measures where the candidate rectangle landed"),
    ("context", "odin/composer/journey/rich.odin", "discardMarkedText"):
        (1, "the offscreen Composer journey counts host ends and returns late input"),
    ("convert", "odin/composer/journey/rich.odin", "convertPointToScreen"):
        (1, "journey asks for the character under a screen point"),
    ("context", "odin/file_window/mark_darwin.odin", "discardMarkedText"):
        (1, "the file view is an NSTextView without a Gekko session"),
    ("context", "odin/modal_focus/focus_darwin.odin", "currentInputContext"):
        (1, "reads, after a question, whether the document's own input context is current again; changes nothing"),
    ("selectors", "odin/file_window/host_darwin.odin", "copy: cut: paste: selectAll:"):
        (1, "responder actions of a read-only file view, not a text client"),
}
# The workspace class replaces exactly these methods and adds one.
REPLACED = {
    "mouseDown:", "mouseDragged:", "mouseUp:", "mouseMoved:", "rightMouseDown:", "rightMouseDragged:",
    "rightMouseUp:", "otherMouseDown:", "otherMouseDragged:", "otherMouseUp:", "magnifyWithEvent:",
    "keyDown:", "acceptsFirstResponder",
}
ADDED = {"performKeyEquivalent:"}
# label: (file, appended text)
PLANTED = {
    "plain-key-read": ("odin/planted/plain.odin", 'package planted\nREAD :: "charactersIgnoringModifiers"\n'),
    "private-discard": ("odin/mac/native.odin", "\nextra_discard :: proc(view: rawptr) {ime.discard_marked_text(view)}\n"),
    "private-activation": ("odin/workspace_host/schedule.odin", "\nactivate :: proc(app: ^AK.Application) {app->activateIgnoringOtherApps(true)}\n"),
    "outside-follow": ("odin/mac/host.odin", "\nextra_invalidation :: proc(view: rawptr) {ime.invalidate_coordinates(view)}\n"),
    "swapped-method": ("odin/mac/native.odin", "\nswap :: proc(m: rawptr) {ObjC.method_setImplementation(m, nil)}\n"),
    "replaced-method": ("odin/planted/planted.odin", "package planted\nreplace :: proc() {class_replaceMethod(nil, nil, nil, nil)}\n"),
    "private-client": ("odin/document_host/native/client.odin", '\nPROTOCOL :: "NSTextInputClient"\n'),
    "private-conversion": ("odin/terminal/app/hooks.odin", '\nSCREEN :: "convertRectToScreen:"\n'),
}


def fail(message):
    raise SystemExit(f"verify:gekko-text-input: {message}")


def production(root):
    for folder, dirs, files in os.walk(root / "odin"):  # does not follow odin/gekko
        for name in sorted(files):
            if name.endswith(".odin") and not name.endswith("_test.odin"):
                path = Path(folder) / name
                text = re.sub(r"/\*.*?\*/", "", path.read_text(encoding="utf-8"), flags=re.S)
                yield path.relative_to(root).as_posix(), re.sub(r"(?m)//.*$", "", text)


def scan(root, allowed=ALLOWED):
    """Return the problems, the number of files and the number of matches."""
    found, files, replaced = {}, 0, None
    for rel, text in production(root):
        files += 1
        for rule, pattern in RULES.items():
            for m in pattern.finditer(text):
                key = (rule, rel, next(g for g in m.groups() if g))
                found[key] = found.get(key, 0) + 1
        names = sorted(s for s in EDIT_SELECTORS if f'"{s}"' in text)
        if len(names) >= 3:
            found[("selectors", rel, " ".join(names))] = 1
        if rel == WORKSPACE_CLASS:
            replaced = set(re.findall(r'replace\(cls,"([^"]+)"', text))
            for group in re.findall(r"\[11\]cstring\{(.*?)\}", text, re.S):
                replaced |= set(re.findall(r'"([^"]+)"', group))
            added = set(re.findall(r'class_addMethod\(cls,ObjC\.sel_registerName\("([^"]+)"\)', text))
    problems = []
    for subtree in ("odin", "examples"):
        _, reads = audit(root / subtree)
        problems.extend(f"{subtree}/{site}: plain key read needs a reason" for site in reads)
    for key, count in sorted(found.items()):
        want = allowed.get(key, (0, ""))[0]
        if count != want:
            problems.append(f"{key[1]}: {key[0]} {key[2]!r} occurs {count} times, {want} allowed")
    problems += [f"{key[1]}: unused exception {key[0]} {key[2]!r}" for key in sorted(allowed.keys() - found.keys())]
    if replaced != REPLACED or replaced is not None and added != ADDED:
        problems.append(f"{WORKSPACE_CLASS}: replaced or added methods differ from the reviewed list")
    if not files:
        problems.append("no production sources found")
    return problems, files, sum(found.values())


def private_copy(out, label):
    root = out / "copy" / label
    shutil.copytree(ROOT / "odin", root / "odin", symlinks=True, ignore=shutil.ignore_patterns("*.md"))
    (root / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    return root


def edit(path, old, new):
    text = path.read_text(encoding="utf-8")
    if text.count(old) != 1:
        fail(f"edit anchor {old!r} occurs {text.count(old)} times in {path}")
    path.write_text(text.replace(old, new), encoding="utf-8")


def planted(out):
    controls = dict(PLANTED)
    controls["extra-replacement"] = (WORKSPACE_CLASS, None)
    for label, (rel, text) in controls.items():
        root = private_copy(out, f"planted-{label}")
        if text is None:
            edit(root / rel, '"magnifyWithEvent:"}', '"magnifyWithEvent:","unmarkText"}')
        else:
            (root / rel).parent.mkdir(parents=True, exist_ok=True)
            with (root / rel).open("a", encoding="utf-8") as stream:
                stream.write(text)
        if not any(p.startswith(rel + ":") for p in scan(root)[0]):
            fail(f"planted {label}: the scan accepted it")
        print(f"control planted-{label}: rejected")
    stale = dict(ALLOWED)
    stale[("convert", "odin/mac/geometry.odin", "convertRectToScreen")] = (1, "stale")
    if not any("unused exception" in p for p in scan(ROOT, stale)[0]):
        fail("planted stale-exception: the scan accepted it")
    print("control planted-stale-exception: rejected")
    return len(controls) + 1


# package: (test package name, tests)
TESTS = {
    "odin/caret_follow": ("emaki_caret_follow", (
        "step_table", "clamp_grid", "native_counts", "native_callback", "native_move")),
    "odin/caret_follow/replay": ("main", ("replay_reports_a_wrong_count",)),
    "odin/workspace_host": ("emaki_workspace_host", ("follow_keeps_service", "activation_once")),
    "odin/workspace_host/code_ime": ("emaki_code_ime", ("equal_reconversion",)),
    "odin/composer": ("composer", ("marked_splice_matches_text", "marked_splice_allocation_failure_keeps_preview")),
    "odin/composer/native": ("composer_native", (
        "routed_late_text_after_blur", "routed_discard_reentry", "routed_composition",
        "routed_detach_in_callback", "routed_equivalents", "routed_key_repeat", "routed_candidate_rect", "follow_scroll_and_edge",
        "routed_host_ends", "routed_input_method_ends", "routed_marked_replacement",
        "routed_refusal_ends_once", "routed_refused_press", "routed_deferred_detach", "routed_equal_reconversion")),
    "odin/terminal/app": ("main", (
        "routed_late_text_after_blur", "routed_discard_reentry", "routed_composition",
        "routed_detach_in_callback", "routed_command_closes", "routed_discard_on_close",
        "routed_equivalents", "routed_key_repeat", "routed_actions", "routed_conversion_failure", "follow_scroll_and_edge",
        "routed_paste_while_composing")),
    "odin/document_host/native": ("document_host_native", (
        "document_client_adapter_rejects_edits_and_reads_host_state", "routed_detach_in_callback",
        "client_detach_after_query", "routed_command_closes", "routed_actions", "client_source_switch", "follow_lent_field")),
    "odin/rich_editor": ("rich_editor", (
        "routed_late_text_after_blur", "routed_discard_reentry", "routed_detach_in_callback", "follow_scroll_and_edge", "follow_keeps_timer",
        "routed_host_ends", "routed_hidden_clip", "routed_cross_line", "routed_equal_reconversion")),
    "odin/mac": ("main", ("routed_late_text_after_blur", "routed_discard_reentry", "follow_scroll_and_edge", "follow_window_move", "routed_host_ends", "routed_equal_reconversion")),
}
# label: (file, old, new, package, failing test, text its failure must contain)
MUTANTS = {
    "composer-press-cancels": (
        "odin/composer/native/routing.odin", " if !commit_mark(a) {return}", " _ = cancel_mark(a)",
        "odin/composer/native", "routed_host_ends", "Code click: draft"),
    "rich-key-loss-transfers": (
        "odin/rich_editor/window.odin", "!active && w != nil && !w.native_state.focus.key && h.panel.comp.active",
        "false", "odin/rich_editor", "routed_host_ends", "key loss keeps the mark"),
    "mac-refused-press-drops-mark": (
        "odin/mac/host.odin", "if e.kind == .Down && !vim_end_mark(h) {return}",
        "if e.kind == .Down && !vim_end_mark(h) {_, _ = msync.native_cancel(&h.sync); return}",
        "odin/mac", "routed_host_ends", "refused press keeps the mark"),
    "follow-every-frame": (
        "odin/caret_follow/follow.odin", "\t\tif f.valid && f.seen == at {return false}\n", "",
        "odin/caret_follow", "step_table", "only a new marked rectangle is told"),
    "follow-in-callback": (
        "odin/caret_follow/caret_follow_darwin.odin",
        "\tif s.busy > 0 || s.pins > 0 || s.delivering || s.in_key_down {return false}\n", "",
        "odin/caret_follow", "native_callback", "no notification inside delivery"),
    "follow-no-edge": (
        "odin/caret_follow/follow.odin", "if lo < hi {return lo, hi - lo, true}",
        "if lo < hi {return lo, hi - lo, true}\n\tif end <= p || a >= edge {return 0, 0, false}",
        "odin/rich_editor", "follow_scroll_and_edge", "hidden mark reports the pane edge"),
    "follow-no-call": (
        "odin/terminal/app/hooks.odin", "_ = cf.presented(&h.follow, rawptr(h.native.view))", "_ = h.follow.valid",
        "odin/terminal/app", "follow_scroll_and_edge", "terminal disposition invalidates the marked caret"),
    "follow-abandoned": (
        "odin/rich_editor/follow.odin", "if !committed || h == nil", "if h == nil",
        "odin/rich_editor", "follow_scroll_and_edge", "abandoned frame must not invalidate"),
    "follow-no-timer": (
        "odin/mac/follow.odin", "if h.follow.valid {_ = timer_start(h)}", "",
        "odin/mac", "follow_window_move", "a followed mark starts the service timer"),
    "composer-end-untold": (
        "odin/composer/native/adapter.odin", " ime.composition_ended(&a.session)\n", "",
        "odin/composer/native", "routed_host_ends", "called once"),
    "end-told-twice": (
        "odin/terminal/app/hooks.odin", "\t\ttv.view_proj_cancel(&h.view)\n",
        "\t\ttv.view_proj_cancel(&h.view)\n\t\time.composition_ended(&h.view.proj.sess)\n",
        "odin/terminal/app", "routed_discard_on_close", "called once"),
    "deferred-detach-forgets": (
        "odin/composer/native/embedded.odin",
        "embedded_snapshot :: proc(a: ^Adapter) -> (ime.View, bool) {\n if a == nil || a.controller == nil",
        "embedded_snapshot :: proc(a: ^Adapter) -> (ime.View, bool) {\n if a == nil || a.controller == nil || a.detach_pending",
        "odin/composer/native", "routed_deferred_detach", "deferred detach reports the mark once"),
    "splice-tail": (
        "odin/composer/controller.odin", "s.to = c.mark_to + (max(hi, end) - end)", "s.to = c.mark_to",
        "odin/composer/native", "routed_marked_replacement", "replacement past the preedit"),
    "refusal-untold": (
        "odin/composer/native/adapter.odin",
        " if outcome != .Applied && a.session.last == .None {a.session.last = .Rejected if outcome == .Refused else .Allocation}\n",
        " _ = a\n",
        "odin/composer/native", "routed_refusal_ends_once", "refusal ends the mark once"),
    "hidden-focus-lost": (
        "odin/rich_editor/layout.odin", "viewport.focused && (p.vp_valid || was_focused)", "viewport.focused && p.vp_valid",
        "odin/rich_editor", "routed_hidden_clip", "empty clip keeps focus and sends no discard"),
    "cross-answer-lost": (
        "odin/rich_editor/window.odin", "snapshot   = bridge_snapshot", "snapshot   = nil",
        "odin/rich_editor", "routed_cross_line", "cross-line selected range"),
    "detach-forgotten": (
        "odin/document_host/native/client.odin", "\tif c.pending {\n\t\tclient_detach(c)", "\tif c.pending && c.view == nil {\n\t\tclient_detach(c)",
        "odin/document_host/native", "routed_detach_in_callback", "still bound"),
    "query-detach-forgotten": (
        "odin/document_host/native/client.odin", "if c.pending && !client_detach(c) {", "if c.pending {",
        "odin/document_host/native", "document_client_adapter_rejects_edits_and_reads_host_state", "View_Bound"),
    "late-text-vim-off": (
        "odin/mac/native.odin", "return h.active || held", "return true",
        "odin/mac", "routed_late_text_after_blur", "遅"),
    "command-in-permit": (
        "odin/terminal/app/native.odin", "case .Query, .Command:\n\t\treturn true",
        "case .Query:\n\t\treturn true\n\tcase .Command:\n\t\treturn text_gate(h)",
        "odin/terminal/app", "routed_actions", "copy ran"),
    "open-bracket": (
        "odin/terminal/app/native.odin", "h.key_open, h.in_key = false, false", "h.key_open = false",
        "odin/terminal/app", "routed_key_repeat", "xxx"),
    "empty-actual": (
        "odin/composer/native/adapter.odin", "return screen, min(hi, lo + width), true", "_ = width\n return screen, lo, true",
        "odin/composer/native", "routed_candidate_rect", "actual range"),
}


def test(root, package, names, mode, out, label):
    prefix = TESTS[package][0]
    log = out / f"{label}.log"
    flags = ["-vet", f"-collection:emaki={root / 'odin'}", f"-o:{mode}",
             "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
             "-define:ODIN_TEST_RANDOM_SEED=12345"]
    code, output = check_jobs.test_binary(root / package, out / label, [f"{prefix}.{n}" for n in names], flags, cwd=ROOT,
                                          env=dict(os.environ, MTL_DEBUG_LAYER="1", MISE_JOBS="1"))
    log.write_text(output + f"\nexit {code}\n")
    return code, output, log


def clean(out, package, mode):
    names = TESTS[package][1]
    label = f"{package.replace('/', '-')}-{mode}"
    code, text, log = test(ROOT, package, names, mode, out, label)
    count = len(names)
    unit = "test" if count == 1 else "tests"
    if code or f"Finished {count} {unit} in" not in text or "successful" not in text:
        fail(f"{label}: exit {code}, expected {len(names)} passing tests, see {log}")
    return f"{label}: {len(names)} passed"


def mutant(out, label):
    rel, old, new, package, name, needle = MUTANTS[label]
    root = private_copy(out, f"mutant-{label}")
    edit(root / rel, old, new)
    code, text, log = test(root, package, (name,), "none", out, f"mutant-{label}")
    # A compile error or a crash is not detection: the named test itself must report it.
    reported = re.search(r"Finished 1 test in .*The test failed", text) and needle in text
    if code == 0 or not reported:
        fail(f"control {label}: {name} did not fail with {needle!r}, exit {code}, see {log}")
    return f"control {label}: rejected by {name}"


def fixture(out, mode, control=False):
    label = "control-workspace-stale-scroll" if control else f"candidates-follow-{mode}"
    root = ROOT
    if control:
        root = private_copy(out, label)
        package = root / "tests/candidates_follow"
        shutil.copytree(ROOT / "tests/candidates_follow", package)
        edit(root / "odin/workspace_host/follow.odin",
             "_ = cf.presented(&ws.follow, rawptr(app.native.view))",
             "if !ws.follow.valid {_ = cf.presented(&ws.follow, rawptr(app.native.view))}")
    log = out / f"{label}.log"
    binary = out / label
    options = dict(cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                   stderr=subprocess.STDOUT, text=True, errors="replace", timeout=check_jobs.TIMEOUT)
    command = ["odin", "build", root / "tests/candidates_follow", "-vet", "-thread-count:1",
               f"-collection:emaki={root / 'odin'}", f"-o:{mode}", f"-out:{binary}"]
    with log.open("w", encoding="utf-8") as stream:
        built = check_jobs.run_limited(command, **options)
        stream.write(built.stdout + f"\nbuild exit {built.returncode}\n")
        if built.returncode:
            fail(f"{label}: build exit {built.returncode}, see {log}")
        failures = []
        for scale in ("1",) if control else ("1", "2"):
            run = check_jobs.run_limited([binary, scale], **options)
            stream.write(run.stdout + f"\n{scale}x exit {run.returncode}\n")
            if control:
                if run.returncode != 1 or not re.search(
                        r"CANDIDATES_FOLLOW_FAIL scale=1 pane=0 stage=5 .*scroll frame invalidated once", run.stdout):
                    fail(f"{label}: the scroll assertion did not reject the control, exit {run.returncode}, see {log}")
            elif run.returncode or f"CANDIDATES_FOLLOW_OK {scale}" not in run.stdout:
                failures.append(f"{scale}x exit {run.returncode}")
        if failures:
            fail(f"{label}: {', '.join(failures)}, see {log}")
    return f"{label}: " + ("rejected by the scroll assertion" if control else "1x and 2x passed")


def main():
    controls_to_run = [(label, *row[:2]) for label, row in MUTANTS.items()]
    controls_to_run.append(("workspace-stale-scroll", "odin/workspace_host/follow.odin",
                            "_ = cf.presented(&ws.follow, rawptr(app.native.view))"))
    enabled = fault_controls.wanted("verify:gekko-text-input", controls_to_run)
    problems, files, matches = scan(ROOT)
    if problems:
        fail("\n".join(problems))
    print(f"scan: {files} files, {matches} matches, {len(ALLOWED)} exceptions, no other")
    out = Path(tempfile.mkdtemp(prefix="gekko-text-input.", dir=raven_home.output_dir()))
    print("evidence", out, flush=True)
    controls = planted(out)
    with concurrent.futures.ThreadPoolExecutor(check_jobs.workers()) as pool:
        jobs = [pool.submit(clean, out, p, m) for p in TESTS for m in check_modes.modes()]
        jobs += [pool.submit(fixture, out, mode) for mode in check_modes.modes()]
        if enabled:
            jobs += [pool.submit(mutant, out, label) for label in MUTANTS]
            jobs.append(pool.submit(fixture, out, "none", True))
        errors = []
        for job in concurrent.futures.as_completed(jobs):
            try:
                print(job.result(), flush=True)
            except (SystemExit, subprocess.TimeoutExpired) as error:
                errors.append(str(error))
    if errors:
        fail("\n".join(errors))
    source_controls = f"{len(controls_to_run)} source controls rejected" if enabled else "source controls omitted"
    print(f"verify:gekko-text-input passed: {controls} planted controls rejected, {source_controls}")


if __name__ == "__main__":
    main()
