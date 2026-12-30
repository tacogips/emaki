import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from riela_codex import PROVIDERS, ROLES, prepare, write
from riela_codex_followup import CHECKS, TASKS, VERIFY, generate
from run_riela_codex import (design_entry, check_models, confirm_acceptance, prepare_dependencies,
                             job_environment, scratch, verification_bundle)

ROOT = Path(__file__).resolve().parents[1]


class ScratchAdmission(unittest.TestCase):
    def test_real_raven_accepts_private_scratch(self):
        with tempfile.TemporaryDirectory() as directory:
            checkout = Path(directory) / 'checkout'
            checkout.mkdir()
            raven = checkout / '.raven'
            raven.mkdir(mode=0o700)
            for value in (None, '', str(raven / 'run.explicit')):
                env = dict(os.environ, ODIN_BUILD_ROOT=str(Path(directory) / 'build'),
                           XDG_CONFIG_HOME=str(Path(directory) / 'config'))
                env.pop('RAVEN_BUILD_ROOT', None)
                env.pop('RIELA_VERIFICATION_DIR', None)
                if value is None:
                    env.pop('TMPDIR', None)
                else:
                    env['TMPDIR'] = value
                result = subprocess.check_output(
                    [sys.executable, '-c', VERIFY, str(checkout / 'base'),
                     'null', sys.executable, '-c', 'pass'],
                    cwd=checkout, env=env, text=True)
                self.assertTrue(json.loads(result)['passed'], result)

    def test_verifier_refuses_shared_scratch_before_running_gate(self):
        env = dict(os.environ, TMPDIR='/private/tmp', RIELA_VERIFICATION_DIR='/private/tmp/verification')
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(ROOT), 'null', sys.executable, '-c', 'raise SystemExit(99)'],
            cwd=ROOT, env=env, text=True)
        verdict = json.loads(result)
        self.assertFalse(verdict['passed'])
        self.assertEqual(verdict['exitCode'], 127)
        self.assertIn('admission', verdict['error'])

    def test_verifier_rejects_unset_empty_and_checkout_relative_scratch(self):
        with tempfile.TemporaryDirectory() as directory:
            checkout = Path(directory) / 'checkout'
            checkout.mkdir()
            for value in (None, '', 'tmp', str(checkout / 'tmp')):
                env = dict(os.environ, ODIN_BUILD_ROOT=str(Path(directory) / 'build'),
                           XDG_CONFIG_HOME=str(Path(directory) / 'config'))
                env.pop('RAVEN_BUILD_ROOT', None)
                env.pop('RIELA_VERIFICATION_DIR', None)
                if value is None:
                    env.pop('TMPDIR', None)
                else:
                    env['TMPDIR'] = value
                result = subprocess.check_output(
                    [sys.executable, '-c', VERIFY, str(checkout / 'unused-verifier-base'),
                     'null', sys.executable, '-c', 'raise SystemExit(99)'],
                    cwd=checkout, env=env, text=True)
                verdict = json.loads(result)
                self.assertFalse(verdict['passed'])
                self.assertEqual(verdict['exitCode'], 127)
                self.assertIn('admission', verdict['error'])
            self.assertFalse((checkout / 'unused-verifier-base').exists())


