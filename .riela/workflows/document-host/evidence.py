"""Validate the final report against this invocation's command log."""
import json
import re

GROUPS = {"lean", "vectors", "odin test", "example", "deps", "quint", "replay",
          "publication_replay", "interaction_replay", "mutations", "native_render", "allocation"}


def audit(base, previous, transcript):
    # A command can print arbitrary JSON during execution. Only the trailing
    # object emitted by check.py describes the whole run.
    end = transcript.rstrip()
    for start in reversed(list(re.finditer(r"(?m)^\{", end))):
        try:
            data = json.loads(end[start.start():])
        except ValueError:
            continue
        break
    else:
        raise ValueError("missing final document-host manifest")
    if data.get("status") != "complete" or data.get("pending") != [] or data.get("skipped", []) != []:
        raise ValueError("document-host verification incomplete")
    passed = data.get("passed")
    if not isinstance(passed, list) or not all(isinstance(g, str) for g in passed):
        raise ValueError("invalid passed groups")
    missing = GROUPS.difference(passed)
    if missing:
        raise ValueError("missing groups " + ", ".join(sorted(missing)))
    for model, minimum in (("input", 106), ("publication", 117), ("interaction", 104)):
        rows = re.findall(rf"(?m)^Replayed (\d+) traces \(document_host_{model}\) leaks=0 bad_frees=0$", end)
        if sum(int(n) >= minimum for n in rows) < 2:
            raise ValueError("missing replay evidence for " + model)
    paths = [p for p in base.glob("document-host-*/commands.log")
             if str(p) == data.get("log") and p.parent not in previous
             and not p.is_symlink() and not p.parent.is_symlink()]
    if len(paths) != 1 or paths[0].read_text().rstrip() != end:
        raise ValueError("expected a fresh commands.log matching this run")
    exits = re.findall(r"(?m)^exit (-?\d+) .*\[end of command\]$", end)
    if not exits or type(data.get("commands")) is not int or len(exits) != data["commands"]:
        raise ValueError("incomplete command transcript")
    for mode in ("none", "speed"):
        if not re.search(rf"(?m)^tests -o:{mode}: [1-9]\d* tests; vectors ", end):
            raise ValueError("missing Odin test and vector results for " + mode)
