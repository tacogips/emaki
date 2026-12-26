"""Observe Gekko's blocking drain with one outstanding submission in a child."""
import json
import ctypes
import os
from pathlib import Path
import re
import secrets
import select
import signal
import subprocess
import sys
import tempfile
import time

START = ["fault.init", "fault.loop", "fault.submit.1.0.0", "fault.detach", "fault.detached"]
DEBT = START + ["fault.overdue.1.0.0"]
LATE = DEBT + ["fault.complete", "fault.close", "fault.close_return", "fault.native",
               *("fault.release." + slot for slot in ("Timer", "Delegates", "View", "Block", "Renderer")),
               "fault.return", "fault.timeout_settled"]


def clocks():
    class Timebase(ctypes.Structure):
        _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]
    lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    lib.mach_absolute_time.restype = ctypes.c_uint64
    info = Timebase()
    require(lib.mach_timebase_info(ctypes.byref(info)) == 0 and info.denom, "mach timebase")
    ticks = lib.mach_absolute_time()
    return {"mach_ns": ticks * info.numer // info.denom, "realtime_ns": time.time_ns(),
            "monotonic_ns": time.monotonic_ns()}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def journal(case, result, live=False):
    data = (case / "events").read_text()
    if live:
        data = data[:data.rfind("\n") + 1]
    else:
        require(data.endswith("\n"), "truncated journal")
    previous = 0
    events = []
    timing_seen = False
    owner_seen = False
    detached_seq = None
    trace_sequences = {}
    for i, line in enumerate(data.splitlines(), 1):
        mode, nonce, pid, seq, stamp, event = line.split()
        require((mode, nonce, int(pid), int(seq)) ==
                (result["case"], result["nonce"], result["pid"], i), line)
        require(int(stamp) > previous, "nonmonotone journal")
        previous = int(stamp)
        if event.startswith("fault.owner."):
            require(not owner_seen and not any(e.startswith("fault.") for e in events), "invalid owner position")
            owner_seen = True
            owner = int(event.split(".")[2])
            require(owner > 0, "invalid main owner")
            result["main_owner"] = owner
            continue
        if event.startswith("fault.detached."):
            detached_seq = i
            parts = event.split(".")
            require(len(parts) == 4, "invalid detach clocks")
            detach = {"mach_ns": int(parts[2]), "realtime_ns": int(parts[3])}
            require(all(value > 0 for value in detach.values()), "invalid detach clocks")
            require("detach_clocks" not in result or result["detach_clocks"] == detach,
                    "detach clocks changed")
            result["detach_clocks"] = detach
            event = "fault.detached"
        if event.startswith("fault.timing."):
            require(not timing_seen, "duplicate timing receipt")
            timing_seen = True
            require(detached_seq is not None and trace_sequences.get(1, i) < i and 2 not in trace_sequences, "invalid timing position")
            parts = event.split(".")
            require(len(parts) == 11, "malformed timing receipt")
            owner = int(parts[2])
            addresses = [int(value, 16) for value in parts[3:6]]
            values = list(map(int, parts[6:]))
            require(owner > 0 and all(addresses) and len(set(addresses)) == 3 and
                    all(value > 0 for value in values), "invalid timing receipt")
            receipt = dict(owner=owner, addresses=addresses, entry=values[0],
                           first_poll_mach_ns=values[1], first_poll_realtime_ns=values[2],
                           timeout_mach_ns=values[3], timeout_realtime_ns=values[4], sequence=i)
            require("timing" not in result or result["timing"] == receipt, "duplicate timing receipt")
            result["timing"] = receipt
            continue
        if event.startswith("fault.backtrace."):
            parts = event.split(".")
            require(len(parts) > 8, "malformed backtrace")
            number, owner, start, wall_start, end, wall_end = map(int, parts[2:8])
            pcs = parts[8:]
            require(number in (1, 2) and owner > 0 and all(int(pc, 16) for pc in pcs), "invalid backtrace")
            require(detached_seq is not None and ((number == 1 and not timing_seen) or (number == 2 and timing_seen)), "invalid backtrace position")
            trace_sequences[number] = i
            trace = dict(owner=owner, mach_ns=(start, end), realtime_ns=(wall_start, wall_end), pcs=pcs, sequence=i)
            traces = result.setdefault("backtraces", {})
            require(number not in traces or traces[number] == trace, "duplicate backtrace")
            traces[number] = trace
            continue
        events.append(event)
    return events


