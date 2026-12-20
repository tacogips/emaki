"""Require production startup unwind paths including partial PDF registration in separate processes."""
import os
from pathlib import Path
import re
import subprocess
import sys

from macos_activation import foreground


def check(output):
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    exe = output / "startup"
    command = ["odin", "build", "odin/workspace_host/startup_fixture",
               "-collection:emaki=odin", "-define:WORKSPACE_STARTUP_FIXTURE=true",
               "-vet", "-out:" + str(exe)]
    print(command, flush=True)
    subprocess.run(command, check=True, timeout=120)
    launcher = foreground.build(output)
    for name in ("preinit", "partial", "reader"):
        argv = [str(exe), name]
        print(argv, flush=True)
        if name != "preinit":
            result = foreground.run(launcher, argv, timeout=60, cwd=Path.cwd(),
                                    env=dict(os.environ, MTL_DEBUG_LAYER="1"))
        else:
            result = subprocess.run(argv, capture_output=True, timeout=30)
        log = result.stdout + result.stderr
        (output / (name + ".log")).write_bytes(log)
        print(log.decode(errors="replace"), "exit", result.returncode, flush=True)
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
