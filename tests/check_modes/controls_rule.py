"""Track source-altering controls and the checks that guard their anchors."""
import ast
import re
import subprocess
import tomllib

import check_modes

CONTROL_FILES = {
    "tests/hand4/check.py": "verify:hand4",
    "tests/hand5/check.py": "verify:hand5",
    "tests/hand6/check.py": "verify:hand6",
    "tests/control_layout/check.py": "verify:control-layout",
    "tests/recovery/check.py": "verify:recovery",
    "tests/recovery_gaps/check.py": "verify:recovery-gaps",
    "tests/code_undo/check.py": "verify:code-undo",
    "odin/diagram_watch/check.py": "verify:diagram-watch",
    "odin/document_host/check.py": "verify:document-host",
    "odin/document_view/check.py": "verify:document-view",
    "odin/editable_lasso/replay/mutate.py": "verify:editable-lasso",
    "odin/editor_video/verify_proofs.py": "test:inline-video",
    "odin/element_host/check.py": "verify:element-host",
    "odin/font_catalog/catalog_check.py": "verify:font-catalog",
    "odin/list_nav/check.py": "verify:list-nav",
    "odin/markup/check.py": "verify:markup",
    "odin/markup_cache/check.py": "verify:markup-cache",
    "odin/media_playback/audio_tail/controls.py": "verify:media-playback",
    "odin/media_playback/check.py": "verify:media-playback",
    "odin/media_playback/reader_guard/controls.py": "verify:reader-guard",
    "odin/page_catalog/check.py": "verify:page-catalog",
    "odin/page_images/check.py": "verify:page-images",
    "odin/pdf_bridge/controls.py": "test:pdf-window",
    "odin/pdf_embed/check.py": "verify:pdf-embed",
    "odin/space/controls.py": "verify:space",
    "odin/space_editor/controls.py": "verify:space",
    "odin/space_paint/controls.py": "verify:space",
    "odin/sprite_cache/check.py": "test:sprite-cache",
    "odin/terminal/emphasis/check.py": "verify:terminal-emphasis",
    "odin/text_cache/check.py": "verify:text-cache",
    "odin/typeset/check.py": "verify:typeset",
    "odin/video_pass/native_mutations.py": "test:video-pass",
    "odin/video_pass/ownership_mutations.py": "test:video-pass",
    "odin/video_source/check.py": "verify:video-source",
    "odin/video_source/region/check.py": "verify:video-region",
    "odin/video_source/region/commands/audit.py": "verify:video-region",
    "odin/video_source/region/mutations/run.py": "verify:video-region",
    "odin/video_source/verify_lifecycle.py": "verify:video-source",
    "odin/video_source/verify_mutations.py": "verify:video-source",
    "odin/viewer_blocks/mutate.py": "verify:viewer-blocks",
    "odin/vim_status/check.py": "test:mac",
    "odin/vim_status/mutation_check.py": "test:mac",
    "odin/widgets/check.py": "verify:widgets",
    "odin/widgets/tests/witness/check.py": "verify:widgets",
    "odin/workspace_host/decision_controls.py": "test:workspace-host",
    "tests/catalog-view/check.py": "test:pdf-window",
    "tests/catalog-view/lifecycle_controls.py": "test:pdf-window",
    "tests/catalog-view/pixel_controls.py": "test:pdf-window",
    "tests/check_modes/check.py": "verify:check-modes",
    "tests/check_modes/test_controls.py": "verify:check-modes",
    "tests/code_editor/check.py": "verify:code-editor",
    "tests/code_ime/check.py": "verify:code-ime",
    "tests/code_pane/check.py": "verify:code-pane",
    "tests/djot_constructs/check.py": "verify:djot-constructs",
    "tests/djot_rest/check.py": "verify:djot-rest",
    "tests/document_blocks/controls.py": "verify:document-blocks",
    "tests/document_pdf/replay/check.py": "verify:document-pdf",
    "tests/drawing-layout/check.py": "verify:drawing-layout",
    "tests/emaki_reading/controls.py": "verify:emaki-reading",
    "tests/emaki_rest_media/check.py": "verify:emaki-rest-media",
    "tests/emaki_rest_panes/check.py": "verify:emaki-rest-panes",
    "tests/emaki_viewer/controls.py": "verify:emaki-viewer",
    "tests/ffmpeg_fallback/check.py": "verify:emaki-media",
    "tests/ffmpeg_source/check.py": "verify:ffmpeg-source",
    "tests/file_editor/check.py": "verify:file-editor",
    "tests/file_window/check.py": "verify:file-window",
    "tests/gekko_geometry/check.py": "verify:gekko-geometry",
    "tests/gekko_image_codec/check.py": "verify:gekko-image-codec",
    "tests/gekko_text_input/check.py": "verify:gekko-text-input",
    "tests/hand_run/check.py": "test:rich-editor",
    "tests/last_markup/check.py": "verify:last-markup",
    "tests/markup_rest/check.py": "verify:emaki-rest-markup",
    "tests/markup_styles/check.py": "verify:markup-styles",
    "tests/pipe_tables/check.py": "verify:pipe-tables",
    "tests/table_words/check.py": "verify:table-words",
    "tests/pdf_hit_outline/check.py": "verify:pdf-hit-outline",
    "tests/reading_media/check.py": "verify:reading-media",
    "tests/reading_session/check.py": "verify:reading-session",
    "tests/rich_blocks/controls.py": "verify:rich-blocks",
    "tests/rich_editor/canvas_mutations.py": "test:rich-editor",
    "tests/rich_layout_integration/controls.py": "verify:editable-layout",
    "tests/rust_free/mutations.py": "verify:rust-free",
    "tests/scan_reader/check.py": "verify:scan-reader",
    "tests/source_editor/check.py": "verify:source-editor",
    "tests/stream_history/check.py": "verify:stream-history",
    "tests/stream_pane/check.py": "verify:stream-pane",
    "tests/typeset_full/check.py": "verify:typeset-full",
    "tests/typeset_full/latex_check.py": "verify:typeset-latex",
    "tests/viewer_source/check.py": "verify:viewer-source",
    "tests/workspace_host/video/check.py": "verify:workspace-video",
    "tests/workspace_panes/check.py": "verify:workspace-panes",
    "tests/workspace_silent_guard.py": "test:workspace-host",
}
INPUT_FILES = {
    "odin/document_host/test_gate.py": "Feeds synthetic diagnostics and snapshots to harness validators.",
    "odin/pdf_source/replay/controls.py": "Replays malformed traces through the unchanged replay program.",
    "tests/markup_djot/cases.py": "Names input fixtures and refusal cases, with no edited program.",
    "tests/workspace_teardown.py": "Feeds corrupted process observations to the unchanged report validator.",
}

