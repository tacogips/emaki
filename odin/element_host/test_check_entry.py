"""Regression checks for the element host managed launcher."""
import os
from pathlib import Path
import runpy
import sys
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import checkout_simulation


class ManagedLaunchTest(unittest.TestCase):
    def test_forwards_arguments_and_propagates_cancellation(self):
        script = ROOT / "odin/element_host/check.py"
        args = [str(script), "--diagnose", "--extra", "value with spaces"]
        with patch.dict(os.environ, {"EMAKI_GATE_MANAGED": "0"}), \
                patch.object(sys, "argv", args), \
                patch.object(checkout_simulation, "managed_entry", return_value=-15) as launch:
            with self.assertRaises(SystemExit) as result:
                runpy.run_path(str(script), run_name="__main__")
        self.assertEqual(result.exception.code, -15)
        launch.assert_called_once_with(
            Path.cwd(), [sys.executable, "-B", str(script), *args[1:]], "element-host-"
        )


if __name__ == "__main__":
    unittest.main()
