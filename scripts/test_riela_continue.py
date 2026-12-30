import json
import os
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

from raven_workflow import scratch_run
from riela_continue import follow, restart, muse_quota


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
        for step in ("design", "design-revision", "design-review", "implement", "test", "verify",
                     "review", "accepted"):
            expected = "verify" if step in ("accepted", "review") else step
            self.assertEqual(restart("flow", expired(step)), ("flow-session-9", expected))

    def test_proof_gate_on_handoff(self):
        for step in ("prove", "design-review"):
            self.assertEqual(restart("flow", expired(step), has_proof_gate=True),
                             ("flow-session-9", "prove"))
        self.assertIsNone(restart("flow", expired("prove")))
        # An interrupted revision resumes itself and then reaches the proof command.
        self.assertEqual(restart("flow", expired("design-revision"), has_proof_gate=True),
                         ("flow-session-9", "design-revision"))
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


class Follow(unittest.TestCase):
    def test_disconnected_progress_pipe_does_not_strand_a_claim(self):
        with scratch_run() as directory:
            original = Path.cwd()
            os.chdir(directory)
            try:
                workflow = Path(".riela/workflows/flow")
                workflow.mkdir(parents=True)
                (workflow / "workflow.json").write_text(json.dumps({
                    "workflowId": "flow", "loop": {"kind": "design-implement-review"},
                    "steps": [{"id": "verify"}, {"id": "review"}],
                }))
                output = Path(directory).resolve() / "output"
                output.mkdir()
                log = output / "previous.jsonl"
                log.write_text("".join(json.dumps(e) + "\n" for e in expired("review")))
                info = ["riela workflow run flow", f"n{Path.cwd()}\nn{log}\n", "riela workflow run flow"]

                def launch(cmd, stdout, stderr):
                    self.assertEqual(cmd[:6], ["riela", "workflow", "run", "flow", "--entry-step", "verify"])
                    stdout.write('{"status":"completed"}\n')
                    return subprocess.CompletedProcess(cmd, 0)

                with patch("riela_continue.raven_home.output_dir", return_value=output) as locate, \
                     patch("riela_continue.subprocess.check_output", side_effect=info), \
                     patch("riela_continue.os.kill", side_effect=ProcessLookupError), \
                     patch("riela_continue.subprocess.run", side_effect=launch) as run, \
                     patch("builtins.print", side_effect=[None, BrokenPipeError()]):
                    with self.assertRaises(SystemExit) as end:
                        follow("flow", 333)
                self.assertEqual(end.exception.code, 0)
                run.assert_called_once()
                locate.assert_called_with(Path(directory).resolve())
                state = output / "continue-flow"
                self.assertEqual(json.loads((state / "flow-session-9/run.jsonl").read_text())["status"], "completed")
                self.assertIn("continuing flow-session-9 verify", (state / "monitor.log").read_text())
            finally:
                os.chdir(original)


    def test_interrupted_design_resumes_in_revision_when_declared(self):
        # These graphs have no nodes, so they do not satisfy the current role policy.
        for steps, expected in ((("design", "design-revision"), "design-revision"), (("design",), "design")):
            with self.subTest(steps=steps), scratch_run() as directory:
                original = Path.cwd()
                os.chdir(directory)
                try:
                    workflow = Path(".riela/workflows/flow")
                    workflow.mkdir(parents=True)
                    (workflow / "workflow.json").write_text(json.dumps({
                        "workflowId": "flow", "loop": {"kind": "design-implement-review"},
                        "steps": [{"id": step} for step in steps],
                    }))
                    output = Path(directory).resolve() / "output"
                    output.mkdir()
                    log = output / "previous.jsonl"
                    log.write_text("".join(json.dumps(e) + "\n" for e in expired("design")))
                    info = ["riela workflow run flow", f"n{Path.cwd()}\nn{log}\n", "riela workflow run flow"]

                    def launch(cmd, stdout, stderr):
                        self.assertEqual(cmd[cmd.index("--entry-step") + 1], expected)
                        return subprocess.CompletedProcess(cmd, 0)

                    with patch("riela_continue.raven_home.output_dir", return_value=output) as locate, \
                         patch("riela_continue.subprocess.check_output", side_effect=info), \
                         patch("riela_continue.os.kill", side_effect=ProcessLookupError), \
                         patch("riela_continue.subprocess.run", side_effect=launch) as run:
                        with self.assertRaises(SystemExit):
                            follow("flow", 333)
                    run.assert_called_once()
                    locate.assert_called_with(Path(directory).resolve())
                finally:
                    os.chdir(original)

    def test_foreign_live_workflow_is_rejected(self):
        with patch("riela_continue.subprocess.check_output",
                   return_value="riela workflow run flow --workflow-definition-dir /"):
            with self.assertRaisesRegex(ValueError, "foreign workflow"):
                follow("flow", 222)
        for pid in (None, 0, 1, True):
            with self.assertRaises(ValueError):
                follow("flow", pid)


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

    def test_quota_switch_only_on_exhaustion(self):
        self.check_switch(live=False)

    def test_live_quota_switch_with_custom_log(self):
        self.check_switch(live=True)

    def check_switch(self, live):
        with scratch_run() as tmp:
            root = Path(tmp).resolve()
            source = root / ".riela/workflows/flow"
            nodes = source / "nodes"
            nodes.mkdir(parents=True)
            graph = dict(workflowId="flow", loop=dict(kind="design-implement-review"), steps=[])
            (source / "workflow.json").write_text(json.dumps(graph))
            muse = dict(executionBackend="muse-agent", model="muse-ember-1.1",
                        variables=dict(museAdditionalArgs=["--disable-shell"], keep=True))
            neon = dict(executionBackend="antigravity-agent", model="gemini-4-neon")
            for name in ("implement", "review", "test"):
                (nodes / f"node-{name}.json").write_text(json.dumps(muse if name == "test" else neon))
            error = ('AdapterExecutionError(code: RielaCore.AdapterExecutionErrorCode.providerError, '
                     'message: "muse exited with status 1: API error 429: Subscription quota exhausted. '
                     '(rate_limit_error)")')
            def failure(step):
                events = self.events(step)
                events[-1].update(failureKind="adapterFailure", error=error,
                                  sessionStore=str(root / ".riela/sessions"))
                return events
            for step in ("implement", "review", "design", "verify"):
                self.assertIsNone(muse_quota("flow", failure(step), source))
            for field, val in (("error", error.replace("429", "503")), ("failureKind", "timeout"),
                               ("error", "rate_limit_error"), ("sessionId", "flow-session-1")):
                events = failure("test")
                events[-1][field] = val
                self.assertIsNone(muse_quota("flow", events, source))
            (root / ".riela/sessions").mkdir()
            output = root / "output"
            log = output / "foo/run.jsonl"
            log.parent.mkdir(parents=True)
            log.write_text("".join(json.dumps(item) + "\n" for item in failure("test")))
            def launch(cmd, **kwargs):
                self.assertEqual(cmd[4:6], ["--entry-step", "test"])
                new = Path(cmd[cmd.index("--workflow-definition-dir")+1]) / "flow/nodes"
                for step in ("review", "implement"):
                    self.assertEqual(json.loads((new / f"node-{step}.json").read_text()), neon)
                updated = json.loads((new / "node-test.json").read_text())
                self.assertEqual(updated, dict(executionBackend="codex-agent", model="gpt-6.1-terra",
                                               effort="medium", variables={"keep": True}))
                return subprocess.CompletedProcess(cmd, 0)
            prev = Path.cwd()
            try:
                os.chdir(root)
                current = dict(workflowName="flow", sessionId="flow-session-10", status="failed",
                               currentStepId="test", sessionStore=str(root / ".riela/sessions"))
                with patch("riela_continue.raven_home.output_dir", return_value=output) as locate, \
                     patch("riela_continue.subprocess.run", side_effect=launch) as run, \
                     patch("riela_continue.subprocess.check_output") as latest:
                    with self.assertRaises(ValueError):
                        follow("flow", 2, terminal=log)
                    for change in (dict(status="running"), dict(sessionId="flow-session-11"),
                                   dict(currentStepId="implement"), dict(sessionStore="elsewhere")):
                        latest.return_value = json.dumps(dict(current, **change))
                        with self.assertRaises(ValueError):
                            follow("flow", None, terminal=log)
                    latest.return_value = json.dumps(current)
                    def replace(*args, **kwargs):
                        content = log.read_bytes()
                        log.unlink()
                        log.write_bytes(content)
                        return json.dumps(current)
                    latest.side_effect = replace
                    with self.assertRaisesRegex(ValueError, "changed evidence"):
                        follow("flow", None, terminal=log)
                    latest.side_effect = None
                    (nodes / "node-test.json").write_text(json.dumps(dict(muse, variables=None)))
                    with self.assertRaisesRegex(ValueError, "variables"):
                        follow("flow", None, terminal=log)
                    (nodes / "node-test.json").write_text(json.dumps(muse))
                    run.assert_not_called()
                    with self.assertRaises(SystemExit) as result:
                        if live:
                            previous = log.with_name("previous.jsonl")
                            previous.write_bytes(log.read_bytes())
                            with self.assertRaisesRegex(ValueError, "checkout-local"):
                                follow("flow", None, terminal=previous)
                            custom = output / "long path with spaces/definitions"
                            import shutil
                            shutil.copytree(source, custom / "flow")
                            cmd = f"riela workflow run flow --workflow-definition-dir {custom} -o jsonl"
                            latest.reset_mock()
                            latest.side_effect = [cmd, f"n{root}\nn{previous}\n", cmd, json.dumps(current)]
                            try:
                                with patch("riela_continue.os.kill", side_effect=ProcessLookupError):
                                    follow("flow", 333)
                            finally:
                                latest.side_effect = None
                                for i in (0, 2):
                                    self.assertEqual(latest.call_args_list[i].args[0][:2], ["ps", "-ww"])
                        else:
                            follow("flow", None, terminal=log)
                    self.assertEqual(result.exception.code, 0)
                    with self.assertRaises(FileExistsError):
                        follow("flow", None, terminal=log)
                    run.assert_called_once()
                    self.assertTrue(locate.call_args_list)
                    self.assertTrue(all(call.args == (root,) for call in locate.call_args_list))
                self.assertEqual(json.loads((nodes / "node-test.json").read_text()), muse)
            finally:
                os.chdir(prev)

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