def check_stack(path, pid, image_uuid):
    text = path.read_text()
    require(re.search(rf"^Process: +drain \[{pid}\]$", text, re.M) and "Call graph:" in text and "Binary Images:" in text and "Total number in stack" in text,
            f"incomplete sample {path}")
    graph_start = text.index("Call graph:")
    summary = text.find("Total number in stack", graph_start)
    images_start = text.find("Binary Images:", graph_start)
    require(graph_start < summary < images_start, f"incomplete sample {path}")
    images = text[images_start + len("Binary Images:"):]
    image = re.search(r"(?m)^\s*(0x[0-9a-fA-F]+)\s+-\s+(0x[0-9a-fA-F]+)\s+\+?drain\s+.*?<([0-9a-fA-F-]+)>\s+/[^\n]+/drain\s*$", images)
    require(image is not None, f"missing drain image in {path}")
    low, high = (int(value, 16) for value in image.groups()[:2])
    require(image.group(3).upper() == image_uuid.upper(), "wrong sample image")
    require(low <= high, "invalid image range")
    graph = text[graph_start + len("Call graph:"):summary]
    headers = list(re.finditer(r"(?m)^ +\d+ Thread_\d+[^\n]*$", graph))
    main_headers = [h for h in headers if re.search(
        r"\bDispatchQueue_1: com\.apple\.main-thread  \(serial\)\s*$", h.group())]
    require(len(main_headers) == 1, f"missing main thread in {path}")
    header = main_headers[0]
    end = next((h.start() for h in headers if h.start() > header.start()), len(graph))
    lines = graph[header.end():end].splitlines()
    frame = re.compile(r"^ +\+ ( *)(\d+) (window::\w+)  \(in drain\) \+ \d+  \[(0x[0-9a-fA-F]+)\](?:  .*)?$")
    parent = None
    found = False
    for line in lines:
        match = frame.fullmatch(line)
        if match:
            depth, _, symbol, address = match.groups()
            if (parent and parent[1] == "window::window_run_session" and
                    symbol == "window::window_drain_blocking" and len(depth) == parent[0] + 2 and
                    low <= parent[2] <= high and low <= int(address, 16) <= high):
                found = True
            parent = (len(depth), symbol, int(address, 16))
        else:
            parent = None
    require(found, f"main thread outside blocking drain in {path}")
    return image.group(3).upper(), low, high


def same_image(first, second):
    """Both samples must name the image that was loaded: its UUID and address range."""
    require(first == second, f"samples disagree about the drain image: {first} {second}")
    return first


def resolver(binary, load, timeout):
    """Symbolize at the sampled load address. `atos -p` can misplace the frames of a slid image."""
    def resolve(addresses):
        return subprocess.run(["/usr/bin/atos", "-o", str(binary), "-l", hex(load), *addresses],
                              capture_output=True, text=True, timeout=timeout(), check=True).stdout
    return resolve


def check_unwind(symbols):
    frame = re.compile(r"^window::(window_drain_blocking|window_run_session) \(in drain\)(?: \+ \d+)?(?: \([^\n]*\))?$")
    lines = symbols.splitlines()
    require(any((a := frame.fullmatch(first)) and (b := frame.fullmatch(second)) and
                a.group(1) == "window_drain_blocking" and b.group(1) == "window_run_session"
                for first, second in zip(lines, lines[1:])), "backtrace missing drain edge")


