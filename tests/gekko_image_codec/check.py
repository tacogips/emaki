"""Verify that Emaki decodes images only through Gekko's image_codec.

Run from the repository root: mise run verify:gekko-image-codec

1. Boundary: no private ImageIO code under odin/, and each planted violation is found.
2. The page_images tests in every selected mode, a run against a Gekko copy that reports
   every image property as a float, and a program that links the image and PDF packages.
3. Mutation controls: each edits one line of a private copy and must fail one named test.

Builds run at most two at a time, fewer when MISE_JOBS says so, each in its own directory under the Raven output directory. Nothing in the
checkout is edited.
"""

import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
PKG = "odin/page_images"
KEYS = "odin/mac/imageio"
CODEC = "vendor/gekko/image_codec"
# Odin test builds also read the codec's own test files, which import Gekko's fixtures.
TREES = (PKG, "odin/page", KEYS, CODEC, "vendor/gekko/tests/image_codec/fixtures")
IMAGEIO = re.compile(r"ImageIO\.framework|\bCGImage(?:Source|Destination)\w*|\bkCGImage(?:Source|Destination|Property)\w*")
IMPORT = re.compile(r'^\s*import\s+(?:\w+\s+)?"([^"]+)"', re.M)
FOREIGN = re.compile(r"^\s*foreign\s+import\s+\w+\s+(.+)$", re.M)
PAGE_NATIVE = re.compile(r"\bCG(?:Bitmap)?Context\w*|\bCGColorSpace\w*|\bCF[A-Z]\w*")

CONTROLS = (  # label, file, edit, test, text its failure must contain
    ("shown-truncated", f"{PKG}/native_darwin.odin", ("\tcase .Invalid_Argument, .Malformed, .Truncated,", "\tcase .Truncated:\n\t\treturn 1, 1, error_ok()\n\tcase .Invalid_Argument, .Malformed,"), "test_truncated_files_are_damaged", "damaged png cut"),
    ("empty-budget", f"{PKG}/render_darwin.odin", (" || budget == 0", ""), "test_thumbnail_limits", "budget case"),
    ("deck-gif", f"{PKG}/render_darwin.odin", ("{.PNG, .JPEG, .WebP, .TIFF}", "{.PNG, .JPEG, .WebP, .TIFF, .GIF}"), "test_open_error_mapping", "open_status(&s, gif)"),
    ("ignored-orientation", f"{PKG}/render_darwin.odin", ("\t\tformats = DECK_FORMATS,\n", "\t\tformats = DECK_FORMATS,\n\t\torientation = .Ignore,\n"), "test_scaled_orientations_match_upright", "scaled orientation"),
    ("no-row-poll", f"{PKG}/render_darwin.odin", ("if poll(cancel, .Row, y)", "if y % 64 == 0 && poll(cancel, .Row, y)"), "test_cancellation_at_every_barrier", "row 3: barrier never reached"),
)
PLANTED = (  # label, file, appended text
    ("private-decoder", "odin/planted/decode_darwin.odin", 'package planted\nforeign import io "system:ImageIO.framework"\n'),
    ("returned-keys", f"{KEYS}/keys.odin", "\nkCGImageSourceShouldCache: rawptr\n"),
    ("page-coregraphics", f"{PKG}/render_darwin.odin", '\nforeign import cg "system:CoreGraphics.framework"\n'),
    ("codec-bypassed", f"{PKG}/render_darwin.odin", None),
)


def production(root):
    for path in sorted((root / "odin").rglob("*.odin")):  # rglob does not follow odin/gekko
        if not path.name.endswith("_test.odin"):
            yield path.relative_to(root).as_posix(), path.read_text(encoding="utf-8")


def boundary(root):
    problems, seen = [], 0
    for rel, text in production(root):
        seen += 1
        folder = rel.rpartition("/")[0]
        for name in sorted(set(IMAGEIO.findall(text))):
            problems.append(f"{rel}: private ImageIO code {name!r}")
        if any(i.endswith("mac/imageio") for i in IMPORT.findall(text)):
            problems.append(f"{rel}: imports the retired key package")
        if folder == KEYS and re.search(r"^\s*(?:foreign|import)\b|::|^\s*\w+\s*:", re.sub(r"//.*", "", text), re.M):
            problems.append(f"{rel}: the retired key package declares something")
        if folder == PKG:
            for library in FOREIGN.findall(text):
                if library.strip() != '"system:System"':
                    problems.append(f"{rel}: foreign import {library.strip()}")
            if any("sys/darwin" in i for i in IMPORT.findall(text)) or PAGE_NATIVE.search(text):
                problems.append(f"{rel}: private CoreFoundation or CoreGraphics code")
    if not seen:
        problems.append("no production sources found")
    for name in ("native_darwin.odin", "render_darwin.odin"):
        path = root / PKG / name
        if not path.is_file() or f"../../{CODEC}" not in IMPORT.findall(path.read_text(encoding="utf-8")):
            problems.append(f"{PKG}/{name}: does not use {CODEC}")
    return problems


def copy_trees(target):
    for tree in TREES:
        if tree == KEYS and not (REPO / tree).is_dir():
            continue  # the retired package may be removed; the controls still create it
        shutil.copytree(REPO / tree, target / tree, ignore=shutil.ignore_patterns("__pycache__"))
    return target


def edit(path, old, new):
    text = path.read_text(encoding="utf-8")
    if text.count(old) != 1:
        raise RuntimeError(f"edit anchor {old!r} occurs {text.count(old)} times in {path}")
    path.write_text(text.replace(old, new), encoding="utf-8")


