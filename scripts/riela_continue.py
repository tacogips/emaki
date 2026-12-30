"""Follow a local Riela migration across confirmed session and local worker timeouts."""
from collections import deque
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time
import tempfile

from riela_codex import check_models

import raven_home


def failed_worker(name, events):
    """Retry only a terminated local agent. Never advance past an unfinished step."""
    if len(events) < 3:
        return
    stop, end, error = events[-3:]
    session = end.get("sessionId")
    entry = end.get("currentStepId")
    if (not isinstance(session, str) or not re.fullmatch(re.escape(name) + r"-session-[0-9]+", session)
            or entry not in ("implement", "test") or end.get("workflowId") != name
            or end.get("type") != "session_completed" or end.get("exitCode") != 1
            or end.get("status") != "failed"):
        return
    if (error.get("sessionId") != session or error.get("target") != name
            or error.get("exitCode") != 1 or error.get("status") != "failed"
            or error.get("persistedSession") is not True):
        return
    count = end.get("nodeExecutions")
    if type(count) is not int or count < 1:
        return
    if (stop.get("type") == "backend_event" and stop.get("backendEventChannel") == "lifecycle"
            and stop.get("backendEventType") == "stop" and stop.get("sessionId") == session
            and stop.get("workflowId") == name and stop.get("status") == "running"
            and stop.get("stepId") == stop.get("currentStepId") == stop.get("nodeId") == entry
            and stop.get("nodeExecutions") == count
            and stop.get("executionId")):
        return session, entry


def worker_timeout(name, events):
    failed = failed_worker(name, events)
    if failed and events[-1].get("failureKind") == "nodeTimeout" and str(events[-1].get("error")).startswith(
            'AdapterExecutionError(code: RielaCore.AdapterExecutionErrorCode.timeout, '
            'message: "local agent process exceeded deadline and was terminated",'):
        return failed


def current_policy(source):
    """True when the definitions satisfy the current migration roles and graph contract."""
    try:
        check_models(source)
    except (ValueError, KeyError, TypeError, OSError):
        return False
    return True


def muse_quota(name, events, source):
    """Only a terminal Muse subscription error permits a change of backend.

    Current-role definitions never fall back, whether the failure is quota or timeout.
    """
    if current_policy(source):
        return
    failed = failed_worker(name, events)
    if not failed or events[-1].get("failureKind") != "adapterFailure":
        return
    message = str(events[-1].get("error"))
    if (not message.startswith("AdapterExecutionError(code: RielaCore.AdapterExecutionErrorCode.providerError, ")
            or "muse exited with status 1:" not in message or "API error 429" not in message
            or "Subscription quota exhausted." not in message or "(rate_limit_error)" not in message):
        return
    node = source / "nodes" / ("node-" + failed[1] + ".json")
    if node.is_file() and json.loads(node.read_text()).get("executionBackend") == "muse-agent":
        return failed


def terra_copy(source, definitions):
    """Override Muse workers for this recovery chain only. Retain non-Muse reviewers."""
    if current_policy(source):
        raise ValueError("current migration roles must not revert to legacy defaults")
    dest = definitions / source.name
    shutil.copytree(source, dest)
    for step in ("implement", "test"):
        path = dest / "nodes" / f"node-{step}.json"
        if not path.exists():
            continue
        node = json.loads(path.read_text())
        if node.get("executionBackend") != "muse-agent":
            continue
        node.update(executionBackend="codex-agent", model="gpt-6.1-terra", effort="medium")
        if not isinstance(node.get("variables", {}), dict):
            raise ValueError("expected a node variables object")
        node.get("variables", {}).pop("museAdditionalArgs", None)
        path.write_text(json.dumps(node, indent=2) + "\n")


