"""Verify the real macOS watch timer and Metal completion via the CLI."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home


def main(binary):
    builtin = Path("odin/diagram_catalog/assets/flowchart.shapes.jsonl")
    lines = builtin.read_bytes().splitlines(keepends=True)
    builtin_ids = [json.loads(line)["id"] for line in lines[1:]]
    with tempfile.TemporaryDirectory(dir=raven_home.output_dir(), prefix="watch-smoke.") as tmp:
        root = Path(tmp).absolute()
        path = root / "図形 library.jsonl"
        second = root / "other.jsonl"
        original = lines[1].replace(b"flowchart/rect", b"custom/rect")
        other = lines[1].replace(b"flowchart/rect", b"custom/other")
        changed = original.replace(b'"defaultSize":[160,100]', b'"defaultSize":[170,100]')
        assert changed != original
        path.write_bytes(original)
        second.write_bytes(other)
        expected = sorted(builtin_ids + ["custom/rect", "custom/other"])
        args = [binary, "--library", str(path), "--smoke", "--library", str(second)]
        with subprocess.Popen(args, stdout=subprocess.PIPE, text=True) as proc:
            timeout = threading.Timer(25, proc.kill)
            timeout.start()
            try:
                states = []
                ready = False
                for line in proc.stdout:
                    print(line, end="", flush=True)
                    if line.strip() == "diagram-window: smoke-ready":
                        assert len(states) == 1 and not ready
                        ready = True
                        assert path.read_bytes() == original
                        replacement = root / "next"
                        replacement.write_bytes(changed)
                        replacement.replace(path)
                    elif line.startswith(("diagram-window: smoke-loaded ", "diagram-window: smoke-reloaded ")):
                        _, kind, body = line.split(" ", 2)
                        assert kind == ("smoke-reloaded" if ready else "smoke-loaded")
                        data = json.loads(body)
                        assert data["ids"] == expected and data["count"] == len(expected)
                        states.append(data)
                assert proc.wait() == 0
            finally:
                timeout.cancel()
                if proc.poll() is None:
                    proc.kill()
        before, after = states
        assert ready and before["session_epoch"] == after["session_epoch"]
        assert before["catalog_epoch"] < after["catalog_epoch"]
        # Move, undo, redo and exactly one library publication.
        assert after["generation"] == before["generation"] + 4
        assert path.read_bytes() == changed and second.read_bytes() == other


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("smoke checks require Python assertions")
    main(sys.argv[1])
