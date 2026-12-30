"""Audit compiler source closures, direct bindings, and consumer linkage separately."""
import json
from pathlib import Path
import re
import subprocess
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home
import check_jobs  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
MEDIA = "odin/media_playback"
VIDEO = "odin/video_source"
GEKKO = "vendor/gekko"
BASE = {MEDIA, "odin/document", "odin/rich"}
BRIDGE = BASE | {VIDEO, VIDEO+"/decisions", GEKKO+"/gpu", GEKKO+"/pixel_buffer"}
NATIVE = BRIDGE | {VIDEO+"/validation", GEKKO+"/gputest", MEDIA+"/avfoundation", MEDIA+"/fixture_gen"}


def require(condition, detail):
    if not condition:
        raise ValueError(detail)


def bindings():
    allowed = {"base:intrinsics", "base:runtime", "core:c/libc", "core:sync",
               "../media_playback", "decisions", "../../vendor/gekko/gpu", "../../vendor/gekko/pixel_buffer"}
    libraries, called = [], []
    for package in (VIDEO, VIDEO+"/decisions"):
        for file in (ROOT/package).glob("*.odin"):
            text = file.read_text()
            if file.name.endswith("_test.odin"):
                require("#+test" in text.splitlines()[:3], file)
                continue
            code = re.sub(r"//[^\n]*", "", text)
            for foreign, path in re.findall(r'(?m)^\s*(foreign\s+)?import\s+(?:\w+\s+)?"([^"]+)"', code):
                if foreign:
                    libraries.append(path)
                else:
                    require(path in allowed, (file, path))
            called += re.findall(r"(?m)^\s*(\w+)\s*::\s*proc\b[^\n]*---\s*$", code)
            require(not re.search(r"\b(?:MTL\w*|Metal|CAMetalLayer|objc_msgSend|dlopen|dlsym)\b", code), file)
    require(sorted(libraries) == ["system:CoreFoundation.framework", "system:CoreVideo.framework"], libraries)
    require(sorted(called) == ["CFRelease", "CVPixelBufferCreateWithBytes", "CVPixelBufferGetBytesPerRow",
                               "CVPixelBufferGetIOSurface"], called)
    print("bridge foreign libraries", libraries, "symbols", called)


def closure(work, name, entry, required, exact):
    out = work/(name+".json")
    cmd = ["odin", "build", entry, "-build-mode:obj", "-no-entry-point", "-vet",
           "-warnings-as-errors", "-export-dependencies:json",
           "-export-dependencies-file:"+str(out), "-out:"+str(work/(name+".o"))]
    if VIDEO in required or MEDIA+"/avfoundation" in required:
        cmd.append("-define:VIDEO_SOURCE_COUNTERS=true")
    print("+", *cmd, flush=True)
    subprocess.run(cmd, cwd=ROOT, check=True, timeout=check_jobs.TIMEOUT)
    paths = {Path(p).resolve() for p in json.loads(out.read_text())["source_files"]}
    local = {p.relative_to(ROOT) for p in paths if p.is_relative_to(ROOT)}
    require(not any(p.name.endswith("_test.odin") for p in local), f"test source in {entry}")
    dirs = {str(p.parent) for p in local}
    print(entry, sorted(dirs), flush=True)
    require(required <= dirs, (entry, "missing", required-dirs))
    extra = {p for p in dirs-required if exact or not p.startswith(GEKKO+"/")}
    require(not extra, (entry, "extra", extra))
    if entry in (VIDEO, VIDEO+"/consumer"):
        require(not any(x.startswith(GEKKO+"/gputest") for x in dirs), "test fixture leaked into bridge")


def linkage(work):
    exe = work/"native"
    subprocess.run(["odin", "build", VIDEO+"/native", "-define:VIDEO_SOURCE_COUNTERS=true",
                    "-out:"+str(exe)], cwd=ROOT, check=True, timeout=check_jobs.TIMEOUT)
    output = subprocess.check_output(["otool", "-L", exe], text=True, timeout=check_jobs.TIMEOUT)
    print(output)
    libraries = [line.strip().split(" (", 1)[0] for line in output.splitlines()[1:]]
    require(all(p.startswith(("/usr/lib/", "/System/Library/Frameworks/")) for p in libraries), libraries)
    for framework in ("Metal", "AVFoundation", "CoreVideo", "CoreMedia"):
        require(any("/"+framework+".framework/" in p for p in libraries), framework)


def verify(work):
    bindings()
    for name, entry, required, exact in [
        ("parent", MEDIA, BASE, True),
        ("consumer", MEDIA+"/consumer", BASE | {MEDIA+"/consumer"}, True),
        ("adapter", MEDIA+"/avfoundation", BASE | {MEDIA+"/avfoundation"}, True),
        ("fixture", MEDIA+"/fixture_gen", {MEDIA+"/fixture_gen"}, True),
        ("smoke", MEDIA+"/native_smoke", BASE | {MEDIA+"/native_smoke", MEDIA+"/avfoundation", MEDIA+"/fixture_gen"}, True),
        ("bridge", VIDEO, BRIDGE, False),
        ("video-consumer", VIDEO+"/consumer", BRIDGE | {VIDEO+"/consumer"}, False),
        ("native", VIDEO+"/native", NATIVE | {VIDEO+"/native"}, False),
        ("benchmark", VIDEO+"/benchmark", NATIVE | {VIDEO+"/benchmark"}, False),
    ]:
        closure(work, name, entry, required, exact)
    linkage(work)
    print("PASS 9 compiler closures, bridge bindings, linked libraries")


if __name__ == "__main__":
    verify(Path(tempfile.mkdtemp(prefix="video-deps.", dir=raven_home.output_dir())))
