import json
import shutil
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from odin_paths import build_dir
from riela_codex import REVIEW_DIRECTIVE, REVIEW_RULE, prepare, review_policy
from riela_codex_followup import TASKS, generate

ROOT = Path(__file__).resolve().parents[1]
OLD_SNAPSHOT = 'Review only critical or high-impact issues (P0/P1) in this change. Block only for a concrete, reachable serious failure or direct evidence that a mandatory check can accept broken behavior. Examples include data loss, unsafe resource use, a crash or hang, a significant user-visible regression, a missing core capability, a broken build, a violated invariant or false approval. At design time judge the proposed behavior and checks. Leave implementation evidence to final review. Do not raise minor items, optional suggestions, style, naming, formatting, wording, ordering preferences, speculative risks, extra test permutations or unrelated improvements. A deviation from a plan alone is insufficient. Identify the serious consequence, trigger, evidence and minimum correction for each blocker in one pass. On retry check the fixes and consequential regressions. Approve explicitly when no blockers remain and required checks for this stage pass. Never waive required verification or approval. Review only. Leave product and test edits to the workers.'


def prompts(bundle):
    graph = json.loads((bundle / 'workflow.json').read_text())
    result = {}
    for node in graph['nodes']:
        spec = json.loads((bundle / node['nodeFile']).read_text())
        if 'promptTemplateFile' in spec:
            result[node['id']] = (bundle / spec['promptTemplateFile']).read_text()
    return result


class ReviewPolicyTests(unittest.TestCase):
    def test_exact_rule_and_legacy_upgrade(self):
        old = OLD_SNAPSHOT
        addition = ('Require evidence tied to the current change. A hypothetical future edit escaping detection or an untested permutation alone is not P0/P1. A verification gap blocks only if a stated mandatory check is absent, broken or demonstrably gives a false result. On re-review, limit findings to unresolved blockers, serious regressions caused by the fix, or newly discovered concrete critical failures.')
        self.assertEqual(REVIEW_RULE, old + ' ' + addition)
        original = 'evidence before\n' + old + '\n' + REVIEW_DIRECTIVE + '\napproved\nevidence after: ' + old
        expected = original.replace(old, REVIEW_RULE, 1)
        for role in ('design-review', 'review'):
            with self.subTest(role=role):
                self.assertEqual(review_policy(role, original), expected)
                self.assertEqual(review_policy(role, expected), expected)
        self.assertEqual(review_policy('implement', original), original)

    def test_prepared_legacy_bundle_twice(self):
        with tempfile.TemporaryDirectory(prefix='review-policy.') as temp:
            root = Path(temp)
            source = root / 'source' / 'markup-cache'
            source.parent.mkdir()
            shutil.copytree(ROOT / '.riela/workflows/markup-cache', source)
            graph = json.loads((source / 'workflow.json').read_text())
            node = next(n for n in graph['nodes'] if n['id'] == 'review')
            spec = json.loads((source / node['nodeFile']).read_text())
            prompt = source / spec['promptTemplateFile']
            original = 'evidence before\n' + OLD_SNAPSHOT + '\n' + REVIEW_DIRECTIVE + '\napproved\nevidence after: ' + OLD_SNAPSHOT
            prompt.write_text(original)
            first_root = root / 'first'
            second_root = root / 'second'
            first_root.mkdir()
            second_root.mkdir()
            first = prepare(source, first_root)
            second = prepare(first, second_root)
            for bundle in (first, second):
                text = prompts(bundle)['review']
                self.assertIn(original.replace(OLD_SNAPSHOT, REVIEW_RULE, 1), text)
                self.assertEqual(text.count(REVIEW_RULE), 1)
                self.assertEqual(text.count(REVIEW_DIRECTIVE), 1)
            self.assertEqual(prompt.read_text(), original)

    def test_policy_preserves_prompt_and_other_roles(self):
        body = 'approval first\n\nEvidence after approval.\n'
        for role in ('design-review', 'review'):
            with self.subTest(role=role):
                decorated = review_policy(role, body)
                self.assertTrue(decorated.endswith(body))
                self.assertEqual(review_policy(role, decorated), decorated)
                existing = 'before\n' + REVIEW_RULE + '\nafter\n'
                self.assertEqual(review_policy(role, existing), existing)
        for role in ('design', 'design-revision', 'implement', 'test', 'verify'):
            self.assertEqual(review_policy(role, body), body)

    def check_policy(self, items):
        for ident, text in items.items():
            count = int(ident in ('design-review', 'review'))
            self.assertEqual(text.count(REVIEW_RULE), count, ident)
            self.assertEqual(text.count(REVIEW_DIRECTIVE), count, ident)

    def test_generated_and_prepared_profiles(self):
        for requirement in (
            'Review only critical or high-impact issues (P0/P1)',
            'data loss, unsafe resource use, a crash or hang',
            'a significant user-visible regression, a missing core capability',
            'Do not raise minor items',
            'Approve explicitly when no blockers remain and required checks for this stage pass.',
            'Never waive required verification or approval.',
        ):
            with self.subTest(requirement=requirement):
                self.assertIn(requirement, REVIEW_RULE)
        with tempfile.TemporaryDirectory(prefix='run.', dir=build_dir(ROOT)) as temp:
            root = Path(temp)
            for profile in TASKS:
                name = generate(profile, root)
                original = prompts(root / name)
                self.check_policy(original)
                for ident, text in original.items():
                    if ident != "design-revision":
                        self.assertIn(TASKS[profile], text)
                target = root / (name + '-prepared')
                target.mkdir()
                self.check_policy(prompts(prepare(root / name, target)))

    def test_generation_changes_only_reviewer_prompts(self):
        with tempfile.TemporaryDirectory(prefix='run.', dir=build_dir(ROOT)) as temp:
            root = Path(temp)
            baseline = root / 'baseline'
            decorated = root / 'decorated'
            for profile in TASKS:
                with self.subTest(profile=profile):
                    with patch('riela_codex_followup.review_policy', side_effect=lambda role, text: text):
                        name = generate(profile, baseline)
                    generate(profile, decorated)
                    before = prompts(baseline / name)
                    after = prompts(decorated / name)
                    self.assertEqual(before.keys(), after.keys())
                    for ident, text in before.items():
                        if ident in ('design-review', 'review'):
                            self.assertEqual(after[ident], REVIEW_RULE + '\n\n' + REVIEW_DIRECTIVE + '\n\n' + text)
                        else:
                            self.assertEqual(after[ident], text, ident)

    def test_imported_workflow_and_preservation(self):
        source = ROOT / '.riela/workflows/markup-cache'
        with tempfile.TemporaryDirectory(prefix='run.', dir=build_dir(ROOT)) as temp:
            before = prompts(source)
            after = prompts(prepare(source, Path(temp)))
            self.check_policy(after)
            for ident in ('design-review', 'review'):
                self.assertIn(REVIEW_RULE, after[ident])
                self.assertIn('approved', after[ident])
            self.assertEqual(review_policy('review', 'evidence before\napproved\nevidence after'),
                             REVIEW_RULE + '\n\n' + REVIEW_DIRECTIVE + '\n\nevidence before\napproved\nevidence after')
            self.assertEqual(prompts(source), before)


if __name__ == '__main__':
    unittest.main()
