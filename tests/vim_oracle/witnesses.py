"""Guard the fixed Vim scenarios now replayed by Raven's formal suite."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import formal_part


if __name__ == "__main__":
    formal_part.modelled("odin/vim/vim.qnt")
