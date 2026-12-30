"""Run every focused check for odin/diagram_watch from the repository root, in the foreground.

Usage: python3 -B odin/diagram_watch/check.py [STEP...]

Each step runs one argument-array subprocess, writes its complete combined output to
diagram-watch-<step>.log in the Raven output directory (command first, exit status last) and prints
"<step> exit=<n> log=<path>". Exits non-zero when any step failed. Nothing is downloaded,
committed or published; generated files stay under the Raven output directory. Temporary files go to a private
run directory under the per-checkout build root from scripts/odin_paths.py and only that run
is removed on exit.

Retrying: read diagram-watch-check.log in the Raven output directory (the summary of the last run) and
odin/diagram_watch/review-loop.md first and resolve the most recent failure first.
"""

import glob
import hashlib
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

RAVEN = str(raven_home.raven())
QNT = "odin/diagram_watch/watch.qnt"
TRACE_DIR = str((raven_home.output_dir() / 'diagram-watch-traces'))
SEED = "12345"
# The workflow captures stdout in diagram-watch-check.log.
SUMMARY = str((raven_home.output_dir() / 'diagram-watch-summary.log'))
BAD_MEMORY = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
NEGATIVES = {
    "publication": "st.pub0:",
    "epoch": "catalog epoch advanced on commit:",
    "authority": "st.gen:",
    "parses": "st.parses:",
    "quota": "quota exact fit accepted:",
}
WINDOW_QNT = "odin/diagram_window/window.qnt"
WINDOW_TRACES = str((raven_home.output_dir() / 'diagram-watch-window-traces'))
WINDOW_REGRESSION = "odin/diagram_window/tests/reload-empty-undo.itf.json"


def window_cases():
    with open(WINDOW_QNT, encoding="utf-8") as src:
        names = set(re.findall(r"^\s*run\s+(\w+_run)\s*=", src.read(), re.MULTILINE))
    names.update(("reload_empty_undo_run", "reload_read_only_run", "reload_preserves_dirty_run",
                  "close_pending_deferred_run"))
    return [f"{WINDOW_TRACES}/{name}.itf.json" for name in sorted(names)] + [WINDOW_REGRESSION]


CONSUMER_QNT = "odin/diagram_window/consumer.qnt"
CONSUMER_TRACES = str((raven_home.output_dir() / 'diagram-watch-consumer-traces'))


def consumer_cases():
    with open(CONSUMER_QNT, encoding="utf-8") as src:
        names = set(re.findall(r"^\s*run\s+(\w+_run)\s*=", src.read(), re.MULTILINE))
    names.update(("strict_refusal_run", "missing_baseline_repair_run", "malformed_baseline_change_run",
                  "forced_unchanged_run", "warning_survives_until_commit_run", "stale_selection_run",
                  "stopped_window_run"))
    return [f"{CONSUMER_TRACES}/{name}.itf.json" for name in sorted(names)]


def test_cmd(pkg, out):
    return ["odin", "test", pkg, "-vet", BAD_MEMORY, f"-out:{raven_home.output_dir()}/{out}"]


