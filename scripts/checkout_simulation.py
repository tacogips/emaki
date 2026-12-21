"""Validation helpers for checkout-owned Raven simulation traces."""
import os
import json
import tempfile
from pathlib import Path
import re
import subprocess

MAX_LOG_BYTES = 16 * 1024 * 1024
OUTPUT_EDGE_CHARS = 8192


def clip_output(text, edge_chars=OUTPUT_EDGE_CHARS):
    """Keep the first and last edge_chars characters of over-long command output."""
    if len(text) > 2 * edge_chars:
        return text[:edge_chars] + "\n[output truncated]\n" + text[-edge_chars:]
    return text


def append_capped_log(path, text, max_bytes=MAX_LOG_BYTES):
    """Echo text, then append it plus a newline unless that would exceed max_bytes UTF-8 bytes."""
    print(text, flush=True)
    data = (text + "\n").encode("utf-8")
    if Path(path).stat().st_size + len(data) > max_bytes:
        raise SystemExit("command log exceeded 16 MiB; evidence incomplete")
    with Path(path).open("ab") as f:
        f.write(data)


def prepared_home(root):
    root = Path(root)
    result = subprocess.run([str(root / '.raven/raven'), 'home'], cwd=root,
                            capture_output=True, text=True, timeout=30, check=True)
    lines = result.stdout.splitlines()
    if len(lines) != 1 or not lines[0] or not Path(lines[0]).is_absolute():
        raise ValueError('invalid Raven home report')
    home = Path(lines[0])
    if not home.is_dir() or not home.samefile(root / '.raven'):
        raise ValueError('Raven home does not match checkout')
    return home


def reported_traces(stdout, home, run_dir, seed, count):
    """Validate only the trace inventory named by this invocation's report."""
    if len(stdout.encode('utf-8')) > 4096:
        raise ValueError('simulation report too long')
    run_dir = Path(run_dir)
    home = Path(home)
    if not re.fullmatch(r'run\.[0-9a-f]{16}', run_dir.name) or run_dir.is_symlink():
        raise ValueError('invalid managed run')
    if not run_dir.is_dir() or not run_dir.parent.samefile(home):
        raise ValueError('managed run outside Raven home')
    reports = [line for line in stdout.splitlines() if line.startswith('ITF directory ')]
    pattern = (r'ITF directory \.raven/' + re.escape(run_dir.name) +
               r'/(traces\.[A-Za-z0-9_-]+) \(seed ' + re.escape(str(seed)) + r'\)')
    if len(reports) != 1 or not (match := re.fullmatch(pattern, reports[0])):
        raise ValueError('invalid simulation report')
    directory = run_dir / match.group(1)
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError('invalid trace directory')
    names = set()
    with os.scandir(directory) as entries:
        for entry in entries:
            if len(names) >= count or not entry.is_file(follow_symlinks=False):
                raise ValueError('invalid trace inventory')
            names.add(entry.name)
    expected = {f'{i}.itf.json' for i in range(count)}
    if names != expected:
        raise ValueError('incomplete trace inventory')
    return sorted(directory / name for name in names)


def managed_entry(root, argv, prefix="gate-", *, emit_verdict=False):
    """Finalize evidence only after Raven has completed its managed cleanup."""
    root = Path(root)
    home = prepared_home(root)
    evidence = Path(tempfile.mkdtemp(prefix=prefix, dir=home)).resolve()
    log = evidence / "commands.log"
    log.touch()
    env = {**os.environ, 'EMAKI_GATE_MANAGED': '1', 'EMAKI_GATE_EVIDENCE': str(evidence)}
    for key in ('RAVEN_QUINT_KEEP_ALL', 'RAVEN_KEEP_TEST_SCRATCH', 'RAVEN_RUN_DIR'):
        env.pop(key, None)
    status = 1
    error = None
    try:
        status = subprocess.run([str(root / '.raven/raven'), 'builds', 'run', '--', *argv],
                                cwd=root, env=env).returncode
    except (OSError, subprocess.SubprocessError) as exc:
        error = str(exc)
    marker = evidence / 'run-path'
    run = marker.read_text().strip() if marker.exists() else None
    manifest = {'status': 'complete' if status == 0 else 'incomplete',
                'exit_status': status, 'log': str(log),
                'retained_evidence': run if run and Path(run).exists() else None,
                'error': error}
    (evidence / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    if emit_verdict:
        verdict_file = evidence / 'verdict.json'
        verdict = json.loads(verdict_file.read_text()) if verdict_file.exists() else {
            'status': 'incomplete', 'passed': [], 'pending': [], 'skipped': [],
            'log': str(log), 'commands': 0}
        verdict.update(exit_status=status, retained_evidence=manifest['retained_evidence'], error=error)
        if status != 0:
            verdict['status'] = 'incomplete'
        line = json.dumps(verdict) + '\n'
        with log.open('a') as stream:
            stream.write(line)
        print(line, end='', flush=True)
    else:
        print('manifest ' + json.dumps(manifest), flush=True)
    return status