class CodexProfile(unittest.TestCase):
    def setUp(self):
        work = scratch(ROOT)
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        private = scratch(ROOT)
        self.addCleanup(private.cleanup)
        self.private = Path(private.name)

    def verifier_env(self, checkout, base, **overrides):
        checkout = Path(checkout).resolve()
        build = self.private / 'build'
        parent = build / (checkout.name + '-' + hashlib.sha256(os.fsencode(checkout)).hexdigest()[:12])
        parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        temp = Path(tempfile.mkdtemp(prefix='run.', dir=parent))
        job_parent = Path(tempfile.mkdtemp(prefix='job.', dir=self.private))
        workflow = Path(base).name
        job = job_parent / workflow
        job.mkdir(mode=0o700)
        sid = workflow + '-session-1'
        records = [dict(type='session_started', workflowId=workflow, sessionId=sid),
                   dict(type='run_context', sessionId=sid, workflowName=workflow,
                        sessionStore=str(checkout / '.riela/sessions'))]
        (job / 'run.jsonl').write_text(''.join(json.dumps(row) + '\n' for row in records))
        tools = job_parent / 'tools'
        tools.mkdir()
        cli = tools / 'riela'
        current = dict(sessionId=sid, workflowName=workflow, currentStepId='verify',
                       status='running', sessionStore=str(checkout / '.riela/sessions'))
        cli.write_text("#!/bin/sh\nprintf '%s\\n' " + __import__('shlex').quote(json.dumps(current)) + '\n')
        cli.chmod(0o755)
        env = job_environment(checkout, job, str(temp))
        env.update(ODIN_BUILD_ROOT=str(build), **overrides)
        env['PATH'] = str(tools) + os.pathsep + env.get('PATH', '')
        return env

    def test_absent_scratch_uses_configured_prepared_raven(self):
        cwd = self.root / 'checkout'
        cwd.mkdir()
        output = self.root / 'output'
        output.mkdir()
        config = self.root / 'config' / 'raven'
        config.mkdir(parents=True)
        (config / 'config.toml').write_text(
            '[build]\nbuild-dir = ' + json.dumps(str(output / '{workspace-path-hash}')) + '\n')
        expected = output / hashlib.sha256(os.fsencode(cwd.resolve())).hexdigest()[:16]
        expected.mkdir()
        (cwd / '.raven').symlink_to(expected, target_is_directory=True)
        env = dict(os.environ, XDG_CONFIG_HOME=str(config.parent),
                   ODIN_BUILD_ROOT=str(self.root / 'odin build'))
        env.pop('RAVEN_BUILD_ROOT', None)
        env.pop('RIELA_VERIFICATION_DIR', None)
        for value in (None, ''):
            if value is None:
                env.pop('TMPDIR', None)
            else:
                env['TMPDIR'] = value
            result = subprocess.check_output(
                [sys.executable, '-c', VERIFY, str(cwd / 'base'), 'null', sys.executable, '-c', 'pass'],
                cwd=cwd, env=env, text=True)
            self.assertTrue(json.loads(result)['passed'], result)
        for overrides in ({'RAVEN_BUILD_ROOT': str(output / 'wrong')},
                          {'RIELA_VERIFICATION_DIR': str(output / 'verification')},
                          {'TMPDIR': 'relative'}):
            result = subprocess.check_output(
                [sys.executable, '-c', VERIFY, str(cwd / 'base'), 'null', sys.executable, '-c', 'pass'],
                cwd=cwd, env=dict(env, **overrides), text=True)
            self.assertEqual(json.loads(result)['exitCode'], 127, result)

    def test_probe_allocation_uses_checkout_build_parent_and_reclaims_runs(self):
        checkout = self.root / 'probe checkout'
        checkout.mkdir()
        output = self.root / 'raven output'
        output.mkdir()
        target = output / ('probe-checkout-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:16])
        target.mkdir()
        (checkout / '.raven').symlink_to(target, target_is_directory=True)
        build = self.root / 'build root with spaces'
        env = dict(os.environ, ODIN_BUILD_ROOT=str(build), RAVEN_BUILD_ROOT=str(output),
                   XDG_CONFIG_HOME=str(self.root / 'empty config'))
        env.pop('RIELA_VERIFICATION_DIR', None)
        env.pop('TMPDIR', None)
        observed = target / 'observed'
        command = 'import os, pathlib; pathlib.Path(%r).write_text(os.environ["TMPDIR"])' % str(observed)
        probe_record = target / 'probe-path'
        wrapper = """import os, pathlib, subprocess, sys
original = subprocess.Popen
def record(args, **kwargs):
    if args[1:3] == ['builds', 'path']:
        pathlib.Path(os.environ['PROBE_RECORD']).write_text(kwargs['cwd'])
    return original(args, **kwargs)
subprocess.Popen = record
exec(sys.argv.pop(1))
"""
        env['PROBE_RECORD'] = str(probe_record)
        result = subprocess.check_output(
            [sys.executable, '-c', wrapper, VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', command], cwd=checkout, env=env, text=True)
        self.assertTrue(json.loads(result)['passed'], result)
        parent = build / (checkout.name + '-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:12])
        self.assertTrue(probe_record.is_file(), 'Raven lookup wrapper did not fire')
        probe = Path(probe_record.read_text())
        self.assertEqual(probe.parent, parent)
        self.assertTrue(probe.name.startswith('run.'))
        self.assertFalse(probe.exists())
        work = Path(observed.read_text())
        self.assertTrue(work.name.startswith('verify.'))
        self.assertTrue(work.parent.name.startswith('run.'))
        self.assertEqual(work.parent.parent, parent)
        self.assertEqual(list(parent.glob('run.*')), [])

        caller_run = target / 'run.external'
        caller_run.mkdir(mode=0o700)
        sentinel = caller_run / 'caller-owned'
        sentinel.write_text('keep')
        env['TMPDIR'] = str(caller_run)
        probe_record = target / 'external-probe-path'
        env['PROBE_RECORD'] = str(probe_record)
        self.assertFalse(probe_record.exists())
        result = subprocess.check_output(
            [sys.executable, '-c', wrapper, VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', command], cwd=checkout, env=env, text=True)
        self.assertTrue(json.loads(result)['passed'], result)
        external_probe = Path(probe_record.read_text())
        self.assertEqual(external_probe.parent, parent)
        self.assertTrue(external_probe.name.startswith('run.'))
        self.assertFalse(external_probe.exists())
        successful_work = Path(observed.read_text())
        self.assertEqual(successful_work.parent, caller_run)
        self.assertTrue(caller_run.is_dir())
        self.assertEqual(sentinel.read_text(), 'keep')
        self.assertTrue((caller_run / 'verify.log').is_file())
        self.assertFalse(successful_work.exists())
        result = subprocess.check_output(
            [sys.executable, '-c', wrapper, VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', command + '; print("failure evidence marker"); raise SystemExit(7)'], cwd=checkout, env=env, text=True)
        verdict = json.loads(result)
        self.assertFalse(verdict['passed'])
        self.assertEqual(verdict['exitCode'], 7)
        self.assertTrue(Path(verdict['log']).is_file())
        self.assertIn('failure evidence marker', Path(verdict['log']).read_text())
        failed_work = Path(observed.read_text())
        self.assertEqual(failed_work.parent, caller_run)
        self.assertNotEqual(failed_work, successful_work)
        self.assertTrue(failed_work.is_dir())
        self.assertTrue((caller_run / 'verify.log').is_file())
        self.assertEqual((caller_run / 'verify.log').read_text(), Path(verdict['log']).read_text())
        self.assertEqual(sentinel.read_text(), 'keep')

    def test_probe_rejects_lexical_link_mismatch_before_child_launch(self):
        checkout = self.root / 'lexical checkout'
        checkout.mkdir()
        output = self.root / 'output lexical'
        output.mkdir()
        target = output / ('lexical-checkout-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:16])
        target.mkdir()
        elsewhere = self.root / 'elsewhere'
        elsewhere.mkdir()
        (elsewhere / target.name).mkdir()
        (output / 'alias').symlink_to(elsewhere / 'nested', target_is_directory=True)
        (elsewhere / 'nested').mkdir()
        (checkout / '.raven').symlink_to(output / 'alias' / '..' / target.name)
        sentinel = self.root / 'child-launched'
        env = dict(os.environ, ODIN_BUILD_ROOT=str(self.root / 'build lexical'),
                   RAVEN_BUILD_ROOT=str(output), XDG_CONFIG_HOME=str(self.root / 'no config'))
        env.pop('TMPDIR', None)
        env.pop('RIELA_VERIFICATION_DIR', None)
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(checkout / 'base'), 'null', sys.executable,
             '-c', 'from pathlib import Path; Path(%r).touch()' % str(sentinel)],
            cwd=checkout, env=env, text=True)
        self.assertEqual(json.loads(result)['exitCode'], 127, result)
        self.assertFalse(sentinel.exists())
        self.assertEqual(list(target.iterdir()), [])
        self.assertEqual(list((elsewhere / target.name).iterdir()), [])

    def test_terminal_emphasis_attempt_logs_are_preserved(self):
        tools = self.root / 'tools'
        tools.mkdir()
        mise = tools / 'mise'
        mise.write_text('#!/bin/sh\nif [ "$2" = builds:prepare ]; then mkdir -p .raven; exit 0; fi\necho stub-failure\nexit 1\n')
        mise.chmod(0o755)
        env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ['PATH'])
        verifier = ROOT / '.riela/workflows/terminal-emphasis/verify.py'
        logs = []
        for _ in range(2):
            result = subprocess.run([sys.executable, '-B', str(verifier)], cwd=self.root,
                                    env=env, capture_output=True, text=True, check=True)
            report = json.loads(result.stdout)
            self.assertFalse(report['passed'])
            logs.append(Path(report['log']))
        self.assertNotEqual(*logs)
        for log in logs:
            self.assertIn('stub-failure', (self.root / log).read_text())
            self.assertIn('exit 1', (self.root / log).read_text())

    def test_terminal_mutation_trees_use_private_scratch(self):
        import importlib.util
        from types import SimpleNamespace
        from unittest.mock import Mock
        spec = importlib.util.spec_from_file_location(
            'emphasis_check', ROOT / 'odin/terminal/emphasis/check.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        scratch_dir = self.root / 'scratch'
        evidence = self.root / 'evidence'
        scratch_dir.mkdir()
        evidence.mkdir()
        gate = SimpleNamespace(scratch=scratch_dir, evidence=evidence,
                               facts={'closure': {'view': ['odin/terminal/view', 'odin/terminal'],
                                                  'app': [], 'consumer': []}})
        tree = module.copy_closure(gate, 'example', ['odin/terminal/view'])
        self.assertTrue(tree.is_relative_to(scratch_dir))
        self.assertTrue((tree / 'odin/terminal/view/ink.odin').is_file())
        source = (module.PKG / 'Mapping.lean').read_text().splitlines()
        line = next(i for i, text in enumerate(source, 1)
                    if text.startswith('theorem oblique_iff_visible_and_italic'))
        gate.run = Mock(side_effect=[(1, f'Mapping.lean:{line}:1: error: unsolved goals', ''),
                                     (0, '', '')])
        with patch.object(module, 'MUTANTS', []), patch.object(module, 'hash_sources', return_value={}):
            module.stage_controls(gate, [], {})
        mutant = scratch_dir / 'mut/lean/Mapping.lean'
        self.assertTrue(mutant.is_file())
        self.assertEqual(gate.run.call_args_list[0].args[1][-1], mutant)
        self.assertEqual(list(evidence.iterdir()), [])

    def test_imported_hashed_run_guidance_preserves_evidence(self):
        from riela_codex import normalize_scratch
        text = ('Resolve the hashed root with python3 -B scripts/odin_paths.py and use a private '
                'run.XXXXXXXX directory there for TMPDIR, TMP and TEMP. Preserve ODIN_BUILD_ROOT. '
                'Keep binaries, ITF, fixtures and logs under .raven.')
        result = normalize_scratch(text)
        self.assertNotIn('run.XXXXXXXX', result)
        self.assertIn('inherited private TMPDIR', result)
        self.assertIn('Keep binaries, ITF, fixtures and logs under .raven.', result)
        self.assertEqual(result, normalize_scratch(result))

    def test_older_guidance_preserves_raven_evidence(self):
        from riela_codex import normalize_scratch
        text = ("Follow the temporary directory policy in AGENTS.md for HOME and TMPDIR. "
                "Use scoped\ntemporary directories and Raven evidence as in AGENTS.md. "
                "Keep reports under .raven.")
        result = normalize_scratch(text)
        self.assertNotIn("policy in AGENTS.md", result)
        self.assertNotIn("scoped\ntemporary", result)
        self.assertIn("Raven evidence in the actual Raven output", result)
        self.assertIn("Keep reports under .raven.", result)
        self.assertEqual(result, normalize_scratch(result))

    def test_symlink_bundle_roots_are_rejected(self):
        from run_riela_codex import retry_definitions
        name = generate('hako', self.root)
        source = self.root / name
        alias_dir = self.root / 'aliases'
        alias_dir.mkdir()
        alias = alias_dir / name
        alias.symlink_to(source, target_is_directory=True)
        with self.assertRaisesRegex(ValueError, 'symlink bundle root'):
            prepare(alias, self.root / 'prepared')
        with self.assertRaisesRegex(ValueError, 'symlink bundle root'):
            retry_definitions(alias_dir, name, self.root / 'attempt')

    def test_symlink_workflow_graph_is_rejected(self):
        name = generate('hako', self.root)
        source = self.root / name
        graph = source / 'workflow.json'
        saved = self.root / 'saved.json'
        graph.rename(saved)
        graph.symlink_to(saved)
        with self.assertRaisesRegex(ValueError, 'symlink workflow graph'):
            prepare(source, self.root / 'prepared')

    def test_raven_configured_path_preserves_trailing_space(self):
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
        config = self.root / 'config' / 'raven'
        config.mkdir(parents=True)
        (config / 'config.toml').write_text(
            '[build]\nbuild-dir = ' + json.dumps(str(self.root / 'output' / '{workspace-path-hash} ')) + '\n')
        env = dict(os.environ, XDG_CONFIG_HOME=str(config.parent))
        env.pop('RAVEN_BUILD_ROOT', None)
        bundle = self.root / generate('hako', self.root)
        verification_bundle(bundle, cwd, self.root / 'job', env)
        import raven_home
        expected = raven_home.configured_dir(cwd, env)
        self.assertTrue(str(expected).endswith(' '))
        self.assertTrue(expected.is_dir())
        self.assertFalse((cwd / '.raven').exists())
        self.assertFalse((cwd / '_apalache-out').exists())
        env['ODIN_BUILD_ROOT'] = str(self.root / 'odin build')
        env.pop('TMPDIR', None)
        env.pop('RIELA_VERIFICATION_DIR', None)
        marker = self.root / 'verifier-child-ran'
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(cwd / 'base'), 'null', sys.executable,
             '-c', 'from pathlib import Path; Path(%r).touch()' % str(marker)],
            cwd=cwd, env=env, text=True)
        self.assertTrue(json.loads(result)['passed'], result)
        self.assertTrue(marker.exists())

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
        (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
        self.assertEqual(verification_bundle(bundle, cwd, job, env), bundle)
        link = cwd / '.raven'
        import raven_home
        destination = raven_home.configured_dir(cwd, env)
        self.assertTrue(destination.is_dir())
        self.assertFalse(os.path.lexists(link))
        for source in (bundle / 'nodes').glob('*.json'):
            node = json.loads(source.read_text())
            if node['id'] in ('implement', 'test'):
                self.assertEqual(node['variables']['claudeAdditionalArgs'],
                                 ['--add-dir', str(destination)])
        link.symlink_to(destination)
        self.assertEqual(verification_bundle(bundle, cwd, job, env), bundle)
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.resolve(strict=True), destination)
        link.unlink()
        link.symlink_to(self.root / 'missing')
        with self.assertRaisesRegex(ValueError, 'Raven output conflict'):
            verification_bundle(bundle, cwd, job, env)
        self.assertTrue(link.is_symlink())
        self.assertEqual(link.readlink(), self.root / 'missing')

    def test_retry_excludes_outputs_and_replaces_old_guidance(self):
        from run_riela_codex import retry_definitions
        from riela_codex import LEGACY_SCRATCH, SCRATCH
        name = generate('hako', self.root)
        source = self.root / name
        prompt = source / 'prompts/test.md'
        prompt.write_text(LEGACY_SCRATCH)
        nested = source / 'nested'
        (nested / '.raven').mkdir(parents=True)
        (nested / '.raven/evidence').write_text('keep')
        attempt = self.root / 'private temp'
        dest = retry_definitions(self.root, name, attempt) / name
        self.assertEqual((dest / 'prompts/test.md').read_text().strip(), SCRATCH.strip())
        self.assertFalse((dest / 'nested/.raven').exists())
        self.assertEqual((nested / '.raven/evidence').read_text(), 'keep')

    def test_imported_scratch_guidance_is_superseded_idempotently(self):
        from riela_codex import LEGACY_SCRATCH, SCRATCH, normalize_scratch
        text = ('Before. Keep scratch under .raven, never in the home directory. '
                'Use unique .raven directories for scratch. '
                'Use unique scratch directories under .raven. '
                'Use private .raven runs and hashed build roots. '
                'Place temporary artifacts into unique .raven directories. Read .raven/proof.log. '
                + LEGACY_SCRATCH + SCRATCH + 'After.')
        result = normalize_scratch(text)
        self.assertEqual(result.count(SCRATCH.rstrip()), 1)
        self.assertIn('Read .raven/proof.log.', result)
        self.assertNotIn('scratch directories under .raven', result)
        self.assertNotIn('private .raven runs', result)
        self.assertNotIn('unique .raven directories', result)
        self.assertIn('Before.', result)
        self.assertIn('After.', result)
        self.assertEqual(normalize_scratch(result), result)

    def test_older_readme_directives_with_line_breaks(self):
        from riela_codex import normalize_scratch, SCRATCH
        samples = [
            'Before. Keep all generated files in Raven home. After.',
            'Keep binaries and evidence under .raven and temporary files in a private run directory from scripts/odin_paths.py before changing HOME.',
            'Use checkout-specific scratch\nfrom AGENTS.md and Raven home.',
            'Use checkout-specific scratch as in AGENTS.md and Raven\nhome for evidence.',
            'For cleanup use only a\nprivate temporary directory created for that invocation under the hashed Odin\nbuild root. Preserve prior run logs.',
            'the wrapper prepares a private Ember copy under `.raven`.',
        ]
        for sample in samples:
            with self.subTest(sample=sample):
                result = normalize_scratch(sample)
                self.assertIn('TMPDIR', result)
                self.assertNotIn('checkout-specific scratch', result)
                self.assertNotIn('hashed Odin', result)
                self.assertNotIn('copy under `.raven`', result)
                self.assertEqual(result.count(SCRATCH.rstrip()), 1)
                self.assertEqual(normalize_scratch(result), result)

    def test_bundle_artifact_filter(self):
        from riela_codex import ignore_bundle_artifacts
        names = ['x.obj', 'x.dSYM', 'x.pdb', 'x.exe', 'x.olean', 'x.ilean',
                 '.raven', '_apalache-out', '.riela', 'bin', 'source.odin']
        self.assertEqual(ignore_bundle_artifacts(self.root, names), set(names[:-1]))

    def test_legacy_scratch_preserves_evidence_instructions(self):
        from riela_codex import normalize_scratch
        samples = [
            'Use private .raven runs and hashed build roots as in scripts/odin_paths.py. Next.',
            'Use the hashed directory printed by `python3 -B scripts/odin_paths.py` for temp scratch, never HOME root.',
            'Use .raven for verification artifacts and the hashed directory printed by `python3 -B scripts/odin_paths.py` for scratch. Keep scope.',
            'Use scripts/odin_paths.py for hashed scratch and .raven for verification output.',
            'Use hashed scratch through scripts/odin_paths.py, and .raven for verification output.',
        ]
        for sample in samples:
            with self.subTest(sample=sample):
                result = normalize_scratch(sample)
                self.assertNotIn('hashed', result)
                self.assertIn('TMPDIR', result)
                if 'verification' in sample:
                    self.assertIn('.raven for verification', result)
                self.assertEqual(result, normalize_scratch(result))

    def test_page_and_terminal_legacy_inline_guidance(self):
        from riela_codex import normalize_scratch, SCRATCH
        text = ('Write only under odin/page_catalog/ and scratch under .raven. '
                'Do not modify siblings. Keep generated verification artifacts under .raven '
                'and all other scratch under the hashed directory printed by '
                '`python3 -B scripts/odin_paths.py` with explicit absolute templates. '
                'Read .raven/proof.log.')
        result = normalize_scratch(text)
        self.assertIn('Write only under odin/page_catalog/ and scratch under private TMPDIR.', result)
        self.assertIn('Keep generated verification artifacts under .raven and all other scratch under private TMPDIR.', result)
        self.assertIn('Read .raven/proof.log.', result)
        self.assertEqual(result.count(SCRATCH.rstrip()), 1)
        self.assertEqual(normalize_scratch(result), result)

    def test_legacy_scratch_guidance_preserves_evidence(self):
        from riela_codex import normalize_scratch
        text = ('When using a clean Odin snapshot, copy the verified .raven/media-reference directory into the snapshot first. '
                'Use only checkout-hashed scratch and Raven home for evidence. '
                'a disposable synthetic coordinator fixture below .raven. Read .raven/proof.log.')
        result = normalize_scratch(text)
        self.assertNotIn('copy the verified', result)
        self.assertIn('media-reference directory under the output reported by raven home in the original checkout', result)
        self.assertIn('private TMPDIR for scratch and Raven home for evidence', result)
        self.assertIn('fixture under private TMPDIR', result)
        self.assertIn('Read .raven/proof.log.', result)
        self.assertEqual(normalize_scratch(result), result)

    def test_fresh_and_retry_copies_exclude_nested_artifacts(self):
        from run_riela_codex import retry_definitions
        name = generate('hako', self.root)
        source = self.root / name
        nested = source / 'nested'
        nested.mkdir()
        for artifact in ('.raven', '_apalache-out', '.riela', 'build'):
            (nested / artifact).mkdir()
            (nested / artifact / 'evidence').write_text('preserve')
        (nested / 'source.txt').write_text('source')
        (nested / 'binary').write_bytes(b'\x7fELFbinary')
        (nested / 'alias').symlink_to(nested / 'source.txt')
        prepared = self.root / 'prepared'
        prepared.mkdir()
        fresh = prepare(source, prepared)
        retry = retry_definitions(self.root, name, self.root / 'attempt') / name
        for copy in (fresh, retry):
            self.assertEqual(sorted(p.name for p in (copy / 'nested').iterdir()), ['source.txt'])
        self.assertEqual((nested / '.raven/evidence').read_text(), 'preserve')

    def test_extensionless_binary_is_excluded(self):
        from riela_codex import ignore_bundle_artifacts
        (self.root / 'raven-boot').write_bytes(b'\x7fELFbinary')
        (self.root / 'script').write_text('#!/bin/sh\n')
        self.assertEqual(ignore_bundle_artifacts(self.root, ['raven-boot', 'script']), {'raven-boot'})

    def test_raven_destination_file_has_actionable_conflict(self):
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
        bundle = self.root / generate('hako', self.root)
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root / 'output with spaces'))
        expected = Path(subprocess.check_output([str(ROOT / 'bin/raven'), 'builds', 'path', '--project', str(cwd)], env=env, text=True).strip())
        expected.parent.mkdir(parents=True)
        expected.write_text('preserve')
        with self.assertRaisesRegex(ValueError, 'reconcile existing output when idle'):
            verification_bundle(bundle, cwd, self.root / 'job', env)
        self.assertEqual(expected.read_text(), 'preserve')
        self.assertFalse((cwd / '.raven').exists())

    def test_destination_conflict_does_not_create_checkout_link(self):
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
        bundle = self.root / generate('hako', self.root)
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root / 'output with spaces'))
        helper = ROOT / 'bin/raven'
        expected = Path(subprocess.check_output([str(helper), 'builds', 'path', '--project', str(cwd)], env=env, text=True).strip())
        expected.mkdir(parents=True)
        (expected / '_apalache-out').write_text('preserve')
        with self.assertRaisesRegex(ValueError, 'Raven output conflict'):
            verification_bundle(bundle, cwd, self.root / 'job', env)
        self.assertFalse((cwd / '.raven').exists())
        self.assertEqual((expected / '_apalache-out').read_text(), 'preserve')

    def test_unrelated_write_grant_is_rejected(self):
        cwd = self.root / 'project'
        cwd.mkdir()
        bundle = self.root / generate('hako', self.root)
        node_path = bundle / 'nodes/node-implement.json'
        node = json.loads(node_path.read_text())
        node.setdefault('variables', {})['claudeAdditionalArgs'] = ['--add-dir', str(self.root)]
        write(node_path, node)
        with self.assertRaisesRegex(ValueError, 'invalid --add-dir'):
            verification_bundle(bundle, cwd, self.root / 'job', dict(os.environ))

    def test_alternate_and_incomplete_write_grants_are_rejected(self):
        cwd = self.root / 'project'
        cwd.mkdir()
        bundle = self.root / generate('hako', self.root)
        node_path = bundle / 'nodes/node-implement.json'
        for args in (['--add-dir=' + str(self.root)], ['--add-dir'], ['--add-dir', '--other']):
            with self.subTest(args=args):
                node = json.loads(node_path.read_text())
                node.setdefault('variables', {})['claudeAdditionalArgs'] = args
                write(node_path, node)
                with self.assertRaisesRegex(ValueError, '--add-dir'):
                    verification_bundle(bundle, cwd, self.root / 'job', dict(os.environ))

    def test_exact_output_grant_rejected_for_ineligible_worker(self):
        cwd = self.root / 'project'
        cwd.mkdir()
        (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
        bundle = self.root / generate('hako', self.root)
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root / 'external output'))
        helper = ROOT / 'bin/raven'
        expected = subprocess.check_output(
            [str(helper), 'builds', 'path', '--project', str(cwd)],
            env=env, text=True).removesuffix('\n')
        graph = json.loads((bundle / 'workflow.json').read_text())
        item = next(item for item in graph['nodes'] if item['id'] == 'implement')
        path = bundle / item['nodeFile']
        node = json.loads(path.read_text())
        node['agentSandbox'] = 'read-only'
        node.setdefault('variables', {})['claudeAdditionalArgs'] = ['--add-dir', expected]
        write(path, node)
        with self.assertRaisesRegex(ValueError, 'invalid --add-dir'):
            verification_bundle(bundle, cwd, self.root / 'job', env)

    def test_non_raven_checkout_launch_configuration_needs_no_output(self):
        cwd = self.root / 'ordinary project'
        cwd.mkdir()
        (cwd / 'mise.toml').write_text('[tasks.example]\nrun="true"\n')
        bundle = self.root / generate('hako', self.root)
        verification_bundle(bundle, cwd, self.root / 'job', dict(os.environ))
        self.assertFalse((cwd / '.raven').exists())
        node = json.loads((bundle / 'nodes/node-implement.json').read_text())
        self.assertNotIn('--add-dir', node.get('variables', {}).get('claudeAdditionalArgs', []))

    def test_managed_checkout_rejects_existing_output_paths(self):
        bundle = self.root / generate('hako', self.root)
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root / 'external output'))
        for name in ('.raven', '_apalache-out'):
            for kind in ('directory', 'file', 'dangling', 'mismatched'):
                with self.subTest(name=name, kind=kind):
                    cwd = self.root / (name.replace('.', 'dot') + kind)
                    cwd.mkdir()
                    (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
                    path = cwd / name
                    if kind == 'directory':
                        path.mkdir()
                        (path / 'evidence').write_text('keep')
                    elif kind == 'file':
                        path.write_text('keep')
                    else:
                        target = self.root / (kind + name.replace('.', 'dot'))
                        if kind == 'mismatched':
                            target.mkdir(exist_ok=True)
                        path.symlink_to(target, target_is_directory=True)
                    with self.assertRaisesRegex(ValueError, 'Raven output conflict'):
                        verification_bundle(bundle, cwd, self.root / 'job', env)
                    if kind == 'directory':
                        self.assertEqual((path / 'evidence').read_text(), 'keep')
                    elif kind == 'file':
                        self.assertEqual(path.read_text(), 'keep')
                    else:
                        self.assertTrue(path.is_symlink())

    def test_failed_validation_relaunch_preserves_transcript(self):
        from run_riela_codex import run
        definitions = self.root / 'definitions'
        definitions.mkdir()
        name = generate('hako', definitions)
        cwd = self.root / 'project'
        cwd.mkdir()
        attempts = []
        def launch(_definitions, _name, _cwd, attempt, _entry, _lock):
            attempts.append(attempt)
            (attempt / 'validation').write_text('failed' if len(attempts) == 1 else 'passed')
            if len(attempts) == 1:
                raise ValueError('invalid workflow')
        with patch('run_riela_codex.launch', side_effect=launch), \
             patch('run_riela_codex.accepted', return_value=True):
            with self.assertRaisesRegex(ValueError, 'invalid workflow'):
                run(self.root, name, cwd)
            run(self.root, name, cwd)
        self.assertNotEqual(attempts[0], attempts[1])
        self.assertEqual((attempts[0] / 'validation').read_text(), 'failed')
        self.assertEqual((attempts[1] / 'validation').read_text(), 'passed')

    def test_launch_rejects_unverified_grant_before_validation(self):
        from run_riela_codex import launch
        import tempfile
        name = generate('hako', self.root)
        node_path = self.root / name / 'nodes/node-implement.json'
        node = json.loads(node_path.read_text())
        node.setdefault('variables', {})['claudeAdditionalArgs'] = ['--add-dir', str(self.root / 'unrelated')]
        write(node_path, node)
        private = self.root / 'private'
        private.mkdir()
        for config in ('missing', 'reference'):
            with self.subTest(config=config):
                cwd = self.root / (config + ' project')
                cwd.mkdir()
                if config == 'reference':
                    (cwd / 'mise.toml').write_text('[tasks.example]\nrun="mise run builds:prepare"\n')
                job = self.root / (config + ' job')
                job.mkdir()
                with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
                      patch('run_riela_codex.prepare_dependencies'),
                      patch('run_riela_codex.subprocess.run', wraps=subprocess.run) as validate,
                      patch('run_riela_codex.subprocess.Popen', wraps=subprocess.Popen) as worker):
                    with self.assertRaisesRegex(ValueError, 'invalid --add-dir'):
                        launch(self.root, name, cwd, job, 'design', None)
                self.assertFalse(any(call.args[0][0] == 'riela' for call in validate.call_args_list))
                self.assertFalse(any(call.args[0][0] == 'riela' for call in worker.call_args_list))
                self.assertFalse((cwd / '.raven').exists())
                self.assertEqual(list(private.iterdir()), [])

    def test_launch_preflight_matrix(self):
        from run_riela_codex import launch
        import tempfile
        from unittest.mock import Mock
        name = generate('hako', self.root)
        private = self.root / 'matrix-private'
        private.mkdir()
        real_run = subprocess.run
        real_check = subprocess.check_output
        real_popen = subprocess.Popen
        stub_dir = self.root / 'mise stub'
        stub_dir.mkdir()
        stub = stub_dir / 'mise'
        stub.write_text('#!/bin/sh\nprintf \'%s\\n\' invoked >> "$MISE_STUB_LOG"\nshift 3\nexec "$MISE_STUB_PYTHON" "$@"\n')
        stub.chmod(0o755)
        cases = [('missing', 'absent', None, False), ('missing', 'internal', None, False),
                 ('reference', 'absent', None, False), ('reference', 'internal', None, False),
                 ('reference', 'matching', None, False), ('missing', 'wrong', None, False),
                 ('reference', 'internal', 'unrelated', False),
                 ('managed', 'absent', 'malformed', False),
                 ('managed', 'absent', 'unrelated', False),
                 ('managed', 'absent', 'ineligible', False),
                 ('managed', 'absent', None, True), ('reference', 'absent', None, True)]
        for index, (config, output_kind, grant, old) in enumerate(cases):
            with self.subTest(config=config, output=output_kind, grant=grant, old=old):
                cwd = self.root / f'matrix project {index}'
                cwd.mkdir()
                if config != 'missing':
                    (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n' if config == 'managed' else '[tasks.example]\nrun="mise run builds:prepare"\n')
                env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root / f'matrix output {index}'))
                env.update(PATH=str(stub_dir) + os.pathsep + env['PATH'],
                           MISE_STUB_LOG=str(self.root / f'mise-log-{index}'),
                           MISE_STUB_PYTHON=sys.executable)
                expected = Path(real_check([str(ROOT / 'bin/raven'), 'builds', 'path', '--project', str(cwd)], env=env, text=True).strip())
                if output_kind == 'internal':
                    (cwd / '.raven').mkdir()
                elif output_kind in ('matching', 'wrong'):
                    target = expected if output_kind == 'matching' else self.root / f'wrong {index}'
                    target.mkdir(parents=True)
                    (cwd / '.raven').symlink_to(target, target_is_directory=True)
                node_path = self.root / name / 'nodes/node-implement.json'
                node = json.loads(node_path.read_text())
                node['agentSandbox'] = 'read-only' if grant == 'ineligible' else 'workspace-write'
                node.setdefault('variables', {})['claudeAdditionalArgs'] = (['--add-dir'] if grant == 'malformed' else ['--add-dir', str(expected if grant == 'ineligible' else self.root / 'unrelated')] if grant else [])
                write(node_path, node)
                job = self.root / f'matrix job {index}'
                job.mkdir()
                calls = []
                def run(command, **kwargs):
                    if command[0] == 'riela':
                        calls.append('validate')
                        staged = Path(command[command.index('--workflow-definition-dir') + 1]) / name
                        graph = json.loads((staged / 'workflow.json').read_text())
                        for item in graph['nodes']:
                            n = json.loads((staged / item['nodeFile']).read_text())
                            args = n.get('variables', {}).get('claudeAdditionalArgs', [])
                            eligible = item['id'] in ('implement', 'test', 'optimize') and n.get('executionBackend') == 'claude-code-agent' and n.get('agentSandbox') == 'workspace-write'
                            self.assertEqual(args.count('--add-dir'), int(eligible and (config == 'managed' or output_kind == 'matching')))
                            if '--add-dir' in args:
                                self.assertEqual(args[args.index('--add-dir') + 1], str(expected))
                        return Mock(returncode=0, stdout='{"valid": true}', stderr='')
                    return real_run(command, **kwargs)
                def check(command, **kwargs):
                    return real_check(command, **kwargs)
                def start(command, **kwargs):
                    if command[0] != 'riela':
                        return real_popen(command, **kwargs)
                    calls.append('worker')
                    child = Mock(pid=123)
                    child.wait.return_value = 0
                    return child
                fails = grant is not None or output_kind == 'wrong'
                with (patch.dict(os.environ, env),
                      patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
                      patch('run_riela_codex.prepare_dependencies'),
                      patch('run_riela_codex.sys.version_info', (3, 10) if old else sys.version_info),
                      patch('run_riela_codex.subprocess.check_output', side_effect=check),
                      patch('run_riela_codex.subprocess.run', side_effect=run),
                      patch('run_riela_codex.subprocess.Popen', side_effect=start),
                      (job / 'lock').open('w') as lock):
                    if fails:
                        with self.assertRaises(ValueError):
                            launch(self.root, name, cwd, job, 'design', lock)
                    else:
                        launch(self.root, name, cwd, job, 'design', lock)
                self.assertEqual('validate' in calls, not fails)
                self.assertEqual('worker' in calls, not fails)
                if old:
                    self.assertIn('invoked', Path(env['MISE_STUB_LOG']).read_text())
                if config != 'managed' and output_kind == 'absent':
                    self.assertFalse((cwd / '.raven').exists())
                    self.assertFalse((cwd / '_apalache-out').exists())
                self.assertEqual(list(private.iterdir()), [])

    def test_launch_cleans_private_scratch_after_preflight_error(self):
        from run_riela_codex import launch
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        private = self.root / 'private root'
        private.mkdir()
        import tempfile
        def make_scratch(_cwd):
            return tempfile.TemporaryDirectory(dir=private, prefix='run.')
        with patch('run_riela_codex.scratch', side_effect=make_scratch), \
             patch('run_riela_codex.prepare_dependencies', side_effect=ValueError('injected')):
            with self.assertRaisesRegex(ValueError, 'injected'):
                launch(self.root, name, cwd, job, 'design', None)
        self.assertEqual(list(private.iterdir()), [])

    def test_launch_conflict_preserves_evidence_and_never_starts_worker(self):
        from run_riela_codex import launch
        import tempfile
        name = generate('hako', self.root)
        private = self.root / 'private'
        private.mkdir()
        for entry in ('.raven', '_apalache-out'):
            for kind in ('directory', 'file', 'dangling', 'mismatched'):
                with self.subTest(entry=entry, kind=kind):
                    cwd = self.root / (entry.replace('.', 'dot') + '-' + kind + ' project')
                    cwd.mkdir()
                    (cwd / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
                    path = cwd / entry
                    target = self.root / (entry.replace('.', 'dot') + '-' + kind + '-target')
                    if kind == 'directory':
                        path.mkdir()
                        (path / 'proof').write_text('preserve')
                    elif kind == 'file':
                        path.write_text('preserve')
                    else:
                        if kind == 'mismatched':
                            target.mkdir()
                            (target / 'proof').write_text('preserve')
                        path.symlink_to(target, target_is_directory=True)
                    job = self.root / (cwd.name + '-job')
                    job.mkdir()
                    with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
                          patch('run_riela_codex.prepare_dependencies'),
                          patch('run_riela_codex.subprocess.Popen', wraps=subprocess.Popen) as worker):
                        with self.assertRaises(ValueError) as error:
                            launch(self.root, name, cwd, job, 'design', None)
                    self.assertIn('Raven output conflict', str(error.exception))
                    self.assertIn(str(path), str(error.exception))
                    expected = Path(subprocess.check_output(
                        [str(ROOT / 'bin/raven'), 'builds', 'path', '--project', str(cwd)],
                        text=True).removesuffix('\n'))
                    destination = expected if entry == '.raven' else expected / '_apalache-out'
                    self.assertIn(f'expected {destination}', str(error.exception))
                    self.assertFalse(any(call.args[0][0] == 'riela' for call in worker.call_args_list))
                    if kind == 'directory':
                        self.assertEqual((path / 'proof').read_text(), 'preserve')
                    elif kind == 'file':
                        self.assertEqual(path.read_text(), 'preserve')
                    else:
                        self.assertTrue(path.is_symlink())
                        self.assertEqual(path.readlink(), target)
                        if kind == 'mismatched':
                            self.assertEqual({p.name for p in target.iterdir()}, {'proof'})
                            self.assertEqual((target / 'proof').read_text(), 'preserve')
                    self.assertEqual(list(private.iterdir()), [])

    def test_launch_cleans_staged_bundle_after_raven_setup_error(self):
        from run_riela_codex import launch
        import tempfile
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        private = self.root / 'private'
        private.mkdir()
        sentinel = private / 'sentinel'
        sentinel.write_text('keep')
        def fail_setup(bundle, project, run, env):
            self.assertTrue(Path(bundle).exists())
            self.assertTrue(Path(env['TMPDIR']).is_dir())
            raise ValueError('injected Raven setup failure')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.verification_bundle', side_effect=fail_setup)):
            with self.assertRaisesRegex(ValueError, 'injected Raven setup failure'):
                launch(self.root, name, cwd, job, 'design', None)
        self.assertEqual(list(private.iterdir()), [sentinel])
        self.assertEqual(sentinel.read_text(), 'keep')

    def test_validation_timeout_preserves_output_across_next_attempt(self):
        from run_riela_codex import launch
        import subprocess
        import tempfile
        from unittest.mock import Mock
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        retry = job / 'retry'
        retry.mkdir()
        private = self.root / 'private'
        private.mkdir()
        timeout = subprocess.TimeoutExpired(['riela'], 180, output=b'partial stdout\n', stderr=b'partial stderr\n')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', side_effect=[timeout, Mock(returncode=1, stdout='{}', stderr='retry failed')]),
              patch('run_riela_codex.subprocess.Popen') as start):
            with self.assertRaises(subprocess.TimeoutExpired):
                launch(self.root, name, cwd, job, 'design', None)
            first = (job / 'validation').read_text()
            with self.assertRaisesRegex(ValueError, 'invalid workflow'):
                launch(self.root, name, cwd, retry, 'design', None)
        start.assert_not_called()
        self.assertIn('partial stdout\npartial stderr\n', first)
        self.assertIn('timed out', first)
        self.assertEqual((job / 'validation').read_text(), first)
        self.assertIn('retry failed', (retry / 'validation').read_text())
        self.assertIn('Validation exit status: 1', (retry / 'validation').read_text())
        self.assertEqual(list(private.iterdir()), [])

    def test_launch_preserves_existing_log_when_start_logging_fails(self):
        from run_riela_codex import launch
        import tempfile
        from unittest.mock import Mock
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        (job / 'run.jsonl').write_text('failed evidence\n')
        private = self.root / 'private'
        private.mkdir()
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=validation),
              patch('run_riela_codex.subprocess.Popen') as start,
              (job / 'lock').open('w') as lock):
            with self.assertRaises(FileExistsError):
                launch(self.root, name, cwd, job, 'design', lock)
        start.assert_not_called()
        self.assertEqual((job / 'run.jsonl').read_text(), 'failed evidence\n')
        self.assertEqual(list(private.iterdir()), [])

    def test_launch_preserves_existing_stderr(self):
        from run_riela_codex import launch
        import tempfile
        from unittest.mock import Mock
        cwd = self.root / 'project'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        (job / 'stderr').write_text('existing stderr evidence\n')
        private = self.root / 'private'
        private.mkdir()
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=validation),
              patch('run_riela_codex.subprocess.Popen') as start,
              (job / 'lock').open('w') as lock):
            with self.assertRaises(FileExistsError):
                launch(self.root, name, cwd, job, 'design', lock)
        start.assert_not_called()
        self.assertEqual((job / 'stderr').read_text(), 'existing stderr evidence\n')
        self.assertFalse((job / 'run.jsonl').exists())
        self.assertEqual(list(private.iterdir()), [])

    def test_run_relaunches_after_stderr_conflict(self):
        from run_riela_codex import run
        import tempfile
        from unittest.mock import Mock
        definitions = self.root / 'definitions'
        definitions.mkdir()
        name = generate('hako', definitions)
        cwd = self.root / 'project'
        cwd.mkdir()
        job = self.root / name
        job.mkdir()
        (job / 'stderr').write_text('old evidence')
        private = self.root / 'private'
        private.mkdir()
        child = Mock(pid=123)
        child.wait.return_value = 0
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=validation),
              patch('run_riela_codex.subprocess.Popen', return_value=child) as start,
              patch('run_riela_codex.accepted', return_value=True)):
            with self.assertRaises(FileExistsError):
                run(self.root, name, cwd)
            start.assert_not_called()
            run(self.root, name, cwd)
        attempts = list(job.glob('retry.*'))
        self.assertEqual(len(attempts), 1)
        self.assertEqual((attempts[0] / 'exit').read_text(), '0')
        self.assertEqual((job / 'stderr').read_text(), 'old evidence')
        self.assertEqual(list(private.iterdir()), [])

    def test_run_relaunches_after_worker_startup_error(self):
        from run_riela_codex import run
        import tempfile
        from unittest.mock import Mock
        definitions = self.root / 'definitions'
        definitions.mkdir()
        name = generate('hako', definitions)
        cwd = self.root / 'project'
        cwd.mkdir()
        private = self.root / 'private'
        private.mkdir()
        child = Mock(pid=123)
        child.wait.return_value = 0
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=validation),
              patch('run_riela_codex.subprocess.Popen', side_effect=[OSError('startup failed'), child]),
              patch('run_riela_codex.accepted', return_value=True)):
            with self.assertRaisesRegex(OSError, 'startup failed'):
                run(self.root, name, cwd)
            run(self.root, name, cwd)
        job = self.root / name
        self.assertFalse((job / 'run.jsonl').exists())
        self.assertIn('startup failed', (job / 'stderr').read_text())
        self.assertEqual(len(list(job.glob('retry.*/exit'))), 1)
        self.assertEqual(list(private.iterdir()), [])

    def test_startup_diagnostic_write_failure_allows_retry(self):
        from run_riela_codex import run
        import tempfile
        from unittest.mock import Mock, MagicMock
        definitions = self.root / 'definitions'
        definitions.mkdir()
        name = generate('hako', definitions)
        cwd = self.root / 'project'
        cwd.mkdir()
        private = self.root / 'private'
        private.mkdir()
        real_open = Path.open
        failed = MagicMock()
        failed.__enter__.return_value = failed
        failed.write.side_effect = OSError('disk full')
        def open_file(path, *args, **kwargs):
            if path.name == 'stderr' and path.parent == self.root / name:
                return failed
            return real_open(path, *args, **kwargs)
        child = Mock(pid=123)
        child.wait.return_value = 0
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=validation),
              patch('run_riela_codex.subprocess.Popen', side_effect=[OSError('startup failed'), child]),
              patch('run_riela_codex.accepted', return_value=True),
              patch.object(Path, 'open', open_file)):
            with self.assertRaisesRegex(OSError, 'disk full'):
                run(self.root, name, cwd)
            self.assertFalse((self.root / name / 'run.jsonl').exists())
            run(self.root, name, cwd)
        self.assertEqual(len(list((self.root / name).glob('retry.*/exit'))), 1)
        self.assertEqual(list(private.iterdir()), [])

    def test_launch_reaps_child_after_pid_error(self):
        from run_riela_codex import launch
        import tempfile
        from unittest.mock import Mock
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        private = self.root / 'private root'
        private.mkdir()
        child = Mock(pid=123)
        def start_child(command, **kwargs):
            staged = Path(command[command.index('--workflow-definition-dir') + 1]) / name
            def wait():
                self.assertTrue((staged / 'workflow.json').is_file())
                kwargs['stdout'].write('final stdout\n')
                kwargs['stderr'].write('final stderr\n')
                return 7
            child.wait.side_effect = wait
            return child
        original = Path.write_text
        def fail_pid(path, *args, **kwargs):
            if path == job / 'pid':
                raise OSError('injected pid failure')
            return original(path, *args, **kwargs)
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=validation),
              patch('run_riela_codex.subprocess.Popen', side_effect=start_child),
              patch.object(Path, 'write_text', fail_pid),
              (job / 'lock').open('w') as lock):
            with self.assertRaisesRegex(OSError, 'injected pid failure'):
                launch(self.root, name, cwd, job, 'design', lock)
        child.wait.assert_called_once()
        self.assertEqual((job / 'exit').read_text(), '7')
        evidence = (job / 'evidence').read_text()
        self.assertIn('exit: 7', evidence)
        for label, marker in (('run.jsonl', 'final stdout\n'), ('stderr', 'final stderr\n')):
            recorded = next(line.split(': ', 1)[1] for line in evidence.splitlines() if line.startswith(label + ': '))
            self.assertEqual((job / recorded).read_text(), marker)
        self.assertTrue((job / 'stderr').exists())
        self.assertEqual(list(private.iterdir()), [])

    def test_interrupted_wait_keeps_scratch_and_logs_until_child_exit(self):
        from run_riela_codex import launch
        from unittest.mock import Mock
        import tempfile
        cwd = self.root / 'project'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        private = self.root / 'private'
        private.mkdir()
        sibling = private / 'sentinel'
        sibling.write_text('keep')
        validation = Mock(returncode=0, stdout='{"valid": true}', stderr='')
        child = Mock(pid=123)
        def start(command, **kwargs):
            def wait():
                self.assertTrue(Path(kwargs['env']['TMPDIR']).is_dir())
                definitions = Path(command[command.index('--workflow-definition-dir') + 1])
                self.assertEqual(json.loads((definitions / name / 'workflow.json').read_text())['workflowId'], name)
                self.assertEqual(kwargs['env']['TMPDIR'], kwargs['env']['TMP'])
                self.assertEqual(kwargs['env']['TMPDIR'], kwargs['env']['TEMP'])
                if child.wait.call_count == 1:
                    raise KeyboardInterrupt()
                kwargs['stdout'].write('final stdout\n')
                kwargs['stderr'].write('final stderr\n')
                return 7
            child.wait.side_effect = wait
            return child
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=validation),
              patch('run_riela_codex.subprocess.Popen', side_effect=start),
              (job / 'lock').open('w') as lock):
            with self.assertRaises(KeyboardInterrupt):
                launch(self.root, name, cwd, job, 'design', lock)
        self.assertEqual(child.wait.call_count, 2)
        evidence = (job / 'evidence').read_text()
        self.assertIn('exit: 7', evidence)
        for label, marker in (('run.jsonl', 'final stdout\n'), ('stderr', 'final stderr\n')):
            recorded = next(line.split(': ', 1)[1] for line in evidence.splitlines() if line.startswith(label + ': '))
            self.assertEqual((job / recorded).read_text(), marker)
        self.assertEqual(list(private.iterdir()), [sibling])

    def test_start_message_failure_reaps_child_before_scratch_cleanup(self):
        from run_riela_codex import launch
        from unittest.mock import Mock
        import tempfile
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        name = generate('hako', self.root)
        job = self.root / 'job'
        job.mkdir()
        private = self.root / 'private'
        private.mkdir()
        sentinel = private / 'sentinel'
        sentinel.write_text('keep')
        child = Mock(pid=123)
        def start(command, **kwargs):
            def wait():
                self.assertTrue(Path(kwargs['env']['TMPDIR']).is_dir())
                definitions = Path(command[command.index('--workflow-definition-dir') + 1])
                self.assertTrue((definitions / name / 'workflow.json').is_file())
                kwargs['stdout'].write('complete stdout\n')
                kwargs['stderr'].write('complete stderr\n')
                return 7
            child.wait.side_effect = wait
            return child
        with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
              patch('run_riela_codex.prepare_dependencies'),
              patch('run_riela_codex.subprocess.run', return_value=Mock(returncode=0, stdout='{"valid": true}', stderr='')),
              patch('run_riela_codex.subprocess.Popen', side_effect=start),
              patch('builtins.print', side_effect=OSError('logging failed')),
              (job / 'lock').open('w') as lock):
            with self.assertRaisesRegex(OSError, 'logging failed'):
                launch(self.root, name, cwd, job, 'design', lock)
        child.wait.assert_called_once()
        evidence = (job / 'evidence').read_text()
        self.assertIn('exit: 7', evidence)
        for label, content in (('run.jsonl', 'complete stdout\n'), ('stderr', 'complete stderr\n')):
            recorded = next(line.split(': ', 1)[1] for line in evidence.splitlines() if line.startswith(label + ': '))
            self.assertEqual((job / recorded).read_text(), content)
        self.assertEqual(list(private.iterdir()), [sentinel])

    def test_fresh_and_retry_launch_prepare_raven_after_dependencies(self):
        from run_riela_codex import launch
        import tempfile
        from unittest.mock import Mock
        cwd = self.root / 'project with spaces'
        cwd.mkdir()
        name = generate('hako', self.root)
        from riela_codex import LEGACY_SCRATCH
        source_graph = json.loads((self.root / name / 'workflow.json').read_text())
        implement = next(item for item in source_graph['nodes'] if item['id'] == 'implement')
        optimize = dict(implement, id='optimize', nodeFile='nodes/node-optimize.json')
        optimize_node = json.loads((self.root / name / implement['nodeFile']).read_text())
        optimize_node['id'] = 'optimize'
        write(self.root / name / optimize['nodeFile'], optimize_node)
        source_graph['nodes'].append(optimize)
        optimize_step = dict(next(step for step in source_graph['steps'] if step['id'] == 'test'), id='optimize', nodeId='optimize')
        optimize_step['transitions'] = [{'toStepId': 'test'}]
        next(step for step in source_graph['steps'] if step['id'] == 'implement')['transitions'] = [{'toStepId': 'optimize'}]
        source_graph['steps'].append(optimize_step)
        write(self.root / name / 'workflow.json', source_graph)
        env = dict(os.environ, RAVEN_BUILD_ROOT=str(self.root / 'output with spaces'))
        output = subprocess.check_output([str(ROOT / 'bin/raven'), 'builds', 'path', '--project', str(cwd)], env=env, text=True).strip()
        for item in source_graph['nodes']:
            if item['id'] in ('implement', 'test', 'optimize'):
                path = self.root / name / item['nodeFile']
                node = json.loads(path.read_text())
                node.setdefault('variables', {})['claudeAdditionalArgs'] = ['--first', '--add-dir', output, '--middle', '--add-dir=' + output, '--last']
                write(path, node)
        for item in source_graph['nodes']:
            node = json.loads((self.root / name / item['nodeFile']).read_text())
            if node.get('executionBackend') in PROVIDERS:
                prompt = self.root / name / node['promptTemplateFile']
                prompt.write_text('Read applicable AGENTS.md and use project skills. ' + LEGACY_SCRATCH + 'No recursive agents, commits, pushes or changes to the workflow. Use local fixtures. On retry read .raven/terminal-emphasis-workflow.log and review.md before editing.\n')
        private = self.root / 'private'
        private.mkdir()
        artifact = self.root / name / 'nested' / '.raven'
        artifact.mkdir(parents=True)
        (artifact / 'evidence').write_text('keep')
        for excluded in ('_apalache-out', '.riela', 'build', 'bin'):
            directory = self.root / name / 'nested' / excluded
            directory.mkdir()
            (directory / 'sentinel').write_text('keep')
        (self.root / name / 'nested' / 'sentinel.o').write_text('keep')
        (self.root / name / 'nested' / '.riela' / 'sessions').mkdir()
        (self.root / name / 'nested' / '.riela' / 'sessions' / 'sentinel').write_text('keep')
        source_files = {p.relative_to(self.root / name): p.read_bytes()
                        for p in (self.root / name).rglob('*') if p.is_file()}
        real_run = subprocess.run
        real_popen = subprocess.Popen
        worker_checks = []
        expected_output = []
        def dependencies(project, env):
            (project / 'mise.toml').write_text('[tasks."builds:prepare"]\nrun="true"\n')
            env['RAVEN_BUILD_ROOT'] = str(self.root / 'output with spaces')
            if not expected_output:
                helper = ROOT / 'bin/raven'
                expected_output.append(Path(subprocess.check_output(
                    [str(helper), 'builds', 'path', '--project', str(project)],
                    env=env, text=True).strip()))
        def run(command, **kwargs):
            if command[0] == 'riela':
                self.assertTrue(expected_output[0].is_dir())
                self.assertFalse((cwd / '.raven').exists())
                self.assertFalse((cwd / '_apalache-out').exists())
                staged = Path(command[command.index('--workflow-definition-dir') + 1]) / name
                self.assertTrue(staged.is_relative_to(Path(kwargs['env']['TMPDIR'])))
                for excluded in ('.raven', '_apalache-out', '.riela', 'build', 'bin', 'sentinel.o'):
                    self.assertFalse((staged / 'nested' / excluded).exists())
                graph = json.loads((staged / 'workflow.json').read_text())
                self.assertEqual(graph, source_graph)
                from riela_codex import SCRATCH
                for item in graph['nodes']:
                    node = json.loads((staged / item['nodeFile']).read_text())
                    original = json.loads((self.root / name / item['nodeFile']).read_text())
                    for field in ('model', 'effort', 'command', 'executionBackend'):
                        self.assertEqual(node.get(field), original.get(field), (item['id'], field))
                    if node.get('executionBackend') in PROVIDERS:
                        text =(staged / node['promptTemplateFile']).read_text()
                        self.assertEqual(text.count(SCRATCH.rstrip()), 1)
                        self.assertIn('log path reported by the relevant verification attempt', text)
                        self.assertNotIn('.raven/terminal-emphasis-workflow.log', text)
                        self.assertIn('Read applicable AGENTS.md and use project skills.', text)
                        self.assertIn('No recursive agents, commits, pushes or changes to the workflow. Use local fixtures.', text)
                        self.assertNotIn(LEGACY_SCRATCH, text)
                return Mock(returncode=0, stdout='{"valid": true}', stderr='')
            return real_run(command, **kwargs)
        def start(command, **kwargs):
            if command[0] != 'riela':
                return real_popen(command, **kwargs)
            staged = Path(command[command.index('--workflow-definition-dir') + 1]) / name
            graph = json.loads((staged / 'workflow.json').read_text())
            output = expected_output[0]
            self.assertTrue(output.is_dir())
            self.assertFalse((cwd / '.raven').exists())
            self.assertFalse((cwd / '_apalache-out').exists())
            for item in graph['nodes']:
                node = json.loads((staged / item['nodeFile']).read_text())
                if node.get('executionBackend') in PROVIDERS:
                    self.assertTrue((staged / node['promptTemplateFile']).is_file())
                args = node.get('variables', {}).get('claudeAdditionalArgs', [])
                if item['id'] in ('implement', 'test', 'optimize') and node.get('executionBackend') == 'claude-code-agent' and node.get('agentSandbox') == 'workspace-write':
                    self.assertEqual(args, ['--first', '--middle', '--last', '--add-dir', str(output)])
                else:
                    self.assertNotIn('--add-dir', args)
                    self.assertFalse(any(arg.startswith('--add-dir=') for arg in args))
            worker_checks.append(entry)
            return child
        for entry in ('design', 'test'):
            job = self.root / ('job-' + entry)
            job.mkdir()
            child = Mock(pid=123)
            child.wait.return_value = 0
            with (patch('run_riela_codex.scratch', side_effect=lambda _: tempfile.TemporaryDirectory(dir=private)),
                  patch('run_riela_codex.prepare_dependencies', side_effect=dependencies),
                  patch('run_riela_codex.subprocess.run', side_effect=run),
                  patch('run_riela_codex.subprocess.Popen', side_effect=start),
                  (job / 'lock').open('w') as lock):
                launch(self.root, name, cwd, job, entry, lock)
            self.assertEqual((job / 'exit').read_text(), '0')
            self.assertEqual(list(private.iterdir()), [])
            if entry == 'design':
                (expected_output[0] / 'failed-proof').write_text('failed proof')
                (expected_output[0] / 'prior-verification.log').write_text('failed verification')
            else:
                self.assertEqual((expected_output[0] / 'failed-proof').read_text(), 'failed proof')
                self.assertEqual((expected_output[0] / 'prior-verification.log').read_text(), 'failed verification')
        self.assertEqual((artifact / 'evidence').read_text(), 'keep')
        self.assertEqual(worker_checks, ['design', 'test'])
        self.assertEqual(source_files, {p.relative_to(self.root / name): p.read_bytes()
                                        for p in (self.root / name).rglob('*') if p.is_file()})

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

    def test_legacy_scratch_sentences_preserve_evidence(self):
        from riela_codex import normalize_scratch
        for directive in ("Keep scratch under .raven, never in the home directory.",
                          "Never write scratch under HOME.",
                          "Keep all generated files in Raven home."):
            with self.subTest(directive=directive):
                result = normalize_scratch(directive + " Keep proof evidence.")
                self.assertIn("private TMPDIR", result)
                self.assertIn("Keep proof evidence.", result)
                self.assertNotIn(directive, result)

    def test_reading_session_readme_reference_is_inlined(self):
        from riela_codex import inline_bundle_readme
        bundle = self.root / 'reading-session'
        bundle.mkdir()
        (bundle / 'README.md').write_text('Use checkout-specific scratch from AGENTS.md. Keep evidence.')
        text = 'Before. Read .riela/workflows/reading-session/README.md in full first. After.'
        result = inline_bundle_readme(text, bundle)
        self.assertIn('Before. Bundle instructions:', result)
        self.assertIn('Keep evidence.', result)
        self.assertIn('After.', result)
        self.assertNotIn('checkout-specific scratch', result)
        self.assertNotIn('Read .riela/workflows/', result)

    def test_older_readme_reference_forms_are_inlined(self):
        from riela_codex import inline_bundle_readme
        for name, reference in (
            ('audio-tail', 'before acting.'),
            ('reader-interrupt', 'and the Emaki source packages it names.'),
            ('space-core', 'and the historical sources it names.'),
        ):
            bundle = self.root / name
            bundle.mkdir()
            (bundle / 'README.md').write_text('Resolve scratch per AGENTS.md. Historical scope.')
            result = inline_bundle_readme(
                f'Before. Read .riela/workflows/{name}/README.md {reference} After.', bundle)
            self.assertIn('Historical scope.', result)
            self.assertIn('After.', result)
            self.assertNotIn('scratch per AGENTS.md', result)
            self.assertIn('private TMPDIR for scratch', result)
            self.assertNotIn('Read .riela/workflows/', result)
            if name == 'reader-interrupt':
                self.assertIn('Read the Emaki source packages', result)

    def test_source_unchanged_and_commands_preserved(self):
        src = ROOT / '.riela/workflows/terminal-emphasis'
        old = (src / 'nodes/node-review.json').read_bytes()
        dest = prepare(src, self.root)
        from riela_codex import SCRATCH
        from run_riela_codex import retry_definitions
        recovery = self.root / 'recovery'
        recovery.mkdir()
        retry = retry_definitions(self.root, src.name, recovery) / src.name
        for bundle in (dest, retry):
            for role in ('design', 'implement', 'test', 'review'):
                prompt = (bundle / 'prompts' / (role + '.md')).read_text()
                self.assertNotIn('Read .riela/workflows/terminal-emphasis/README.md', prompt)
                self.assertIn(SCRATCH.rstrip(), prompt)
                self.assertIn('odin/terminal/emphasis/', prompt)
        check_models(dest)
        self.assertEqual((src / 'nodes/node-review.json').read_bytes(), old)
        for name in ('verify', 'accepted'):
            node = f'nodes/node-{name}.json'
            self.assertEqual((src / node).read_bytes(), (dest / node).read_bytes())

    def test_existing_design_and_rejections_use_neon_revision(self):
        dest = self.root / generate('hako', self.root)
        self.assertEqual(design_entry(dest, self.root), 'design')
        graph = json.loads((dest / 'workflow.json').read_text())
        self.assertIs(graph['loop']['convergence']['enabled'], False)
        evidence = self.root / 'docs' / dest.name
        evidence.mkdir(parents=True)
        (evidence / 'design.md').write_text('existing invariant')
        self.assertEqual(design_entry(dest, self.root), 'design-revision')
        node = json.loads((dest / 'nodes/node-design-revision.json').read_text())
        self.assertEqual((node['executionBackend'], node['model'], node['effort'], node['agentSandbox']),
                         ('antigravity-agent', 'gemini-4-neon', 'medium', 'workspace-write'))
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
        # The initial design reaches the proof command only through Neon revision.
        self.assertEqual(graph['steps'][0]['transitions'], [dict(toStepId='design-revision')])

    def test_committed_proof_bundles_convert_to_the_initial_proof_path(self):
        # On disk the initial design goes straight to the proof command; rejections go to revision.
        for name in ('audio-tail', 'reader-interrupt', 'space-core', 'space-editor', 'space-paint'):
            with self.subTest(name=name):
                source = ROOT / '.riela/workflows' / name
                before = (source / 'workflow.json').read_bytes()
                committed = {s['id']: s for s in json.loads(before)['steps']}
                self.assertEqual(committed['design']['transitions'], [dict(toStepId='prove')])
                target = self.root / ('converted-' + name)
                target.mkdir()
                converted = prepare(source, target)
                steps = {s['id']: s for s in json.loads((converted / 'workflow.json').read_text())['steps']}
                self.assertEqual(steps['design']['transitions'], [dict(toStepId='design-revision')])
                self.assertEqual(steps['design-revision']['transitions'], [dict(toStepId='prove')])
                self.assertEqual(steps['prove']['transitions'][1]['toStepId'], 'design-revision')
                self.assertEqual(steps['design-review']['transitions'][1]['toStepId'], 'design-revision')
                self.assertEqual((source / 'workflow.json').read_bytes(), before)

    def test_optimization_requires_terra_then_tests_and_verification(self):
        src = self.root / generate('soko', self.root)
        graph = json.loads((src / 'workflow.json').read_text())
        graph['nodes'].append(dict(id='optimize', nodeFile='nodes/node-optimize.json'))
        optimize = json.loads((src / 'nodes/node-implement.json').read_text())
        write(src / 'nodes/node-optimize.json', dict(optimize, id='optimize', model='gemini-4-neon',
                                                    executionBackend='antigravity-agent',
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
        self.assertEqual((node['executionBackend'], node['model'], node['effort']),
                         ('claude-code-agent', 'claude-sonnet-5-6', 'medium'))
        graph = json.loads((dest / 'workflow.json').read_text())
        graph['steps'][-1]['transitions'][0]['toStepId'] = 'review'
        write(dest / 'workflow.json', graph)
        with self.assertRaisesRegex(ValueError, 'optimize route'):
            check_models(dest)

    def test_muse_file_steps_keep_file_only_limits_for_sonnet(self):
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
        self.assertIn('Use file tools only. Do not invoke the shell.', text)
        self.assertNotIn('Use the local shell', text)
        self.assertNotIn('Codex', text)
        self.assertIn('claude-sonnet-5-6: preserve test cases.', text)
        self.assertNotIn('museAdditionalArgs', json.loads((dest / node).read_text())['variables'])
        check_models(dest)

    def test_darwin_eperm_accepts_confirmed_zombie_group(self):
        from gauge_parity import run_native
        from unittest.mock import Mock
        process = Mock(pid=4321)
        process.wait.return_value = 0
        listing = Mock(stdout='4321 4321 Z\n9999 9999 ?E\n')
        with patch('gauge_parity.sys.platform', 'darwin'), \
             patch('gauge_parity.subprocess.Popen', return_value=process), \
             patch('gauge_parity.os.waitid', return_value=object(), create=True), \
             patch.multiple('gauge_parity.os', P_PID=1, WEXITED=4, WNOHANG=1, WNOWAIT=8, create=True), \
             patch('gauge_parity.os.killpg', side_effect=PermissionError), \
             patch('gauge_parity.subprocess.run', return_value=listing) as ps:
            self.assertEqual(run_native(['runner'], {}), 0)
        ps.assert_called_once()
        process.wait.assert_called_once()

    def test_darwin_eperm_fails_closed_for_unconfirmed_or_live_group(self):
        from gauge_parity import run_native
        from unittest.mock import Mock
        for exited, listing in ((None, '4321 4321 Z\n9999 9999 ?E\n'),
                                (object(), '4321 4321 Z\n4321 4322 S\n9999 9999 ?E\n')):
            with self.subTest(exited=exited is not None):
                process = Mock(pid=4321)
                with patch('gauge_parity.sys.platform', 'darwin'), \
                     patch('gauge_parity.subprocess.Popen', return_value=process), \
                     patch('gauge_parity.os.waitid', return_value=exited, create=True), \
                     patch.multiple('gauge_parity.os', P_PID=1, WEXITED=4, WNOHANG=1, WNOWAIT=8, create=True), \
                     patch('gauge_parity.os.killpg', side_effect=PermissionError), \
                     patch('gauge_parity.subprocess.run', return_value=Mock(stdout=listing)):
                    with self.assertRaises(PermissionError):
                        run_native(['runner'], {}, timeout=0)
                process.wait.assert_called_once()

    def test_native_runner_without_waitid(self):
        script = ("import os,sys; del os.waitid; "
                  "from gauge_parity import run_native; "
                  "sys.exit(run_native([sys.executable, '-c', 'import sys; sys.exit(7)'], os.environ.copy()))")
        result = subprocess.run([sys.executable, '-c', script], cwd=ROOT / 'scripts',
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 7, result.stderr)

    def test_native_runner_timeout_and_launch_error(self):
        from gauge_parity import run_native
        marker = self.root / 'started'
        script = "import pathlib,sys,time; pathlib.Path(sys.argv[1]).write_text('started'); time.sleep(30)"
        self.assertEqual(run_native([sys.executable, '-c', script, str(marker)],
                                    os.environ.copy(), timeout=1), 124)
        self.assertTrue(marker.is_file())
        self.assertEqual(run_native([str(self.root / 'missing-runner')], os.environ.copy()), 127)

    def test_verifier_without_waitid(self):
        verifier = VERIFY.replace("hasattr(os, 'waitid')", 'False')
        env = self.verifier_env(ROOT, self.root / 'evidence')
        result = subprocess.run([sys.executable, '-c', verifier, str(self.root / 'evidence'),
                                 'null', sys.executable, '-c', 'print("gate reached")'],
                                env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertTrue(report['passed'])
        self.assertIn('gate reached', Path(report['log']).read_text())

    def test_verifier_swap_run(self):
        env = self.verifier_env(ROOT, self.root / 'evidence')
        run = Path(env['TMPDIR'])
        other = run.parent / 'run.other'
        other.mkdir(mode=0o700)
        (other / 'verify.log').write_text('other transcript')
        (other / 'sentinel').write_text('untouched')
        moved = run.parent / 'run.moved'
        script = ("import os, pathlib, sys\n"
                  "run, moved, other = map(pathlib.Path, sys.argv[1:])\n"
                  "run.rename(moved)\n"
                  "run.symlink_to(other, target_is_directory=True)\n"
                  "print('run swapped')\n")
        result = subprocess.run([sys.executable, '-c', VERIFY, str(self.root / 'evidence'),
                                 'null', sys.executable, '-c', script, str(run), str(moved), str(other)],
                                env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report['passed'], report)
        self.assertEqual((other / 'verify.log').read_text(), 'other transcript')
        self.assertEqual((other / 'sentinel').read_text(), 'untouched')
        self.assertFalse((moved / 'verify.log').exists())
        if report.get('sha256'):
            self.assertEqual(report['sha256'], hashlib.sha256(Path(report['log']).read_bytes()).hexdigest())

    def test_verifier_swap_attempt(self):
        env = self.verifier_env(ROOT, self.root / 'evidence')
        archive = Path(env['RIELA_VERIFICATION_DIR'])
        archive.mkdir(mode=0o700, parents=True, exist_ok=True)
        prior = archive / 'prior'
        prior.mkdir(mode=0o700)
        (prior / 'verify.log').write_text('fake successful transcript')
        (prior / 'result.json').write_text('{"passed": true}')
        (prior / 'sentinel').write_text('untouched')
        script = ("import os, pathlib, sys\n"
                  "archive, prior = map(pathlib.Path, sys.argv[1:])\n"
                  "attempt = next(archive.glob('attempt.*'))\n"
                  "attempt.rename(archive / 'moved')\n"
                  "attempt.symlink_to(prior, target_is_directory=True)\n"
                  "print('attempt swapped')\n")
        result = subprocess.run([sys.executable, '-c', VERIFY, str(self.root / 'evidence'),
                                 'null', sys.executable, '-c', script, str(archive), str(prior)],
                                env=env, capture_output=True, text=True, timeout=15)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report['passed'], report)
        self.assertEqual((prior / 'verify.log').read_text(), 'fake successful transcript')
        self.assertEqual((prior / 'result.json').read_text(), '{"passed": true}')
        self.assertEqual((prior / 'sentinel').read_text(), 'untouched')
        returned_log = Path(report['log'])
        self.assertIn('attempt swapped', returned_log.read_text())
        self.assertEqual(report['sha256'], hashlib.sha256(returned_log.read_bytes()).hexdigest())
        self.assertEqual(json.loads((returned_log.parent / 'result.json').read_text()), report)

    def test_verifier_capture_failure_fails_closed(self):
        verifier = VERIFY.replace("sink.write(chunk.decode(errors='replace') if isinstance(chunk, bytes) else chunk)",
                                  "raise OSError('injected transcript failure')")
        env = self.verifier_env(ROOT, self.root / 'evidence')
        result = subprocess.run([sys.executable, '-c', verifier, str(self.root / 'evidence'),
                                 'null', sys.executable, '-c', 'print("gate output")'],
                                env=env, capture_output=True, text=True, timeout=15)
        report = json.loads(result.stdout)
        self.assertFalse(report['passed'])
        self.assertIn('verification output capture failed', Path(report['log']).read_text())

    def test_verifier_persistent_transcript_failure_publishes_result(self):
        import resource
        def limit_file_size():
            resource.setrlimit(resource.RLIMIT_FSIZE, (4096, 4096))
        env = self.verifier_env(ROOT, self.root / 'evidence')
        result = subprocess.run([sys.executable, '-c', VERIFY, str(self.root / 'evidence'),
                                 'null', sys.executable, '-c',
                                 "import sys; sys.stdout.write('x' * 65536); sys.stdout.flush()"],
                                env=env, capture_output=True, text=True, timeout=15,
                                preexec_fn=limit_file_size)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report['passed'])
        self.assertIn('capture failed', ' '.join(report['errors']))
        log = Path(report['log'])
        self.assertTrue(log.is_file())
        self.assertGreater(log.stat().st_size, 0)
        self.assertEqual(json.loads((log.parent / 'result.json').read_text()), report)

    def test_graph_camera_capture_failure_stops_downstream(self):
        import shutil
        if not shutil.which('mise'):
            self.skipTest('mise required')
        (self.root / 'mise.toml').write_text("""[tasks.'verify:graph-camera']
run = 'echo camera-output'
[tasks.'test:canvas-window']
run = 'echo test >> downstream'
[tasks.'verify:canvas-drag']
run = 'echo drag >> downstream'
[tasks.'smoke:canvas-window']
run = 'echo smoke >> downstream'
""")
        base = self.root / 'odin-followup-bukko-graph-camera'
        env = self.verifier_env(self.root, base)
        verifier = VERIFY.replace("sink.write(chunk.decode(errors='replace') if isinstance(chunk, bytes) else chunk)",
                                  "raise OSError('injected transcript failure')")
        self.assertNotEqual(verifier, VERIFY)
        result = subprocess.run([sys.executable, '-c', verifier, str(base), 'null',
                                 *CHECKS['bukko-graph-camera']], cwd=self.root, env=env,
                                capture_output=True, text=True, timeout=15, check=True)
        report = json.loads(result.stdout)
        self.assertFalse(report['passed'])
        self.assertIn('verification output capture failed', Path(report['log']).read_text())
        self.assertFalse((self.root / 'downstream').exists())

    def test_verifier_deadline_archives_partial_output(self):
        verifier = VERIFY.replace('12*60*60-120', '1')
        env = self.verifier_env(ROOT, self.root / 'evidence')
        command = [sys.executable, '-u', '-c',
                   "import time; print('partial evidence', flush=True); time.sleep(30)"]
        result = subprocess.run([sys.executable, '-c', verifier, str(self.root / 'evidence'),
                                 'null', *command], env=env, capture_output=True, text=True)
        report = json.loads(result.stdout)
        self.assertFalse(report['passed'])
        self.assertEqual(report['exitCode'], 124)
        log = Path(report['log']).read_bytes()
        self.assertIn(b'partial evidence', log)
        self.assertIn(b'Deadline exceeded', log)
        self.assertEqual(report['sha256'], hashlib.sha256(log).hexdigest())
        self.assertEqual(json.loads((Path(report['log']).parent / 'result.json').read_text()), report)

    def test_generated_parity_outer_deadline_reaps_native_runner(self):
        import time
        generated = self.root / generate('gauge-parity', self.root)
        args = json.loads((generated / 'nodes/node-verify.json').read_text())['command']['arguments']
        self.assertIn('12*60*60-120', args[3])
        args[3] = args[3].replace('12*60*60-120', '12')
        args[4] = str(generated)
        wrapper = self.root / 'deadline-wrapper.py'
        wrapper.write_text("""import signal, subprocess, sys
signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
child = subprocess.Popen(sys.argv[1:])
sys.exit(child.wait())
""")
        args[6:] = [sys.executable, str(wrapper), *args[6:]]
        raven = self.root / '.raven'
        raven.mkdir()
        (raven / 'raven').write_text('#!/bin/sh\npwd\n')
        (raven / 'raven').chmod(0o700)
        mise = self.root / 'mise'
        mise.write_text('#!/bin/sh\nexit 0\n')
        mise.chmod(0o700)
        git = self.root / 'git'
        git.write_text('''#!/bin/sh
if [ "$#" -ne 2 ] || [ "$1" != show ]; then exit 1; fi
case "$2" in
  f30689398f1c79a65fde283a91ebb981c1e15643:crates/ai-usage-app/src/settings_model.rs)
    printf '%s\\n' 'match req.kind.as_str() {' '        "enabled" => true,' '        "daily" => ResetCycle::Daily,' 'Ok(Some(next))' ;;
  f30689398f1c79a65fde283a91ebb981c1e15643:crates/ai-usage-app/src/ui/dashboard_grid.rs)
    printf '%s\\n' 'DashboardSectionId::Usage' ;;
  f30689398f1c79a65fde283a91ebb981c1e15643:crates/ai-usage-app/src/tray_runtime.rs)
    printf '%s\\n' 'const MENU_ID_USAGE: &str = "usage";' ;;
  f30689398f1c79a65fde283a91ebb981c1e15643:crates/ai-usage-core/src/types.rs)
    printf '%s\\n' 'pub fn menu_usage_cases() -> Vec<Self> {' 'vec![Self::A, Self::B, Self::C, Self::D, Self::E, Self::F, Self::G, Self::H, Self::I]' '}' ;;
  *) exit 1 ;;
esac
''')
        git.chmod(0o700)
        # The generated program needs waitid, absent from macOS's Python 3.9.
        import shutil
        python = sys.executable if hasattr(os, 'waitid') else shutil.which('python3.13')
        self.assertIsNotNone(python, 'Python with os.waitid is required')
        (self.root / 'python3').symlink_to(python)
        runner = self.root / 'tests/native_parity/run.py'
        runner.parent.mkdir(parents=True)
        runner.write_text("""import os, pathlib, signal, time
signal.signal(signal.SIGTERM, signal.SIG_IGN)
pathlib.Path('native-pid').write_text(str(os.getpid()))
print('native output retained', flush=True)
time.sleep(20)
pathlib.Path('late-native').write_text('late')
print('late output', flush=True)
""")
        env = self.verifier_env(self.root, generated,
                                PATH=str(self.root) + os.pathsep + os.defpath)
        proc = subprocess.run(['/usr/bin/env', *args], cwd=self.root, env=env,
                              capture_output=True, text=True, timeout=30, check=True)
        report = json.loads(proc.stdout)
        self.assertFalse(report['passed'])
        self.assertEqual(report['exitCode'], 124, Path(report['log']).read_text()[-4000:])
        pid = int((self.root / 'native-pid').read_text())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)
        log = Path(report['log'])
        retained = log.read_bytes()
        self.assertIn(b'native output retained', retained)
        self.assertEqual(hashlib.sha256(retained).hexdigest(), report['sha256'])
        self.assertEqual(json.loads(log.with_name('result.json').read_text()), report)
        latest = Path(env['TMPDIR']) / 'verify.log'
        self.assertEqual(latest.read_bytes(), retained)
        time.sleep(21)
        self.assertFalse((self.root / 'late-native').exists())
        self.assertEqual(log.read_bytes(), retained)
        self.assertEqual(latest.read_bytes(), retained)

    def test_graph_camera_deadline_stops_child_and_downstream(self):
        import shutil
        import time
        if not shutil.which('mise'):
            self.skipTest('mise required')
        (self.root / 'camera.py').write_text("""import os, pathlib, time
pathlib.Path('camera-pid').write_text(str(os.getpid()))
print('camera output retained', flush=True)
time.sleep(12)
pathlib.Path('late-camera').write_text('late')
print('late camera output', flush=True)
""")
        (self.root / 'mise.toml').write_text("""[tasks.'verify:graph-camera']
run = 'python3 camera.py'
[tasks.'test:canvas-window']
run = 'echo test >> downstream'
[tasks.'verify:canvas-drag']
run = 'echo drag >> downstream'
[tasks.'smoke:canvas-window']
run = 'echo smoke >> downstream'
""")
        base = self.root / 'odin-followup-bukko-graph-camera'
        env = self.verifier_env(self.root, base)
        verifier = VERIFY.replace('12*60*60-120', '8')
        self.assertNotEqual(verifier, VERIFY)
        proc = subprocess.run([sys.executable, '-c', verifier, str(base), 'null',
                               *CHECKS['bukko-graph-camera']], cwd=self.root, env=env,
                              capture_output=True, text=True, timeout=30, check=True)
        report = json.loads(proc.stdout)
        self.assertFalse(report['passed'])
        self.assertEqual(report['exitCode'], 124)
        pid = int((self.root / 'camera-pid').read_text())
        with self.assertRaises(ProcessLookupError):
            os.kill(pid, 0)
        log = Path(report['log'])
        retained = log.read_bytes()
        self.assertIn(b'camera output retained', retained)
        self.assertEqual(hashlib.sha256(retained).hexdigest(), report['sha256'])
        self.assertEqual(json.loads(log.with_name('result.json').read_text()), report)
        time.sleep(9)
        self.assertFalse((self.root / 'late-camera').exists())
        self.assertFalse((self.root / 'downstream').exists())
        self.assertEqual(log.read_bytes(), retained)

    def test_verifier_stops_descendant_after_successful_leader(self):
        env = self.verifier_env(ROOT, self.root / 'evidence')
        marker = self.root / 'late-write'
        child = "import pathlib,sys,time; time.sleep(1); pathlib.Path(sys.argv[1]).write_text('late')"
        parent = "import subprocess,sys; subprocess.Popen([sys.executable, '-c', sys.argv[1], sys.argv[2]])"
        result = subprocess.run([sys.executable, '-c', VERIFY, str(self.root / 'evidence'),
                                 'null', sys.executable, '-c', parent, child, str(marker)],
                                env=env, capture_output=True, text=True)
        self.assertTrue(json.loads(result.stdout)['passed'])
        import time
        time.sleep(1.5)
        self.assertFalse(marker.exists())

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

    def test_gauge_rejects_falsey_outcomes(self):
        from gauge_parity import check
        case = 'icon.ClaudeWeekly'
        for value in (False, 0, [], {}):
            with self.subTest(value=value):
                write(self.root / (case + '.json'), dict(case=case, passed=True,
                      backend='AppKit', actions=['toggle'], expected=value, observed=value))
                self.assertIn('missing expected outcome', check(self.root, [case], 'gauge')[0])

    def test_visual_mutations_compare_decoded_pixels(self):
        import shutil
        import struct
        import zlib
        from gauge_parity import check
        if not shutil.which('sips'):
            self.skipTest('sips is unavailable')
        def png(rgb, level):
            def chunk(kind, data):
                body = kind + data
                return struct.pack('>I', len(data)) + body + struct.pack('>I', zlib.crc32(body))
            return (b'\x89PNG\r\n\x1a\n' +
                    chunk(b'IHDR', struct.pack('>IIBBBBB', 2, 1, 8, 2, 0, 0, 0)) +
                    chunk(b'IDAT', zlib.compress(b'\0' + rgb, level)) + chunk(b'IEND', b''))
        from riela_codex_followup import parity_program
        namespace = {'__name__': 'embedded_test'}
        exec(compile(parity_program(), '<parity>', 'exec'), namespace)
        for case in ('canvas.zoomAnchor', 'pdf.rotate', 'graph.zoom', 'chart.scroll', 'refreshPixels.Codex'):
            write(self.root / (case + '.json'), dict(case=case, passed=True, backend='AppKit',
                  actions=['interact'], expected='changed', observed='changed'))
            (self.root / (case + '.before.png')).write_bytes(png(b'\xff\0\0\0\xff\0', 1))
            after = self.root / (case + '.after.png')
            after.write_bytes(png(b'\xff\0\0\0\xff\0', 9))
            self.assertIn('unchanged capture', check(self.root, [case])[0])
            after.write_bytes(png(b'\0\0\xff\0\xff\0', 9))
            self.assertEqual(check(self.root, [case]), [])
            self.assertEqual(namespace['check'](self.root, [case]), [])
            after.write_bytes(png(b'\xff\0\0\0\xff\0', 9))
            self.assertIn('unchanged capture', namespace['check'](self.root, [case])[0])
        stable = 'editor.undoRedo'
        write(self.root / (stable + '.json'), dict(case=stable, passed=True, backend='AppKit', actions=['undo'], expected=True, observed=True))
        for phase in ('before', 'after'):
            (self.root / (stable + '.' + phase + '.png')).write_bytes(png(b'\xff\0\0\0\xff\0', 1))
        self.assertEqual(check(self.root, [stable]), [])
        (self.root / (stable + '.after.png')).write_bytes(b'\x89PNG\r\n\x1a\ncorrupt')
        self.assertTrue(check(self.root, [stable]))

    def test_parity_normalization_and_embedded_checker(self):
        import struct
        from gauge_parity import decoded_pixels, check
        from riela_codex_followup import parity_program
        def bitmap(pixels):
            data = bytes(pixels)
            return (b'BM' + struct.pack('<IHHI', 54 + len(data), 0, 0, 54) +
                    struct.pack('<IiiHHIIiiII', 40, 1, -1, 1, 32, 0, len(data), 0, 0, 0, 0) + data)
        self.assertEqual(decoded_pixels(bitmap([1, 2, 3, 0])), decoded_pixels(bitmap([1, 2, 3, 255])))
        self.assertNotEqual(decoded_pixels(bitmap([1, 2, 3, 0])), decoded_pixels(bitmap([9, 8, 7, 0])))
        # BMP storage direction and row padding must not change visible pixels.
        def rgb24(height, rows):
            data = b''.join(row + b'\0' for row in rows)
            return (b'BM' + struct.pack('<IHHI', 54 + len(data), 0, 0, 54) +
                    struct.pack('<IiiHHIIiiII', 40, 1, height, 1, 24, 0, len(data), 0, 0, 0, 0) + data)
        top, bottom = b'\x01\x02\x03', b'\x04\x05\x06'
        self.assertEqual(decoded_pixels(rgb24(-2, [top, bottom])),
                         decoded_pixels(rgb24(2, [bottom, top])))
        self.assertNotEqual(decoded_pixels(rgb24(-2, [top, bottom])),
                            decoded_pixels(rgb24(2, [top, bottom])))
        namespace = {'__name__': 'embedded_test'}
        exec(compile(parity_program(), '<parity>', 'exec'), namespace)
        case = 'Cli.validate'
        row = dict(case=case, passed=True, backend='Cli', actions=['run'], expected=False, observed=False, exitCode=0)
        write(self.root / (case + '.json'), row)
        (self.root / (case + '.log')).write_text('ran')
        for checker in (check, namespace['check']):
            self.assertEqual(checker(self.root, [case]), [])
            write(self.root / (case + '.json'), dict(row, observed=0))
            self.assertTrue(checker(self.root, [case]))
            write(self.root / (case + '.json'), row)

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

    def test_all_generated_reviews_require_findings(self):
        for repo in TASKS:
            with self.subTest(repo=repo):
                dest = self.root / generate(repo, self.root)
                for review in ('design-review', 'review'):
                    node = json.loads((dest / f'nodes/node-{review}.json').read_text())
                    schema = node['output']['jsonSchema']
                    self.assertEqual(schema['type'], 'object')
                    self.assertIn('findings', schema['required'])
                    self.assertEqual(schema['properties']['findings']['type'], 'string')

    def test_other_generated_clients_reject_malformed_reviews(self):
        for repo in ('music-things', 'hako', 'miko', 'odin-http-client',
                     'odin-graphql', 'soko', 'raven', 'riela'):
            name = generate(repo, self.root)
            env = dict(os.environ, HOME=str(self.private), TMPDIR=str(self.private),
                       TMP=str(self.private), TEMP=str(self.private))
            good = {'when': {'approved': True}, 'payload': {'findings': 'reviewed'}}
            for review in ('design-review', 'review'):
                for index, payload in enumerate(({}, {'findings': 123})):
                    with self.subTest(repo=repo, review=review, payload=payload):
                        case = self.private / f'{repo}-{review}-{index}'
                        case.mkdir()
                        scenario = dict.fromkeys(('design', 'design-review', 'design-revision',
                                                  'implement', 'test', 'review'), good)
                        scenario['verify'] = {'when': {'passed': True},
                                              'payload': {'passed': True, 'exitCode': 0}}
                        scenario[review] = {'when': {'approved': True}, 'payload': payload}
                        path = case / 'scenario.json'
                        path.write_text(json.dumps(scenario))
                        result = subprocess.run(
                            ['riela', 'workflow', 'run', name, '--workflow-definition-dir',
                             str(self.root), '--output', 'jsonl', '--mock-scenario', str(path),
                             '--max-steps', '15', '--session-store', str(case / 'sessions'),
                             '--artifact-root', str(case / 'artifacts')], cwd=self.private,
                            env=env, capture_output=True, text=True, timeout=240)
                        diagnostic = result.stdout + result.stderr
                        self.assertNotEqual(result.returncode, 0, diagnostic)
                        events = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
                        self.assertNotIn('accepted', [e.get('stepId') for e in events
                                                      if e.get('type') == 'step_started'], diagnostic)

    def test_live_launcher_archive_admission(self):
        # Keep the verifier as the generated command, but use a deterministic gate
        # and a command-only graph so this test never starts a model.
        checkout = self.root / 'live-project'
        checkout.mkdir()
        name = generate('emaki-parity', self.root)
        bundle = self.root / name
        graph_path = bundle / 'workflow.json'
        graph = json.loads(graph_path.read_text())
        graph['entryStepId'] = 'verify'
        graph['nodes'] = [n for n in graph['nodes'] if n['id'] in ('verify', 'accepted')]
        graph['steps'] = [s for s in graph['steps'] if s['id'] in ('verify', 'accepted')]
        graph['steps'][0]['transitions'] = [{'toStepId': 'accepted'}]
        write(graph_path, graph)
        node_path = bundle / 'nodes/node-verify.json'
        node = json.loads(node_path.read_text())
        gate = self.private / 'gate-ran'  # outside the checkout: the receipt binds checkout source
        args = node['command']['arguments']
        node['command']['arguments'] = args[:6] + [sys.executable, '-c',
            'from pathlib import Path; Path(%r).write_text("reached")' % str(gate)]
        write(node_path, node)
        build = self.private / 'live-build'
        parent = build / (checkout.name + '-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:12])
        parent.mkdir(parents=True, mode=0o700)
        temp = Path(tempfile.mkdtemp(prefix='run.', dir=parent))
        job = self.private / 'jobs' / name
        job.mkdir(parents=True, mode=0o700)

        def run(output_job, archive_job):
            env = job_environment(checkout, archive_job, str(temp))
            env['ODIN_BUILD_ROOT'] = str(build)
            with (output_job / 'run.jsonl').open('w') as out:
                result = subprocess.run(
                    ['riela', 'workflow', 'run', name, '--workflow-definition-dir', str(self.root),
                     '--output', 'jsonl'], cwd=checkout, env=env, stdout=out,
                    stderr=subprocess.PIPE, text=True, timeout=120)
            return result

        for target in (job, job / 'retry.1'):
            target.mkdir(mode=0o700, exist_ok=True)
            result = run(target, target)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(gate.is_file(), result.stderr)
            attempts = list((target / 'verification').glob('attempt.*/result.json'))
            self.assertTrue(attempts, result.stderr)
            self.assertTrue(json.loads(attempts[-1].read_text())['passed'])
            self.assertTrue((checkout / '.riela/sessions').is_dir())

        # The retry record belongs to the preceding, completed session, not this one.
        gate.write_text('stale-control')
        other = job / 'retry.2'
        other.mkdir(mode=0o700)
        run(other, job / 'retry.1')
        self.assertEqual(gate.read_text(), 'stale-control')

    def test_generated_review_routes_with_local_riela(self):
        name = generate('emaki-parity', self.root)
        env = dict(os.environ, HOME=str(self.private), TMPDIR=str(self.private),
                   TMP=str(self.private), TEMP=str(self.private))
        base = ['riela', 'workflow']
        args = [name, '--workflow-definition-dir', str(self.root), '--output', 'json']
        def run(action, *extra):
            return subprocess.run([*base, action, *args, *extra], cwd=self.private,
                                  env=env, capture_output=True, text=True, timeout=240)

        def run_scenario(scenario, case, jsonl=False):
            case_dir = self.private / case
            case_dir.mkdir()
            path = case_dir / 'scenario.json'
            path.write_text(json.dumps(scenario))
            result = run('run', '--mock-scenario', str(path), '--max-steps', '15',
                         '--session-store', str(case_dir / 'sessions'),
                         '--artifact-root', str(case_dir / 'artifacts'),
                         *(['--output', 'jsonl'] if jsonl else []))
            diagnostic = result.stdout + result.stderr
            if jsonl:
                events = [json.loads(line) for line in result.stdout.splitlines() if line.strip()]
                return result, [e.get('stepId') for e in events
                                if e.get('type') == 'step_started'], diagnostic
            try:
                data = json.loads(result.stdout)
            except json.JSONDecodeError:
                data = {}
            session = data.get('session') or {}
            return result, [e['stepId'] for e in session.get('executions', [])], diagnostic

        validated = run('validate')
        self.assertEqual(validated.returncode, 0, validated.stdout + validated.stderr)
        self.assertTrue(json.loads(validated.stdout)['valid'])
        good = {'when': {'approved': True, 'passed': True},
                'payload': {'findings': 'reviewed', 'accepted': True}}
        steps = ('design', 'design-review', 'design-revision', 'implement', 'test',
                 'verify', 'review', 'accepted')
        def fixture():
            scenario = dict.fromkeys(steps, good)
            scenario['verify'] = {'when': {'passed': True},
                                  'payload': {'passed': True, 'exitCode': 0}}
            return scenario

        for review in ('design-review', 'review'):
            for decision in (True, False, None, 'true'):
                with self.subTest(review=review, decision=decision):
                    response = {'when': {} if decision is None else {'approved': decision},
                                'payload': {'findings': 'details'}}
                    scenario = fixture()
                    scenario[review] = [response, good]
                    result, history, diagnostic = run_scenario(
                        scenario, f'{review}-{type(decision).__name__}-{decision}')
                    if decision == 'true':
                        self.assertNotEqual(result.returncode, 0, diagnostic)
                        self.assertIn('DecodingError.typeMismatch', diagnostic)
                        self.assertNotIn('accepted', history, diagnostic)
                    else:
                        self.assertEqual(result.returncode, 0, diagnostic)
                        self.assertIn('accepted', history, diagnostic)
                        if decision is not True:
                            self.assertGreater(history.count(review), 1, diagnostic)
            scenario = fixture()
            scenario[review] = {'when': {}, 'payload': {'findings': 'details'}}
            result, history, diagnostic = run_scenario(scenario, f'{review}-absent-bounded', True)
            self.assertNotEqual(result.returncode, 0, diagnostic)
            self.assertGreater(history.count(review), 1, diagnostic)
            self.assertNotIn('accepted', history, diagnostic)
            for index, payload in enumerate(({}, {'findings': 123})):
                scenario = fixture()
                scenario[review] = {'when': {'approved': True}, 'payload': payload}
                result, history, diagnostic = run_scenario(scenario, f'{review}-malformed-{index}')
                self.assertNotEqual(result.returncode, 0, diagnostic)
                self.assertNotIn('accepted', history, diagnostic)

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
        outcome = {'decision': 'accept-with-residual-risks', 'trigger': 'terminal-step-reserve'}
        guarded = dict(result, rootOutput={'accepted': True, 'loopGuardOutcome': outcome})
        with self.assertRaises(ValueError):
            check([*steps, end, dict(final, result=guarded)])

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
        checkout = self.root / 'checkout'
        checkout.mkdir()
        rows = [
            'Test gatewayAdapterPreservesCLIExecutionControls() passed after 0.01 seconds.',
            'Test gatewayAdapterForwardsCodexModelAndEffort(model:effort:) with 15 test cases passed after 0.01 seconds.',
            'Test gatewayAdapterSurfacesCodexFailureAfterForwarding(model:) with 3 test cases passed after 0.01 seconds.',
        ]
        for row in rows:
            self.assertIn(row.split('(')[0].split()[1], CHECKS['riela'][-1])
        for observed in ([], rows[:1], rows[:2], [rows[0], rows[1].replace('15', '14'), rows[2]], rows):
            result = subprocess.check_output(
                [sys.executable, '-c', VERIFY, str(self.root / 'odin-followup-riela'), 'null', *CHECKS['riela']],
                cwd=checkout, env=self.verifier_env(checkout, self.root / 'odin-followup-riela', PATH=str(self.root), TRANSCRIPT='\n'.join(observed)))
            data = json.loads(result)
            self.assertEqual(data['exitCode'], 0)
            self.assertEqual(data['passed'], observed == rows)

    def test_swift_missing_diagnostic_at_transcript_limit(self):
        import resource
        import hashlib
        swift = self.root / 'swift'
        swift.write_text(f'#!{sys.executable}\n' +
                         "import os, pathlib, sys\n"
                         "log = next(pathlib.Path(os.environ['RIELA_VERIFICATION_DIR']).glob('attempt.*/verify.log'))\n"
                         "sys.stdout.write('x' * (4096 - log.stat().st_size))\n")
        swift.chmod(0o700)
        def limit_file_size():
            resource.setrlimit(resource.RLIMIT_FSIZE, (4096, 4096))
        checkout = self.root / 'checkout'
        checkout.mkdir()
        env = self.verifier_env(checkout, self.root / 'odin-followup-riela', PATH=str(self.root))
        result = subprocess.run([sys.executable, '-c', VERIFY, str(self.root / 'odin-followup-riela'),
                                 'null', *CHECKS['riela']], cwd=checkout, env=env, capture_output=True,
                                text=True, timeout=15, preexec_fn=limit_file_size)
        self.assertEqual(result.returncode, 0, result.stderr)
        report = json.loads(result.stdout)
        self.assertFalse(report['passed'])
        self.assertEqual(report['exitCode'], 0)
        self.assertEqual(len(report['missing']), 3)
        self.assertIn('Swift diagnostic write failed', ' '.join(report['errors']))
        log = Path(report['log'])
        self.assertEqual(report['sha256'], hashlib.sha256(log.read_bytes()).hexdigest())
        self.assertEqual(json.loads((log.parent / 'result.json').read_text()), report)

    def test_verification_retries_survive_scratch_cleanup(self):
        env = self.verifier_env(self.root, self.root)
        archive = Path(env['RIELA_VERIFICATION_DIR'])
        results = []
        temp = env['TMPDIR']
        if True:
            for cmd in [['./missing-check'], [sys.executable, '-c', 'print("verified")']]:
                result = json.loads(subprocess.check_output(
                    [sys.executable, '-c', VERIFY, str(self.root), 'null', *cmd], cwd=self.root, env=env))
                self.assertEqual(result['command'], cmd)
                latest = Path(temp) / 'verify.log'
                self.assertEqual(latest.read_bytes(), Path(result['log']).read_bytes())
                latest.write_text('manual experiment')
                results.append(result)
        import shutil
        shutil.rmtree(temp)
        self.assertFalse(Path(temp).exists())
        self.assertEqual([item['exitCode'] for item in results], [127, 0])
        self.assertEqual([item['passed'] for item in results], [False, True])
        self.assertEqual(len(list(archive.glob('attempt.*'))), 2)
        for result in results:
            log = Path(result['log'])
            self.assertEqual(json.loads(log.with_name('result.json').read_text()), result)
            self.assertEqual(hashlib.sha256(log.read_bytes()).hexdigest(), result['sha256'])

    def test_verification_creates_missing_private_scratch(self):
        checkout = self.root / 'checkout'
        checkout.mkdir()
        env = self.verifier_env(checkout, self.root)
        scratch_dir = Path(env['TMPDIR']).parent / 'run.missing'
        env['TMPDIR'] = str(scratch_dir)
        output = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(self.root), 'null', sys.executable, '-c', 'print("ok")'],
            cwd=checkout, env=env)
        result = json.loads(output)
        self.assertTrue(result['passed'], result)
        self.assertEqual((scratch_dir / 'verify.log').read_bytes(), Path(result['log']).read_bytes())

    def test_publication_rejects_linked_lock_and_archives_failure(self):
        env = self.verifier_env(self.root, self.root)
        temp = env['TMPDIR']
        if True:
            target = Path(temp) / 'target'
            target.write_text('unchanged')
            (Path(temp) / '.verify.lock').symlink_to(target)
            output = subprocess.check_output(
                [sys.executable, '-c', VERIFY, str(self.root), 'null',
                 sys.executable, '-c', 'print("verified")'], cwd=self.root, env=env)
            result = json.loads(output)
            self.assertFalse(result['passed'])
            self.assertEqual(result['exitCode'], 0)
            log = Path(result['log'])
            self.assertIn('Publication failed:', log.read_text())
            self.assertEqual(hashlib.sha256(log.read_bytes()).hexdigest(), result['sha256'])
            self.assertEqual(json.loads(log.with_name('result.json').read_text()), result)
            self.assertEqual(target.read_text(), 'unchanged')

    def test_publication_rejects_fifo_lock_without_blocking(self):
        env = self.verifier_env(self.root, self.root)
        temp = env['TMPDIR']
        if True:
            os.mkfifo(Path(temp) / '.verify.lock')
            output = subprocess.check_output(
                [sys.executable, '-c', VERIFY, str(self.root), 'null',
                 sys.executable, '-c', 'print("verified")'], cwd=self.root, env=env, timeout=5)
            result = json.loads(output)
            self.assertFalse(result['passed'])
            self.assertEqual(result['exitCode'], 0)
            log = Path(result['log'])
            self.assertIn('Publication failed:', log.read_text())
            self.assertEqual(hashlib.sha256(log.read_bytes()).hexdigest(), result['sha256'])
            self.assertEqual(json.loads(log.with_name('result.json').read_text()), result)

    def test_publication_commit_failure_rolls_back_latest(self):
        wrapper = """import os,sys
original=os.replace
failed=False
def replace(source, destination, **kwargs):
    global failed
    if str(destination).endswith('result.json') and not failed:
        failed=True
        raise OSError('injected result commit failure')
    return original(source,destination,**kwargs)
os.replace=replace
exec(sys.argv.pop(1))
"""
        for prior in (None, b'previous log'):
            with self.subTest(prior=prior):
                env = self.verifier_env(self.root, self.root)
                temp = env['TMPDIR']
                latest = Path(temp) / 'verify.log'
                if prior is not None:
                    latest.write_bytes(prior)
                archive = Path(env['RIELA_VERIFICATION_DIR'])
                output = subprocess.check_output(
                    [sys.executable, '-c', wrapper, VERIFY, str(self.root), 'null',
                     sys.executable, '-c', 'print("verified")'], cwd=self.root, env=env)
                result = json.loads(output)
                self.assertFalse(result['passed'])
                self.assertEqual(result['exitCode'], 0)
                log = Path(result['log'])
                self.assertIn('injected result commit failure', log.read_text())
                self.assertEqual(hashlib.sha256(log.read_bytes()).hexdigest(), result['sha256'])
                self.assertEqual(json.loads(log.with_name('result.json').read_text()), result)
                self.assertEqual(latest.read_bytes() if latest.exists() else None, prior)
                self.assertEqual(sorted(p.name for p in log.parent.iterdir()), ['result.json', 'verify.log'])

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

    def test_generated_verifier_profiles_match_client_map(self):
        expected = {
            'emaki-parity': 'build:port-raven', 'bukko-parity': 'build:port-raven',
            'noko-parity': 'noko:raven', 'gauge-parity': 'build:port-raven',
            'rich-lasso': 'build:port-raven', 'pdf-window': 'build:port-raven',
            'bukko-graph-camera': 'build:port-raven', 'bukko-book-chat': 'build:port-raven',
            'gekko-picking': 'build:raven', 'neko-input': 'build:raven',
            'nodetto-app': 'build:raven', 'music-things': 'build:port-raven',
            'soko': 'build:port-raven', 'odin-http-client': 'build:port-raven',
            'hako': 'build:raven', 'miko': 'build:raven', 'odin-graphql': 'build:raven',
        }
        for repo, target in expected.items():
            with self.subTest(repo=repo):
                dest = self.root / generate(repo, self.root)
                node = json.loads((dest / 'nodes/node-verify.json').read_text())
                args = node['command']['arguments']
                chain = (['vendor/emaki', 'vendor/gekko', 'vendor/raven']
                         if repo == 'nodetto-app' else ['vendor/raven'])
                self.assertEqual(json.loads(args[5]), [chain, target])
                self.assertEqual(args[6:], CHECKS.get(repo, ['mise', 'run', 'test']))

    def test_managed_launch_and_bootstrap_failure(self):
        self.root = self.root / 'checkout with spaces'
        self.root.mkdir()
        raven = self.root / 'vendor' / 'raven'
        (raven / 'cli').mkdir(parents=True)
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        subprocess.run(['git', 'init', '-q', str(raven)], check=True)
        def commit(message):
            subprocess.run(['git', '-C', str(raven), 'add', '.'], check=True)
            subprocess.run(['git', '-C', str(raven), '-c', 'user.name=Test',
                            '-c', 'user.email=test@example.com', 'commit', '-qm', message], check=True)
            return subprocess.check_output(['git', '-C', str(raven), 'rev-parse', 'HEAD'], text=True).strip()
        (raven / 'cli' / 'old').write_text('old')
        old = commit('old')
        (raven / 'cli' / 'run_dir.odin').write_text('')
        current = commit('managed')
        (self.root / 'mise.toml').write_text('')
        def pin(revision):
            subprocess.run(['git', '-C', str(self.root), 'update-index', '--add',
                            '--cacheinfo', '160000,' + revision + ',vendor/raven'], check=True)
        mise = self.root / 'mise'
        mise.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\" >> \"$CALLS\"\nif [ \"$1\" = run ]; then exit \"$BOOT_STATUS\"; fi\nshift 6\nexec \"$@\"\n")
        mise.chmod(0o700)
        env = self.verifier_env(self.root, self.root, PATH=str(self.root) + os.pathsep + os.defpath,
                                CALLS=str(self.root / 'calls'))
        cmd = [sys.executable, '-c', 'import sys;print(sys.argv[1])', 'a b;$']
        args = [sys.executable, '-c', VERIFY, str(self.root),
                json.dumps([['vendor/raven'], 'build:raven']), *cmd]
        def run(status='0'):
            return json.loads(subprocess.check_output(args, cwd=self.root,
                                                       env=dict(env, BOOT_STATUS=status)))
        self.assertEqual(run()['exitCode'], 127)  # A configured checkout must have a pin.
        subprocess.run(['git', '-C', str(self.root), 'update-index', '--add',
                        '--cacheinfo', '160000,' + current + ',vendor/raven/descendant'], check=True)
        self.assertEqual(run()['exitCode'], 127)
        self.assertFalse((self.root / 'calls').exists())
        subprocess.run(['git', '-C', str(self.root), 'update-index', '--force-remove',
                        'vendor/raven/descendant'], check=True)
        pin(current)
        binary = self.root / 'bin/raven'
        binary.parent.mkdir()
        binary.write_text('#!/bin/sh\nexit 99\n')
        binary.chmod(0o700)
        for status in ('0', '9'):
            result = run(status)
            self.assertEqual(result['exitCode'], int(status))
            self.assertEqual(result['command'], cmd)
            self.assertIn('Bootstrap:', Path(result['log']).read_text())
        calls = (self.root / 'calls').read_text().splitlines()
        self.assertEqual(calls, ['run', '--jobs', '1', 'build:raven',
                                 'exec', '--', str((self.root / 'bin/raven').resolve()), 'builds', 'run', '--', *cmd,
                                 'run', '--jobs', '1', 'build:raven'])
        binary.unlink()
        legacy = self.root / '.raven/raven'
        legacy.parent.mkdir()
        legacy.write_text('#!/bin/sh\nexit 99\n')
        legacy.chmod(0o700)
        (self.root / 'calls').unlink()
        self.assertEqual(run()['exitCode'], 0)
        self.assertEqual((self.root / 'calls').read_text().splitlines(),
                         ['run', '--jobs', '1', 'build:raven',
                          'exec', '--', '.raven/raven', 'builds', 'run', '--', *cmd])
        legacy.unlink()
        # Run each generated parity command through the managed cold-start path.
        python = self.root / 'python3'
        python.write_text('#!/bin/sh\nprintf "parity\\n" >> "$CALLS"\n')
        python.chmod(0o700)
        for name in ('gauge-parity', 'emaki-parity', 'bukko-parity', 'noko-parity'):
            with self.subTest(parity=name):
                (self.root / 'calls').unlink()
                target = 'noko:raven' if name == 'noko-parity' else 'build:port-raven'
                parity_args = [sys.executable, '-c', VERIFY, str(self.root),
                               json.dumps([['vendor/raven'], target]), *CHECKS[name]]
                result = json.loads(subprocess.check_output(
                    parity_args, cwd=self.root, env=dict(env, BOOT_STATUS='0')))
                self.assertEqual(result['exitCode'], 0)
                calls = (self.root / 'calls').read_text().splitlines()
                self.assertEqual(calls[:4], ['run', '--jobs', '1', target])
                self.assertEqual(calls.count('run'), 2)  # bootstrap and Raven lifecycle
                self.assertEqual(calls[-1], 'parity')
                (self.root / 'calls').unlink()
                result = json.loads(subprocess.check_output(
                    parity_args, cwd=self.root, env=dict(env, BOOT_STATUS='9')))
                self.assertEqual(result['exitCode'], 9)
                self.assertEqual((self.root / 'calls').read_text().splitlines(),
                                 ['run', '--jobs', '1', target])
                self.assertIn('Bootstrap:', Path(result['log']).read_text())
                self.assertEqual(json.loads(Path(result['log']).with_name('result.json').read_text()), result)
        python.unlink()
        proof = self.root / '.raven' / 'proof.log'
        proof.parent.mkdir(exist_ok=True)
        failing = [sys.executable, '-c',
                   'from pathlib import Path; import sys; Path(sys.argv[1]).write_text("proof"); print("child output"); sys.exit(8)',
                   str(proof)]
        result = json.loads(subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(self.root),
             json.dumps([['vendor/raven'], 'build:raven']), *failing],
            cwd=self.root, env=dict(env, BOOT_STATUS='0')))
        self.assertEqual(result['exitCode'], 8)
        self.assertEqual(proof.read_text(), 'proof')
        self.assertIn('child output', Path(result['log']).read_text())
        # Exercise the generated Neko command through a deterministic stand-in for
        # Raven's lifecycle; Raven itself is covered by the integration gate.
        wrapper = self.root / '.raven' / 'raven'
        wrapper.write_text('''#!/usr/bin/env python3
import os, pathlib, shutil, subprocess, sys, tempfile
assert sys.argv[1:4] == ['builds', 'run', '--']
run = tempfile.mkdtemp(prefix='run.', dir='.raven')
env = dict(os.environ, RAVEN_RUN_DIR=os.path.abspath(run))
code = subprocess.run(sys.argv[4:], env=env).returncode
if code == 0 and env.get('RAVEN_KEEP_TEST_SCRATCH') != '1':
    shutil.rmtree(run)
sys.exit(code)
''')
        wrapper.chmod(0o700)
        mise.write_text('#!/bin/sh\nif [ "$1" = run ]; then [ "$*" = "run --jobs 1 build:raven" ]; exit $?; fi\nshift 2\nexec "$@"\n')
        generated = self.root / generate('neko-input', self.root)
        emitted = json.loads((generated / 'nodes/node-verify.json').read_text())['command']['arguments']
        child = self.root / 'child with spaces'
        child.write_text('''#!/usr/bin/env python3
import os, pathlib, sys
p = pathlib.Path(os.environ['RAVEN_RUN_DIR'])
(p / 'scratch').write_text('disposable')
with open(os.environ['RUNS'], 'a') as f: print(p, file=f)
pathlib.Path('.raven/proof.log').write_text('durable')
print('child argv:', __import__('json').dumps(sys.argv[1:]))
sys.exit(int(os.environ['CHILD_STATUS']))
''')
        child.chmod(0o700)
        runs = self.root / 'run paths'
        sibling = self.root / '.raven' / 'unrelated'
        sibling.write_text('preserve')
        child_args = ['space ; $', '', 'line\nbreak', '-leading']
        for status, keep in [('0', '0'), ('8', '0'), ('0', '1')]:
            result = json.loads(subprocess.check_output(
                ['/usr/bin/env', *emitted[:6], str(child), *child_args], cwd=self.root,
                env=self.verifier_env(self.root, generated,
                                      PATH=str(self.root) + os.pathsep + os.defpath,
                                      RUNS=str(runs), CHILD_STATUS=status, RAVEN_KEEP_TEST_SCRATCH=keep)))
            self.assertEqual(result['exitCode'], int(status))
            self.assertIn('child argv: ' + json.dumps(child_args), Path(result['log']).read_text())
            self.assertEqual(sibling.read_text(), 'preserve')
            self.assertEqual(hashlib.sha256(Path(result['log']).read_bytes()).hexdigest(), result['sha256'])
            self.assertEqual(proof.read_text(), 'durable')
        paths = [Path(p) for p in runs.read_text().splitlines()]
        self.assertEqual(len(set(paths)), 3)
        self.assertFalse(paths[0].exists())
        self.assertTrue(all((p / 'scratch').exists() for p in paths[1:]))
        # Restore the argument-recording mock for the older-pin assertions.
        mise.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\" >> \"$CALLS\"\nif [ \"$1\" = run ]; then exit \"$BOOT_STATUS\"; fi\nshift 6\nexec \"$@\"\n")
        pin(old)
        self.assertEqual(run()['exitCode'], 0)  # The worktree may be newer than an older pin.
        subprocess.run(['git', '-C', str(raven), 'checkout', '-q', old], check=True)
        before = (self.root / 'calls').read_text()
        (raven / 'cli' / 'run_dir.odin').write_text('loose marker')
        (self.root / '.raven').mkdir(exist_ok=True)
        (self.root / '.raven' / 'raven').write_text('stale binary')
        self.assertEqual(run()['exitCode'], 0)
        self.assertEqual((self.root / 'calls').read_text(), before)
        pin(current)
        self.assertEqual(run()['exitCode'], 127)

    def test_graph_camera_evidence_gates_downstream_tasks(self):
        import base64
        import shutil
        if not shutil.which('mise') or not shutil.which('sips'):
            self.skipTest('mise and sips required')
        # A real PNG is decoded by the verifier, and tasks execute through mise.
        png = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
        (self.root / 'fixture.png').write_bytes(png)
        (self.root / 'camera.py').write_text("""import os, pathlib, shutil, sys
p = pathlib.Path(os.environ['RIELA_GRAPH_CAMERA_EVIDENCE_DIR'])
mode = os.environ['CAMERA_MODE']
if mode == 'nonzero': sys.exit(7)
if mode == 'stale':
    p.rmdir()
    p.symlink_to(pathlib.Path('stale-camera').resolve(), target_is_directory=True)
if mode in ('valid', 'corrupt', 'stale'):
    shutil.copyfile('fixture.png', p / 'frame.png')
    if mode == 'corrupt': (p / 'frame.png').write_bytes(bytes.fromhex('89504e470d0a1a0a') + b'corrupt')
    (p / 'events.json').write_text('[{}]')
    for name in ('quint-directed.log', 'quint-random.log', 'lean.log', 'negative-controls.log'):
        (p / name).write_text('evidence')
""")
        (self.root / 'mise.toml').write_text("""[tasks.'verify:graph-camera']
run = 'python3 camera.py'
[tasks.'test:canvas-window']
run = 'echo test >> downstream'
[tasks.'verify:canvas-drag']
run = 'echo drag >> downstream'
[tasks.'smoke:canvas-window']
run = 'echo smoke >> downstream'
""")
        # The receipt tolerates untracked check output only inside a repository,
        # so the fixture sources are tracked and the downstream marker is not.
        subprocess.run(['git', 'init', '-q'], cwd=self.root, check=True)
        subprocess.run(['git', 'add', 'fixture.png', 'camera.py', 'mise.toml'], cwd=self.root, check=True)
        base = self.root / 'odin-followup-bukko-graph-camera'
        env = self.verifier_env(self.root, base)
        args = [sys.executable, '-c', VERIFY, str(base), 'null', *CHECKS['bukko-graph-camera']]
        (self.root / 'stale-camera').mkdir()
        for mode in ('valid', 'missing', 'stale', 'corrupt', 'nonzero'):
            env['CAMERA_MODE'] = mode
            (self.root / 'downstream').unlink(missing_ok=True)
            result = json.loads(subprocess.check_output(args, cwd=self.root, env=env))
            self.assertEqual(result['passed'], mode == 'valid', mode)
            self.assertEqual((self.root / 'downstream').exists(), mode == 'valid', mode)
            if mode == 'valid':
                self.assertEqual((self.root / 'downstream').read_text().splitlines(), ['test', 'drag', 'smoke'])
            if mode == 'nonzero':
                self.assertEqual(result['exitCode'], 7)

    def test_non_odin_profile_ignores_mise_configuration(self):
        (self.root / 'mise.toml').write_text('')
        env = self.verifier_env(self.root, self.root)
        command = [sys.executable, '-c', 'print("direct profile")']
        result = json.loads(subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(self.root), 'null', *command],
            cwd=self.root, env=env))
        self.assertEqual(result['exitCode'], 0)
        self.assertEqual(result['command'], command)
        log = Path(result['log']).read_text()
        self.assertIn('direct profile', log)
        self.assertNotIn('Bootstrap:', log)

    def test_dangling_mise_configuration_fails_closed(self):
        config = self.root / 'mise.toml'
        env = self.verifier_env(self.root, self.root)
        args = [sys.executable, '-c', VERIFY, str(self.root),
                json.dumps([['vendor/raven'], 'build:raven']),
                sys.executable, '-c', 'print("direct")']
        direct = json.loads(subprocess.check_output(args, cwd=self.root, env=env))
        self.assertEqual(direct['exitCode'], 0)
        config.symlink_to('missing-config')
        failed = json.loads(subprocess.check_output(args, cwd=self.root, env=env))
        self.assertEqual(failed['exitCode'], 127)
        self.assertIn('mise.toml is not a file', Path(failed['log']).read_text())

    def test_nested_gitlink_selection_and_wrapper_failure(self):
        root = self.root
        paths = [root, root / 'vendor/emaki', root / 'vendor/emaki/vendor/gekko',
                 root / 'vendor/emaki/vendor/gekko/vendor/raven']
        for path in paths:
            path.mkdir(parents=True, exist_ok=True)
            subprocess.run(['git', 'init', '-q', str(path)], check=True)
        (paths[-1] / 'cli').mkdir()
        (paths[-1] / 'cli/run_dir.odin').write_text('')
        for index in reversed(range(len(paths))):
            path = paths[index]
            if index < len(paths) - 1:
                child = paths[index + 1]
                revision = subprocess.check_output(['git', '-C', str(child), 'rev-parse', 'HEAD'], text=True).strip()
                link = str(child.relative_to(path))
                subprocess.run(['git', '-C', str(path), 'update-index', '--add', '--cacheinfo',
                                '160000,' + revision + ',' + link], check=True)
            else:
                subprocess.run(['git', '-C', str(path), 'add', '.'], check=True)
            subprocess.run(['git', '-C', str(path), '-c', 'user.name=Test', '-c',
                            'user.email=test@example.com', 'commit', '-qm', 'fixture'], check=True)
        (root / 'vendor/gekko').symlink_to('emaki/vendor/gekko')
        (root / 'mise.toml').write_text('')
        mise = root / 'mise'
        mise.write_text('#!/bin/sh\nif [ "$1" = run ]; then [ "$*" = "run --jobs 1 build:raven" ] && test -f vendor/gekko/vendor/raven/cli/run_dir.odin; exit $?; fi\nexit 23\n')
        mise.chmod(0o700)
        command = [sys.executable, '-c', 'raise SystemExit(0)', 'space ; $']
        env = self.verifier_env(root, root, PATH=str(root) + os.pathsep + os.defpath)
        profile = [['vendor/emaki', 'vendor/gekko', 'vendor/raven'], 'build:raven']
        result = json.loads(subprocess.check_output([sys.executable, '-c', VERIFY, str(root),
                                                    json.dumps(profile), *command], cwd=root, env=env))
        self.assertEqual(result['exitCode'], 23)
        self.assertEqual(result['command'], command)
        log = Path(result['log']).read_text()
        self.assertIn('Bootstrap:', log)
        self.assertIn('Launch:', log)
        self.assertIn('builds', log)
        generated = root / generate('nodetto-app', root)
        emitted = json.loads((generated / 'nodes/node-verify.json').read_text())['command']['arguments']
        emitted_env = self.verifier_env(root, generated, PATH=str(root) + os.pathsep + os.defpath)
        emitted_result = json.loads(subprocess.check_output(
            ['/usr/bin/env', *emitted], cwd=root, env=emitted_env))
        self.assertEqual(emitted_result['exitCode'], 23)
        self.assertEqual(emitted_result['command'], emitted[6:])
        self.assertIn('Launch:', Path(emitted_result['log']).read_text())
        env = self.verifier_env(root, root, PATH=str(root) + os.pathsep + os.defpath)
        subprocess.run(['git', '-C', str(paths[1]), '-c', 'user.name=Test', '-c',
                        'user.email=test@example.com', 'commit', '--allow-empty', '-qm', 'drift'], check=True)
        result = json.loads(subprocess.check_output([sys.executable, '-c', VERIFY, str(root),
                                                    json.dumps(profile), *command], cwd=root, env=env))
        self.assertEqual(result['exitCode'], 127)
        self.assertNotIn('Bootstrap:', Path(result['log']).read_text())

    def test_command_exit_determines_pass(self):
        for code in (0, 1, 124):
            result = subprocess.check_output([sys.executable, '-c', VERIFY, str(self.root), 'null',
                       sys.executable, '-c', f'print("passed");raise SystemExit({code})'],
                       env=self.verifier_env(ROOT, self.root), text=True)
            data = json.loads(result)
            self.assertEqual(data['passed'], code == 0)
            self.assertEqual(data['exitCode'], code)
            self.assertIn('passed\n', Path(data['log']).read_text())


