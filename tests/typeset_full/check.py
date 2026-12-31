#!/usr/bin/env python3
"""Gate of `mise run verify:typeset-full`: the full Typst and LaTeX slice.

Renders every corpus document through the public typeset package and compares
the pages, by size and SHA-256 of "W H\\n" plus RGBA8, with expected.tsv:

  rust            the frozen Rust version's pages (recorded/rust-digests.tsv)
  authored FILE   a hand-written Typst file, compiled here, where Rust was wrong
  native          the same Typst source compiled here, where Rust refused it
  refused R L C T no page, with this reason, place and message

Both compiles run under the profile of odin/typeset/confine.odin. It then runs
the confinement and reason tests and thirteen mutation controls on copies.
No window is shown and no network is used.
"""
import concurrent.futures
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "tests/typeset_full"
PKG = Path("odin/typeset")
TREES = ("odin/markup", "odin/markup_cache", "odin/typeset", "vendor/gekko/spawn_attrs", "tests/typeset_full/render")
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import check_modes  # noqa: E402
import check_jobs  # noqa: E402
sys.path.append(str(HERE.parent))
import recorded  # noqa: E402

MODES = check_modes.select(("none", ("-o:none", "-debug")), ("speed", ("-o:speed",)))
COMPILER_VERSION = "0.15.1"
WORKERS = check_jobs.workers()
TIME_LIMIT = 1800
W3 = "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc"
W3_SHA256 = "833776a6fd68e2c71c0c52fd8041195bd3d0a336cdb278170b7ad71c7e1b3475"
COVERAGE_SHA256 = "78fb22ed7a6877bcdb5c12c01bc86489188c5244ed6bb884abc04f5e556677d2"
JAPANESE = re.compile("[\u3040-\u30ff\u3400-\u9fff\uff00-\uffef]")
MIN_TYPST, MIN_LATEX = 40, 20
TEST_FILES = ("confine_test.odin", "reason_test.odin")

# (name, file, old, new, detector). The detector is a test of the package, or a
# corpus document whose row must no longer hold.
MUTANTS = (
    ("read-anywhere", "confine.odin", '(allow file-read* (literal "/")', '(allow file-read* (subpath "/")',
     "a_symlink_out_of_the_job_is_denied_by_the_profile"),
    ("loopback", "confine.odin", "(deny default)\n",
     '(deny default)\n(allow network-outbound (remote ip "localhost:*"))\n', "a_package_import_reaches_no_network"),
    ("fork", "confine.odin", "(deny default)\n", "(deny default)\n(allow process-fork)\n",
     "the_profile_denies_a_second_process"),
    ("write-job", "confine.odin", '(subpath (param "OUT")))', '(subpath (param "JOB")))',
     "the_profile_allows_writes_only_to_the_page_directory"),
    ("root-job", "run.odin", '"--root", doc,', '"--root", jobdir,', "the_root_holds_only_the_document"),
    ("no-memory", "run.odin", "if bytes > memory_limit {", "if false && bytes > memory_limit {",
     "a_doubling_array_is_stopped_by_the_memory_limit"),
    ("many-pages", "collect.odin", "too_many ||= total > MAX_PAGES", "too_many ||= false",
     "page_and_pixel_limits_decide_long_documents"),
    ("no-output-limit", "run.odin", "if total > limit {", "if false && total > limit {",
     "output_beyond_its_limit_stops_the_job"),
    ("no-japanese-font", "coverage.odin", "choice.link[0] = maps[0].present", "choice.link[0] = false",
     "ja_text.typ"),
    ("header-lines", "source.odin", "l := line - HEADER_LINES", "l := line", "type_err.typ"),
    ("phi", "latex_math.odin", '{"phi", "phi.alt"}', '{"phi", "phi"}', "greek.tex"),
    ("slash-fraction", "latex_math.odin", 'math_tok(m, .Symbol, "\\\\/")', 'math_tok(m, .Op, "/")', "slashfrac.tex"),
    ("no-settle", "diagnostic.odin", "settle_detail :: proc(d: ^Detail, o: Outcome_Info) {\n",
     "settle_detail :: proc(d: ^Detail, o: Outcome_Info) {\n\tif d != nil {\n\t\treturn\n\t}\n",
     "every_result_without_pages_has_a_reason"),
)


class Failed(Exception):
    pass


def run(argv, cwd=ROOT, env=None, expect=0):
    """Runs one foreground command and returns its output. expect None: any status."""
    argv = [str(a) for a in argv]
    try:
        proc = check_jobs.run_limited(argv, units=check_jobs.command_units(argv), cwd=cwd, env=env, text=True, errors="replace",
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=TIME_LIMIT)
    except (OSError, subprocess.TimeoutExpired) as e:
        raise Failed(f"{argv[0]}: {e}") from None
    if expect is not None and proc.returncode != expect:
        raise Failed(f"status {proc.returncode} of {' '.join(argv[:6])} ...\n{proc.stdout[-4000:]}")
    return proc


