"""Check evidence from a supervised five-pane macOS workspace run."""
import re

PANES = (b"Code", b"Document", b"Rich", b"Draw", b"Diagram")
IME = (
    b"workspace IME rejected stale queries during pinned blur and resize, then recovered",
    b"workspace IME passed mark, replace, cancel, commit, undo and malformed UTF-16",
)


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
    reports = [line for line in stderr.splitlines() if line.startswith(b"workspace ")]
    expected = [b"workspace interaction passed for " + pane for pane in PANES]
    expected[2:2] = IME
    expected.insert(1, b"workspace Document recovered repeated Down and lost primary with controller-only Up")
    expected.insert(-1, b"workspace Diagram Space Up passed immediate, deferred, unmatched forwarding, nested duplicate mouse Up and fresh press")
    expected.append(b"workspace retained five panes through pan, blur, resize and focus switches")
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
    for index, case in enumerate(cases):
        try:
            verify(*case)
        except ValueError:
            continue
        raise AssertionError(f"workspace evidence control {index} did not fail")
    return len(cases)
