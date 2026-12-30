"""Isolated Metal regressions for the ordered pass. No source checkout edits."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home

ROOT = Path(__file__).resolve().parents[2]
VP = "odin/video_pass"
EMIT = "emit :: proc(ctx: vs.Pass_Context, w: ^Walk, stage: Stage) -> pb.Status {"
# Retain the placeholder's controls and flush them after the next ordinary
# sibling in this traversal. The original paint functions are unchanged.
DELAY = """late: Walk
@(private)
flush_late: bool
@(private)
emit :: proc(ctx: vs.Pass_Context, w: ^Walk, stage: Stage) -> pb.Status {
	if stage == .Matte {flush_late = false}
	if stage == .Controls && !w.place.selected {
		late, flush_late = w^, true
		return .Ok
	}
	st := immediate(ctx, w, stage)
	if st == .Ok && stage == .Ordinary && flush_late {
		flush_late = false
		return immediate(ctx, &late, .Controls)
	}
	return st
}

@(private)
immediate :: proc(ctx: vs.Pass_Context, w: ^Walk, stage: Stage) -> pb.Status {"""
CASES = [
    ("glyph_load_exterior", "odin/rich_paint/ordered.odin",
     "draw.scissor = {u32(c.left),u32(c.top),u32(c.right),u32(c.bottom)}",
     "_ = c\n\t\t\t\t\tdraw.scissor = sc"),
    ("controls_occluded", VP + "/walk.odin", EMIT, DELAY),
    ("negative_origin_uv", VP + "/geometry.odin",
     "return {{x0, y0, x1-x0, y1-y0},", "return {{x.lo, y.lo, x.hi-x.lo, y.hi-y.lo},"),
    ("failure_before_second", VP + "/walk.odin",
     "for &entry in b.entries[:b.count] {\n\t\tif entry.result.phase != .Ready",
     "for &entry in b.entries[:min(1, b.count)] {\n\t\tif entry.result.phase != .Ready"),
]


def verify():
    if not fault_controls.wanted("test:video-pass", [row[:3] for row in CASES]):
        return
    with tempfile.TemporaryDirectory(dir=raven_home.output_dir(), prefix="pass-mutants.") as tmp:
        tree = Path(tmp)
        for name in ("vendor", "tests"):
            (tree / name).symlink_to(ROOT / name, target_is_directory=True)
        (tree / "odin").mkdir()
        for folder in (ROOT / "odin").iterdir():
            dest = tree / "odin" / folder.name
            if folder.name in ("rich_paint", "video_pass"):
                shutil.copytree(folder, dest, ignore=shutil.ignore_patterns(".git", "__pycache__"))
            elif folder.is_dir():
                dest.symlink_to(folder, target_is_directory=True)

        def run(label, editor, witness, needle=None):
            package = tree / VP
            if editor:
                package /= "editor"
            argv = ["odin", "test", str(package), "-vet", "-debug",
                    "-define:ODIN_TEST_NAMES=" + witness, "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                    "-out:" + str(tree / label)]
            print(argv, flush=True)
            result = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                    text=True, timeout=300, env=dict(os.environ, MTL_DEBUG_LAYER="1"))
            log = result.stdout
            print(label, result.returncode, log, sep="\n", flush=True)
            if "Metal API Validation Enabled" not in log or "Error:" in log:
                raise RuntimeError("invalid environment or compilation failure " + label)
            function = "glyph_load_exterior" if editor else witness.split(".")[-1]
            if needle is None:
                if result.returncode or "Finished 1 test in " not in log or "The test was successful." not in log:
                    raise RuntimeError("failed control " + label)
            elif (result.returncode != 1 or "Finished 1 test in " not in log or "The test failed." not in log
                  or not any("[ERROR]" in line and f":{function}()] {needle} " in line
                             for line in log.splitlines())):
                raise RuntimeError("missing named regression " + label)

        for name, path, old, new in CASES:
            source = tree / path
            text = source.read_text()
            if text.count(old) != 1:
                raise ValueError("mutation target drift " + name)
            editor = name == "glyph_load_exterior"
            witness = {
                "glyph_load_exterior": "video_pass_editor.editor_generation_and_damage",
                "controls_occluded": "video_pass.ordered_fallback_and_command_disposition",
                "negative_origin_uv": "video_pass.decoded_opposite_slots_and_late_failure",
                "failure_before_second": "video_pass.decoded_opposite_slots_and_late_failure",
            }[name]
            run(name + "-baseline", editor, witness)
            try:
                source.write_text(text.replace(old, new))
                run(name, editor, witness, name)
            finally:
                source.write_text(text)
            if source.read_bytes() != (ROOT / path).read_bytes():
                raise ValueError("production source changed " + path)
            run(name + "-restored", editor, witness)


if __name__ == "__main__":
    verify()
