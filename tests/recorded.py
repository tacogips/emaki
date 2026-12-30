"""Read the stored inputs and answers of the original Rust code.

    python3 -B tests/recorded.py DIRECTORY OUT
        checks every file of DIRECTORY/recorded.json and writes it, unpacked, to OUT
    python3 -B tests/recorded.py --reject FILE REGEX WITNESS -- COMMAND...
        changes one byte of the unpacked FILE; COMMAND must fail and print WITNESS
"""
import hashlib
import json
import lzma
import re
import subprocess
import sys
from pathlib import Path


def _unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key {key!r}")
        result[key] = value
    return result


def _plain(name):
    return isinstance(name, str) and name not in ("", ".", "..") and Path(name).name == name


def record(directory):
    """Return the manifest after checking that it names exactly the files beside it."""
    directory = Path(directory)
    manifest = directory / "recorded.json"
    try:
        if directory.is_symlink() or manifest.is_symlink() or not manifest.is_file():
            raise ValueError("expected a regular manifest in a recording directory")
        data = json.loads(manifest.read_text(), object_pairs_hook=_unique)
        entries = data["files"]
        if not isinstance(entries, dict) or not entries:
            raise ValueError("empty or invalid files map")
        for key in ("recorded", "toolchain", "note", "commit"):
            if not isinstance(data[key], str) or not data[key]:
                raise ValueError(f"missing {key}")
        stored = set()
        for name, entry in entries.items():
            filename = entry["stored"]
            if (not _plain(name) or filename not in (name, name + ".xz")
                    or filename == manifest.name or filename in stored):
                raise ValueError(f"{name}: invalid stored filename {filename!r}")
            stored.add(filename)
        actual = {path.name for path in directory.iterdir() if path != manifest}
        if actual != stored:
            raise ValueError(f"unmatched files {sorted(actual ^ stored)}")
        return data
    except (KeyError, OSError, TypeError, ValueError) as error:
        raise ValueError(f"{manifest}: {error!r}") from error


def load(directory, name):
    """Return the unpacked bytes of one stored file, or raise ValueError naming it."""
    directory = Path(directory)
    try:
        entry = record(directory)["files"][name]
        path = directory / entry["stored"]
        if not path.is_file() or path.is_symlink():
            raise ValueError("expected a regular file")
        data = path.read_bytes()
        if path.name != name:
            decoder = lzma.LZMADecompressor(format=lzma.FORMAT_XZ)
            data = decoder.decompress(data)
            if not decoder.eof or decoder.unused_data:
                raise ValueError("expected one complete XZ stream")
        if len(data) != entry["bytes"] or hashlib.sha256(data).hexdigest() != entry["sha256"]:
            raise ValueError("size or SHA-256 differs from the recording")
        return data
    except (KeyError, OSError, ValueError, lzma.LZMAError) as error:
        raise ValueError(f"{directory / name}: {error}") from error


def bundle(directory, name):
    """Return the {file name: bytes} of a bundle, in recorded order."""
    if record(directory)["files"][name].get("bundle") is not True:
        raise ValueError(f"{Path(directory) / name}: not a bundle")
    try:
        members = json.loads(load(directory, name), object_pairs_hook=_unique)
        if not isinstance(members, dict) or not members:
            raise ValueError("expected a nonempty object")
        if not all(_plain(key) and isinstance(value, str) for key, value in members.items()):
            raise ValueError("expected plain filenames and text values")
        return {key: text.encode() for key, text in members.items()}
    except ValueError as error:
        raise ValueError(f"{Path(directory) / name}: invalid bundle: {error}") from error


def unpack(directory, out):
    """Write every stored file and every bundle member into out; return the paths by name."""
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    paths = {}
    for name, entry in record(directory)["files"].items():
        members = {name: load(directory, name)}
        if entry.get("bundle"):
            members |= bundle(directory, name)
        for key, data in members.items():
            if key in paths:
                raise ValueError(f"{directory}: {key} is stored twice")
            paths[key] = out / key
            paths[key].write_bytes(data)
    return paths


def flip(data, where):
    """Change the byte at an offset, or the last byte of group 1 of the first match."""
    if not isinstance(where, int):
        match = re.search(where, data, re.M)
        if not match:
            raise ValueError(f"no match for {where!r}")
        where = match.end(1) - 1
    changed = bytearray(data)
    changed[where] ^= 1
    return bytes(changed)


def reject_changed_file(path, where, argv, witness):
    """Run the comparer with one changed byte; it must fail and name the case."""
    path = Path(path)
    original = path.read_bytes()
    path.write_bytes(flip(original, where))
    try:
        result = subprocess.run([str(a) for a in argv], capture_output=True, timeout=1800)
    finally:
        path.write_bytes(original)
    output = (result.stdout + result.stderr).decode(errors="replace")
    line = next((x for x in output.splitlines() if witness in x), None)
    if result.returncode == 0 or line is None:
        raise SystemExit(f"changed {path.name}: expected a failure naming {witness!r}\n{output[-2000:]}")
    print(f"changed {path.name} refused: {line.strip()}", flush=True)


def reject_changed_answer(compare, answer, where, witness):
    """Call compare(answer) with one changed byte; it must raise and name the case."""
    try:
        compare(flip(answer, where))
    except (AssertionError, RuntimeError, SystemExit) as error:
        if witness not in str(error):
            raise SystemExit(f"changed answer: expected {witness!r}, got {str(error)[:2000]}") from error
        line = next((line for line in str(error).splitlines() if witness in line), str(error))
        print(f"changed answer refused: {line}", flush=True)
    else:
        raise SystemExit(f"changed answer was accepted; expected {witness!r}")


if __name__ == "__main__":
    args = sys.argv[1:]
    if len(args) > 5 and args[0] == "--reject" and args[4] == "--":
        reject_changed_file(args[1], args[2].encode(), args[5:], args[3])
    elif len(args) == 2:
        unpack(args[0], args[1])
    else:
        raise SystemExit(__doc__)
