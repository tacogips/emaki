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

import raven_home
from riela_recovery import next_entry, session

from odin_paths import build_dir, logical_build_dir
from riela_codex import (PROVIDERS, ROLES, WRITE_ROLES, check_arguments, check_models, check_receipt,
                         checked_input, ignore_bundle_artifacts, inline_bundle_readme, normalize_roles,
                         normalize_scratch, receipt_required, receipt_skip, write)


def scratch(checkout):
    # Codex rejects writable roots with symlink components, including TMPDIR.
    root = build_dir(checkout).resolve(strict=True)
    return tempfile.TemporaryDirectory(dir=root, prefix='run.')


def printable(value):
    """Escape control characters so a name or path cannot forge a status line."""
    return re.sub(r'[\x00-\x1f\x7f-\x9f  ]', lambda m: '\\x%02x' % ord(m.group()) if ord(m.group()) < 256
                  else '\\u%04x' % ord(m.group()), str(value))


def job_identity(name, temp, checkout):
    """Describe the workflow and this attempt's scratch through the configured build root spelling.

    Only the supplied workflow name and the scratch basename are used. The
    logical directory must be the same directory as the scratch before it is
    reported, so a resolved physical spelling never appears.
    """
    scratch_dir = Path(temp)
    try:
        logical = logical_build_dir(checkout) / scratch_dir.name
        if not os.path.samestat(os.stat(logical), os.stat(scratch_dir)):
            raise OSError('scratch identity mismatch')
        where = str(logical)
    except OSError:
        where = '(unavailable)'
    return f'job {printable(name)} scratch {printable(where)}'


def attempt_ref(job, attempt):
    """Name an attempt relative to its workflow directory."""
    return 'initial' if Path(attempt) == Path(job) else printable(Path(attempt).name)


def verification_bundle(bundle, cwd, job, env):
    """Prepare configured Raven output and validate every sandbox grant."""
    project = Path(__file__).resolve().parents[1]
    python = [sys.executable] if sys.version_info >= (3, 11) else ['mise', 'exec', '--', 'python']
    config = cwd / 'mise.toml'
    managed = False
    if config.is_file():
        probe = 'import sys,tomllib; print("builds:prepare" in tomllib.load(open(sys.argv[1], "rb")).get("tasks", {}))'
        managed = subprocess.check_output([*python, '-c', probe, str(config)], cwd=project, env=env, text=True, stdin=subprocess.DEVNULL).strip() == 'True'
    link = cwd / '.raven'
    output = None
    if managed or link.is_symlink():
        expected = raven_home.configured_dir(cwd, env)
        def check(path, dest):
            if path.is_symlink():
                try:
                    valid = path.resolve(strict=True) == dest and path.is_dir()
                except (OSError, RuntimeError):
                    valid = False
                if not valid:
                    raise ValueError(f'Raven output conflict: {path}; expected {dest}. Inspect configuration and reconcile existing output when idle.')
            elif path.exists():
                raise ValueError(f'Raven output conflict: {path}; expected {dest}. Inspect configuration and reconcile existing output when idle.')
        if managed:
            check(link, expected)
            check(cwd / '_apalache-out', expected / '_apalache-out')
            if expected.is_symlink() or (expected.exists() and not expected.is_dir()):
                raise ValueError(f'Raven output conflict: {expected}; expected a real directory at {expected}. Inspect configuration and reconcile existing output when idle.')
            child_dest = expected / '_apalache-out'
            if child_dest.is_symlink() or (child_dest.exists() and not child_dest.is_dir()):
                raise ValueError(f'Raven output conflict: {child_dest}; expected a real directory at {child_dest}. Inspect configuration and reconcile existing output when idle.')
            ignore = cwd / '.gitignore'
            legacy = link.is_symlink() or (ignore.is_file() and '.raven' in ignore.read_text().splitlines())
            if legacy:
                subprocess.run(
                    [raven_home.raven(cwd), 'builds', 'prepare', '--project', cwd],
                    env=env, check=True, timeout=1800, stdin=subprocess.DEVNULL,
                )
                check(link, expected)
                check(cwd / '_apalache-out', expected / '_apalache-out')
                if not link.is_symlink() or not (cwd / '_apalache-out').is_symlink():
                    raise ValueError('Raven setup did not create required links')
            elif raven_home.output_dir(cwd, env) != expected:
                raise ValueError('Raven output changed during setup')
        else:
            check(link, expected)
        if not expected.is_relative_to(cwd):
            output = expected
    graph = json.loads(checked_input(bundle, 'workflow.json').read_text())
    for item in graph['nodes']:
        path = checked_input(bundle, item['nodeFile']).resolve(strict=True)
        if not path.is_relative_to(bundle.resolve()):
            raise ValueError('foreign node file')
        node = json.loads(path.read_text())
        if node.get('nodeType') == 'command':
            continue
        # The matching Riela 0.3.15 key for this node's own backend is the only one permitted.
        role = ROLES.get(item['id'])
        if role is None or node.get('executionBackend') != role[1]:
            raise ValueError(f"{item['id']}: unexpected worker backend")
        key = PROVIDERS[role[1]]
        variables = node.get('variables', {})
        if not isinstance(variables, dict) or any(
                k.endswith('AdditionalArgs') and k != key for k in variables):
            raise ValueError(f"{item['id']}: foreign provider argument key")
        args = variables.get(key, [])
        eligible = item['id'] in WRITE_ROLES and node.get('agentSandbox') == 'workspace-write'
        # Validate every argument and both --add-dir forms before deduplicating.
        grants = check_arguments(item['id'], args, eligible)
        if any(operand != str(output) for operand in grants) or (grants and output is None):
            raise ValueError(f"{item['id']}: invalid --add-dir {grants[0]}")
        result = []
        i = 0
        while i < len(args):
            if args[i] == '--add-dir':
                i += 1
            elif not args[i].startswith('--add-dir='):
                result.append(args[i])
            i += 1
        if eligible and output is not None:
            result.extend(['--add-dir', str(output)])
        if result != args:
            node.setdefault('variables', {})[key] = result
            write(path, node)
    check_models(bundle)
    return bundle


