"""Check fresh evidence before requesting a cache implementation review."""
import json
from pathlib import Path
import re

GROUPS = ("debug", "speed", "consumer", "deps", "allocation", "concurrency",
          "tsan", "lean", "oracle", "quint", "replay", "mutations", "markup", "repository")


def audit(directory, transcript):
    if re.search(r'(?im)^\s*(?:GATE PASSED\s*\(partial\)|"UNEXECUTED"\s*:\s*\[\s*[^\]\s])', transcript):
        raise ValueError("partial verification or unexecuted checks")
    report = directory / "complete.json"
    if not report.is_file() or report.is_symlink():
        raise ValueError("missing complete.json in EMAKI_CACHE_EVIDENCE")
    data = json.loads(report.read_text())
    if not isinstance(data, dict) or data.get("passed") is not True or data.get("skipped") != []:
        raise ValueError("incomplete cache verification")
    for group in GROUPS:
        path = directory / (group + ".log")
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"missing {group} log")
        text = path.read_text()
        body, _, marker = text.rstrip().rpartition("\n")
        if (not re.search(r"(?m)^\$ \S", body) or not re.search(r"(?m)^exit 0$", body)
                or "\0" in text or marker != f"PASS {group}"):
            raise ValueError(f"incomplete {group} log")
