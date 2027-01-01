"""Static check: no check compiles optimized code outside the release check.

Runs the helper tests, scans Python, shell and mise.toml, and rejects planted mutations. Compiles nothing.
`--list` prints what every helper call selects in the default and in the release run.
"""
import ast
import contextlib
import importlib.util
import io
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import tomllib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_modes
import controls_rule
import fault_controls
HELPER = "scripts/check_modes.py"
ENV = "ODIN_CHECK_" + "RELEASE"
SPEED = "sp" + "eed"
OPTIMIZED = re.compile(r"-o:(speed|size|aggressive)\b")
MODE_NAMES = (SPEED, "size", "aggressive")
SKIP = ("vendor/", "docs/", ".claude/", ".codex/", ".agents/", "tests/check_modes/")
RIELA = {f".riela/workflows/{name}/verify.py"
         for name in ("space-core", "space-editor", "space-paint", "reader-interrupt")}
USER_BUILD = "a product that users start; no check depends on it"
MEASUREMENT = "a person starts it to measure optimized code; not in the suite"
HARNESS = "harness test that uses text or fakes and compiles nothing"
ALLOWED_TASKS = {
    "build:cli": "the tool every check starts; it is not code under test",
    "build:mac": USER_BUILD,
    "build:strip-window": USER_BUILD,
    "build:drawing-window": USER_BUILD,
    "bench:diagram-interleave": MEASUREMENT,
}
ALLOWED_FILES = {
    "tests/metal_bench/compare.sh": MEASUREMENT,
    "odin/video_source/region/benchmark/run.py": MEASUREMENT,
    "odin/video_source/region/benchmark/audit.py": MEASUREMENT,
    "odin/widgets/check_test.py": HARNESS,
    "odin/video_source/check_test.py": HARNESS,
    "odin/video_source/region/check_test.py": HARNESS,
    "odin/font_catalog/test_native_check.py": HARNESS,
    "tests/catalog-view/test_gate.py": HARNESS,
}
TEST_RELEASE_RUN = f"{ENV}=1 RAVEN_VERIFY_FRESH=1 mise run test"


def helper_call(node, name=None):
    """True for check_modes.<name>(...)."""
    return (isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
            and isinstance(node.func.value, ast.Name) and node.func.value.id == "check_modes"
            and (name is None or node.func.attr == name))


def release_test(node):
    """True when the condition holds only in the release check."""
    if isinstance(node, ast.BoolOp) and isinstance(node.op, ast.And):
        return any(release_test(v) for v in node.values)
    return helper_call(node, "release")


def release_only_nodes(tree):
    """Every node that runs only in the release check, plus every node inside check_modes.select()."""
    exempt = set()

    def add(nodes):
        for node in nodes:
            exempt.update(id(child) for child in ast.walk(node))

    for node in ast.walk(tree):
        if helper_call(node, "select"):
            add([node])
        elif isinstance(node, ast.If) and release_test(node.test):
            add(node.body)
        elif isinstance(node, ast.IfExp) and release_test(node.test):
            add([node.body])
    return exempt


def value_constants(node):
    """Constants that are values of an expression: not comparisons, subscripts or lookup keys."""
    if isinstance(node, ast.Compare):
        return
    if isinstance(node, ast.Constant):
        yield node
        return
    if isinstance(node, ast.Subscript):
        yield from value_constants(node.value)
        return
    for child in ast.iter_child_nodes(node):
        yield from value_constants(child)


def mode_lists(tree):
    """Constants in literal sequences that also name an unoptimized mode; "size" alone is an ordinary word."""
    found = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Tuple, ast.List, ast.Set)):
            constants = [c for element in node.elts for c in value_constants(element)]
            if {"none", "debug", "checked"} & {str(c.value) for c in constants}:
                found.update(id(c) for c in constants)
    return found