CONTROL_NAME = re.compile(r"MUTANT|MUTATION|CONTROLS|FAULTS|PLANTED|NEGATIVES")


def method(node, name):
    return isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute) and node.func.attr == name


def candidate(tree):
    for node in tree.body:
        targets = (node.targets if isinstance(node, ast.Assign) else
                   [node.target] if isinstance(node, ast.AnnAssign) else [])
        if any(isinstance(target, ast.Name) and target.id.isupper() and CONTROL_NAME.search(target.id)
               for target in targets):
            return True
    nodes = list(ast.walk(tree))
    comparisons = ([node.left, *node.comparators] for node in nodes if isinstance(node, ast.Compare))
    return any(method(node, "replace") for node in nodes) and any(
        any(method(operand, "count") for operand in operands)
        and any(isinstance(operand, ast.Constant) and type(operand.value) is int for operand in operands)
        for operands in comparisons
    )


def guarded(tree, task):
    return any(method(node, "wanted") and isinstance(node.func.value, ast.Name)
               and node.func.value.id == "fault_controls" and node.args
               and isinstance(node.args[0], ast.Constant) and node.args[0].value == task
               for node in ast.walk(tree))


def tracked(root):
    result = subprocess.run(["git", "ls-files", "-co", "--exclude-standard", "-z"],
                            cwd=root, capture_output=True, text=True, check=True)
    return sorted(set(filter(None, result.stdout.split("\0"))))


def scan(root, paths, control_files=CONTROL_FILES, input_files=INPUT_FILES):
    found = []
    mise = (root / "mise.toml").read_text()
    tasks = tomllib.loads(mise)["tasks"]
    expected = f"{check_modes.CONTROLS_ENV}=1 mise run test"
    if tasks.get("test:controls", {}).get("run") != expected:
        found.append("test:controls must select fault controls and run the suite")
    for name, config in tasks.items():
        if check_modes.CONTROLS_ENV in repr(config) and not (name == "test:controls" and config.get("run") == expected
                and repr({key: value for key, value in config.items() if key != "run"}).find(check_modes.CONTROLS_ENV) == -1):
            found.append(f"mise.toml: control variable outside helper in task {name}")

    hits = set()
    for path in paths:
        file = root / path
        if not file.is_file() or path in ("mise.toml", "scripts/check_modes.py"):
            continue
        if file.suffix not in (".py", ".sh"):
            continue
        source = file.read_text(errors="replace")
        for n, line in enumerate(source.splitlines(), 1):
            if check_modes.CONTROLS_ENV in line:
                found.append(f"{path}:{n}: control variable outside helper")
        if not path.startswith(("odin/", "tests/", "scripts/")) or file.suffix != ".py":
            continue
        tree = ast.parse(source, filename=path)
        if candidate(tree):
            hits.add(path)
            if path not in control_files and path not in input_files:
                found.append(f"{path}: unclassified fault or input control")
    for file, task in control_files.items():
        path = root / file
        if not path.is_file():
            found.append(f"{file}: missing control driver")
        elif not guarded(ast.parse(path.read_text(), filename=file), task):
            found.append(f"{file}: missing fault_controls.wanted for {task}")
        if path.is_file() and file not in hits:
            found.append(f"{file}: stale fault control entry")
        if task not in tasks:
            found.append(f"{file}: unknown control task {task}")
    for path, reason in input_files.items():
        if not reason.strip() or path not in hits:
            found.append(f"{path}: stale input control exception")
    return sorted(found)
