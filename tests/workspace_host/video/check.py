"""Gate for the workspace inline video.

Run from the checkout root after `mise run build:port-raven`:

    mise run verify:workspace-video

Every command runs in the foreground with a timeout. Output goes to
workspace-video.*/commands.log in the Raven output directory, whose path is printed last. A missing
tool, a timeout, an unexpected status or an unexpected count fails the gate.
"""

import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
import formal_part
import fault_controls
import raven_home
import check_modes  # noqa: E402

ROOT = Path.cwd()
PKG = Path("odin/workspace_host/video")
TESTS = Path("tests/workspace_host/video")
MODEL = PKG / "mount.qnt"
PROOF = PKG / "proofs/Verified.lean"
RAVEN = str(raven_home.raven())
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"
MODES = dict(check_modes.select(("checked", ["-o:none", "-debug"]), ("speed", ["-o:speed"])))
TRACES = 10
MAXIMUM = 2**64 - 1

LEAN_ORACLE = """package main

import "core:fmt"

main :: proc() {
	raven_initialize()
	values := [4]u64{0, 1, max(u64)-1, max(u64)}
	flags := [2]bool{false, true}
	for e in values {
		fmt.printfln("advance %d %d", e, raven_video_advance(e))
	}
	for t in values {
		for e in values {
			for closed in flags {
				for eligible in flags {
					fmt.printfln("publishable %d %d %v %v %v", t, e, closed, eligible, raven_video_publishable(t, e, closed, eligible))
				}
			}
		}
	}
}
"""

PRIVATE_CALLER = """package main

import host "emaki:workspace_host"

main :: proc() {
	_ = host.video_attach(nil)
}
"""

# name, production text, replacement, trace that must diverge
MUTATIONS = [
    ("stale ticket publishes", "return epoch != 0 && ticket == epoch && !closed && eligible",
     "return epoch != 0 && !closed && eligible", "staleSeekTest"),
    ("busy poll releases", "if !in_.ok {return .None}", "", "publishTest"),
    ("idle wake", "if s.owed && !s.woke && idle(s^) && !s.closing {",
     "if !s.woke && idle(s^) && !s.closing {", "pausedIdleTest"),
]


def fail(message):
    raise SystemExit(f"verify:workspace-video failed: {message}")


