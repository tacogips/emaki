"""Launch the actual test as a supervised child and hand it AppKit activation once."""

from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time


def build(directory, *, compile_odin=None):
    app = Path(directory).resolve() / "Focus.app"
    exe = app / "Contents/MacOS/Focus"
    exe.parent.mkdir(parents=True)
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleName=exe.name, CFBundleExecutable=exe.name,
        CFBundleIdentifier="org.emaki.VerificationLauncher", CFBundleVersion="1",
        CFBundlePackageType="APPL",
    )))
    cmd = ["odin", "build", str(Path(__file__).resolve().parent), "-vet", f"-out:{exe}"]
    if compile_odin is None:
        subprocess.run(cmd, check=True, timeout=120)
    else:
        compile_odin(cmd)
    return app


@contextmanager
def exclusive(argv, timeout):
    """Serialize foreground children across checkouts within the caller's budget."""
    deadline = time.monotonic() + timeout
    # Use the shared build directory inode. No global scratch or stale lock file.
    root = Path(os.environ.get("ODIN_BUILD_ROOT") or Path.home() / ".builds" / "odin")
    root = root.expanduser().resolve()
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(argv, timeout)
                time.sleep(min(0.05, remaining))
        if time.monotonic() >= deadline:
            raise subprocess.TimeoutExpired(argv, timeout)
        yield deadline
    finally:
        os.close(fd)


def run(app, argv, *, timeout, cwd, env):
    """Match subprocess.run(capture_output=True) including the real exit status.

    LaunchServices opens only the helper. It never opens test data or logs.
    Hold the child PID until the helper has finished, even for early exits.
    """
    with exclusive(argv, timeout) as deadline:
        return _run(app, argv, cwd, env, deadline)


def _run(app, argv, cwd, env, deadline):
    with tempfile.TemporaryFile(dir=app.parent) as out, tempfile.TemporaryFile(dir=app.parent) as err:
        with subprocess.Popen(argv, cwd=cwd, env=env, stdout=out, stderr=err) as child:
            try:
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(argv, 0)
                subprocess.run(["/usr/bin/open", "-W", "-n", app, "--args", str(child.pid)],
                               timeout=min(12, remaining), check=True)
                status = child.wait(timeout=max(0, deadline - time.monotonic()))
            except BaseException:
                child.kill()
                child.wait()
                raise
        out.seek(0)
        err.seek(0)
        return subprocess.CompletedProcess(argv, status, out.read(), err.read())