def probe_events(events, pid, complete=False):
    """Validate the native probe's ordered milestones and workspace observations."""
    stage = 0
    baseline = None
    owned = None
    authorization = None
    for event in events:
        parts = event.split(".")
        if event == "probe.start" and stage == 0:
            stage = 1
        elif len(parts) == 3 and parts[:2] == ["probe", "baseline"] and stage == 1:
            baseline = int(parts[2])
            require(baseline >= 0 and baseline != pid, "invalid workspace baseline")
            stage = 2
        elif len(parts) == 4 and parts[:2] == ["probe", "front"]:
            label, observed = parts[2], int(parts[3])
            require(baseline is not None and observed == baseline and observed != pid, "workspace changed")
            if label == "registration":
                require(stage == 2, "registration order")
                stage = 3
            elif label == "during":
                require(3 <= stage <= 6, "probe sample order")
            elif label == "workspace":
                require(3 <= stage <= 9, "workspace sample order")
            elif label == "close":
                require(stage == 6, "close sample order")
                stage = 7
            elif label == "after":
                require(stage == 8, "final sample order")
                stage = 9
            else:
                raise ValueError(event)
        elif len(parts) == 3 and parts[:2] == ["probe", "workspace"]:
            require(baseline is not None and int(parts[2]) == baseline and baseline != pid, "workspace activation")
        elif event == "probe.ready" and stage == 3:
            stage = 4
        elif len(parts) == 3 and parts[:2] == ["probe", "owned_commit"] and stage == 4:
            owned = int(parts[2])
            require(owned > 0, "invalid owned sequence")
            stage = 5
        elif len(parts) == 7 and parts[:2] in (["probe", "close_authorized"], ["probe", "settled"]):
            sequence, submitted, finished, completed, failed = map(int, parts[2:])
            require(sequence == owned and submitted == finished == completed and completed >= sequence and failed == 0,
                    "invalid GPU counters")
            if parts[1] == "close_authorized":
                require(stage == 5, "authorization order")
                authorization = submitted
                stage = 6
            else:
                require(stage == 9 and submitted >= authorization, "settlement order")
                stage = 10
        elif event == "probe.close" and stage == 7:
            stage = 8
        else:
            raise ValueError(f"unexpected probe event {event}")
    if complete:
        require(stage == 10, "incomplete probe")


def validate_timing(detach, receipt):
    entry = receipt["entry"]
    poll = receipt["first_poll_mach_ns"]
    timeout = receipt["timeout_mach_ns"]
    wall_poll = receipt["first_poll_realtime_ns"]
    wall_timeout = receipt["timeout_realtime_ns"]
    require(detach["mach_ns"] <= entry <= poll and
            detach["realtime_ns"] <= wall_poll, "unordered first poll")
    for elapsed in (poll - detach["mach_ns"], wall_poll - detach["realtime_ns"]):
        require(0 <= elapsed < 5_000_000_000, "first poll too late")
    require(5_000_000_000 <= timeout - entry <= 5_250_000_000,
            "invalid drain timeout interval")
    for elapsed in (timeout - poll, wall_timeout - wall_poll):
        require(4_750_000_000 <= elapsed <= 5_250_000_000,
                "invalid poll to timeout interval")


def validate_backtrace_evidence(record, resolve, case=None):
    """Validate the timing receipt and both owner-thread backtraces."""
    require("timing" in record and "detach_clocks" in record and
            "main_owner" in record and "backtrace_request" in record and
            len(record.get("samples", [])) >= 1, "missing evidence")
    timing = record["timing"]
    traces = record.get("backtraces", {})
    require(set(traces) == {1, 2}, "missing timed backtraces")
    require("end" in record["samples"][0], "missing first sample end")
    for clock in ("mach_ns", "realtime_ns"):
        require(record["backtrace_request"][clock] - record["samples"][0]["end"][clock] > 5_250_000_000,
                f"insufficient request interval: {clock}")
    validate_timing(record["detach_clocks"], timing)
    require(timing["owner"] == record["main_owner"], "wrong main thread owner")
    identities = resolve([hex(a) for a in timing["addresses"]]).splitlines()
    expected = ("window_drain_blocking", "window_drain_done", "window_drain_timeout")
    require(len(identities) == 3 and all(re.match(r"^window::" + name + r" \(in drain\)(?: \(.*\))?$", symbol)
                                       for name, symbol in zip(expected, identities)), "wrong timing functions")
    for number, trace in traces.items():
        require(trace["owner"] == timing["owner"], "wrong backtrace owner")
        for clock, poll, timeout in (("mach_ns", timing["first_poll_mach_ns"], timing["timeout_mach_ns"]),
                                     ("realtime_ns", timing["first_poll_realtime_ns"], timing["timeout_realtime_ns"])):
            start, end = trace[clock]
            require(start <= end, "unordered backtrace")
            if number == 1:
                require(poll <= start <= end < timeout, "first backtrace outside drain interval")
            else:
                require(timeout < start and record["backtrace_request"][clock] <= start,
                        "second backtrace before request or timeout")
        symbols = resolve(trace["pcs"])
        if case is not None:
            (case / f"backtrace-{number}.txt").write_text(symbols)
        check_unwind(symbols)