def scan_python(path, text, findings, markers):
    tree = ast.parse(text, filename=path)
    lines = text.splitlines()
    docstrings = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and node.body:
            first = node.body[0]
            if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant):
                docstrings.add(id(first.value))
    exempt = release_only_nodes(tree)
    listed = mode_lists(tree)
    hits = {}
    for node in ast.walk(tree):
        if (isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in docstrings
                and OPTIMIZED.search(node.value)):
            hits.setdefault(id(node), (node, "optimized flag"))
    for node in ast.walk(tree):
        sources = []
        if isinstance(node, (ast.For, ast.AsyncFor, ast.comprehension)):
            sources = [node.iter]
        elif isinstance(node, (ast.Assign, ast.AnnAssign, ast.AugAssign)) and node.value is not None:
            sources = [node.value]
        elif isinstance(node, ast.Call):
            sources = [*node.args, *(k.value for k in node.keywords)]
        for source in sources:
            for constant in value_constants(source):
                if constant.value == SPEED or constant.value in MODE_NAMES and id(constant) in listed:
                    hits.setdefault(id(constant), (constant, "private mode list"))
    marked = set()
    for key, (node, rule) in hits.items():
        if key in exempt:
            continue
        found = None
        for number in range(node.lineno, node.end_lineno + 1):
            match = re.search(r"# check-modes:(.*)$", lines[number - 1])
            if match:
                found = (number, match.group(1).strip())
                break
        if found is None:
            findings.append((path, node.lineno, rule))
        elif not found[1]:
            findings.append((path, found[0], "empty marker"))
        else:
            marked.add(found[0])
    markers.extend((path, number) for number in sorted(marked))


def shell_lines(text, start=1):
    """Yield (line number, logical line) with backslash continuations joined."""
    buffer, first = "", None
    for number, line in enumerate(text.splitlines(), start):
        first = number if first is None else first
        if line.endswith("\\"):
            buffer += line[:-1] + " "
            continue
        yield first, buffer + line
        buffer, first = "", None
    if first is not None:
        yield first, buffer


def scan_shell_line(line):
    """Rules one shell line breaks."""
    stripped = line.strip()
    if stripped.startswith("#"):
        return []
    rules = []
    if re.search(r"\bfor\s+\w+\s+in\s+[^;]*(\$\(|`)[^;]*check_modes", line):
        rules.append("hidden helper failure")
    if re.search(rf"""=\s*["']?{SPEED}["']?\s*\]""", line):
        return rules
    for segment in re.split(r";|&&|\|\|", line):
        if "check_modes.py" in segment:
            continue
        loop = re.search(r"\bfor\s+\w+\s+in\s+(.*)", segment)
        if loop and re.search(rf"\b{SPEED}\b", loop.group(1)) and not OPTIMIZED.search(loop.group(1)):
            rules.append("private mode list")
        elif OPTIMIZED.search(segment):
            rules.append("optimized flag")
    return rules


def mise_lines(text):
    """Yield (task, line number, line) for every command line of every task."""
    task, block = None, False
    for number, line in shell_lines(text):
        header = None if block else re.match(r'\[tasks\.(?:"([^"]+)"|([\w-]+))\]\s*$', line)
        if header:
            task = header.group(1) or header.group(2)
            continue
        if line.count("'''") % 2 or line.count('"""') % 2:
            block = not block
        if task is not None and not re.match(r"\s*(description|depends)\s*=", line):
            yield task, number, line


RELEASE_ONLY = "check_modes.py --release-only"


