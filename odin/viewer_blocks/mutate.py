"""Isolated mutation controls for odin/viewer_blocks.

usage: mutate.py digest SRC
       mutate.py apply NAME SRC DEST
       mutate.py guard SRC

`apply` copies the package tree to DEST/odin/viewer_blocks, links the repository vendor
directory at DEST/vendor so relative imports still resolve, and rewrites exactly one
production line. The original tree is never written. `digest` prints one SHA-256 over every
file of a tree so the caller can prove byte identity before and after.
"""
import hashlib
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

# name -> (file, original text, mutated text). Each original must occur exactly once.
MUTATIONS = {
    # Publication ignores the live epoch (stale completion publishes).
    "epoch-equality": (
        "lease.odin",
        "publish = success && l.pin_epoch == l.live_epoch && l.pin_generation == l.generation",
        "publish = success && l.pin_generation == l.generation",
    ),
    # Replacement is allowed while a pin is held.
    "pin-guard": (
        "lease.odin",
        "\tif l.phase != .Idle {return .Busy}\n\tif l.bound && l.epoch == epoch {",
        "\tif l.bound && l.epoch == epoch {",
    ),
    # A failed terminal report publishes.
    "failure-propagation": (
        "lease.odin",
        "publish = success && l.pin_epoch",
        "publish = l.pin_epoch",
    ),
    # A wrong serial releases an unsubmitted pin.
    "release-serial": (
        "lease.odin",
        "lease_discard :: proc(l: ^Lease, serial: u64) -> Status {\n\tif l.phase != .Pinned || serial != l.pin_serial {return .Rejected}",
        "lease_discard :: proc(l: ^Lease, serial: u64) -> Status {\n\tif l.phase != .Pinned {return .Rejected}",
    ),
}


def digest(src: Path) -> str:
    h = hashlib.sha256()
    for path in sorted(p for p in src.rglob("*") if p.is_file()):
        h.update(str(path.relative_to(src)).encode())
        h.update(b"\0")
        h.update(path.read_bytes())
        h.update(b"\0")
    return h.hexdigest()


def apply(name: str, src: Path, dest: Path) -> int:
    if name not in MUTATIONS:
        print(f"unknown mutation {name}", file=sys.stderr)
        return 2
    file, old, new = MUTATIONS[name]
    target = dest / "odin" / "viewer_blocks"
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(src, target, ignore=shutil.ignore_patterns("proofs", "*.qnt", "__pycache__"))
    (dest / "vendor").symlink_to((src.parent.parent / "vendor").resolve(), target_is_directory=True)
    path = target / file
    text = path.read_text()
    if text.count(old) != 1:
        print(f"mutation {name}: expected exactly one match, found {text.count(old)}", file=sys.stderr)
        return 3
    path.write_text(text.replace(old, new))
    return 0


def main(argv) -> int:
    if len(argv) == 3 and argv[1] == "guard":
        src = Path(argv[2]).resolve()
        fault_controls.wanted("verify:viewer-blocks", [
            (name, src / file, old) for name, (file, old, _) in MUTATIONS.items()
        ])
        return 0
    if len(argv) == 3 and argv[1] == "digest":
        print(digest(Path(argv[2])))
        return 0
    if len(argv) == 5 and argv[1] == "apply":
        return apply(argv[2], Path(argv[3]).resolve(), Path(argv[4]).resolve())
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
