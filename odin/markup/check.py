"""Gate for odin/markup: native tests, the external consumer, the Lean theorem audit and Oracle
vectors, the Quint model with directed and random ITF traces, strict replay against production
and the negative controls.

From the checkout root, with the pinned Raven executable built (`mise run build:port-raven`):

    mise exec -- python -B odin/markup/check.py

Everything runs in the foreground in a fresh markup-djot-<nonce> in the Raven output directory. Each command's
argv, cwd, duration, expected and actual status and complete combined output go to
<out>/commands.log, and a JSON manifest with that absolute path is printed last. A missing tool, a
timeout, an unexpected status, an empty or short evidence set and every control that does not fail
exactly as named fail the gate. Controls run only after the positive baseline passed and only on
copies inside <out>/controls; no tracked file is edited.
"""

import glob
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
import check_modes  # noqa: E402

ROOT = Path.cwd()
PKG = Path("odin/markup")
MODEL = PKG / "markup.qnt"
RAVEN = raven_home.raven()
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
SEED = "194"
FAIL_BAD = "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TRACK = "-define:ODIN_TEST_TRACK_MEMORY=true"
ONE = "-define:ODIN_TEST_THREADS=1"
MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
FAMILIES = ("step", "budget", "merge", "lf", "split", "doc", "roman", "cont", "attr")
ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}
DIRECTED = [
    "visibleOrderTest", "literalResumeTest", "typedCloseTest", "unclosedTest", "inlineEscapeTest",
    "nestedLimitResetTest", "inertFenceDepthTest", "saturationTest", "typedNestedCloseTest",
]

sys.path.insert(0, str(ROOT / "scripts"))
from checkout_simulation import append_capped_log, clip_output, managed_entry, prepared_home, reported_traces

# Keep every simulation and its synchronous consumers in one Raven-owned run.
if os.environ.get("EMAKI_GATE_MANAGED") != "1":
    raise SystemExit(managed_entry(ROOT, [sys.executable, "-B", __file__, *sys.argv[1:]], "markup-"))
RAVEN_HOME = prepared_home(ROOT)
MANAGED_RUN = Path(os.environ["RAVEN_RUN_DIR"])

HOME_ENV = dict(os.environ)
EVIDENCE = Path(os.environ["EMAKI_GATE_EVIDENCE"])
(EVIDENCE / "run-path").write_text(str(MANAGED_RUN))
OUT = Path(tempfile.mkdtemp(prefix="markup-djot-", dir=MANAGED_RUN)).resolve()
(OUT / "build").mkdir()
# Resolve the private build root with the original HOME, beneath the unique output directory.
_root = subprocess.run([sys.executable, "-B", "scripts/odin_paths.py"], check=True, text=True,
                       stdout=subprocess.PIPE, env={**HOME_ENV, "ODIN_BUILD_ROOT": str(OUT / "build")}).stdout.strip()
Path(_root).mkdir(parents=True, exist_ok=True)
RUN_DIR = Path(tempfile.mkdtemp(prefix="run.", dir=_root)).resolve()
BASE_ENV = {**HOME_ENV, "TMPDIR": str(RUN_DIR), "TMP": str(RUN_DIR), "TEMP": str(RUN_DIR)}
LOG = EVIDENCE / "commands.log"
COMMANDS = []


def log(text):
    append_capped_log(LOG, text)


def fail(message):
    log(f"GATE FAILED: {message}")
    raise SystemExit(f"{message}; log {LOG}")


