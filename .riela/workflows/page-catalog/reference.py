"""Materialize the Rust reference without touching staged migration deletions."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[3]
base = "6937479572a8e8fa83aecd514469fa73a44d409d"
dest = root / ".raven/reference/page-catalog"
dest.mkdir(parents=True, exist_ok=True)
for name in ("catalog_grid.rs", "catalog_view.rs"):
    source = f"{base}:crates/emaki-pdf-gpui/src/{name}"
    data = subprocess.check_output(["git", "show", source], cwd=root)
    (dest / name).write_bytes(data)
