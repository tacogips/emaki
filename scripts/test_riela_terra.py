import json
from pathlib import Path
import tempfile
import unittest

import riela_terra as rt


class Fallback(unittest.TestCase):
    def test_only_sonnet_quota(self):
        start = dict(type="step_started", stepId="implement", executionId="impl1",
                     sessionId="page-images-session-7", workflowId="page-images")
        end = dict(status="failed", exitCode=1, type="resume_result")
        quota = dict(executionId="impl1", backendEventType="stop",
                     backendEventMetadata={"kind": "usage_limit"})
        def check(*events):
            return rt.quota_failure(events, "page-images")
        expected = ("page-images-session-7", "implement")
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

    def test_terra_overlay_keeps_review_and_original(self):
        source = Path(".riela/workflows/page-images")
        with tempfile.TemporaryDirectory(dir=".raven") as tmp:
            clone = Path(tmp)/source.name
            self.assertTrue(rt.prepare(source, clone, "implement"))
            for path in source.rglob("*"):
                if not path.is_file():
                    continue
                new = clone/path.relative_to(source)
                if path.name in ("node-implement.json", "node-test.json"):
                    self.assertTrue(rt.sonnet(json.loads(path.read_text())))
                    self.assertEqual(json.loads(new.read_text())["model"], rt.TERRA)
                else:
                    self.assertEqual(path.read_bytes(), new.read_bytes())


if __name__ == "__main__":
    unittest.main()
