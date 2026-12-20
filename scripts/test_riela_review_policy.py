import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from odin_paths import build_dir
from riela_codex import REVIEW_DIRECTIVE, REVIEW_RULE, prepare, review_policy
from riela_codex_followup import TASKS, generate

ROOT = Path(__file__).resolve().parents[1]


def prompts(bundle):
    graph = json.loads((bundle / 'workflow.json').read_text())
    result = {}
    for node in graph['nodes']:
        spec = json.loads((bundle / node['nodeFile']).read_text())
        if 'promptTemplateFile' in spec:
            result[node['id']] = (bundle / spec['promptTemplateFile']).read_text()
    return result


class ReviewPolicyTests(unittest.TestCase):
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
