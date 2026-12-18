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

    def test_proof_gate_on_handoff(self):
        for step in ("prove", "design-review"):
            self.assertEqual(restart("flow", expired(step), has_proof_gate=True),
                             ("flow-session-9", "prove"))
        self.assertIsNone(restart("flow", expired("prove")))
        self.assertEqual(restart("flow", expired("review"), has_proof_gate=True),
                         ("flow-session-9", "verify"))
        cancelled = expired("prove")
        cancelled[2]["status"] = "cancelled"
        self.assertIsNone(restart("flow", cancelled, has_proof_gate=True))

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


class LocalTimeout(unittest.TestCase):
    def events(self, step="implement"):
        base = dict(sessionId="flow-session-10", workflowId="flow",
                    currentStepId=step, nodeExecutions=1)
        return [
            dict(base, type="backend_event", backendEventChannel="lifecycle", backendEventType="stop",
                 stepId=step, nodeId=step, status="running", executionId=step + "-attempt-1-exec-2"),
            dict(base, type="session_completed", exitCode=1, status="failed"),
            dict(sessionId=base["sessionId"], target="flow", failureKind="nodeTimeout",
                 persistedSession=True, status="failed", exitCode=1,
                 error='AdapterExecutionError(code: RielaCore.AdapterExecutionErrorCode.timeout, '
                       'message: "local agent process exceeded deadline and was terminated", isRetryable: nil)'),
        ]

    def test_retries_same_worker_once(self):
        for step in ("implement", "test"):
            events = self.events(step)
            self.assertEqual(restart("flow", events), ("flow-session-10", step))
            self.assertIsNone(restart("flow", events, step))
            self.assertEqual(restart("flow", events, "other"), ("flow-session-10", step))

    def test_no_retry_on_partial_or_unrelated_failure(self):
        for step in ("review", "accepted", "verify", "design", "design-review"):
            self.assertIsNone(restart("flow", self.events(step)))
        for index, key, value in [
            (0, "backendEventType", "start"), (0, "stepId", "test"),
            (0, "sessionId", "flow-session-9"), (1, "status", "cancelled"),
            (1, "exitCode", 0), (1, "nodeExecutions", None), (2, "target", "other"), (2, "persistedSession", False),
            (2, "failureKind", "backendFailure"), (2, "error", "idle timeout"),
        ]:
            events = self.events()
            events[index][key] = value
            self.assertIsNone(restart("flow", events))


if __name__ == "__main__":
    unittest.main()
