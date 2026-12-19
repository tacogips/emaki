"""Observe Gekko's blocking drain with one outstanding submission in a child."""
import json
import os
from pathlib import Path
import re
import plistlib
import shlex
import secrets
import signal
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from macos_activation import foreground

START = ["probe.start", "probe.ready", "probe.active", "probe.settled", "fault.init", "fault.loop",
         "fault.submit.1.0.0", "fault.detach", "fault.detached"]
DEBT = START + ["fault.overdue.1.0.0"]
LATE = DEBT + ["fault.complete", "fault.close", "fault.close_return", "fault.native",
               *("fault.release." + slot for slot in ("Timer", "Delegates", "View", "Block", "Renderer")),
               "fault.return", "fault.timeout_settled"]


def require(condition, message):
    if not condition:
        raise ValueError(message)


def journal(case, result):
    data = (case / "events").read_text()
    require(data.endswith("\n"), "truncated journal")
    previous = 0
    events = []
    for i, line in enumerate(data.splitlines(), 1):
        mode, nonce, pid, seq, stamp, event = line.split()
        require((mode, nonce, int(pid), int(seq)) ==
                (result["case"], result["nonce"], result["pid"], i), line)
        require(int(stamp) > previous, "nonmonotone journal")
        previous = int(stamp)
        events.append(event)
    return events


def check_stack(path, pid):
    text = path.read_text()
    require(re.search(rf"^Process: +drain \[{pid}\]$", text, re.M) and "Call graph:" in text and "Binary Images:" in text,
            f"incomplete sample {path}")
    graph = text.split("Call graph:", 1)[1].split("Total number in stack", 1)[0]
    threads = re.split(r"(?m)^ +\d+ Thread_", graph)
    require(len(threads) > 1, f"no thread samples in {path}")
    main = threads[1]
    require("com.apple.main-thread" in main and
            re.search(r"window_run_session[^\n]*\n[^\n]*window_drain_blocking", main),
            f"main thread outside blocking drain in {path}")


def supervise(base, app, mode):
    nonce = secrets.token_hex(12)
    case = Path(tempfile.mkdtemp(prefix=mode + ".", dir=base))
    print(case, flush=True)
    record = dict(case=mode, nonce=nonce, passed=False, samples=[], signal_sent=None,
                  stdout=str(case / "stdout"), stderr=str(case / "stderr"), journal=str(case / "events"))
    argv = [str(base / "drain"), mode, nonce]
    child = None
    try:
        with (case / "stdout").open("wb") as out, (case / "stderr").open("wb") as err:
            record["start_ns"] = time.monotonic_ns()
            deadline = time.monotonic() + 42

            def remaining():
                return max(0, deadline - time.monotonic())

            def wait_for(expected):
                while remaining() > 0:
                    require(child.poll() is None, "child exited before evidence")
                    if (case / "events").exists():
                        rows = journal(case, record)
                        require(rows == expected[:len(rows)], f"unexpected journal {rows}")
                        if rows == expected:
                            return
                    time.sleep(.025)
                raise TimeoutError(expected[-1])

            try:
                child = subprocess.Popen(argv, cwd=case, stdout=out, stderr=err,
                                         env=dict(os.environ, MTL_DEBUG_LAYER="1"))
                record["pid"] = child.pid
                wait_for(START[:2])
                activation = subprocess.run(["/usr/bin/open", "-W", "-n", app, "--args", str(child.pid)],
                                            capture_output=True, timeout=min(12, remaining()))
                (case / "activation.out").write_bytes(activation.stdout)
                (case / "activation.err").write_bytes(activation.stderr)
                record["activation"] = activation.returncode
                activation.check_returncode()
                (case / "activated").touch()
                wait_for(START)
                for i in (1, 2):
                    if i == 2:
                        time.sleep(min(5.4, remaining()))
                    require(child.poll() is None, "early exit before sample")
                    path = case / f"stack-{i}.txt"
                    meta = dict(path=str(path), start=time.monotonic_ns())
                    record["samples"].append(meta)
                    if sys.argv[1:2] == ["--cases"]:
                        request = case / f"sample-{i}.request"
                        tmp = case / "request.tmp"
                        tmp.write_text(f"{os.getpid()} {child.pid}")
                        tmp.replace(request)
                        result = case / f"sample-{i}.result"
                        while not result.exists():
                            require(child.poll() is None and remaining() > 2, "sampling deadline")
                            time.sleep(.05)
                        status = int(result.read_text())
                    else:
                        status = sample_case(case, child.pid, i, remaining())
                    meta.update(end=time.monotonic_ns(), status=status)
                    require(status == 0, f"sampling failed at {path}")
                    check_stack(path, child.pid)
                first, second = record["samples"]
                require(second["start"] - first["end"] > 5_250_000_000, "insufficient sampling interval")
                (case / "snapshot").touch()
                if mode == "permanent":
                    wait_for(DEBT)
                    require(remaining() > 2, "insufficient kill and reap budget")
                    time.sleep(remaining() - 2)
                    require(child.poll() is None and journal(case, record) == DEBT, "unexpected cleanup")
                    child.kill()
                    record.update(signal_sent=int(signal.SIGKILL), signal_ns=time.monotonic_ns())
                status = child.wait(timeout=remaining())
                record.update(reaped=child.pid, returncode=status, reaped_ns=time.monotonic_ns())
                require(status == (-signal.SIGKILL if mode == "permanent" else 0), f"child status {status}")
                require(journal(case, record) == (DEBT if mode == "permanent" else LATE), "cleanup order")
                require(b"Metal API Validation Enabled" in (case / "stderr").read_bytes(), "validation disabled")
                record["passed"] = True
            finally:
                if child is not None and child.returncode is None:
                    if child.poll() is None:
                        child.kill()
                        record["cleanup_kill"] = True
                    record.update(returncode=child.wait(timeout=3), reaped=child.pid)
    except BaseException as exc:
        record["error"] = repr(exc)
        raise
    finally:
        (case / "result.json").write_text(json.dumps(record, indent=2) + "\n")


