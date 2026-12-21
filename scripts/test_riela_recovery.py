"""Offline controls for migration runner ownership, restart and acceptance."""
import fcntl
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

import riela_recovery as recovery
import run_riela_codex as runner
from riela_codex import checkout_binding, input_digest
from riela_codex_followup import generate


class Reconcile(unittest.TestCase):
    def setUp(self):
        tmp = runner.scratch(Path(__file__).resolve().parents[1])
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cwd = self.root / 'checkout'
        self.store = self.cwd / '.riela/sessions'
        self.locks = self.store / 'runtime-records/execution-locks'
        self.locks.mkdir(parents=True)
        self.name = generate('hako', self.root / 'definitions')
        self.sid = self.name + '-session-3'
        self.job = self.root / self.name
        self.job.mkdir()
        self.common = dict(workflowId=self.name, sessionId=self.sid)
        self.start = dict(self.common, type='session_started')
        self.context = dict(type='run_context', sessionId=self.sid,
                            workflowName=self.name, sessionStore=str(self.store))
        self.log = self.job / 'run.jsonl'
        self.log.write_text(json.dumps(self.start)+'\n'+json.dumps(self.context)+'\n{"broken":')

    def test_previous_bundle_is_immutable(self):
        defs = self.root / 'definitions'
        prompt = Path(self.name) / 'prompts/implement.md'
        (defs / prompt).write_text('Implement within scope.')
        retry = runner.retry_definitions(defs, self.name, self.job)
        self.assertEqual((defs / prompt).read_text(), 'Implement within scope.')
        self.assertIn('Leave cleanup to the runner', (retry / prompt).read_text())
        runner.check_models(retry / self.name)

    def test_lock_and_status(self):
        args = self.name, self.sid, self.cwd, {}
        self.assertEqual(recovery.inspect(*args), ('unknown', None))
        with (self.locks / (self.sid+'.lock')).open('w') as owner:
            fcntl.flock(owner, fcntl.LOCK_EX)
            with patch.object(subprocess, 'check_output') as call:
                self.assertEqual(recovery.inspect(*args), ('owned', None))
                call.assert_not_called()
        record = dict(sessionId=self.sid, workflowName=self.name, status='failed', currentStepId='test')
        with patch.object(subprocess, 'check_output') as call:
            call.side_effect = subprocess.TimeoutExpired('riela', 60)
            self.assertEqual(recovery.inspect(*args), ('unknown', None))
            call.side_effect = None
            call.return_value = json.dumps(record)
            self.assertEqual(recovery.inspect(*args), ('failed', 'test'))
            call.return_value = json.dumps(dict(record, sessionId='other'))
            with self.assertRaises(ValueError):
                recovery.inspect(*args)

    def test_torn_first_event_requires_reaped_writer(self):
        args = self.name, self.job, self.cwd, {}
        self.log.write_bytes(b'{"type":"session_started","note":"\xe3')
        with self.assertRaises(UnicodeError):
            recovery.next_entry(*args)
        (self.job / "exit").write_text("-9")
        self.assertEqual(recovery.next_entry(*args), "design-revision")
        self.log.write_bytes(b'{"type":\n')
        with self.assertRaises(ValueError):
            recovery.next_entry(*args)

    def test_wait_and_cancel(self):
        args = self.name, self.job, self.cwd, {}
        states = [('running', 'review'), ('owned', None), ('unknown', None),
                  ('suspended', 'review'), ('running', 'test'), ('running', 'test')]
        with patch.object(recovery, 'inspect', side_effect=states), patch.object(recovery.time, 'sleep') as sleep:
            self.assertEqual(recovery.next_entry(*args), 'design-review')
            self.assertEqual(sleep.call_count, 5)
        with patch.object(recovery, 'inspect', return_value=('cancelled','test')):
            with self.assertRaisesRegex(RuntimeError, 'cancelled'):
                recovery.next_entry(*args)
        with patch.object(recovery, 'inspect', return_value=('failed','design')):
            self.assertEqual(recovery.next_entry(*args), 'design-revision')
        self.log.write_text(json.dumps(self.start)+'\n'+json.dumps(dict(self.context,sessionStore='/other'))+'\n')
        with self.assertRaisesRegex(ValueError, 'wrong session'):
            recovery.next_entry(*args)

    def test_follow_through_missing_approval(self):
        original = self.log.read_bytes()
        calls = []
        def launch(defs, name, cwd, job, entry, lock):
            self.assertLess(len(calls), 2)
            self.assertNotIn(job, calls)
            calls.append(job)
            self.assertEqual(entry, 'design-review')
            events = [self.start, self.context]
            if len(calls) == 2:
                events += [dict(self.common, type='step_completed', stepId=a, currentStepId=b)
                           for a,b in [('verify','review'), ('review','accepted'), ('accepted','accepted')]]
            events.append(dict(self.common, type='session_completed', currentStepId='accepted',
                               status='completed', exitCode=0))
            result = dict(workflowId=name, session=dict(self.common,currentStepId='accepted'),
                          status='completed',exitCode=0,rootOutput=dict(accepted=True))
            events.append(dict(type='run_result',result=result))
            (job / 'run.jsonl').write_text(''.join(json.dumps(e)+'\n' for e in events))
            (job / 'exit').write_text('0')
            if len(calls) == 2:
                # A generated workflow is accepted only with a receipt bound to the exact source.
                receipt = job / 'verification' / 'attempt.one'
                receipt.mkdir(parents=True)
                (receipt / 'result.json').write_text(json.dumps(dict(
                    passed=True, exitCode=0, workflow=name, checkout=checkout_binding(cwd),
                    attempt='attempt.one', inputs=input_digest(cwd, ('docs/' + name + '/',)),
                    errors=[], missing=[])))
        states = [('failed','review'), ('completed','accepted')]
        with patch.object(runner, 'launch', launch), patch.object(runner.time, 'sleep'), \
                patch.object(recovery, 'inspect', side_effect=states):
            runner.run(self.root, self.name, self.cwd, follow=True)
            self.assertEqual(len(calls), 2)
            self.assertEqual(self.log.read_bytes(), original)
            self.assertTrue(runner.accepted(self.name, calls[-1], self.cwd))
            self.assertFalse(runner.accepted(self.name, calls[-1]))  # no checkout, no receipt check
            with self.assertRaises(FileExistsError):
                runner.run(self.root, self.name, self.cwd)


if __name__ == '__main__':
    unittest.main()
