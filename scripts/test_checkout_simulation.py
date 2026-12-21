"""Focused integration check for checkout-owned Raven simulation scratch."""
import json
import io
from contextlib import redirect_stdout
import os
import secrets
from pathlib import Path
import subprocess
import sys
import tempfile
from unittest.mock import patch

from checkout_simulation import managed_entry, prepared_home, reported_traces

ROOT = Path(__file__).resolve().parent.parent
RAVEN = ROOT / '.raven/raven'


def check_managed_environment():
    flags = {'RAVEN_KEEP_TEST_SCRATCH': '1', 'RAVEN_QUINT_KEEP_ALL': '1'}
    with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
        with patch.dict(os.environ, flags), patch('checkout_simulation.prepared_home', return_value=Path(directory)), \
                patch('checkout_simulation.subprocess.run') as run:
            run.return_value.returncode = 7
            assert managed_entry(ROOT, ['example']) == 7
            child_env = run.call_args.kwargs['env']
            assert all(key not in child_env for key in flags)
            assert all(os.environ[key] == value for key, value in flags.items())
            evidence = Path(child_env['EMAKI_GATE_EVIDENCE'])
            manifest = json.loads((evidence / 'manifest.json').read_text())
            assert manifest['status'] == 'incomplete' and manifest['exit_status'] == 7
            assert Path(manifest['log']).is_file()
            def document_run(*args, **kwargs):
                target = Path(kwargs['env']['EMAKI_GATE_EVIDENCE'])
                (target / 'verdict.json').write_text(json.dumps({
                    'status': 'complete', 'passed': ['quint'], 'pending': [],
                    'skipped': [], 'log': str(target / 'commands.log'), 'commands': 1}))
                return subprocess.CompletedProcess(args, 0)
            run.side_effect = document_run
            output = io.StringIO()
            with redirect_stdout(output):
                assert managed_entry(ROOT, ['example'], 'custom-', emit_verdict=True) == 0
            verdict = json.loads(output.getvalue())
            assert verdict['passed'] == ['quint'] and verdict['exit_status'] == 0
            assert Path(verdict['log']).read_text() == output.getvalue()
            run.side_effect = OSError('launch failed')
            assert managed_entry(ROOT, ['example']) == 1
            evidence = Path(run.call_args.kwargs['env']['EMAKI_GATE_EVIDENCE'])
            manifest = json.loads((evidence / 'manifest.json').read_text())
            assert manifest['status'] == 'incomplete' and manifest['error'] == 'launch failed'



def check_report_validation(home):
    with tempfile.TemporaryDirectory(prefix='run.', dir=home) as temporary:
        # Use Raven's exact run naming convention in a test-owned directory.
        run = Path(temporary).with_name('run.' + secrets.token_hex(8))
        if run.exists():
            raise RuntimeError('test run name already exists')
        Path(temporary).rename(run)
        try:
            directory = run / 'traces.test'
            directory.mkdir()
            trace = directory / '0.itf.json'
            trace.write_text('{}')
            report = f'ITF directory .raven/{run.name}/traces.test (seed 194)'
            assert reported_traces(report, home, run, '194', 1) == [trace]
            for invalid in ('', report + '\n' + report, report.replace('194', '195'),
                            report.replace('traces.test', '../escape'), 'x' * 4097 + report):
                try:
                    reported_traces(invalid, home, run, '194', 1)
                except ValueError:
                    pass
                else:
                    raise AssertionError('invalid report accepted')
            extra = directory / 'unexpected.itf.json'
            extra.write_text('{}')
            try:
                reported_traces(report, home, run, '194', 1)
            except ValueError:
                pass
            else:
                raise AssertionError('extra trace accepted')
            extra.unlink()
            trace.unlink()
            try:
                reported_traces(report, home, run, '194', 1)
            except ValueError:
                pass
            else:
                raise AssertionError('missing trace accepted')
            trace.symlink_to(directory)
            try:
                reported_traces(report, home, run, '194', 1)
            except ValueError:
                pass
            else:
                raise AssertionError('linked trace accepted')
            trace.unlink()
            directory.rename(run / 'real-traces')
            directory.symlink_to(run / 'real-traces', target_is_directory=True)
            try:
                reported_traces(report, home, run, '194', 1)
            except ValueError:
                pass
            else:
                raise AssertionError('linked trace directory accepted')
            directory.unlink()
            (run / 'real-traces').rename(directory)
        finally:
            directory.rmdir()
            run.rename(temporary)