def restart(name, events, retried=None, *, has_proof_gate=False):
    timeout = worker_timeout(name, events)
    if timeout:
        # Stop on a second timeout of the same worker without any intervening step.
        if retried == timeout[1] and events[-2].get("nodeExecutions", 0) <= 1:
            return
        return timeout
    if len(events) < 4:
        return
    step, budget, end, error = events[-4:]
    session = end.get("sessionId", "")
    if not re.fullmatch(re.escape(name) + r"-session-[0-9]+", session):
        return
    if any(e.get("sessionId") != session for e in events[-4:]):
        return
    # A resumed CLI session emits session_failure rather than run_result.
    # Bind its exception text to the immediately preceding budget diagnostic.
    if error.get("type") == "session_failure":
        diagnostic = budget.get("loopBudgetDiagnostic")
        if (error.get("exitCode") != 1
                or error.get("error") != f'loopBudgetExceeded("{diagnostic}")'
                or any(e.get("workflowId") != name for e in (step, budget, end))):
            return
    elif (error.get("failureKind") != "budgetExceeded" or error.get("target") != name
          or error.get("persistedSession") is not True or error.get("status") != "failed"):
        return
    if (step.get("type") != "step_completed" or budget.get("type") != "budget_exceeded"
            or budget.get("loopBudgetAction") != "fail"
            or not str(budget.get("loopBudgetDiagnostic")).startswith("loop budget exceeded: session wall-clock ")
            or not budget.get("loopBudgetElapsedMs", 0) > budget.get("loopBudgetMaxWallClockMs", 0) > 0
            or end.get("type") != "session_completed" or end.get("status") != "failed"
            or end.get("workflowId") != name or end.get("exitCode") != 1):
        return
    entry = end.get("currentStepId")
    if not entry or any(e.get("currentStepId") != entry for e in (step, budget)):
        return
    if has_proof_gate and entry in ("prove", "design-review"):
        # A proof stamp and audit transcript belong to the previous session.
        # Recheck the design inputs before asking for a new verdict.
        return session, "prove"
    if entry in ("review", "accepted"):
        entry = "verify"
    if entry in ("design", "design-revision", "design-review", "implement", "test", "verify"):
        return session, entry


def signature(directory):
    return [(p.relative_to(directory), hashlib.sha256(p.read_bytes()).digest())
            for p in sorted(directory.rglob("*")) if p.is_file() and "__pycache__" not in p.parts]


def report(state, *parts):
    """Keep the handoff trace even when the original progress pipe disappears."""
    line = " ".join(map(str, parts))
    with (state / "monitor.log").open("a", encoding="utf-8") as journal:
        journal.write(line + "\n")
    try:
        print(line, flush=True)
    except OSError:
        # Only the progress stream is optional. Journal and Riela errors propagate.
        pass


def check_latest(name, session, entry, store):
    expected = Path(".riela/sessions").resolve(strict=True)
    if not isinstance(store, str) or not Path(store).is_absolute() or Path(store).resolve(strict=True) != expected:
        raise ValueError("unrelated session store")
    latest = json.loads(subprocess.check_output(
        ["riela", "session", "latest", "--workflow", name, "--scope", "project", "--output", "json"],
        text=True, timeout=120))
    if not (latest.get("workflowName") == name and latest.get("sessionId") == session
            and latest.get("status") == "failed" and latest.get("currentStepId") == entry
            and latest.get("sessionStore") == store):
        raise ValueError("failed session is no longer current")


def stopped_evidence(log, *, supervised=False):
    if (not log.is_file() or log.is_symlink() or (not supervised and log.name != "run.jsonl")
            or not log.resolve(strict=True).is_relative_to(raven_home.output_dir(Path.cwd()).resolve(strict=True))):
        raise ValueError("expected a checkout-local Raven log")
    st = log.stat()
    if st.st_nlink != 1:
        raise ValueError("aliased session evidence")
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns


