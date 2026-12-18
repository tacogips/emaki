"""Reject new backend calls in apps, including tests and measurement tools."""
from collections import Counter
from pathlib import Path
import re

SHADERS = {".metal", ".metallib", ".air"}
SOURCE_EXTENSIONS = {".odin", ".m", ".mm", ".c", ".cc", ".cpp", ".h", ".hpp", ".swift"}

ROOT = Path(__file__).resolve().parents[1]
# A native view from the window host is still a Gekko-owned drawable.
# Odin can send the same selector through Objective-C without a Metal import.
DRAWABLE = (
    r'drawableSize|setDrawableSize|currentDrawable|currentRenderPassDescriptor|'
    r'nextDrawable|colorPixelFormat|framebufferOnly|'
    r'autoResizeDrawable|setAutoResizeDrawable|setColorPixelFormat|setFramebufferOnly'
)
TOKENS = re.compile(
    rf'->\s*(?:{DRAWABLE})\b|'
    # Allow casts and calls in the receiver, but stop at the first top-level
    # string so a later title argument cannot be mistaken for the selector.
    rf'\b(?:objc_send|objc_find_selector|sel_registerName)\s*\('
    rf'(?:[^;()"]|\((?:[^;()]|\([^;()]*\))*\))*"(?:{DRAWABLE}):?"|'
    rf'@selector\(\s*(?:{DRAWABLE}):?\s*\)|'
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
        (".odin", 'view->setDrawableSize({width, height})'),
        (".odin", 'view-> currentDrawable()'),
        (".odin", 'intrinsics.objc_send(nil, view, "setDrawableSize:", size)'),
        (".odin", 'ObjC.sel_registerName("currentRenderPassDescriptor")'),
        (".odin", 'intrinsics.objc_send(nil, cast(^NS.Object)v, "setDrawableSize:", size)'),
        (".odin", 'intrinsics.objc_send(nil, host.view(), "currentDrawable")'),
        (".odin", 'intrinsics.objc_send(nil, view_at(index()), "nextDrawable")'),
        (".odin", 'intrinsics.objc_find_selector("setDrawableSize:")'),
        (".m", '@selector(setDrawableSize:)'),
        (".m", '#import <Metal/Metal.h>'),
        (".mm", 'auto layer = [CAMetalLayer layer];'),
        (".swift", 'import Metal'),
        (".c", 'MTLCreateSystemDefaultDevice();'),
        (".metal", ""), (".metallib", ""), (".air", ""),
    ):
        if not scan(suffix, sample):
            raise SystemExit(f"GPU detector missed {suffix} {sample}")
    for sample in ('import ui "emaki:gekko/ui"', 'import "../metalview"', 'name = "Metal"', 's := "->commandBuffer"',
                   'label := "drawableSize"', 'v->drawableSizeHint()', 'v->bounds()',
                   'intrinsics.objc_send(nil, v, "setTitle:", "drawableSize")',
                   'intrinsics.objc_send(nil, v, "bounds")\nlabel := "drawableSize"'):
        if scan(".odin", sample):
            raise SystemExit(f"GPU detector rejected {sample}")


def check():
    check_detector()
    remaining = dict(references())
    if remaining:
        raise SystemExit("\n".join(
            f"{path} must use Gekko operations instead of {', '.join(uses)}"
            for path, uses in remaining.items()
        ))
    print("Files with remaining native GPU references: 0")


if __name__ == "__main__":
    check()
