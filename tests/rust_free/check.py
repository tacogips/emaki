"""Fail when a tracked file calls a Rust tool, or a stored answer is damaged or missing.

A command put together from several strings at run time is not visible to this scan. The source
rule covers it: without a Rust file there is nothing to compile.
"""
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "tests"))
import recorded  # noqa: E402

TOOL = re.compile(
    r"(?<![\w.-])(?:[Cc]argo|rustc|rustup|rustdoc|rustfmt|clippy(?:-driver)?)(?![\w-])"
    r"|\brust@|\bRUSTC\w*\b|\bCARGO_[A-Z_]+"
    r"""|\b(?:x|exec|install|use)\b["', ]+rust\b|rust["']\s*\+\s*["']c|^\s*"?rust"?\s*=\s*["{]""")
SOURCE = re.compile(r"(?:\.rs|\.rs\.in|(?:^|/)Cargo\.(?:toml|lock))$")
SKIP = ("vendor/", "docs/", ".riela/", "tests/rust_free/")
README = re.compile(r"[^/]+\.md|\.agents/.+\.md|tests/(?:.+/)?README\.md")
RECORDS = tuple(f"{name}/recorded" for name in (
    "odin/diagram_svg/testdata", "odin/list_nav", "tests/chart_palette_oracle", "tests/charts_oracle",
    "tests/codec_oracle", "tests/diagram_edit_oracle", "tests/diff_oracle", "tests/drawing_input_oracle",
    "tests/drawing_oracle", "tests/format_oracle", "tests/gesture_oracle", "tests/highlight_oracle",
    "tests/hop_oracle", "tests/justify_oracle", "tests/lasso_oracle", "tests/machine", "tests/markup_djot",
    "tests/pdf_cache_oracle", "tests/pdf_viewport_oracle", "tests/protocol_oracle", "tests/rich_blocks",
    "tests/rich_commands_oracle", "tests/rich_editor_oracle", "tests/rich_layout_oracle", "tests/rich_oracle",
    "tests/router_oracle", "tests/stream_oracle", "tests/strip_layout_oracle", "tests/strip_oracle",
    "tests/terminal_oracle", "tests/typeset_full", "tests/typography_oracle", "tests/vim_oracle",
    "tests/vim_oracle/unicode"))


def scan_file(root, name, vendored=()):
    path = root / name
    if name.startswith(SKIP) or path.name == "recorded.json" or path.is_symlink() or not path.is_file():
        return []
    if SOURCE.search(name):
        return [f"{name}:1: source"]
    if name.endswith(".md") and not README.fullmatch(name):
        return []
    try:
        lines = path.read_text().splitlines()
    except UnicodeError:
        return []
    return ([f"{name}:{i}: tool" for i, line in enumerate(lines, 1) if TOOL.search(line)]
            + [f"{name}:{i}: vendored" for i, line in enumerate(lines, 1) if any(v in line for v in vendored)])


def vendor_scripts(root):
    """The last two path parts of every vendored script that calls a Rust tool."""
    found = set()
    for path in (root / "vendor").rglob("*"):
        if path.suffix in (".py", ".sh") and path.is_file() and not path.is_symlink():
            if TOOL.search(path.read_text(errors="replace")):
                found.add("/".join(path.parts[-2:]))
    return sorted(found)


def scan_records(root, names, required=RECORDS):
    directories = set(required)
    directories.update(name.rpartition("/")[0] for name in names
                       if name.endswith("/recorded.json") and not name.startswith("vendor/"))
    directories.update(name[:name.index("/recorded/") + len("/recorded")] for name in names
                       if "/recorded/" in name and not name.startswith("vendor/"))
    errors = []
    for directory in sorted(directories):
        try:
            path = root / directory
            for file, entry in recorded.record(path)["files"].items():
                if entry.get("bundle"):
                    recorded.bundle(path, file)
                else:
                    recorded.load(path, file)
        except ValueError as error:
            errors.append(f"{directory}:1: records: {str(error).replace(str(root) + '/', '')}")
    return errors


def tracked(root):
    out = subprocess.check_output(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], cwd=root)
    return sorted(set(filter(None, out.decode().split("\0"))))


def scan(root=ROOT):
    names = tracked(root)
    vendored = vendor_scripts(root)
    return [error for name in names for error in scan_file(root, name, vendored)] + scan_records(root, names)


if __name__ == "__main__":
    errors = scan()
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"No tracked file calls a Rust tool; {len(RECORDS)} recordings are complete")
