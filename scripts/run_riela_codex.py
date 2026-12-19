"""Run prepared bundles from ROOT/definitions using a JSON map of workflow names to checkouts."""
import argparse
import concurrent.futures
from collections import deque
import fcntl
import json
import os
import re
import shutil
import sys
from pathlib import Path
import subprocess
import tempfile
import time

from riela_recovery import next_entry, session

from odin_paths import build_dir
from riela_codex import SCRATCH, worker_models, write


def scratch(checkout):
    # Codex rejects writable roots with symlink components, including TMPDIR.
    root = build_dir(checkout).resolve(strict=True)
    return tempfile.TemporaryDirectory(dir=root, prefix='run.')


def verification_bundle(bundle, cwd, job, env):
    """Expose only the checkout's configured external Raven output to test writers."""
    link = cwd / '.raven'
    if not link.is_symlink():
        return bundle
    project = Path(__file__).resolve().parents[1]
    python = [sys.executable] if sys.version_info >= (3, 11) else ['mise', 'exec', '--', 'python']
    dest = subprocess.check_output(
        [*python, '-B', 'cli/build_paths.py', '--project', str(cwd), '--print-path'],
        cwd=project, env=env, text=True, timeout=60).rstrip('\n')
    output = link.resolve(strict=True)
    if not output.is_dir() or output != Path(dest):
        raise ValueError('unexpected Raven output for checkout')
    if output.is_relative_to(cwd):
        return bundle
    copy = job / 'definitions' / bundle.name
    shutil.copytree(bundle, copy)
    graph = json.loads((copy / 'workflow.json').read_text())
    for item in graph['nodes']:
        if item['id'] not in ('implement', 'optimize', 'test'):
            continue
        path = copy / item['nodeFile']
        node = json.loads(path.read_text())
        if node.get('agentSandbox') != 'workspace-write':
            continue
        args = node.setdefault('variables', {}).setdefault('codexAdditionalArgs', [])
        args.extend(['--add-dir', str(output)])
        write(path, node)
    check_models(copy)
    return copy


def prepare_dependencies(cwd, env):
    """Initialize missing submodules, preserving any locally selected revision."""
    def git(*args):
        return subprocess.check_output(['git', 'submodule', *args], cwd=cwd, env=env,
                                       text=True, timeout=1800)

    if not (cwd / '.gitmodules').is_file():
        return
    status = git('status', '--recursive').splitlines()
    different = [line for line in status if not line.startswith((' ', '-'))]
    if different:
        raise ValueError(f'submodule revision differs from index: {different}')
    if any(line.startswith('-') for line in status):
        # Explicit checkout overrides a stale local submodule.<name>.update=none.
        git('update', '--init', '--checkout', '--recursive')
        remaining = [line for line in git('status', '--recursive').splitlines()
                     if not line.startswith(' ')]
        if remaining:
            raise ValueError(f'incomplete submodules: {remaining}')


def check_models(bundle):
    graph = json.loads((bundle / 'workflow.json').read_text())
    if graph['workflowId'] != bundle.name or graph['entryStepId'] != 'design':
        raise ValueError('not a design-first workflow')
    assigned = {}
    for item in graph['nodes']:
        path = (bundle / item['nodeFile']).resolve(strict=True)
        if not path.is_relative_to(bundle.resolve()):
            raise ValueError('foreign node file')
        node = json.loads(path.read_text())
        if node.get('nodeType') == 'command':
            continue
        if node.get('executionBackend') != 'codex-agent' or node['id'] != item['id']:
            raise ValueError('unexpected worker')
        if node.get('effort') != 'medium':
            raise ValueError('expected medium reasoning effort')
        assigned[node['id']] = node['model']
    steps = {step['id']: step for step in graph['steps']}
    if assigned != worker_models(steps):
        raise ValueError('unexpected model assignment')
    gates = [('design-review', 'approved', 'proof-gate' if 'proof-gate' in steps else 'implement', 'design-revision'),
             ('review', 'approved', 'accepted', 'implement'),
             ('verify', 'passed', 'review', 'implement')]
    if 'proof-gate' in steps:
        gates.extend([('proof-gate', 'passed', 'implement', 'design-review'),
                      ('proof-recheck', 'passed', 'verify', 'design-review')])
    if 'prove' in steps:
        gates.append(('prove', 'passed', 'design-review', 'design-revision'))
    if 'optimize' in steps and steps['optimize']['transitions'] != [{'toStepId': 'test'}]:
        raise ValueError('unexpected optimize route')
    for step, successor in [('design', 'prove' if 'prove' in steps else 'design-review'),
                            ('design-revision', 'prove' if 'prove' in steps else 'design-review'),
                            ('implement', 'optimize' if 'optimize' in steps else 'test'),
                            ('test', 'proof-recheck' if 'proof-recheck' in steps else 'verify')]:
        if steps[step]['transitions'] != [{'toStepId': successor}]:
            raise ValueError(f'unexpected {step} route')
    if steps['accepted'].get('transitions') or any(s['nodeId'] != s['id'] for s in graph['steps']):
        raise ValueError('unexpected step binding or terminal route')
    for name, label, accept, retry in gates:
        routes = steps[name]['transitions']
        if [(t.get('label'), t['toStepId']) for t in routes] != [(label, accept), (f'!({label})', retry)]:
            raise ValueError(f'unexpected {name} gate')


