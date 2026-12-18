"""Launch the actual test as a supervised child and hand it AppKit activation once."""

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


def run(app, argv, *, timeout, cwd, env):
    """Match subprocess.run(capture_output=True) including the real exit status.

    LaunchServices opens only the helper. It never opens test data or logs.
    Hold the child PID until the helper has finished, even for early exits.
    """
    deadline = time.monotonic() + timeout
    with tempfile.TemporaryFile(dir=app.parent) as out, tempfile.TemporaryFile(dir=app.parent) as err:
        with subprocess.Popen(argv, cwd=cwd, env=env, stdout=out, stderr=err) as child:
            try:
                subprocess.run(["/usr/bin/open", "-W", "-n", app, "--args", str(child.pid)],
                               timeout=min(12, deadline - time.monotonic()), check=True)
                status = child.wait(timeout=deadline - time.monotonic())
            except BaseException:
                child.kill()
                child.wait()
                raise
        out.seek(0)
        err.seek(0)
        return subprocess.CompletedProcess(argv, status, out.read(), err.read())