class Gate:
    def __init__(self):
        self.run = Path(tempfile.mkdtemp(prefix="gekko-image-codec-check.", dir=raven_home.output_dir()))
        self.failures = []

    def report(self, name, problem=None):
        print(f"{'FAIL' if problem else 'ok':4} {name}{': ' + problem if problem else ''}", flush=True)
        if problem:
            self.failures.append(name)

    def scratch(self, name):
        """A private scratch directory and the environment of one foreground child."""
        scratch = self.run / f"{name}.tmp"
        scratch.mkdir()
        return dict(os.environ, TMPDIR=str(scratch), TMP=str(scratch), TEMP=str(scratch), PAGE_IMAGES_TMP=str(scratch),
                    MISE_JOBS="1")

    def command(self, name, argv):
        """One foreground child with a private scratch directory and a complete log."""
        env = self.scratch(name)
        log = self.run / f"{name}.log"
        with log.open("w") as out:
            code = subprocess.run(argv, cwd=REPO, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=check_jobs.TIMEOUT, check=False).returncode
        return code, log.read_text(errors="replace"), log

    def tests(self, name, root, mode="none", test=None, defines=()):
        flags = ["-vet", f"-o:{mode}", "-define:IMAGE_CODEC_TEST_HOOKS=true",
                 "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", *defines]
        code, text = check_jobs.test_binary(root / PKG, self.run / name, [f"page_images.{test}"] if test else [], flags,
                                            cwd=REPO, env=self.scratch(name))
        log = self.run / f"{name}.log"
        log.write_text(text + f"\nexit {code}\n")
        return code, text, log

    def passing(self, name, count, **options):
        code, text, log = self.tests(name, **options)
        ok = code == 0 and re.search(rf"Finished {count} tests? in .*successful", text)
        return name, None if ok else f"exit {code}, expected {count} passing tests, see {log}"

    def float_properties(self):
        """The retired native_float_props seam: Gekko sees every number as a float."""
        root = copy_trees(self.run / "float")
        edit(root / CODEC / "decode_darwin.odin", "bool(CF.NumberIsFloatType(number))", "(bool(CF.NumberIsFloatType(number)) || true)")
        return self.passing("float-properties", 1, root=root, test="test_floating_metadata_is_rejected", defines=("-define:PAGE_IMAGES_FLOAT_PROPS=true",))

    def coexist(self, mode):
        name = f"coexist-{mode}"
        binary = self.run / name
        code, _, log = self.command(f"{name}-build", ["odin", "build", "tests/gekko_image_codec/coexist", "-thread-count:1", "-collection:emaki=odin", f"-o:{mode}", f"-out:{binary}"])
        if code != 0:
            return name, f"build exit {code}, see {log}"
        code, text, log = self.command(name, [str(binary)])
        ok = code == 0 and "COEXIST image=true 2x1 first=[12, 34, 56, 255] pdf_refused=true" in text
        return name, None if ok else f"exit {code}, see {log}"

    def control(self, label, file, change, test, needle):
        name = f"control-{label}"
        root = copy_trees(self.run / label)
        edit(root / file, *change)
        code, text, log = self.tests(name, root, test=test)
        # A build failure or a run without the test is not detection.
        ok = code != 0 and "Finished 1 test in" in text and needle in text
        return name, None if ok else f"exit {code}, {test} did not fail with {needle!r}, see {log}"

    def boundary_controls(self):
        for label, file, text in PLANTED:
            root = copy_trees(self.run / f"planted-{label}")
            if problems := boundary(root):
                self.report(f"planted-{label}", f"clean copy already fails: {problems}")
                continue
            path = root / file
            if text is None:
                edit(path, f'import codec "../../{CODEC}"\n', "")
            else:
                path.parent.mkdir(parents=True, exist_ok=True)
                with path.open("a", encoding="utf-8") as out:
                    out.write(text)
            found = [p for p in boundary(root) if p.startswith(file)]
            self.report(f"planted-{label}", None if found else "the boundary check accepted it")

    def main(self):
        enabled = fault_controls.wanted("verify:gekko-image-codec",
                                        [(label, file, edit[0]) for label, file, edit, *_ in CONTROLS])
        started = time.time()
        problems = boundary(REPO)
        self.report("boundary", "; ".join(problems) or None)
        self.boundary_controls()
        count = sum(len(re.findall(r"^@\(test\)", p.read_text(encoding="utf-8"), re.M)) for p in (REPO / PKG).glob("*_test.odin"))
        jobs = [lambda m=m: self.passing(f"tests-{m}", count, root=REPO, mode=m) for m in check_modes.modes()]
        jobs += [lambda m=m: self.coexist(m) for m in check_modes.modes()]
        jobs.append(self.float_properties)
        if enabled:
            jobs += [lambda c=c: self.control(*c) for c in CONTROLS]
        with concurrent.futures.ThreadPoolExecutor(check_jobs.workers()) as pool:
            for future in [pool.submit(j) for j in jobs]:
                try:
                    self.report(*future.result())
                except Exception as error:  # a crash of the gate is a failure
                    self.report("gate", f"{type(error).__name__}: {error}")
        print(f"gekko-image-codec: {'FAIL' if self.failures else 'PASS'} in {time.time() - started:.0f}s, logs in {self.run}")
        return 1 if self.failures else 0


if __name__ == "__main__":
    sys.exit(Gate().main())
