"""Require production startup unwind paths including partial PDF registration in separate processes."""
from pathlib import Path
import re
import sys

import workspace_silent as silent

# preinit uses the recording backend and never creates a native window.
TIMEOUTS = {"preinit": 30, "partial": 60, "reader": 60}
PHASES = {"preinit": (), "partial": ("Init", "Close"), "reader": ("Init", "Close")}


def check(output):
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    exe = output / "startup"
    silent.build(["odin", "build", "odin/workspace_host/startup_fixture",
                  "-collection:emaki=odin", "-define:WORKSPACE_STARTUP_FIXTURE=true",
                  "-vet", "-out:" + str(exe)], 120)
    for name in ("preinit", "partial", "reader"):
        argv = [str(exe), name]
        print(argv, flush=True)
        result = silent.run_direct(argv, TIMEOUTS[name])
        log = result.stdout + result.stderr
        (output / (name + ".log")).write_bytes(log)
        (output / (name + ".inert")).write_text(result.inert)
        print(log.decode(errors="replace"), "exit", result.returncode, flush=True)
        silent.require_inert(result, PHASES[name], name)
        result.check_returncode()
        if result.stdout != f"WORKSPACE_STARTUP_OK {name}\n".encode():
            raise ValueError(f"missing or ambiguous {name} evidence")
        if name != "preinit" and not re.search(
                rb"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+ startup\[\d+:\d+\] Metal API Validation Enabled$",
                result.stderr, re.M):
            raise ValueError("partial attach requires native Metal validation")
        if re.search(rb"failed assertion|command buffer error|metal validation error|GPU (fault|hang|timeout|error)",
                     result.stderr, re.I):
            raise ValueError("unexpected startup failure")
    print("WORKSPACE_STARTUP_CHECKED")


if __name__ == "__main__":
    check(sys.argv[1])
