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

import ast

from checkout_simulation import (MAX_LOG_BYTES, OUTPUT_EDGE_CHARS, append_capped_log, clip_output,
                                 managed_entry, prepared_home, reported_traces)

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


GATES = ('document_host', 'document_view', 'markup', 'element_host')
CAP_MESSAGE = 'command log exceeded 16 MiB; evidence incomplete'
TRUNCATED = '\n[output truncated]\n'


def check_clip_output():
    assert (MAX_LOG_BYTES, OUTPUT_EDGE_CHARS) == (16 * 1024 * 1024, 8192)
    limit = 2 * OUTPUT_EDGE_CHARS
    exact = 'a' * limit
    assert clip_output(exact) == exact and clip_output('') == ''
    over = 'a' * OUTPUT_EDGE_CHARS + 'b' + 'c' * OUTPUT_EDGE_CHARS
    assert len(over) == limit + 1
    assert clip_output(over) == 'a' * OUTPUT_EDGE_CHARS + TRUNCATED + 'c' * OUTPUT_EDGE_CHARS
    # The limit counts characters, not UTF-8 bytes.
    assert clip_output('é' * limit) == 'é' * limit
    assert clip_output('é' * (limit + 1)) == 'é' * OUTPUT_EDGE_CHARS + TRUNCATED + 'é' * OUTPUT_EDGE_CHARS
    assert clip_output('abcdefghij', 2) == 'ab' + TRUNCATED + 'ij'
    assert clip_output('abcd', 2) == 'abcd'


def expect_cap(call):
    try:
        call()
    except SystemExit as exc:
        assert str(exc) == CAP_MESSAGE
    else:
        raise AssertionError('over-limit append accepted')


def check_append_capped_log(directory):
    path = Path(directory) / 'cap.log'
    out = io.StringIO()
    with redirect_stdout(out):
        path.write_bytes(b'')
        append_capped_log(path, 'ab', max_bytes=3)  # exactly at the limit with newline
        assert path.read_bytes() == b'ab\n'
        expect_cap(lambda: append_capped_log(path, '', max_bytes=3))
        assert path.read_bytes() == b'ab\n'
        path.write_bytes(b'')
        append_capped_log(path, 'éé', max_bytes=5)  # 4 bytes + newline
        assert path.read_bytes() == 'éé\n'.encode()
        path.write_bytes(b'')
        expect_cap(lambda: append_capped_log(path, 'éé', max_bytes=4))  # 3 characters, 5 bytes
        assert path.read_bytes() == b''
        path.write_bytes(b'x' * (MAX_LOG_BYTES - 2))
        append_capped_log(path, 'y')
        assert path.stat().st_size == MAX_LOG_BYTES
        expect_cap(lambda: append_capped_log(path, ''))
        assert path.stat().st_size == MAX_LOG_BYTES
    assert out.getvalue().startswith('ab\n') and out.getvalue().endswith('\n\n')  # echoed before the cap check


def gate_source(name, function):
    source = (ROOT / 'odin' / name / 'check.py').read_text()
    nodes = [n for n in ast.parse(source).body if isinstance(n, ast.FunctionDef) and n.name == function]
    assert len(nodes) == 1, (name, function)
    return ast.get_source_segment(source, nodes[0])


def check_gate_call_sites(directory):
    for name in GATES:
        source = (ROOT / 'odin' / name / 'check.py').read_text()
        assert '16384' not in source and '16 * 1024 * 1024' not in source, name
        assert 'append_capped_log(LOG, text)' in source and 'clip_output(' in source, name
        log_path = Path(directory) / f'{name}.log'
        log_path.write_bytes(b'')
        namespace = {'append_capped_log': append_capped_log, 'LOG': log_path}
        exec(gate_source(name, 'log'), namespace)
        with redirect_stdout(io.StringIO()):
            namespace['log']('éx')
            assert log_path.read_bytes() == 'éx\n'.encode()
            log_path.write_bytes(b'x' * (MAX_LOG_BYTES - 2))
            namespace['log']('y')
            expect_cap(lambda: namespace['log'](''))
    seen = []
    namespace = {'clip_output': clip_output, 'log': seen.append}
    exec(gate_source('document_host', 'log_output'), namespace)
    text = 'z' * (2 * OUTPUT_EDGE_CHARS + 1)
    namespace['log_output'](text)
    assert seen == [clip_output(text)] and TRUNCATED in seen[0]


def check_gate_logs():
    check_clip_output()
    (ROOT / '.raven').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as directory:
        check_append_capped_log(directory)
        check_gate_call_sites(directory)


def main():
    check_gate_logs()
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
