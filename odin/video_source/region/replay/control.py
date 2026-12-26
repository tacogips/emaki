#!/usr/bin/env python3
"""Replay the current small ownership model against compiled decision tables.

This is a supplemental control, not the full receipt/command replay required
by the design. Each invocation reads a fresh trace and fresh compiled table.
"""
import json
import re
import subprocess
import sys
from pathlib import Path
sys.path.append(str(Path(__file__).resolve().parents[4] / "scripts"))
import check_jobs  # noqa: E402


def integer(value):
    if (not isinstance(value, dict) or set(value) != {"#bigint"} or
            not isinstance(value["#bigint"], str) or
            not re.fullmatch(r"0|[1-9][0-9]*", value["#bigint"])):
        raise ValueError("invalid ITF natural")
    return int(value["#bigint"])


def basic_decision(key):
    """Independent contract for each basic decision table row."""
    parts = key.split()
    kind, phase = parts[0], int(parts[1])
    if kind == "region":
        ok, encoded = map(int, parts[2:])
        if phase != 1:
            return phase, 0, 0
        return (2, 1, 0) if ok and encoded else (1, 0, 1)
    if kind == "cancel":
        retired = phase != 0 and int(parts[2]) == 1
        return (0 if retired else phase), int(retired), 0
    result, fresh = map(int, parts[2:])
    retired = phase == 2 and result in (1, 2)
    return (0 if retired else phase), int(retired), int(phase == 2 and result == 1 and fresh == 1)


def table(binary):
    result = subprocess.run([binary], capture_output=True, text=True, timeout=check_jobs.TIMEOUT)
    if result.returncode or result.stderr:
        raise ValueError("decision producer failed: " + result.stderr)
    rows = {}
    preflights = set()
    composed = set()
    receipts = set()
    receipt_edges = set()
    for line in result.stdout.splitlines():
        edge = re.fullmatch(r"receipt_edge ([0-5]) ([0-2]) ([0-2]) \| ([0-4])", line)
        if edge:
            scenario, phase, op, value = map(int, edge.groups())
            key = (scenario, phase, op)
            expected = (1 if scenario == 0 else 2 if scenario in (2, 3) else
                        3 if phase == 0 else 2 if scenario == 4 else 4 if phase == 1 and op != 1 else 0)
            if key in receipt_edges or value != expected:
                raise ValueError("invalid receipt edge table")
            receipt_edges.add(key)
            continue
        receipt = re.fullmatch(r"receipt (0|[1-9][0-9]{0,3}) ([0-2]) ([0-2]) \| ([0-4])", line)
        if receipt:
            mask, phase, op, value = map(int, receipt.groups())
            key = (mask, phase, op)
            expected = (1 if mask & 1 else 2 if mask & (2 | 4 | 512) else
                        3 if phase == 0 else 2 if mask & 504 else
                        4 if phase == 1 and op != 1 else 0)
            if mask >= 1024 or key in receipts or value != expected:
                raise ValueError("invalid receipt table")
            receipts.add(key)
            continue
        composition = re.fullmatch(r"composed ([0-8]) ([01]) ([01]) \| ([0-8]) ([0-2]) ([01]) ([01]) ([01]) ([01]) ([01]) ([01])", line)
        if composition:
            status, encoded, success, primary, phase, bound, cancel, retired, receipt, used, commands = map(int, composition.groups())
            key = (status, encoded, success)
            should_bind = status == 0 and encoded == 1
            should_retire = not should_bind and success == 1
            expected = (status, 2 if should_bind else 0 if should_retire else 1,
                        int(should_bind), int(not should_bind), int(should_retire), int(not should_retire),
                        int(not should_retire), int(should_bind))
            if key in composed or (primary, phase, bound, cancel, retired, receipt, used, commands) != expected:
                raise ValueError("invalid composed table")
            composed.add(key)
            continue
        preflight = re.fullmatch(r"preflight ([01]) ([1-9]|1[0-6]) (0|[1-9]|1[0-7]) \| ([0-2])", line)
        if preflight:
            handles, capacity, used, value = map(int, preflight.groups())
            key = (handles, capacity, used)
            if key in preflights or used > capacity + 1 or value != (1 if not handles else 2 if used >= capacity else 0):
                raise ValueError("invalid preflight table")
            preflights.add(key)
            continue
        match = re.fullmatch(r"((?:region [0-2] [01] [01]|cancel [0-2] [01]|poll [0-2] [0-3] [01])) \| ([0-2]) ([01]) ([01])", line)
        if not match or match[1] in rows:
            raise ValueError("invalid decision table")
        value = tuple(map(int, match.group(2, 3, 4)))
        if value != basic_decision(match[1]):
            raise ValueError("invalid basic decision table: " + match[1])
        rows[match[1]] = value
    if len(receipt_edges) != 6 * 3 * 3 or len(receipts) != 1024 * 3 * 3 or len(rows) != 42 or len(composed) != 36 or len(preflights) != sum(2 * (c + 2) for c in range(1, 17)):
        raise ValueError("incomplete decision table")
    return rows


