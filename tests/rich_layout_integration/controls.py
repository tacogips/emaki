"""Run with mise exec -- python -B tests/rich_layout_integration/controls.py."""
from pathlib import Path
import hashlib
import shutil
import subprocess
import tempfile
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home
import check_jobs  # noqa: E402
import clean_sources  # noqa: E402
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
PKG = Path("tests/rich_layout_integration")
# The mirrored source trees.
TREES = ("odin", PKG.as_posix())
SIZE = "persisted_sizes_round_trip"
IME = "clipped_marker_ime"
STYLE = "tab_span_precedence"
STACK = "segmented_stack"
LIFE = "publication_lifecycle_replays_the_action_table"
CASES = (SIZE, IME, STACK, STYLE, LIFE)
FAULTS = [
    (SIZE, "rich_codec/decode", "if out.color, ok = opt_color_field(r, vals[:], SPAN_KEYS[:], 8); !ok {",
     "if out.font_size.present {out.font_size.value = clamp(out.font_size.value,f32(1),f32(400))}\n\t"
     "if out.color, ok = opt_color_field(r, vals[:], SPAN_KEYS[:], 8); !ok {", "expected span"),
    (SIZE, "rich_layout/native", "size = fragments[fragment_index].size",
     "size = fragments[fragment_index].size\n\t\t\tif size == 400 {size = 399}", "expected v.faces[glyph.face].size"),
    (IME, "rich_layout/clip", "sub_i32(edge, x), visible.h", "sub_i32(edge, x), row.rect.h", "expected rect"),
    (IME, "rich_layout/source", "owner.kind == .Marker_End && owner.index == index",
     "owner.kind == .Marker_End || index < uint(len(markers))", "expected len(first.ime.stops)"),
    (STACK, "rich_layout/build", "element := b.data.elements[w.anchor_elems[b.anchor_next + first]]",
     "if first+1 < len(window) && window[first+1].pos == window[first].pos {first += 1}\n\t"
     "element := b.data.elements[w.anchor_elems[b.anchor_next + first]]", "expected result.media[0].id"),
    (STYLE, "rich_layout/build", "return build_with(p, w, content(commands), options, cache, capture = true)",
     "result := build_with(p, w, content(commands), options, cache, capture = true)\n"
     "\towned := c.spans(commands)\n"
     "\tif len(owned) > 0 { owned[0].bold.value = !owned[0].bold.value }\n"
     "\treturn result", "tab_span_precedence()] expected span to be Rich_Span"),
    (STYLE, "rich_layout/runs", "if span.bold.present {", "if span.bold.present && span.bold.value {",
     "expected piece.style.weight"),
    (STYLE, "rich_layout/runs", "if span.underline.present {",
     "if span.underline.present && span.underline.value {", "expected !piece.style.underline.present"),
    # A stale stamp accepted as the current publication.
    (LIFE, "rich_layout/surface", "return is_current(p, live) && p.revision == revision",
     "return is_current(p, live)", "publication_lifecycle_replays_the_action_table()] step 1 stamp 0"),
]
CONTROLS = 9


FLAGS = ["-vet", "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(args, tree):
    return subprocess.run(args, cwd=tree, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                          stdin=subprocess.DEVNULL, timeout=check_jobs.TIMEOUT)


def snapshot(tree):
    try:
        return clean_sources.capture(tree, ROOT, TREES)
    except clean_sources.SourcesDiffer as error:
        raise SystemExit(f"Damaged first copy: {error}") from error


def build_clean(tree, mode, sources):
    """Compile the unmutated test binary of one mode once; returns path, digest and sources."""
    check_sources(tree, sources)
    binary = tree / ("clean-" + mode)
    result = run(["odin", "build", str(PKG), "-build-mode:test", "-o:" + mode, *FLAGS, "-out:" + str(binary)], tree)
    (tree / ("build-" + mode + ".log")).write_text(result.stdout)
    if result.returncode:
        raise SystemExit(f"Failed clean build in {tree / ('build-' + mode + '.log')}\n{result.stdout[:1200]}")
    return binary, digest(binary), sources


def check_sources(tree, sources):
    try:
        clean_sources.verify(tree, ROOT, TREES, sources)
    except clean_sources.SourcesDiffer as error:
        raise SystemExit(f"Damaged restoration: {error}") from error


def check_clean(tree, clean):
    """A clean binary may run again only for the sources and bytes it was built from."""
    binary, built, sources = clean
    check_sources(tree, sources)
    if digest(binary) != built:
        raise SystemExit(f"The clean binary {binary} changed")
    return binary


def names(cases):
    return ",".join("rich_layout_integration." + c for c in cases)


def check(tree, name, cases, clean=None, failure=None):
    """Select cases on a clean binary, or build and run them as their own mutant binary."""
    if clean:
        result = run([str(check_clean(tree, clean)), "-tests:" + names(cases)], tree)
    else:
        result = run(["odin", "test", str(PKG), "-o:none", *FLAGS, "-out:" + str(tree / name),
                      "-define:ODIN_TEST_NAMES=" + names(cases)], tree)
    log = tree / (name + ".log")
    log.write_text(result.stdout)
    if failure:
        first = next((line for line in result.stdout.splitlines() if "[ERROR]" in line), "")
        if (result.returncode != 1 or failure not in first
                or "Finished 1 test in " not in result.stdout):
            raise SystemExit(f"Unexpected failure or surviving control in {log}\n{result.stdout[:1200]}")
        if failure == "expected span":
            for raw in (0, 800):
                if f"font_size = Opt($T=f32){{present = true, value = {raw}}}" not in result.stdout:
                    raise SystemExit(f"Missing raw size failure for {raw} in {log}")
        print(name, first, flush=True)
    else:
        count = "1 test" if len(cases) == 1 else f"{len(cases)} tests"
        if result.returncode or f"Finished {count} in " not in result.stdout or "successful." not in result.stdout:
            raise SystemExit(f"Failed baseline or restoration in {log}\n{result.stdout[:1200]}")
        print(name, count, "passed", flush=True)


def main():
    enabled = fault_controls.wanted("verify:editable-layout", [(f"fault-{i}", f"odin/{target}.odin", old) for i, (_, target, old, *_) in enumerate(FAULTS)])
    if len(FAULTS) != CONTROLS or len({(f[1], f[2], f[3]) for f in FAULTS}) != CONTROLS:
        raise SystemExit(f"Expected {CONTROLS} unique controls")
    tree = Path(tempfile.mkdtemp(dir=(raven_home.output_dir()).resolve(), prefix="rich-controls."))
    print(tree, flush=True)
    shutil.copytree(ROOT / PKG, tree / PKG)
    shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True)
    (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    sources = snapshot(tree)
    clean = {}
    for mode in check_modes.modes():
        clean[mode] = build_clean(tree, mode, sources)
        check(tree, "baseline-" + mode, CASES, clean[mode])
    if not enabled:
        return
    for i, (case, target, before, after, observation) in enumerate(FAULTS):
        path = tree / "odin" / (target + ".odin")
        if not path.resolve().is_relative_to(tree):
            raise SystemExit(f"Expected isolated copy of {path}")
        source = path.read_text()
        if source.count(before) != 1:
            raise SystemExit(f"Expected unique control site in {path}")
        try:
            path.write_text(source.replace(before, after))
            check(tree, f"fault-{i}", [case], failure=observation)
        finally:
            path.write_text(source)
        check(tree, f"restored-{i}", [case], clean["none"])


if __name__ == "__main__":
    main()
