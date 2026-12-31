"""Check evidence from a supervised five-pane macOS workspace run."""
import re

PANES = (b"Code", b"Document", b"Rich", b"Draw", b"Diagram")
IME = (
    b"workspace IME and hits rejected stale drawable pixels and recovered on both frames",
    b"workspace IME held pinned text through key loss and rejected stale queries during resize",
    b"workspace IME passed mark, replace, cancel, commit, undo and malformed UTF-16",
)


# Native pointer, key, scroll receipts and Diagram down, move, up, zoom,
# fit, Space Down and Space Up deliveries, in completed frame order.
NAVIGATION = (
    (b"drag", b"2,1,0", b"1,1,0,0,0,1,0"),
    (b"release", b"4,4,0", b"1,0,2,0,0,1,2"),
    (b"zoom", b"2,0,1", b"1,0,1,1,0,0,0"),
    (b"chrome", b"0,0,1", b"0,0,0,0,0,0,0"),
    (b"fit", b"0,1,0", b"0,0,0,0,1,0,0"),
    (b"displace", b"0,0,1", b"0,0,0,1,0,0,0"),
    (b"settled", b"0,0,0", b"0,0,0,0,0,0,0"),
    (b"draw-f", b"0,1,0", b"0,0,0,0,0,0,0"),
    (b"draw-settled", b"0,0,0", b"0,0,0,0,0,0,0"),
)


def navigation(stderr, finished):
    rows = [line for line in stderr.splitlines() if line.startswith(b"NAV ")]
    if len(rows) != len(NAVIGATION):
        raise ValueError("missing or duplicated Diagram observation")
    previous, camera = 0, None
    for row, (name, hooks, events) in zip(rows, NAVIGATION):
        match = re.fullmatch(rb"NAV (\S+) frame=(\d+) camera=(\d+) normal_idle=true "
                             rb"samples=(\d+) hooks=([\d,]+) events=([\d,]+)", row)
        if not match or (match[1], match[5], match[6]) != (name, hooks, events):
            raise ValueError(f"wrong input routing {row!r}")
        if not previous < int(match[2]) <= finished or int(match[4]) != 2 + 2 * sum(map(int, hooks.split(b","))):
            raise ValueError("missing completed frame or intermediate strip sample")
        previous = int(match[2])
        if camera is None or name == b"draw-f":
            camera = match[3]
        if match[3] != camera:
            raise ValueError("strip moved during Diagram navigation")


def verify(stdout, stderr):
    match = re.fullmatch(
        rb"WORKSPACE_LIVE_OK panes=5 submitted=([1-9][0-9]*) finished=([1-9][0-9]*) failed=0 released=5\n",
        stdout,
    )
    if not match or match[1] != match[2]:
        raise ValueError("missing, duplicated or inconsistent GPU completion report")
    if not re.search(
        rb"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+ workspace\[\d+:\d+\] Metal API Validation Enabled$",
        stderr, re.M,
    ):
        raise ValueError("Metal validation unavailable")
    navigation(stderr, int(match[2]))
    reports = [line for line in stderr.splitlines() if line.startswith(b"workspace ")]
    expected = [b"workspace interaction passed for " + pane for pane in PANES]
    expected[2:2] = IME
    expected.insert(1, b"workspace Document recovered repeated Down and lost primary with controller-only Up")
    expected.insert(-1, b"workspace Diagram Space Up passed immediate, deferred, unmatched forwarding, nested duplicate mouse Up and fresh press")
    expected.append(b"workspace retained five panes through pan, blur, resize and focus switches")
    for pane in (b"Code", b"Rich"):
        index = expected.index(b"workspace interaction passed for " + pane)
        expected.insert(index, b"workspace clipboard " + pane + b" rejected cut, copied once, pasted once and restored")
    expected.insert(1, b"workspace columns preserved edit through cycle, maximize, swap, stack, resize and expel")
    expected.insert(2, b"workspace overview rejected edge and interrupted drags, then reordered once")
    if reports != expected:
        raise ValueError(f"unexpected workspace interaction reports {reports!r}")


def check_controls(stdout, stderr):
    """Mutate one fact at a time, only after the actual native baseline passes."""
    verify(stdout, stderr)
    cases = [
        (stdout * 2, stderr),
        (stdout.replace(b" finished=", b" finished=9"), stderr),
        (stdout.replace(b"failed=0", b"failed=1"), stderr),
        (stdout.replace(b"released=5", b"released=4"), stderr),
        (stdout, stderr.replace(b"Metal API Validation Enabled", b"Metal API Validation Enabled? No")),
        (stdout, stderr + IME[0] + b"\n"),
    ]
    cases.extend((stdout, stderr.replace(line + b"\n", b""))
                 for line in stderr.splitlines() if line.startswith(b"workspace "))
    for row in stderr.splitlines():
        if not row.startswith(b"NAV "):
            continue
        for key in (b"frame", b"samples", b"hooks", b"events"):
            cases.append((stdout, stderr.replace(row, re.sub(key + rb"=[0-9,]+", key + b"=999999", row))))
        cases.append((stdout, stderr.replace(row, row.replace(b"normal_idle=true", b"normal_idle=false"))))
    cases.append((stdout, re.sub(rb"camera=\d+", b"camera=999999", stderr, count=1)))
    for index, case in enumerate(cases):
        try:
            verify(*case)
        except ValueError:
            continue
        raise AssertionError(f"workspace evidence control {index} did not fail")
    return len(cases)