def constant(pattern, name):
    found = re.search(pattern, (ROOT / PKG / name).read_text(), re.S)
    if not found:
        raise Failed(f"{name} has no {pattern!r}")
    return found.group(1)


def test_names():
    names = []
    for f in TEST_FILES:
        names += re.findall(r"@\(test\)\n(\w+) ::", (ROOT / PKG / f).read_text())
    return names


def rows():
    digests = {}
    for line in recorded.load(HERE / "recorded", "rust-digests.tsv").decode().splitlines():
        name, pages = line.split("\t")
        digests[name] = [] if pages == "-" else pages.split()
    out = []
    for line in (HERE / "expected.tsv").read_text().splitlines():
        name, kind, *rest = line.split("\t")
        notices = []
        while "notice" in rest:
            at = rest.index("notice")
            notices.append("notice " + " ".join(rest[at + 1:at + 4]))
            del rest[at:at + 4]
        out.append((name, kind, rest, notices))
    listed = [r[0] for r in out]
    present = sorted(p.name for p in (HERE / "corpus").iterdir())
    if sorted(listed) != present:
        raise Failed(f"expected.tsv and corpus differ: {sorted(set(listed) ^ set(present))}")
    return out, digests


def reference_source(text):
    """The header of the page rule (design, section 5) over hand-written or original Typst."""
    body = text.strip(" \t\r\n")
    size, lines = len(body.encode()), body.count("\n") + 1
    width = "auto" if body.startswith("$ ") and body.endswith(" $") else "480pt"
    height = "720pt" if size > 3000 or lines > 60 else "auto"
    return f"#set page(width: {width}, height: {height}, margin: 14pt)\n#set text(size: 14pt)\n{body}"


class Env:
    def __init__(self, run_dir, typst):
        self.run_dir, self.typst = run_dir, typst
        self.profile = constant(r"PROFILE :: `(.*?)`", "confine.odin")
        self.fonts = re.findall(r'"([^"]+)"', constant(r"DEFAULT_FONTS := \[FONT_COUNT\]string \{(.*?)\}", "coverage.odin"))

    def direct(self, render, text, tag):
        """Compiles Typst under the package's profile and returns the page lines."""
        job = self.run_dir / "direct" / tag
        for d in ("doc", "out", "fonts", "pkg", "pkgcache"):
            (job / d).mkdir(parents=True)
        job = job.resolve()
        (job / "doc/main.typ").write_text(reference_source(text))
        defines = [f"EXE={self.typst}", f"JOB={job}", f"OUT={job}/out"]
        for i, font in enumerate(self.fonts):
            real = "/dev/null"
            if Path(font).is_file():
                real = os.path.realpath(font)
                (job / f"fonts/{i}.ttc").symlink_to(real)
            defines.append(f"FONT{i}={real}")
        argv = ["/usr/bin/sandbox-exec"]
        for d in defines:
            argv += ["-D", d]
        argv += ["-p", self.profile, self.typst, "compile", "--root", job / "doc", "--package-path", job / "pkg",
                 "--package-cache-path", job / "pkgcache", "--ignore-system-fonts", "--font-path", job / "fonts",
                 "--creation-timestamp", "0", "--diagnostic-format", "short", "--format", "png", "--ppi", "144",
                 "--pages", "1-32", "-j", "1", "main.typ", f"{job}/out/page-{{p}}-of-{{t}}.png"]
        child = {"HOME": str(job), "TMPDIR": str(job), "LC_ALL": "C", "NO_COLOR": "1",
                 "HTTPS_PROXY": "http://127.0.0.1:9", "https_proxy": "http://127.0.0.1:9",
                 "ALL_PROXY": "http://127.0.0.1:9"}
        run(argv, cwd=job / "doc", env=child)
        pages = sorted((job / "out").iterdir(), key=lambda p: int(p.stem.split("-")[1]))
        if not pages:
            raise Failed(f"the reference compile of {tag} drew nothing")
        return run([render, "--digest", *pages]).stdout.splitlines()


