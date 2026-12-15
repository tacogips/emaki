"""Keep native rendering in Gekko while allowing independent GPU test harnesses."""
from pathlib import Path
import re

native = re.compile(
    r'gekko/metal\b|vendor:darwin/Metal|metal_stdlib|->(?:drawPrimitives|setVertexBuffer|setViewport|'
    r'setScissorRect|newTextureWithDescriptor|newLibraryWithSource|setRenderPipelineState|'
    r'renderCommandEncoderWithDescriptor|addCompletedHandler|replaceRegion|endEncoding)'
)
for entry in ("rich_paint", "chart_view", "strip_window", "rich_editor", "diagram_window", "drawing_window", "terminal", "diagram_presenter", "hop", "bento_view", "pdf_cache", "pdf_reader"):
    root = Path("odin") / entry
    if not root.is_dir():
        raise SystemExit(f"missing package {root}")
    for path in root.rglob("*"):
        if path.name.endswith("_test.odin") or "tests" in path.parts:
            continue
        if path.suffix == ".metal" or (path.suffix == ".odin" and native.search(path.read_text())):
            raise SystemExit(f"move native rendering from {path} to Gekko")
