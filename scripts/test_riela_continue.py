import unittest
from riela_continue import restart


def expired(entry):
    items = [
        dict(type="step_completed"),
        dict(type="budget_exceeded", loopBudgetAction="fail", loopBudgetElapsedMs=101,
             loopBudgetMaxWallClockMs=100, loopBudgetDiagnostic="loop budget exceeded: session wall-clock 101ms"),
        dict(type="session_completed", workflowId="flow", exitCode=1, status="failed"),
        dict(failureKind="budgetExceeded", persistedSession=True, target="flow", status="failed"),
    ]
    for item in items:
        item.update(currentStepId=entry, sessionId="flow-session-9")
    return items


class Continuation(unittest.TestCase):
    def test_checkpoint(self):
        for step in ("design", "design-review", "implement", "test", "verify", "review", "accepted"):
            expected = "verify" if step in ("accepted", "review") else step
            self.assertEqual(restart("flow", expired(step)), ("flow-session-9", expected))

    def test_resumed_cli_wall_clock(self):
        items = expired("verify")
        for event in items[:3]:
            event["workflowId"] = "flow"
        items[3] = dict(type="session_failure", exitCode=1, sessionId="flow-session-9",
                        error='loopBudgetExceeded("loop budget exceeded: session wall-clock 101ms")')
        self.assertEqual(restart("flow", items), ("flow-session-9", "verify"))
        for key, value in (("error", "cancelled"), ("exitCode", 0), ("sessionId", "flow-session-8")):
            self.assertIsNone(restart("flow", items[:3] + [{**items[3], key: value}]))
        items[1]["workflowId"] = "other"
        self.assertIsNone(restart("flow", items))

    def test_stop(self):
        for index, change in [
            (0, dict(type="step_failed")), (1, dict(loopBudgetDiagnostic="iteration limit")),
            (1, dict(loopBudgetElapsedMs=50)), (2, dict(status="cancelled")),
            (2, dict(sessionId="flow-session-8")), (2, dict(currentStepId="implement")),
            (3, dict(target="other")), (3, dict(persistedSession=False)),
            (3, dict(failureKind="backendFailure")),
        ]:
            with self.subTest(change=change):
                items = expired("test")
                items[index].update(change)
                self.assertIsNone(restart("flow", items))
        self.assertIsNone(restart("flow", expired("unknown")))
        self.assertIsNone(restart("flow", expired("test")[:-1]))


if __name__ == "__main__":
    unittest.main()
