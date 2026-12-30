"""Run the media host cases and their mutation controls below a Raven run directory."""

from concurrent.futures import ThreadPoolExecutor
import importlib.util
import os
from pathlib import Path
import re
import shutil
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls


def load_fallback_check():
    spec = importlib.util.spec_from_file_location("fallback_check", ROOT / "tests/ffmpeg_fallback/check.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


fallback = load_fallback_check()
EDITOR = "odin/editor_video"
MOUNT = "odin/workspace_host/video"
CONSUMER = "odin/workspace_host/consumer"
SAMPLES = tuple(20 + 24 * i for i in range(10))
TESTS = {
    EDITOR: ("editor_video", "ended_movie_reloads_another_file", "movie_without_a_player_says_why"),
    f"{EDITOR}/decisions": ("editor_video_decisions", "four_fit_a_fifth_waits"),
    MOUNT: ("workspace_video", "two_movies_one_command"),
    "odin/rich_editor": ("rich_editor", "movies_retire_once"),
    "odin/document_blocks": ("document_blocks", "default_source_names_missing_or_plays"),
    "examples/rich_editor": ("main", "example_paints_movie_without_editing"),
    "odin/ffmpeg_source/fallback": ("ffmpeg_fallback", "any_local_opens_through_links"),
    f"{CONSUMER}/options": ("workspace_options", "video_option", "relative_video"),
}
CONTROLS = (
    ("first-only", MOUNT, f"{MOUNT}/regions.odin",
     "\t\tcount += 1\n\t\tm.counts.regions += 1",
     "\t\tcount += 1\n\t\tm.counts.regions += 1\n\t\tif count == 1 {break}",
     "both movies must publish"),
    ("native-only", CONSUMER, f"{MOUNT}/mount.odin",
     "decoder = fb.source(&m.movies)", "decoder = {}", ""),
    ("stale-visual", EDITOR, f"{EDITOR}/bindings.odin",
     "\t\t_ = refresh(s, mp.Status{})",
     "\t\t_ = refresh(s, mp.Status{})\n"
     "\t\tfor &old in h.residents {\n"
     "\t\t\tif old.key.state == .Draining && old.key.id == el.id {s.visual = old.visual}\n"
     "\t\t}",
     "reload retained the old visual"),
    ("last-receipt-only", MOUNT, f"{MOUNT}/regions.odin",
     "for region, i in m.regions[:count] {",
     "for region, i in m.regions[:count] {\n\t\tif i != count-1 {continue}",
     "a refused first receipt must abandon the whole batch"),
)


def fixtures(out, ffmpeg, env):
    media = out / "media"
    media.mkdir()
    raw = media / "levels.rgb"
    raw.write_bytes(b"".join(bytes([value]) * (100 * 60 * 3) for value in SAMPLES))
    codecs = {"mkv": ["-c:v", "ffv1"], "webm": ["-c:v", "libvpx-vp9", "-pix_fmt", "yuv420p"],
              "avi": ["-c:v", "mpeg4", "-q:v", "2"]}
    with ThreadPoolExecutor(max_workers=fallback.check_jobs.workers()) as pool:
        jobs = [pool.submit(fallback.step, out, f"fixture-{ext}", [
            ffmpeg, "-nostdin", "-v", "error", "-f", "rawvideo", "-pixel_format", "rgb24",
            "-video_size", "100x60", "-framerate", "10", "-i", raw, "-an", *codec,
            media / f"clip.{ext}",
        ], env) for ext, codec in codecs.items()]
        for job in jobs:
            job.result()
    (media / "link.mkv").symlink_to("clip.mkv")
    (media / "invalid.mkv").write_text("not a video\n")
    return media


def build(out, label, mode, odin, package, env, tree=ROOT):
    binary = out / label
    flags = ["-build-mode:test", "-define:ODIN_TEST_INLINE=true",
             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1"] if package in TESTS else []
    fallback.step(out, f"{label}-build", [
        odin, "build", package, "-collection:emaki=odin", "-thread-count:1", "-vet", f"-o:{mode}",
        *flags, f"-out:{binary}",
    ], env, tree)
    return binary


def selected(out, label, binary, package, env, case=None, expected=0):
    namespace, *names = TESTS[package]
    if case:
        names = [case]
    report = fallback.step(out, label, [binary, "-tests:" + ",".join(f"{namespace}.{n}" for n in names)],
                           env, expected=expected)
    count, noun = len(names), "test" if len(names) == 1 else "tests"
    if not re.search(rf"^Finished {count} {noun} in ", report, re.M):
        raise RuntimeError(f"{label} did not finish the selected tests")
    success = "The test was successful." if count == 1 else "All tests were successful."
    if expected == 0 and success not in report:
        raise RuntimeError(f"{label} did not report success")
    return report


def offscreen(out, label, binary, path, env, expected=0):
    return fallback.step(out, label, [binary, "--offscreen", "--video", path], env, expected=expected)


def verify_pixels(report, filename):
    stages = {stage: tuple(map(int, (r, g, b))) for stage, r, g, b in
              re.findall(r"WORKSPACE_VIDEO_FRAME stage=(\w+) rgb=(\d+),(\d+),(\d+)", report)}

    def near(rgb, levels):
        return any(len(rgb) == 3 and all(abs(channel - level) <= 16 for channel in rgb) for level in levels)

    if ("WORKSPACE_VIDEO_OK" not in report or not near(stages.get("play", ()), SAMPLES)
            or not near(stages.get("seek", ()), (SAMPLES[5],))):
        raise RuntimeError(f"{filename}: playback or midpoint pixels differ from the fixture table: {stages}")


def mutation(out, mode, odin, spec, media, env):
    name, package, filename, old, new, assertion = spec
    label = f"{mode}-{name}"
    tree = out / f"{label}-source"
    shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True)
    (tree / "vendor").symlink_to(ROOT / "vendor")
    path = tree / filename
    source = path.read_text()
    if source.count(old) != 1:
        raise RuntimeError(f"{label} mutation site differs from the contract")
    path.write_text(source.replace(old, new))
    (out / f"{label}.patch").write_text(f"{filename}\nReplace:\n{old}\nWith:\n{new}\n")
    binary = build(out, label, mode, odin, package, env, tree)
    if package == CONSUMER:
        report = offscreen(out, f"{label}-test", binary, media / "clip.mkv", env, expected=1)
        if "video:" not in report or "WORKSPACE_VIDEO_OK" in report:
            raise RuntimeError(f"{label} did not report a decoder failure")
    else:
        case = TESTS[package][1]
        report = selected(out, f"{label}-test", binary, package, env, case, expected=1)
        if assertion not in report:
            raise RuntimeError(f"{label} failed without its expected assertion")


def main():
    enabled = fault_controls.wanted("verify:emaki-rest-media", [(row[0], row[2], row[3]) for row in CONTROLS])
    if len(sys.argv) != 2 or "RAVEN_RUN_DIR" not in os.environ:
        raise SystemExit("usage inside a Raven run: check.py OUTPUT_DIRECTORY")
    out = Path(sys.argv[1]).resolve()
    run = Path(os.environ["RAVEN_RUN_DIR"]).resolve(strict=True)
    if out == run or not out.is_relative_to(run):
        raise SystemExit("output directory must be below RAVEN_RUN_DIR")
    out.mkdir()
    env = dict(os.environ, FFMPEG_FALLBACK_WORK=str(out))
    provider = fallback.load_provider_check()
    mise = shutil.which("mise")
    if not mise:
        raise SystemExit("mise is unavailable")
    odin = fallback.step(out, "resolve-odin", [mise, "which", "odin"], env).splitlines()[1].strip()
    ffmpeg = provider.real_program("ffmpeg", mise, env)
    provider.real_program("ffprobe", mise, env)
    if not any(all(os.access(Path(folder) / tool, os.X_OK) for tool in ("ffmpeg", "ffprobe"))
               for folder in ("/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin")):
        raise SystemExit("install ffmpeg and ffprobe together in a directory used by default discovery")
    media = fixtures(out, ffmpeg, env)
    env["EMAKI_REST_MEDIA_MKV"] = str(media / "clip.mkv")
    for mode in fallback.check_modes.modes():
        packages = [*TESTS, CONSUMER]
        with ThreadPoolExecutor(max_workers=fallback.check_jobs.workers()) as pool:
            builds = {package: pool.submit(build, out, f"{mode}-{package.replace('/', '-')}", mode,
                                           odin, package, env) for package in packages}
            binaries = {package: job.result() for package, job in builds.items()}
        # Run in sequence so the native test packages each have the device to themselves.
        for package in TESTS:
            selected(out, f"{mode}-{package.replace('/', '-')}-test", binaries[package], package, env)
        for extension in ("mkv", "webm", "avi"):
            path = media / f"clip.{extension}"
            verify_pixels(offscreen(out, f"{mode}-{extension}", binaries[CONSUMER], path, env), path.name)
        offscreen(out, f"{mode}-invalid", binaries[CONSUMER], media / "invalid.mkv", env, expected=1)
        if enabled:
            for spec in CONTROLS:
                mutation(out, mode, odin, spec, media, env)


if __name__ == "__main__":
    main()
