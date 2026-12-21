"""Refuse to launch any native workspace probe unless all three entry points are inert.

Run this before workspace_startup.py, workspace_input.py and workspace_teardown.py.
It reads sources only. It starts no process and opens no window. Every rule has
a negative control: a mutated copy of the tree must be rejected.
"""
from pathlib import Path
import re
import sys

RUNNERS = ("tests/workspace_startup.py", "tests/workspace_input.py", "tests/workspace_teardown.py")
HELPER = "tests/workspace_silent.py"
NATIVE = "odin/workspace_host/native.odin"
INERT = "odin/workspace_host/inert.odin"
FIXTURES = {
    "odin/workspace_host/startup_fixture/main.odin": r"smoke\s*=\s*true",
    "odin/workspace_host/input_fixture/main.odin": r"smoke\s*=\s*true",
    "odin/workspace_host/consumer/main.odin": r"smoke\s*=\s*true,\s*tick\s*=\s*host\.teardown_tick",
}
MISE = "mise.toml"

# Activation helpers, desktop launches and anything that reaches a terminal.
BANNED = re.compile(
    r"foreground\.(?:build|run)|import foreground|macos_activation|Focus\.app|/usr/bin/open"
    r"|\[\s*[\"']open[\"']|osascript|Ghostty|Terminal\.app|[.]command[\"']|shell\s*=\s*True"
    r"|os\.system|subprocess\.Popen|webbrowser|pbcopy|pbpaste")
NATIVE_BANNED = re.compile(
    r"orderFront|makeKeyAndOrderFront|makeKeyWindow|activateIgnoringOtherApps|NSWorkspace|launchApplication"
    r"|\bactivate\s*=\s*true\b|\bnonactivating\s*=\s*true\b|\butility_panel\s*=\s*true\b|\bcapture_drawable\s*=\s*true\b")


def section(text, name):
    start = text.index(f'[tasks."{name}"]')
    nxt = text.find("\n[tasks.", start + 1)
    return text[start:nxt if nxt >= 0 else len(text)]


def guarded_spans(text):
    """Extents of the compile-time blocks that may leave unattended mode."""
    spans = []
    for m in re.finditer(r"when\s+(?:WORKSPACE_VISUAL|STARTUP_FIXTURE)\s*\{", text):
        depth, i = 1, m.end()
        while i < len(text) and depth:
            depth += (text[i] == "{") - (text[i] == "}")
            i += 1
        spans.append((m.end(), i))
    return spans


def violations(files):
    """Return every reason the tree is unsafe to execute. An empty list means safe."""
    bad = []
    for path in RUNNERS:
        text = files[path]
        if BANNED.search(text):
            bad.append(f"{path}: activation helper or indirect desktop launch")
        if "silent.run_direct(" not in text or "silent.build(" not in text:
            bad.append(f"{path}: must run the owned executable through the direct runner")
        if "require_inert(" not in text:
            bad.append(f"{path}: missing inert observation requirement")
    helper = files[HELPER]
    if BANNED.search(helper):
        bad.append(f"{HELPER}: activation helper or indirect desktop launch")
    for needle in ("stdin=subprocess.DEVNULL", "MTL_DEBUG_LAYER", "timeout=timeout", "capture_output=True"):
        if needle not in helper:
            bad.append(f"{HELPER}: missing {needle}")
    native = files[NATIVE]
    if not re.search(r"\bunattended\s*=\s*opts\.smoke\b", native):
        bad.append(f"{NATIVE}: smoke must select unattended")
    if "unattended_service" not in native or not re.search(
            r"if\s+cfg\.unattended\s*\{\s*hooks\.unattended_service\s*=\s*workspace_service\s*\}", native):
        bad.append(f"{NATIVE}: unattended sessions must install the service hook")
    if not re.search(r"activate\s*=\s*!opts\.smoke", native):
        bad.append(f"{NATIVE}: only ordinary windows may activate")
    if NATIVE_BANNED.search(native):
        bad.append(f"{NATIVE}: forbidden desktop call or unsafe mode")
    spans = guarded_spans(native)
    for m in re.finditer(r"unattended\s*(?:,[\w.]+)*\s*=\s*false", native):
        if not any(a < m.start() < b for a, b in spans):
            bad.append(f"{NATIVE}: unguarded unattended = false")
    for path, call in FIXTURES.items():
        if not re.search(call, files[path]):
            bad.append(f"{path}: fixture must run as a smoke session")
    inert = files[INERT]
    # The sink is a bare descriptor written with posix.write. A heap File opened
    # inside a native callback panicked with "invalid file" before any record.
    if re.search(r"os\.(?:new_file|open|create|stdout|stderr)|\bos\.File\b|\bmake\(|\bnew\(", inert):
        bad.append(f"{INERT}: the sink must be a bare descriptor with no File or allocation")
    if "posix.write(" not in inert or "EMAKI_WORKSPACE_INERT_FD" not in inert:
        bad.append(f"{INERT}: the sink must write to the inherited descriptor")
    # An accessory process keeps hidden windows in orderedWindows, so list
    # membership falsely flagged a never-shown window. listed must come from
    # the owned window's occlusion state.
    if "orderedWindows" in inert or '"occlusionState"' not in inert or "OCCLUSION_VISIBLE" not in inert:
        bad.append(f"{INERT}: listed must come from the window occlusion state, not window list membership")
    mise = files[MISE]
    if "WORKSPACE_VISUAL" in section(mise, "test:workspace-host") or "WORKSPACE_VISUAL" in section(mise, "verify:workspace-wake"):
        bad.append(f"{MISE}: the visual opt-in leaked into the automated graph")
    if "WORKSPACE_VISUAL=true" not in section(mise, "manual:workspace-host"):
        bad.append(f"{MISE}: the manual task lost its visual opt-in")
    if "workspace_silent_guard.py" not in section(mise, "test:workspace-host"):
        bad.append(f"{MISE}: the guard is not part of the workspace test")
    return bad


