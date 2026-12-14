"""Exercise original Rust byte mappings with identical measured input on both sides."""
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory

BASE = "6937479572a8e8fa83aecd514469fa73a44d409d"
HERE = Path(__file__).resolve().parent

def original(name):
    path = "layout" if name == "layout" else f"rich_editor/{name}"
    body = check_output(["git", "show", f"{BASE}:crates/emaki-gpui/src/kit/{path}.rs"])
    return body.decode().split("#[cfg(test)]")[0]

def item(src, name):
    i = src.index(name)
    return src[i:src.index("\n}", i)+2] + "\n"

def generate(work):
    layout = original("layout")
    # Keep the original snapshot publisher and IME queries. Omit unrelated
    # hit-target conversion and the window-owned native font cache.
    pure = ("use std::ops::Range;\n"
            + layout[layout.index("#[derive"):layout.index("    pub fn to_hit_box")]
            + "}\n" + layout[layout.index("#[derive",layout.index("    pub fn to_hit_box")):layout.index("pub fn snapshot_to_targets")]
            + layout[layout.index("#[derive(Debug, Default)]"):layout.index("    /// Takes ownership")]
            + layout[layout.index("    pub fn publish("):layout.index("    pub fn frame(")]
            + layout[layout.index("    pub fn is_current("):])
    (work/"layout.rs").write_text(pure.replace("    text_cache: TextShapeCache,", ""))
    tabs = original("text_rows")
    (work/"text_rows.rs").write_text("use std::ops::Range;\n"
        + item(tabs, "pub(super) struct ExpandedTabs") + item(tabs, "impl ExpandedTabs")
        + tabs[tabs.index("fn row_intersection("):])
    # Compile the actual endpoint splitter before the GPUI-specific color
    # resolver. Use its emitted segment lengths for three annotation types.
    splitter = tabs[tabs.index("    let source_len ="):tabs.index("        let syntax =")]
    with (work/"text_rows.rs").open("a") as f:
        f.write("""
pub struct Cut { pub from: usize, pub to: usize }
pub fn lengths(text: &ExpandedTabs, tokens: &[Cut], marks: &[Cut], spans: &[Cut],
               line_start: usize) -> Vec<usize> {
    let mut out = Vec::new();
""" + splitter + "        out.push(len);\n    }\n    out\n}\n")
    (work/"sizes.rs").write_text(item(original("sized_shape"), "fn size_fragments("))
    rows = original("row_map")
    (work/"row_map.rs").write_text("#[derive(Clone)]\n" + item(rows, "pub(super) struct RowXMap")
        + rows[rows.index("pub(super) fn justify_row_with_spacing("):])
    (work/"wrap.rs").write_text(item(original("sized_shape"), "pub(super) fn wrap_breaks("))
    for name in ["layout_rules", "caret_rules", "row_geometry", "font_rules"]:
        (work/f"{name}.rs").write_text(original(name))
    (work/"main.rs").write_bytes((HERE/"reference.rs").read_bytes())
    exe = work/"reference"
    run(["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024", "-Adead_code",
         "-O", work/"main.rs", "-o", exe], check=True)
    with (work/"cases").open("wb") as out:
        run([exe], stdout=out, check=True)

if __name__ == "__main__":
    Path(".raven").mkdir(exist_ok=True)
    with TemporaryDirectory(dir=".raven") as tmp:
        work = Path(tmp)
        generate(work)
        for mode in ("none", "speed"):
            exe = work/f"layout-{mode}"
            run(["odin", "build", HERE, "-vet", f"-o:{mode}", f"-out:{exe}"], check=True)
            run([exe, work/"cases"], check=True)
