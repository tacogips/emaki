"""Mutation controls of verify:document-blocks.

Usage: controls.py WORK TRACES

Every fault is put into its own copy of the sources. The named test must pass on an
unchanged copy and fail on the changed one. The player mutant must also fail the replay of
the model's traces. DOCUMENT_BLOCKS_VECTORS names the Lean vectors for the path cases.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import shutil
import subprocess
import sys

sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
TREES = ("odin", "vendor/gekko", "vendor/raven/quint-odin", "tests/document_blocks")
INLINE = "-define:ODIN_TEST_INLINE=true"
# test package directory, test package name, extra build flags
PLAYERS = ("odin/document_blocks/players", "document_blocks_players", [])
ACCESS = ("odin/media_access", "media_access", [])
OWNER = ("odin/document_blocks", "document_blocks", [])
VIEWER = ("tests/document_blocks", "document_blocks_tests", [INLINE])
EDITOR = ("odin/editor_video", "editor_video", [INLINE])

# name, test package, test, [(file, original, replacement)]
CONTROLS = [
    ("follow-links", ACCESS, "walk", [
        ("odin/media_access/check_darwin.odin", "{.NOFOLLOW, .CLOEXEC, .NONBLOCK}", "{.CLOEXEC, .NONBLOCK}")]),
    ("allow-parent", ACCESS, "vectors", [
        ("odin/media_access/place.odin", 'if part == ".." {', 'if part == "\\x00" {')]),
    ("keep-offscreen", OWNER, "video_plays_and_stops", [
        ("odin/document_blocks/players/players.odin",
         "if x.phase == .Live && !contains(playable, x.element) {dispose(p, i, &out)}",
         "if false && x.phase == .Live && !contains(playable, x.element) {dispose(p, i, &out)}")]),
    ("blank-frame", OWNER, "nothing_blanks", [
        ("odin/document_blocks/label.odin", "if draw_picture(b, request, x, area) {return .Drawn}",
         "if draw_picture(b, request, x, area) {return .Drawn}\n"
         "\tif x != nil && (x.refusal != .None || x.reason != .None) {return .Failed}")]),
    ("silent-failure", OWNER, "video_failure_reason", [
        ("odin/document_blocks/label.odin", "_ = draw_row(b, request, reason, band, LIGHT_COLOR)", "")]),
    ("leak-texture", OWNER, "release_orders", [
        ("odin/document_blocks/video.odin",
         "if p.initialized {mp.dispose(&p.session)}\n\trelease_texture(b, &p.texture)",
         "if p.initialized {mp.dispose(&p.session)}")]),
    ("drop-committed", VIEWER, "commit_then_refuse", [
        ("odin/document_blocks/blocks.odin",
         "\t} else {\n\t\tfree_canvases(b, &set)\n\t\tdelete(set)\n\t}\n\treturn outcome, version",
         "\t} else {\n\t\tfree_canvases(b, &set)\n\t\tdelete(set)\n"
         "\t\tif old, present := b.staged.?; present {\n"
         "\t\t\told := old\n\t\t\tfree_canvases(b, &old)\n\t\t\tdelete(old)\n\t\t\tb.staged = nil\n\t\t}\n"
         "\t}\n\treturn outcome, version")]),
    ("detach-bound-only", OWNER, "attach_without_draw", [
        ("odin/document_blocks/view.odin", "if b.attached == s {b.attached = nil}",
         "if b.attached == s && b.surface == s {b.attached = nil}")]),
    ("editor-silent", EDITOR, "failed_movie_shows_its_reason", [
        ("odin/editor_video/failure.odin", "caption_line(h, enc, draw, mp.error_text(s.failure), reason)",
         "_ = mp.error_text(s.failure)")]),
    ("editor-nameless", EDITOR, "failed_movie_shows_its_reason", [
        ("odin/editor_video/failure.odin", "name = re.file_name(s.key.src)", 'name = re.file_name("")')]),
    ("editor-unconfined", EDITOR, "poster_outside_is_not_read", [
        ("odin/editor_video/poster_path.odin", "if why != .None {return}",
         "if why != .None {path, _ = strings.clone(src, h.allocator)}"),
        ("odin/editor_video/poster_path.odin", 'import ma "../media_access"',
         'import "core:strings"\nimport ma "../media_access"')]),
]


def run(args, cwd):
    return check_jobs.run_limited([str(a) for a in args], units=check_jobs.command_units(args), cwd=cwd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True, errors="replace", timeout=check_jobs.TIMEOUT)


def fail(message):
    raise SystemExit("CONTROL " + message)


def copy(work, name):
    tree = work / name
    for part in TREES:
        shutil.copytree(ROOT / part, tree / part, symlinks=True,
                        ignore=shutil.ignore_patterns(".git"))
    return tree


def change(tree, edits):
    for file, original, replacement in edits:
        path = tree / file
        text = path.read_text()
        if text.count(original) != 1:
            fail(f"the text to change occurs {text.count(original)} times in {file}: {original!r}")
        path.write_text(text.replace(original, replacement))


def test(tree, package, name, log):
    """Build the package in tree and run one test. Returns the exit code and output."""
    directory, _, extra = package
    binary = tree / "test"
    flags = ["-o:" + check_modes.product(), "-vet", "-define:ODIN_TEST_THREADS=1",
             "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", *extra]
    build = run(["odin", "build", directory, "-build-mode:test", *flags, f"-out:{binary}"], tree)
    if build.returncode:
        log.write_text(build.stdout)
        fail(f"build failed, see {log}\n{build.stdout[:2000]}")
    result = run([binary, f"-tests:{package[1]}.{name}"], tree)
    log.write_text(result.stdout)
    return result.returncode, result.stdout


def replay(tree, traces, log):
    binary = tree / "replay"
    build = run(["odin", "build", "odin/document_blocks/players/replay", "-vet", f"-out:{binary}"], tree)
    if build.returncode:
        log.write_text(build.stdout)
        fail(f"replay build failed, see {log}\n{build.stdout[:2000]}")
    result = run([binary, *sorted(traces.glob("*.itf.json"))], tree)
    log.write_text(result.stdout)
    return result.returncode, result.stdout


def control(work, traces, entry):
    name, package, case, edits = entry
    clean = copy(work, name + "-clean")
    code, output = test(clean, package, case, work / f"{name}-clean.log")
    if code or "Finished 1 test in " not in output:
        fail(f"{name}: {case} does not pass unchanged, see {work / f'{name}-clean.log'}\n{output[-2000:]}")
    mutant = copy(work, name)
    change(mutant, edits)
    code, output = test(mutant, package, case, work / f"{name}.log")
    if code == 0 or f"{package[1]}.{case}" not in output:
        fail(f"{name}: survived {case}, see {work / f'{name}.log'}\n{output[-2000:]}")
    if name == "keep-offscreen":
        code, output = replay(clean, traces, work / f"{name}-replay-clean.log")
        if code:
            fail(f"{name}: the unchanged replay fails\n{output[-2000:]}")
        code, output = replay(mutant, traces, work / f"{name}-replay.log")
        if code == 0:
            fail(f"{name}: survived the replay, see {work / f'{name}-replay.log'}")
    # The copies are large and the logs stay.
    shutil.rmtree(clean)
    shutil.rmtree(mutant)
    print(f"CONTROL_OK {name} fails {case}", flush=True)


def main(argv):
    if len(argv) != 2:
        print("usage: controls.py WORK TRACES", file=sys.stderr)
        return 2
    work, traces = (Path(a).resolve() for a in argv)
    if not list(traces.glob("*.itf.json")):
        fail(f"no traces in {traces}")
    if not fault_controls.wanted("verify:document-blocks", [
        (f"{name}-{i}", path, old) for name, _, _, edits in CONTROLS
        for i, (path, old, _) in enumerate(edits)
    ]):
        return 0
    work.mkdir(parents=True)
    with ThreadPoolExecutor(check_jobs.workers()) as pool:
        for future in [pool.submit(control, work, traces, entry) for entry in CONTROLS]:
            future.result()
    print(f"DOCUMENT_BLOCKS_CONTROLS_OK {len(CONTROLS)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
