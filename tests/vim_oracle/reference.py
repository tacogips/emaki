"""Unpack the Vim inputs and answers for manual inspection."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parent))
import recorded  # noqa: E402

if __name__ == "__main__":
    recorded.unpack(HERE / "recorded", str((raven_home.output_dir() / 'vim-oracle')))
