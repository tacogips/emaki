"""Reject incomplete and corrupted profiles after checking the full baseline."""
from pathlib import Path
import sys

from memory import parse


def controls(text):
    parse(text)
    first = next(line for line in text.splitlines() if line.startswith("MEM "))
    def change(old, new):
        row = next(line for line in text.splitlines() if line.startswith("MEM ") and old in line)
        return text.replace(row, row.replace(old, new, 1), 1)

    lookahead = next(line for line in text.splitlines() if line.startswith("MEM 1 Software 0 delivered "))
    cases = [
        text.replace(lookahead, lookahead.replace(lookahead.split()[7], "cv=0"), 1),
        text.replace(first + "\n", "", 1),
        text.replace(first, first + "\n" + first, 1),
        text.replace("retired device=", "missing device=", 1),
        change("tickets=1", "tickets=0"),
        change("wrappers=1", "wrappers=0"),
        change("textures=1", "textures=0"),
        change("commands=1", "commands=2"),
        change("upload=3686400", "upload=0"),
        change("scratch=3686400", "scratch=0"),
        change("resident=", "resident=-"),
        text.replace("PASS 5 pairs", "TIME 5 pairs", 1),
    ]
    for index, bad in enumerate(cases):
        try:
            parse(bad)
        except ValueError:
            continue
        raise ValueError(f"accepted invalid observation {index}")
    print("PASS baseline and", len(cases), "negative controls")


if __name__ == "__main__":
    controls(Path(sys.argv[1]).read_text())
