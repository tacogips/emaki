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
steps = ["design", "prove", "design-review", "implement", "test", "verify", "review", "accepted"]
inspection = json.loads(run("inspect").stdout)
assert set(inspection["stepIds"]) == set(steps) | {"design-revision"}
for node, model in {
    "design": "gpt-6.3-astra", "design-revision": "gpt-6.2-sol",
    "design-review": "gpt-6.2-sol", "implement": "gpt-6.1-terra",
    "test": "gpt-6.1-terra", "review": "gpt-6.2-sol",
}.items():
    spec = json.loads((Path(__file__).parent / "nodes" / f"node-{node}.json").read_text())
    assert spec["executionBackend"] == "codex-agent"
    assert spec["model"] == model and spec["effort"] == "medium"
yes = {"when":{"approved":True}, "payload":{"passed":True,"accepted":True}}
no = {"when":{"approved":False}, "payload":{"passed":False}}
good = dict.fromkeys(inspection["stepIds"],yes)
retry = dict(good, **{s:[no,yes,yes] for s in ("prove","design-review","verify","review")})
revise = ["design-revision", "prove", "design-review"]
expected = steps[:2] + revise + revise + steps[3:6] + steps[3:7] + steps[3:]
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
