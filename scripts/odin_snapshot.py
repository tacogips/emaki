"""Isolate mutable application sources without traversing Gekko's checkout."""
from pathlib import Path
import shutil


def snapshot_odin(repo: Path, mirror: Path) -> None:
    source = repo / "odin"
    alias = source / "gekko"
    vendor = repo / "vendor"
    if not alias.is_symlink() or alias.readlink() != Path("../vendor/gekko"):
        raise ValueError("expected odin/gekko -> ../vendor/gekko")
    if not (vendor / "gekko" / "gpu").is_dir():
        raise FileNotFoundError("initialize vendor/gekko before running the reader gate")

    def exclude_alias(directory, names):
        return {"gekko"} if Path(directory) == source else set()

    # Only the public package alias is shared. Mutating the staged editor
    # must never follow a source file link back into the working tree.
    shutil.copytree(source, mirror / "odin", ignore=exclude_alias)
    (mirror / "vendor").symlink_to(vendor, target_is_directory=True)
    (mirror / "odin/gekko").symlink_to(alias.readlink(), target_is_directory=True)
