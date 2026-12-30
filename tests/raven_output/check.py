"""Reject removed Raven helpers and checkout-local Raven output paths."""

from pathlib import Path
import os
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
HELPER = re.compile(
    r"build_paths|audit_axioms|lean-odin/bindings\.py|codegen\.py|shrink\.py"
    r"|run_dir\.py|raven-setup|raven_home\.sh"
)
LINK = re.compile(r"(?<![\w.])\.raven(?=$|[\s/.,:;'\"\x60)])")
DOCUMENTS = {"README.md", "AGENTS.md", "ODIN-MIGRATION.md", "ODIN-PACKAGES.md"}
EXCEPTIONS = {
    ".agents/odin-safety/check.py": "Exclude legacy output from source scanning.",
    ".agents/skills/odin-package-design/scripts/deps.py": "The upstream helper supports projects with older Raven pins.",
    ".riela/workflows/document-host/evidence.py": "Exclude legacy output from source snapshots.",
    ".riela/workflows/document-host/test_evidence.py": "Exercise the legacy snapshot exclusion.",
    "odin/drawing_window/logic_test.odin": "The smoke parser must refuse the legacy path.",
    "odin/media_playback/check_placement_test.py": "Exercise legacy and conflicting output placements.",
    "odin/video_source/check_test.py": "Exercise refusal of a linked evidence root.",
    "scripts/riela_codex.py": "Normalize legacy prompts and exclude legacy artifacts in other projects.",
    "scripts/riela_codex_followup.py": "Inspect legacy output securely in other projects.",
    "scripts/run_riela_codex.py": "Preserve compatibility with older managed projects.",
    "scripts/test_raven_workflow.py": "Exercise legacy layouts in isolated fixtures.",
    "scripts/test_riela_codex.py": "Exercise legacy layouts and prompts in other projects.",
    "tests/catalog-view/test_gate.py": "Exercise staging and refusal through fixture links.",
    "tests/ffmpeg_source/check_placement_test.py": "Exercise conflicting legacy placements.",
    "tests/reading_session/owned_scratch.py": "Bukko callers can still have legacy layouts.",
    "tests/reading_session/test_owned_scratch.py": "Exercise legacy layouts in isolated fixtures.",
}


def active_document(name):
    return name in DOCUMENTS or (
        name.endswith("/SKILL.md") and
        (name.startswith(".agents/skills/odin-package-design/")
         or name.startswith((".claude/skills/raven-", ".codex/skills/raven-"))
         or name.startswith((".claude/skills/odin-coding/", ".codex/skills/odin-coding/")))
    )


def problems(root, names, exceptions):
    seen = set()
    for name in sorted(set(names)):
        if name.startswith("vendor/"):
            continue
        markdown = name.endswith(".md")
        if markdown and not active_document(name):
            continue
        path = root / name
        if not path.is_file() or path.is_symlink():
            continue
        try:
            lines = path.read_text(encoding="utf-8").splitlines()
        except UnicodeDecodeError:
            continue
        for number, line in enumerate(lines, 1):
            if not markdown and HELPER.search(line) and name != "tests/raven_output/check.py":
                yield f"{name}:{number}: removed Raven helper"
            if not LINK.search(line):
                continue
            if name in exceptions:
                seen.add(name)
            elif not (markdown and "raven builds unlink" in line):
                yield f"{name}:{number}: checkout-local Raven output path"
    for name in sorted(exceptions.keys() - seen):
        yield f"{name}: unused Raven output exception"


def main():
    names = subprocess.check_output(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        cwd=ROOT, timeout=1800,
    ).split(b"\0")
    failures = list(problems(ROOT, map(os.fsdecode, filter(None, names)), EXCEPTIONS))
    if failures:
        print("\n".join(failures), file=sys.stderr)
        return 1
    print("Raven output paths and native commands checked")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