def confirm_acceptance(name, log):
    """Require both successful command routing and the final explicit review decision."""
    with log.open() as stream:
        events = (json.loads(line) for line in stream if line.strip())
        tail = deque((e for e in events if e.get('type') != 'backend_event'), maxlen=12)
    if len(tail) < 2:
        raise ValueError('incomplete run log')
    final = tail.pop()
    end = tail.pop()
    result = final.get('result') or {}
    session = result.get('session') or {}
    sid = end.get('sessionId')
    if (not sid or final.get('type') != 'run_result' or end.get('type') != 'session_completed'
            or session.get('sessionId') != sid or session.get('currentStepId') != 'accepted'
            or end.get('currentStepId') != 'accepted'
            or any(e.get('workflowId') != name or e.get('status') != 'completed'
                   or e.get('exitCode') != 0 for e in (end, result))
            or (result.get('rootOutput') or {}).get('accepted') is not True):
        raise ValueError('missing successful terminal approval')
    routes = [(e.get('stepId'), e.get('currentStepId')) for e in tail
              if e.get('type') == 'step_completed' and e.get('sessionId') == sid
              and e.get('workflowId') == name]
    if routes[-3:] != [('verify', 'review'), ('review', 'accepted'), ('accepted', 'accepted')]:
        raise ValueError('missing verification or review transition')


def design_entry(bundle, cwd):
    """Reuse an existing design even when the next session has a new log root."""
    graph = json.loads((bundle / 'workflow.json').read_text())
    node = next(n for n in graph['nodes'] if n['id'] == 'design')
    spec = json.loads((bundle / node['nodeFile']).read_text())
    prompt = (bundle / spec['promptTemplateFile']).read_text()
    paths = {Path(base) / bundle.name.replace('-', '_') for base in ('odin', 'tests', 'text')}
    paths.add(Path('docs') / bundle.name)
    for directory in re.findall(r'(?<![\w./-])((?:odin|tests|text|docs)/[\w/-]+)', prompt):
        paths.add(Path(directory).parent if directory.endswith('/design') else Path(directory))
    # Some Gekko prompts delegate the feature directory to the local verifier.
    readme = bundle / 'README.md'
    if readme.is_file():
        for folder in re.findall(r'(?<![\w./-])([\w-]+(?:/[\w-]+)*)/check\.py\b', readme.read_text()):
            paths.add(Path(folder))
    for folder in paths:
        design = cwd / folder / 'design.md'
        if design.is_file() and design.stat().st_size:
            return 'design-revision'
    return 'design'


def job_environment(cwd, job, temp):
    # mise writes task-sources even if the task itself only writes to .raven.
    return dict(os.environ, TMPDIR=temp, TMP=temp, TEMP=temp,
                MISE_STATE_DIR=str(Path(temp) / 'mise-state'),
                RIELA_VERIFICATION_DIR=str((job / 'verification').resolve()),
                MISE_TRUSTED_CONFIG_PATHS=str(cwd), MISE_JOBS='1')