def steps():
    replay_bin = str((raven_home.output_dir() / 'diagram-watch-replay'))
    traces = lambda: sorted(glob.glob(f"{TRACE_DIR}/*.itf.json"))
    table = [
        ("odin-check", lambda: ["odin", "check", "odin/diagram_watch", "-no-entry-point", "-vet"]),
        ("test-catalog", lambda: test_cmd("odin/diagram_catalog", "diagram-watch-catalog-tests")),
        ("test-edit", lambda: test_cmd("odin/diagram_edit", "diagram-watch-edit-tests")),
        ("test-watch", lambda: test_cmd("odin/diagram_watch", "diagram-watch-tests")),
        ("test-window", lambda: test_cmd("odin/diagram_window", "diagram-watch-window-tests")),
        (
            "build-cli",
            lambda: ["odin", "build", "odin/diagram_window/app", "-vet", '-out:' + str((raven_home.output_dir() / 'diagram-watch-cli'))],
        ),
        ("lean", lambda: [sys.executable, "-B", "scripts/formal_part.py", "odin/diagram_watch/Watch.lean"]),
        ("lean-vectors", lambda: [sys.executable, "-B", "odin/diagram_watch/check.py", "--vectors"]),
        ("lean-window", lambda: [sys.executable, "-B", "scripts/formal_part.py", "odin/diagram_window/Window.lean"]),
        ("quint-check", lambda: [RAVEN, "quint", "check", QNT]),
        ("quint-check-window", lambda: [RAVEN, "quint", "check", WINDOW_QNT]),
        (
            "quint-witnesses",
            lambda: [
                "quint", "test", QNT, "--main", "watch", "--backend", "rust", "--match", "_run$",
                "--out-itf", f"{TRACE_DIR}/witness-{{test}}-{{seq}}.itf.json",
            ],
        ),
        (
            "quint-witnesses-window",
            lambda: ["quint", "test", WINDOW_QNT, "--main", "window", "--backend", "rust", "--match", "_run$",
                     "--seed", SEED, "--out-itf", f"{WINDOW_TRACES}/{{test}}.itf.json"],
        ),
        (
            "quint-run-window",
            lambda: [
                "quint", "run", WINDOW_QNT, "--main", "window", "--invariant", "safe", "--backend", "rust",
                "--max-samples", "1000", "--max-steps", "60", "--seed", SEED,
            ],
        ),
        (
            "window-replay-build",
            lambda: [
                "odin", "build", "odin/diagram_window/replay", "-vet", "-vet-packages:main",
                '-out:' + str((raven_home.output_dir() / 'diagram-watch-window-replay')),
            ],
        ),
        (
            "window-directed",
            lambda: [str((raven_home.output_dir() / 'diagram-watch-window-replay')), *window_cases()],
        ),
        (
            "window-replay",
            lambda: [
                "env", "RAVEN_RUNNER=odin/diagram_window/replay", RAVEN, "quint", "test",
                WINDOW_QNT, "safe", "100", "60", SEED,
            ],
        ),
        ("quint-check-consumer", lambda: [RAVEN, "quint", "check", CONSUMER_QNT]),
        (
            "quint-witnesses-consumer",
            lambda: ["quint", "test", CONSUMER_QNT, "--main", "consumer", "--backend", "rust", "--match", "_run$",
                     "--seed", SEED, "--out-itf", f"{CONSUMER_TRACES}/{{test}}.itf.json"],
        ),
        (
            "quint-run-consumer",
            lambda: [
                "quint", "run", CONSUMER_QNT, "--main", "consumer", "--invariant", "safe", "--backend", "rust",
                "--max-samples", "1000", "--max-steps", "60", "--seed", SEED,
            ],
        ),
        (
            "consumer-replay-build",
            lambda: [
                "odin", "build", "odin/diagram_window/consumer_replay", "-vet", "-vet-packages:main",
                '-out:' + str((raven_home.output_dir() / 'diagram-watch-consumer-replay')),
            ],
        ),
        (
            "consumer-directed",
            lambda: [str((raven_home.output_dir() / 'diagram-watch-consumer-replay')), *consumer_cases()],
        ),
        (
            "consumer-replay",
            lambda: [
                "env", "RAVEN_RUNNER=odin/diagram_window/consumer_replay", RAVEN, "quint", "test",
                CONSUMER_QNT, "safe", "100", "60", SEED,
            ],
        ),
        (
            "quint-run",
            lambda: [
                "quint", "run", QNT, "--main", "watch", "--invariant", "safe",
                "--backend", "rust", "--max-samples", "1000", "--n-traces", "50",
                "--max-steps", "60", "--seed", SEED,
                "--out-itf", f"{TRACE_DIR}/{{seq}}.itf.json", "--verbosity", "1",
            ],
        ),
        (
            "replay-build",
            lambda: [
                "odin", "build", "odin/diagram_watch/replay", "-vet",
                "-vet-packages:main,emaki_diagram_watch,emaki_diagram_window",
                f"-out:{replay_bin}",
            ],
        ),
        ("replay", lambda: [replay_bin, *traces()]),
    ]
    for neg in NEGATIVES:
        # A deliberately perturbed observation must make the replay FAIL.
        table.append((f"replay-negative-{neg}", lambda neg=neg: ["env", f"DIAGRAM_WATCH_NEGATIVE={neg}", replay_bin, *traces()]))
    table += [
        (
            "deps-watch",
            lambda: [sys.executable, "-B", DEPS, "odin/diagram_watch", "--forbid", "vendor/gekko"],
        ),
        (
            "deps-cli",
            lambda: [
                sys.executable, "-B", DEPS, "odin/diagram_window/app",
                "--require", "odin/diagram_watch", "--require", "vendor/gekko/metal",
                "--forbid-tests-under", "odin",
            ],
        ),
        ("builtin-assets", lambda: [sys.executable, "-B", "odin/diagram_watch/check.py", "--assets"]),
    ]
    return table


def assets_identical():
    """The builtin catalog asset embedded in Odin is byte-identical to its source file."""
    # Rust baseline 6937479, crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl.
    # The pinned digest also works in source archives without Git history.
    src = "odin/diagram_catalog/assets/flowchart.shapes.jsonl"
    with open(src, "rb") as f:
        data = f.read()
    if hashlib.sha256(data).hexdigest() != "71ce59e6fcc3fd96fd424aae71ba669c40c02a88901c06b8e97656309b3ac680":
        print(f"{src}: bytes differ from Rust baseline", file=sys.stderr)
        return 1
    print(f"{src}: {len(data)} bytes identical to Rust baseline")
    return 0


def vector_tables(path):
    """Maps each `VECTORS <name>:` block to the literal tokens of its tuple or brace lines."""
    tables = {}
    name = None
    with open(path, encoding="utf-8") as f:
        for line in f:
            text = line.strip()
            m = re.match(r"(?:--|//) VECTORS (\w+):", text)
            if m:
                name = m.group(1)
                tables[name] = []
            elif re.match(r"(?:--|//) END VECTORS", text):
                name = None
            elif name and text[:1] in ("(", "{"):
                tables[name].append(re.findall(r"-?\d+|true|false", text))
    return tables


