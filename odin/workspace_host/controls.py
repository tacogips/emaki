"""Run isolated negative controls against the production decision protocol."""
from pathlib import Path
import re
import sys
import os
import subprocess
import tempfile

NAMES = """captureRepliesTest syntheticEndpointsTest releaseAfterDetachTest releaseAfterLastFrameTest lastFrameBeforeDetachTest busyMiddleUpTest distinctRawOtherUpTest foreignUpWithPrimaryLossTest upBeforeForeignLossTest lossBeforeUpTest blurBeforeDrainTest replacementBeforeDrainTest resizeBeforeDrainTest focusOnlyThenFreshPressTest controllerPhaseUpTest controllerPhaseLossOnlyTest controllerPhaseLossThenUpTest paneRemovalBeforeDrainTest shutdownBeforeDrainTest intervalExhaustionTest ticketExhaustionTest lifecycleDuringTerminalDispatchTest sameButtonRecoveryTest busyRevocationDuringUpTest revokedProvisionalDownTest pendingUpInputGateTest pendingLossCancelInputGateTest confirmedResizeSettlementTest withheldDownReplyTest wrongDownReplyTest revokedMissingDownReplyTest confirmedBusyBlurTest confirmedBusyCloseTest confirmedOffscreenSettlementTest confirmedBlurThenResizeTest permissionBeforeCancelTest permissionBeforeExpiryTest expiryBeforeLastRetirementTest permissionBeforeDownReplyTest lastRetirementDuringDownCleanupTest revokedDownReentryTest confirmedDownReentryTest missingCancelAfterDownReturnTest""".split()

def check_export(text):
    names = re.findall(r"^\s*ok (\w+Test) passed 1 test\(s\)$", text, re.M)
    if sorted(names) != sorted(NAMES) or len(re.findall(r"^  43 passing \([^\n]+\)$", text, re.M)) != 1:
        raise RuntimeError("workspace test export did not report the exact 43 scenarios")


def named_replay(output):
    out = Path(tempfile.mkdtemp(prefix="named-replay.", dir=output)).resolve()
    log_path = out / "commands.log"
    expected = {name + ".itf.json" for name in NAMES}
    assert len(expected) == 43
    def run(command, env=None):
        with log_path.open("a") as log:
            log.write(f"command: {command!r}\n")
            log.flush()
            result = subprocess.run(command, capture_output=True, text=True, env=env)
            log.write(result.stdout)
            log.write(result.stderr)
            log.write(f"exit: {result.returncode}\n")
        print(f"{log_path}: exit {result.returncode}", flush=True)
        if result.returncode:
            raise RuntimeError(f"command failed; see {log_path}")
        return result.stdout
    exported = run(["mise", "exec", "--", "quint", "test", "odin/workspace_host/workspace.qnt", "--backend", "rust", "--seed=12345", "--match", "Test$", "--out-itf", str(out / "{test}.itf.json")])
    check_export(exported)
    files = list(out.glob("*.itf.json"))
    if {p.name for p in files} != expected or any(p.is_symlink() or not p.is_file() or not p.stat().st_size for p in files):
        raise RuntimeError(f"named replay manifest mismatch; see {out}")
    env = os.environ.copy()
    env["RAVEN_RUNNER"] = "odin/workspace_host/replay"
    replayed = run(["mise", "exec", "--", ".raven/raven", "quint", "replay", *map(str, sorted(files))], env)
    if replayed.splitlines().count("Replayed 43 traces") != 1:
        raise RuntimeError(f"missing replay summary; see {log_path}")

    run(["mise", "exec", "--", "odin", "build", "odin/workspace_host/replay", "-vet", "-out:" + str(out / "replay")])
    run(["python", "-B", "tests/workspace_replay.py", str(out)])


from decision_controls import check


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("usage: controls.py OUTPUT_DIRECTORY")
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tests"))
    import workspace_startup
    workspace_startup.check(output / "startup")
    import workspace_input
    workspace_input.check(output / "input")
    import workspace_teardown
    import workspace_drain
    workspace_teardown.check(output / "teardown")
    workspace_drain.check(output / "drain")
    named_replay(output)
    check(output)
    print("WORKSPACE_HOST_CONTROLS_OK")
