"""Reject new backend calls in apps, including tests and measurement tools."""
from collections import Counter
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
TOKENS = re.compile(
    r'gekko[/:]metal\b|vendor:darwin/Metal\w*|metal_stdlib|\bMTL\.\w+|'
    r'->\s*(?:commandBuffer|renderCommandEncoder\w*|blitCommandEncoder|setViewport|'
    r'setScissorRect|setRenderPipelineState|drawPrimitives\w*|drawIndexedPrimitives\w*|'
    r'newTextureWithDescriptor|newLibraryWithSource\w*|replaceRegion\w*|'
    r'setVertex\w+|setFragment\w+|addCompletedHandler|waitUntilCompleted|endEncoding|'
    r'colorAttachments|hasUnifiedMemory)\b'
)


def references():
    for directory in ("odin", "tests", "bench", "examples", "cli"):
        for path in sorted((ROOT / directory).rglob("*")):
            if path.suffix == ".metal":
                yield str(path.relative_to(ROOT)), Counter(shader=1)
            elif path.suffix == ".odin":
                source = path.read_text()
                # Keep import paths visible. A method name in a quoted sample
                # displayed by a syntax-highlighting benchmark is not a call.
                source = re.sub(r'"(?:[^"\\\n]|\\.)*"', lambda m: m[0].replace("->", "  "), source)
                tokens = Counter(TOKENS.findall(source))
                if tokens:
                    yield str(path.relative_to(ROOT)), tokens


def check():
    # Frozen migration inventory. Remove entries as their callers move into Gekko.
    remaining = dict(references())
    inventory = ROOT / "tests/gpu-migration.txt"
    allowed = {}
    if "--strict" not in sys.argv:
        for line in inventory.read_text().splitlines():
            path, *items = line.split()
            allowed[path] = Counter(items)
    errors = []
    for path, uses in remaining.items():
        extra = uses - allowed.get(path, Counter())
        if extra:
            errors.append(f"{path} must use Gekko operations instead of {', '.join(extra)}")
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"Files with remaining native GPU references: {len(remaining)}")


if __name__ == "__main__":
    check()