def scan_mise(path, text, findings, used_tasks):
    tasks = {}
    for task, number, line in mise_lines(text):
        tasks.setdefault(task, []).append((number, line))
        for rule in scan_shell_line(line):
            if task in ALLOWED_TASKS:
                used_tasks.add(task)
            else:
                findings.append((path, number, f"{rule} in task {task}"))
        if ENV in line and not (task == "test:release" and line == f'run = "{TEST_RELEASE_RUN}"'):
            findings.append((path, number, f"variable outside helper in task {task}"))
    for task in ("build:mac", "build:mac-check"):
        commands = [(n, line) for n, line in tasks.get(task, [])
                    if re.search(r"\bodin build odin/mac\s", line)]
        if len(commands) != 1:
            findings.append((path, 1, f"expected one editor build in task {task}"))
            continue
        number, command = commands[0]
        defines = re.findall(r"-define:EMAKI_SMOKE(?:=[^\s'\"]+)?", command)
        expected = ["-define:EMAKI_SMOKE=true"] if task == "build:mac-check" else []
        if defines != expected:
            rule = "EMAKI_SMOKE must be enabled" if expected else "EMAKI_SMOKE must be absent"
            findings.append((path, number, f"{rule} in task {task}"))
    for task, lines in tasks.items():
        only = [(n, line) for n, line in lines if RELEASE_ONLY in line]
        for number, line in only:
            others = [other for _, other in lines if RELEASE_ONLY not in other]
            script = re.search(r"--release-only\s+python3?\s+(?:-B\s+)?(\S+\.py)", line)
            if not (any(re.search(r"\bodin\s", o) for o in others)
                    or script and any(script.group(1) in o for o in others)):
                findings.append((path, number, f"release-only without default command in task {task}"))
    data = tomllib.loads(text).get("tasks", {})
    if data:
        if data.get("test:release", {}).get("run") != TEST_RELEASE_RUN:
            findings.append((path, 1, "test:release must enable release mode and fresh Raven verification and run `mise run test`"))
        if "verify:check-modes" not in data.get("test", {}).get("depends", []):
            findings.append((path, 1, "test must depend on verify:check-modes"))


def files(root):
    out = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "-z"], cwd=root, check=True,
                         capture_output=True, text=True).stdout.split("\0")
    for path in sorted(filter(None, out)):
        if path.startswith(SKIP) or (path.startswith(".riela/") and path not in RIELA) or path == HELPER:
            continue
        if (path.endswith((".py", ".sh")) or path == "mise.toml") and (root / path).is_file():
            yield path


def scan(root, paths):
    """Return findings, markers and the allowlist entries that matched something."""
    findings, markers, used = [], [], set()
    used_tasks = set()
    for path in paths:
        text = (root / path).read_text(errors="replace")
        found = []
        if path == "mise.toml":
            scan_mise(path, text, found, used_tasks)
        elif path.endswith(".py"):
            scan_python(path, text, found, markers)
            found += [(path, n, "variable outside helper")
                      for n, line in enumerate(text.splitlines(), 1) if ENV in line]
        else:
            for number, line in shell_lines(text):
                found += [(path, number, rule) for rule in scan_shell_line(line)]
                if ENV in line:
                    found.append((path, number, "variable outside helper"))
        if path in ALLOWED_FILES:
            if found:
                used.add(path)
        else:
            findings += found
    return findings, markers, used | used_tasks


def helper_tests(helper):
    """Run the shell form of a helper file in subprocesses; return failures."""
    failures = []
    speed_flag = "-o:" + SPEED

    def run(value, *args, command=None):
        env = {k: v for k, v in os.environ.items() if k not in (ENV, check_modes.CONTROLS_ENV)}
        if value is not None:
            env[ENV] = value
        argv = command or [sys.executable, "-B", str(helper), *args]
        return subprocess.run(argv, env=env, capture_output=True, text=True, timeout=1800)

    def expect(label, result, code, out=None):
        if result.returncode != code or (out is not None and result.stdout.strip() != out):
            failures.append(f"helper {label}: status {result.returncode}, stdout {result.stdout.strip()!r}")

    cases = [((), "none", f"none {SPEED}"), (("-debug", speed_flag), "-debug", f"-debug {speed_flag}"),
             (("--product",), "none", SPEED)]
    for value in (None, "", "1"):
        for args, default, release in cases:
            expect(f"{args} with {value!r}", run(value, *args), 0, release if value == "1" else default)
    for value in ("0", "true", " 1", "2"):
        for args, _, _ in cases + [(("--release-only", "false"), "", "")]:
            result = run(value, *args)
            expect(f"{args} with {value!r}", result, 2, "")
            if ENV not in result.stderr:
                failures.append(f"helper {args} with {value!r}: error does not name the variable")
    expect("release-only by default", run(None, "--release-only", "false"), 0)
    expect("release-only in release", run("1", "--release-only", "false"), 1)
    script = (f"set -eu\nmodes=$({shlex.join([sys.executable, '-B', str(helper)])})\n"
              "for mode in $modes; do echo ran; done\n")
    expect("assigned loop with a bad value", run("0", command=["sh", "-c", script]), 2, "")
    return failures


