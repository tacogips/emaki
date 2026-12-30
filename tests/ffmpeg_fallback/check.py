"""Run the fallback suite and its controls in each configured check mode."""

from concurrent.futures import ThreadPoolExecutor
import importlib.util
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import check_jobs
import check_modes

PACKAGE = "odin/ffmpeg_source/fallback"
TESTS = (
    "routes_by_error", "replaces_before_first_frame", "keeps_failure_after_first_frame",
    "names_missing_program", "confines_paths", "init_refuses", "cancel_is_final",
    "allocation_failures", "plays_real_files", "seeks_far", "refuses_playlists",
)
CONTROLS = (
    ("routing", f"{PACKAGE}/fallback.odin", ".Unsupported, .Probe, .Open", ".Open", "plays_real_files",
     "unsupported native probe did not route"),
    ("missing", f"{PACKAGE}/fallback.odin",
     "return {}, f.absent}\n\treturn f.secondary.probe", "return {}, err}\n\treturn f.secondary.probe",
     "names_missing_program", "Missing_FFmpeg"),
    ("grid", "odin/ffmpeg_source/source.odin", ":round=up:start_time=0", ":round=up", "seeks_far",
     "seek pixels differ from sequential decode"),
    ("demuxer", "odin/ffmpeg_source/common.odin",
     '\t\t"-format_whitelist", "matroska,avi,mov,mpegts,mpeg,flv,ogg,asf",\n', "",
     "refuses_playlists", "concat.mkv returned None, expected Probe"),
)


