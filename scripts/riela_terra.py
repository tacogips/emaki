"""Use Ember for normal implementation and Terra for scoped, behavior-preserving refactors."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time

import raven_home

IMPLEMENTER = "muse-ember-1.1"
LIMIT = re.compile(
    r"\busage_limit(?:_reached|_exceeded)?\b|"
    r"(?:you['’]ve (?:hit|reached) (?:your|the) (?:weekly |session |claude )?(?:usage )?limit|"
    r"(?:(?:claude(?: code)?|sonnet|weekly|session) (?:usage )?|usage |quota )limit (?:reached|exceeded)|"
    r"(?:usage|weekly|session) limit (?:has been )?exhausted|quota exhausted)\b", re.I)


def quota_failure(events, workflow):
    """Use only terminal errors and provider diagnostics from the failed step."""
    step = execution = session = None
    limited = False
    message = final_chunk = ""
    last = {}
    for event in events:
        if event.get("workflowId", workflow) != workflow:
            return None
        if event.get("sessionId"):
            if session and session != event["sessionId"]:
                return None
            session = event["sessionId"]
        kind = event.get("type")
        if kind == "step_started":
            step, execution = event["stepId"], event["executionId"]
            limited, message, final_chunk = False, "", ""
        if kind == "step_completed":
            step = None
        if event.get("executionId") == execution and step:
            channel = event.get("backendEventType")
            if channel in ("stop", "error"):
                meta = event.get("backendEventMetadata") or {}
                limited |= meta.get("kind") == "usage_limit" or bool(
                    LIMIT.search(str(event.get("backendEventContent", ""))))
            if channel == "agent_message_chunk":
                final_chunk = event.get("backendEventContent") or ""
                message += final_chunk
            if kind == "step_failed":
                limited |= bool(LIMIT.search(str(event.get("error", ""))))
        # Resume can append a diagnostic without status after session_completed.
        if (kind == "session_failure" and last.get("type") == "session_completed"
                and last.get("status") == "failed" and "status" not in event):
            last = {**last, **event}
        else:
            last = event
    if (not session or step not in ("implement", "test") or last.get("status") != "failed"
            or last.get("failureKind") in ("maxStepsExceeded", "cancelled", "timeout")
            or last.get("exitCode") == 0):
        return None
    if (limited or LIMIT.search(str(last.get("error", ""))) or LIMIT.match(message.strip())
            or LIMIT.match(final_chunk.strip())):
        return session, step


def sonnet(node):
    return node.get("executionBackend") == "claude-code-agent" and node.get("model") == "sonnet"


def prepare(source, dest, step):
    nodes = {name: source / "nodes" / f"node-{name}.json" for name in ("implement", "test")}
    if not sonnet(json.loads(nodes[step].read_text())):
        return False
    shutil.copytree(source, dest)
    for path in nodes.values():
        if path.exists():
            node = json.loads(path.read_text())
            if sonnet(node):
                node.update(executionBackend="muse-agent", model=IMPLEMENTER, effort="high")
                (dest / "nodes" / path.name).write_text(json.dumps(node, indent=2) + "\n")
    return True


def prepare_refactor(source, dest):
    """Override only an Ember implementation. Keep native Neon optimization roles."""
    rel = Path("nodes/node-implement.json")
    if not (source / rel).is_file():
        raise SystemExit("refactor mode requires an implement node")
    node = json.loads((source / rel).read_text())
    if (node.get("id"), node.get("executionBackend"), node.get("model")) != (
            "implement", "muse-agent", IMPLEMENTER):
        raise SystemExit("refactor mode only overrides a standard Ember implementation")
    shutil.copytree(source, dest)
    node.update(executionBackend="codex-agent", model="gpt-6.1-terra", effort="medium")
    (dest / rel).write_text(json.dumps(node, indent=2) + "\n")
    prompt = (dest / node["promptTemplateFile"]).resolve(strict=True)
    if not prompt.is_relative_to(dest.resolve()):
        raise SystemExit("implementation prompt must be inside the workflow")
    prompt.write_text(prompt.read_text().replace("Muse Ember 1.1", "GPT 6.1 Terra") +
                      "\nKeep this refactor local. Preserve observable behavior and public APIs. "
                      "Verify equivalence and report measurements for any claimed speedup.\n")


def retry_entry(workflow, failed_step):
    # A new Riela execution cannot reuse the previous session's approval.
    steps = {step["id"] for step in json.loads((workflow / "workflow.json").read_text())["steps"]}
    if steps.intersection({"proof-gate", "proof-recheck", "verify-design", "verify-proof"}):
        if "design-review" not in steps:
            raise SystemExit("cannot renew proof approval without design-review")
        return "design-review"
    return failed_step


def check_routes(workflow):
    """Rejections must reach design-revision, never the initial designer again."""
    graph = json.loads((workflow / "workflow.json").read_text())
    if any(edge["toStepId"] == "design" for step in graph["steps"] for edge in step.get("transitions", [])):
        raise SystemExit("workflow routes back to the initial design; use design-revision")


def run(name, definitions, log, *extra):
    check_routes(Path(definitions) / name)
    print("Riela", name, *extra, "log", log, flush=True)
    with log.open("x") as output:
        return subprocess.run(["riela", "workflow", "run", name, "--workflow-definition-dir",
                               str(definitions), "--output", "jsonl", *extra],
                              stdout=output, stderr=subprocess.STDOUT).returncode


def records(log):
    with log.open() as stream:
        for line in stream:
            try:
                event = json.loads(line)
            except json.JSONDecodeError:
                continue
            if isinstance(event, dict):
                yield event


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("workflow")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--refactor", action="store_true",
                      help="Use Terra medium for a small optimization of existing code")
    mode.add_argument("--sonnet-first", action="store_true", help="Try the original workflow with one quota retry")
    mode.add_argument("--watch", type=int, help="PID of the existing Riela JSONL writer")
    parser.add_argument("--log", type=Path)
    args = parser.parse_args()
    name = args.workflow
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", name):
        parser.error("invalid workflow name")
    defs = Path(".riela/workflows")
    root = raven_home.output_dir()
    root.mkdir(exist_ok=True)
    if args.watch:
        log = args.log
        if args.watch <= 1 or not log or not log.is_file():
            parser.error("watch requires a writer PID and existing --log")
        stamp = log.stat().st_ino
        while True:
            try:
                os.kill(args.watch, 0)
            except ProcessLookupError:
                break
            time.sleep(10)
        if log.stat().st_ino != stamp:
            raise SystemExit("log replaced")
        last = {}
        for last in records(log):
            pass
        code = 0 if last.get("status") == "completed" else 1
    else:
        log = args.log or Path(tempfile.mkdtemp(dir=root, prefix=name + ".")) / "run.jsonl"
        if args.refactor:
            overlay = Path(tempfile.mkdtemp(dir=root, prefix=name + "-refactor."))
            prepare_refactor(defs / name, overlay / name)
            return run(name, overlay, log)
        if not args.sonnet_first:
            source = defs / name
            for step in ("implement", "test"):
                node = source / "nodes" / f"node-{step}.json"
                if node.exists() and sonnet(json.loads(node.read_text())):
                    overlay = Path(tempfile.mkdtemp(dir=root, prefix=name + "-ember."))
                    if not prepare(source, overlay / name, step):
                        raise SystemExit("workflow changed while preparing Ember")
                    defs = overlay
                    break
            return run(name, defs, log)
        code = run(name, defs, log)
    failure = quota_failure(records(log), name)
    if not failure:
        return code
    session, step = failure
    if not re.fullmatch(re.escape(name) + r"-session-\d+", session):
        raise SystemExit("unexpected session ID")
    retry = root / (session + "-terra")
    retry.mkdir()  # atomic claim, even if two monitors observed the same failed session
    if not prepare(defs / name, retry / name, step):
        raise SystemExit("failed node is not pinned to Sonnet")
    print(session, "Sonnet quota exhausted, switching to", IMPLEMENTER, flush=True)
    entry = retry_entry(retry / name, step)
    return run(name, retry, retry / "run.jsonl", "--entry-step", entry)


if __name__ == "__main__":
    raise SystemExit(main())