def vectors_identical():
    """Watch.lean's proved boundary vectors equal the vectors production Odin is tested with."""
    lean = vector_tables("odin/diagram_watch/Watch.lean")
    odin = vector_tables("odin/diagram_watch/vectors_test.odin")
    wanted = {"within", "due", "succ", "size", "charge"}
    status = 0
    if set(lean) != wanted or set(odin) != wanted:
        print(f"vector tables differ: lean={sorted(lean)} odin={sorted(odin)}", file=sys.stderr)
        return 1
    for name in sorted(wanted):
        if not lean[name] or lean[name] != odin[name]:
            print(f"vector table {name}: Lean and Odin differ", file=sys.stderr)
            status = 1
        else:
            print(f"vector table {name}: {len(lean[name])} vectors identical")
    return status


def run_step(name, argv, env):
    log = f"{raven_home.output_dir()}/diagram-watch-{name}.log"
    expect_fail = name.startswith("replay-negative-")
    with open(log, "w", encoding="utf-8") as out:
        out.write("$ " + " ".join(argv) + "\n")
        out.flush()
        try:
            code = subprocess.run(argv, stdout=out, stderr=subprocess.STDOUT, check=False, env=env).returncode
        except OSError as err:
            out.write(f"cannot start: {err}\n")
            code = 127
        out.write(f"\nexit status: {code}\n")
    # A negative control passes only when the replay rejected the perturbation (exit 1),
    # never when it could not start or crashed (126, 127, signals).
    effective = code
    if name in ("window-directed", "window-replay"):
        count = len(window_cases()) if name == "window-directed" else 100
        with open(log, encoding="utf-8", errors="replace") as f:
            if f"Replayed {count} traces (window) leaks=0 bad_frees=0" not in f.read().splitlines():
                effective = 1
    if name in ("consumer-directed", "consumer-replay"):
        count = len(consumer_cases()) if name == "consumer-directed" else 100
        with open(log, encoding="utf-8", errors="replace") as f:
            if f"Replayed {count} traces (consumer) leaks=0 bad_frees=0" not in f.read().splitlines():
                effective = 1
    if expect_fail or name == "replay":
        with open(log, encoding="utf-8", errors="replace") as f:
            output = f.read()
        if expect_fail:
            needle = NEGATIVES[name.removeprefix("replay-negative-")]
            effective = int(not (code == 1 and " kind STATE_MISMATCH\n" in output
                                 and f"\n  field {needle}" in output))
        elif f"Replayed {len(glob.glob(f'{TRACE_DIR}/*.itf.json'))} traces (watch) leaks=0 bad_frees=0" not in output:
            effective = 1
    print(f"{name} exit={code}{' (negative control: failure expected)' if expect_fail else ''} log={log}", flush=True)
    return effective, code


def main():
    if sys.argv[1:] == ["--assets"]:
        return assets_identical()
    if sys.argv[1:] == ["--vectors"]:
        return vectors_identical()
    enabled = fault_controls.wanted("verify:diagram-watch", [
        (name, "odin/diagram_watch/replay/main.odin", 'os.get_env("DIAGRAM_WATCH_NEGATIVE", context.temp_allocator)')
        for name in NEGATIVES
    ])
    shutil.rmtree(TRACE_DIR, ignore_errors=True)
    os.makedirs(TRACE_DIR, exist_ok=True)
    shutil.rmtree(WINDOW_TRACES, ignore_errors=True)
    os.makedirs(WINDOW_TRACES, exist_ok=True)
    shutil.rmtree(CONSUMER_TRACES, ignore_errors=True)
    os.makedirs(CONSUMER_TRACES, exist_ok=True)
    table = dict(steps())
    wanted = sys.argv[1:] or [n for n, _ in steps()]
    for n in wanted:
        if n not in table:
            print(f"unknown step {n}", file=sys.stderr)
            return 2
    if not enabled and all(n.startswith("replay-negative-") for n in wanted):
        return 1
    root = subprocess.run(
        ["python3", "-B", "scripts/odin_paths.py"], capture_output=True, text=True, check=False
    ).stdout.strip()
    if not root:
        print("scripts/odin_paths.py printed no build root", file=sys.stderr)
        return 2
    os.makedirs(root, exist_ok=True)
    run_dir = tempfile.mkdtemp(prefix="run.", dir=root)
    env = dict(os.environ, TMPDIR=run_dir, TMP=run_dir, TEMP=run_dir)
    failed = []
    lines = []
    replay_ok = False
    try:
        for n in wanted:
            if n.startswith("replay-negative-") and not enabled:
                lines.append(f"{n} left out")
                continue
            effective, code = run_step(n, table[n](), env)
            if n == "replay":
                replay_ok = effective == 0
            if n.startswith("replay-negative-") and not replay_ok:
                print(f"{n} needs a successful clean replay in this run", file=sys.stderr)
                effective = 1
            lines.append(f"{n} exit={code} accepted={effective == 0}")
            if effective != 0:
                failed.append(n)
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
    with open(SUMMARY, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
        f.write("failed: " + (", ".join(failed) if failed else "none") + "\n")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
