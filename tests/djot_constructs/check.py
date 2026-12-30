"""Gate for the Djot constructs added to odin/markup. See docs/migration/emaki-djot-constructs.md.

    python3 -B tests/djot_constructs/check.py OUT

Runs the external consumer tests and the frozen Rust differential in both build modes, then
builds mutated copies of odin/markup and requires each to fail at its named case and field.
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
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_modes  # noqa: E402
import check_jobs  # noqa: E402

DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
MODES = check_modes.modes()
NEW_FAMILIES = {"delimiters": 18, "autolinks": 15, "headings": 22, "footnotes": 16}

# name, file, exact source text (must occur once), replacement, case, field that must differ
MUTATIONS = (
    ("renumber", "scan.odin", "p.lists[top.list].start = top.first.value", "_ = top.first.value",
     "lists_roman_becomes_alpha", "block.0.marker"),
    ("last_definition", "links.odin", "if p.defs[mid].label <= label {", "if p.defs[mid].label < label {",
     "links_ref_last_wins", "block.0.run.0.href"),
    ("definition_interrupts", "scan.odin",
     "return !(len(p.frames) > 0 && ind <= p.frames[len(p.frames) - 1].marker_col)", "return false",
     "links_def_in_text", "block.0.text"),
    ("heading_level", "scan.odin", "cnt == p.g.hashes", "cnt != p.g.hashes", "headings_same_level", "blocks"),
    ("right_colon", "emit.odin", "if hi > lo && s[hi - 1] == ':' {", "if false {",
     "tables_align_right_short", "blocks"),
    ("autolink_scheme", "inline.odin", "return j, is_url", "return j, is_url || j > i",
     "autolinks_plain_tag", "block.0.run.0.href"),
)


def run(argv, log, expect=0):
    proc = check_jobs.run_limited([str(a) for a in argv], units=check_jobs.command_units(argv), cwd=ROOT, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=600)
    log.write_text("$ " + " ".join(map(str, argv)) + "\n" + proc.stdout + f"\nexit {proc.returncode}\n")
    if proc.returncode != expect:
        raise SystemExit(f"status {proc.returncode}, expected {expect}, log {log}\n{proc.stdout[-4000:]}")
    return proc.stdout


def dump(out, name, collection, mode):
    exe = out / f"dump-{name}"
    run(["odin", "build", "tests/markup_djot/dump", f"-collection:emaki={collection}", "-vet", f"-o:{mode}",
         f"-out:{exe}"], out / f"build-{name}.log")
    text = run([exe, out / "cases.txt"], out / f"dump-{name}.log")
    if "# leaks=0 bad_frees=0" not in text:
        raise SystemExit(f"{name}: no clean allocator report")
    records = compare.parse_records(text)
    compare.check_inventory(records, name)
    return records


def consumer(out, mode):
    names = re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", (ROOT / "tests/djot_constructs/constructs_test.odin").read_text())
    if len(names) < 8 or len(names) != len(set(names)):
        raise SystemExit(f"consumer tests missing or duplicated: {names}")
    text = run(["odin", "test", "tests/djot_constructs", "-collection:emaki=odin", "-vet", f"-o:{mode}",
                "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1",
                f"-out:{out / ('consumer-' + mode)}"], out / f"consumer-{mode}.log")
    if f"Finished {len(names)} tests" not in text:
        raise SystemExit(f"consumer -o:{mode}: did not finish {len(names)} tests")
    return len(names)


def differential(out, mode, reference):
    records = dump(out, mode, "odin", mode)
    problems = compare.compare(reference, records)
    if problems:
        raise SystemExit(f"differential -o:{mode}:\n" + "\n".join(problems))


def mutation(out, item, reference):
    name, file, old, new, case, field = item
    copy = out / f"mutation-{name}/odin"
    shutil.copytree(ROOT / "odin/markup", copy / "markup")
    path = copy / "markup" / file
    source = path.read_text()
    if source.count(old) != 1:
        raise SystemExit(f"mutation {name}: the anchor occurs {source.count(old)} times in {file}")
    path.write_text(source.replace(old, new))
    problems = compare.compare(reference, dump(out, f"mutation-{name}", copy, "none"))
    if not any(p.startswith(f"{case} {field}:") for p in problems):
        raise SystemExit(f"mutation {name} did not fail at {case} {field}: {problems[:10]}")
    return name


def main():
    enabled = fault_controls.wanted("verify:djot-constructs", [(name, Path("odin/markup") / file, old) for name, file, old, *_ in MUTATIONS])
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True)
    compare.validate_manifest()
    for family, least in NEW_FAMILIES.items():
        count = sum(c["family"] == family and c["class"] == "strict" for c in compare.manifest.CASES)
        if count < least:
            raise SystemExit(f"family {family} has {count} strict cases, expected at least {least}")
    reference, _, _ = compare.load_reference()
    (out / "cases.txt").write_text(compare.case_lines())
    run(["mise", "exec", "--", "python", "-B", DEPS, "odin/markup", "--collection", "emaki=odin", "--forbid", "vendor/gekko",
         "--forbid", "vendor/raven", "--forbid-tests-under", "odin"], out / "deps.log")
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        tests = [pool.submit(consumer, out, mode) for mode in MODES]
        parity = [pool.submit(differential, out, mode, reference) for mode in MODES]
        # Controls count only after the unmodified package passed.
        for job in parity:
            job.result()
        ran = [job.result() for job in tests]
        caught = list(pool.map(lambda item: mutation(out, item, reference), MUTATIONS if enabled else ()))
    strict, divergent = compare.counts()
    print(f"djot constructs: {strict} strict and {divergent} divergence cases in {len(MODES)} modes, "
          f"{ran[0]} consumer tests per mode, mutations caught: {', '.join(caught)}")


if __name__ == "__main__":
    try:
        main()
    except compare.Failure as error:
        raise SystemExit(str(error))
