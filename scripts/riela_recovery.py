"""Inspect the original local Riela session before starting another writer."""
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import time


def session(name, attempt, cwd):
    log = attempt / 'run.jsonl'
    with log.open('rb') as records:
        start = records.readline()
        context = records.readline()
    if not start and (attempt / 'exit').exists():
        return None  # launcher reaped the child before Riela emitted a session
    try:
        first = json.loads(start)
    except (UnicodeError, json.JSONDecodeError):
        # Only the launcher can attest that the writer actually exited.
        if not start.endswith(b'\n') and (attempt / 'exit').is_file():
            return None
        raise
    sid = first.get('sessionId')
    if (first.get('type') != 'session_started' or first.get('workflowId') != name
            or not isinstance(sid, str) or not re.fullmatch(re.escape(name) + r'-session-[0-9]+', sid)):
        raise ValueError('unbound Riela session')
    if context and context.endswith(b'\n'):
        event = json.loads(context)
        if event.get('type') == 'run_context' and (
                event.get('sessionId') != sid or event.get('workflowName') != name or
                Path(event['sessionStore']).resolve() != (cwd / '.riela/sessions').resolve()):
            raise ValueError('wrong session checkout')
    return sid


def inspect(name, sid, cwd, env):
    # SessionExecutionLockRegistry uses flock. A leftover file is not a live owner.
    path = cwd / '.riela/sessions/runtime-records/execution-locks' / (sid + '.lock')
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except FileNotFoundError:
        return 'unknown', None
    with os.fdopen(fd, 'rb') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return 'owned', None
        try:
            cmd = ['riela', 'session', 'status', sid, '--output', 'json']
            record = json.loads(subprocess.check_output(cmd, cwd=cwd, env=env, timeout=60,
                                                 stdin=subprocess.DEVNULL))
        except (OSError, ValueError, subprocess.SubprocessError):
            return 'unknown', None
        if record.get('sessionId') != sid or record.get('workflowName') != name:
            raise ValueError('session status identity mismatch')
        return record.get('status'), record.get('currentStepId')


def next_entry(name, attempt, cwd, env, proof=False):
    """Choose the re-entry step. Never Astra: an interrupted job re-enters through Sonnet revision
    or Neon review. Workflows with proof gates rebuild their session-bound prerequisites from revision."""
    sid = session(name, attempt, cwd)
    if sid is None:
        return 'design-revision'
    delay, previous = 5, None
    while True:
        status, step = inspect(name, sid, cwd, env)
        if status == 'cancelled':
            raise RuntimeError(f'{sid} cancelled')
        if status in ('failed', 'completed') or (
                status in ('created', 'running') and previous == (status, step)):
            # Re-establish approval in the new session. Do not repeat Astra.
            return ('design-revision' if proof or step in (None, 'design', 'design-revision', 'prove')
                    else 'design-review')
        previous = status, step
        print('waiting', sid, status, step, flush=True)
        time.sleep(delay)
        delay = min(60, delay * 2)