def judge(env, render, scratch, row, digests, pinned_w3, tag):
    """Renders one document. Returns (holds, one line)."""
    name, kind, rest, notices = row
    source = HERE / "corpus" / name
    out = run([render, env.typst, scratch, source]).stdout.splitlines()
    if not out or not out[0].startswith("result "):
        return False, f"{name}: no result: {out[:3]}"
    fields = out[0].split(" ", 6)
    status, reason, line, column = fields[1:5]
    message = fields[6] if len(fields) > 6 else ""
    pages = [x for x in out if x.startswith("page ")]
    got_notices = [x for x in out if x.startswith("notice ")]
    if got_notices != notices:
        return False, f"{name}: notices {got_notices}, expected {notices}"
    if kind == "refused":
        want = (rest + [""])[:4]
        got = [reason, line, column, message]
        ok = not pages and status != "Pages" and got == want
        return ok, f"{name}: refused {' '.join(got)}" + ("" if ok else f" (expected {' '.join(want)}, {len(pages)} pages)")
    note = kind
    if kind == "rust":
        if not pinned_w3 and JAPANESE.search(source.read_text()):
            note = "direct compile, NOT compared with Rust: the Japanese font file differs from the measured one"
            want = env.direct(render, source.read_text(), tag)
        else:
            want = ["page " + p for p in digests[name]]
    elif kind == "authored":
        want = env.direct(render, (HERE / "authored" / rest[0]).read_text(), tag)
    elif kind == "native":
        want = env.direct(render, source.read_text(), tag)
    else:
        raise Failed(f"{name}: unknown kind {kind}")
    ok = bool(want) and status == "Pages" and reason == "None" and pages == want
    detail = "" if ok else f" ({status} {reason} {line} {column} {message}; {len(pages)} pages, expected {len(want)})"
    return ok, f"{name}: {len(pages)} pages, {note}{detail}"


def tables(run_dir):
    out = run_dir / "tables"
    out.mkdir()
    run([sys.executable, "-B", HERE / "gen_tables.py", "--symbols", out / "latex_symbols.odin"])
    if (out / "latex_symbols.odin").read_bytes() != (ROOT / PKG / "latex_symbols.odin").read_bytes():
        raise Failed("latex_symbols.odin differs from its generator")
    print("table latex_symbols.odin: regenerated and equal", flush=True)
    stored = (ROOT / PKG / "coverage_table.odin").read_bytes()
    fonts = os.environ.get("TYPST_ASSETS_FONTS")
    if fonts:
        run([sys.executable, "-B", HERE / "gen_tables.py", "--coverage", fonts, out / "coverage_table.odin"])
        if (out / "coverage_table.odin").read_bytes() != stored:
            raise Failed("coverage_table.odin differs from its generator")
        print("table coverage_table.odin: regenerated and equal", flush=True)
    elif hashlib.sha256(stored).hexdigest() == COVERAGE_SHA256:
        print("table coverage_table.odin: NOT regenerated (no typst-assets 0.15.1 fonts); stored hash equal", flush=True)
    else:
        raise Failed("coverage_table.odin changed and its fonts are absent")


def build_tests(tree, run_dir, tag, flags, stall, typst):
    """Builds the package's test binary with its own configuration and scratch root."""
    job = run_dir / "tests" / tag
    scratch = job / "scratch"
    scratch.mkdir(parents=True)
    cfg = job / "typeset.cfg"
    cfg.write_text(f"{typst}\n{scratch}\n{stall}\n")
    exe = job / "tests.bin"
    run(["odin", "build", tree / PKG, "-build-mode:test", "-vet", *flags, "-define:ODIN_TEST_THREADS=1",
         "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
         f"-define:TYPESET_CONFIG={cfg}", f"-define:TYPESET_FIXTURES={ROOT / 'tests/typeset/fixtures'}",
         f"-out:{exe}"])
    return exe, job


def passed(exe, job, names):
    """Runs the named tests and requires that exactly they ran and passed."""
    proc = run([exe, "-tests:" + ",".join("typeset." + n for n in names)], cwd=job, expect=None)
    done = re.search(r"Finished (\d+) tests? in .*", proc.stdout)
    ok = proc.returncode == 0 and done and int(done.group(1)) == len(names)
    return bool(ok), proc


def control(env, run_dir, mutant, by_name, digests, pinned_w3, stall):
    name, file, old, new, detector = mutant
    tree = run_dir / "controls" / name
    for d in TREES:
        shutil.copytree(ROOT / d, tree / d, ignore=shutil.ignore_patterns("__pycache__"))
    path = tree / PKG / file
    text = path.read_text()
    if text.count(old) != 1:
        raise Failed(f"control {name}: the target occurs {text.count(old)} times in {file}")
    path.write_text(text.replace(old, new))
    if detector in by_name:
        render = tree / "render.bin"
        run(["odin", "build", tree / "tests/typeset_full/render", "-vet", "-o:none", f"-out:{render}"])
        scratch = tree / "scratch"
        scratch.mkdir()
        ok, line = judge(env, render, scratch, by_name[detector], digests, pinned_w3, "control-" + name)
        if ok:
            raise Failed(f"control {name}: {detector} still holds")
        return f"control {name}: detected by {detector} ({line})"
    exe, job = build_tests(tree, run_dir, name, ("-o:none", "-debug"), stall, env.typst)
    ok, proc = passed(exe, job, [detector])
    # a clean detection: the runner finished and reported that one test
    if ok or proc.returncode <= 0 or not re.search(r"Finished 1 test in .*failed", proc.stdout):
        raise Failed(f"control {name}: {detector} did not fail cleanly\n{proc.stdout[-4000:]}")
    return f"control {name}: detected by {detector}"