def controls():
    """Plant one defect per rule in a copy; each must be rejected and the restored copy accepted."""
    failures = []
    literal = f'("none", "{SPEED}")'
    loop = f"for mode in none {SPEED}"
    plans = [
        ("added optimized build", "odin/list_nav/check.py", None,
         f'\nsubprocess.run(["odin", "build", "x", "-o:{SPEED}"])\n', "optimized flag"),
        ("private mode tuple", "tests/justify_oracle/check.py", "check_modes.modes()", literal,
         "private mode list"),
        ("private shell list", "mise.toml", "for mode in $modes", loop, "private mode list"),
        ("hidden helper failure", "mise.toml", "for mode in $modes",
         "for mode in $(python3 -B scripts/check_modes.py)", "hidden helper failure"),
        ("shipped smoke enabled", "mise.toml", "odin build odin/mac -vet -o:",
         "odin build odin/mac -vet -define:EMAKI_SMOKE=true -o:", "EMAKI_SMOKE must be absent"),
        ("check smoke disabled", "mise.toml", "odin build odin/mac -vet -define:EMAKI_SMOKE=true ",
         "odin build odin/mac -vet ", "EMAKI_SMOKE must be enabled"),
    ]
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        for label, path, old, new, rule in plans:
            original = (ROOT / path).read_text()
            if old is None:
                planted = original + new
                line = planted[:planted.index(new.strip())].count("\n") + 1
            elif old in original:
                planted = original.replace(old, new, 1)
                line = original[:original.index(old)].count("\n") + 1
            else:
                failures.append(f"control {label}: {old!r} not found in {path}")
                continue
            copy = tmp / path
            copy.parent.mkdir(parents=True, exist_ok=True)
            copy.write_text(planted)
            found = scan(tmp, [path])[0]
            want = [f for f in found if f[:2] == (path, line) and f[2].startswith(rule)]
            if path == "mise.toml":
                want = [f for f in want if " in task " in f[2]]
            if not want:
                failures.append(f"control {label}: expected {path}:{line} {rule}, got {found}")
            copy.write_text(original)
            if scan(tmp, [path])[0]:
                failures.append(f"control {label}: restored copy rejected")
        source = (ROOT / HELPER).read_text()
        mutants = [
            ("helper accepts true", 'value not in ("", "1")', 'value not in ("", "1", "true")'),
            ("helper defaults to both", "if release() else (checked,)", "if release() else (checked, speed)"),
        ]
        for label, old, new in mutants:
            copy = tmp / "helper.py"
            if old not in source:
                failures.append(f"control {label}: {old!r} not in the helper")
                continue
            copy.write_text(source.replace(old, new))
            if not helper_tests(copy):
                failures.append(f"control {label}: helper tests passed")
            shutil.copy(ROOT / HELPER, copy)
            if helper_tests(copy):
                failures.append(f"control {label}: restored helper rejected")
    return failures, len(plans) + len(mutants)


def load_helper():
    spec = importlib.util.spec_from_file_location("check_modes_under_test", ROOT / HELPER)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def evaluate(call):
    """Call the helper under both settings; arguments that are not literals are shown as source text."""
    helper = load_helper()
    args = []
    for node in call.args:
        try:
            args.append(ast.literal_eval(node))
        except ValueError:
            args.append(ast.unparse(node))
    saved = {name: os.environ.pop(name) for name in (ENV, check_modes.CONTROLS_ENV) if name in os.environ}
    try:
        default = getattr(helper, call.func.attr)(*args)
        os.environ[ENV] = "1"
        release = getattr(helper, call.func.attr)(*args)
    finally:
        os.environ.pop(ENV, None)
        os.environ.update(saved)
    return default, release


