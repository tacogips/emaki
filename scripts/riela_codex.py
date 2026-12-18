"""Build an isolated Codex-only Riela definition. Keep project command gates intact."""
import argparse
import json
from pathlib import Path
import re
import shutil

MODELS = {'design': 'gpt-6.3-astra', 'design-review': 'gpt-6.2-sol',
          'implement': 'gpt-6.1-terra', 'test': 'gpt-6.1-terra', 'review': 'gpt-6.2-sol'}


def write(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n')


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
    write(target / 'workflow.json', graph)
    assigned = set()
    for node in graph['nodes']:
        ident = node['id']
        path = target / node['nodeFile']
        if not path.resolve().is_relative_to(target.resolve()):
            raise ValueError('foreign node')
        spec = json.loads(path.read_text())
        if spec.get('nodeType') == 'command':
            if ident in MODELS:
                raise ValueError('unexpected command worker')
            continue
        model = MODELS[ident]
        assigned.add(ident)
        spec.update(executionBackend='codex-agent', model=model, effort='medium')
        for key in ('muse', 'antigravity', 'contributorMode'):
            spec.pop(key, None)
        write(path, spec)
        prompt = target / spec['promptTemplateFile']
        if not prompt.resolve().is_relative_to(target.resolve()):
            raise ValueError('foreign prompt')
        text = re.sub(r'(?i)\b(?:gemini[- ](?:4[- ])?neon|neon|muse[- ]ember(?:[- ]1\.1)?|sonnet)\b', lambda m: MODELS['review'] if 'neon' in m[0].lower() else MODELS['implement'],
                      prompt.read_text())
        text += ('\nUse only your assigned Codex model. Never launch other agents, commit, push, '
                 'or edit workflow routing. Keep existing verification and negative controls. '
                 'Preserve unrelated changes. Follow the step output schema exactly.\n')
        if ident == 'design':
            text += ('Continue from the current checkout. Inspect existing work and prior review findings. '
                     'Preserve a valid reviewed design and proofs when they still meet the requirements.\n')
        prompt.write_text(text)
    if assigned != MODELS.keys():
        raise ValueError('incomplete Codex assignment')
    return target


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('root', type=Path)
    args = parser.parse_args()
    print(prepare(args.source, args.root))