def replay(path, decisions):
    def unique(pairs):
        result = {}
        for key, value in pairs:
            if key in result:
                raise ValueError(f"duplicate trace key: {key}")
            result[key] = value
        return result

    trace = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique,
                       parse_constant=lambda value: (_ for _ in ()).throw(ValueError(value)))
    if (not isinstance(trace, dict) or not isinstance(trace.get("#meta"), dict) or
            trace["#meta"].get("status") != "ok" or
            not isinstance(trace.get("states"), list) or not trace["states"]):
        raise ValueError(f"{path.name}: invalid or empty trace")
    state = {"a": {"phase": 0, "gen": 0, "stamp": 0},
             "b": {"phase": 0, "gen": 0, "stamp": 0},
             "imports": 0, "retired": 0, "binds": 0, "commands": 0,
             "current": 1, "published": 0}
    for step, row in enumerate(trace["states"]):
        if not isinstance(row, dict) or set(row) != {"#meta", "cleanup", "encoded", "index", "ok", "op", "s"}:
            raise ValueError(f"{path.name} step={step}: invalid fields")
        i = integer(row["index"])
        if i not in (0, 1) or any(type(row[k]) is not bool for k in ("ok", "encoded", "cleanup")):
            raise ValueError(f"{path.name} step={step}: invalid inputs")
        slot = state["a" if i == 0 else "b"]
        op = row["op"]
        if step == 0:
            if op != "init" or i != 0 or row["ok"] or row["encoded"] or row["cleanup"]:
                raise ValueError("invalid init")
        elif op == "draw":
            if slot["phase"] != 0:
                raise ValueError("draw on live slot")
            phase, bound, cancel = decisions[f'region 1 {int(row["ok"])} {int(row["encoded"])}']
            slot.update(phase=phase, gen=slot["gen"] + 1, stamp=state["current"])
            state["imports"] += 1
            state["binds"] += bound
            state["commands"] += bound
            if cancel:
                phase, retired, _ = decisions[f'cancel {phase} {int(row["cleanup"])}']
                slot["phase"] = phase
                state["retired"] += retired
                if retired:
                    slot["stamp"] = 0
        elif op == "cancel":
            if row["ok"] or row["encoded"]:
                raise ValueError("invalid cancel inputs")
            old_phase = slot["phase"]
            if old_phase == 0:
                raise ValueError("cancel on vacant slot")
            phase, retired, _ = decisions[f'cancel {old_phase} {int(row["cleanup"])}']
            slot["phase"] = phase
            state["retired"] += retired
            state["commands"] -= retired * int(old_phase == 2)
            if retired:
                slot["stamp"] = 0
        elif op in ("finish", "pending"):
            if row["encoded"] or row["cleanup"]:
                raise ValueError("invalid finish inputs")
            if op == "pending" and row["ok"]:
                raise ValueError("invalid pending inputs")
            if slot["phase"] != 2:
                raise ValueError("finish on unbound slot")
            fresh = int(slot["stamp"] == state["current"])
            result = 0 if op == "pending" else (1 if row["ok"] else 2)
            phase, retired, publishable = decisions[f'poll 2 {result} {fresh}']
            slot.update(phase=phase, stamp=0 if retired else slot["stamp"])
            state["retired"] += retired
            state["commands"] -= retired
            state["published"] += publishable
        elif op == "seek":
            if i != 0 or row["ok"] or row["encoded"] or row["cleanup"]:
                raise ValueError("invalid seek inputs")
            state["current"] += 1
        else:
            raise ValueError(f"unknown operation {op}")
        expected = row["s"]
        if set(expected) != set(state):
            raise ValueError("invalid state fields")
        for key, actual in state.items():
            if isinstance(actual, dict):
                if set(expected[key]) != set(actual):
                    raise ValueError("invalid slot fields")
                fields = ((key + "." + k, integer(expected[key][k]), v) for k, v in actual.items())
            else:
                fields = [(key, integer(expected[key]), actual)]
            for field, want, got in fields:
                if want != got:
                    raise ValueError(f"trace={path.name} step={step} field={field} expected={want} actual={got}")


def main():
    if len(sys.argv) != 3:
        raise ValueError("expected binary and trace directory")
    decisions = table(sys.argv[1])
    paths = sorted(Path(sys.argv[2]).glob("*.itf.json"))
    if len(paths) != 202:
        raise ValueError("expected 202 traces")
    for path in paths:
        replay(path, decisions)
    print(f"Replayed {len(paths)} supplemental traces against {sys.argv[1]}")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError, subprocess.TimeoutExpired) as exc:
        print(exc, file=sys.stderr)
        sys.exit(1)
