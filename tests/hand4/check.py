#!/usr/bin/env python3
"""Run the offscreen Hand4 regressions and optional fault controls."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import check_modes
import fault_controls

SUITES = {
    "key_rules": ("key_rules", ("control_table", "quit_key_table")),
    "workspace_host": ("emaki_workspace_host", (
        "kana_shortcuts", "marked_digit_moves_focus", "marked_digit_refused", "marked_digit_in_rich_and_stream",
        "marked_known_chords", "marked_key_up_is_inert",
        "stale_return", "stale_return_refused", "quit_without_menu",
    )),
    "rich_editor": ("rich_editor", ("kana_shortcuts", "stale_return", "quit_without_menu", "marked_known_chords")),
    "composer/native": ("composer_native", ("kana_shortcuts", "stale_return", "quit_without_menu", "marked_known_chords")),
    "mac": ("main", (
        "kana_shortcuts", "stale_return", "restore_on_first_start", "restore_marked_copy", "restore_waits",
        "restore_pending_released", "quit_without_menu", "marked_known_chords",
    )),
    "terminal/app": ("main", ("kana_shortcuts", "stale_return_terminal", "quit_without_menu", "marked_known_chords")),
    "document_host/native": ("document_host_native", ("kana_shortcuts",)),
    "diagram_window": ("emaki_diagram_window", ("quit_without_menu",)),
    "file_window": ("file_window", ("quit_with_menu",)),
    "strip_controller/consumer": ("strip_controller_consumer", ("width_round_trip",)),
}

CONTROLS = {
    "plain-key": ("odin/key_rules/keys_darwin.odin", "return ime.command_key(event)",
                  'if event == nil {return ime.command_key(event)}\n'
                  '\tchars := intrinsics.objc_send(^NS.String, (^NS.Object)(event), "charactersIgnoringModifiers")\n'
                  '\tif chars == nil || chars->length() != 1 {return 0, false}\n'
                  '\treturn rune(chars->characterAtIndex(0)), true',
                  "workspace_host", "kana_shortcuts"),
    "digit-refused": ("odin/workspace_host/native.odin", "if !settle_mark(ws) {return false}\n\tif ws.cfg.title_for_digit",
                      "if composing(ws) {return false}\n\tif ws.cfg.title_for_digit",
                      "workspace_host", "marked_digit_moves_focus"),
    "control-replaces": ("odin/workspace_host/code_text.odin",
                         "if c := key_rules.control_text(m.text); code_composing(b) && c != .Text {",
                         "if c := key_rules.control_text(m.text); false {",
                         "workspace_host", "stale_return"),
    "clause-replaced": ("odin/workspace_host/code_ime/code_ime.odin",
                        "ed.engine_set_selection(b.engine, document.selection_cursor(uint(end)))",
                        "_ = end",
                        "workspace_host", "stale_return"),
    "offer-by-revision": ("odin/mac/recovery.odin",
                          "editor.engine_clean_baseline(&h.eng), true, h.allocator)",
                          "editor.engine_clean_baseline(&h.eng), false, h.allocator)",
                          "mac", "restore_on_first_start"),
    "camera-uncapped": ("odin/strip_controller/controller.odin", "if !first && snap.camera_x > cap {",
                        "if !first && snap.camera_x > cap && false {",
                        "strip_controller/consumer", "width_round_trip"),
}


def run_suite(out, package, mode, *, control=None):
    start = time.monotonic()
    prefix, names = SUITES[package]
    label = control or f'{package.replace("/", "-")}-{mode}'
    work = out / label
    work.mkdir()
    home = work / "home"
    tmp = work / "tmp"
    home.mkdir()
    tmp.mkdir()
    root = ROOT
    if control:
        rel, old, new, _, name = CONTROLS[control]
        root = work / "src"
        # Some test packages #load Markdown fixtures at compile time.
        shutil.copytree(ROOT / "odin", root / "odin", symlinks=True)
        (root / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
        path = root / rel
        source = path.read_text()
        if source.count(old) != 1:
            raise RuntimeError(f"{label}: expected exactly one control anchor in {rel}")
        path.write_text(source.replace(old, new, 1))
        names = (name,)
    flags = ["-vet", f"-collection:emaki={root / 'odin'}", f"-o:{mode}",
             "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
             "-define:ODIN_TEST_RANDOM_SEED=12345"]
    if package == "mac" and "marked_known_chords" in names:
        flags.append("-define:EMAKI_SMOKE=true")  # The chord fixture suppresses real clipboard access.
    env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home),
               TMPDIR=str(tmp), TMP=str(tmp), TEMP=str(tmp), RAVEN_RUN_DIR=str(work))
    path = root / "odin" / package
    binary = work / "test"
    if control:
        check_flags = [flag for flag in flags if not flag.startswith("-o:")]
        check = logged(["odin", "check", str(path), "-no-entry-point", *check_flags], work / "check.log")
        if check.returncode:
            return False
    build = logged(["odin", "build", str(path), "-build-mode:test", "-thread-count:1",
                    *flags, "-define:ODIN_TEST_THREADS=1", f"-out:{binary}"], work / "build.log")
    if build.returncode:
        return False
    log = work / "test.log"
    selected = ",".join(f"{prefix}.{name}" for name in names)
    run = logged([str(binary), f"-tests:{selected}"], log, env=env)
    if list(home.iterdir()):
        print(f"{label}: fixture touched its HOME {home}", flush=True)
        return False
    code, output = run.returncode, run.stdout
    completed = re.search(r"Finished (\d+) tests? in ", output)
    if control:
        valid = code == 1 and completed and completed[1] == "1" and f"- {prefix}.{names[0]}" in output
    else:
        valid = code == 0 and completed and int(completed[1]) == len(names)
    verdict = "detected" if valid and control else "passed" if valid else "failed"
    print(f"{label}: {verdict} in {time.monotonic() - start:.1f}s (exit {code}) {log}", flush=True)
    return bool(valid)


def logged(argv, log, *, env=None):
    try:
        result = check_jobs.run_limited(argv, units=check_jobs.command_units(argv),
                                        cwd=ROOT, env=env, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                        text=True, errors="replace", timeout=check_jobs.TIMEOUT)
    except subprocess.TimeoutExpired as error:
        log.write_bytes((error.output or b"") + b"\nexit 124 (timeout)\n")
        print(f"{log.parent.name}: {log.stem} timed out. {log}", flush=True)
        return subprocess.CompletedProcess(argv, 124, "")
    log.write_text(result.stdout + f"\nexit {result.returncode}\n")
    print(f"{log.parent.name}: {log.stem} exit {result.returncode} {log}", flush=True)
    return result


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    table = [(name, rule[0], rule[1]) for name, rule in CONTROLS.items()]
    controls = fault_controls.wanted("verify:hand4", table)
    return run_all(out, controls)


def run_all(out, controls):
    modes = check_modes.modes()
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        jobs = [pool.submit(run_suite, out, package, mode) for package in SUITES for mode in modes]
        passed = all([job.result() for job in jobs])
        if passed and controls:
            jobs = [pool.submit(run_suite, out, rule[3], modes[0], control=name)
                    for name, rule in CONTROLS.items()]
            passed = all([job.result() for job in jobs])
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
