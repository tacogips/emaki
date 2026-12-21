"""Unattended-check policy: prompts, normalization, runner identity and null stdin."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

from riela_codex import (LEGACY_SCRATCH, PRIOR_SCRATCH, PROVIDERS, SCRATCH, UNATTENDED,
                         normalize_scratch)
from riela_codex_followup import TASKS, generate
import run_riela_codex
from run_riela_codex import job_identity, launch, printable, retry_definitions

SECRET = 'sentinel-secret-value'


def provider_prompts(bundle):
    graph = json.loads((bundle / 'workflow.json').read_text())
    found = {}
    for item in graph['nodes']:
        node = json.loads((bundle / item['nodeFile']).read_text())
        if node.get('executionBackend') in PROVIDERS:
            found[item['id']] = (bundle / node['promptTemplateFile']).read_text()
    return found


class PolicyText(unittest.TestCase):
    def test_variants_collapse_to_one_block_without_consuming_neighbours(self):
        previous = PRIOR_SCRATCH.replace('Leave cleanup to the runner.',
                                         'Let the runner clean its private directory.')
        for old in (PRIOR_SCRATCH, previous, LEGACY_SCRATCH, SCRATCH, previous + UNATTENDED,
                    LEGACY_SCRATCH + SCRATCH + PRIOR_SCRATCH):
            with self.subTest(old=old[:30]):
                text = 'Before. ' + old + 'After {"schema": true}. Keep proof evidence.'
                result = normalize_scratch(text)
                self.assertEqual(result.count(UNATTENDED.rstrip()), 1)
                self.assertEqual(result.count(PRIOR_SCRATCH.rstrip()), 1)
                self.assertTrue(result.startswith('Before. '))
                self.assertIn('After {"schema": true}. Keep proof evidence.', result)
                self.assertEqual(normalize_scratch(result), result)

    def test_policy_forbids_desktop_activity_and_fixed_paths(self):
        for word in ('Terminal', 'Ghostty', '.command', 'activation helpers', 'desktop focus',
                     'fixed volume path', 'TMPDIR', 'raven home', 'pending manual work', 'terminal exit'):
            self.assertIn(word, UNATTENDED)


class GeneratedPrompts(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)

    def test_every_provider_node_has_one_policy_and_regeneration_is_stable(self):
        repo = next(iter(TASKS))
        first = self.root / 'one'
        second = self.root / 'two'
        first.mkdir()
        second.mkdir()
        name = generate(repo, first)
        generate(repo, second)
        prompts = provider_prompts(first / name)
        self.assertLessEqual({'design', 'design-review', 'design-revision', 'implement',
                              'test', 'review'}, set(prompts))
        for ident, text in prompts.items():
            with self.subTest(ident=ident):
                self.assertEqual(text.count(UNATTENDED.rstrip()), 1)
                self.assertEqual(normalize_scratch(text).strip(), text.strip())
        self.assertEqual(prompts, provider_prompts(second / name))

    def test_retry_staging_normalizes_old_prompts_without_touching_source(self):
        repo = next(iter(TASKS))
        name = generate(repo, self.root)
        bundle = self.root / name
        for ident, text in provider_prompts(bundle).items():
            graph = json.loads((bundle / 'workflow.json').read_text())
            node = next(n for n in graph['nodes'] if n['id'] == ident)
            spec = json.loads((bundle / node['nodeFile']).read_text())
            (bundle / spec['promptTemplateFile']).write_text(text.replace(SCRATCH, PRIOR_SCRATCH))
        source = provider_prompts(bundle)
        attempt = self.root / 'attempt'
        attempt.mkdir()
        staged = provider_prompts(retry_definitions(self.root, name, attempt) / name)
        again = self.root / 'again'
        again.mkdir()
        self.assertEqual(provider_prompts(retry_definitions(self.root, name, again) / name), staged)
        for ident, text in staged.items():
            with self.subTest(ident=ident):
                self.assertEqual(text.count(UNATTENDED.rstrip()), 1)
                self.assertNotIn(UNATTENDED.rstrip(), source[ident])
        self.assertEqual(source, provider_prompts(bundle))


class RunnerIdentity(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.physical = self.root / 'physical build root'
        self.physical.mkdir()
        self.link = self.root / 'linked build root'
        self.link.symlink_to(self.physical, target_is_directory=True)
        self.checkout = self.root / 'check out'
        self.checkout.mkdir()
        patcher = patch.dict(os.environ, ODIN_BUILD_ROOT=str(self.link), SECRET_TOKEN=SECRET)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_identity_uses_logical_spelling_and_hides_physical_target(self):
        with run_riela_codex.scratch(self.checkout) as temp:
            line = job_identity('flow\nforged: accepted', temp, self.checkout)
            self.assertTrue(line.startswith('job flow\\x0aforged: accepted scratch '))
            self.assertIn(str(self.link), line)
            self.assertIn(Path(temp).name, line)
            self.assertNotIn(str(self.physical), line)
            self.assertNotIn('\n', line)
            self.assertNotIn(SECRET, line)
            # Runtime scratch stays canonical.
            self.assertTrue(Path(temp).resolve() == Path(temp))
            self.assertTrue(str(temp).startswith(str(self.physical)))

    def test_mismatched_scratch_is_not_reported(self):
        other = self.root / 'elsewhere'
        other.mkdir()
        self.assertIn('(unavailable)', job_identity('w', other, self.checkout))

    def test_control_characters_are_escaped(self):
        self.assertEqual(printable('a\r\nb\x1b '), 'a\\x0d\\x0ab\\x1b\\u2028')

    def run_attempt(self, name, job, code):
        child = Mock(pid=321)
        seen = {}

        def start(command, **kwargs):
            seen.update(kwargs)

            def wait():
                kwargs['stdout'].write('final stdout\n')
                kwargs['stderr'].write('final stderr\n')
                return code
            child.wait.side_effect = wait
            return child
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        with (patch('run_riela_codex.subprocess.run', return_value=validation) as run,
              patch('run_riela_codex.subprocess.Popen', side_effect=start),
              (job / 'lock').open('w') as lock):
            launch(self.root / 'definitions', name, self.checkout, job, 'design', lock)
        self.assertIs(seen['stdin'], subprocess.DEVNULL)
        self.assertIs(run.call_args.kwargs['stdin'], subprocess.DEVNULL)
        return seen

    def test_failure_then_retry_keeps_logs_status_and_identity(self):
        definitions = self.root / 'definitions'
        definitions.mkdir()
        name = generate(next(iter(TASKS)), definitions)
        first = self.root / 'job'
        first.mkdir()
        retry = first / 'retry.1'
        retry.mkdir()
        self.run_attempt(name, first, 7)
        self.run_attempt(name, retry, 0)
        for job, code in ((first, '7'), (retry, '0')):
            self.assertEqual((job / 'exit').read_text(), code)
            self.assertEqual((job / 'run.jsonl').read_text(), 'final stdout\n')
            self.assertEqual((job / 'stderr').read_text(), 'final stderr\n')
            evidence = (job / 'evidence').read_text()
            self.assertIn(f'exit: {code}', evidence)
            self.assertIn('run.jsonl: run.jsonl', evidence)
            self.assertIn(f'job {name} scratch {self.link}', evidence)
            self.assertNotIn(str(self.physical), evidence)
            self.assertNotIn(SECRET, evidence)

    def test_real_child_with_null_stdin_sees_eof_while_pipe_child_gets_json(self):
        probe = 'import sys; sys.stdout.write(repr(sys.stdin.read()))'
        null = subprocess.run([sys.executable, '-c', probe], stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, timeout=30)
        self.assertEqual(null.stdout, "''")
        piped = subprocess.run([sys.executable, '-c', probe], input='{"step":1}',
                               capture_output=True, text=True, timeout=30)
        self.assertEqual(piped.stdout, repr('{"step":1}'))


if __name__ == '__main__':
    unittest.main()
