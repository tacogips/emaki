"""Build an isolated Codex-only Riela definition. Keep project command gates intact."""
import argparse
import json
from pathlib import Path
import re
import shutil

MODELS = {'design-revision': 'gpt-6.2-sol', 'design': 'gpt-6.3-astra', 'design-review': 'gpt-6.2-sol',
          'implement': 'gpt-6.1-terra', 'test': 'gpt-6.1-terra', 'review': 'gpt-6.2-sol'}


SCRATCH = ("Use the runner's private TMPDIR for disposable probes and unique filenames. "
           "Leave cleanup to the runner. Do not issue deletion commands or shell cleanup traps. "
           "Keep required evidence under Raven. Never delegate a refused operation. ")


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
    target = root / src.name
    graph = json.loads((src / 'workflow.json').read_text())
    if graph['workflowId'] != src.name or graph['entryStepId'] != 'design':
        raise ValueError('expected a design-first workflow')
    steps = {s['id']: s for s in graph['steps']}
    if not {'design', 'design-review', 'implement', 'verify', 'review', 'accepted'} <= steps.keys():
        raise ValueError('missing review or verification gates')
    if any(p.is_symlink() for p in src.rglob('*')):
        raise ValueError('unexpected symlink in workflow')
    shutil.copytree(src, target, ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))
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
        prompt.write_text(codex_file_access(spec, text) + "\n" + SCRATCH + "\n")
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