def sample_case(case, pid, i, budget):
    sample = subprocess.run(["/usr/bin/sample", str(pid), "1", "5", "-file", case / f"stack-{i}.txt"],
                            timeout=min(10, budget), capture_output=True)
    (case / f"sample-{i}.log").write_bytes(sample.stdout + sample.stderr)
    return sample.returncode


def sample_requests(base):
    # Keep the sample invocation in the build session. The Aqua helper still
    # owns the child. Only sample that exact binary while its parent matches.
    for i in (1, 2):
        for request in base.glob(f"*/sample-{i}.request"):
            case = request.parent
            result = case / f"sample-{i}.result"
            if result.exists():
                continue
            parent, pid = map(int, request.read_text().split())
            ps = subprocess.check_output(["/bin/ps", "-p", str(pid), "-o", "ppid=,comm="],
                                         text=True, timeout=2).strip().split(None, 1)
            require(int(ps[0]) == parent and Path(ps[1]).samefile(base / "drain"), "wrong sample target")
            status = sample_case(case, pid, i, 10)
            pending = case / "sample.tmp"
            pending.write_text(str(status))
            pending.replace(result)


def gui_supervisor(base, app, runner=Path(__file__).resolve()):
    # A shell in launchd's Background session cannot receive AppKit focus.
    # Move the supervisor into Aqua. It still owns and reaps both children.
    if subprocess.check_output(["/bin/launchctl", "managername"]).strip() != b"Background":
        run_cases(base, app)
        return
    contents = base / "Supervisor.app/Contents"
    script = contents / "MacOS/Supervisor"
    script.parent.mkdir(parents=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(dict(
        CFBundleName="Supervisor", CFBundleExecutable="Supervisor",
        CFBundleIdentifier="org.emaki.DrainSupervisor", CFBundleVersion="1",
        CFBundlePackageType="APPL", LSUIElement=True)))
    cmd = ["/usr/bin/python3", "-I", "-B", str(runner), "--cases", str(base)]
    script.write_text("#!/bin/sh\nexec " + shlex.join(cmd) + "\n")
    script.chmod(0o700)
    launch = ["/usr/bin/open", "-g", "-n", "--stdout", base / "supervisor.out",
              "--stderr", base / "supervisor.err"]
    for key in ("TMPDIR", "TMP", "TEMP"):
        launch.extend(["--env", f"{key}={base}"])
    subprocess.run([*launch, contents.parent], timeout=15, check=True)
    deadline = time.monotonic() + 275
    while not (base / "status").exists():
        if time.monotonic() >= deadline:
            raise TimeoutError("missing Aqua supervisor verdict")
        sample_requests(base)
        time.sleep(.1)
    require((base / "status").read_text() == "passed", f"see {base / 'supervisor.err'}")


