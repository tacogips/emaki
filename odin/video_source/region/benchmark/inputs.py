"""Fingerprint the Odin compiler's source and #load inventory for each benchmark."""
import hashlib
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[4]
PACKAGES = set("""
odin/document odin/rich odin/media_playback odin/media_playback/avfoundation
odin/media_playback/fixture_gen odin/video_source odin/video_source/decisions
odin/video_source/region/benchmark vendor/gekko/gpu vendor/gekko/gputest
vendor/gekko/gputest/lifecycle vendor/gekko/metal vendor/gekko/pixel_buffer
vendor/gekko/pixel_buffer/decisions
""".split())
SHADERS = {"vendor/gekko/metal/shaders.metal", "vendor/gekko/pixel_buffer/draw.metal"}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inventory(export, compiler_root, root=ROOT):
    data = json.loads(export.read_text())
    if not isinstance(data, dict) or set(data) != {"source_files", "load_files"}:
        raise ValueError("missing compiler inventory")
    packages, shaders, hashes = set(), set(), {}
    for group, paths in data.items():
        if not isinstance(paths, list) or not paths:
            raise ValueError("empty compiler inventory")
        for name in paths:
            if not isinstance(name, str) or not Path(name).is_absolute():
                raise ValueError("invalid compiler path")
            path = Path(name).resolve(strict=True)
            if path.is_relative_to(root):
                key = path.relative_to(root).as_posix()
                if group == "load_files":
                    if key not in SHADERS:
                        raise ValueError(f"unexpected shader {key}")
                    shaders.add(key)
                else:
                    package = path.parent.relative_to(root).as_posix()
                    if package not in PACKAGES or path.suffix != ".odin" or path.name.endswith("_test.odin"):
                        raise ValueError(f"unexpected benchmark source {key}")
                    packages.add(package)
            elif path.is_relative_to(compiler_root):
                key = "toolchain/" + path.relative_to(compiler_root).as_posix()
            else:
                raise ValueError(f"unexpected external source {path}")
            if key in hashes:
                raise ValueError(f"duplicate source {key}")
            hashes[key] = digest(path)
    if packages != PACKAGES or shaders != SHADERS or "odin/video_source/region/benchmark/main.odin" not in hashes:
        raise ValueError("incomplete benchmark dependency closure")
    return hashes


def transcript_hashes(out, mode):
    names = [f"{mode}-{phase}.{suffix}" for phase in ("build", "run")
             for suffix in ("json", "stdout", "stderr")]
    names.append(f"{mode}-inputs.json")
    return {name: digest(out / name) for name in names}
