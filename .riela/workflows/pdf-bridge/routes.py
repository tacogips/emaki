"""Run from the repository root. Mock all workers, including the check command."""
import json
from pathlib import Path
import sys
import subprocess

sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from raven_workflow import scratch_run


name = Path(__file__).resolve().parent.name
cli = ["riela", "workflow"]
args = [name, "--workflow-definition-dir", ".riela/workflows", "--output", "json"]
def run(action, *extra):
    return subprocess.run([*cli, action, *args, *extra], capture_output=True, text=True)

assert json.loads(run("validate").stdout)["valid"]
steps = ["design", "design-revision", "prove", "design-review", "implement", "test", "verify", "review", "accepted"]
inspection = json.loads(run("inspect").stdout)
assert set(inspection["stepIds"]) == set(steps)
from riela_codex import ROLES, check_models
# The same role table drives generation, launch checks and this bundle.
check_models(Path(__file__).resolve().parent)
for node, (model, backend) in ROLES.items():
    path = Path(__file__).parent / "nodes" / f"node-{node}.json"
    if not path.exists():
        continue
    spec = json.loads(path.read_text())
    assert spec["executionBackend"] == backend
    assert spec["model"] == model and spec["effort"] == "medium"
yes = {"when":{"approved":True}, "payload":{"passed":True,"accepted":True}}
no = {"when":{"approved":False}, "payload":{"passed":False}}
good = dict.fromkeys(inspection["stepIds"],yes)
retry = dict(good, **{s:[no,yes,yes] for s in ("prove","design-review","verify","review")})
revise = ["design-revision", "prove", "design-review"]
expected = steps[:3] + revise + revise + steps[4:7] + steps[4:8] + steps[4:]
with scratch_run() as tmp:
    path = Path(tmp)/"scenario.json"
    for scenario, order in [(good,steps), (retry,expected), (dict(good,review=[no]*20),None)]:
        path.write_text(json.dumps(scenario))
        p = run("run", "--mock-scenario", str(path))
        result = json.loads(p.stdout)
        if order is None:
            assert result["status"] == "failed" and p.returncode != 0
            assert result["failureKind"] == "maxStepsExceeded"
            diag = result["stepBudgetDiagnostic"]
            counts = diag["perStepExecutionCounts"]
            assert counts.get("accepted", 0) == 0 and counts["review"] > 1
            assert diag["executionCount"] == inspection["defaultMaxSteps"]
            print(name, "blocked after repeated rejection", counts, flush=True)
        else:
            history = [e["stepId"] for e in result["session"]["executions"]]
            print(name, result["status"], history, flush=True)
            assert p.returncode == 0 and result["status"] == "completed" and history == order
            assert result["rootOutput"]["accepted"] is True