def run_cases(base, app):
    for mode in ("late", "permanent"):
        supervise(base, app, mode)


def launch_cases(base, app):
    # LaunchServices cannot start the background script bundle on some
    # removable volumes (LSOpen -10810). Only stage a launch copy in the
    # per-user Darwin temp directory. Keep builds and evidence in Raven.
    temp = Path(subprocess.check_output(["getconf", "DARWIN_USER_TEMP_DIR"], text=True).strip())
    if base.stat().st_dev == temp.stat().st_dev:
        gui_supervisor(base, app)
        return
    with tempfile.TemporaryDirectory(dir=temp, prefix="emaki-drain.") as directory:
        local = Path(directory).resolve() / ".raven"
        local.mkdir(mode=0o700)
        shutil.copy2(base / "drain", local / "drain")
        shutil.copytree(base / "drain.dSYM", local / "drain.dSYM")
        shutil.copytree(app, local / "Focus.app")
        shutil.copy2(__file__, local / "workspace_drain.py")
        (local / "macos_activation").mkdir()
        shutil.copy2(foreground.__file__, local / "macos_activation/foreground.py")
        try:
            gui_supervisor(local, local / "Focus.app", local / "workspace_drain.py")
        except Exception as exc:
            raise RuntimeError(f"see retained evidence in {base}") from exc
        finally:
            for path in local.iterdir():
                if path.name.startswith(("late.", "permanent.")):
                    dest = shutil.copytree(path, base / path.name)
                    result = dest / "result.json"
                    if result.exists():
                        result.write_text(result.read_text().replace(str(local), str(base)))
                elif path.name in ("status", "supervisor.out", "supervisor.err"):
                    shutil.copy2(path, base / path.name)


def check(base):
    base = Path(base).resolve()
    base.mkdir(parents=True, exist_ok=True)
    # The dev-2026-12 Darwin backend omits the frame chain even with
    # -debug. Preserve it for sample(1) in this test binary only.
    ir = base / "ir"
    ir.mkdir()
    subprocess.run(["odin", "build", "tests/workspace_drain", "-vet", "-debug", "-o:none",
                    "-use-single-module", "-build-mode:llvm-ir", "-out:" + str(ir)],
                   check=True, timeout=180)
    source = (ir / "main.ll").read_text()
    instrumented = re.sub(r'^(define .+?) !dbg ', r'\1 "frame-pointer"="all" !dbg ', source, flags=re.M)
    (ir / "frames.ll").write_text(instrumented)
    frameworks = ("CoreFoundation", "CoreGraphics", "Foundation", "System", "AppKit", "Metal", "MetalKit", "QuartzCore")
    subprocess.run(["xcrun", "clang", "-O0", "-g", str(ir / "frames.ll"), "-o", str(base / "drain"),
                    "-lobjc", *(arg for name in frameworks for arg in ("-framework", name))],
                   check=True, timeout=180)
    app = foreground.build(base)
    with foreground.exclusive([str(base / "drain")], 150):
        launch_cases(base, app)
    print("WORKSPACE_DRAIN_CHECKED")


if __name__ == "__main__":
    if sys.argv[1] == "--cases":
        root = Path(sys.argv[2])
        verdict = "failed"
        try:
            run_cases(root, root / "Focus.app")
            verdict = "passed"
        finally:
            (root / "pending").write_text(verdict)
            (root / "pending").replace(root / "status")
    else:
        check(sys.argv[1])
