"""Reject transitive GUI dependencies in the headless command executable."""
import json
from pathlib import Path
import sys

sources = json.loads(Path(sys.argv[1]).read_text())["source_files"]
packages = {Path(source).parent.name for source in sources}
if "diagram_command" not in packages:
    sys.exit("missing diagram_command sources in Odin dependency report")
forbidden = packages & {"diagram_input", "diagram_view", "diagram_presenter", "diagram_window"}
if forbidden:
    sys.exit(f"headless build depends on {sorted(forbidden)}")