def load_provider_check():
    spec = importlib.util.spec_from_file_location("ffmpeg_source_check", ROOT / "tests/ffmpeg_source/check.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def step(out, name, arguments, env, cwd=ROOT, expected=0):
    command = [str(arg) for arg in arguments]
    log = out / f"{name}.log"
    with log.open("w", encoding="utf-8") as stream:
        print(shlex.join(command), file=stream, flush=True)
        try:
            proc = check_jobs.run_limited(
                command, units=check_jobs.command_units(command), cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                stdout=stream, stderr=subprocess.STDOUT, timeout=check_jobs.TIMEOUT,
            )
        except subprocess.TimeoutExpired:
            print(f"Timed out after {check_jobs.TIMEOUT} seconds", file=stream)
            raise RuntimeError(f"{name} timed out. Complete log {log}") from None
        except OSError as err:
            print(f"Could not start: {err}", file=stream)
            raise RuntimeError(f"{name} could not start. Complete log {log}") from err
        print(f"Exit {proc.returncode}", file=stream)
    print(f"{name} exited {proc.returncode}. Complete log {log}", flush=True)
    if proc.returncode != expected:
        raise RuntimeError(f"Expected exit {expected}, got {proc.returncode}. See {log}")
    return re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", log.read_text(errors="replace"))


def fixtures(out, work, ffmpeg, env):
    media = work / "media"
    media.mkdir()
    head = [ffmpeg, "-nostdin", "-v", "error", "-y"]
    testsrc = ["-f", "lavfi", "-i", "testsrc=size=64x48:rate=10:duration=1"]
    jobs = {
        "clip.mkv": [*testsrc, "-c:v", "ffv1"],
        "clip.webm": [*testsrc, "-pix_fmt", "yuv420p", "-c:v", "libvpx-vp9"],
        "clip.avi": [*testsrc, "-c:v", "mpeg4"],
        "clip.flv": [*testsrc, "-c:v", "flv"],
        "segment.ts": [*testsrc, "-c:v", "mpeg2video"],
        "late.mkv": [
            "-itsoffset", "0.7", "-f", "lavfi", "-i", "testsrc2=size=64x48:rate=10:duration=40",
            "-f", "lavfi", "-i", "anullsrc=duration=41", "-map", "0:v", "-map", "1:a",
            "-c:v", "ffv1", "-g", "10", "-c:a", "pcm_s16le",
        ],
    }
    with ThreadPoolExecutor(check_jobs.workers()) as pool:
        jobs = [pool.submit(step, out, f"fixture-{name}", [*head, *args, media / name], env)
                for name, args in jobs.items()]
        for job in jobs:
            job.result()
    step(out, "fixture-reference", [
        *head, "-i", media / "clip.mkv", "-map", "0:v:0", "-f", "rawvideo", "-pix_fmt", "rgba",
        work / "reference.rgba",
    ], env)
    # With the concat demuxer admitted, ffprobe must also have a format duration.
    (media / "concat.mkv").write_text(
        "ffconcat version 1.0\nfile clip.mkv\nduration 1.000\n", encoding="utf-8"
    )
    (media / "playlist.ts").write_text(
        "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nsegment.ts\n#EXT-X-ENDLIST\n", encoding="utf-8"
    )
    shutil.copyfile(media / "clip.mkv", work / "outside.mkv")
    (media / "link.mkv").symlink_to("../outside.mkv")


def build(out, name, mode, odin, env, tree=ROOT):
    binary = out / name
    step(out, f"{name}-build", [
        odin, "build", PACKAGE, "-build-mode:test", "-thread-count:1", "-vet", f"-o:{mode}",
        "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}",
    ], env, tree)
    return binary


def select(binary, tests):
    return [binary, "-tests:" + ",".join(f"ffmpeg_fallback.{test}" for test in tests)]


def control(out, work, control_spec, mode, odin, build_env, env, pristine, one_passed):
    name, file, old, replacement, test, evidence = control_spec
    label = f"{name}-{mode}"
    baseline = step(out, f"{label}-baseline", select(pristine, [test]), env)
    if not one_passed.search(baseline):
        raise RuntimeError(f"{label} baseline did not run the selected test")
    tree = work / label
    shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    path = tree / file
    source = path.read_text()
    if source.count(old) != 1:
        raise RuntimeError(f"{label} mutation site differs from the contract")
    path.write_text(source.replace(old, replacement))
    mutant = build(out, label, mode, odin, build_env, tree)
    result = step(out, f"{label}-test", select(mutant, [test]), env, tree, expected=1)
    if test not in result or evidence not in result or not re.search(r"^Finished 1 test in ", result, re.M):
        raise RuntimeError(f"{label} failed without the expected assertion")


def main():
    enabled = fault_controls.wanted("verify:emaki-media", [row[:3] for row in CONTROLS])
    if len(sys.argv) != 2 or not os.environ.get("RAVEN_RUN_DIR"):
        raise SystemExit("usage inside a Raven run: check.py OUTPUT_DIRECTORY")
    raven_run = Path(os.environ["RAVEN_RUN_DIR"]).resolve(strict=True)
    out = Path(sys.argv[1]).resolve()
    if out == raven_run or not out.is_relative_to(raven_run):
        raise SystemExit("output directory must be below RAVEN_RUN_DIR")
    out.mkdir()

    env = os.environ.copy()
    legacy = load_provider_check()
    mise = shutil.which("mise")
    if not mise:
        raise SystemExit("mise is unavailable")
    odin = step(out, "resolve-odin", [mise, "which", "odin"], env).splitlines()[1].strip()
    build_root = step(out, "resolve-build-root", [
        sys.executable, "-B", ROOT / "scripts/odin_paths.py",
    ], env).splitlines()[1].strip()
    ffmpeg = legacy.real_program("ffmpeg", mise, env)
    ffprobe = legacy.real_program("ffprobe", mise, env)
    with tempfile.TemporaryDirectory(prefix="run.", dir=build_root) as tmp:
        work = Path(tmp).resolve()
        home = work / "home"
        home.mkdir()
        tools = work / "tools"
        tools.mkdir()
        (tools / "ffmpeg").symlink_to(ffmpeg)
        (tools / "ffprobe").symlink_to(ffprobe)
        build_env = dict(env, TMPDIR=str(work), TMP=str(work), TEMP=str(work))
        env.update(
            HOME=str(home), TMPDIR=str(work), TMP=str(work), TEMP=str(work), LC_ALL="C",
            FFMPEG_FALLBACK_WORK=str(work), FFMPEG_FALLBACK_TOOLS=str(tools),
        )
        fixtures(out, work, ffmpeg, env)
        for mode in check_modes.modes():
            pristine = build(out, f"fallback-{mode}", mode, odin, build_env)
            text = step(out, f"suite-{mode}", select(pristine, TESTS), env)
            if not re.search(rf"^Finished {len(TESTS)} tests in .*All tests were successful\.", text, re.M):
                raise RuntimeError(f"{mode} did not report all {len(TESTS)} tests passing")
            if enabled:
                with ThreadPoolExecutor(check_jobs.workers()) as pool:
                    jobs = [pool.submit(control, out, work, spec, mode, odin, build_env, env,
                                        pristine, legacy.ONE_TEST_PASSED)
                            for spec in CONTROLS]
                    for job in jobs:
                        job.result()


if __name__ == "__main__":
    main()
