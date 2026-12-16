"""Exercise each startup refusal in a separate native application lifetime."""
import os
from pathlib import Path
import subprocess
import sys

stages = {
    "renderer": "could not create the text painter",
    "projection": "could not create the input projection",
    "attach": "could not attach the text client",
    "responder": "text client refused first responder",
    "block": "timer block allocation failed",
    "timer": "timer allocation failed",
}
out = Path(sys.argv[1]).resolve()
binary = out / "startup"
subprocess.run(["odin", "build", "odin/terminal/app", "-vet", "-debug",
                "-define:TERMINAL_STARTUP_TEST=true", "-out:" + str(binary)], check=True)
for stage, reason in stages.items():
    result = subprocess.run([str(binary), "--smoke"], capture_output=True, text=True, timeout=45,
                            env=dict(os.environ, MTL_DEBUG_LAYER="1", EMAKI_FAIL_STARTUP=stage))
    (out / (stage + ".log")).write_text(result.stdout + result.stderr + f"exit {result.returncode}\n")
    if (result.returncode != 1 or result.stdout.splitlines() != ["startup rollback verified"]
            or len(result.stderr.splitlines()) != 2
            or not result.stderr.splitlines()[0].endswith("Metal API Validation Enabled")
            or result.stderr.splitlines()[1] != "terminal: " + reason):
        raise SystemExit(f"{stage} unexpected exit {result.returncode}\n{result.stdout}{result.stderr}")
    print(stage, "rollback verified", flush=True)