def work_budget(deadline, limit=None):
    """Reserve two seconds for terminating and reaping the child."""
    budget = deadline - time.monotonic() - 2
    if budget <= 0:
        raise TimeoutError("case deadline before work completed")
    return min(limit, budget) if limit is not None else budget


def supervise(base, mode):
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
            deadline = time.monotonic() + 48

            def remaining():
                return max(0, deadline - time.monotonic())

            def wait_for(expected):
                while work_budget(deadline) > 0:
                    require(child.poll() is None, "child exited before evidence")
                    if (case / "events").exists():
                        rows = journal(case, record, live=True)
                        split = next((i for i, event in enumerate(rows) if event.startswith("fault.")), len(rows))
                        probe_events(rows[:split], child.pid, complete=split < len(rows))
                        fault = rows[split:]
                        require(fault == expected[:len(fault)], f"unexpected journal {rows}")
                        if fault == expected:
                            return
                    time.sleep(min(.025, work_budget(deadline)))
                raise TimeoutError(expected[-1])

            try:
                child = subprocess.Popen(argv, cwd=case, stdout=out, stderr=err,
                                         env=dict(os.environ, MTL_DEBUG_LAYER="1"))
                record["pid"] = child.pid
                wait_for(START)
                uuid_output = subprocess.check_output(["/usr/bin/dwarfdump", "--uuid", str(base / "drain")],
                                                      text=True, timeout=work_budget(deadline, 5))
                uuids = re.findall(r"UUID: ([0-9A-Fa-f-]+)", uuid_output)
                require(len(uuids) == 1, "expected one child image UUID")
                image = None
                for i in (1, 2):
                    if i == 2:
                        time.sleep(min(5.4, work_budget(deadline)))
                        work_budget(deadline)
                    if i == 2:
                        work_budget(deadline)
                        record["backtrace_request"] = clocks()
                        for clock in ("mach_ns", "realtime_ns"):
                            require(record["backtrace_request"][clock] - record["samples"][0]["end"][clock] > 5_250_000_000,
                                    f"insufficient request interval: {clock}")
                        work_budget(deadline)
                        (case / "backtrace").touch()
                    require(child.poll() is None, "early exit before sample")
                    path = case / f"stack-{i}.txt"
                    meta = dict(path=str(path))
                    record["samples"].append(meta)
                    ps = subprocess.check_output(["/bin/ps", "-p", str(child.pid), "-o", "ppid=,comm="],
                                                 text=True, timeout=work_budget(deadline, 2)).strip().split(None, 1)
                    require(len(ps) == 2 and int(ps[0]) == os.getpid() and
                            Path(ps[1]).samefile(base / "drain"), "wrong sample target")
                    meta["start"] = clocks()
                    if i == 2:
                        first_end = record["samples"][0]["end"]
                        for clock in ("mach_ns", "realtime_ns"):
                            require(meta["start"][clock] - first_end[clock] > 5_250_000_000,
                                    f"insufficient sampling interval: {clock}")
                    status, observation, end = sample_case(case, child.pid, i, work_budget(deadline, 15))
                    meta.update(end=end, observation=observation, status=status)
                    require(status == 0, f"sampling failed at {path}")
                    observed_image = check_stack(path, child.pid, uuids[0])
                    image = same_image(image, observed_image) if i == 2 else observed_image
                first, second = record["samples"]
                record["intervals"] = {}
                for clock in ("mach_ns", "realtime_ns"):
                    detach = record["detach_clocks"][clock]
                    a, b = first["start"][clock], first["end"][clock]
                    observed = first["observation"][clock]
                    c, d = second["start"][clock], second["end"][clock]
                    require(detach <= a < b < c < d, f"unordered clocks: {clock}")
                    require(c - b > 5_250_000_000, f"insufficient sampling interval: {clock}")
                    record["intervals"][clock] = {"detach_to_first_observation": observed - detach,
                                                  "between_samples": c - b}
                journal(case, record, live=True)
                record["image"] = dict(uuid=image[0], load=hex(image[1]), end=hex(image[2]))
                resolve = resolver(base / "drain", image[1], lambda: work_budget(deadline, 15))
                validate_backtrace_evidence(record, resolve, case)
                timing = record["timing"]
                traces = record["backtraces"]
                record["snapshot_request"] = clocks()
                for clock in ("mach_ns", "realtime_ns"):
                    timeout = timing["timeout_" + clock]
                    require(timeout < record["snapshot_request"][clock] and
                            traces[2][clock][1] <= record["snapshot_request"][clock], "snapshot before evidence")
                work_budget(deadline)
                (case / "snapshot").touch()
                if mode == "permanent":
                    wait_for(DEBT)
                    require(remaining() > 2, "insufficient kill and reap budget")
                    time.sleep(remaining() - 2)
                    require(child.poll() is None and journal(case, record, live=True)[-len(DEBT):] == DEBT, "unexpected cleanup")
                    child.kill()
                    record.update(signal_sent=int(signal.SIGKILL), signal_ns=time.monotonic_ns())
                status = child.wait(timeout=remaining() if mode == "permanent" else work_budget(deadline))
                record.update(reaped=child.pid, returncode=status, reaped_ns=time.monotonic_ns())
                require(status == (-signal.SIGKILL if mode == "permanent" else 0), f"child status {status}")
                rows = journal(case, record)
                split = next(i for i, event in enumerate(rows) if event.startswith("fault."))
                probe_events(rows[:split], child.pid, complete=True)
                require(rows[split:] == (DEBT if mode == "permanent" else LATE), "cleanup order")
                require(b"Metal API Validation Enabled" in (case / "stderr").read_bytes(), "validation disabled")
                record["passed"] = True
            finally:
                if child is not None and "reaped" not in record:
                    if child.poll() is None:
                        child.kill()
                        record["cleanup_kill"] = True
                    status = child.wait()
                    record.update(returncode=status, reaped=child.pid,
                                  reaped_ns=time.monotonic_ns())
    except BaseException as exc:
        record["error"] = repr(exc)
        raise
    finally:
        (case / "result.json").write_text(json.dumps(record, indent=2) + "\n")


