"""Exercise real catalog draws with one isolated renderer edit per control."""
from collections import namedtuple
import hashlib
import json
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

import pixels

PACKAGES = {Path("odin") / name for name in
            "catalog_view heightmap page page_catalog pdf_cache pdf_reader pdf_viewport".split()}
PACKAGES |= {Path("vendor/gekko") / name for name in
             "gpu gputest gputest/frame gputest/lifecycle images metal paths text ui".split()}
TARGET = Path("odin/pdf_reader/pages.odin")
VIEW = Path("odin/catalog_view/view.odin")
EDITS = {
    "hover": (VIEW, "hover  = v.has_hover && v.hover == cell.page,", "hover  = false,"),
    "order": (TARGET, "\n\tfor h in d.highlights {", "\n\t#reverse for h in d.highlights {"),
    "clip": (TARGET, "texture = tex, bounds = d.bounds, clip = d.clip",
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
    if {p.parent for p in local} != PACKAGES or not {TARGET, VIEW, Path("odin/catalog_view/gpu_test.odin")} <= local:
        raise ValueError("incomplete staged catalog closure")
    return {str(p): hashlib.sha256(expected[p]).hexdigest() for p in sorted(local)}


FLAGS = ("-build-mode:test", "-vet", "-debug", "-o:none",
         "-define:ODIN_TEST_TRACK_MEMORY=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true")
Build = namedtuple("Build", "binary digest sources root expected")


class Binaries:
    """Control test binaries. A clean root is compiled once, tests are selected when it runs,
    and each reuse first checks that neither the binary nor the root's sources changed."""

    def __init__(self, g):
        self.g, self.clean = g, {}
        _, compiler, _ = g.run("controls-compiler", ["odin", "root"])
        self.compiler = Path(compiler.strip()).resolve(strict=True)

    def compile(self, label, root, expected):
        """One compilation with its own compiler report. A label is never built twice."""
        report = self.g.evidence / (label + "-sources.json")
        binary = self.g.evidence / (label + ".test")
        if report.exists() or binary.exists():
            raise ValueError(f"duplicate control build {label}")
        self.g.run(label + "-build", [
            "odin", "build", "odin/catalog_view", *FLAGS,
            "-export-dependencies:json", f"-export-dependencies-file:{report}",
            f"-out:{binary}"], cwd=root)
        if sources(root) != expected:
            raise ValueError("catalog control source drift")
        digests = inventory(root, report, self.compiler, expected)
        return Build(binary, hashlib.sha256(binary.read_bytes()).hexdigest(), digests, root, expected)

    def reuse(self, root, expected):
        key = Path(root).resolve()
        if key not in self.clean:
            self.clean[key] = self.compile(f"controls-clean-{key.name}", root, expected)
        build = self.clean[key]
        if build.expected != expected:
            raise ValueError("catalog control source drift")
        self.check(build)
        return build

    def check(self, build):
        if (not build.binary.is_file() or
                hashlib.sha256(build.binary.read_bytes()).hexdigest() != build.digest or
                sources(build.root) != build.expected):
            raise ValueError("catalog control binary or source drift")

    def run(self, name, build, tests, **options):
        self.check(build)
        result = self.g.run(name, [str(build.binary), "-tests:" + ",".join(tests)],
                            cwd=build.root, **options)
        self.check(build)
        return result


def exercise(g, root, validate, binaries, enabled=None):
    if enabled is None:
        enabled = fault_controls.wanted("test:pdf-window", [
            (name, row[0], row[1]) for name, row in EDITS.items()
        ], root)
    staged = g.evidence / "pixel-control"
    staged.mkdir()
    original = sources(root)
    for rel, data in original.items():
        p = staged / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_bytes(data)
        p.chmod(0o444)

    def capture(label, expected, control=False, cwd=staged):
        folder = g.evidence / ("pixels-" + label)
        folder.mkdir()
        build = (binaries.compile("pixels-" + label, cwd, expected) if control
                 else binaries.reuse(cwd, expected))
        rc, out, err = binaries.run(
            "pixels-" + label, build,
            ["catalog_view.test_gpu_pixels_1x", "catalog_view.test_gpu_pixels_2x"],
            extra_env={"MTL_DEBUG_LAYER": "1", "CATALOG_PIXELS": str(folder)}, ok=(0, 1) if control else (0,))
        text = out + err
        digests = build.sources
        if label in ("order", "hover") and rc != 1:
            raise ValueError(f"native {label} regression escaped")
        if rc == 0:
            validate(text, 2, label)
        else:
            errors = [line for line in text.splitlines() if line.startswith("[ERROR]")]
            wanted = {"order": ["blue then red: got", "red then blue: got",
                                "forward capture rejects reversed order",
                                "reverse capture rejects forward order"] * 2,
                      "hover": ["hover outer band"] * 2,
                      # The native clipped_pt probe samples cell 0's real
                      # image below the inherited clip, so the clip mutation
                      # fails the Odin tests directly, not only pixels.py.
                      "clip": ["outside the clip stays clear",
                               "forward highlights respect inherited clip",
                               "ordered highlights respect inherited clip",
                               "lasso respects inherited clip",
                               "clipped portion of fitted image is clear"] * 2}.get(label, [])
            found = [msg for line in errors for msg in set(wanted) if msg in line]
            if (not wanted or len(errors) != len(wanted) or sorted(found) != sorted(wanted)
                    or sorted(re.findall(r"^ - catalog_view.test_gpu_pixels_([12])x\s", text, re.M)) != ["1", "2"]
                    or not re.search(r"^Finished 2 tests in .* All tests failed\.$", text, re.M)
                    or "Metal API Validation Enabled" not in text or "Memory tracking is enabled" not in text):
                raise ValueError(f"unexpected catalog failure in {label}")
        file_hashes = {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in folder.iterdir()}
        g.facts["pixels-" + label] = {"files": file_hashes, "sources": digests}
        if not control:
            pixels.verify(folder)
        return folder, file_hashes

    _, clean_hashes = capture("clean", original, cwd=root)
    baseline, hashes = capture("baseline", original)
    if hashes != clean_hashes:
        raise ValueError("staged captures differ from clean checkout")
    if not enabled:
        return
    for label, (rel, before, after) in EDITS.items():
        target = staged / rel
        if original[rel].count(before.encode()) != 1:
            raise ValueError(f"ambiguous catalog edit {label}")
        changed = original[rel].replace(before.encode(), after.encode())
        try:
            target.chmod(0o644)
            target.write_bytes(changed)
            target.chmod(0o444)
            folder, got = capture(label, {**original, rel: changed}, True)
            if got.keys() != hashes.keys():
                raise ValueError("missing mutant frames")
            for scale in (1, 2):
                prefix = f"{scale}x-"
                images = {name: (folder / (prefix + name + ".rgba")).read_bytes()
                          for name in pixels.FRAMES}
                probe = {"order": "forward@33,34", "clip": "image@64,130", "hover": "hover@68,9"}[label]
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
                    if label == "hover":
                        if frame == "hover":
                            if got[name] != hashes[prefix + "image.rgba"] or clean == mutant:
                                raise ValueError("hover removal did not restore unhovered image")
                        elif frame not in ("stroke", "clipped", "cancel") and clean != mutant:
                            raise ValueError(f"unexpected hover edit effect on {name}")
                    elif label == "order":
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
            target.chmod(0o644)
            target.write_bytes(original[rel])
            target.chmod(0o444)
        _, restored = capture(label + "-restored", original)
        if restored != hashes:
            raise ValueError("restored catalog pixels differ")
        g.say(f"catalog {label}: 1x and 2x semantic mismatch and restoration verified")
    _, final = capture("clean-after", original, cwd=root)
    if final != clean_hashes:
        raise ValueError("clean catalog changed after controls")
