"""Exercise rejection cases against a complete measured transcript."""
from contextlib import redirect_stdout
import io
from pathlib import Path
import sys

from report import report


def verify(text):
    with redirect_stdout(io.StringIO()):
        report(text)
    rows = text.splitlines()
    first = next(line for line in rows if line.startswith("TIME 1 Prefer_Native 10 "))
    peak = next(line for line in rows if line.startswith("PEAK 1 Software "))
    bad = [
        text.replace(peak, peak.replace(peak.split()[6], "cv=0"), 1),
        text.replace(first, "", 1),
        text.replace(first, first+"\n"+first, 1),
        text.replace("direct=70 copy=0", "direct=69 copy=1", 1),
        text.replace("live=0,0,0,0,0", "live=1,0,0,0,0", 1),
        text.replace("tickets=1", "tickets=2", 1),
        text.replace("during bytes=", "unrecorded bytes=", 1),
        text.replace("PATH 1 Prefer_Native", "PATH 1 Software", 1),
        text.replace(first, "TIME 1 Prefer_Native 10 2 3 4 1", 1),
        text.rsplit("PASS", 1)[0],
    ]
    for index, modified in enumerate(bad):
        try:
            with redirect_stdout(io.StringIO()):
                report(modified)
        except (ValueError, KeyError):
            continue
        raise AssertionError(f"negative control {index} accepted")
    print(f"PASS baseline and {len(bad)} negative controls")


if __name__ == "__main__":
    verify(Path(sys.argv[1]).read_text())
