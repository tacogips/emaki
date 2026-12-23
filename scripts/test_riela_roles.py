"""Offline checks for the Odin migration role table. No provider is ever called."""
import json
import os
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch

from odin_paths import build_dir
import riela_continue
import riela_recovery
from riela_codex import (ACCEPT_PROGRAM, PROVIDERS, ROLES, check_arguments, check_models, check_receipt,
                         checkout_binding, ignore_bundle_artifacts, input_digest, prepare, write)
from riela_codex_followup import TASKS, generate
from run_riela_codex import confirm_acceptance, retry_definitions, verification_bundle

ROOT = Path(__file__).resolve().parents[1]
TABLE = {'design': ('gpt-6.3-astra', 'codex-agent', 'codexAdditionalArgs'),
         'design-review': ('gemini-4-neon', 'antigravity-agent', 'antigravityAdditionalArgs'),
         'review': ('gemini-4-neon', 'antigravity-agent', 'antigravityAdditionalArgs'),
         'design-revision': ('gemini-4-neon', 'antigravity-agent', 'antigravityAdditionalArgs'),
         'implement': ('claude-sonnet-5-6', 'claude-code-agent', 'claudeAdditionalArgs'),
         'test': ('claude-sonnet-5-6', 'claude-code-agent', 'claudeAdditionalArgs'),
         'optimize': ('claude-sonnet-5-6', 'claude-code-agent', 'claudeAdditionalArgs')}


