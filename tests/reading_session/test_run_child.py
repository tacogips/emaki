"""Direct bounded child execution: no launcher, closed stdin, real status."""
import os
import signal
import sys
import time
import unittest

import check


def run(code, timeout=20):
    return check.run_child([sys.executable, "-B", "-c", code], cwd=check.ROOT, env=dict(os.environ), timeout=timeout)


class RunChild(unittest.TestCase):
    def test_stdin_is_closed(self):
        c = run("import sys; print(repr(sys.stdin.read()))")
        self.assertEqual((c.code, c.out.strip()), (0, "''"))

    def test_real_exit_status_and_merged_diagnostics(self):
        c = run("import sys; print('out'); print('err', file=sys.stderr); sys.exit(7)")
        self.assertEqual(c.code, 7)
        self.assertFalse(c.timed_out or c.signaled)
        self.assertIn("out", c.out)
        self.assertIn("err", c.out)
        self.assertEqual(c.status, "exit 7")

    def test_signal_is_reported_not_hidden(self):
        c = run("import os, signal; os.kill(os.getpid(), signal.SIGTERM)")
        self.assertEqual(c.signaled, "SIGTERM")
        self.assertEqual(c.code, 128 + signal.SIGTERM)
        self.assertEqual(c.code, 143)
        self.assertIn("SIGTERM", c.status)

    def test_timeout_kills_and_reaps_the_whole_group(self):
        code = (
            "import subprocess, sys, time\n"
            "p = subprocess.Popen(['sleep', '60'])\n"
            "print(p.pid, flush=True)\n"
            "time.sleep(60)\n"
        )
        started = time.monotonic()
        c = run(code, timeout=2)
        elapsed = time.monotonic() - started
        self.assertGreaterEqual(elapsed, 1.5)
        self.assertLess(elapsed, 30)  # far below the 60 s sleeper lifetime
        self.assertTrue(c.timed_out)
        self.assertEqual(c.code, 124)
        grandchild = int(c.out.split()[0])
        deadline = time.time() + 5
        while time.time() < deadline:
            try:
                os.kill(grandchild, 0)
            except ProcessLookupError:
                return
            time.sleep(0.1)
        self.fail("grandchild survived the group kill")

    def test_unstartable_child_fails_closed(self):
        c = check.run_child(["/nonexistent-reader-binary"], cwd=check.ROOT, env=dict(os.environ), timeout=5)
        self.assertEqual(c.code, 127)
        self.assertIn("spawn failed", c.out)


if __name__ == "__main__":
    unittest.main()