def run(*args, expect=0, cwd=None, timeout=1800, env=None, label=None):
    """Runs one foreground command. `expect` is an exact status, or None for any nonzero."""
    argv = [str(a) for a in args]
    cwd = Path(cwd) if cwd else ROOT
    log(f"$ {' '.join(argv)}  (cwd {cwd})")
    started = time.time()
    try:
        proc = subprocess.run(argv, cwd=cwd, env={**BASE_ENV, **(env or {})}, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        output = (e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        log(clip_output(output))
        fail(f"timeout after {timeout}s: {' '.join(argv)}")
    took = time.time() - started
    log(clip_output(proc.stdout))
    want = "nonzero" if expect is None else str(expect)
    log(f"exit {proc.returncode} (expected {want}) in {took:.1f}s [end of command]")
    if proc.returncode < 0:
        fail(f"terminated by signal {-proc.returncode}: {' '.join(argv)}")
    if (expect is None and proc.returncode == 0) or (expect is not None and proc.returncode != expect):
        fail(f"unexpected status {proc.returncode} (expected {want}): {' '.join(argv)}")
    COMMANDS.append({"label": label or argv[0], "argv": argv, "status": proc.returncode, "seconds": round(took, 1)})
    return proc


def tool(name):
    path = shutil.which(name, path=BASE_ENV.get("PATH"))
    if path is None:
        fail(f"missing required tool: {name}")
    return path


# ---------------------------------------------------------------------------------------------
def pin_mise_lean():
    """Puts the mise-pinned Lean ahead of any elan or brew shim on PATH.

    `mise exec` already does this when github:leanprover/lean4 is installed; when the inherited PATH still
    resolves lean to a shim that cannot run, ask mise where the pinned copy lives and prepend its bin
    directory. A copy that is not installed is reported by the preflight, never papered over."""
    found = shutil.which("lean", path=BASE_ENV.get("PATH"))
    if found and "/mise/" in found:
        return
    try:
        where = subprocess.run(["mise", "where", "github:leanprover/lean4"], cwd=ROOT, env=BASE_ENV, text=True,
                               stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return
    prefix = Path(where.stdout.strip()) if where.returncode == 0 and where.stdout.strip() else None
    for sub in ("bin", "."):
        if prefix and (prefix / sub / "lean").is_file():
            BASE_ENV["PATH"] = f"{(prefix / sub).resolve()}{os.pathsep}{BASE_ENV.get('PATH', '')}"
            return


def preflight():
    if sys.platform != "darwin":
        fail("macOS is required")
    pin_mise_lean()
    for t in ("odin", "quint", "lean", "otool", "mise"):
        log(f"tool {t}: {tool(t)}")
    ver = run("odin", "version").stdout
    if "dev-2026-12" not in ver:
        fail(f"Odin dev-2026-12 is required, found {ver.strip()}")
    if not RAVEN.is_file() or not os.access(RAVEN, os.X_OK):
        fail('missing bin/raven; run `mise run build:port-raven` first')
    if "0.35.0" not in run("quint", "--version").stdout:
        fail("Quint 0.35.0 is required")
    lean = subprocess.run([tool("lean"), "--version"], cwd=ROOT, env=BASE_ENV, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=60)
    if lean.returncode != 0 or "Lean" not in lean.stdout:
        fail(f"lean at {tool('lean')} does not run ({lean.stdout.strip()!r}). The gate needs the mise-pinned "
             "github:leanprover/lean4 (see mise.toml); install it with `mise install` rather than elan/brew, "
             "so that `mise exec -- lean` resolves to the mise copy ahead of any elan shim")
    if "/mise/" not in tool("lean"):
        log(f"warning: lean is not the mise install ({tool('lean')}); results are only valid for the pinned version")
    run("lean", "--version")
    log(f"seed {SEED}")
    log(f"output {OUT}")


def odin_files(directory, suffix=".odin"):
    return sorted((ROOT / directory).glob(f"*{suffix}"))


def test_names():
    names = []
    for f in odin_files(PKG, "_test.odin"):
        names += re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", f.read_text())
    if not names or len(names) != len(set(names)):
        fail("test names missing or duplicated")
    attrs = sum(len(re.findall(r"@\(test\)", f.read_text())) for f in odin_files(PKG, "_test.odin"))
    if attrs != len(names):
        fail(f"{attrs} @(test) attributes but {len(names)} recognized test procedures")
    return names


def finished(output, what, want=None):
    m = re.search(r"Finished (\d+) tests?", output)
    if not m or int(m.group(1)) == 0:
        fail(f"{what}: no tests ran")
    n = int(m.group(1))
    if re.search(r"\d+ tests? failed", output) and "All tests were successful" not in output:
        fail(f"{what}: failures reported")
    if want is not None and n != want:
        fail(f"{what}: ran {n} tests, expected {want}")
    if re.search(r"skipp", output, re.I):
        fail(f"{what}: skipped tests reported")
    return n


def deps():
    forbid = ("--forbid", "vendor/gekko", "--forbid", "vendor/raven")
    base = (sys.executable, "-B", DEPS)
    coll = ("--collection", "emaki=odin", "--forbid-tests-under", "odin")
    lib = run(*base, PKG, *coll, *forbid, "--forbid", PKG / "replay", "--forbid", PKG / "consumer",
              "--forbid", PKG / "oracle", label="deps library")
    con = run(*base, PKG / "consumer", *coll, *forbid, "--require", PKG, label="deps consumer")
    ora = run(*base, PKG / "oracle", *coll, *forbid, "--require", PKG, label="deps oracle")
    rep = run(*base, PKG / "replay", *coll, "--require", PKG, "--require", "vendor/raven/quint-odin",
              "--forbid", "vendor/gekko", label="deps replay")
    want = {
        "library": (lib, {str(PKG)}),
        "consumer": (con, {str(PKG), str(PKG / "consumer")}),
        "oracle": (ora, {str(PKG), str(PKG / "oracle")}),
        "replay": (rep, {str(PKG), str(PKG / "replay"), "vendor/raven/quint-odin"}),
    }
    for what, (proc, expected) in want.items():
        dirs = {l.strip() for l in proc.stdout.splitlines() if l.strip() and not l.startswith(("exit ", "$ "))}
        if dirs != expected:
            fail(f"deps {what}: local directories {sorted(dirs)} != exactly {sorted(expected)}")
    # The production package imports only base and core.
    for f in odin_files(PKG):
        if f.name.endswith("_test.odin"):
            continue
        for imp in re.findall(r'^import\s+(?:\w+\s+)?"([^"]+)"', f.read_text(), re.M):
            if not imp.startswith(("base:", "core:")):
                fail(f"{f.name}: production import {imp} is not base or core")


def odin_tests():
    names = test_names()
    for target in (PKG, PKG / "consumer", PKG / "replay", PKG / "oracle"):
        extra = ("-no-entry-point",) if target == PKG else ()
        run("odin", "check", target, "-vet", *extra, label=f"check {target.name}")
    for mode, flags in MODES:
        proc = run("odin", "test", PKG, "-vet", *flags, ONE, TRACK, FAIL_BAD, f"-out:{OUT}/tests-{mode}",
                   label=f"tests {mode}")
        n = finished(proc.stdout, f"tests -o:{mode}", len(names))
        log(f"tests -o:{mode}: {n} tests, names {len(names)}")


def build(target, mode_flags, out, *extra):
    # ODIN_TEST_* defines only apply to `odin test`; builds take compiler flags only.
    return run("odin", "build", target, "-vet", *mode_flags, *extra, f"-out:{out}", label=f"build {Path(target).name}")


def only_libsystem(exe):
    lines = run("otool", "-L", exe, label="otool").stdout.splitlines()
    libs = [l.strip().split(" ")[0] for l in lines if l.startswith("\t") or l.startswith(" ")]
    libs = [l for l in libs if l and not l.startswith("exit")]
    if "/usr/lib/libSystem.B.dylib" not in libs or set(libs) != {"/usr/lib/libSystem.B.dylib"}:
        fail(f"{exe} links beyond libSystem: {libs}")


def consumer():
    for mode, flags in MODES:
        exe = OUT / f"consumer-{mode}"
        build(PKG / "consumer", flags, exe)
        proc = run(exe, label=f"consumer {mode}")
        if "consumer: ok" not in proc.stdout:
            fail(f"consumer -o:{mode}: no success line")
        if "consumer: leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"consumer -o:{mode}: no clean tracking allocator report")
        only_libsystem(exe)


# ---------------------------------------------------------------------------------------------
def theorem_names(path):
    text = re.sub(r"/-.*?-/", "", Path(path).read_text(), flags=re.S)
    text = re.sub(r"--[^\n]*", "", text)
    if re.search(r"\bsorry\b|\badmit\b|^\s*axiom\s|native_decide", text, re.M):
        fail(f"{path}: sorry, admit, axiom or native_decide")
    names = re.findall(r"^\s*theorem\s+([A-Za-z_][\w.']*)", text, re.M)
    if not names or len(names) != len(set(names)):
        fail(f"{path}: no theorems or duplicates")
    return names


def lean_env(src_dir, olean, outdir):
    olean.mkdir(parents=True, exist_ok=True)
    outdir.mkdir(parents=True, exist_ok=True)
    return {"RAVEN_TOOL_LEAN": tool("lean"), "RAVEN_LEAN_SRC": str(src_dir), "RAVEN_LEAN_OLEAN": str(olean),
            "RAVEN_LEAN_OUT": str(outdir), "LEAN_PATH": str(olean)}


def lean_prove(lean_file, tag, expect=0):
    src = Path(lean_file).resolve()
    env = lean_env(src.parent, OUT / tag / "olean", OUT / tag / "out")
    return run(RAVEN, "lean", "prove", lean_file, expect=expect, env=env, label=f"raven lean prove {tag}"), env


def lean_and_oracle():
    verified = PKG / "proofs/Verified.lean"
    names = theorem_names(verified)
    _, env = lean_prove(verified, "lean")
    olean = Path(env["LEAN_PATH"])
    run("lean", f"--root={ROOT / PKG / 'proofs'}", "-DwarningAsError=true", "-o", olean / "Verified.olean", verified,
        env=env, label="lean olean")
    audit = OUT / "lean/Axioms.lean"
    audit.write_text("import Verified\n" + "".join(f"#print axioms Emaki.Markup.{n}\n" for n in names))
    out = run("lean", audit, env=env, label="lean axioms").stdout
    reports = re.findall(r"'(Emaki\.Markup\.[\w.']+)' (does not depend on any axioms|depends on axioms: \[([^\]]*)\])", out)
    if {r[0].removeprefix("Emaki.Markup.") for r in reports} != set(names):
        fail("axiom report does not cover exactly the named theorems")
    for name, _, axs in reports:
        used = {a.strip() for a in axs.split(",") if a.strip()}
        if not used <= ALLOWED_AXIOMS:
            fail(f"{name} depends on {sorted(used - ALLOWED_AXIOMS)}")
    log(f"lean: {len(names)} theorems audited")
    vec = run("lean", "--run", PKG / "proofs/Oracle.lean", env=env, label="oracle vectors").stdout
    lines = [l for l in vec.splitlines() if l.split(" ", 1)[0] in FAMILIES]
    families = {l.split(" ", 1)[0] for l in lines}
    if families != set(FAMILIES):
        fail(f"vector families incomplete: {sorted(families)}")
    if len(lines) != len(set(lines)):
        fail("duplicate oracle vectors")
    vectors = OUT / "vectors.txt"
    vectors.write_text("\n".join(lines) + "\n")
    for mode, flags in MODES:
        exe = OUT / f"oracle-{mode}"
        build(PKG / "oracle", flags, exe)
        proc = run(exe, vectors, label=f"oracle {mode}")
        m = re.search(r"oracle: step=(\d+) budget=(\d+) merge=(\d+) lf=(\d+) split=(\d+) doc=(\d+) roman=(\d+) cont=(\d+) attr=(\d+) bad=0", proc.stdout)
        if not m or not all(int(x) > 0 for x in m.groups()) or sum(map(int, m.groups())) != len(lines):
            fail(f"oracle -o:{mode}: not every vector was compared")
    return vectors


# ---------------------------------------------------------------------------------------------
def itf_states(path):
    return json.loads(Path(path).read_text())["states"]


def replay_group(runner, traces, what, need_cov=None):
    if not traces:
        fail(f"{what}: no traces")
    total = 0
    for t in traces:
        states = itf_states(t)
        if len(states) < 2 or states[0]["op"] != "init":
            fail(f"{t}: needs init and at least one step")
        total += len(states)
    proc = run(runner, *traces, label=f"replay {what}")
    m = re.search(r"Replayed (\d+) traces \(markup\) leaks=0 bad_frees=0", proc.stdout)
    c = re.search(r"coverage: (.*)", proc.stdout)
    if "replay: tracker leaks=0 bad_frees=0" not in proc.stdout:
        fail(f"{what}: no clean outer tracking allocator report")
    if not m or int(m.group(1)) != len(traces) or not c:
        fail(f"{what}: replay did not report every trace and a coverage line")
    cov = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", c.group(1))}
    if cov["inits"] != len(traces) or cov["states"] != total or cov["appends"] + cov["resets"] + cov["asserts"] != total - len(traces):
        fail(f"{what}: replay totals {cov} do not match decoded ITF (states {total}, traces {len(traces)})")
    for key in need_cov or ():
        if cov.get(key, 0) <= 0:
            fail(f"{what}: coverage {key} is zero ({cov})")
    log(f"{what}: {len(traces)} traces, {total} states, {cov}")
    return cov


def num(v):
    return int(v["#bigint"]) if isinstance(v, dict) else int(v)


def with_num(v, n):
    return {"#bigint": str(n)} if isinstance(v, dict) else n


def write_variant(trace, name, edit):
    data = json.loads(Path(trace).read_text())
    edit(data["states"])
    path = OUT / "controls/itf" / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data))
    return path


def expect_mismatch(runner, path, step_min, kind, field=None, detail=None):
    proc = run(runner, path, expect=1, label=f"control {path.name}")
    if "replay: tracker leaks=0 bad_frees=0" not in proc.stdout:
        fail(f"{path.name}: mismatch run did not report a clean outer tracking allocator")
    first = proc.stdout.splitlines()
    head = next((l for l in first if " step " in l and " action " in l), "")
    m = re.match(rf"{re.escape(str(path))} step (\d+) action (\S+) kind {kind}$", head)
    if not m or int(m.group(1)) < step_min:
        fail(f"{path.name}: first diagnostic {head!r} is not a {kind} at step >= {step_min}")
    if detail and not re.search(rf"^\s*detail: {re.escape(detail)}", proc.stdout, re.M):
        fail(f"{path.name}: no detail line {detail!r}")
    if field and not re.search(rf"field {re.escape(field)}: expected \S+ actual \S+", proc.stdout):
        fail(f"{path.name}: no field diagnostic for {field}")
    return int(m.group(1))


def pick(traces, pred):
    for t in traces:
        for i, s in enumerate(itf_states(t)):
            if pred(s):
                return t, i
    fail("no trace state satisfies the control precondition")


def quint_and_replay(vectors):
    runners = {}
    for mode, flags in MODES:
        runners[mode] = OUT / f"replay-{mode}"
        build(PKG / "replay", flags, runners[mode], "-vet-packages:main")
    model = (ROOT / MODEL).resolve()
    run(RAVEN, "quint", "check", MODEL, label="raven quint check")
    run("quint", "typecheck", model)
    proc = run("quint", "run", model, "--backend", "rust", "--invariant=safe", "--max-samples=2000", "--max-steps=40",
               f"--seed={SEED}", "--verbosity=1", label="quint safe")
    if "[ok] No violation found" not in proc.stdout:
        fail("Quint did not confirm safe")
    directed = OUT / "directed"
    directed.mkdir()
    run("quint", "test", model, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
        "--out-itf", directed / "{test}.itf.json", label="quint test")
    dtraces = sorted(directed.glob("*.itf.json"))
    got = {p.name.removesuffix(".itf.json") for p in dtraces}
    if got != set(DIRECTED):
        fail(f"directed trace set {sorted(got)} != {sorted(DIRECTED)}")
    # Random traces: Raven simulate in the managed checkout run, 100 traces of 41 states.
    proc = run(RAVEN, "quint", "simulate", model, "safe", "100", "40", SEED, cwd=ROOT, label="raven quint simulate")
    rtraces = reported_traces(proc.stdout, RAVEN_HOME, MANAGED_RUN, SEED, 100)
    if len(rtraces) != 100 or any(len(itf_states(t)) != 41 for t in rtraces):
        fail(f"expected 100 random traces of 41 states, found {len(rtraces)}")
    # Non-vacuity: the seeded traces must differ from each other and must exercise inputs, not only resets.
    shapes = {tuple((s["op"], num(s["a1"])) for s in itf_states(t)) for t in rtraces}
    if len(shapes) < 90:
        fail(f"random traces are not diverse: {len(shapes)} distinct of {len(rtraces)}")
    if sum(1 for t in rtraces for s in itf_states(t) if s["op"] == "append") < 1000:
        fail("random traces contain fewer than 1000 appends")
    regress = sorted((ROOT / PKG / "tests").glob("*.itf.json")) if (ROOT / PKG / "tests").is_dir() else []
    directed_cov = {}
    for mode, _ in MODES:
        directed_cov = replay_group(runners[mode], dtraces, f"directed -o:{mode}",
                                    ["exposed", "suppressed", "typed_close", "untyped_close", "inline_math",
                                     "depth_errors", "resets", "asserts"])
        for k in range(4):
            if directed_cov.get(f"mode{k}", 0) <= 0:
                fail(f"directed coverage: mode {k} never reached")
        replay_group(runners[mode], rtraces, f"random -o:{mode}", ["exposed", "suppressed", "typed_close", "resets"])
        if regress:
            replay_group(runners[mode], regress, f"regression -o:{mode}")
    (OUT / "seed.txt").write_text(f"seed={SEED}\n")
    witnesses = re.findall(r"^\s*val (no_\w+)\s*(?::[^=\n]+)?=", (ROOT / MODEL).read_text(), re.M)
    if not witnesses:
        fail("no reachability witnesses in the model")
    for name in witnesses:
        w = run("quint", "run", model, "--backend", "rust", f"--invariant={name}", "--max-samples=3000",
                "--max-steps=40", f"--seed={SEED}", "--verbosity=1", expect=1, label=f"witness {name}")
        if "[violation]" not in w.stdout:
            fail(f"witness {name} was not reached")
    return runners, dtraces, rtraces, model


# ---------------------------------------------------------------------------------------------
def controls(vectors, runners, dtraces, rtraces, model):
    traces = dtraces + rtraces
    # --- oracle line
    lines = vectors.read_text().splitlines()
    ctl = OUT / "controls/oracle"
    ctl.mkdir(parents=True)

    # One tampered vector per family; the field index is the expected value the production
    # helper is compared with and `why` is the label oracle/main.odin prints for it.
    def bump(parts, k):
        parts[k] = str(int(parts[k]) + 1)

    def flip(parts, k):
        parts[k] = "1" if parts[k] == "0" else "0"

    families = (
        ("step", "step_width", lambda p: bump(p, 5)),
        ("budget", "admit", lambda p: flip(p, 4)),
        ("merge", "piece_merges", lambda p: flip(p, 4)),
        ("lf", "lf_count", lambda p: bump(p, 2)),
        ("split", "split total", lambda p: bump(p, 2)),
        ("doc", "anchor", lambda p: bump(p, 2)),
        ("roman", "roman_value", lambda p: bump(p, 2)),
        ("cont", "list_continues", lambda p: flip(p, 7)),
        ("attr", "attr_step", lambda p: bump(p, 3)),
    )
    for family, why, edit in families:
        idx = next(i for i, l in enumerate(lines) if l.startswith(family + " ") and
                   (family != "lf" or l.split()[2] != "0"))
        parts = lines[idx].split()
        edit(parts)
        tampered = " ".join(parts)
        bad = list(lines)
        bad[idx] = tampered
        path = ctl / f"{family}.txt"
        path.write_text("\n".join(bad) + "\n")
        for mode, _ in MODES:
            proc = run(OUT / f"oracle-{mode}", path, expect=1, label=f"control oracle {family} {mode}")
            if f"oracle: MISMATCH ({why}): {tampered}" not in proc.stdout:  # run() merges stderr into stdout
                fail(f"oracle control did not name the tampered {family} vector")
            if "bad=1" not in proc.stdout:
                fail(f"oracle control {family} -o:{mode}: expected exactly one bad vector")
    # --- ITF target, request line and input token, in every selected mode
    t_tg, i_tg = pick(traces, lambda s: len(s["m"]["tg"]) > 0)
    t_rq, i_rq = pick(traces, lambda s: len(s["m"]["reqs"]) > 0)
    t_in, i_in = None, None
    for t in traces:  # an exposed image: the model's target list grows at this very append
        st = itf_states(t)
        for i in range(1, len(st)):
            if st[i]["op"] == "append" and num(st[i]["a1"]) == 2 and len(st[i]["m"]["tg"]) > len(st[i - 1]["m"]["tg"]):
                t_in, i_in = t, i
                break
        if t_in:
            break
    if t_in is None:
        fail("no trace exposes image A for the input-token control")

    def flip_target(states):
        s = states[i_tg]["m"]
        s["tg"][0] = with_num(s["tg"][0], 1 - num(s["tg"][0]))

    def bump_line(states):
        r = states[i_rq]["m"]["reqs"][0]
        r["ln"] = with_num(r["ln"], num(r["ln"]) + 1)

    def swap_token(states):
        states[i_in]["a1"] = with_num(states[i_in]["a1"], 1)

    def drop_m(states):
        del states[-1]["m"]

    bad_tg = write_variant(t_tg, "target.itf.json", flip_target)
    bad_rq = write_variant(t_rq, "request-line.itf.json", bump_line)
    bad_in = write_variant(t_in, "input-token.itf.json", swap_token)
    bad_dec = write_variant(t_tg, "malformed.itf.json", drop_m)
    for mode, _ in MODES:
        r = runners[mode]
        expect_mismatch(r, bad_tg, i_tg, "STATE_MISMATCH", "targets[0]")
        expect_mismatch(r, bad_rq, i_rq, "STATE_MISMATCH", "requests[0]/line")
        expect_mismatch(r, bad_in, i_in, "STATE_MISMATCH")
        # The decoder parses the whole file before replay: a dropped field is DECODE at step 0, naming the field.
        expect_mismatch(r, bad_dec, 0, "DECODE", detail="Missing_Field: m")
    # shrink one deterministic failure to its shortest failing prefix
    shrunk = OUT / "controls/itf/target-shrunk.itf.json"
    run(RAVEN, "quint", "shrink", bad_tg, shrunk, "--runner", runners["none"], label="shrink")
    if len(itf_states(shrunk)) != i_tg + 1:
        fail("shrink did not keep the shortest failing prefix")
    expect_mismatch(runners["none"], shrunk, i_tg, "STATE_MISMATCH", "targets[0]")
    # --- false theorem
    lean_dir = OUT / "controls/lean"
    lean_dir.mkdir(parents=True)
    src = (ROOT / PKG / "proofs/Verified.lean").read_text()
    copy = lean_dir / "Verified.lean"
    lean_prove(copy_text(copy, src), "controls/lean-baseline")
    false_line = src.count("\n") + 2
    copy.write_text(src + "\ntheorem Emaki.Markup.false_advance_zero : Emaki.Markup.stepWidth 0 1 1 1 = 0 := by decide\n")
    proc, _ = lean_prove(copy, "controls/lean-false", expect=None)
    if "false_advance_zero" not in proc.stdout and f"Verified.lean:{false_line}" not in proc.stdout:
        fail("false theorem control failed without naming the appended theorem")
    if f"Verified.lean:{false_line}" not in proc.stdout:
        fail(f"false theorem control did not report line {false_line}")
    # The failure must be Lean refusing the false statement, not a typo or an unknown name in the control.
    if re.search(r"unknown (identifier|constant)|unexpected token|expected '", proc.stdout):
        fail("false theorem control failed to elaborate instead of failing to prove")
    if not re.search(r"decide|evaluates to .?false|failed", proc.stdout, re.I):
        fail("false theorem control did not report a failed decision")
    # --- Quint conjunction
    qdir = OUT / "controls/quint"
    qdir.mkdir(parents=True)
    qsrc = (ROOT / MODEL).read_text()
    needle = "  val safe = and {\n"
    if qsrc.count(needle) != 1:
        fail("cannot locate the safe invariant for the conjunction control")
    qcopy = qdir / "markup.qnt"
    qcopy.write_text(qsrc.replace(needle, needle + "    m.tg.length() == 0,\n"))
    run("quint", "typecheck", qcopy, cwd=qdir, label="control quint typecheck")
    itf = qdir / "witness.itf.json"
    proc = run("quint", "run", qcopy, "--backend", "rust", "--invariant=safe", "--max-samples=2000", "--max-steps=40",
               f"--seed={SEED}", "--out-itf", itf, "--verbosity=1", expect=1, cwd=qdir, label="control quint violation")
    if "[violation]" not in proc.stdout:
        fail("conjunction control did not report an invariant violation")
    states = itf_states(itf)
    first = next((i for i, s in enumerate(states) if s["m"]["tg"]), None)
    if first is None or first != len(states) - 1 or any(s["m"]["tg"] for s in states[:first]):
        fail("violating witness does not end at the first state with a visible target")
    for mode, _ in MODES:  # the original projection and original safe conditions hold on the same inputs
        replay_group(runners[mode], [itf], f"control witness replay -o:{mode}")
    run("quint", "run", model, "--backend", "rust", "--invariant=safe", "--max-samples=500", "--max-steps=40",
        f"--seed={SEED}", "--verbosity=1", label="original safe after control")
    # --- leak control
    leak_control()


def copy_text(path, text):
    path.write_text(text)
    return path


LEAK_TEST = '''#+test
package leak_probe

import "core:testing"
import markup "emaki:markup"

@(test)
parse_then_%s :: proc(t: ^testing.T) {
	d, err := markup.parse("some prose\\n", context.allocator)
	testing.expect_value(t, err, markup.Error.None)
	testing.expect(t, len(markup.blocks(&d)) == 1)
	%s
}
'''


def leak_control():
    base = OUT / "controls/leak"
    for variant, body, expect in (("clean", "markup.destroy(&d)", 0), ("leaky", "_ = d", 1)):
        d = base / variant
        d.mkdir(parents=True)
        (d / "leak_test.odin").write_text(LEAK_TEST % (variant, body))
    for mode, flags in MODES:
        common = ("-collection:emaki=odin", "-vet", *flags, ONE, TRACK, FAIL_BAD)
        run("odin", "test", base / "clean", *common, f"-out:{OUT}/leak-clean-{mode}", label=f"leak clean {mode}")
        proc = run("odin", "test", base / "leaky", *common, f"-out:{OUT}/leak-leaky-{mode}", expect=1,
                   label=f"leak leaky {mode}")
        # Odin words the report as bytes, `b` or a binary unit depending on the runner version.
        sizes = [int(x) for x in re.findall(r"(\d+)\s*(?:bytes|[kmg]?i?b)\b", proc.stdout, re.I)]
        if "parse_then_leaky" not in proc.stdout or not re.search(r"leak", proc.stdout, re.I) \
                or not sizes or max(sizes) <= 0:
            fail(f"leak control -o:{mode}: no leak diagnostic naming the test with outstanding bytes")


# ---------------------------------------------------------------------------------------------
def djot_differential():
    """Frozen pinned Rust observations against production. Never runs Rust or writes expectations.

    Runs last so a missing or failing differential does not hide the evidence of the other checks."""
    sys.path.insert(0, str(ROOT / "tests/markup_djot"))
    import compare

    compare.validate_manifest()
    cases = OUT / "djot-cases.txt"
    cases.write_text(compare.case_lines())
    dumps = {}
    for mode, flags in MODES:
        exe = OUT / f"djot-dump-{mode}"
        build(Path("tests/markup_djot/dump"), flags, exe, "-collection:emaki=odin")
        proc = run(exe, cases, label=f"djot dump {mode}")
        if "# leaks=0 bad_frees=0" not in proc.stdout:
            fail(f"djot dump -o:{mode}: no clean tracking allocator report")
        try:
            records = compare.parse_records(proc.stdout)
            compare.check_inventory(records, f"dump -o:{mode}")
        except compare.Failure as error:
            fail(str(error))
        dumps[mode] = records
        problems = compare.check_contracts(records)
        if problems:
            fail(f"djot contract -o:{mode}:\n" + "\n".join(problems))
    try:
        reference, data, pins = compare.load_reference()
        for mode, records in dumps.items():
            problems = compare.compare(reference, records)
            if problems:
                fail(f"djot differential -o:{mode}:\n" + "\n".join(problems))
            tampered = compare.controls(reference, data, pins, records)
            strict, divergent = compare.counts()
            log(f"djot -o:{mode}: {strict} strict cases, {divergent} divergence cases, {tampered} controls")
    except compare.Failure as error:
        fail(f"djot differential: {error}")


def main():
    log(f"artifacts {OUT}")
    log(f"run dir {RUN_DIR}")
    status = "FAILED"
    try:
        preflight()
        deps()
        odin_tests()
        consumer()
        vectors = lean_and_oracle()
        runners, dtraces, rtraces, model = quint_and_replay(vectors)
        controls(vectors, runners, dtraces, rtraces, model)
        djot_differential()
        status = "PASSED"
    finally:
        manifest = {"status": status, "log": str(LOG), "out": str(OUT), "seed": SEED, "commands": len(COMMANDS)}
        (EVIDENCE / "child-result.json").write_text(json.dumps({**manifest, "detail": COMMANDS}, indent=1))
        log("manifest " + json.dumps(manifest))
    log("ALL CHECKS PASSED")


if __name__ == "__main__":
    main()