def prepare_dependencies(cwd, env):
    """Initialize missing submodules, preserving any locally selected revision."""
    def git(*args):
        return subprocess.check_output(['git', 'submodule', *args], cwd=cwd, env=env,
                                       text=True, timeout=1800, stdin=subprocess.DEVNULL)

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


def confirm_acceptance(name, log, checkout=None, receipts=None):
    """Require successful command routing, the final explicit review decision and, for
    receipt workflows, a passing receipt bound to the exact current source."""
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
            or (result.get('rootOutput') or {}).get('accepted') is not True
            or 'loopGuardOutcome' in result['rootOutput']):
        raise ValueError('missing successful terminal approval')
    routes = [(e.get('stepId'), e.get('currentStepId')) for e in tail
              if e.get('type') == 'step_completed' and e.get('sessionId') == sid
              and e.get('workflowId') == name]
    if routes[-3:] != [('verify', 'review'), ('review', 'accepted'), ('accepted', 'accepted')]:
        raise ValueError('missing verification or review transition')
    if receipts is not None or receipt_required(name):
        if checkout is None or receipts is None:
            raise ValueError('missing verification receipt')
        try:
            check_receipt(receipts, name, checkout, receipt_skip(name))
        except (OSError, RuntimeError) as error:
            raise ValueError(f'unverifiable receipt: {error}')


def design_entry(bundle, cwd):
    """Reuse an existing design even when the next session has a new log root."""
    graph = json.loads(checked_input(bundle, 'workflow.json').read_text())
    node = next(n for n in graph['nodes'] if n['id'] == 'design')
    spec = json.loads(checked_input(bundle, node['nodeFile']).read_text())
    prompt = checked_input(bundle, spec['promptTemplateFile']).read_text()
    paths = {Path(base) / bundle.name.replace('-', '_') for base in ('odin', 'tests', 'text')}
    paths.add(Path('docs') / bundle.name)
    for directory in re.findall(r'(?<![\w./-])((?:odin|tests|text|docs)/[\w/-]+)', prompt):
        paths.add(Path(directory).parent if directory.endswith('/design') else Path(directory))
    # Some Gekko prompts delegate the feature directory to the local verifier.
    readme = checked_input(bundle, 'README.md')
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


def checked_definitions(bundle):
    """Apply check_models, naming the regeneration step when the definitions predate the current roles."""
    try:
        check_models(bundle)
    except (ValueError, KeyError, TypeError, OSError) as error:
        raise ValueError(f'stale or invalid definitions for {bundle.name}: {error}. Regenerate them with '
                         'scripts/riela_codex.py or scripts/riela_codex_followup.py and start a new job.') from error


def retry_definitions(definitions, name, attempt):
    """Refresh scratch and role guidance for jobs generated before recovery support."""
    source = definitions / name
    if source.is_symlink():
        raise ValueError(f'symlink bundle root: {source}')
    checked_definitions(source)
    dest = attempt / 'source' / name
    shutil.copytree(source, dest, ignore=ignore_bundle_artifacts)
    checked_definitions(dest)
    readme = dest / 'README.md'
    if readme.is_file():
        readme.write_text(normalize_roles(normalize_scratch(readme.read_text()), legacy_names=False))
    graph = json.loads((dest / 'workflow.json').read_text())
    for item in graph['nodes']:
        node = json.loads((dest / item['nodeFile']).read_text())
        if node.get('executionBackend') not in PROVIDERS:
            continue
        prompt = (dest / node['promptTemplateFile']).resolve(strict=True)
        if not prompt.is_relative_to(dest.resolve()):
            raise ValueError('foreign recovery prompt')
        text = prompt.read_text()
        prompt.write_text(normalize_scratch(inline_bundle_readme(normalize_roles(text, legacy_names=False), dest)))
    return dest.parent