class ScratchAdmissionProbe(unittest.TestCase):
    setUp = CodexProfile.setUp
    test_probe_allocation = CodexProfile.test_probe_allocation_uses_checkout_build_parent_and_reclaims_runs
    test_probe_link_rejection = CodexProfile.test_probe_rejects_lexical_link_mismatch_before_child_launch

    def test_runner_job_rejects_nested_build_root_before_creation(self):
        checkout = self.root / 'job-checkout'
        checkout.mkdir()
        env = CodexProfile.verifier_env(self, checkout, checkout / 'base')
        archive = Path(env['RIELA_VERIFICATION_DIR'])
        job = archive.parent
        before = sorted(str(p.relative_to(job)) for p in job.rglob('*'))
        for parent in (job, job.parent):
            env['ODIN_BUILD_ROOT'] = str(parent / 'scratch')
            result = subprocess.check_output(
                [sys.executable, '-c', VERIFY, str(checkout / 'base'), 'null',
                 sys.executable, '-c', 'raise SystemExit(99)'], cwd=checkout, env=env, text=True)
            self.assertEqual(json.loads(result)['exitCode'], 127, result)
            self.assertFalse((parent / 'scratch').exists())
            self.assertEqual(before, sorted(str(p.relative_to(job)) for p in job.rglob('*')))

    def run_guarded_verifier(self, checkout, env):
        # An audit hook aborts before any directory could be created in real system temp.
        wrapper = '''import os, sys
roots = [os.path.realpath(p) for p in ('/tmp', '/var/tmp', '/private/tmp', '/private/var/tmp')]
try:
    roots.append(os.path.realpath(os.confstr('CS_DARWIN_USER_TEMP_DIR')))
except (AttributeError, ValueError, OSError):
    pass
def hook(event, args):
    if event in ('os.mkdir', 'os.rename', 'os.symlink'):
        path = os.path.realpath(os.fsdecode(args[0]))
        if any(path == r or path.startswith(r + os.sep) for r in roots):
            os._exit(97)
sys.addaudithook(hook)
exec(sys.argv.pop(1))
'''
        return subprocess.run(
            [sys.executable, '-c', wrapper, VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'raise SystemExit(99)'],
            cwd=checkout, env=env, text=True, stdout=subprocess.PIPE).stdout

    def test_probe_rejects_system_temp_storage_before_creation(self):
        checkout = self.root / 'systemp-checkout'
        checkout.mkdir()
        (checkout / '.raven').mkdir(mode=0o700)
        alias = self.root / 'systemp-alias'
        alias.symlink_to('/tmp', target_is_directory=True)
        name = 'odin-systemp-' + hashlib.sha256(os.fsencode(self.root)).hexdigest()[:12]
        roots = ['/tmp', '/var/tmp', '/private/tmp', '/private/var/tmp', str(alias)]
        try:
            roots.append(os.confstr('CS_DARWIN_USER_TEMP_DIR').rstrip('/'))
        except (AttributeError, ValueError, OSError):
            pass
        parent = checkout.resolve()
        hashed = checkout.name + '-' + hashlib.sha256(os.fsencode(parent)).hexdigest()[:12]
        for index, root in enumerate(roots):
            for mode in ('root', 'tmpdir', 'archive'):
                env = dict(os.environ, XDG_CONFIG_HOME=str(self.root / 'empty-config'))
                for key in ('TMPDIR', 'RIELA_VERIFICATION_DIR', 'RAVEN_BUILD_ROOT'):
                    env.pop(key, None)
                candidate = Path(root) / (name + str(index))
                if mode == 'root':
                    env['ODIN_BUILD_ROOT'] = str(candidate)
                else:
                    env['ODIN_BUILD_ROOT'] = str(self.root / 'systemp-build')
                    if mode == 'tmpdir':
                        env['TMPDIR'] = str(candidate / hashed / 'run.caller')
                    else:
                        env['TMPDIR'] = str(self.root / 'systemp-build' / hashed / 'run.caller')
                        env['RIELA_VERIFICATION_DIR'] = str(candidate / 'verification')
                result = self.run_guarded_verifier(checkout, env)
                verdict = json.loads(result)
                self.assertEqual(verdict['exitCode'], 127, (root, mode, result))
                self.assertIn('system temporary storage', verdict['error'], (root, mode))
                self.assertFalse(os.path.lexists(candidate), (root, mode))
        self.assertFalse((self.root / 'systemp-build').exists())

    def test_probe_rejects_raven_link_into_system_temp(self):
        # A dangling .raven link (direct and via a workspace alias) must not admit system temp.
        name = 'odin-raven-systemp-' + hashlib.sha256(os.fsencode(self.root)).hexdigest()[:12]
        alias = self.root / 'raven-systemp-alias'
        alias.symlink_to('/tmp', target_is_directory=True)
        for index, target in enumerate(('/tmp', '/var/tmp', str(alias))):
            checkout = self.root / f'raven-systemp-checkout{index}'
            checkout.mkdir()
            candidate = Path(target) / (name + str(index))
            (checkout / '.raven').symlink_to(candidate, target_is_directory=True)
            env = dict(os.environ, ODIN_BUILD_ROOT=str(self.root / f'raven-systemp-build{index}'),
                       XDG_CONFIG_HOME=str(self.root / 'empty-config'))
            for key in ('TMPDIR', 'RIELA_VERIFICATION_DIR', 'RAVEN_BUILD_ROOT'):
                env.pop(key, None)
            result = self.run_guarded_verifier(checkout, env)
            verdict = json.loads(result)
            self.assertEqual(verdict['exitCode'], 127, (target, result))
            self.assertIn('system temporary storage', verdict['error'], target)
            self.assertFalse(os.path.lexists(candidate), target)
            self.assertFalse((self.root / f'raven-systemp-build{index}').exists(), target)

    def test_probe_system_temp_check_ignores_overridden_tmpdir(self):
        # TMPDIR names a private run under configured storage that merely contains 'tmp'.
        checkout = self.root / 'tmpname-checkout'
        checkout.mkdir()
        (checkout / '.raven').mkdir(mode=0o700)
        build = self.root / 'my tmp build'
        hashed = checkout.name + '-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:12]
        parent = build / hashed
        parent.mkdir(parents=True, mode=0o700)
        run = parent / 'run.tmp caller'
        run.mkdir(mode=0o700)
        env = dict(os.environ, ODIN_BUILD_ROOT=str(build), TMPDIR=str(run),
                   XDG_CONFIG_HOME=str(self.root / 'empty-config'))
        for key in ('RIELA_VERIFICATION_DIR', 'RAVEN_BUILD_ROOT'):
            env.pop(key, None)
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'pass'], cwd=checkout, env=env, text=True)
        self.assertTrue(json.loads(result)['passed'], result)

    def test_missing_build_components_are_private_with_permissive_umask(self):
        checkout = self.root / 'mode-checkout'
        checkout.mkdir()
        (checkout / '.raven').mkdir(mode=0o700)
        build = self.root / 'new-parent' / 'new-build'
        env = dict(os.environ, ODIN_BUILD_ROOT=str(build),
                   XDG_CONFIG_HOME=str(self.root / 'empty-config'))
        for key in ('TMPDIR', 'RIELA_VERIFICATION_DIR', 'RAVEN_BUILD_ROOT'):
            env.pop(key, None)
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'pass'], cwd=checkout, env=env, text=True,
            preexec_fn=lambda: os.umask(0))
        self.assertTrue(json.loads(result)['passed'], result)
        for path in (build.parent, build):
            self.assertEqual(path.stat().st_mode & 0o777, 0o700)

    def test_probe_rejects_link_created_after_absence_check(self):
        checkout = self.root / 'late-checkout'
        checkout.mkdir()
        output = self.root / 'late-output'
        output.mkdir()
        target = output / ('late-checkout-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:16])
        target.mkdir()
        build = self.root / 'late-build'
        parent = build / (checkout.name + '-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:12])
        parent.mkdir(parents=True)
        run = parent / 'run.caller'
        run.mkdir(mode=0o700)
        sentinel = run / 'sentinel'
        sentinel.write_text('keep')
        env = dict(os.environ, TMPDIR=str(run), ODIN_BUILD_ROOT=str(build),
                   RAVEN_BUILD_ROOT=str(output), XDG_CONFIG_HOME=str(self.root / 'empty-config'),
                   LATE_TARGET=str(target))
        env.pop('RIELA_VERIFICATION_DIR', None)
        wrapper = '''import os, sys
original = os.lstat
def late(path, *args, **kwargs):
    if str(path).endswith('/run.caller'):
        os.lstat = original
        os.symlink(os.environ['LATE_TARGET'], '.raven')
    return original(path, *args, **kwargs)
os.lstat = late
exec(sys.argv.pop(1))
'''
        result = subprocess.check_output(
            [sys.executable, '-c', wrapper, VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'raise SystemExit(99)'], cwd=checkout, env=env, text=True)
        self.assertEqual(json.loads(result)['exitCode'], 127, result)
        self.assertEqual(sentinel.read_text(), 'keep')
        self.assertEqual([p.name for p in run.iterdir()], ['sentinel'])

    def test_protected_destination_is_untouched(self):
        checkout = self.root / 'protected-checkout'
        checkout.mkdir()
        raven = self.root / 'protected-raven'
        raven.mkdir()
        (checkout / '.raven').symlink_to(raven, target_is_directory=True)
        env = dict(os.environ, ODIN_BUILD_ROOT=str(raven / 'nested'))
        env.pop('TMPDIR', None)
        env.pop('RIELA_VERIFICATION_DIR', None)
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'raise SystemExit(99)'], cwd=checkout, env=env, text=True)
        self.assertEqual(json.loads(result)['exitCode'], 127)
        self.assertEqual(list(raven.iterdir()), [])

    def test_direct_runner_ignores_stale_raven_link(self):
        checkout = self.root / 'direct-checkout'
        checkout.mkdir()
        (checkout / '.raven').symlink_to(self.root / 'missing')
        env = CodexProfile.verifier_env(self, checkout, checkout / 'base')
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'pass'], cwd=checkout, env=env, text=True)
        self.assertTrue(json.loads(result)['passed'], result)

    def test_direct_runner_ignores_looping_raven_link(self):
        checkout = self.root / 'loop-checkout'
        checkout.mkdir()
        (checkout / '.raven').symlink_to('.raven')
        env = CodexProfile.verifier_env(self, checkout, checkout / 'base')
        result = subprocess.check_output(
            [sys.executable, '-c', VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'pass'], cwd=checkout, env=env, text=True)
        self.assertTrue(json.loads(result)['passed'], result)

    def test_probe_rejects_same_target_link_replacement_during_lookup(self):
        checkout = self.root / 'identity-checkout'
        checkout.mkdir()
        output = self.root / 'identity-output'
        output.mkdir()
        target = output / ('identity-checkout-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:16])
        target.mkdir()
        (checkout / '.raven').symlink_to(target)
        (checkout / 'replacement').symlink_to(target)
        sentinel = self.root / 'identity-child'
        env = dict(os.environ, ODIN_BUILD_ROOT=str(self.root / 'identity-build'),
                   RAVEN_BUILD_ROOT=str(output), XDG_CONFIG_HOME=str(self.root / 'empty-config'))
        env.pop('TMPDIR', None)
        env.pop('RIELA_VERIFICATION_DIR', None)
        wrapper = """import os, subprocess, sys
original = subprocess.Popen
def replace_link(args, **kwargs):
    process = original(args, **kwargs)
    if args[1:3] == ['builds', 'path']:
        os.replace('replacement', '.raven')
    return process
subprocess.Popen = replace_link
exec(sys.argv.pop(1))
"""
        result = subprocess.check_output(
            [sys.executable, '-c', wrapper, VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'from pathlib import Path; Path(%r).touch()' % str(sentinel)],
            cwd=checkout, env=env, text=True)
        self.assertEqual(json.loads(result)['exitCode'], 127, result)
        self.assertFalse(os.path.lexists(checkout / 'replacement'), 'Raven lookup wrapper did not fire')
        self.assertFalse(sentinel.exists())

    def test_probe_rejects_relink_after_admission(self):
        checkout = self.root / 'relink-checkout'
        checkout.mkdir()
        old = self.root / 'old-raven'
        old.mkdir()
        output = self.root / 'configured-output'
        output.mkdir()
        target = output / ('relink-checkout-' + hashlib.sha256(os.fsencode(checkout.resolve())).hexdigest()[:16])
        target.mkdir()
        (checkout / '.raven').symlink_to(old)
        (checkout / 'replacement').symlink_to(target)
        run = old / 'run.caller'
        run.mkdir(mode=0o700)
        sentinel = run / 'sentinel'
        sentinel.write_text('keep')
        env = dict(os.environ, TMPDIR=str(run), ODIN_BUILD_ROOT=str(self.root / 'build'),
                   RAVEN_BUILD_ROOT=str(output), XDG_CONFIG_HOME=str(self.root / 'empty-config'))
        env.pop('RIELA_VERIFICATION_DIR', None)
        wrapper = '''import os, tempfile, sys
original = tempfile.mkdtemp
def relink(*args, **kwargs):
    os.replace('replacement', '.raven')
    tempfile.mkdtemp = original
    return original(*args, **kwargs)
tempfile.mkdtemp = relink
exec(sys.argv.pop(1))
'''
        result = subprocess.check_output(
            [sys.executable, '-c', wrapper, VERIFY, str(checkout / 'base'), 'null',
             sys.executable, '-c', 'pass'], cwd=checkout, env=env, text=True)
        self.assertEqual(json.loads(result)['exitCode'], 127, result)
        self.assertEqual(sentinel.read_text(), 'keep')
        self.assertEqual([p.name for p in run.iterdir()], ['sentinel'])


if __name__ == '__main__':
    unittest.main()
