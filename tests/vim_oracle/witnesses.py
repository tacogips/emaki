"""Require every fixed Vim behavior to pass both the model and native replay."""
from pathlib import Path
import subprocess
import tempfile

import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

REQUIRED = {
    "countCap", "exCommand", "exLine", "hostEditFloor", "insertEscape",
    "lineDelete", "pasteMidScalar", "searchHitAndNoh", "searchMiss",
    "staleAnchor", "visualDelete", "yankMessage",
}


def main():
    # Never let a stale ITF from a previous invocation satisfy a missing test.
    with tempfile.TemporaryDirectory(prefix="vim-witnesses-", dir=raven_home.output_dir()) as tmp:
        out = Path(tmp)
        subprocess.run([
            "quint", "test", "odin/vim/vim.qnt", "--backend", "rust",
            "--out-itf", str(out / "{test}.itf.json"),
        ], check=True)
        traces = sorted(out.glob("*.itf.json"))
        missing = {name + "Test.itf.json" for name in REQUIRED} - {p.name for p in traces}
        if missing:
            raise SystemExit("Missing Vim witnesses " + ", ".join(sorted(missing)))
        subprocess.run([str((raven_home.output_dir() / 'vim-witness-replay')), *traces], check=True)


if __name__ == "__main__":
    main()
