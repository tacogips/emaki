"""Direct, bounded native probe runs that never touch the desktop.

Each probe is the owned executable, started as a plain child with closed
stdin, captured streams and Metal validation. The child reports what it
actually sampled about its process and window on a private pipe, so the
stdout and stderr transcripts keep their strict formats.
"""
import os
from pathlib import Path
import re
import subprocess

INERT_FD_ENV = "EMAKI_WORKSPACE_INERT_FD"
INERT_EXIT = 72
PHASES = ("Init", "Service", "Draw", "Close")
SAFE = re.compile(
    r"^INERT phase=(Init|Service|Draw|Close) ok=true sample=Inert_Sample\{"
    r"accessory = true, active = false, running = false, key_window = false, "
    r"main_window = false, visible = false, app_key = false, listed = false, forbidden = 0\}$")
ANY = re.compile(r"^INERT phase=(Init|Service|Draw|Close) ok=(true|false) ")


class Result:
    def __init__(self, returncode, stdout, stderr, inert):
        self.returncode, self.stdout, self.stderr, self.inert = returncode, stdout, stderr, inert

    def check_returncode(self):
        if self.returncode:
            raise subprocess.CalledProcessError(self.returncode, "probe", self.stdout, self.stderr)


def build(command, timeout):
    """Compile a fixture. Nothing is imported, opened or run."""
    print(command, flush=True)
    subprocess.run(command, check=True, timeout=timeout, stdin=subprocess.DEVNULL)


def run_direct(argv, timeout):
    """Run the owned executable directly and collect its inert observations."""
    read_fd, write_fd = os.pipe()
    env = dict(os.environ, MTL_DEBUG_LAYER="1")
    env[INERT_FD_ENV] = str(write_fd)
    try:
        try:
            done = subprocess.run([str(a) for a in argv], stdin=subprocess.DEVNULL,
                                  capture_output=True, timeout=timeout, cwd=Path.cwd(),
                                  env=env, pass_fds=(write_fd,))
        finally:
            os.close(write_fd)
        chunks = []
        while True:
            data = os.read(read_fd, 65536)
            if not data:
                break
            chunks.append(data)
    finally:
        os.close(read_fd)
    inert = b"".join(chunks).decode(errors="replace")
    return Result(done.returncode, done.stdout, done.stderr, inert)


def inert_ok(record, required):
    """Every sampled phase was fully inert and every required phase was sampled."""
    seen = set()
    for line in record.splitlines():
        if not ANY.match(line) or not SAFE.match(line):
            return False
        seen.add(ANY.match(line)[1])
    return set(required) <= seen and (required or not seen) and b"WORKSPACE_INERT_VIOLATION" not in record.encode()


def require_inert(result, required, label):
    """Fail on a violation, a missing phase, or any observation of a non-native run."""
    if result.returncode == INERT_EXIT or b"WORKSPACE_INERT_VIOLATION" in result.stderr:
        raise ValueError(f"{label}: the probe observed a non-inert process or window")
    if not inert_ok(result.inert, required):
        raise ValueError(f"{label}: missing or unsafe inert observation {result.inert!r}")
    # Corrupt each observed field and require rejection.
    for old, new in (("active = false", "active = true"), ("visible = false", "visible = true"),
                     ("key_window = false", "key_window = true"), ("listed = false", "listed = true"),
                     ("forbidden = 0", "forbidden = 1"), ("ok=true", "ok=false")):
        if result.inert and inert_ok(result.inert.replace(old, new, 1), required):
            raise AssertionError(f"{label}: accepted altered observation {old!r}")
    if required and inert_ok("", required):
        raise AssertionError(f"{label}: accepted an empty observation")
    if required:
        drop = [p for p in required]
        for phase in drop:
            kept = "\n".join(l for l in result.inert.splitlines() if f"phase={phase} " not in l)
            if inert_ok(kept, required):
                raise AssertionError(f"{label}: accepted a missing {phase} observation")
