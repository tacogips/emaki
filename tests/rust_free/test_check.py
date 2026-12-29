"""Controls of the scan and of the loader, on small private trees."""
import hashlib
import json
import lzma
from pathlib import Path
import tempfile
import unittest

import check
import recorded

BAD = ('subprocess.run(["cargo", "build"])', "mise x rust@1.100.1 -- rustc main.rs", "  rustup show",
       'run("mise", "x", "rust", "--")', 'tool = "rust" + "c"', 'rust = "1.100.1"', "export CARGO_TARGET_DIR=x",
       "RUSTC=/usr/bin/true", "Cargo.lock", "rustdoc --test example.md", "rustfmt source.rs")
GOOD = ('"--backend", "rust",', "~/.quint/rust-evaluator-v0.6.0/quint_evaluator", '{"language": "rust"}',
        'case "rust": return .Rust', "git show $base:crates/emaki-core/src/doc.rs", "rust_tokens :: proc() {",
        "differs from Rust", 'for mode in ("plain", "markdown", "rust", "typescript"):')


def store(root, directory, files):
    out = root / directory
    out.mkdir(parents=True)
    entries = {}
    for name, data in files.items():
        (out / (name + ".xz")).write_bytes(lzma.compress(data))
        entries[name] = {"stored": name + ".xz", "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
    (out / "recorded.json").write_text(json.dumps(
        {"recorded": "2026-12-30", "toolchain": "t", "note": "n", "commit": "c", "files": entries}))
    return out


class Scan(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name).resolve()

    def put(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return check.scan_file(self.root, name, ("tools/build_rs.sh",))

    def test_tool_calls(self):
        for name in ("mise.toml", "tests/a/check.py", "tests/a/check.sh", "tests/a/README.md", "AGENTS.md"):
            for line in BAD:
                with self.subTest(name=name, line=line):
                    self.assertEqual(self.put(name, "ok\n" + line + "\n"), [f"{name}:2: tool"])

    def test_allowed_lines(self):
        for line in GOOD:
            with self.subTest(line=line):
                self.assertEqual(self.put("tests/a/check.py", line + "\n"), [])
        self.assertEqual(self.put("odin/a/review.md", BAD[0]), [])
        self.assertEqual(self.put("docs/migration/a.md", BAD[0]), [])

    def test_sources(self):
        for name in ("tests/a/reference.rs", "odin/a/driver.rs.in", "tests/a/Cargo.toml", "Cargo.lock"):
            with self.subTest(name=name):
                self.assertEqual(self.put(name, ""), [f"{name}:1: source"])

    def test_vendored_script(self):
        path = self.root / "vendor/x/tools/build_rs.sh"
        path.parent.mkdir(parents=True)
        path.write_text("cargo build\n")
        self.assertEqual(check.vendor_scripts(self.root), ["tools/build_rs.sh"])
        self.assertEqual(self.put("mise.toml", "run = 'sh vendor/x/tools/build_rs.sh'"), ["mise.toml:1: vendored"])

    def test_records(self):
        directory = store(self.root, "tests/a/recorded", {"cases": b"1 2 3\n"})
        required = ("tests/a/recorded",)
        self.assertEqual(check.scan_records(self.root, [], required), [])
        self.assertEqual(recorded.load(directory, "cases"), b"1 2 3\n")
        good = (directory / "cases.xz").read_bytes()
        for what, data in (("changed", lzma.compress(b"1 2 4\n")), ("cut", good[:-9]), ("trailing data", good + b"junk")):
            with self.subTest(what=what):
                (directory / "cases.xz").write_bytes(data)
                self.assertIn("cases", "".join(check.scan_records(self.root, [], required)))
        (directory / "cases.xz").write_bytes(good)
        (directory / "extra").write_bytes(b"")
        self.assertIn("unmatched files ['extra']", check.scan_records(self.root, [], required)[0])
        (directory / "extra").unlink()
        (directory / "cases.xz").unlink()
        self.assertIn("unmatched files ['cases.xz']", check.scan_records(self.root, [], required)[0])
        self.assertIn("tests/b/recorded:1: records", check.scan_records(self.root, [], ("tests/b/recorded",))[0])

    def test_unlisted_record(self):
        store(self.root, "tests/c/recorded", {"cases": b"1"})
        (self.root / "tests/c/recorded/recorded.json").unlink()
        self.assertEqual(len(check.scan_records(self.root, ["tests/c/recorded/cases.xz"], ())), 1)

    def test_changed_answer(self):
        def compare(data):
            if data != b"case 7 1":
                raise SystemExit("case 7 differs")
        recorded.reject_changed_answer(compare, b"case 7 1", rb"case \d (\d)", "case 7")
        with self.assertRaises(SystemExit):
            recorded.reject_changed_answer(lambda data: None, b"case 7 1", -1, "case 7")


if __name__ == "__main__":
    unittest.main()