def sample_case(case, pid, i, budget):
    deadline = time.monotonic() + min(15, budget)
    work_deadline = deadline - min(1, budget / 2)
    marker = b"Sampling completed, processing symbols..."
    observation = None
    pending = b""
    process = subprocess.Popen(["/usr/bin/sample", str(pid), "1", "5", "-file", case / f"stack-{i}.txt"],
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, bufsize=0)
    try:
        with (case / f"sample-{i}.log").open("wb") as log:
            while True:
                remaining = work_deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(process.args, min(15, budget))
                ready, _, _ = select.select([process.stdout], [], [], remaining)
                if not ready:
                    raise subprocess.TimeoutExpired(process.args, min(15, budget))
                chunk = os.read(process.stdout.fileno(), 65536)
                if not chunk:
                    break
                if observation is None:
                    pending += chunk
                    lines = pending.split(b"\n")
                    pending = lines.pop()
                    if any(line.rstrip(b"\r") == marker for line in lines):
                        observation = clocks()
                log.write(chunk)
            status = process.wait(timeout=max(0, deadline - time.monotonic()))
            end = clocks()
            return status, observation or end, end
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
        process.stdout.close()
        with (case / f"sample-{i}.log").open("ab") as log:
            log.write(f"\nsampler returncode={process.returncode} reaped\n".encode())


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
    require("instrumentation_enter" in source and "instrumentation_exit" in source,
            "missing compiler instrumentation")
    instrumented = re.sub(r'^(define .+?) !dbg ', r'\1 "frame-pointer"="all" !dbg ', source, flags=re.M)
    (ir / "frames.ll").write_text(instrumented)
    frameworks = ("CoreFoundation", "CoreGraphics", "Foundation", "System", "AppKit", "Metal", "MetalKit", "QuartzCore")
    subprocess.run(["xcrun", "clang", "-O0", "-g", str(ir / "frames.ll"), "-o", str(base / "drain"),
                    "-lobjc", *(arg for name in frameworks for arg in ("-framework", name))],
                   check=True, timeout=180)
    for mode in ("late", "permanent"):
        supervise(base, mode)
    print("WORKSPACE_DRAIN_CHECKED")


if __name__ == "__main__":
    check(sys.argv[1])
