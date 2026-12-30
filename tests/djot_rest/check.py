"""Gate for slice emaki-djot-rest. See docs/migration/emaki-djot-rest.md.

    python3 -B tests/djot_rest/check.py OUT

Runs the external consumer tests in every build mode, requires the strict cases of the slice in
the frozen Rust differential, replays odin/markup/blocks.qnt on the production parser and then
builds mutated copies of odin/markup, each of which must fail at its named case or trace.
Never runs Rust, writes an expectation or edits a tracked file.
"""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests/markup_djot"))
import compare  # noqa: E402
sys.path.append(str(ROOT / "scripts"))
import fault_controls
import check_modes  # noqa: E402
import check_jobs  # noqa: E402

MODES = check_modes.modes()
LEAST = {"raw": 21, "braced": 27, "attributes": 38, "divs": 24, "identifiers": 33}
MODEL = ROOT / "odin/markup/blocks.qnt"
DIRECTED = ("nestedCloseTest", "openTextTest", "itemScopeTest", "quoteScopeTest", "idTest", "setLineTest", "depthTest")
SEED = "12345"

# name, file, exact source text (must occur once), replacement, case, field that must differ
MUTATIONS = (
    ("raw_keeps_code", "inline.odin", "p.toks[len(p.toks) - 1].kind = .Raw", "_ = 0",
     "raw_html", "block.0.run.1.style"),
    ("braced_plain_closer", "inline.odin", "return i if at > from else -1", "return i",
     "braced_empty_set", "block.0.text"),
    ("invalid_set_accepted", "attributes.odin", "else .Space if space else .Done if c == '}' else .Invalid",
     "else .Space if space else .Done if c == '}' else .Name",
     "attributes_two_classes", "block.0.text"),
    ("first_heading_wins", "headings.odin", "<= label {", "< label {",
     "identifiers_repeated", "block.3.run.0.href"),
    ("number_reused", "headings.odin", "if id not_in used {", "if true {",
     "identifiers_taken_number", "block.3.run.0.href"),
    ("delimiter_needs_dash", "rows.odin", "if !delimiter_cell(src[cell.lo:cell.hi]) {",
     "if !delimiter_cell(src[cell.lo:cell.hi]) || i > lo + 1 {", "tables_wide_delimiter", "blocks"),
)
# The same for the model replay: the div closer ignores its length, a set keeps no position.
REPLAY_MUTATIONS = (
    ("closer_ignores_length", "divs.odin", "if d.qd == qd && d.cnt <= cnt {", "if d.qd == qd {"),
    ("id_survives_blank", "scan.odin", "\t\tp.attrs = {}\n\t\tsettle_divs", "\t\tp.attrs.on = false\n\t\tsettle_divs"),
)


def run(argv, log, expect=0, env=None):
    proc = check_jobs.run_limited([str(a) for a in argv], units=check_jobs.command_units(argv), cwd=ROOT, text=True, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=1800, env=env)
    log.write_text("$ " + " ".join(map(str, argv)) + "\n" + proc.stdout + f"\nexit {proc.returncode}\n")
    if (proc.returncode == 0) != (expect == 0):
        raise SystemExit(f"status {proc.returncode}, expected {expect}, log {log}\n{proc.stdout[-4000:]}")
    return proc.stdout


