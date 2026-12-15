"""Reject new backend calls in apps, including tests and measurement tools."""
from collections import Counter
from pathlib import Path
import re
import sys

SHADERS = {".metal", ".metallib", ".air"}
SOURCE_EXTENSIONS = {".odin", ".m", ".mm", ".c", ".cc", ".cpp", ".h", ".hpp", ".swift"}

ROOT = Path(__file__).resolve().parents[1]
TOKENS = re.compile(
    r'gekko[/:]metal\b|vendor:darwin/Metal\w*|metal_stdlib|\bMTL\.\w+|'
    r'\b(?:CAMetal\w+|MTL[A-Z]\w*|MetalKit|MetalPerformanceShaders\w*)\b|'
    r'(?:framework:|system:|-framework\s+|@import\s+|\bimport\s+|#[ \t]*(?:include|import)\s*[<"]|/)Metal(?:\b|\.framework)|'
    r'->\s*(?:commandBuffer|renderCommandEncoder\w*|blitCommandEncoder|setViewport|'
    r'setScissorRect|setRenderPipelineState|drawPrimitives\w*|drawIndexedPrimitives\w*|'
    r'newTextureWithDescriptor|newLibraryWithSource\w*|replaceRegion\w*|'
    r'setVertex\w+|setFragment\w+|addCompletedHandler|waitUntilCompleted|endEncoding|'
    r'colorAttachments|hasUnifiedMemory)\b'
)


def scan(suffix, source):
    if suffix in SHADERS:
        return Counter(shader=1)
    if suffix == ".odin":
        # Keep imports visible and ignore arrows inside quoted benchmark text.
        source = re.sub(r'"(?:[^"\\\n]|\\.)*"', lambda m: m[0].replace("->", "  "), source)
    return Counter(TOKENS.findall(source))


def references():
    for directory in ("odin", "tests", "bench", "examples", "cli", "src"):
        for path in sorted((ROOT / directory).rglob("*")):
            suffix = path.suffix.lower()
            if suffix not in SOURCE_EXTENSIONS and suffix not in SHADERS:
                continue
            if not path.is_file():
                continue
            tokens = scan(suffix, path.read_text() if suffix in SOURCE_EXTENSIONS else "")
            if tokens:
                yield str(path.relative_to(ROOT)), tokens


def check_detector():
    # A native shim or precompiled shader must not bypass the Odin checks.
    for suffix, sample in (
        (".odin", 'import backend "emaki:gekko/metal"'),
        (".odin", 'foreign import api "framework:Metal"'),
        (".odin", 'device->commandBuffer()'),
        (".m", '#import <Metal/Metal.h>'),
        (".mm", 'auto layer = [CAMetalLayer layer];'),
        (".swift", 'import Metal'),
        (".c", 'MTLCreateSystemDefaultDevice();'),
        (".metal", ""), (".metallib", ""), (".air", ""),
    ):
        if not scan(suffix, sample):
            raise SystemExit(f"GPU detector missed {suffix} {sample}")
    for sample in ('import ui "emaki:gekko/ui"', 'import "../metalview"', 'name = "Metal"', 's := "->commandBuffer"'):
        if scan(".odin", sample):
            raise SystemExit(f"GPU detector rejected {sample}")


def check():
    check_detector()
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
