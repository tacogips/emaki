"""Unpack the Vim inputs and answers for manual inspection."""
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path.append(str(HERE.parent))
import recorded  # noqa: E402

if __name__ == "__main__":
    recorded.unpack(HERE / "recorded", ".raven/vim-oracle")