class Work(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory(dir=build_dir(ROOT), prefix='run.')
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def pdf_bridge(self):
        target = Path(tempfile.mkdtemp(dir=self.root, prefix='copy.')) / 'pdf-bridge'
        shutil.copytree(ROOT / '.riela/workflows/pdf-bridge', target, ignore=ignore_bundle_artifacts)
        return target

    def edit_node(self, bundle, ident, **fields):
        path = bundle / f'nodes/node-{ident}.json'
        node = json.loads(path.read_text())
        node.update(fields)
        write(path, node)

    def edit_graph(self, bundle, change):
        graph = json.loads((bundle / 'workflow.json').read_text())
        change(graph, {s['id']: s for s in graph['steps']})
        write(bundle / 'workflow.json', graph)


class RoleTable(Work):
    def test_table_matches_the_requested_assignment(self):
        self.assertEqual({k: (*v, PROVIDERS[v[1]]) for k, v in ROLES.items()}, TABLE)

    def assert_nodes(self, bundle):
        graph = json.loads((bundle / 'workflow.json').read_text())
        seen = set()
        for item in graph['nodes']:
            node = json.loads((bundle / item['nodeFile']).read_text())
            if node.get('nodeType') == 'command':
                continue
            model, backend, key = TABLE[item['id']]
            self.assertEqual((node['model'], node['executionBackend'], node['effort']),
                             (model, backend, 'medium'), item['id'])
            self.assertFalse({k for k in node.get('variables', {}) if k.endswith('AdditionalArgs')} - {key})
            seen.add(item['id'])
            prompt = (bundle / node['promptTemplateFile']).read_text()
            self.assertNotIn('assigned Codex model', prompt)
            self.assertNotIn('In this Codex step', prompt)
        self.assertLessEqual({'design', 'design-revision', 'design-review', 'implement', 'test', 'review'}, seen)
        incoming = [t['toStepId'] for s in graph['steps'] for t in s.get('transitions', [])]
        self.assertNotIn('design', incoming)

    def test_every_generated_follow_up_uses_the_table(self):
        for profile in TASKS:
            with self.subTest(profile=profile):
                name = generate(profile, self.root)
                self.assert_nodes(self.root / name)
                check_models(self.root / name)

    def test_prepared_bundles_use_the_table_including_optimize(self):
        for source in ('terminal-emphasis', 'rich-metal-optimize', 'markup-cache'):
            path = ROOT / '.riela/workflows' / source
            if not path.is_dir():
                continue
            with self.subTest(source=source):
                try:
                    bundle = prepare(path, self.root / source)
                except ValueError as error:
                    self.assertTrue(str(error))  # historical, not a migration bundle: fail-closed rejection
                    continue
                self.assert_nodes(bundle)

    def test_committed_pdf_bridge_routes_design_through_neon_revision_before_proof(self):
        bundle = ROOT / '.riela/workflows/pdf-bridge'
        check_models(bundle)
        self.assert_nodes(bundle)
        steps = {s['id']: s for s in json.loads((bundle / 'workflow.json').read_text())['steps']}
        self.assertEqual(steps['design']['transitions'], [{'toStepId': 'design-revision'}])
        self.assertEqual(steps['design-revision']['transitions'], [{'toStepId': 'prove'}])
        node = json.loads((bundle / 'nodes/node-design-revision.json').read_text())
        self.assertEqual(node['agentSandbox'], 'workspace-write')
        self.assertIn('Never approve the design', (bundle / 'prompts/design-revision.md').read_text())
        text = (bundle / 'prompts/design-revision.md').read_text()
        self.assertIn('proofs/PdfBridge.lean', text)
        self.assertNotIn('proofs/PdfBridge.lean', (bundle / 'prompts/design.md').read_text().split('Do not write')[0])
        for reviewer in ('design-review', 'review'):
            self.assertIn('Never author or edit Lean, Quint', (bundle / f'prompts/{reviewer}.md').read_text())


class MutationMatrix(Work):
    """One mutation at a time. Each invalid bundle must fail closed before dispatch."""

    def rejected(self, mutate):
        """Apply one mutation to a fresh copy and validate it; the caller asserts the failure."""
        bundle = self.pdf_bridge()
        mutate(bundle)
        check_models(bundle)

    def test_agent_bindings(self):
        cases = {
            'astra-on-sonnet-node': lambda b: self.edit_node(b, 'implement', model='gpt-6.3-astra'),
            'wrong-backend': lambda b: self.edit_node(b, 'review', executionBackend='codex-agent'),
            'wrong-effort': lambda b: self.edit_node(b, 'test', effort='high'),
            'missing-effort': lambda b: self.edit_node(b, 'design', effort=None),
            'swapped-reviewer': lambda b: self.edit_node(b, 'design-review', model='claude-sonnet-5-6',
                                                         executionBackend='claude-code-agent'),
            'legacy-muse': lambda b: self.edit_node(b, 'implement', executionBackend='muse-agent'),
            'foreign-key': lambda b: self.edit_node(b, 'implement', variables={'codexAdditionalArgs': []}),
            'muse-key': lambda b: self.edit_node(b, 'test', variables={'museAdditionalArgs': []}),
            'raw-model': lambda b: self.edit_node(b, 'implement', variables={'claudeAdditionalArgs': ['--model', 'x']}),
            'raw-model-equals': lambda b: self.edit_node(b, 'review', variables={'antigravityAdditionalArgs': ['--model=x']}),
            'raw-config': lambda b: self.edit_node(b, 'design', variables={'codexAdditionalArgs': ['-c', 'model="x"']}),
            'trust': lambda b: self.edit_node(b, 'implement', variables={
                'claudeAdditionalArgs': ['--dangerously-skip-permissions']}),
            'sandbox-bypass': lambda b: self.edit_node(b, 'design', variables={
                'codexAdditionalArgs': ['--dangerously-bypass-approvals-and-sandbox']}),
            'reviewer-write-root': lambda b: self.edit_node(b, 'review', variables={
                'antigravityAdditionalArgs': ['--add-dir', str(self.root)]}),
            'model-variable': lambda b: self.edit_node(b, 'implement', variables={'model': 'x'}),
        }
        for label, mutate in cases.items():
            with self.subTest(label), self.assertRaises((ValueError, KeyError)):
                self.rejected(mutate)

    def test_former_revision_profile_is_rejected(self):
        bundle = self.pdf_bridge()
        self.edit_node(bundle, 'design-revision', model='claude-sonnet-5-6', executionBackend='claude-code-agent')
        with self.assertRaisesRegex(ValueError, 'design-revision: expected gemini-4-neon on antigravity-agent'):
            check_models(bundle)

    def test_revision_editor_limits(self):
        cases = {
            'design-revision: expected workspace-write': dict(agentSandbox='read-only'),
            'design-revision: foreign provider argument key': dict(variables={'claudeAdditionalArgs': []}),
            'design-revision: invalid --add-dir': dict(
                variables={'antigravityAdditionalArgs': ['--add-dir', str(self.root)]}),
        }
        for message, fields in cases.items():
            with self.subTest(message):
                bundle = self.pdf_bridge()
                self.edit_node(bundle, 'design-revision', **fields)
                with self.assertRaisesRegex(ValueError, message):
                    check_models(bundle)
        bundle = self.pdf_bridge()
        self.edit_node(bundle, 'design-revision', variables={'antigravityAdditionalArgs': []})
        check_models(bundle)

    def test_graph_bindings(self):
        def route(step, index, target):
            def change(graph, steps):
                steps[step]['transitions'][index]['toStepId'] = target
            return lambda b: self.edit_graph(b, change)

        def label(step, index, text):
            def change(graph, steps):
                steps[step]['transitions'][index]['label'] = text
            return lambda b: self.edit_graph(b, change)

        def alias(graph, steps):
            steps['review']['nodeId'] = 'implement'

        def remove(graph, steps):
            graph['steps'] = [s for s in graph['steps'] if s['id'] != 'design-revision']

        def duplicate(graph, steps):
            graph['steps'].append(dict(steps['test']))

        def entry(graph, steps):
            graph['entryStepId'] = 'design-revision'

        def terminal(graph, steps):
            steps['accepted']['transitions'] = [{'toStepId': 'implement'}]

        def extra(graph, steps):
            graph['steps'].append(dict(id='proof-gate', nodeId='proof-gate', role='worker'))
            graph['nodes'].append(dict(id='proof-gate', nodeFile='nodes/node-prove.json'))

        def manager(graph, steps):
            steps['review']['role'] = 'manager'

        cases = {
            'design-skips-revision': route('design', 0, 'prove'),
            'revision-skips-proof': route('design-revision', 0, 'design-review'),
            'proof-failure-to-astra': route('prove', 1, 'design'),
            'review-rejection-to-accepted': route('review', 1, 'accepted'),
            'verify-failure-to-review': route('verify', 1, 'review'),
            'design-review-skips-implement': route('design-review', 0, 'review'),
            'rejection-reaches-astra': route('design-review', 1, 'design'),
            'swapped-label': label('review', 0, 'passed'),
            'inverted-label': label('verify', 1, 'passed'),
            'alias': alias_graph(self, alias),
            'missing-step': lambda b: self.edit_graph(b, remove),
            'duplicate-step': lambda b: self.edit_graph(b, duplicate),
            'entry': lambda b: self.edit_graph(b, entry),
            'terminal': lambda b: self.edit_graph(b, terminal),
            'partial-gate-pair': lambda b: self.edit_graph(b, extra),
            'manager-role': lambda b: self.edit_graph(b, manager),
        }
        for name, mutate in cases.items():
            with self.subTest(name), self.assertRaises((ValueError, KeyError)):
                self.rejected(mutate)

    def test_command_identity(self):
        def agent(b):
            self.edit_node(b, 'verify')
            path = b / 'nodes/node-verify.json'
            node = json.loads((b / 'nodes/node-review.json').read_text())
            write(path, dict(node, id='verify'))

        def echo(b):
            write(b / 'nodes/node-accepted.json', dict(
                nodeType='command', id='accepted',
                command=dict(executable='/bin/echo', arguments=['{"accepted":true}'])))

        def wrong_receipt(b):
            node = json.loads((b / 'nodes/node-accepted.json').read_text())
            node['command']['arguments'] = ['python3', '-B', 'other.py', '--accept']
            write(b / 'nodes/node-accepted.json', node)

        def worker_as_command(b):
            write(b / 'nodes/node-review.json', dict(
                nodeType='command', id='review', command=dict(executable='/bin/echo', arguments=['x'])))

        for name, mutate in {'agent-verify': agent, 'echo-accepted-for-receipt-workflow': echo,
                             'foreign-receipt-command': wrong_receipt,
                             'command-review': worker_as_command}.items():
            with self.subTest(name), self.assertRaises((ValueError, KeyError)):
                self.rejected(mutate)

    def test_unmutated_copy_passes(self):
        check_models(self.pdf_bridge())

    def test_contained_files_and_matching_ids(self):
        bundle = self.pdf_bridge()
        graph = json.loads((bundle / 'workflow.json').read_text())
        graph['nodes'][0]['nodeFile'] = '../outside.json'
        write(bundle / 'workflow.json', graph)
        with self.assertRaisesRegex(ValueError, 'unsafe bundle input'):
            check_models(bundle)
        bundle = self.pdf_bridge()
        self.edit_node(bundle, 'implement', id='review')
        with self.assertRaises(ValueError):
            check_models(bundle)


def alias_graph(case, change):
    return lambda bundle: case.edit_graph(bundle, change)


class ProviderArguments(unittest.TestCase):
    def test_valid_arguments_pass_and_report_grants(self):
        out = str(Path(tempfile.gettempdir()).resolve() / 'raven-out')
        self.assertEqual(check_arguments('implement', ['--keep', '--add-dir', out, '--add-dir=' + out], True),
                         [out, out])
        self.assertEqual(check_arguments('review', ['--keep', '--trust-dir-scoped'], False), [])

    def test_invalid_arguments(self):
        out = str(Path(tempfile.gettempdir()).resolve())
        cases = [(['--add-dir'], True), (['--add-dir', '--x'], True), (['--add-dir='], True),
                 (['--add-dir', 'relative'], True), (['--add-dir', out + '/../x'], True),
                 (['--add-dir', out], False), (['--add-dir=' + out], False),
                 (['-m', 'x'], True), (['--model=x'], True), (['--config', 'model_reasoning_effort=high'], True),
                 (['--yolo'], True), (['--sandbox', 'danger-full-access'], True),
                 (['--permission-mode=bypassPermissions'], True), ([3], True), ('x', True)]
        for args, eligible in cases:
            with self.subTest(args=args), self.assertRaises(ValueError):
                check_arguments('implement', args, eligible)

    def test_job_copy_receives_each_matching_key_once(self):
        with tempfile.TemporaryDirectory(dir=build_dir(ROOT), prefix='run.') as temp:
            root = Path(temp)
            bundle = root / generate('hako', root)
            cwd = root / 'project'
            cwd.mkdir()
            node_path = bundle / 'nodes/node-implement.json'
            node = json.loads(node_path.read_text())
            node['variables'] = {'claudeAdditionalArgs': ['--keep']}
            write(node_path, node)
            self.assertEqual(verification_bundle(bundle, cwd, root / 'job', dict(os.environ)), bundle)
            self.assertEqual(json.loads(node_path.read_text())['variables']['claudeAdditionalArgs'], ['--keep'])
            for key in ('codexAdditionalArgs', 'antigravityAdditionalArgs'):
                node['variables'] = {key: []}
                write(node_path, node)
                with self.assertRaisesRegex(ValueError, 'foreign provider'):
                    verification_bundle(bundle, cwd, root / 'job', dict(os.environ))


class Recovery(Work):
    def test_stale_all_codex_definitions_are_rejected_with_guidance(self):
        name = generate('hako', self.root)
        bundle = self.root / name
        for ident in ('implement', 'test', 'design-revision'):
            self.edit_node(bundle, ident, executionBackend='codex-agent', model='gpt-6.1-terra')
        recovery = self.root / 'recovery'
        recovery.mkdir()
        with self.assertRaisesRegex(ValueError, 'Regenerate'):
            retry_definitions(self.root, name, recovery)

    def test_refresh_covers_all_three_backends(self):
        name = generate('hako', self.root)
        bundle = self.root / name
        for ident in ('design', 'design-review', 'implement'):
            node = json.loads((bundle / f'nodes/node-{ident}.json').read_text())
            prompt = bundle / node['promptTemplateFile']
            prompt.write_text(prompt.read_text() + '\nUse only your assigned Codex model.\n')
        recovery = self.root / 'recovery'
        recovery.mkdir()
        refreshed = retry_definitions(self.root, name, recovery) / name
        for ident in ('design', 'design-review', 'implement'):
            node = json.loads((refreshed / f'nodes/node-{ident}.json').read_text())
            self.assertNotIn('Codex model', (refreshed / node['promptTemplateFile']).read_text())

    def test_current_jobs_never_fall_back_to_legacy(self):
        name = generate('hako', self.root)
        bundle = self.root / name
        self.assertTrue(riela_continue.current_policy(bundle))
        with self.assertRaisesRegex(ValueError, 'legacy'):
            riela_continue.terra_copy(bundle, self.root / 'prepared')
        self.assertFalse((self.root / 'prepared').exists())
        quota = ('AdapterExecutionError(code: RielaCore.AdapterExecutionErrorCode.providerError, '
                 'message: "muse exited with status 1: API error 429 Subscription quota exhausted. '
                 '(rate_limit_error)")')
        session = name + '-session-1'
        events = [dict(type='backend_event', backendEventChannel='lifecycle', backendEventType='stop',
                       sessionId=session, workflowId=name, status='running', stepId='implement',
                       currentStepId='implement', nodeId='implement', nodeExecutions=1, executionId='x'),
                  dict(type='session_completed', sessionId=session, workflowId=name, currentStepId='implement',
                       status='failed', exitCode=1, nodeExecutions=1),
                  dict(type='run_result', sessionId=session, target=name, exitCode=1, status='failed',
                       persistedSession=True, failureKind='adapterFailure', error=quota)]
        self.assertIsNone(riela_continue.muse_quota(name, events, bundle))
        # A legacy definition keeps its existing behavior.
        self.edit_node(bundle, 'implement', executionBackend='muse-agent', model='x')
        self.assertFalse(riela_continue.current_policy(bundle))
        self.assertEqual(riela_continue.muse_quota(name, events, bundle), (session, 'implement'))

    def test_interrupted_proof_workflow_reenters_through_revision_never_astra(self):
        name = 'pdf-bridge'
        attempt = self.root
        with patch.object(riela_recovery, 'session', return_value=name + '-session-1'), \
                patch.object(riela_recovery, 'inspect', return_value=('failed', 'implement')), \
                patch.object(riela_recovery.time, 'sleep'):
            self.assertEqual(riela_recovery.next_entry(name, attempt, self.root, {}, proof=True), 'design-revision')
            self.assertEqual(riela_recovery.next_entry(name, attempt, self.root, {}), 'design-review')
        with patch.object(riela_recovery, 'session', return_value=name + '-session-1'), \
                patch.object(riela_recovery, 'inspect', return_value=('failed', 'design')), \
                patch.object(riela_recovery.time, 'sleep'):
            self.assertEqual(riela_recovery.next_entry(name, self.root, self.root, {}), 'design-revision')
        with patch.object(riela_recovery, 'session', return_value=name + '-session-1'), \
                patch.object(riela_recovery, 'inspect', return_value=('cancelled', 'implement')):
            with self.assertRaises(RuntimeError):
                riela_recovery.next_entry(name, self.root, self.root, {}, proof=True)


class Acceptance(Work):
    """Real acceptance logic against local evidence. A route or an echo alone never approves."""

    def checkout(self):
        checkout = self.root / 'checkout'
        (checkout / 'src').mkdir(parents=True)
        (checkout / 'src/a.txt').write_text('a')
        (checkout / 'docs/odin-followup-x').mkdir(parents=True)
        (checkout / 'docs/odin-followup-x/review.md').write_text('approved')
        return checkout

    def receipt(self, source, **changes):
        receipts = self.root / 'verification'
        attempt = receipts / 'attempt.one'
        attempt.mkdir(parents=True, exist_ok=True)
        data = dict(passed=True, exitCode=0, workflow='odin-followup-x', checkout=checkout_binding(source),
                    attempt='attempt.one', inputs=input_digest(source, ('docs/odin-followup-x/',)),
                    errors=[], missing=[])
        data.update(changes)
        (attempt / 'result.json').write_text(json.dumps(data))
        return receipts

    def events(self):
        name = 'odin-followup-x'
        common = dict(workflowId=name, sessionId=name + '-session-1')
        steps = [dict(common, type='step_completed', stepId=s, currentStepId=t)
                 for s, t in [('verify', 'review'), ('review', 'accepted'), ('accepted', 'accepted')]]
        end = dict(common, type='session_completed', currentStepId='accepted', status='completed', exitCode=0)
        result = dict(workflowId=name, session=dict(common, currentStepId='accepted'), status='completed',
                      exitCode=0, rootOutput={'accepted': True})
        log = self.root / 'run.jsonl'
        log.write_text(''.join(json.dumps(e) + '\n' for e in [*steps, end, dict(type='run_result', result=result)]))
        return name, log

    def test_unchanged_verified_inputs_with_fresh_approval_are_accepted(self):
        checkout = self.checkout()
        name, log = self.events()
        confirm_acceptance(name, log, checkout, self.receipt(checkout))
        # Review output and evidence are not source.
        (checkout / 'docs/odin-followup-x/review.md').write_text('approved again')
        confirm_acceptance(name, log, checkout, self.receipt(checkout))

    def test_rejections(self):
        checkout = self.checkout()
        name, log = self.events()
        receipts = self.receipt(checkout)
        (checkout / 'src/a.txt').write_text('changed after verification')
        with self.assertRaisesRegex(ValueError, 'inputs changed'):
            confirm_acceptance(name, log, checkout, receipts)
        (checkout / 'src/a.txt').write_text('a')
        confirm_acceptance(name, log, checkout, receipts)
        (checkout / 'src/new.txt').write_text('untracked source')
        with self.assertRaisesRegex(ValueError, 'inputs changed'):
            confirm_acceptance(name, log, checkout, receipts)
        (checkout / 'src/new.txt').unlink()
        for changes in (dict(passed=False), dict(exitCode=1), dict(workflow='other'), dict(checkout='0' * 16),
                        dict(attempt='attempt.two'), dict(errors=['x']), dict(missing=['x']), dict(inputs='0')):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                confirm_acceptance(name, log, checkout, self.receipt(checkout, **changes))
        for missing in (None, self.root / 'nowhere'):
            with self.assertRaises(ValueError):
                confirm_acceptance(name, log, checkout, missing)
        with self.assertRaises(ValueError):
            confirm_acceptance(name, log)  # an echo-style route alone cannot approve

    def test_forced_terminal_and_incomplete_logs_are_rejected(self):
        checkout = self.checkout()
        name, log = self.events()
        receipts = self.receipt(checkout)
        lines = log.read_text().splitlines()
        log.write_text('\n'.join(lines[1:]) + '\n')  # no verify transition
        with self.assertRaises(ValueError):
            confirm_acceptance(name, log, checkout, receipts)
        log.write_text('')
        with self.assertRaises(ValueError):
            confirm_acceptance(name, log, checkout, receipts)

    def test_terminal_command_checks_the_same_receipt(self):
        namespace = {'__name__': 'accept', 'sys': __import__('sys')}
        checkout = self.checkout()
        receipts = self.receipt(checkout)
        import io
        import contextlib
        import sys
        for mutate, accepted in ((lambda: None, True), (lambda: (checkout / 'src/a.txt').write_text('x'), False)):
            mutate()
            out = io.StringIO()
            with patch.dict(os.environ, {'RIELA_VERIFICATION_DIR': str(receipts)}), \
                    patch.object(sys, 'argv', ['accept', 'odin-followup-x']), \
                    contextlib.redirect_stdout(out):
                old = Path.cwd()
                os.chdir(checkout)
                try:
                    if accepted:
                        exec(compile(ACCEPT_PROGRAM, 'accept', 'exec'), namespace)
                    else:
                        with self.assertRaises(SystemExit):
                            exec(compile(ACCEPT_PROGRAM, 'accept', 'exec'), namespace)
                finally:
                    os.chdir(old)
            self.assertEqual(json.loads(out.getvalue().splitlines()[-1]).get('accepted'), accepted)

    def test_check_receipt_requires_a_receipt(self):
        checkout = self.checkout()
        with self.assertRaisesRegex(ValueError, 'missing verification receipt'):
            check_receipt(self.root / 'none', 'odin-followup-x', checkout)


if __name__ == '__main__':
    unittest.main()
