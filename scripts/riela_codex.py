"""Build an isolated Codex-only Riela definition. Keep project command gates intact."""
import argparse
import json
from pathlib import Path
import re
import shutil

MODELS = {'design-revision': 'gpt-6.2-sol', 'design': 'gpt-6.3-astra', 'design-review': 'gpt-6.2-sol',
          'implement': 'gpt-6.1-terra', 'test': 'gpt-6.1-terra', 'review': 'gpt-6.2-sol'}


OLD_REVIEW_RULE = 'Review only critical or high-impact issues (P0/P1) in this change. Block only for a concrete, reachable serious failure or direct evidence that a mandatory check can accept broken behavior. Examples include data loss, unsafe resource use, a crash or hang, a significant user-visible regression, a missing core capability, a broken build, a violated invariant or false approval. At design time judge the proposed behavior and checks. Leave implementation evidence to final review. Do not raise minor items, optional suggestions, style, naming, formatting, wording, ordering preferences, speculative risks, extra test permutations or unrelated improvements. A deviation from a plan alone is insufficient. Identify the serious consequence, trigger, evidence and minimum correction for each blocker in one pass. On retry check the fixes and consequential regressions. Approve explicitly when no blockers remain and required checks for this stage pass. Never waive required verification or approval. Review only. Leave product and test edits to the workers.'
REVIEW_RULE = OLD_REVIEW_RULE + ' Require evidence tied to the current change. A hypothetical future edit escaping detection or an untested permutation alone is not P0/P1. A verification gap blocks only if a stated mandatory check is absent, broken or demonstrably gives a false result. On re-review, limit findings to unresolved blockers, serious regressions caused by the fix, or newly discovered concrete critical failures.'
REVIEW_DIRECTIVE = 'Treat implementation and test imperatives in the task body as context for evaluating the proposed solution in design review or the verified work in final review. Leave implementation and future test execution to the workers and verification stage.'


def review_policy(ident, text):
    if ident not in ("design-review", "review") or REVIEW_RULE in text:
        return text
    if OLD_REVIEW_RULE in text:
        return text.replace(OLD_REVIEW_RULE, REVIEW_RULE, 1)
    return REVIEW_RULE + "\n\n" + REVIEW_DIRECTIVE + "\n\n" + text


LEGACY_SCRATCH = ("Use the runner's private TMPDIR for disposable probes and unique filenames. "
                  "Leave cleanup to the runner. Do not issue deletion commands or shell cleanup traps. "
                  "Keep required evidence under Raven. Never delegate a refused operation. ")
SCRATCH = ("Place temporary checkouts, snapshots, experimental mutations and trial copies exclusively "
           "under the private TMPDIR. Copy only needed sources; exclude .raven, _apalache-out, "
           ".riela sessions and build products at every depth, including symlinks. "
           "Keep durable proof and verification evidence, including failures, in the actual Raven output. "
           "Leave cleanup to the runner. Do not delegate refused operations. ")


