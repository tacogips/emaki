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
    "context": re.compile(r"\b(discardMarkedText|invalidateCharacterCoordinates|currentInputContext)\b"),
}
# (rule, file, token) -> (count, why it stays)
WORKSPACE_CLASS = "odin/workspace_host/text_selectors.odin"
ALLOWED = {
    ("replace", WORKSPACE_CLASS, "method_setImplementation"):
        (1, "pointer methods, keyDown: and acceptsFirstResponder of the strip's own class; no text method"),
    ("replace", "odin/workspace_host/consumer/navigation_probe.odin", "method_setImplementation"):
        (1, "test consumer that observes pointer navigation"),
    ("convert", "odin/composer/journey/layout.odin", "convertRectFromScreen"):
        (1, "journey measures where the candidate rectangle landed"),
    ("convert", "odin/composer/journey/rich.odin", "convertPointToScreen"):
        (1, "journey asks for the character under a screen point"),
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
        if not any(p.startswith(rel) for p in scan(root)[0]):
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
    "odin/composer/native": ("composer_native", (
        "routed_late_text_after_blur", "routed_discard_reentry", "routed_composition",
        "routed_detach_in_callback", "routed_equivalents", "routed_key_repeat", "routed_candidate_rect")),
    "odin/terminal/app": ("main", (
        "routed_late_text_after_blur", "routed_discard_reentry", "routed_composition",
        "routed_detach_in_callback", "routed_command_closes", "routed_discard_on_close",
        "routed_equivalents", "routed_key_repeat", "routed_actions", "routed_conversion_failure")),
    "odin/document_host/native": ("document_host_native", (
        "document_client_adapter_rejects_edits_and_reads_host_state", "routed_detach_in_callback",
        "client_detach_after_query", "routed_command_closes", "routed_actions", "client_source_switch")),
    "odin/rich_editor": ("rich_editor", (
        "routed_late_text_after_blur", "routed_discard_reentry", "routed_detach_in_callback")),
    "odin/mac": ("main", ("routed_late_text_after_blur", "routed_discard_reentry")),
}
# label: (file, old, new, package, failing test, text its failure must contain)
MUTANTS = {
    "no-discard": (
        "odin/terminal/app/host.odin", "ime.discard_marked_text(rawptr(h.native.view))", "_ = ime.NOT_FOUND",
        "odin/terminal/app", "routed_discard_reentry", "called once"),
    "discard-before-cancel": (
        "odin/composer/native/adapter.odin",
        " composer.controller_cancel_preedit(a.controller)\n composer.controller_set_focus(a.controller, false)\n if !marked {return}",
        " if marked {ime.discard_marked_text(rawptr(a.native.view))}\n composer.controller_cancel_preedit(a.controller)\n composer.controller_set_focus(a.controller, false)\n if true {return}",
        "odin/composer/native", "routed_discard_reentry", "遅"),
    "detach-forgotten": (
        "odin/document_host/native/client.odin", "\tif c.pending {\n\t\tclient_detach(c)", "\tif c.pending && c.view == nil {\n\t\tclient_detach(c)",
        "odin/document_host/native", "routed_detach_in_callback", "still bound"),
    "query-detach-forgotten": (
        "odin/document_host/native/client.odin", "if c.pending && !client_detach(c) {", "if c.pending {",
        "odin/document_host/native", "document_client_adapter_rejects_edits_and_reads_host_state", "View_Bound"),
    "close-discard-lost": (
        "odin/terminal/app/hooks.odin",
        "h.discard_pending = h.view.proj.composing // view_proj_cancel clears `composing`\n\t\ttv.view_proj_cancel(&h.view)",
        "tv.view_proj_cancel(&h.view)\n\t\th.discard_pending = h.view.proj.composing",
        "odin/terminal/app", "routed_discard_on_close", "called once"),
    "late-text-vim-off": (
        "odin/mac/native.odin", "return h.active // an inactive window", "return true // an inactive window",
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
    if code or f"Finished {len(names)} tests in" not in text or "successful" not in text:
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


def main():
    enabled = fault_controls.wanted("verify:gekko-text-input", [(label, *row[:2]) for label, row in MUTANTS.items()])
    problems, files, matches = scan(ROOT)
    if problems:
        fail("\n".join(problems))
    print(f"scan: {files} files, {matches} matches, {len(ALLOWED)} exceptions, no other")
    out = Path(tempfile.mkdtemp(prefix="gekko-text-input.", dir=raven_home.output_dir()))
    print("evidence", out, flush=True)
    controls = planted(out)
    with concurrent.futures.ThreadPoolExecutor(check_jobs.workers()) as pool:
        jobs = [pool.submit(clean, out, p, m) for p in TESTS for m in check_modes.modes()]
        if enabled:
            jobs += [pool.submit(mutant, out, label) for label in MUTANTS]
        errors = []
        for job in concurrent.futures.as_completed(jobs):
            try:
                print(job.result(), flush=True)
            except (SystemExit, subprocess.TimeoutExpired) as error:
                errors.append(str(error))
    if errors:
        fail("\n".join(errors))
    print(f"verify:gekko-text-input passed: {controls} planted and {len(MUTANTS)} source controls")


if __name__ == "__main__":
    main()