def has_proof(bundle):
    graph = json.loads(checked_input(bundle, 'workflow.json').read_text())
    return any(step['id'] in ('prove', 'proof-gate') for step in graph['steps'])


def launch(definitions, name, cwd, job, entry, lock):
    with scratch(cwd) as temp:
        env = job_environment(cwd, job, temp)
        identity = job_identity(name, temp, cwd)
        try:
            print(identity, flush=True)
        except OSError:
            pass  # the identity is also recorded in the attempt evidence
        prepare_dependencies(cwd, env)
        definitions = retry_definitions(definitions, name, Path(temp))
        definitions = verification_bundle(definitions / name, cwd, job, env).parent
        cmd = ['riela', 'workflow', 'validate', name, '--workflow-definition-dir', str(definitions)]
        try:
            validation = subprocess.run(cmd + ['--output', 'json'], cwd=cwd, env=env,
                                        capture_output=True, text=True, timeout=180,
                                        stdin=subprocess.DEVNULL)
        except subprocess.TimeoutExpired as exc:
            def decoded(value):
                return value.decode(errors='replace') if isinstance(value, bytes) else (value or '')
            with (job / 'validation').open('x') as transcript:
                transcript.write(decoded(exc.stdout) + decoded(exc.stderr))
                transcript.write('\nValidation timed out after 180 seconds.\n')
            raise
        with (job / 'validation').open('x') as transcript:
            transcript.write(validation.stdout + validation.stderr)
            transcript.write(f'\nValidation exit status: {validation.returncode}\n')
        if validation.returncode or not json.loads(validation.stdout)['valid']:
            raise ValueError(f'invalid workflow {name}')
        cmd[2] = 'run'
        cmd.extend(['--entry-step', entry])
        out = (job / 'run.jsonl').open('x')
        try:
            err = (job / 'stderr').open('x')
        except BaseException:
            out.close()
            (job / 'run.jsonl').unlink()
            raise
        with out, err:
            # A step budget must never route an unapproved change directly to accepted.
            try:
                child = subprocess.Popen(cmd + ['--disable-default-loop-guard',
                                                '--max-steps', '800', '--max-loop-iterations', '200',
                                                '--output', 'jsonl'], cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=out, stderr=err, pass_fds=(lock.fileno(),))
            except BaseException as exc:
                try:
                    err.write(f'Worker startup failed: {exc}\n')
                    err.flush()
                finally:
                    (job / 'run.jsonl').unlink()
                raise
            error = None
            try:
                (job / 'pid').write_text(str(child.pid))
                print('started', name, child.pid, flush=True)
            except BaseException as exc:
                error = exc
            finally:
                while True:
                    try:
                        code = child.wait()
                        break
                    except BaseException as exc:
                        if error is None:
                            error = exc
        (job / 'exit').write_text(str(code))
        (job / 'evidence').write_text(f'exit: {code}\nrun.jsonl: run.jsonl\nstderr: stderr\n{identity}\n')
        if error is not None:
            raise error



def accepted(name, attempt, checkout=None):
    result = attempt / 'exit'
    if not result.exists() or result.read_text().strip() != '0':
        return False
    try:
        confirm_acceptance(name, attempt / 'run.jsonl', checkout, attempt / 'verification')
    except (ValueError, OSError):
        return False
    return True


def run(root, name, checkout, follow=False):
    if not name or name in ('.', '..') or Path(name).name != name:
        raise ValueError('invalid workflow name')
    cwd = Path(checkout).resolve(strict=True)
    definitions = root / 'definitions'
    checked_definitions(definitions / name)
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
            attempt = (Path(tempfile.mkdtemp(prefix='retry.', dir=job))
                       if (job / 'validation').exists() else job)
            launch(definitions, name, cwd, attempt, design_entry(definitions / name, cwd), lock)
        delay = 15
        while not accepted(name, attempt, cwd):
            with scratch(cwd) as temp:
                entry = next_entry(name, attempt, cwd, job_environment(cwd, attempt, temp),
                                   proof=has_proof(definitions / name))
            print('retry', printable(name), entry, 'after', attempt_ref(job, attempt), flush=True)
            time.sleep(delay)
            delay = min(300, delay * 2)
            attempt = Path(tempfile.mkdtemp(prefix='retry.', dir=job))
            launch(definitions, name, cwd, attempt, entry, lock)
        print('accepted', printable(name), attempt_ref(job, attempt), flush=True)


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
