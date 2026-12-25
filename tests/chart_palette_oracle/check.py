"""Compile the original chart palette with only its GPUI color constructor stubbed."""
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

BASE = "6937479572a8e8fa83aecd514469fa73a44d409d"
HERE = Path(__file__).resolve().parent
source = check_output(["git", "show", BASE + ":crates/emaki-gpui/src/kit/charts/palette.rs"], text=True)
stub = """
pub struct Hsla { h: f32, s: f32, l: f32, a: f32 }
fn hsla(h: f32, s: f32, l: f32, a: f32) -> Hsla { Hsla { h, s, l, a } }
"""
driver = r"""
fn emit(c: Hsla) {
    for v in [c.h,c.s,c.l,c.a] { print!("\t{}",v.to_bits()); }
}
fn main() {
    use std::io::{self, BufRead};
    for key in io::stdin().lock().lines().map(Result::unwrap) {
        let vendor = infer_vendor_family(&key);
        let hue = vendor_family_base_hue(&vendor);
        print!("{}\t{}\t{}\t{}",key,splitmix_hash64(&key),vendor,hue.to_bits());
        for dark in [false,true] {
            emit(deterministic_key_color(&key,dark));
            for shift in [-0.4,0.0,0.17,0.6] {
                emit(deterministic_vendor_model_color(&key,shift,dark));
            }
        }
        if let Some(color) = hex_to_hsla(&key) { emit(color); }
        println!();
    }
}
"""
keys = ["", " ", "#000000", "ffffff", "##112233", " FF0088 ", "🐈", "é", "é",
        "###a0b0c0", "gggggg", "12345", "日本語/絵", "/foo", " GPT-4 ", "AcMe /xx",
        "a\u3000/foo", " o3", "_underscore", "a:b", "–", "OpenAI", "unknown", "vendor/"]
for prefix in ("OpenAI", "gPt", "CLAUDE", "Anthropic", "amazon", "nova", "kiro",
               "llama", "gemini", "google", "muse", "gemma", "codex", "acme", "日本語"):
    keys.extend(f"{prefix}{sep}model-{i}" for sep in "/-:_" for i in range(16))
keys.extend(f"#{(i * 0x9e3779) & 0xffffff:06x}" for i in range(1024))
with TemporaryDirectory(dir=".raven", prefix="palette.") as tmp:
    work = Path(tmp).resolve()
    src = work / "reference.rs"
    src.write_text(source.replace("use gpui::{Hsla, hsla};", stub) + driver)
    run(["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024", src,
         "-o", work / "reference"], check=True)
    rows = check_output([work / "reference"], input="\n".join(keys)+"\n", text=True)
    assert len(rows.splitlines()) == len(keys)
    (work / "cases.tsv").write_text(rows)
    for mode in check_modes.modes():
        run(["odin", "run", HERE, "-vet", "-o:"+mode, "-out:"+str(work / "check"),
             "--", work / "cases.tsv"], check=True)
