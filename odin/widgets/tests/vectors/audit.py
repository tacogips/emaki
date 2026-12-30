"""Check the oracle against the newly built, audited Verified module."""
from pathlib import Path
import os
import subprocess

lean = Path(subprocess.check_output(["mise", "where", "github:leanprover/lean4"],
                                    text=True).strip()) / "bin/lean"
oracle = "odin/widgets/proofs/Oracle.lean"
subprocess.run([lean, "-DwarningAsError=true", oracle], check=True, timeout=1800)
subprocess.run(["bin/raven", "lean", "audit-file", "defs", oracle],
               env=dict(os.environ, RAVEN_TOOL_LEAN=str(lean)), check=True, timeout=1800)
