"""Compare the shared SGR subset using the archived Rust parser, without a shell."""
from itertools import product
from pathlib import Path
from subprocess import check_output, run
from tempfile import TemporaryDirectory

base = "6937479572a8e8fa83aecd514469fa73a44d409d"
source = check_output(["git", "show", base + ":crates/emaki-core/src/term.rs"], text=True)
parser = source[source.index("fn strip_ansi_with_spans("):].split("#[cfg(test)]")[0]
stub = """
#[derive(Clone, Copy)]
struct Rgba(u32);
impl Rgba {
    fn from_u8(r:u8,g:u8,b:u8,a:u8)->Self {Self(u32::from_be_bytes([r,g,b,a]))}
}
struct Range(usize,usize);
impl Range {fn new(a:usize,b:usize)->Self {Self(a,b)}}
struct AnsiSpan {range:Range, fg:Option<Rgba>, bold:bool}
"""
driver = r'''
fn main() {
    for line in std::io::stdin().lines() {
        let raw = line.unwrap();
        let (clean,spans) = strip_ansi_with_spans(&raw, 17);
        let mut bytes = vec![0u64; clean.len()];
        for s in spans {
            let code = s.fg.map_or(0,|v|v.0 as u64) | ((s.bold as u64)<<32);
            bytes[s.range.0-17..s.range.1-17].fill(code);
        }
        print!("{}\t{}",raw,clean);
        for b in bytes {print!("\t{}",b)}
        println!();
    }
}
'''
codes = ("0", "1", "31", "32", "33", "34", "35", "36", "1;31", "35;1", "0;36")
cases = [f"始\x1b[{a}mA\x1b[{b}m猫\x1b[{c}m😀é\x1b[0m!"
         for a, b, c in product(codes, repeat=3)]
with TemporaryDirectory(dir=".raven", prefix="term-oracle.") as tmp:
    work = Path(tmp).resolve()
    src = work / "reference.rs"
    src.write_text(stub + parser + driver)
    run(["mise", "x", "rust@1.100.1", "--", "rustc", "--edition=2024", src,
         "-o", work / "reference"], check=True)
    oracle = check_output([work / "reference"], input="\n".join(cases)+"\n", text=True)
    assert len(oracle.splitlines()) == len(cases)
    (work / "vectors").write_text(oracle)
    run(["odin", "build", "tests/terminal_oracle", "-vet", f"-out:{work}/check"], check=True)
    run([work / "check", work / "vectors"], check=True)