def mutate(files, path, old, new, count=1):
    copy = dict(files)
    if old not in copy[path] and not old.startswith("^"):
        raise AssertionError(f"control target missing from {path}: {old!r}")
    copy[path] = copy[path].replace(old, new, count) if not old.startswith("^") else copy[path] + new
    return copy


def check(root):
    root = Path(root)
    files = {p: (root / p).read_text() for p in (*RUNNERS, HELPER, NATIVE, INERT, MISE, *FIXTURES)}
    found = violations(files)
    if found:
        raise SystemExit("unsafe workspace probes:\n" + "\n".join(found))
    controls = []
    for runner in RUNNERS:
        controls.append((f"{runner} activation import", mutate(files, runner, "import workspace_silent as silent",
                                                               "from macos_activation import foreground")))
        controls.append((f"{runner} foreground run", mutate(files, runner, "silent.run_direct(", "foreground.run(")))
        controls.append((f"{runner} desktop open", mutate(files, runner, "silent.build(", 'subprocess.run(["open", "-a", "x"]) or silent.build(')))
        controls.append((f"{runner} shell", mutate(files, runner, "silent.run_direct(", "silent.run_direct(shell=True) or silent.run_direct(")))
        controls.append((f"{runner} unobserved", mutate(files, runner, "require_inert(", "skipped(", -1)))
    controls += [
        ("smoke not unattended", mutate(files, NATIVE, "cfg.unattended = opts.smoke", "cfg.unattended = false")),
        ("service hook missing", mutate(files, NATIVE, "hooks.unattended_service = workspace_service", "")),
        ("service hook ungated", mutate(files, NATIVE, "if cfg.unattended {hooks.unattended_service", "if true {hooks.unattended_service")),
        ("activation for smoke", mutate(files, NATIVE, "activate= !opts.smoke", "activate=true")),
        ("activate literal", mutate(files, NATIVE, "^", "\ncfg.activate = true\n")),
        ("nonactivating literal", mutate(files, NATIVE, "^", "\ncfg.nonactivating = true\n")),
        ("front call", mutate(files, NATIVE, "^", "\nmakeKeyAndOrderFront\n")),
        ("unguarded mode change", mutate(files, NATIVE, "ws.silent,ws.unattended = opts.smoke,cfg.unattended",
                                         "cfg.unattended = false\n\tws.silent,ws.unattended = opts.smoke,cfg.unattended")),
        ("helper keeps stdin", mutate(files, HELPER, "stdin=subprocess.DEVNULL", "stdin=None", -1)),
        ("helper without validation", mutate(files, HELPER, "MTL_DEBUG_LAYER", "MTL_X")),
        ("helper without timeout", mutate(files, HELPER, "timeout=timeout", "timeout=None", -1)),
        ("helper activation", mutate(files, HELPER, "import subprocess", "import subprocess\nimport foreground")),
        ("visual in graph", mutate(files, MISE, 'description = "Verify the workspace and its PDF column at 1x and 2x"',
                                   'description = "Verify the workspace and its PDF column at 1x and 2x"\nenv2 = "-define:WORKSPACE_VISUAL=true"')),
        ("sink heap file", mutate(files, INERT, "^", "\nf := os.new_file(3, \"x\")\n")),
        ("listed from window list", mutate(files, INERT, '"occlusionState"', '"orderedWindows"')),
        ("listed without occlusion", mutate(files, INERT, "^", "\n// orderedWindows\n")),
        ("sink not descriptor",mutate(files, INERT, "posix.write(", "other.write(")),
        ("guard unwired", mutate(files, MISE, "python -B tests/workspace_silent_guard.py", "true")),
    ]
    for path in FIXTURES:
        controls.append((f"{path} not smoke", mutate(files, path, "smoke=true", "smoke=false")))
    escaped = [name for name, tree in controls if not violations(tree)]
    if escaped:
        raise SystemExit("guard accepted unsafe mutations: " + ", ".join(escaped))
    print("WORKSPACE_SILENT_GUARD_OK", len(controls), "controls rejected")


if __name__ == "__main__":
    check(sys.argv[1] if len(sys.argv) > 1 else ".")
