"""Audit per-transition resource ownership in directed and random Rust ITF traces."""

COUNTS = ("acquires", "drops", "imports", "retires", "binds", "releases", "publishes")
FIELDS = (*COUNTS, "owner", "cap", "serial", "display", "x", "y")
SLOT = ("phase", "gen", "stamp", "route", "cmd")
NAMES = ("a", "b")


def snapshot(raw, number):
    if set(raw) != {*FIELDS, *NAMES, "disposed"} or type(raw["disposed"]) is not bool:
        raise ValueError("invalid lifecycle fields")
    state = {field: number(raw[field]) for field in FIELDS}
    state["disposed"] = raw["disposed"]
    for name in NAMES:
        if set(raw[name]) != set(SLOT):
            raise ValueError("invalid slot fields")
        state[name] = tuple(number(raw[name][key]) for key in SLOT)
    return state


def expected_outcome(state, action):
    """Derive the result from the pre-state and inputs, never the trace verdict."""
    op, i, j, k = action
    used = sum(state[n][0] != 0 for n in NAMES)
    if op == "init":
        return "Ok", "Ok"
    if op == "open":
        if state["cap"] or i not in (1, 2):
            raise ValueError("invalid open")
        return "Ok", "Ok"
    if op == "close":
        if not state["cap"]:
            raise ValueError("invalid close")
        return ("Busy" if used else "Ok"), "Ok"
    if op in ("show", "seek", "dispose", "replace"):
        if not state["cap"] or (state["disposed"] and op != "replace"):
            raise ValueError("invalid display transition")
        return "Ok", "Ok"
    if op == "command":
        return "Ok", "Ok"
    if op == "draw":
        if (not state["cap"] or i not in (1, 2) or j not in range(7) or
                k not in (-2, -1, 1, 2) or state["xy"[i-1]] > 1):
            raise ValueError("invalid draw inputs")
        if j == 0:
            return "Input", "Ok"
        if used == state["cap"]:
            return "Full", "Ok"
        if not state["display"]:
            return "Unavailable", "Ok"
        if j == 1:
            return "Mapping", "Ok"
        return {4: "Dimensions", 5: "Device", 6: "Encoding"}.get(j, "Ok"), (
            "Phase" if j != 2 and k < 0 else "Ok")
    if op in ("current", "poll", "discard"):
        if not 0 <= i < state["cap"] or j not in range(5):
            raise ValueError("invalid observation inputs")
        phase, generation, stamp, _, command = state[NAMES[i]]
        if generation == 0:
            raise ValueError("observation without generation")
        if j == 2:
            result = "Owner"
        elif j == 1:
            result = "Stale"
        elif not phase:
            result = "Duplicate"
        elif j > 2:
            result = "Stale"
        elif op != "discard" and phase == 1:
            result = "Phase"
        elif op == "current":
            result = "Current" if state["display"] > 0 and stamp == state["display"] else "Expired"
        elif op == "discard":
            result = "Ok" if phase == 1 or state["xy"[command-1]] == 5 else "Phase"
        else:
            stage = state["xy"[command-1]]
            result = "Ok" if stage == 3 else "GPU_Error" if stage == 4 else "Pending"
        return result, "Ok"
    raise ValueError("unknown operation")


def transition(before, action, status, cleanup, publish):
    """Account for exactly the effects permitted by one observed operation."""
    op, i, j, k = action
    after = before.copy()
    expected = expected_outcome(before, action)
    if (status, cleanup) != expected:
        raise ValueError(f"outcome expected {expected} got {(status, cleanup)}")
    if type(publish) is not bool:
        raise ValueError("invalid publication type")
    if op == "open":
        after.update(cap=i, owner=before["owner"] + 1, disposed=False, a=(0,)*5, b=(0,)*5)
    elif op == "close" and status == "Ok":
        after.update(cap=0, display=0)
    elif op in ("seek", "show", "dispose", "replace"):
        serial = before["serial"] + 1
        after.update(serial=serial, display=serial if op in ("show", "replace") else 0,
                     disposed=op == "dispose")
    elif op == "command":
        if i not in (1, 2) or j not in (2, 3, 4, 5):
            raise ValueError("invalid command")
        key = "xy"[i-1]
        if before[key] != (1 if j in (2, 5) else 2):
            raise ValueError("invalid command transition")
        if j == 2 and any(before[n][4] == i and before[n][2] != before["display"] for n in NAMES):
            raise ValueError("stale submission")
        after[key] = j
    elif op == "draw" and status not in ("Input", "Full", "Unavailable"):
        after["acquires"] += 1
        after["drops"] += 1
        if status != "Mapping":
            name = "a" if before["a"][0] == 0 else "b"
            if before[name][0] or i not in (1, 2) or not before["display"]:
                raise ValueError("invalid import")
            generation = before[name][1] + 1
            after["imports"] += 1
            if j == 2:
                after["binds"] += 1
                after[name] = (2, generation, before["display"], abs(k), i)
                after["xy"[i-1]] = 1
            elif cleanup == "Phase":
                after[name] = (1, generation, before["display"], abs(k), 0)
            else:
                after[name] = (0, generation, 0, 0, 0)
                after["retires"] += 1
    elif op in ("discard", "poll") and status in ("Ok", "GPU_Error"):
        if not 0 <= i < before["cap"] or j:
            raise ValueError("invalid retirement receipt")
        name = NAMES[i]
        phase, generation, stamp, _, cmd = before[name]
        if not phase or (op == "poll" and not cmd):
            raise ValueError("invalid retirement phase")
        after[name] = (0, generation, 0, 0, 0)
        after["retires"] += 1
        if cmd:
            stage = "xy"[cmd-1]
            terminal = 5 if op == "discard" else (3 if status == "Ok" else 4)
            if before[stage] != terminal:
                raise ValueError("nonterminal command retirement")
            after["releases"] += 1
            if before[NAMES[1-i]][4] != cmd:
                after[stage] = 0
        if op == "poll" and status == "Ok" and stamp == before["display"] and not before["disposed"]:
            after["publishes"] += 1
    if publish != (after["publishes"] != before["publishes"]):
        raise ValueError("incorrect publication eligibility")
    return after


