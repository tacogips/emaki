"""Match Odin output and scratch directories by canonical package path."""
from hashlib import sha256
import os
from pathlib import Path
import sys


def _root():
    return Path(os.environ.get("ODIN_BUILD_ROOT") or Path.home() / ".builds" / "odin").expanduser()


def in_checkout(path, root):
    """True when the path is reached through the checkout (or an alias of it) and also ends in it.

    A link that leads out fails the first test. A package that a mutant tree links back to the checkout
    fails the second: Odin resolves its `../` imports in the mutant tree."""
    root = Path(root).resolve()
    # Keep '..' until resolving links; collapsing it first can change the target.
    path = Path.cwd() / path
    if ".." in path.parts and path.resolve() != Path(os.path.abspath(path)).resolve():
        return False  # Raven normalizes the operand before starting Odin.
    return path.resolve().is_relative_to(root) and any(p.resolve() == root for p in (path, *path.parents))


def build_dir(package):
    package = Path(package).resolve()
    name = package.stem if package.is_file() and package.suffix == ".odin" else package.name
    digest = sha256(os.fsencode(package)).hexdigest()[:12]
    path = _root().resolve() / f"{name}-{digest}"
    path.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path


def logical_build_dir(package):
    """Return the directory build_dir() selects, spelled through the configured root.

    Symlinks and ".." components in the root are kept as written, so the result
    stays valid where the physical location is not meant to be exposed.
    """
    physical = build_dir(package)
    root = _root()
    if not root.is_absolute():
        root = Path(os.getcwd()) / root
    logical = root / physical.name
    if not os.path.samestat(os.stat(logical), os.stat(physical)):
        raise OSError(f"{logical} does not name {physical.name} in the build root")
    return logical


def main(argv):
    if argv not in ([], ["--logical"]):
        print("usage: odin_paths.py [--logical]", file=sys.stderr)
        return 2
    package = Path(__file__).resolve().parents[1]
    try:
        path = logical_build_dir(package) if argv else build_dir(package)
    except OSError as error:
        print(f"odin_paths.py: {error}", file=sys.stderr)
        return 1
    print(path)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