def follow(name, pid, *, terminal=None):
    if (not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", name) or (terminal is None) == (pid is None)
            or pid is not None and (type(pid) is not int or pid <= 1)):
        raise ValueError("specify one workflow and either PID or terminal log")
    defs = Path(".riela/workflows")
    if terminal is not None:
        evidence = stopped_evidence(terminal)
        if (terminal.parent / "definitions" / name / "workflow.json").is_file():
            defs = terminal.parent / "definitions"
    else:
        raw_cmd = subprocess.check_output(["ps", "-ww", "-p", str(pid), "-o", "command="], text=True).strip()
        cmd = raw_cmd.split()
        if "--workflow-definition-dir" in raw_cmd:
            matches = re.findall(r"(?:^| )--workflow-definition-dir(?: |=)(.+?)(?= -[a-zA-Z-]|$)", raw_cmd)
            if len(matches) != 1:
                raise ValueError("ambiguous workflow definitions")
            defs = Path(matches[0])
    if defs.resolve(strict=True) != Path(".riela/workflows").resolve() and not defs.resolve().is_relative_to(
            raven_home.output_dir(Path.cwd()).resolve()):
        raise ValueError("foreign workflow definitions")
    source = defs / name
    if not source.resolve(strict=True).is_relative_to(defs.resolve()) or any(p.is_symlink() for p in source.rglob("*")):
        raise ValueError("aliased workflow definition")
    graph = json.loads((source / "workflow.json").read_text())
    if graph["workflowId"] != name or graph["loop"]["kind"] != "design-implement-review":
        raise ValueError("unsupported workflow")
    has_proof_gate = any(step["id"] == "prove" for step in graph["steps"])
    has_revision = any(step["id"] == "design-revision" for step in graph["steps"])
    original = signature(source)
    state = raven_home.output_dir(Path.cwd()) / ("continue-" + name)
    state.mkdir(exist_ok=True)
    with (state / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if terminal is not None:
            log = terminal
            report(state, "recovering", name, log)
        else:
            files = subprocess.check_output(["lsof", "-a", "-p", str(pid), "-d", "cwd,1", "-Fn"], text=True)
            cwd, log = [Path(s[1:]) for s in files.splitlines() if s.startswith("n")]
            if raw_cmd != subprocess.check_output(["ps", "-ww", "-p", str(pid), "-o", "command="], text=True).strip():
                raise ValueError("process changed")
            owned = cmd[1:4] == ["workflow", "run", name] or (
                cmd[1:3] == ["session", "resume"] and len(cmd) >= 4
                and re.fullmatch(re.escape(name) + r"-session-[0-9]+", cmd[3]))
            if (not cwd.samefile(Path.cwd()) or not log.is_file() or Path(cmd[0]).name != "riela"
                    or not owned):
                raise ValueError("unrelated process")
            stamp = log.stat()
            report(state, "following", name, pid, log)
            while True:
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    break
                time.sleep(15)
            if not os.path.samestat(stamp, log.stat()) or log.stat().st_size < stamp.st_size:
                raise ValueError("log replaced")
        retried = None
        while True:
            observed = log.stat()
            with log.open() as stream:
                events = [json.loads(s) for s in deque(stream, 4)]
            fallback = muse_quota(name, events, defs / name)
            if terminal is not None:
                if not fallback or stopped_evidence(log) != evidence:
                    raise ValueError("not a local terminal Muse quota failure")
                terminal = None
            pending = fallback or restart(name, events, retried, has_proof_gate=has_proof_gate)
            if not pending or original != signature(source):
                report(state, "no automatic continuation", log)
                return
            session, entry = pending
            if entry == "design" and has_revision:
                entry = "design-revision"  # never repeat the one-time initial design
            retried = entry if worker_timeout(name, events) else None
            claim = state / session
            if fallback:
                observed = (observed.st_dev, observed.st_ino, observed.st_size,
                            observed.st_mtime_ns, observed.st_ctime_ns)
                if observed != stopped_evidence(log, supervised=True):
                    raise ValueError("changed evidence")
                if claim.exists():
                    raise FileExistsError(claim)
                with tempfile.TemporaryDirectory(dir=state) as temp:
                    prepared = Path(temp) / "prepared"
                    terra_copy(source, prepared / "definitions")
                    check_latest(name, session, entry, events[-1].get("sessionStore"))
                    if stopped_evidence(log, supervised=True) != observed or original != signature(source):
                        raise ValueError("changed evidence or workflow")
                    prepared.rename(claim)
                defs = claim / "definitions"
                report(state, "switching exhausted Muse workers to Terra medium", session)
            else:
                claim.mkdir()
            log = claim / "run.jsonl"
            report(state, "continuing", session, entry, log)
            command = ["riela", "workflow", "run", name, "--entry-step", entry,
                       "--workflow-definition-dir", str(defs), "--working-dir", str(Path.cwd()),
                       "--max-steps", "800", "--max-loop-iterations", "200", "--output", "jsonl"]
            with log.open("x") as out, (claim / "stderr").open("x") as err:
                result = subprocess.run(command, stdout=out, stderr=err)
            if result.returncode != 1:
                raise SystemExit(result.returncode)


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[2] == "--recover-muse":
        follow(sys.argv[1], None, terminal=Path(sys.argv[3]))
    elif len(sys.argv) == 3:
        follow(sys.argv[1], int(sys.argv[2]))
    else:
        raise SystemExit("usage: riela_continue.py NAME PID | NAME --recover-muse LOG")