def audit_transitions(rows, number, name):
    expected = dict.fromkeys(FIELDS, 0)
    expected.update(a=(0,)*5, b=(0,)*5, disposed=False)
    for index, row in enumerate(rows):
        try:
            action = (row["op"], *(number(row[field]) for field in ("i", "j", "k")))
            if index == 0 and (action != ("init", 0, 0, 0) or row["status"] != "Ok" or row["cleanup"] != "Ok"):
                raise ValueError("wrong initial action")
            expected = transition(expected, action, row["status"], row["cleanup"], row["publish"])
            actual = snapshot(row["s"], number)
            for key, value in expected.items():
                if value != actual[key]:
                    raise ValueError(f"{key} expected {value} got {actual[key]}")
        except (KeyError, TypeError, ValueError) as exc:
            raise ValueError(f"{name} state {index}: {exc}") from exc


# Inputs and results required specifically in the named runs. Random
# occurrences cannot stand in for a missing directed witness.
def event(op, i=0, j=0, k=0, status="Ok", cleanup="Ok", publish=False):
    return (op, i, j, k, status, cleanup, publish)


SCENARIOS = {
    "skipReuseTest": [
        event("draw", 1, 3, 1), event("draw", 1, 3, -1, cleanup="Phase"),
        event("current", status="Phase"), event("poll", status="Phase"),
        event("discard"), event("discard", status="Duplicate"),
        event("draw", 1, 2, 1), event("poll", 0, 1, status="Stale"),
        event("draw", 2, 0, 1, "Input"), event("draw", 2, 2, 1, "Full"),
        event("command", 1, 5), event("discard"),
    ],
    "sharedTest": [
        event("draw", 1, 2, 1), event("draw", 1, 3, 2), event("draw", 1, 2, 2),
        event("current", status="Current"), event("poll", 1, status="Pending"),
        event("command", 1, 2), event("discard", 1, status="Phase"),
        event("poll", status="Pending"), event("poll", status="Pending"),
        event("command", 1, 3), event("poll", 1, publish=True), event("poll", publish=True),
    ],
    "refusalTest": [
        event("draw", 1, 1, 1, "Mapping"), event("draw", 1, 2, 1),
        event("draw", 1, 4, 2, "Dimensions"), event("draw", 1, 4, -2, "Dimensions", "Phase"),
        event("discard", 1), event("draw", 1, 5, 1, "Device"),
        event("draw", 1, 5, -1, "Device", "Phase"), event("discard", 1),
        event("draw", 1, 6, 1, "Encoding"), event("draw", 1, 6, -1, "Encoding", "Phase"),
        event("poll", status="Pending"), event("command", 1, 5),
        event("discard"), event("discard", 1),
    ],
    "abandonTest": [
        event("draw", 2, 2, 1), event("draw", 2, 2, 2), event("poll", status="Pending"),
        event("command", 2, 5), event("discard", 1), event("discard"),
    ],
    "disposedTest": [
        event("draw", 1, 2, 2), event("draw", 1, 2, 1), event("command", 1, 2),
        event("dispose"), event("command", 1, 3), event("poll", 1), event("poll"),
    ],
}


def audit_scenario(rows, number, name):
    if name not in SCENARIOS:
        return
    capacity = 1 if name == "skipReuseTest" else 2
    expected = [event("init"), event("open", capacity), event("show"), *SCENARIOS[name], event("close")]
    for index, (row, want) in enumerate(zip(rows, expected, strict=True)):
        got = (row["op"], *(number(row[k]) for k in "ijk"), row["status"], row["cleanup"], row["publish"])
        if got != want or type(row["publish"]) is not bool:
            raise ValueError(f"{name} directed witness {index}: expected {want} got {got}")


def check_controls(rows, number, name):
    """Mutate only copies of a trace that has already passed all transition checks."""
    from copy import deepcopy

    cases = {
        "sharedTest": [(4, "a.route", 2, "a expected "), (13, "x", 0, "x expected ")],
        "skipReuseTest": [(4, "a.gen", 1, "a expected ")],
        "disposedTest": [(8, "publish", True, "incorrect publication eligibility")],
    }
    for index, field, value, diagnostic in cases.get(name, ()):
        damaged = deepcopy(rows)
        row = damaged[index]
        if field == "publish":
            row[field] = value
            row["s"]["publishes"]["#bigint"] = "1"
        else:
            target = row["s"]
            for part in field.split("."):
                target = target[part]
            target["#bigint"] = str(value)
        try:
            audit_transitions(damaged, number, name)
        except ValueError as exc:
            if not str(exc).startswith(f"{name} state {index}: {diagnostic}"):
                raise
        else:
            raise ValueError(f"{name} accepted corrupted {field} at state {index}")