def shell_eval(args):
    """Both outputs of the shell form for an argument list."""
    helper = load_helper()
    saved = {name: os.environ.pop(name) for name in (ENV, check_modes.CONTROLS_ENV) if name in os.environ}
    out = []
    try:
        for value in (None, "1"):
            if value:
                os.environ[ENV] = value
            buffer = io.StringIO()
            with contextlib.redirect_stdout(buffer):
                helper.main(args)
            out.append(buffer.getvalue().strip())
    finally:
        os.environ.pop(ENV, None)
        os.environ.update(saved)
    return out


def listing(root):
    rows, errors = [], []

    def row(where, default, release, release_only=False, empty_default=False):
        rows.append(f"{where}\tdefault: {'release only' if release_only else default}\trelease: {release}")
        if not release_only and ((not empty_default and default in (None, "", ())) or OPTIMIZED.search(str(default))):
            errors.append(f"{where}: empty or optimized default entry")

    for path in files(root):
        text = (root / path).read_text(errors="replace")
        if path.endswith(".py"):
            if path in ALLOWED_FILES:
                continue
            tree = ast.parse(text)
            guarded = set()
            for node in ast.walk(tree):
                body = node.body if isinstance(node, ast.If) and release_test(node.test) else []
                for statement in body:
                    guarded.update(id(child) for child in ast.walk(statement))
            for node in sorted(filter(helper_call, ast.walk(tree)), key=lambda n: (n.lineno, n.col_offset)):
                if node.func.attr == "release":
                    row(f"{path}:{node.lineno}", "False", "True")
                else:
                    default, release = evaluate(node)
                    row(f"{path}:{node.lineno} {ast.unparse(node)}", default, release, id(node) in guarded)
        else:
            lines = mise_lines(text) if path == "mise.toml" else ((None, n, l) for n, l in shell_lines(text))
            for task, number, line in lines:
                where = f"{path}:{number}" + (f" [{task}]" if task else "")
                for match in re.finditer(r"check_modes\.py((?:\s+[^\s)\"';]+)*)", line):
                    args = match.group(1).split()
                    if args[:1] == ["--release-only"]:
                        command = line[match.start(1):].strip().removeprefix("--release-only").strip().rstrip('",')
                        row(where, "", command, True)
                    else:
                        row(where, *shell_eval(args), empty_default=args == ["controls"])
    return rows, errors


CONTROLS_ANCHORS = [
    ("append-optimized-call", "odin/list_nav/check.py", "def main(argv):"),
    ("private-mode-tuple", "tests/justify_oracle/check.py", "check_modes.modes()"),
    ("private-shell-list", "mise.toml", "for mode in $modes", 32),
    ("hidden-helper-failure", "mise.toml", "for mode in $modes", 32),
    ("shipped-smoke-enabled", "mise.toml", "odin build odin/mac -vet -o:"),
    ("check-smoke-disabled", "mise.toml", "odin build odin/mac -vet -define:EMAKI_SMOKE=true "),
    ("helper-accepts-true", HELPER, 'value not in ("", "1")'),
    ("helper-defaults-to-both", HELPER, "if release() else (checked,)"),
]


def main():
    if sys.argv[1:] == ["--list"]:
        rows, errors = listing(ROOT)
        print("\n".join(rows))
        for error in errors:
            print("ERROR", error)
        print(f"{len(rows)} helper uses, {len(errors)} errors")
        return 1 if errors or not rows else 0
    if sys.argv[1:]:
        print("usage: check.py [--list]", file=sys.stderr)
        return 2
    failures = helper_tests(ROOT / HELPER)
    paths = list(files(ROOT))
    failures += controls_rule.scan(ROOT, controls_rule.tracked(ROOT))
    findings, markers, used = scan(ROOT, paths)
    failures += [f"{path}:{line}: {rule}; take modes from {HELPER}" for path, line, rule in sorted(findings)]
    failures += [f"allowed entry {name!r} no longer matches anything"
                 for name in [*ALLOWED_TASKS, *ALLOWED_FILES] if name not in used]
    if not paths:
        failures.append("no files were scanned")
    count = 0
    if fault_controls.wanted("verify:check-modes", CONTROLS_ANCHORS):
        control_failures, count = controls()
        failures += control_failures
    for failure in failures:
        print(failure)
    print(f"check-modes: {len(paths)} files, {len(markers)} markers, {count} controls, {len(failures)} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
