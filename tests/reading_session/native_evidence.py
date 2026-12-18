"""Check recorded owner observations independently of the native driver's exit."""
import re

SCENARIOS = {
    "main": 4,
    "empty-second-window": 1,
    "resize": 3,
    "handler-error": 1,
    "timeout": 0,
    "early-close": None,
}
SUMMARY = re.compile(
    r"SESSION focus=(true|false) submitted=(\d+) finished=(\d+) completed=(\d+) "
    r"failed=0 settled=true credits=(\d+) close=(Requested|Native_Closed) hooks=1"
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
    focus, submitted, finished, completed, count, reason = SUMMARY.fullmatch(lines[-1]).groups()
    count = int(count)
    require(submitted == finished == completed, f"{name}: incomplete GPU drain")
    require(count == len(lines) - 1, f"{name}: missing credit records")
    require(1 <= count <= 256 if early else count == expected, f"{name}: count")
    require(reason == ("Native_Closed" if early else "Requested"), f"{name}: wrong close")
    require(not count or focus == "true", f"{name}: missing focus")
    last = 0
    for index, line in enumerate(lines[:-1]):
        fields = line.split()
        require(len(fields) == 20 and fields[:2] == ["CREDIT", str(index)], f"{name}: credit order")
        require(fields[2] == str(success and index == count - 1).lower(), f"{name}: close intent")
        require(all(x.isdecimal() for x in fields[3:14]), f"{name}: invalid counter")
        epoch, ticket_epoch, inc, gen, live, ack, seq, sent, done, ok, errors = map(int, fields[3:14])
        require(epoch == ticket_epoch and inc > 0 and gen == live == ack, f"{name}: stale ticket")
        require(last < seq == sent == done == ok < 2**32 - 1 and not errors, f"{name}: incomplete credit")
        require(fields[14:] == ["true"] * 4 + ["false", "true"], f"{name}: ineligible credit")
        last = seq
    require(last <= int(submitted), f"{name}: missing submission")
    if success:
        require(last == int(submitted), f"{name}: uncredited final frame")
    return last


# In particular, a focus interruption must not impersonate a native close.
EXPECTED_LATCH = {
    "handler-error": "LATCH cause=Handler site=handler_error",
    "timeout": "LATCH cause=Timeout site=service_timeout",
    "early-close": "LATCH cause=Interrupted site=close_native",
}


def audit_native(log):
    groups = {}
    latches = {}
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
        elif line.startswith(("CREDIT", "SESSION")):
            require(current is not None, "record outside scenario")
            groups[current].append(line)
    require(list(groups) == list(SCENARIOS), "incomplete or unordered scenarios")
    require(latches == EXPECTED_LATCH, "missing termination cause")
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
