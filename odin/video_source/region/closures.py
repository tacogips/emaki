"""Check the five region programs against compiler inputs and linked frameworks."""
import json
from pathlib import Path
import re
import subprocess
import sys

from benchmark.inputs import PACKAGES, SHADERS, ROOT

sys.path.insert(0, str(ROOT / "scripts"))
import raven_home
sys.path.append(str(Path(__file__).resolve().parents[3] / "scripts"))
import check_jobs  # noqa: E402

REGION = "odin/video_source/region/"
BRIDGE = "odin/video_source"
DECISIONS = BRIDGE + "/decisions"
REPLAY = "vendor/raven/quint-odin"
GPU = "vendor/gekko/gpu"
NATIVE = {BRIDGE, "odin/media_playback", "odin/media_playback/fixture_gen",
          "odin/media_playback/avfoundation", "odin/rich", "vendor/gekko/gputest",
          "vendor/gekko/pixel_buffer"}
ENTRIES = {
    "vectors": {DECISIONS},
    "replay": {DECISIONS, REPLAY},
    "commands": {DECISIONS, REPLAY},
    "benchmark": NATIVE,
    "consumer": NATIVE | {GPU},
}


def run(*cmd):
    print("+", *cmd, flush=True)
    p = subprocess.run(cmd, cwd=ROOT, text=True, capture_output=True, timeout=check_jobs.TIMEOUT)
    print(p.stdout, p.stderr, "exit", p.returncode, sep="\n", flush=True)
    if p.returncode or p.stderr:
        raise ValueError(f"command failed or emitted diagnostics: {cmd[0]}")
    return p.stdout


def audit_files(name, inventory, compiler):
    entry = REGION + name
    native = name in ("benchmark", "consumer")
    packages, shaders, direct = set(), set(), set()
    if set(inventory) != {"source_files", "load_files"}:
        raise ValueError("wrong compiler inventory")
    for group, paths in inventory.items():
        if not isinstance(paths, list) or len(set(paths)) != len(paths):
            raise ValueError("invalid dependency list")
        for item in paths:
            path = Path(item).resolve(strict=True)
            if path.is_relative_to(compiler):
                continue
            local = path.relative_to(ROOT)
            if group == "load_files":
                shaders.add(local.as_posix())
                continue
            if path.suffix != ".odin" or path.name.endswith("_test.odin"):
                raise ValueError(f"unexpected source {local}")
            package = local.parent.as_posix()
            packages.add(package)
            if package == entry:
                code = re.sub(r"//[^\n]*", "", path.read_text())
                if re.search(r"\b(?:foreign|MTL\w*|Metal|objc_msgSend|dlopen|dlsym)\b", code):
                    raise ValueError(f"native binding in {local}")
                for imp in re.findall(r'(?m)^\s*import\s+(?:\w+\s+)?"([^"]+)"', code):
                    if imp.startswith(("base:", "core:")):
                        if "darwin" in imp and not (native and imp == "core:sys/darwin/ObjectiveC"):
                            raise ValueError(f"unexpected platform import {imp}")
                        continue
                    direct.add((path.parent / imp).resolve(strict=True).relative_to(ROOT).as_posix())
    expected = PACKAGES - {REGION + "benchmark"} if native else ENTRIES[name]
    if packages != expected | {entry} or direct != ENTRIES[name] or shaders != (SHADERS if native else set()):
        raise ValueError(f"{name} packages={packages ^ (expected | {entry})} direct={direct ^ ENTRIES[name]} loads={shaders}")
    print(name, "closure", sorted(packages), "direct", sorted(direct), "loads", sorted(shaders))


def linkage(name, output):
    libs = [line.strip().split(" (", 1)[0] for line in output.splitlines()[1:]]
    if not libs or not all(p.startswith(("/usr/lib/", "/System/Library/Frameworks/")) for p in libs):
        raise ValueError(f"non-system or missing libraries in {name}")
    for framework in ("Metal", "AVFoundation", "CoreVideo", "CoreMedia"):
        if any("/" + framework + ".framework/" in lib for lib in libs) != (name in ("consumer", "benchmark")):
            raise ValueError(f"wrong {framework} linkage in {name}")


def verify(work):
    compiler = Path(run("odin", "root").strip()).resolve(strict=True)
    for name in ENTRIES:
        exe = work / name
        out = exe.with_suffix(".json")
        args = ["odin", "build", REGION + name, "-vet", "-strict-style", "-warnings-as-errors",
                "-export-dependencies:json", "-export-dependencies-file:" + str(out), "-out:" + str(exe)]
        if name in ("consumer", "benchmark"):
            args.extend(["-define:VIDEO_SOURCE_COUNTERS=true", "-define:PIXEL_BUFFER_COUNTERS=true"])
        if run(*args):
            raise ValueError(f"unexpected compiler output for {name}")
        audit_files(name, json.loads(out.read_text()), compiler)
        linkage(name, run("otool", "-L", exe))
    print("PASS 5 region dependency and linkage checks")


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    if not folder.is_absolute() or not folder.parent.resolve(strict=True).is_relative_to(raven_home.output_dir(ROOT)):
        raise ValueError("expected a new output directory under the Raven output directory")
    folder.mkdir(mode=0o700)
    verify(folder)