def retry_definitions(definitions, name, attempt):
    """Refresh scratch guidance for jobs generated before recovery support."""
    source = definitions / name
    check_models(source)
    dest = attempt / 'source' / name
    if any(p.is_symlink() for p in source.rglob('*')):
        raise ValueError('aliased recovery bundle')
    shutil.copytree(source, dest)
    graph = json.loads((dest / 'workflow.json').read_text())
    for item in graph['nodes']:
        node = json.loads((dest / item['nodeFile']).read_text())
        if node.get('executionBackend') != 'codex-agent':
            continue
        prompt = (dest / node['promptTemplateFile']).resolve(strict=True)
        if not prompt.is_relative_to(dest.resolve()):
            raise ValueError('foreign recovery prompt')
        text = prompt.read_text()
        if SCRATCH not in text:
            prompt.write_text(text + '\n' + SCRATCH + '\n')
    return dest.parent


def launch(definitions, name, cwd, job, entry, lock):
    with scratch(cwd) as temp:
        env = job_environment(cwd, job, temp)
        prepare_dependencies(cwd, env)
        definitions = verification_bundle(definitions / name, cwd, job, env).parent
        cmd = ['riela', 'workflow', 'validate', name, '--workflow-definition-dir', str(definitions)]
        validation = subprocess.run(cmd + ['--output', 'json'], cwd=cwd, env=env,
                                    capture_output=True, text=True, timeout=180)
        (job / 'validation').write_text(validation.stdout + validation.stderr)
        if validation.returncode or not json.loads(validation.stdout)['valid']:
            raise ValueError(f'invalid workflow {name}')
        cmd[2] = 'run'
        cmd.extend(['--entry-step', entry])
        with (job / 'run.jsonl').open('x') as out, (job / 'stderr').open('w') as err:
            child = subprocess.Popen(cmd + ['--max-steps', '800', '--max-loop-iterations', '200',
                                            '--output', 'jsonl'], cwd=cwd, env=env, stdout=out, stderr=err, pass_fds=(lock.fileno(),))
            (job / 'pid').write_text(str(child.pid))
            print('started', name, child.pid, flush=True)
            code = child.wait()
        (job / 'exit').write_text(str(code))


def accepted(name, attempt):
    result = attempt / 'exit'
    if not result.exists() or result.read_text().strip() != '0':
        return False
    try:
        confirm_acceptance(name, attempt / 'run.jsonl')
    except ValueError:
        return False
    return True


def run(root, name, checkout, follow=False):
    if not name or name in ('.', '..') or Path(name).name != name:
        raise ValueError('invalid workflow name')
    cwd = Path(checkout).resolve(strict=True)
    definitions = root / 'definitions'
    check_models(definitions / name)
    job = root / name
    job.mkdir(exist_ok=True)
    with (job / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | (0 if follow else fcntl.LOCK_NB))
        logs = [p for p in (job / 'run.jsonl', *job.glob('retry.*/run.jsonl')) if p.is_file()]
        if follow:
            if not logs:
                raise ValueError('no previous run to follow')
            attempt = max(logs, key=lambda p: p.stat().st_mtime_ns).parent
            session(name, attempt, cwd)  # reject a manifest for a different checkout
        else:
            if logs:
                raise FileExistsError('run exists, use --follow-existing')
            attempt = job
            launch(definitions, name, cwd, attempt, design_entry(definitions / name, cwd), lock)
        delay = 15
        while not accepted(name, attempt):
            with scratch(cwd) as temp:
                entry = next_entry(name, attempt, cwd, job_environment(cwd, attempt, temp))
            print('retry', name, entry, 'after', attempt, flush=True)
            time.sleep(delay)
            delay = min(300, delay * 2)
            attempt = Path(tempfile.mkdtemp(prefix='retry.', dir=job))
            launch(retry_definitions(definitions, name, attempt), name, cwd, attempt, entry, lock)
        print('accepted', name, attempt, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('manifest', type=Path)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--follow-existing', action='store_true',
                        help='wait for an existing runner and reconcile its last attempt')
    args = parser.parse_args()
    root = args.manifest.resolve().parent
    jobs = json.loads(args.manifest.read_text())
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        results = [pool.submit(run, root, name, path, args.follow_existing) for name, path in jobs.items()]
        for result in results:
            result.result()


if __name__ == '__main__':
    main()