class Gate:
    def __init__(self, run, env):
        self.run_dir = run
        self.env = env
        self.log = run / "commands.log"

    def run(self, argv, *, expect=0, env=None, timeout=900):
        argv = [str(a) for a in argv]
        merged = dict(self.env, **(env or {}))
        try:
            done = subprocess.run(argv, cwd=ROOT, env=merged, timeout=timeout, text=True, errors="replace",
                                  stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        except subprocess.TimeoutExpired:
            fail(f"timeout after {timeout}s: {argv}")
        with self.log.open("a") as log:
            log.write(f"$ {argv}\n{done.stdout}\n[exit {done.returncode}]\n")
        ok = done.returncode != 0 if expect == "nonzero" else done.returncode == expect
        if not ok:
            print(done.stdout)
            fail(f"expected exit {expect}, got {done.returncode}: {argv}")
        return done.stdout


def lean(gate):
    formal_part.proved(PROOF)
    out = gate.run_dir / "lean"
    oracle = gate.run_dir / "lean_oracle"
    oracle.mkdir()
    bindings = oracle / "lean.odin"
    env = {
        "RAVEN_LEAN_BINDINGS": str(bindings), "RAVEN_LEAN_PACKAGE": "main",
        "RAVEN_LEAN_LIB": "workspacevideo", "RAVEN_LEAN_OUT": str(out),
        "RAVEN_LEAN_BIN": str(out / "oracle"),
    }
    gate.run([RAVEN, "lean", "bindings", PROOF], env=env)
    text = bindings.read_text()
    for signature in ("raven_video_advance :: proc(a0: u64) -> u64",
                      "raven_video_publishable :: proc(a0: u64, a1: u64, a2: bool, a3: bool) -> bool"):
        if signature not in text:
            fail(f"generated bindings lack {signature}")
    (oracle / "main.odin").write_text(LEAN_ORACLE)
    gate.run([RAVEN, "lean", "build", PROOF, oracle], env=env)
    expected = gate.run([out / "oracle"])
    if len(expected.splitlines()) != 4 + 64:
        fail("Lean oracle vector count")
    for mode, flags in MODES.items():
        binary = gate.run_dir / f"vectors-{mode}"
        gate.run(["odin", "build", TESTS / "vectors", "-vet", *flags, f"-out:{binary}"])
        if gate.run([binary]) != expected:
            fail(f"production decisions differ from the Lean vectors in {mode}")


def unit_tests(gate):
    for package, count in ((TESTS / "decisions", 4), (Path("odin/workspace_host/consumer/options"), 12)):
        for mode, flags in MODES.items():
            output = gate.run(["odin", "test", package, "-collection:emaki=odin", "-vet", *flags,
                               "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_TRACK_MEMORY=true",
                               f"-out:{gate.run_dir / (package.name + '-' + mode)}"])
            found = re.search(r"Finished (\d+) tests?", output)
            if not found or int(found[1]) != count:
                fail(f"{package} must run {count} tests in {mode}")


def model(gate):
    enabled = fault_controls.wanted("verify:workspace-video", [(name, PKG / "decisions/decisions.odin", old) for name, old, *_ in MUTATIONS])
    gate.run([RAVEN, "quint", "check", MODEL])
    traces = gate.run_dir / "traces"
    traces.mkdir()
    gate.run(["quint", "test", MODEL, "--backend", "rust", "--seed=12345", "--match", "Test$",
              "--out-itf", f"{traces}/{{test}}.itf.json"])
    files = sorted(traces.glob("*.itf.json"))
    expected = set(re.findall(r"^\s*run\s+(\w+Test)\s*=", MODEL.read_text(), re.M))
    if len(expected) != TRACES or {f.name.removesuffix(".itf.json") for f in files} != expected:
        fail("directed trace set")
    replay = gate.run_dir / "replay"
    gate.run(["odin", "build", TESTS / "replay", "-vet", "-vet-packages:main", f"-out:{replay}"])
    gate.run([replay, *files])
    for seed in ("17", "83", "211"):
        gate.run([RAVEN, "quint", "test", MODEL, "safe", "100", "40", seed],
                 env={"RAVEN_RUNNER": str(TESTS / "replay")})
    # An altered expectation must be rejected.
    data = json.loads((traces / "publishTest.itf.json").read_text())
    data["states"][1]["effect"] = "Wake"
    altered = gate.run_dir / "altered.itf.json"
    altered.write_text(json.dumps(data))
    gate.run([replay, altered], expect=1)
    if enabled:
        mutations(gate, traces)


def mutations(gate, traces):
    # Mutate an isolated copy, never the checkout.
    tree = gate.run_dir / "mutant"
    for part in (PKG / "decisions", TESTS / "replay", Path("vendor/raven/quint-odin")):
        shutil.copytree(ROOT / part, tree / part)
    source = tree / PKG / "decisions/decisions.odin"
    original = source.read_bytes()
    binary = gate.run_dir / "mutant-replay"
    build = ["odin", "build", tree / TESTS / "replay", f"-out:{binary}"]
    for name, old, new, trace in MUTATIONS:
        text = original.decode()
        if text.count(old) != 1:
            fail(f"mutation target missing or repeated: {name}")
        witness = traces / f"{trace}.itf.json"
        source.write_text(text.replace(old, new))
        gate.run(build)
        gate.run([binary, witness], expect=1)
        source.write_bytes(original)
        gate.run(build)
        gate.run([binary, witness])
    if source.read_bytes() != (ROOT / PKG / "decisions/decisions.odin").read_bytes():
        fail("mutation restoration")


def boundaries(gate):
    for path in sorted((PKG / "decisions").glob("*.odin")):
        if not path.name.endswith("_test.odin") and re.search(r"^import\b", path.read_text(), re.M):
            fail(f"portable decisions must not import: {path}")
    gate.run(["odin", "check", PKG / "decisions", "-vet", "-no-entry-point", "-target:linux_amd64"])
    for path in Path("odin/workspace_host").rglob("*.odin"):
        if not path.name.endswith("_test.odin") and "fixture_gen" in path.read_text():
            fail(f"production source names the fixture generator: {path}")
    if '"../../editor_video"' not in (PKG / "mount.odin").read_text():
        fail("the mount must use editor_video")
    # Compiler closures, not import text. Older packages keep tests beside their
    # sources, so the test-file rule covers the video package only.
    closure = [sys.executable, "-B", DEPS]
    gate.run([*closure, "odin/workspace_host/consumer", "--collection", "emaki=odin",
              "--require", PKG, "--require", "odin/editor_video",
              "--forbid", "odin/media_playback/fixture_gen", "--forbid-tests-under", PKG])
    gate.run([*closure, PKG / "decisions", "--forbid", "vendor/gekko", "--forbid", "odin/media_playback",
              "--forbid-tests-under", PKG])
    private = gate.run_dir / "private"
    private.mkdir()
    (private / "main.odin").write_text(PRIVATE_CALLER)
    output = gate.run(["odin", "check", private, "-collection:emaki=odin"], expect="nonzero")
    if "video_attach" not in output:
        fail("private helper rejection did not name video_attach")


def native(gate, mode, flags):
    work = gate.run_dir / mode
    work.mkdir()
    probe = work / "native"
    gate.run(["odin", "build", TESTS / "native", "-collection:emaki=odin", "-vet", *flags, f"-out:{probe}"])
    for scenario, marker in (("offscreen", "WORKSPACE_VIDEO_NATIVE_OK"), ("cocoa", "WORKSPACE_VIDEO_COCOA_OK")):
        directory = work / scenario
        directory.mkdir()
        if marker not in gate.run([probe, scenario, directory.resolve()], timeout=180):
            fail(f"{scenario} marker missing in {mode}")
    consumer_cases(gate, work, flags)


def consumer_cases(gate, work, flags):
    app = work / "workspace"
    gate.run(["odin", "build", "odin/workspace_host/consumer", "-collection:emaki=odin", "-vet", *flags,
              f"-out:{app}"])
    real = work / "real"
    real.mkdir()
    base = work.resolve()
    clip = base / "real/clip.mov"
    shutil.copyfile(work / "offscreen/clip.mov", clip)
    (real / "code.rs").write_text("fn main() {}\n")
    (work / "linked").symlink_to("real")
    (work / "final.mov").symlink_to("real/clip.mov")
    (work / "folder.mov").mkdir()
    (work / "corrupt.mov").write_text("not a movie")

    # A relative name is accepted: a missing one cannot be opened.
    if "cannot open video" not in gate.run([app, "--offscreen", "--video", "relative.mov"], expect=1, timeout=60):
        fail("a missing relative movie must be refused before mounting")
    for argv in (["--video", clip, "--video", clip], ["--video", clip, "--smoke"],
                 ["--offscreen", "--focus", "Reader", "--video", clip, "--smoke"],
                 ["--smoke", "--video", clip, "--focus", "Catalog", "--offscreen"]):
        gate.run([app, *argv], expect=2, timeout=60)
    for name in ("missing.mov", "final.mov", "folder.mov", "clip.avi"):
        if "cannot open video" not in gate.run([app, "--offscreen", "--video", base / name], expect=1, timeout=60):
            fail(f"{name} must be refused before mounting")
    gate.run([app, "--offscreen", "--video", base / "corrupt.mov"], expect=1, timeout=60)
    for argv in (["--offscreen", "--video", clip],
                 ["--offscreen", "--video", os.path.relpath(clip, ROOT)],
                 ["--video", base / "linked/clip.mov", "--focus", "Code", "--offscreen", "--", base / "real/code.rs"]):
        if not re.search(r"WORKSPACE_VIDEO_OK published=[1-9]", gate.run([app, *argv], timeout=120)):
            fail(f"consumer playback: {argv}")

    # A mixed request drives both sources. Neither is silently dropped.
    scans = work / "scans"
    scans.mkdir()
    (scans / "a.png").write_bytes(solid_png(24, 32, (200, 40, 40)))
    mixed = gate.run([app, "--offscreen", "--images", scans.resolve(), "--video", clip], timeout=180)
    if not re.search(r"WORKSPACE_VIDEO_OK published=[1-9]", mixed) or "SCANS_PAGE scale=2" not in mixed:
        fail("mixed video and scans must exercise both sources")
    video_focus_cases(gate, app, work, base, clip)


# The declared fixture colors of three ordered scan pages.
SCAN_COLORS = ((200, 40, 40), (40, 200, 40), (40, 40, 200))
# The native fixture's top left gray of frame i is 20 + 24 * i.
FRAME_GRAYS = tuple(20 + 24 * i for i in range(10))
# Half of 1000 ms names frame 5.
SEEK_GRAY = FRAME_GRAYS[5]
GRAY_TOLERANCE = 11
COLOR_TOLERANCE = 12


def near(actual, expected, tolerance):
    return all(abs(a - e) <= tolerance for a, e in zip(actual, expected))


def playback(output, argv):
    """Require real movie pixels after play and after the midpoint seek."""
    if "WORKSPACE_HOST_CONSUMER_OK" not in output or not re.search(r"WORKSPACE_VIDEO_OK published=[1-9]", output):
        fail(f"consumer playback: {argv}")
    frames = {stage: tuple(map(int, rgb)) for stage, *rgb in
              re.findall(r"WORKSPACE_VIDEO_FRAME stage=(\w+) rgb=(\d+),(\d+),(\d+)", output)}
    if set(frames) != {"play", "seek"}:
        fail(f"movie frames missing: {argv}")
    if not any(near(frames["play"], (gray,) * 3, GRAY_TOLERANCE) for gray in FRAME_GRAYS):
        fail(f"played frame is not a fixture frame: {frames['play']} {argv}")
    if not near(frames["seek"], (SEEK_GRAY,) * 3, GRAY_TOLERANCE):
        fail(f"seek did not reach frame 5: {frames['seek']} {argv}")


def first_focus(output, title, argv):
    if re.findall(r"WORKSPACE_VIDEO_FIRST focus=(\w+)", output) != [title]:
        fail(f"first focus must be {title}: {argv}")


def ordered_scans(output, argv):
    for scale in (1, 2):
        rows = re.findall(rf"SCANS_PAGE scale={scale} step=\d+ index=(\d+) count=3 rgb=(\d+),(\d+),(\d+)", output)
        if [int(row[0]) for row in rows] != [0, 1, 2, 2, 1, 0, 0]:
            fail(f"scan order at {scale}x: {argv}")
        for index, *rgb in rows:
            if not near(tuple(map(int, rgb)), SCAN_COLORS[int(index)], COLOR_TOLERANCE):
                fail(f"scan page {index} color {rgb}: {argv}")


def video_focus_cases(gate, app, work, base, clip):
    pages = work / "ordered-scans"
    pages.mkdir()
    for name, color in zip(("a.png", "b.png", "c.png"), SCAN_COLORS):
        (pages / name).write_bytes(solid_png(24, 32, color))
    images = ["--images", pages.resolve()]

    # Book focus and video keep every borrowed source, in either order.
    for title, argv in (("Reader", ["--offscreen", "--video", clip, "--focus", "Reader"]),
                        ("Catalog", ["--focus", "Catalog", "--video", clip, "--offscreen"])):
        for supplied in (False, True):
            full = [*argv, *images] if supplied else argv
            output = gate.run([app, *full], timeout=180)
            playback(output, full)
            first_focus(output, title, full)
            # Both scales check the page, the thumbnails and the embeds.
            for scale in (1, 2):
                for marker in (f"PDF Reader page=3 scale={scale}", f"PDF Catalog page=0 scale={scale}",
                               f"Embed Document scale={scale}", f"Embed Rich scale={scale}"):
                    if marker not in output:
                        fail(f"missing {marker}: {full}")
            if supplied:
                ordered_scans(output, full)

    scans_first = ["--offscreen", "--video", clip, "--focus", "Scans", *images]
    output = gate.run([app, *scans_first], timeout=180)
    playback(output, scans_first)
    first_focus(output, "Scans", scans_first)
    shown = re.search(r"WORKSPACE_VIDEO_SCAN rgb=(\d+),(\d+),(\d+)", output)
    if not shown or not near(tuple(map(int, shown.groups())), SCAN_COLORS[0], COLOR_TOLERANCE):
        fail("first scan page is not displayed")
    ordered_scans(output, scans_first)

    for title, argv in (("Code", ["--offscreen", "--video", clip, "--focus", "Code", "--", base / "real/code.rs"]),
                        ("Rich", ["--offscreen", "--video", clip, "--focus", "Rich"]),
                        ("Code", ["--offscreen", "--video", clip, "--focus", "Nope"])):
        output = gate.run([app, *argv], timeout=120)
        playback(output, argv)
        first_focus(output, title, argv)
        if "Nope" in argv and 'unknown pane "Nope", opening Code' not in output:
            fail("unknown title warning")

    # A failing input beside valid peers never reports aggregate success.
    for argv in (["--offscreen", "--video", base / "corrupt.mov", "--focus", "Reader", *images],
                 ["--offscreen", "--video", base / "missing.mov", "--focus", "Catalog", *images],
                 ["--offscreen", "--video", base / "final.mov", "--focus", "Reader"],
                 ["--offscreen", "--video", clip, "--focus", "Reader", "--images", base / "no-such-scans"]):
        if "WORKSPACE_HOST_CONSUMER_OK" in gate.run([app, *argv], expect=1, timeout=180):
            fail(f"partial success reported: {argv}")


def solid_png(width, height, rgb):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    rows = (b"\0" + bytes(rgb) * width) * height
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


def main():
    if not (ROOT / RAVEN).is_file():
        fail("build the pinned Raven first: mise run build:port-raven")
    root = subprocess.check_output([sys.executable, "-B", "scripts/odin_paths.py"], cwd=ROOT, text=True).strip()
    scratch = Path(tempfile.mkdtemp(prefix="run.", dir=root))
    run = Path(tempfile.mkdtemp(prefix="workspace-video.", dir=raven_home.output_dir()))
    env = dict(os.environ, TMPDIR=str(scratch), TMP=str(scratch), TEMP=str(scratch), MTL_DEBUG_LAYER="1")
    gate = Gate(run, env)
    print(f"evidence log: {ROOT / gate.log}", flush=True)
    try:
        lean(gate)
        unit_tests(gate)
        model(gate)
        boundaries(gate)
        for mode, flags in MODES.items():
            native(gate, mode, flags)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    print(f"WORKSPACE_VIDEO_VERIFY_OK log={ROOT / gate.log}")


if __name__ == "__main__":
    main()
