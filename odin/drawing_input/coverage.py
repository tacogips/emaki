"""Measured reachability of the random Quint traces of input.qnt.

Usage (from the repository root, after the randomized run has written its ITF
traces, for example under traces.NNNNNNNNNN in the Raven output directory):

    python3 -I odin/drawing_input/coverage.py traces.NNNNNNNNNN in the Raven output directory [more dirs]

It counts, over every state of every `*.itf.json` file, the events that the
invariants of input.qnt are vacuous without, prints the totals, and exits 1 if
any required count is zero. It reads traces only; it never writes files.
"""

import glob
import json
import os
import sys


def num(v):
    if isinstance(v, dict) and "#bigint" in v:
        return int(v["#bigint"])
    return v


def main(dirs):
    files = []
    for d in dirs:
        files += sorted(glob.glob(os.path.join(d, "*.itf.json")))
    if not files:
        print("no *.itf.json files found", file=sys.stderr)
        return 2
    c = {}

    def bump(k):
        c[k] = c.get(k, 0) + 1

    for f in files:
        with open(f) as fh:
            trace = json.load(fh)
        bump("traces")
        for st in trace["states"]:
            r = st["row"]
            op, ctl, doc, out, pv = r["inp"]["op"], r["ctl"], r["doc"], r["out"], r["pv"]
            pre_doc = r["pre_doc"]
            bump("states")
            left, mid = num(ctl["left"]), num(ctl["middle"])
            if left != 0:
                bump("left_active")
            if mid != 0:
                bump("mid_active")
            if left != 0 and mid != 0:
                bump("both_active")
            if not ctl["editable"]:
                bump("read_only_states")
            if ctl["b_on"]:
                bump("bounds_present")
            if out["err"] != "none":
                bump("errors")
            if out["changed"]:
                bump("changed")
            if out["redraw"]:
                bump("redraw")
            if out["focus"]:
                bump("focus")
            if pv["on"]:
                bump("preview_on")
                bump("preview_kind_%d" % num(pv["kind"]))
            if out["added_on"]:
                bump("added")
                shapes = doc["shapes"]
                bump("added_tool_%d" % num(pre_doc["tool"]))
                if len(shapes) == 0:
                    bump("INCONSISTENT_added_without_shape")
            if op == "undo" and out["changed"]:
                bump("undo_moved")
            if op == "redo" and out["changed"]:
                bump("redo_moved")
            if op == "undo" and not out["changed"] and out["err"] == "none" and ctl["editable"]:
                bump("undo_empty")
            if op == "redo" and not out["changed"] and out["err"] == "none" and ctl["editable"]:
                bump("redo_empty")
            if (op == "down" and num(r["inp"]["button"]) == 0 and num(doc["tool"]) == 0
                    and out["focus"] and out["redraw"] and doc["sel_on"]):
                bump("select_hits")
            if (op == "down" and num(r["inp"]["button"]) == 0 and num(doc["tool"]) == 0
                    and out["focus"] and out["redraw"] and not doc["sel_on"]):
                bump("select_misses")
            if op in ("move", "up") and out["err"] == "none" and not out["redraw"]:
                bump("stale_or_ignored_pointer")
            if op in ("cancel", "focus_lost") and out["redraw"]:
                bump("cancel_dropped_left")
            if len(doc["undo_s"]) > 0:
                bump("undo_stack_nonempty")
            if len(doc["redo_s"]) > 0:
                bump("redo_stack_nonempty")
            if op == "down" and num(r["inp"]["button"]) == 0 and left != 0 and num(r["pre_ctl"]["left"]) == 0:
                bump("left_captures")
            if op == "down" and num(r["inp"]["button"]) == 1 and mid != 0 and num(r["pre_ctl"]["middle"]) == 0:
                bump("middle_captures")
    for k in sorted(c):
        print("%s=%d" % (k, c[k]))
    required = [
        "left_captures", "middle_captures", "left_active", "mid_active", "both_active",
        "added", "changed", "preview_on", "undo_moved", "redo_moved", "select_hits",
        "undo_stack_nonempty", "redo_stack_nonempty", "cancel_dropped_left",
        "read_only_states", "errors",
    ]
    missing = [k for k in required if c.get(k, 0) == 0]
    if c.get("INCONSISTENT_added_without_shape", 0):
        missing.append("INCONSISTENT_added_without_shape")
    if missing:
        print("VACUOUS OR INCONSISTENT: " + ", ".join(missing), file=sys.stderr)
        return 1
    print("all required counts are nonzero")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
