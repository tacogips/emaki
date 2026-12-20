import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import patch

from riela_codex import prepare, write
from riela_codex_followup import CHECKS, TASKS, VERIFY, generate
from run_riela_codex import (design_entry, check_models, confirm_acceptance, prepare_dependencies,
                             job_environment, scratch, verification_bundle)

ROOT = Path(__file__).resolve().parents[1]


class CodexProfile(unittest.TestCase):
    def setUp(self):
        work = scratch(ROOT)
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_external_root_resolved_before_codex(self):
        alias = self.root / 'alias'
        alias.symlink_to(self.root, target_is_directory=True)
        with patch.dict(os.environ, ODIN_BUILD_ROOT=str(alias)):
            with scratch(ROOT) as path:
                self.assertEqual(Path(path), Path(path).resolve())
                self.assertTrue(Path(path).parent.name.startswith(ROOT.name + '-'))
            self.assertFalse(Path(path).exists())

    def test_mise_task_sources_stay_in_private_job_scratch(self):
        cwd = self.root / 'test project'
        cwd.mkdir()
        (cwd / 'mise.toml').write_text(
            '[tasks.copy]\nsources=["input"]\noutputs=["output"]\nrun="cp input output"\n')
        (cwd / 'input').write_text('test')
        outside = self.root / 'external-state'
        with patch.dict(os.environ, MISE_STATE_DIR=str(outside)):
            env = job_environment(cwd, self.root / 'job', str(self.root))
            subprocess.run(['mise', 'run', 'copy'], cwd=cwd, env=env, check=True)
            self.assertEqual(os.environ['MISE_STATE_DIR'], str(outside))
        self.assertEqual((cwd / 'output').read_text(), 'test')
        self.assertFalse(outside.exists())
        self.assertTrue(any((self.root / 'mise-state' / 'task-sources').iterdir()))

    def test_external_verification_access_is_scoped_to_the_checkout(self):
        cwd = self.root / 'test project'
        cwd.mkdir()
        bundle = self.root / generate('hako', self.root)
        job = self.root / 'job'
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root / 'external volume'),
                   MISE_TRUSTED_CONFIG_PATHS=str(cwd))
        self.assertEqual(verification_bundle(bundle, cwd, job, env), bundle)
        subprocess.run([sys.executable, '-B', str(ROOT / 'cli/build_paths.py'),
                        '--project', str(cwd)], env=env, check=True)
        link = cwd / '.raven'
        copy = verification_bundle(bundle, cwd, job, env)
        self.assertNotEqual(bundle, copy)
        for source in (bundle / 'nodes').glob('*.json'):
            target = copy / 'nodes' / source.name
            node = json.loads(target.read_text())
            if node['id'] in ('implement', 'test'):
                self.assertEqual(node['variables'].pop('codexAdditionalArgs'),
                                 ['--add-dir', str(link.resolve())])
                self.assertEqual(node, json.loads(source.read_text()))
            else:
                self.assertEqual(source.read_bytes(), target.read_bytes())
        link.unlink()
        link.symlink_to(self.root)
        with self.assertRaisesRegex(ValueError, 'unexpected Raven output'):
            verification_bundle(bundle, cwd, job, env)

    def test_skipped_submodule_is_pinned_without_resetting_local_commits(self):
        env = dict(os.environ, GIT_ALLOW_PROTOCOL='file', GIT_CONFIG_NOSYSTEM='1',
                   GIT_CONFIG_GLOBAL=os.devnull, GIT_AUTHOR_NAME='Fixture',
                   GIT_AUTHOR_EMAIL='fixture@example.invalid', GIT_COMMITTER_NAME='Fixture',
                   GIT_COMMITTER_EMAIL='fixture@example.invalid')

        def git(repo, *args):
            return subprocess.check_output(['git', *args], cwd=repo, env=env,
                                           stderr=subprocess.PIPE, text=True).strip()

        source, parent = self.root / 'source', self.root / 'parent'
        for folder in (source, parent):
            folder.mkdir()
            git(folder, 'init', '-q')
        git(source, 'commit', '--allow-empty', '-m', 'pinned')
        git(parent, 'submodule', 'add', str(source), 'vendor/raven')
        git(parent, 'commit', '-m', 'pin')
        git(parent, 'submodule', 'deinit', 'vendor/raven')
        git(parent, 'config', 'submodule.vendor/raven.update', 'none')
        git(parent, 'submodule', 'update', '--init', '--recursive')
        self.assertTrue(git(parent, 'submodule', 'status').startswith('-'))
        prepare_dependencies(parent, env)
        dependency = parent / 'vendor/raven'
        self.assertEqual(git(dependency, 'rev-parse', 'HEAD'), git(source, 'rev-parse', 'HEAD'))
        git(dependency, 'commit', '--allow-empty', '-m', 'local')
        local = git(dependency, 'rev-parse', 'HEAD')
        with self.assertRaisesRegex(ValueError, 'differs'):
            prepare_dependencies(parent, env)
        self.assertEqual(git(dependency, 'rev-parse', 'HEAD'), local)
        self.assertEqual(git(parent, 'config', 'submodule.vendor/raven.update'), 'none')

    def test_source_unchanged_and_commands_preserved(self):
        src = ROOT / '.riela/workflows/terminal-emphasis'
        old = (src / 'nodes/node-review.json').read_bytes()
        dest = prepare(src, self.root)
        check_models(dest)
        self.assertEqual((src / 'nodes/node-review.json').read_bytes(), old)
        for name in ('verify', 'accepted'):
            node = f'nodes/node-{name}.json'
            self.assertEqual((src / node).read_bytes(), (dest / node).read_bytes())

    def test_existing_design_and_rejections_use_sol(self):
        dest = self.root / generate('hako', self.root)
        self.assertEqual(design_entry(dest, self.root), 'design')
        evidence = self.root / 'docs' / dest.name
        evidence.mkdir(parents=True)
        (evidence / 'design.md').write_text('existing invariant')
        self.assertEqual(design_entry(dest, self.root), 'design-revision')
        node = json.loads((dest / 'nodes/node-design-revision.json').read_text())
        self.assertEqual((node['model'], node['effort']), ('gpt-6.2-sol', 'medium'))
        graph = json.loads((dest / 'workflow.json').read_text())
        steps = {step['id']: step for step in graph['steps']}
        self.assertEqual(steps['design-revision']['transitions'], steps['design']['transitions'])
        steps['design-review']['transitions'][1]['toStepId'] = 'design'
        write(dest / 'workflow.json', graph)
        with self.assertRaisesRegex(ValueError, 'design-review gate'):
            check_models(dest)

    def test_only_final_review_requires_a_completed_check(self):
        prompts = self.root / generate('hako', self.root) / 'prompts'
        for role in ('design', 'design-review', 'design-revision', 'implement', 'test', 'review'):
            prompt = (prompts / (role + '.md')).read_text()
            self.assertEqual('Use the verify step result' in prompt, role == 'review')
            self.assertEqual('$TMPDIR/verify.log' in prompt, role == 'review')
            self.assertEqual('No previous log is required' in prompt, role in ('implement', 'test'))
            self.assertEqual('not design defects' in prompt, role == 'design-review')
            self.assertEqual('Raven write grant' in prompt, role == 'design-review')
            self.assertEqual('implement the target and its backing code' in prompt,
                             role in ('implement', 'test'))
        self.assertIn('Edit the production or regression source files', (prompts / 'implement.md').read_text())
        self.assertIn('add the reproducer now', (prompts / 'test.md').read_text())

    def test_failed_proof_revises_design_then_proves_again(self):
        dest = self.root / generate('hako', self.root)
        graph = json.loads((dest / 'workflow.json').read_text())
        graph['nodes'].pop()
        graph['steps'].pop()
        graph['steps'][0]['transitions'] = [dict(toStepId='prove')]
        graph['steps'].append(dict(id='prove', nodeId='prove', transitions=[
            dict(toStepId='design-review', label='passed'), dict(toStepId='design', label='!(passed)')]))
        from riela_codex import split_design
        split_design(dest, graph)
        self.assertEqual(graph['steps'][-2]['transitions'][1]['toStepId'], 'design-revision')
        self.assertEqual(graph['steps'][-1]['transitions'], [dict(toStepId='prove')])

    def test_optimization_requires_terra_then_tests_and_verification(self):
        src = self.root / generate('soko', self.root)
        graph = json.loads((src / 'workflow.json').read_text())
        graph['nodes'].append(dict(id='optimize', nodeFile='nodes/node-optimize.json'))
        optimize = json.loads((src / 'nodes/node-implement.json').read_text())
        write(src / 'nodes/node-optimize.json', dict(optimize, id='optimize', model='gemini-4-neon',
                                                    promptTemplateFile='prompts/optimize.md'))
        (src / 'prompts/optimize.md').write_text('Neon measures the implementation.')
        graph['steps'].append(dict(id='optimize', nodeId='optimize', transitions=[dict(toStepId='test')]))
        steps = {s['id']: s for s in graph['steps']}
        steps['implement']['transitions'][0]['toStepId'] = 'optimize'
        for gate in ('verify', 'review'):
            steps[gate]['transitions'][1]['toStepId'] = 'test'
        write(src / 'workflow.json', graph)
        dest = prepare(src, self.root / 'prepared')
        check_models(dest)
        node = json.loads((dest / 'nodes/node-optimize.json').read_text())
        self.assertEqual((node['model'], node['effort']), ('gpt-6.1-terra', 'medium'))
        graph = json.loads((dest / 'workflow.json').read_text())
        graph['steps'][-1]['transitions'][0]['toStepId'] = 'review'
        write(dest / 'workflow.json', graph)
        with self.assertRaisesRegex(ValueError, 'optimize route'):
            check_models(dest)

    def test_muse_file_steps_support_codex_file_operations_only(self):
        src = self.root / generate('soko', self.root)
        node = Path('nodes/node-test.json')
        prompt = Path('prompts/test.md')
        spec = json.loads((src / node).read_text())
        spec['variables'] = dict(museAdditionalArgs=['--disable-shell'], keep=True)
        write(src / node, spec)
        (src / prompt).write_text('Use file tools only. Do not invoke the shell. Ember: preserve test cases.')
        dest = prepare(src, self.root / 'out')
        self.assertEqual(json.loads((dest / node).read_text())['variables'], {'keep': True})
        text = (dest / prompt).read_text()
        self.assertIn('Use the local shell for file listing', text)
        self.assertIn('independent command gate', text)
        self.assertIn('Terra: preserve test cases.', text)
        self.assertNotIn('Do not invoke the shell', text)
        self.assertIn('Do not invoke the shell', (src / prompt).read_text())
        check_models(dest)

    def test_gauge_parity_requires_fresh_case_evidence(self):
        from gauge_parity import check
        case = 'icon.ClaudeWeekly'
        self.assertEqual(len(check(self.root, [case])), 1)
        row = dict(case=case, passed=True, backend='AppKit', actions=['toggle'],
                   expected={'enabled': True}, observed={'enabled': False})
        write(self.root / (case + '.json'), row)
        self.assertIn('outcome mismatch', check(self.root, [case])[0])
        row['observed'] = row['expected']
        write(self.root / (case + '.json'), row)
        self.assertIn('before.png', check(self.root, [case])[0])
        self.assertIn('refreshPixels', CHECKS['gauge-parity'][-1])

    def test_cross_project_parity_requires_driver_success_and_transcript(self):
        from gauge_parity import check
        for project in ('emaki', 'bukko', 'noko'):
            command = CHECKS[project + '-parity']
            self.assertEqual(command[-1], project)
            compile(command[-2], project, 'exec')
        for case in ('Cli.validate', 'Tui.resize', 'service.import', 'GraphQl.run'):
            record = self.root / (case + '.json')
            log = self.root / (case + '.log')
            row = dict(case=case, passed=True, backend=case.split('.')[0],
                       actions=['run'], expected={'status': 'ok'}, observed={'status': 'ok'}, exitCode=0)
            write(record, row)
            self.assertTrue(check(self.root, [case]))
            log.write_text('driver ran')
            self.assertEqual(check(self.root, [case]), [])
            for code in (False, 1, None):
                write(record, dict(row, exitCode=code))
                self.assertTrue(check(self.root, [case]))

    def test_followups_use_only_codex(self):
        for repo in TASKS:
            check_models(self.root / generate(repo, self.root))

    def test_pdf_window_rejects_missing_consumer_before_running_proofs(self):
        program = CHECKS['pdf-window'][-1]
        with patch.object(subprocess, 'check_output') as verify, patch.object(
                subprocess, 'run', side_effect=subprocess.CalledProcessError(1, 'odin')
        ) as compile_api:
            with self.assertRaises(subprocess.CalledProcessError):
                exec(program, {})
            compile_api.assert_called_once_with(
                ['odin', 'check', 'tests/pdf_window_api', '-vet'], check=True)
            verify.assert_not_called()

    def test_rich_lasso_runs_distinct_tasks_and_requires_both(self):
        # A second task name appended to mise run is a positional argument.
        probe = self.root / "mise"
        probe.write_text('#!/bin/sh\necho "$@"\ntest "$4" != "$FAIL"\n')
        probe.chmod(0o755)
        tasks = ["verify:rich-lasso", "test:rich-editor"]
        for fail in ("", *tasks):
            env = dict(os.environ, PATH=str(self.root), FAIL=fail)
            result = subprocess.run(["/bin/sh", *CHECKS["rich-lasso"][1:]], env=env,
                                    text=True, capture_output=True)
            self.assertEqual(result.returncode == 0, not fail)
            expected = tasks[:1] if fail == tasks[0] else tasks
            self.assertEqual(result.stdout.splitlines(), ["run --jobs 1 " + t for t in expected])

    def test_pdf_window_requires_both_bridge_verdicts_and_native_tests(self):
        program = CHECKS['pdf-window'][-1]
        for verdicts in ((False,), (True, False), (True, True)):
            with self.subTest(verdicts=verdicts), patch.object(
                    subprocess, 'check_output', side_effect=[json.dumps({'passed': v}) for v in verdicts]
            ) as verify, patch.object(subprocess, 'run') as native:
                if not all(verdicts):
                    with self.assertRaisesRegex(SystemExit, 'evidence rejected'):
                        exec(program, {})
                    native.assert_called_once_with(
                        ['odin', 'check', 'tests/pdf_window_api', '-vet'], check=True)
                else:
                    exec(program, {})
                    self.assertEqual(native.call_args_list[0].args[0],
                                     ['odin', 'check', 'tests/pdf_window_api', '-vet'])
                    self.assertEqual([c.args[0][-1] for c in native.call_args_list[1:]],
                                     ['test:pdf-window', 'test:rich-editor'])
                    self.assertTrue(all(c.kwargs['check'] for c in native.call_args_list))
                self.assertEqual(verify.call_count, len(verdicts))
                self.assertEqual(verify.call_args_list[0].args[0][-1], '--prove')
                if len(verdicts) == 2:
                    self.assertNotIn('--prove', verify.call_args_list[1].args[0])

    def test_foreign_model_or_approval_bypass_rejected(self):
        dest = self.root / generate('soko', self.root)
        node = dest / 'nodes/node-review.json'
        data = json.loads(node.read_text())
        write(node, dict(data, model='other'))
        with self.assertRaises(ValueError):
            check_models(dest)
        write(node, dict(data, effort='high'))
        with self.assertRaisesRegex(ValueError, 'medium'):
            check_models(dest)
        write(node, data)
        graph = dest / 'workflow.json'
        data = json.loads(graph.read_text())
        review = next(s for s in data['steps'] if s['id'] == 'review')
        review['transitions'][1]['toStepId'] = 'accepted'
        write(graph, data)
        with self.assertRaises(ValueError):
            check_models(dest)

    def test_completion_requires_successful_verify_review_and_acceptance(self):
        log = self.root / 'events'
        common = dict(workflowId='flow', sessionId='flow-session-2')
        steps = [dict(common, type='step_completed', stepId=step, currentStepId=to)
                 for step, to in [('verify', 'review'), ('review', 'accepted'),
                                  ('accepted', 'accepted')]]
        end = dict(common, type='session_completed', currentStepId='accepted',
                   status='completed', exitCode=0)
        result = dict(workflowId='flow', session=dict(common, currentStepId='accepted'),
                      status='completed', exitCode=0, rootOutput={'accepted': True})
        final = dict(type='run_result', result=result)

        def check(events):
            log.write_text(''.join(json.dumps(e) + '\n' for e in events))
            confirm_acceptance('flow', log)

        noisy = [dict(type='backend_event')] * 200
        check([steps[0], *noisy, *steps[1:], end, final])
        for broken in [[], [end, final], [*steps, end], [*steps[1:], end, final],
                       [steps[0], steps[2], end, final],
                       [*steps, dict(end, sessionId='stale'), final],
                       [*steps, dict(end, exitCode=1), final],
                       [*steps, end, dict(final, result=dict(result, rootOutput={'accepted': False}))]]:
            with self.assertRaises(ValueError):
                check(broken)

    def test_design_route_cannot_skip_review(self):
        dest = self.root / generate('hako', self.root)
        graph = dest / 'workflow.json'
        data = json.loads(graph.read_text())
        data['steps'][0]['transitions'] = [{'toStepId': 'implement'}]
        write(graph, data)
        with self.assertRaisesRegex(ValueError, 'design route'):
            check_models(dest)

    def test_swift_zero_exit_requires_matrix_and_failure_cases(self):
        swift = self.root / 'swift'
        swift.write_text('#!/bin/sh\nprintf "%s" "$TRANSCRIPT"\n')
        swift.chmod(0o700)
        rows = [
            'Test gatewayAdapterPreservesCLIExecutionControls() passed after 0.01 seconds.',
            'Test gatewayAdapterForwardsCodexModelAndEffort(model:effort:) with 15 test cases passed after 0.01 seconds.',
            'Test gatewayAdapterSurfacesCodexFailureAfterForwarding(model:) with 3 test cases passed after 0.01 seconds.',
        ]
        for row in rows:
            self.assertIn(row.split('(')[0].split()[1], CHECKS['riela'][-1])
        for observed in ([], rows[:1], rows[:2], [rows[0], rows[1].replace('15', '14'), rows[2]], rows):
            result = subprocess.check_output(
                [sys.executable, '-c', VERIFY, str(self.root / 'odin-followup-riela'), *CHECKS['riela']],
                env=dict(os.environ, TMPDIR=str(self.root), PATH=str(self.root), TRANSCRIPT='\n'.join(observed)))
            data = json.loads(result)
            self.assertEqual(data['exitCode'], 0)
            self.assertEqual(data['passed'], observed == rows)

    def test_verification_retries_survive_scratch_cleanup(self):
        archive = self.root / 'run with spaces' / 'verification'
        results = []
        with scratch(self.root) as temp:
            env = dict(os.environ, TMPDIR=temp, RIELA_VERIFICATION_DIR=str(archive))
            for cmd in [['./missing-check'], [sys.executable, '-c', 'print("verified")']]:
                result = json.loads(subprocess.check_output(
                    [sys.executable, '-c', VERIFY, str(self.root), *cmd], cwd=self.root, env=env))
                self.assertEqual(result['command'], cmd)
                latest = Path(temp) / 'verify.log'
                self.assertEqual(latest.read_bytes(), Path(result['log']).read_bytes())
                latest.write_text('manual experiment')
                results.append(result)
        self.assertFalse(Path(temp).exists())
        self.assertEqual([item['exitCode'] for item in results], [127, 0])
        self.assertEqual([item['passed'] for item in results], [False, True])
        self.assertEqual(len(list(archive.glob('attempt.*'))), 2)
        for result in results:
            log = Path(result['log'])
            self.assertEqual(json.loads(log.with_name('result.json').read_text()), result)
            self.assertEqual(hashlib.sha256(log.read_bytes()).hexdigest(), result['sha256'])

    def test_storage_requires_both_suites_and_preserves_checkout_arguments(self):
        mise = self.root / 'mise'
        mise.write_text("""#!/bin/sh
set -eu
shift 5
case "$1" in
    -m) echo standalone; exit "$UNIT_STATUS" ;;
    tests/check_build_consumers.py)
        test "$#" -eq 3
        echo "$2"
        echo "$3"
        exit "$INTEGRATION_STATUS" ;;
    *) exit 98 ;;
esac
""")
        mise.chmod(0o700)
        env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.defpath,
                   RIELA_RAVEN_CHECKOUT='path with spaces/raven',
                   RIELA_IGN_TEMPLATE_CHECKOUT='template checkout')
        for unit, integration in [(0, 0), (7, 0), (0, 9)]:
            result = subprocess.run(CHECKS['mise-darwin'], cwd=self.root, capture_output=True,
                                    text=True, env=dict(env, UNIT_STATUS=str(unit),
                                                        INTEGRATION_STATUS=str(integration)))
            self.assertEqual(result.returncode, unit or integration, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ['standalone'] if unit else
                             ['standalone', 'path with spaces/raven', 'template checkout'])

    def test_command_exit_determines_pass(self):
        for code in (0, 1, 124):
            result = subprocess.check_output([sys.executable, '-c', VERIFY, str(self.root),
                       sys.executable, '-c', f'print("passed");raise SystemExit({code})'],
                       env=dict(os.environ, TMPDIR=str(self.root)), text=True)
            data = json.loads(result)
            self.assertEqual(data['passed'], code == 0)
            self.assertEqual(data['exitCode'], code)
            self.assertEqual(Path(data['log']).read_text(), 'passed\n')


if __name__ == '__main__':
    unittest.main()
