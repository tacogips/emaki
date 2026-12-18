"""Ensure file-only Muse instructions also have a backend restriction."""
import json
from pathlib import Path
import unittest

WORKFLOWS = Path(__file__).resolve().parents[1] / ".riela/workflows"


def checked(node, prompt):
    if node.get("executionBackend") != "muse-agent":
        return False
    if "do not invoke the shell" not in " ".join(prompt.lower().split()):
        return False
    args = node.get("variables", {}).get("museAdditionalArgs")
    if not isinstance(args, list) or "--disable-shell" not in args:
        raise ValueError("file-only Muse step needs --disable-shell")
    return True


class FileOnly(unittest.TestCase):
    def test_repository(self):
        restricted = set()
        for file in WORKFLOWS.glob("*/workflow.json"):
            for ref in json.loads(file.read_text()).get("nodes", []):
                node = json.loads((file.parent / ref["nodeFile"]).read_text()) if "nodeFile" in ref else ref
                if node.get("executionBackend") != "muse-agent":
                    continue
                template = node.get("promptTemplateFile")
                prompt = (file.parent / template).read_text() if template else node.get("promptTemplate", "")
                with self.subTest(workflow=file.parent.name, step=ref["id"]):
                    if checked(node, prompt):
                        restricted.add((file.parent.name, ref["id"]))
        for name in ("implement", "test"):
            self.assertIn(("video-host", name), restricted)

    def test_missing_or_malformed_flag(self):
        for args in (None, [], "--disable-shell", ["--disable-shell=no"]):
            node = dict(executionBackend="muse-agent", variables=dict(museAdditionalArgs=args))
            with self.subTest(args=args), self.assertRaises(ValueError):
                checked(node, "Do not invoke\nthe shell.")


if __name__ == "__main__":
    unittest.main()
