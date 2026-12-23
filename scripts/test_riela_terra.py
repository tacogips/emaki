import json
import os
import shutil
from unittest import mock
from pathlib import Path
import tempfile
import unittest

import riela_terra as rt
from odin_paths import build_dir


def private_run():
    return tempfile.TemporaryDirectory(prefix="run.", dir=build_dir(Path(__file__).resolve().parents[1]))


def legacy_workflow(source, dest):
    shutil.copytree(source, dest)
    for step in ("implement", "test"):
        path = Path(dest) / "nodes" / f"node-{step}.json"
        node = json.loads(path.read_text())
        node.update(executionBackend="claude-code-agent", model="sonnet")
        path.write_text(json.dumps(node))


class Fallback(unittest.TestCase):
    def test_direct_launch_uses_assigned_profile(self):
        for path in Path(".riela/workflows").glob("*/nodes/node-*.json"):
            node = json.loads(path.read_text())
            if node.get("id") in ("implement", "test") and node.get("model"):
                if path.parents[1].name == "pdf-bridge":
                    # Current migration roles: Sonnet implements and tests.
                    self.assertEqual((node["executionBackend"], node["model"], node.get("effort")),
                                     ("claude-code-agent", "claude-sonnet-5-6", "medium"))
                    continue
                if path.parents[1].name == "reader-interrupt":
                    self.assertEqual((node["executionBackend"], node["model"], node.get("effort")),
                                     ("codex-agent", "gpt-6.1-terra", "medium"))
                    continue
                self.assertEqual(node.get("effort"), "high", str(path))
                self.assertEqual((node["executionBackend"], node["model"]),
                                 ("muse-agent", rt.IMPLEMENTER), str(path))


    def test_refactor_only_changes_implementation(self):
        src = Path(".riela/workflows/page-images")
        with private_run() as tmp:
            root = Path(tmp)
            with mock.patch("sys.argv", ["riela_terra.py", "page-images", "--refactor",
                                         "--log", str(root / "run.jsonl")]), \
                 mock.patch.object(rt, "run", return_value=0) as launch, \
                 mock.patch.object(rt.tempfile, "mkdtemp", return_value=tmp):
                self.assertEqual(rt.main(), 0)
            dst = launch.call_args.args[1] / src.name
            impl = Path("nodes/node-implement.json")
            node = json.loads((dst / impl).read_text())
            self.assertEqual((node["executionBackend"], node["model"], node["effort"]),
                             ("codex-agent", "gpt-6.1-terra", "medium"))
            prompt = Path(node["promptTemplateFile"])
            self.assertIn("Preserve observable behavior", (dst / prompt).read_text())
            for path in src.rglob("*"):
                rel = path.relative_to(src)
                if path.is_file() and rel not in (prompt, impl):
                    self.assertEqual(path.read_bytes(), (dst / rel).read_bytes(), rel)
            node.update(executionBackend="antigravity-agent", model="gemini-4-neon")
            (dst / impl).write_text(json.dumps(node))
            with self.assertRaisesRegex(SystemExit, "only overrides"):
                rt.prepare_refactor(dst, root / "refused")

    def test_retry_renews_session_bound_proofs_before_editing(self):
        with private_run() as tmp:
            workflow = Path(tmp)
            def steps(*names):
                (workflow / "workflow.json").write_text(json.dumps(
                    {"steps": [{"id": name} for name in names]}))

            for gate, recheck in (("proof-gate", "proof-recheck"), ("verify-design", "verify-proof")):
                steps("design-review", gate, "implement", "test", recheck)
                for failed in ("implement", "test"):
                    self.assertEqual(rt.retry_entry(workflow, failed), "design-review")
                steps(gate, "implement", recheck)
                with self.assertRaisesRegex(SystemExit, "design-review"):
                    rt.retry_entry(workflow, "implement")

    def test_ember_on_first_attempt_without_retry(self):
        source = Path(".riela/workflows/page-images")
        with private_run() as root:
            with mock.patch("sys.argv", ["riela_terra.py", "page-images", "--log", root + "/run.jsonl"]), \
                 mock.patch.object(rt, "run", return_value=1) as launch, \
                 mock.patch.object(rt.tempfile, "mkdtemp", return_value=root):
                self.assertEqual(rt.main(), 1)
            launch.assert_called_once()
            overlay = Path(launch.call_args.args[1]) / "page-images"
            for node in (source / "nodes").glob("*.json"):
                target = overlay / "nodes" / node.name
                if node.name in ("node-implement.json", "node-test.json"):
                    data = json.loads(target.read_text())
                    self.assertEqual(data.get("effort"), "high")
                    self.assertEqual((data["executionBackend"], data["model"]), ("muse-agent", rt.IMPLEMENTER))
                else:
                    self.assertEqual(target.read_bytes(), node.read_bytes())

    def test_launch_refuses_a_route_back_to_initial_design(self):
        with private_run() as tmp:
            workflow = Path(tmp) / "flow"
            workflow.mkdir()
            log = Path(tmp) / "run.jsonl"

            def graph(target):
                (workflow / "workflow.json").write_text(json.dumps(
                    {"steps": [{"id": "design-review", "transitions": [{"toStepId": target}]}]}))

            with mock.patch.object(rt.subprocess, "run") as launch:
                graph("design")
                with self.assertRaisesRegex(SystemExit, "design-revision"):
                    rt.run("flow", Path(tmp), log)
                launch.assert_not_called()
                self.assertFalse(log.exists())
                graph("design-revision")
                rt.run("flow", Path(tmp), log)
                launch.assert_called_once()

    def test_watch_underscored_workflow(self):
        with private_run() as tmp:
            log = Path(tmp) / "run.jsonl"
            log.write_text(json.dumps({"status": "completed"}) + "\n")
            args = ["riela_terra", "quad_store", "--watch", "42", "--log", str(log)]
            with mock.patch("sys.argv", args), mock.patch.object(rt.os, "kill", side_effect=ProcessLookupError):
                self.assertEqual(rt.main(), 0)

    def test_only_sonnet_quota(self):
        start = dict(type="step_started", stepId="implement", executionId="impl1",
                     sessionId="page-images-session-7", workflowId="page-images")
        end = dict(status="failed", exitCode=1, type="resume_result")
        quota = dict(executionId="impl1", backendEventType="stop",
                     backendEventMetadata={"kind": "usage_limit"})
        def check(*events):
            return rt.quota_failure(events, "page-images")
        expected = ("page-images-session-7", "implement")
        progress = dict(quota, backendEventType="agent_message_chunk", backendEventContent="Editing.")
        limit = dict(progress, backendEventContent="You've hit your weekly limit · resets Monday")
        failed = dict(end, type="session_completed")
        diagnostic = dict(type="session_failure", exitCode=1, error="claude-code exited with status 1")
        self.assertEqual(check(start, progress, limit, failed, diagnostic), expected)
        self.assertIsNone(check(start, progress, failed, diagnostic))
        self.assertIsNone(check(start, progress, limit, diagnostic))
        self.assertIsNone(check(start, progress, limit, dict(failed, status="completed"), diagnostic))
        self.assertEqual(check(start, quota, end), expected)
        self.assertEqual(check(start, dict(end, error="Claude usage limit reached")), expected)
        self.assertEqual(check(start, dict(quota, backendEventType="agent_message_chunk",
                        backendEventContent="You’ve hit your session limit · resets at 5pm"), end), expected)
        for text in ("rate limit exceeded", "429", "invalid key", "timeout", "token limit reached",
                     "test failed", "memory limit exceeded"):
            self.assertIsNone(check(start, dict(end, error=text)))
        for step in ("design", "design-review", "review", "verify"):
            self.assertIsNone(check(dict(start, stepId=step), quota, end))
        self.assertIsNone(check(start, quota))
        self.assertIsNone(check(start, quota, dict(end, status="completed")))
        self.assertIsNone(check(start, quota, dict(type="step_completed"), end))
        self.assertIsNone(check(start, quota, dict(start, executionId="impl2"), end))
        self.assertIsNone(check(start, dict(quota, backendEventType="tool_call_update",
                          backendEventContent="usage_limit"), end))
        self.assertIsNone(check(start, quota, dict(end, failureKind="maxStepsExceeded")))

    def test_retry_starts_at_failed_step_once_even_if_ember_also_fails(self):
        source = Path(".riela/workflows/page-images").resolve()
        for step in ("implement", "test"):
            with self.subTest(step=step), private_run() as tmp:
                previous = Path.cwd()
                os.chdir(tmp)
                try:
                    legacy_workflow(source, ".riela/workflows/page-images")
                    def simulate(cmd, stdout, stderr):
                        events = [
                            dict(type="step_started", stepId=step, executionId="x",
                                 sessionId="page-images-session-3"),
                            dict(type="backend_event", executionId="x", backendEventType="stop",
                                 backendEventMetadata={"kind": "usage_limit"}),
                            dict(type="run_result", status="failed", exitCode=1),
                        ]
                        for event in events:
                            print(json.dumps(event), file=stdout)
                        return rt.subprocess.CompletedProcess(cmd, 1)

                    with mock.patch("sys.argv", ["riela_terra.py", "page-images", "--sonnet-first"]), \
                         mock.patch.object(rt.subprocess, "run", side_effect=simulate) as run:
                        self.assertEqual(rt.main(), 1)
                    self.assertEqual(run.call_count, 2)
                    retry = run.call_args.args[0]
                    self.assertEqual(retry[-2:], ["--entry-step", step])
                    overlay = Path(retry[retry.index("--workflow-definition-dir") + 1])
                    node = overlay / "page-images" / "nodes" / f"node-{step}.json"
                    self.assertEqual(json.loads(node.read_text())["model"], rt.IMPLEMENTER)
                    self.assertTrue((overlay / "run.jsonl").is_file())
                finally:
                    os.chdir(previous)

    def test_ember_overlay_keeps_review_and_original(self):
        source = Path(".riela/workflows/page-images")
        with private_run() as tmp:
            legacy_workflow(source, Path(tmp) / "legacy")
            source = Path(tmp) / "legacy"
            clone = Path(tmp) / "terra"
            self.assertTrue(rt.prepare(source, clone, "implement"))
            for path in source.rglob("*"):
                if not path.is_file():
                    continue
                new = clone/path.relative_to(source)
                if path.name in ("node-implement.json", "node-test.json"):
                    self.assertTrue(rt.sonnet(json.loads(path.read_text())))
                    self.assertEqual(json.loads(new.read_text())["model"], rt.IMPLEMENTER)
                else:
                    self.assertEqual(path.read_bytes(), new.read_bytes())


if __name__ == "__main__":
    unittest.main()