def consumer(out, mode):
    names = re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", (ROOT / "tests/djot_rest/rest_test.odin").read_text())
    if len(names) < 9 or len(names) != len(set(names)):
        raise SystemExit(f"consumer tests missing or duplicated: {names}")
    text = run(["odin", "test", "tests/djot_rest", "-collection:emaki=odin", "-vet", f"-o:{mode}",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{out / ('consumer-' + mode)}"],
               out / f"consumer-{mode}.log")
    if f"Finished {len(names)} tests" not in text:
        raise SystemExit(f"consumer -o:{mode}: did not finish {len(names)} tests")
    return len(names)


def dump(out, name, collection, mode):
    exe = out / f"dump-{name}"
    run(["odin", "build", "tests/markup_djot/dump", f"-collection:emaki={collection}", "-vet", f"-o:{mode}",
         f"-out:{exe}"], out / f"build-{name}.log")
    text = run([exe, out / "cases.txt"], out / f"dump-{name}.log")
    if "# leaks=0 bad_frees=0" not in text:
        raise SystemExit(f"{name}: no clean allocator report")
    return compare.parse_records(text)


def differential(out, mode, reference):
    records = dump(out, mode, "odin", mode)
    compare.check_inventory(records, mode)
    problems = compare.compare(reference, records)
    if problems:
        raise SystemExit(f"differential -o:{mode}:\n" + "\n".join(problems))


def runner(out, name, tree):
    exe = out / f"replay-{name}"
    run(["odin", "build", tree / "odin/markup/blocks_replay", "-vet", "-vet-packages:main", "-o:none", f"-out:{exe}"],
        out / f"replay-build-{name}.log")
    return exe


def model(out):
    """Proves nothing: searches the invariants, reaches each witness, writes the traces."""
    traces = out / "traces"
    traces.mkdir()
    run(["quint", "typecheck", MODEL], out / "typecheck.log")
    text = run(["quint", "test", MODEL, "--match", "Test$", "--backend", "rust", f"--seed={SEED}",
                "--out-itf", traces / "d-{test}.itf.json"], out / "directed.log")
    if f"{len(DIRECTED)} passing" not in text:
        raise SystemExit("the directed tests did not all pass")
    base = ["quint", "run", MODEL, "--backend", "rust", "--max-steps=40", f"--seed={SEED}", "--verbosity=1"]
    witnesses = re.findall(r"^  val (no_\w+) =", MODEL.read_text(), re.M)
    if len(witnesses) != 6:
        raise SystemExit(f"witnesses changed: {witnesses}")
    jobs = [([*base, "--invariant=safe", "--max-samples=300", "--n-traces=300",
              "--out-itf", traces / "r-{seq}.itf.json"], 0, "simulate")]
    jobs += [([*base, f"--invariant={w}", "--max-samples=3000"], 1, w) for w in witnesses]
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        texts = list(pool.map(lambda j: run(j[0], out / f"{j[2]}.log", j[1]), jobs))
    for (_, _, name), text in zip(jobs[1:], texts[1:]):
        if "[violation]" not in text:
            raise SystemExit(f"witness {name} was not reached")
    found = sorted(traces.glob("*.itf.json"))
    if len(found) != len(DIRECTED) + 300:
        raise SystemExit(f"{len(found)} traces")
    return found


def replay(out, traces):
    text = run([runner(out, "clean", ROOT), *traces], out / "replay.log")
    line = re.search(r"^coverage: (.*)$", text, re.M)
    numbers = [int(n) for n in re.findall(r"\d+", line[1])] if line else [0]
    if min(numbers) == 0 or "tracker leaks=0 bad_frees=0" not in text:
        raise SystemExit(f"replay without coverage: {line and line[0]}")


def changed_tree(out, item):
    name, file, old, new = item[:4]
    tree = out / f"mutation-{name}"
    shutil.copytree(ROOT / "odin/markup", tree / "odin/markup")
    path = tree / "odin/markup" / file
    source = path.read_text()
    if source.count(old) != 1:
        raise SystemExit(f"mutation {name}: the anchor occurs {source.count(old)} times in {file}")
    path.write_text(source.replace(old, new))
    return tree


def mutation(out, item, reference):
    name, case, field = item[0], item[4], item[5]
    tree = changed_tree(out, item)
    problems = compare.compare(reference, dump(out, f"mutation-{name}", tree / "odin", "none"))
    if not any(p.startswith(f"{case} {field}:") for p in problems):
        raise SystemExit(f"mutation {name} did not fail at {case} {field}: {problems[:10]}")
    return name


def replay_mutation(out, item, traces):
    tree = changed_tree(out, item)
    (tree / "vendor/raven").mkdir(parents=True)
    shutil.copytree(ROOT / "vendor/raven/quint-odin", tree / "vendor/raven/quint-odin")
    text = run([runner(out, item[0], tree), *traces], out / f"replay-{item[0]}.log", expect=1)
    if "kind " not in text:
        raise SystemExit(f"mutation {item[0]} failed without a divergence:\n{text[-2000:]}")
    return item[0]


def main():
    enabled = fault_controls.wanted("verify:djot-rest", [(row[0], Path("odin/markup") / row[1], row[2]) for row in (*MUTATIONS, *REPLAY_MUTATIONS)])
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True)
    compare.validate_manifest()
    for family, least in LEAST.items():
        count = sum(c["family"] == family and c["class"] == "strict" for c in compare.manifest.CASES)
        if count < least:
            raise SystemExit(f"family {family} has {count} strict cases, expected at least {least}")
    reference, _, _ = compare.load_reference()
    (out / "cases.txt").write_text(compare.case_lines())
    # The model runs its own three searches, so it goes before the pool: three workers at most.
    traces = model(out)
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        tests = [pool.submit(consumer, out, mode) for mode in MODES]
        parity = [pool.submit(differential, out, mode, reference) for mode in MODES]
        # Controls count only after the unmodified package passed.
        for job in parity:
            job.result()
        ran = [job.result() for job in tests]
        replay(out, traces)
        caught = [pool.submit(mutation, out, m, reference) for m in MUTATIONS] if enabled else []
        if enabled:
            caught += [pool.submit(replay_mutation, out, m, traces) for m in REPLAY_MUTATIONS]
        names = [job.result() for job in caught]
    strict, divergent = compare.counts()
    print(f"djot rest: {strict} strict and {divergent} divergence cases in {len(MODES)} modes, {ran[0]} consumer "
          f"tests per mode, {len(traces)} traces replayed, mutations caught: {', '.join(names)}")


if __name__ == "__main__":
    try:
        main()
    except compare.Failure as error:
        raise SystemExit(str(error))