def check(run_dir):
    enabled = fault_controls.wanted("verify:typeset-full", [(name, Path("odin/typeset") / file, old) for name, file, old, *_ in MUTANTS])
    if sys.platform != "darwin":
        raise Failed("macOS is required")
    typst = shutil.which("typst")
    if typst is None:
        raise Failed(f"typst {COMPILER_VERSION} is not on PATH")
    typst = str(Path(typst).resolve())
    if f"typst {COMPILER_VERSION}" not in run([typst, "--version"]).stdout:
        raise Failed(f"typst {COMPILER_VERSION} is required")
    os.environ.update({"TMPDIR": str(run_dir), "TMP": str(run_dir), "TEMP": str(run_dir)})
    env = Env(run_dir, typst)
    all_rows, digests = rows()
    by_name = {r[0]: r for r in all_rows}
    pinned_w3 = Path(W3).is_file() and hashlib.sha256(Path(W3).read_bytes()).hexdigest() == W3_SHA256
    if not pinned_w3:
        print("NOTE: the Japanese font file is not the measured one; Japanese rows do not compare with Rust")
    tables(run_dir)

    stall = run_dir / "stall"
    run(["odin", "build", ROOT / PKG / "tests/stall", "-vet", "-o:none", f"-out:{stall}"])
    failures = []
    with concurrent.futures.ThreadPoolExecutor(WORKERS) as pool:
        for mode, flags in MODES:
            render = run_dir / f"render-{mode}"
            run(["odin", "build", HERE / "render", "-vet", *flags, f"-out:{render}"])
            scratch = run_dir / f"scratch-{mode}"
            scratch.mkdir()
            names = test_names()
            exe, job = build_tests(ROOT, run_dir, f"package-{mode}", flags, stall, typst)
            tests = pool.submit(passed, exe, job, names)
            judged = list(pool.map(
                lambda r: judge(env, render, scratch, r, digests, pinned_w3, f"{mode}-{r[0]}"), all_rows))
            drawn = {".typ": 0, ".tex": 0}
            japanese = {".typ": 0, ".tex": 0}
            for row, (ok, line) in zip(all_rows, judged):
                print(("ok   " if ok else "FAIL ") + line, flush=True)
                if not ok:
                    failures.append(f"-o:{mode} {line}")
                elif row[1] != "refused":
                    suffix = Path(row[0]).suffix
                    drawn[suffix] += 1
                    japanese[suffix] += bool(JAPANESE.search((HERE / "corpus" / row[0]).read_text()))
            ran = {s: sum(r[0].endswith(s) for r in all_rows) for s in drawn}
            kinds = {k: sum(r[1] == k for r in all_rows) for k in ("rust", "authored", "native", "refused")}
            print(f"-o:{mode}: ran {ran}, with pages {drawn}, Japanese with pages {japanese}, rows {kinds}")
            if ran[".typ"] < MIN_TYPST or ran[".tex"] < MIN_LATEX:
                failures.append(f"-o:{mode}: too few documents ran: {ran}")
            if list(scratch.iterdir()):
                failures.append(f"-o:{mode}: the corpus left files in the scratch root")
            ok, proc = tests.result()
            print(proc.stdout if not ok else f"-o:{mode}: {len(names)} confinement and reason tests passed", flush=True)
            if not ok:
                failures.append(f"-o:{mode}: the confinement and reason tests failed")
        if failures:
            raise Failed("the controls need an unchanged tree that passes:\n" + "\n".join(failures))

        if enabled:
            jobs = [pool.submit(control, env, run_dir, m, by_name, digests, pinned_w3, stall) for m in MUTANTS]
            for mutant, job in zip(MUTANTS, jobs):
                try:
                    print(job.result(), flush=True)
                except Failed as e:
                    print(f"FAIL {e}", flush=True)
                    failures.append(str(e))
    if failures:
        raise Failed("\n".join(failures))


def main():
    root = run([sys.executable, "-B", "scripts/odin_paths.py"]).stdout.strip()
    Path(root).mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix="run.", dir=root)).resolve()
    print(f"run directory {run_dir}", flush=True)
    try:
        check(run_dir)
    except Failed as e:
        print(f"GATE FAILED\n{e}", flush=True)
        return 1
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
    print("ALL CHECKS PASSED", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