def ignore_bundle_artifacts(directory, names):
    excluded = {'.raven', '_apalache-out', '.riela', 'bin', 'build', 'dist', '__pycache__'}
    suffixes = ('.o', '.obj', '.dSYM', '.pdb', '.exe', '.olean', '.ilean', '.a', '.pyc')
    def artifact(name):
        path = Path(directory) / name
        if name in excluded or name.endswith(suffixes) or path.is_symlink():
            return True
        if path.is_file():
            with path.open('rb') as stream:
                magic = stream.read(4)
            return magic in (b'\x7fELF', b'\xfe\xed\xfa\xce', b'\xce\xfa\xed\xfe',
                             b'\xfe\xed\xfa\xcf', b'\xcf\xfa\xed\xfe',
                             b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca') or magic[:2] == b'MZ'
        return False
    return {name for name in names if artifact(name)}


def normalize_scratch(text):
    text = text.replace("On retry read .raven/terminal-emphasis-workflow.log and review.md before editing.",
                        "On retry read the log path reported by the relevant verification attempt and review.md before editing.")
    # Older project prompts embedded these directives in ordinary prose.
    text = re.sub(r'Keep all generated files in Raven home\.', 'Keep durable evidence in the actual Raven output and disposable work under private TMPDIR.', text, flags=re.I)
    text = re.sub(r"resolve scratch per AGENTS\.md", "use private TMPDIR for scratch", text, flags=re.I)
    text = re.sub(r"Follow the temporary directory policy in AGENTS\.md for HOME and TMPDIR\.", "Use the inherited private TMPDIR for disposable work.", text, flags=re.I)
    text = re.sub(r"Use scoped\s+temporary directories and Raven evidence as in AGENTS\.md\.", "Use the inherited private TMPDIR for disposable work and keep Raven evidence in the actual Raven output.", text, flags=re.I)
    text = re.sub(r'Resolve the hashed root with python3 -B scripts/odin_paths\.py and use a private run\.XXXXXXXX directory there for TMPDIR, TMP and TEMP\.', 'Use the inherited private TMPDIR for disposable work.', text, flags=re.I)
    text = re.sub(r'temporary files in a private run directory from scripts/odin_paths\.py before changing HOME', 'temporary files under private TMPDIR', text, flags=re.I)
    text = re.sub(r'checkout-specific scratch\s+(?:from|as in) AGENTS\.md', 'private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'For cleanup use only a\s+private temporary directory created for that invocation under the hashed Odin\s+build root\.', 'Leave private TMPDIR cleanup to the runner.', text, flags=re.I)
    text = re.sub(r'a private Ember copy under `\.raven`', 'a private Ember copy under TMPDIR', text, flags=re.I)
    text = re.sub(r'When using a clean Odin snapshot, copy the verified \.raven/media-reference directory into the snapshot first\.', 'Read the verified .raven/media-reference directory in the original checkout; do not copy it into a snapshot.', text, flags=re.I)
    text = re.sub(r'disposable synthetic coordinator fixture below \.raven', 'disposable synthetic coordinator fixture under private TMPDIR', text, flags=re.I)
    text = re.sub(r'checkout-hashed scratch', 'private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'Use private \.raven runs and hashed build roots(?: as in scripts/odin_paths\.py)?', 'Use private TMPDIR for disposable work', text, flags=re.I)
    text = re.sub(r'the hashed directory printed by `python3 -B scripts/odin_paths\.py` for (?:temp )?scratch', 'private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'Use scripts/odin_paths\.py for hashed scratch', 'Use private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'Use hashed scratch through scripts/odin_paths\.py', 'Use private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'Keep scratch under \.raven, never in the home directory\.', 'Use the inherited private TMPDIR for scratch.', text, flags=re.I)
    text = re.sub(r'Never write scratch under HOME\.', 'Use the inherited private TMPDIR for scratch.', text, flags=re.I)
    # Replace only the disposable-work directive, leaving evidence instructions intact.
    text = re.sub(r'scratch under \.raven', 'scratch under private TMPDIR', text, flags=re.I)
    text = re.sub(r'all other scratch under the hashed directory printed by `python3 -B scripts/odin_paths\.py` with explicit absolute templates', 'all other scratch under private TMPDIR', text, flags=re.I)
    text = re.sub(r'Keep scratch under \.raven, never in the home directory\.', '', text, flags=re.I)
    text = re.sub(r'Use unique \.raven directories for scratch\.', '', text, flags=re.I)
    text = re.sub(r'Use unique scratch directories under \.raven\.', '', text, flags=re.I)
    text = re.sub(r'Use private \.raven runs and hashed build roots\.', '', text, flags=re.I)
    text = re.sub(r'temporary artifacts (?:into|in|under) unique \.raven directories', 'temporary artifacts under the private TMPDIR', text, flags=re.I)
    text = re.sub(r'temporary artifacts under \.raven', 'temporary artifacts under the private TMPDIR', text, flags=re.I)
    text = re.sub(r'private scratch under the hashed Odin build path', 'private scratch under TMPDIR', text, flags=re.I)
    text = re.sub(r'Use scripts/odin_paths\.py and fresh scratch under the inherited hashed build root', 'Use private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'Use python3 -B scripts/odin_paths\.py for scratch', 'Use private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'the hashed directory printed by `python3 -B scripts/odin_paths\.py` for other intermediates', 'private TMPDIR for other intermediates', text, flags=re.I)
    text = re.sub(r'Use scripts/odin_paths\.py and (?:unique|fresh) scratch under the (?:inherited|hashed Odin) build root', 'Use private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'Use (?:absolute )?the hashed directory printed by `python3 -B scripts/odin_paths\.py` for scratch', 'Use private TMPDIR for scratch', text, flags=re.I)
    text = re.sub(r'Use scripts/odin_paths\.py for scratch', 'Use private TMPDIR for scratch', text, flags=re.I)
    previous = SCRATCH.replace('Leave cleanup to the runner.', 'Let the runner clean its private directory.')
    pattern = re.compile('|'.join(re.escape(x.rstrip()) for x in (LEGACY_SCRATCH, SCRATCH, previous)))
    found = False
    def replace(match):
        nonlocal found
        if found:
            return ''
        found = True
        return SCRATCH.rstrip()
    text = pattern.sub(replace, text)
    return text if found else text + '\n' + SCRATCH + '\n'


def inline_bundle_readme(text, bundle):
    readme = bundle / 'README.md'
    reference = (f'Read .riela/workflows/{bundle.name}/README.md in full before acting. '
                 'All scope, evidence and isolation requirements there apply.')
    references = (reference, f'Read .riela/workflows/{bundle.name}/README.md in full first.',
                  f'Read .riela/workflows/{bundle.name}/README.md before acting.',
                  f'Read .riela/workflows/{bundle.name}/README.md and the Emaki source packages it names.',
                  f'Read .riela/workflows/{bundle.name}/README.md and the historical sources it names.')
    if readme.is_file():
        for item in references:
            if item in text:
                suffix = (' Read the Emaki source packages named above.' if 'and the Emaki source packages' in item else
                          ' Read the historical sources named above.' if 'and the historical sources' in item else '')
                text = text.replace(item, 'Bundle instructions:\n' + normalize_scratch(readme.read_text()) + '\nEnd bundle instructions.' + suffix)
    return text


def worker_models(steps):
    if 'optimize' in steps:
        return dict(MODELS, optimize=MODELS['implement'])
    return MODELS


def write(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n')


def split_design(target, graph):
    """Astra has no incoming edge. Revisions repeat the original proof path."""
    steps = {s['id']: s for s in graph['steps']}
    if 'design-revision' in steps:
        return
    initial = next(n for n in graph['nodes'] if n['id'] == 'design')
    spec = json.loads((target / initial['nodeFile']).read_text())
    prompt = (target / spec['promptTemplateFile']).read_text()
    revision = 'design-revision'
    node_file = 'nodes/node-design-revision.json'
    prompt_file = 'prompts/design-revision.md'
    spec.update(id=revision, model=MODELS[revision], promptTemplateFile=prompt_file)
    write(target / node_file, spec)
    (target / prompt_file).write_text(
        'Revise the existing design using the latest proof or review findings. '
        'Preserve resolved decisions and address all outstanding findings.\n' +
        re.sub(r'(?i)gpt-6\.3-astra|\bastra\b', MODELS[revision], prompt))
    graph['nodes'].append(dict(id=revision, nodeFile=node_file))
    graph['steps'].append(dict(steps['design'], id=revision, nodeId=revision))
    for step in graph['steps']:
        for edge in step.get('transitions', []):
            if edge['toStepId'] == 'design':
                edge['toStepId'] = revision


def codex_file_access(spec, text):
    """Translate Muse's file-only tool set to the Codex workspace interface."""
    if spec['id'] not in ('implement', 'test', 'optimize'):
        return text
    spec.get('variables', {}).pop('museAdditionalArgs', None)
    for prefix in (
        'Use file reading and editing tools only in this step. Do not invoke the shell or request command approval.',
        'Use file reading and editing tools only. Do not invoke the shell.',
        'Use file tools only. Do not invoke the shell.',
    ):
        if text.startswith(prefix):
            text = ('In this Codex step, perform file operations only. Use the local shell for '
                    'file listing, searching and reading, and apply_patch or local file edits for '
                    'writing within the assigned scope. This is how Codex performs the file-only '
                    'work described in the workflow README. Leave all builds, tests and verification '
                    'to the independent command gate. No network, git writes or permission changes.'
                    + text[len(prefix):])
            break
    return re.sub(r'(?m)(^|\s)Ember:', r'\1Terra:', text)


def prepare(src, root):
    if src.is_symlink():
        raise ValueError(f'symlink bundle root: {src}')
    target = root / src.name
    graph_path = src / 'workflow.json'
    if graph_path.is_symlink():
        raise ValueError(f'symlink workflow graph: {graph_path}')
    graph = json.loads(graph_path.read_text())
    if graph['workflowId'] != src.name or graph['entryStepId'] != 'design':
        raise ValueError('expected a design-first workflow')
    steps = {s['id']: s for s in graph['steps']}
    if not {'design', 'design-review', 'implement', 'verify', 'review', 'accepted'} <= steps.keys():
        raise ValueError('missing review or verification gates')
    shutil.copytree(src, target, ignore=ignore_bundle_artifacts)
    readme = target / 'README.md'
    if readme.is_file():
        readme.write_text(normalize_scratch(readme.read_text()))
    for section in (graph, graph.get('loop', {})):
        if 'description' in section:
            section['description'] = re.sub(r'(?i)\b(?:gemini[- ](?:4[- ])?neon|neon)\b',
                                            'Codex', section['description'])
    models = worker_models(steps)
    # Older workflows sent both kinds of implementation failure only to tests.
    for gate in ('verify', 'review'):
        for edge in steps[gate].get('transitions', []):
            if edge.get('label') in ('!(approved)', '!(passed)') and edge['toStepId'] == 'test':
                edge['toStepId'] = 'implement'
    assigned = set()
    for node in graph['nodes']:
        ident = node['id']
        path = target / node['nodeFile']
        if not path.resolve().is_relative_to(target.resolve()):
            raise ValueError('foreign node')
        spec = json.loads(path.read_text())
        if spec.get('nodeType') == 'command':
            if ident in models:
                raise ValueError('unexpected command worker')
            continue
        model = models[ident]
        assigned.add(ident)
        spec.update(executionBackend='codex-agent', model=model, effort='medium')
        for key in ('muse', 'antigravity', 'contributorMode'):
            spec.pop(key, None)
        prompt = target / spec['promptTemplateFile']
        if not prompt.resolve().is_relative_to(target.resolve()):
            raise ValueError('foreign prompt')
        legacy_reviewer = model if ident == 'optimize' else MODELS['review']
        text = re.sub(r'(?i)\b(?:gemini[- ](?:4[- ])?neon|neon)\b',
                      legacy_reviewer, prompt.read_text())
        text = re.sub(r'(?i)\b(?:muse[- ]ember(?:[- ]1\.1)?|sonnet)\b',
                      MODELS['implement'], text)
        text += ('\nUse only your assigned Codex model. Never launch other agents, commit, push, '
                 'or edit workflow routing. Keep existing verification and negative controls. '
                 'Preserve unrelated changes. Follow the step output schema exactly.\n')
        if ident == 'design':
            text += ('Continue from the current checkout. Inspect existing work and prior review findings. '
                     'Preserve a valid reviewed design and proofs when they still meet the requirements.\n')
        prompt.write_text(review_policy(ident, normalize_scratch(codex_file_access(spec, inline_bundle_readme(text, target)))))
        write(path, spec)
    if 'design-revision' not in steps:
        split_design(target, graph)
        assigned.add('design-revision')
    write(target / 'workflow.json', graph)
    if assigned != models.keys():
        raise ValueError('incomplete Codex assignment')
    return target


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('root', type=Path)
    args = parser.parse_args()
    print(prepare(args.source, args.root))