def child(home, fail, producer_fail=False):
    assert 'RAVEN_KEEP_TEST_SCRATCH' not in os.environ
    assert 'RAVEN_QUINT_KEEP_ALL' not in os.environ
    run_dir = Path(os.environ['RAVEN_RUN_DIR'])
    # Check only paths derived from this invocation, so concurrent builds in
    # the shared build-root parent cannot affect the result.
    stray_roots = []
    for name in ('sim', 'itf'):
        cwd = run_dir / name
        cwd.mkdir()
        path = Path(subprocess.check_output([RAVEN, 'builds', 'path'], cwd=cwd,
                                            text=True, timeout=30).strip())
        assert path != home and not path.exists()
        stray_roots.append(path)
    (Path(os.environ['EMAKI_GATE_EVIDENCE']) / 'run-path').write_text(str(run_dir))
    print('CHECK_RUN=' + str(run_dir), flush=True)
    if producer_fail:
        proc = subprocess.run([RAVEN, 'quint', 'simulate', ROOT / 'odin/markup/markup.qnt',
                               'missing_invariant_for_regression', '2', '2', '194'],
                              cwd=ROOT, text=True, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=120)
        print(proc.stdout, end='', flush=True)
        print('PRODUCER_STATUS=' + str(proc.returncode), flush=True)
        assert all(not path.exists() for path in stray_roots)
        if proc.returncode == 0:
            raise AssertionError('invalid producer unexpectedly succeeded')
        raise SystemExit(proc.returncode)
    directories = []
    for seed in ('194', '195'):
        proc = subprocess.run([RAVEN, 'quint', 'simulate', ROOT / 'odin/markup/markup.qnt',
                               'safe', '2', '2', seed], cwd=ROOT, text=True,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120, check=True)
        traces = reported_traces(proc.stdout, home, run_dir, seed, 2)
        directories.append(traces[0].parent)
        for trace in traces:
            assert len(json.loads(trace.read_text())['states']) == 3
            print('CONSUMED=' + str(trace), flush=True)
        assert all(not path.exists() for path in stray_roots)
        if fail:
            raise RuntimeError('intentional consumer failure after decoding trace')
    assert directories[0] != directories[1]


def main():
    home = prepared_home(ROOT)
    if len(sys.argv) == 2 and sys.argv[1] in ('--child', '--fail-child', '--producer-fail-child'):
        child(home, sys.argv[1] == '--fail-child', sys.argv[1] == '--producer-fail-child')
        return
    if len(sys.argv) == 2 and sys.argv[1].startswith('--launch'):
        mode = {'--launch-fail': '--fail-child', '--launch-producer-fail': '--producer-fail-child'}.get(sys.argv[1], '--child')
        raise SystemExit(managed_entry(ROOT, [sys.executable, '-B', __file__, mode]))

    check_managed_environment()
    check_report_validation(home)
    with tempfile.TemporaryDirectory(prefix='checkout-test-', dir=home) as directory:
        marker = Path(directory) / 'sentinel'
        marker.write_text('keep')
        env = {**os.environ, 'RAVEN_KEEP_TEST_SCRATCH': '1', 'RAVEN_QUINT_KEEP_ALL': '1'}
        env.pop('EMAKI_GATE_MANAGED', None)
        for mode in ('--launch', '--launch-fail', '--launch-producer-fail'):
            proc = subprocess.run([sys.executable, '-B', __file__, mode], cwd=ROOT, env=env,
                                  text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
            print(proc.stdout, end='')
            runs = [Path(line.removeprefix('CHECK_RUN=')) for line in proc.stdout.splitlines()
                    if line.startswith('CHECK_RUN=')]
            consumed = [Path(line.removeprefix('CONSUMED=')) for line in proc.stdout.splitlines()
                        if line.startswith('CONSUMED=')]
            assert len(runs) == 1
            if mode == '--launch':
                assert proc.returncode == 0 and len(consumed) == 4
                assert len({p.parent for p in consumed}) == 2
                assert not runs[0].exists()
            elif mode == '--launch-fail':
                assert proc.returncode != 0 and 'intentional consumer failure' in proc.stdout
                assert len(consumed) == 2 and all(p.is_file() for p in consumed)
                assert all(p.is_relative_to(runs[0]) for p in consumed)
            else:
                assert proc.returncode != 0 and 'PRODUCER_STATUS=1' in proc.stdout
                assert not consumed and runs[0].is_dir()
            manifests = [json.loads(line.removeprefix('manifest ')) for line in proc.stdout.splitlines()
                         if line.startswith('manifest ')]
            assert len(manifests) == 1
            assert manifests[0]['retained_evidence'] == (str(runs[0]) if mode != '--launch' else None)
            assert Path(manifests[0]['log']).is_file()
            if mode != '--launch':
                assert Path(manifests[0]['retained_evidence']).is_dir()
            assert marker.read_text() == 'keep'


if __name__ == '__main__':
    main()
