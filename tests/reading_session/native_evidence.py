"""Check recorded owner observations independently of the native driver's exit.

Eligibility (an inert process, window and delivery), actual focus and the real
presentation target are separate observations. A finite plan is credited only
while actual focus was never observed and Gekko's forbidden-effect count is zero.
"""
import re

# Credits per scenario: N+1 for N keys, zero when the deadline wins.
SCENARIOS = {
    "main": 4,
    "empty-second-window": 1,
    "resize": 3,
    "handler-error": 1,
    "timeout": 0,
    "early-close": 1,
}
# Native service-point actions (native test build only), one per scenario.
SERVICE_POINTS = {"resize": "resize", "early-close": "close"}
PATHS = ("Drawable", "Offscreen")
SUMMARY = re.compile(
    r"SESSION focus=(true|false) eligible=(true|false) inert=(true|false) services=(\d+) "
    r"forbidden=(\d+) path=(Drawable|Offscreen|Unselected) "
    r"submitted=(\d+) finished=(\d+) completed=(\d+) "
    r"failed=0 settled=true credits=(\d+) close=(Requested|Native_Closed) hooks=1"
)
POINT = re.compile(
    r"SERVICE_POINT (resize|close) owned=true invisible=true keys=(\d+) credits=(\d+)"
    r"(?: changed=true refreshed=true refresh_credits=(\d+)| sent=true)"
)


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def audit_session(name, lines):
    require(name in SCENARIOS, "unknown scenario")
    return _audit_records(name, lines, SCENARIOS[name], name == "early-close",
                          name in ("main", "empty-second-window", "resize"))


def audit_presentations(lines, expected):
    """Return the last credited sequence for a successful finite reader run."""
    require(type(expected) is int and 1 <= expected <= 256, "invalid presentation count")
    return _audit_records("reader", lines, expected, False, True)


def _audit_records(name, lines, expected, early, success):
    require(lines and SUMMARY.fullmatch(lines[-1]), f"{name}: missing clean close")
    (focus, eligible, inert, services, forbidden, path,
     submitted, finished, completed, count, reason) = SUMMARY.fullmatch(lines[-1]).groups()
    count = int(count)
    require(focus == "false", f"{name}: actual focus observed")
    require(inert == "true" and forbidden == "0", f"{name}: session not inert")
    require(int(services) >= 1, f"{name}: no positive service observation")
    require(not count or eligible == "true", f"{name}: credits without eligibility")
    require(not count or path in PATHS, f"{name}: credits without a selected real target")
    require(submitted == finished == completed, f"{name}: incomplete GPU drain")
    require(count == len(lines) - 1, f"{name}: missing credit records")
    require(count == expected, f"{name}: count")
    require(reason == ("Native_Closed" if early else "Requested"), f"{name}: wrong close")
    last = 0
    for index, line in enumerate(lines[:-1]):
        fields = line.split()
        require(len(fields) == 22 and fields[:2] == ["CREDIT", str(index)], f"{name}: credit order")
        require(fields[2] == str(success and index == count - 1).lower(), f"{name}: close intent")
        require(all(x.isdecimal() for x in fields[3:14]), f"{name}: invalid counter")
        epoch, ticket_epoch, inc, gen, live, ack, seq, sent, done, ok, errors = map(int, fields[3:14])
        require(epoch == ticket_epoch and inc > 0 and gen == live == ack, f"{name}: stale ticket")
        require(last < seq == sent == done == ok < 2**32 - 1 and not errors, f"{name}: incomplete credit")
        require(fields[14:20] == ["true"] * 4 + ["false", "true"], f"{name}: ineligible credit")
        require(fields[20] == "false", f"{name}: credit under actual focus")
        require(fields[21] == path, f"{name}: credit target differs from the selected target")
        last = seq
    require(last <= int(submitted), f"{name}: missing submission")
    if success:
        require(last == int(submitted), f"{name}: uncredited final frame")
    return last


def audit_service_point(name, line):
    """The action ran on the host-owned invisible window after exactly one
    handler and one credit; a resize refreshed metrics before any new credit."""
    m = POINT.fullmatch(line)
    require(m, f"{name}: malformed service point")
    kind, keys, credits, refresh = m.groups()
    require(kind == SERVICE_POINTS[name], f"{name}: wrong action")
    require(keys == "1" and credits == "1", f"{name}: wrong service point")
    require((refresh == "1") if kind == "resize" else refresh is None,
            f"{name}: metrics not refreshed before the next credit")
    return kind


# In particular, a focus interruption must not impersonate a native close.
EXPECTED_LATCH = {
    "handler-error": "LATCH cause=Handler site=handler_error",
    "timeout": "LATCH cause=Timeout site=service_timeout",
    "early-close": "LATCH cause=Interrupted site=close_native",
}


def audit_native(log):
    groups = {}
    latches = {}
    points = {}
    current = None
    for line in log.splitlines():
        if line.startswith("scenario "):
            current = line.removeprefix("scenario ")
            require(current not in groups, "duplicate scenario")
            groups[current] = []
        elif line.startswith("FOCUS_LOST"):
            raise ValueError(f"{current}: unexpected {line}")
        elif line.startswith("LATCH"):
            require(current in EXPECTED_LATCH and current not in latches,
                    f"{current}: unexpected or repeated latch")
            require(line == EXPECTED_LATCH[current], f"{current}: wrong termination cause")
            latches[current] = line
        elif line.startswith("DEADLINE"):
            require(current == "timeout", f"{current}: unexpected {line}")
        elif line.startswith("SERVICE_POINT"):
            require(current in SERVICE_POINTS and current not in points,
                    f"{current}: unexpected or repeated service point")
            points[current] = audit_service_point(current, line)
        elif line.startswith(("CREDIT", "SESSION")):
            require(current is not None, "record outside scenario")
            groups[current].append(line)
    require(list(groups) == list(SCENARIOS), "incomplete or unordered scenarios")
    require(latches == EXPECTED_LATCH, "missing termination cause")
    require(set(points) == set(SERVICE_POINTS), "missing native service-point action")
    for name, lines in groups.items():
        audit_session(name, lines)


def audit_app(output, diagnostics, pinned=False):
    lines = output.splitlines()
    success = "native driver: quarantine verified" if pinned else "native driver: all scenarios passed"
    require(lines and lines[-1] == success and lines.count(success) == 1,
            "missing unique final driver success")
    require(not any(line.startswith(("FAIL", "native driver:")) for line in lines[:-1]),
            "driver reported failure")
    require(re.fullmatch(
        r"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+ EmakiReader\[\d+:\d+\] Metal API Validation Enabled\n",
        diagnostics), "missing Metal validation or unexpected diagnostics")
    if pinned:
        require(not any(x.startswith(("FOCUS_LOST", "LATCH")) for x in lines),
                "pin control interrupted before quarantine")
        require([x for x in lines if x.startswith("scenario ")] == ["scenario main"], "pin scenario")
        for label in ("unsafe painter refusal", "completed main before quarantine",
                      "quarantined destroy refused", "quarantined retry refused", "quarantine remains pinned"):
            require(lines.count("PASS " + label) == 1, "missing pin control: " + label)
        audit_session("main", [x for x in lines if x.startswith(("CREDIT", "SESSION", "DEADLINE"))])
    else:
        audit_native(output)
