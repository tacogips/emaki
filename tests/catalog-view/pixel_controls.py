"""Exercise real catalog draws with one isolated renderer edit per control."""
import hashlib
import json
from pathlib import Path
import re

import pixels

PACKAGES = {Path("odin") / name for name in
            "catalog_view heightmap page page_catalog pdf_cache pdf_reader pdf_viewport".split()}
PACKAGES |= {Path("vendor/gekko") / name for name in
             "gpu gputest gputest/lifecycle images metal paths text".split()}
TARGET = Path("odin/pdf_reader/pages.odin")
EDITS = {
    "order": ("\n\tfor h in d.highlights {", "\n\t#reverse for h in d.highlights {"),
    "clip": ("texture = tex, bounds = d.bounds, clip = d.clip",
             "texture = tex, bounds = d.bounds, clip = d.bounds"),
}


def sources(root):
    return {p.relative_to(root): p.read_bytes() for folder in PACKAGES
            for p in (root / folder).iterdir() if p.suffix in {".odin", ".metal"}}


def inventory(root, report, compiler, expected):
    local = set()
    for entry in json.loads(report.read_text())["source_files"]:
        p = (root / entry).resolve(strict=True)
        if p.is_relative_to(compiler):
            continue
        rel = p.relative_to(root.resolve())
        if rel in local or rel not in expected or p.read_bytes() != expected[rel]:
            raise ValueError(f"unexpected staged source {rel}")
        local.add(rel)
    if {p.parent for p in local} != PACKAGES or not {TARGET, Path("odin/catalog_view/gpu_test.odin")} <= local:
        raise ValueError("incomplete staged catalog closure")
    return {str(p): hashlib.sha256(expected[p]).hexdigest() for p in sorted(local)}


def exercise(g, root, validate):
    _, compiler, _ = g.run("pixel-compiler", ["odin", "root"])
    compiler = Path(compiler.strip()).resolve(strict=True)
    staged = g.evidence / "pixel-control"
    staged.mkdir()
    original = sources(root)
    for rel, data in original.items():
        p = staged / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        if rel != TARGET:
            p.chmod(0o444)
    target = staged / TARGET

    def capture(label, expected, control=False):
        folder = g.evidence / ("pixels-" + label)
        folder.mkdir()
        report = g.evidence / (label + "-sources.json")
        rc, out, err = g.run("pixels-" + label, [
            "odin", "test", "odin/catalog_view", "-vet", "-debug", "-o:none",
            "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-define:ODIN_TEST_NAMES=catalog_view.test_gpu_pixels_1x,catalog_view.test_gpu_pixels_2x",
            "-export-dependencies:json", f"-export-dependencies-file:{report}",
            f"-out:{g.evidence / 'pixel-tests'}"], cwd=staged,
            extra_env={"MTL_DEBUG_LAYER": "1", "CATALOG_PIXELS": str(folder)}, ok=(0, 1) if control else (0,))
        text = out + err
        if sources(staged) != expected:
            raise ValueError("catalog control source drift")
        digests = inventory(staged, report, compiler, expected)
        if label == "order" and rc != 1:
            raise ValueError("native order regression escaped")
        if rc == 0:
            validate(text, 2, label)
        else:
            errors = [line for line in text.splitlines() if line.startswith("[ERROR]")]
            if (label != "order" or len(errors) != 4
                    or sorted(re.findall(r"^ - catalog_view.test_gpu_pixels_([12])x\s", text, re.M)) != ["1", "2"]
                    or not all(
                    "red then blue: got" in line or "blue then red: got" in line for line in errors)
                    or not re.search(r"^Finished 2 tests in .* All tests failed\.$", text, re.M)
                    or "Metal API Validation Enabled" not in text or "Memory tracking is enabled" not in text):
                raise ValueError(f"unexpected catalog failure in {label}")
        file_hashes = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in folder.iterdir()}
        g.facts["pixels-" + label] = {"files": file_hashes, "sources": digests}
        if not control:
            pixels.verify(folder)
        return folder, file_hashes

    baseline, hashes = capture("baseline", original)
    for label, (before, after) in EDITS.items():
        if original[TARGET].count(before.encode()) != 1:
            raise ValueError(f"ambiguous catalog edit {label}")
        changed = original[TARGET].replace(before.encode(), after.encode())
        try:
            target.write_bytes(changed)
            folder, got = capture(label, {**original, TARGET: changed}, True)
            if got.keys() != hashes.keys():
                raise ValueError("missing mutant frames")
            for scale in (1, 2):
                prefix = f"{scale}x-"
                images = {name: (folder / (prefix + name + ".rgba")).read_bytes()
                          for name in pixels.FRAMES}
                probe = "forward@33,34" if label == "order" else "image@64,130"
                try:
                    pixels.audit(images, scale)
                except ValueError as exc:
                    if not str(exc).startswith(f"{scale}x {probe} offset 0,0:"):
                        raise
                else:
                    raise ValueError(f"{label} escaped independent pixel probes")
                for frame in pixels.FRAMES:
                    name = prefix + frame + ".rgba"
                    clean = (baseline / name).read_bytes()
                    mutant = (folder / name).read_bytes()
                    if len(clean) != len(mutant):
                        raise ValueError("invalid mutant size")
                    if label == "order":
                        if frame in ("paper", "image", "hover", "leave", "red") and clean != mutant:
                            raise ValueError("unexpected change before highlight order")
                        if frame in ("forward", "reverse"):
                            other = "forward" if frame == "reverse" else "reverse"
                            if got[name] != hashes[prefix + other + ".rgba"] or clean == mutant:
                                raise ValueError("unexpected highlight order result")
                    elif frame == "paper":
                        if clean != mutant:
                            raise ValueError("clip edit changed placeholder")
                    elif frame == "image":
                        # Image extends to y=168.25, the inherited clip ends at 128.75.
                        for y, expected in ((78, (96, 64, 121, 255)), (140, (96, 64, 121, 255))):
                            i = 4 * (y*scale * 248*scale + 72*scale)
                            if tuple(mutant[i:i+4]) != expected or tuple(clean[i:i+4]) != (
                                    pixels.CLEAR if y == 140 else expected):
                                raise ValueError("unexpected image clip control")
        finally:
            target.write_bytes(original[TARGET])
        _, restored = capture(label + "-restored", original)
        if restored != hashes:
            raise ValueError("restored catalog pixels differ")
        g.say(f"catalog {label}: 1x and 2x semantic mismatch and restoration verified")
