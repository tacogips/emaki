"""Exercise close during a confirmed drag on both sides of Metal submission."""
import os
from pathlib import Path
import re
import subprocess
import sys

from macos_activation import foreground


def accepted(mode, stdout, stderr):
    line = re.fullmatch(
        rb"WORKSPACE_TEARDOWN_OK (commit|discard) seq=([1-9][0-9]*) "
        rb"submitted=([1-9][0-9]*) finished=([1-9][0-9]*) failed=0 "
        rb"steps=10 cancels=1 retired=1 checks=2 released=5\n", stdout)
    if not line or line[1] != mode.encode():
        return False
    seq, submitted, finished = map(int, line.groups()[1:])
    if submitted != finished or seq != submitted + (mode == "discard"):
        return False
    return bool(re.search(rb"^.*teardown\[\d+:\d+\] Metal API Validation Enabled$", stderr, re.M)
                and not re.search(rb"failed assertion|command buffer error|metal validation error|"
                                  rb"GPU (fault|hang|timeout|error)|teardown order failure|"
                                  rb"strip-window:|bad = true", stderr, re.I))


def check(output):
    output = Path(output).resolve()
    output.mkdir(parents=True, exist_ok=True)
    exe = output / "teardown"
    subprocess.run(["odin", "build", "odin/workspace_host/consumer", "-vet",
                    "-collection:emaki=odin", "-define:WORKSPACE_TEARDOWN_FIXTURE=true",
                    "-out:" + str(exe)], check=True, timeout=180)
    launcher = foreground.build(output)
    for mode in ("commit", "discard"):
        result = foreground.run(launcher, [str(exe), mode], timeout=60, cwd=Path.cwd(),
                                env=dict(os.environ, MTL_DEBUG_LAYER="1"))
        out, err = result.stdout, result.stderr
        (output / (mode + ".log")).write_bytes(out + err)
        print((out + err).decode(errors="replace"), "exit", result.returncode, flush=True)
        result.check_returncode()
        if not accepted(mode, out, err):
            raise ValueError(f"{mode} teardown evidence failed")
        # Corrupt only a successful native observation.
        wrong = b"commit" if mode == "discard" else b"discard"
        negatives = [out + out, out.replace(mode.encode(), wrong),
                     re.sub(rb"seq=\d+", b"seq=999999999999", out)]
        for key in (b"submitted", b"finished", b"steps", b"cancels", b"retired", b"checks", b"released"):
            negatives.append(re.sub(key + rb"=\d+", key + b"=0", out))
        if any(accepted(mode, bad, err) for bad in negatives) or accepted(mode, out, b"") or \
                accepted(mode, out, err + b"strip-window: a GPU frame failed"):
            raise ValueError(f"{mode} accepted inconsistent teardown evidence")
    print("WORKSPACE_TEARDOWN_CHECKED")


if __name__ == "__main__":
    check(sys.argv[1])
