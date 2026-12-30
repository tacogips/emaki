"""Build an isolated Riela definition with the current migration roles. Keep project command gates intact.

ROLES is the single source of truth for prepare, split_design, follow-up
generation, launch checks and recovery. Every agent runs at medium effort.
"""
import argparse
import hashlib
import inspect
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess

EFFORT = 'medium'
# Riela 0.3.15 provider argument variables, one per backend.
PROVIDERS = {'codex-agent': 'codexAdditionalArgs',
             'antigravity-agent': 'antigravityAdditionalArgs',
             'claude-code-agent': 'claudeAdditionalArgs'}
ASTRA = ('gpt-6.3-astra', 'codex-agent')
NEON = ('gemini-4-neon', 'antigravity-agent')
SONNET = ('claude-sonnet-5-6', 'claude-code-agent')
# Initial design: Astra once. Design revision with its proof authoring: Neon, an
# editing step that never approves. Independent reviews: separate Neon steps.
# Implementation, optimization, tests and fixes: Sonnet.
ROLES = {'design': ASTRA, 'design-review': NEON, 'review': NEON, 'design-revision': NEON,
         'implement': SONNET, 'test': SONNET, 'optimize': SONNET}
MODELS = {ident: role[0] for ident, role in ROLES.items() if ident != 'optimize'}
WRITE_ROLES = ('implement', 'test', 'optimize')
LEGACY_ARGS = ('museAdditionalArgs',)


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
PRIOR_SCRATCH = ("Place temporary checkouts, snapshots, experimental mutations and trial copies exclusively "
                 "under the private TMPDIR. Copy only needed sources; exclude .raven, _apalache-out, "
                 ".riela sessions and build products at every depth, including symlinks. "
                 "Keep durable proof and verification evidence, including failures, in the actual Raven output. "
                 "Leave cleanup to the runner. Do not delegate refused operations. ")
UNATTENDED = ("Run each check you may already perform as a direct foreground child of the existing background "
              "job. Wait for terminal exit, also after a tool yields, and keep the final status and a reference "
              "to the complete log, failures included. Never open Terminal or Ghostty, create or run shell "
              ".command files, use activation helpers, raise windows or take desktop focus. Use no fixed volume "
              "path: use the supplied private TMPDIR and find Raven output with raven home. If a native check "
              "needs activation, record the exact unrun check and reason as pending manual work, keep completed "
              "headless results separate and never infer a pass or waive a gate. ")
SCRATCH = PRIOR_SCRATCH + UNATTENDED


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
    text = re.sub(
        r'When using a clean Odin snapshot, copy the verified \.raven/media-reference directory into the snapshot first\.',
        'Read the verified media-reference directory under the output reported by raven home in the original checkout.',
        text, flags=re.I)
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
    previous = PRIOR_SCRATCH.replace('Leave cleanup to the runner.', 'Let the runner clean its private directory.')
    # Whole variants first so a shorter earlier wording never consumes part of the current block.
    variants = (SCRATCH, previous + UNATTENDED, PRIOR_SCRATCH, previous, LEGACY_SCRATCH)
    pattern = re.compile('|'.join(re.escape(x.rstrip()) for x in variants))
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
    """Return the model every required agent step must use."""
    models = dict(MODELS)
    if 'optimize' in steps:
        models['optimize'] = ROLES['optimize'][0]
    return models


def agent_fields(ident):
    model, backend = ROLES[ident]
    return dict(executionBackend=backend, model=model, effort=EFFORT)


def write(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n')


def provider_variables(variables):
    """Drop provider argument keys; a role change never inherits another provider's arguments."""
    if not isinstance(variables, dict):
        raise ValueError('expected a node variables object')
    return {k: v for k, v in variables.items()
            if k not in LEGACY_ARGS and k not in PROVIDERS.values()}


EDITOR_ONLY = ('This is an editing step. Never approve the design; the separate design-review step '
               'decides.')


def split_design(target, graph):
    """Astra has no incoming edge. Revisions repeat the original proof path.

    With a proof command the initial design reaches it through Neon
    design-revision, which authors the proof files.
    """
    steps = {s['id']: s for s in graph['steps']}
    if 'design-revision' in steps:
        # A bundle split on disk may still send its initial design straight to the proof.
        if 'prove' in steps and steps['design']['transitions'] == [dict(toStepId='prove')]:
            steps['design']['transitions'] = [dict(toStepId='design-revision')]
        return
    initial = next(n for n in graph['nodes'] if n['id'] == 'design')
    spec = json.loads((target / initial['nodeFile']).read_text())
    prompt = (target / spec['promptTemplateFile']).read_text()
    revision = 'design-revision'
    node_file = 'nodes/node-design-revision.json'
    prompt_file = 'prompts/design-revision.md'
    spec.update(id=revision, promptTemplateFile=prompt_file, agentSandbox='workspace-write',
                **agent_fields(revision))
    spec['variables'] = provider_variables(spec.get('variables', {}))
    write(target / node_file, spec)
    (target / prompt_file).write_text(normalize_scratch(
        'Revise the existing design using the latest proof or review findings. '
        'Preserve resolved decisions and address all outstanding findings. ' + EDITOR_ONLY + '\n' +
        re.sub(r'(?i)gpt-6\.3-astra|\bastra\b', MODELS[revision], prompt)))
    graph['nodes'].append(dict(id=revision, nodeFile=node_file))
    graph['steps'].append(dict(steps['design'], id=revision, nodeId=revision))
    for step in graph['steps']:
        for edge in step.get('transitions', []):
            if edge['toStepId'] == 'design':
                edge['toStepId'] = revision
    if 'prove' in steps:
        steps['design']['transitions'] = [dict(toStepId=revision)]


FILE_ONLY = 'Use file reading and editing tools only in this step. Do not invoke the shell or request command approval.'
# Text written by earlier all-Codex conversions. It conflicts with the current roles.
CODEX_FILE_BLOCK = re.compile(
    r'In this Codex step, perform file operations only\. Use the local shell for '
    r'file listing, searching and reading, and apply_patch or local file edits for '
    r'writing within the assigned scope\. This is how Codex performs the file-only '
    r'work described in the workflow README\. Leave all builds, tests and verification '
    r'to the independent command gate\. No network, git writes or permission changes\.')
LEGACY_MODEL_NAMES = ((re.compile(r'(?i)(?<![\w-])(?:gemini[- ](?:4[- ])?neon|neon|gpt-6\.2-sol|sol(?: 6\.2)?)(?![\w-])'), NEON[0]),
                      (re.compile(r'(?i)(?<![\w-])(?:muse[- ]ember(?:[- ]1\.1)?|sonnet|gpt-6\.1-terra|terra(?: 6\.1)?)(?![\w-])'), SONNET[0]))


def normalize_roles(text, legacy_names=True):
    """Remove provider directions from earlier assignments.

    Only conversion of historical bundles renames models: generated task text may
    legitimately discuss other models and must survive a recovery refresh.
    """
    text = CODEX_FILE_BLOCK.sub(FILE_ONLY, text)
    text = text.replace('Use only your assigned Codex model.', 'Use only your assigned model.')
    if not legacy_names:
        return text
    for pattern, name in LEGACY_MODEL_NAMES:
        text = pattern.sub(name, text)
    return re.sub(r'(?m)(^|\s)Ember:', r'\1' + SONNET[0] + ':', text)


# Operand-less flags and prefixes that change the model or widen provider trust.
RAW_MODEL = re.compile(r'^(?:-m|--model(?:=.*)?|--effort(?:=.*)?|--reasoning[\w-]*(?:=.*)?)$')
RAW_MODEL_CONFIG = re.compile(r'^(?:model|effort|reasoning|model_reasoning_effort)\b', re.I)
ESCALATION = re.compile(r'^(?:--dangerously[\w-]*|--yolo|-s|--sandbox(?:=.*)?|-a|--ask-for-approval(?:=.*)?|'
                        r'--approval[\w-]*(?:=.*)?|--permission-mode(?:=.*)?|--trust-all[\w-]*)$')


def check_arguments(ident, args, eligible):
    """Validate one node's provider arguments. Returns the validated --add-dir operands."""
    if not isinstance(args, list) or not all(isinstance(a, str) for a in args):
        raise ValueError(f'{ident}: provider arguments must be a list of strings')
    grants = []
    i = 0
    while i < len(args):
        arg = args[i]
        operand = None
        if arg == '--add-dir':
            i += 1
            if i >= len(args) or not args[i] or args[i].startswith('-'):
                raise ValueError(f'{ident}: malformed --add-dir')
            operand = args[i]
        elif arg.startswith('--add-dir='):
            operand = arg.partition('=')[2]
        elif RAW_MODEL.match(arg):
            raise ValueError(f'{ident}: raw model argument {arg}')
        elif arg in ('-c', '--config'):
            i += 1
            if i >= len(args) or RAW_MODEL_CONFIG.match(args[i]):
                raise ValueError(f'{ident}: raw model argument {arg}')
        elif arg.startswith('--config=') and RAW_MODEL_CONFIG.match(arg.partition('=')[2]):
            raise ValueError(f'{ident}: raw model argument {arg}')
        elif ESCALATION.match(arg):
            raise ValueError(f'{ident}: trust escalation {arg}')
        if operand is not None:
            path = Path(operand)
            if (not eligible or not operand or not path.is_absolute() or '..' in path.parts
                    or path != Path(*path.parts)):
                raise ValueError(f'{ident}: invalid --add-dir {operand}')
            grants.append(operand)
        i += 1
    return grants


def check_node(ident, spec, item=None):
    """Require the exact role tuple, medium effort and only the matching argument key."""
    if ident not in ROLES:
        raise ValueError(f'unexpected worker {ident}')
    model, backend = ROLES[ident]
    if spec.get('id') != ident or (item is not None and item.get('id') != ident):
        raise ValueError('unexpected worker')
    if spec.get('executionBackend') != backend or spec.get('model') != model:
        raise ValueError(f'{ident}: expected {model} on {backend}')
    if spec.get('effort') != EFFORT:
        raise ValueError('expected medium reasoning effort')
    if ident == 'design-revision' and spec.get('agentSandbox') != 'workspace-write':
        raise ValueError(f'{ident}: expected workspace-write')
    if any(key in spec for key in ('muse', 'antigravity', 'contributorMode', 'args', 'additionalArgs')):
        raise ValueError(f'{ident}: foreign provider settings')
    variables = spec.get('variables', {})
    if not isinstance(variables, dict):
        raise ValueError('expected a node variables object')
    key = PROVIDERS[backend]
    for name in variables:
        if name.endswith('AdditionalArgs') and name != key:
            raise ValueError(f'{ident}: foreign provider argument key {name}')
        if re.search(r'(?i)model|effort|reasoning', name):
            raise ValueError(f'{ident}: raw model variable {name}')
    eligible = ident in WRITE_ROLES and spec.get('agentSandbox') == 'workspace-write'
    # Repeated valid grants are deduplicated by verification_bundle when the job copy is staged.
    check_arguments(ident, variables.get(key, []), eligible)


def checked_input(bundle, relative):
    path = bundle / relative
    if bundle.is_symlink() or Path(relative).is_absolute() or '..' in Path(relative).parts:
        raise ValueError(f'unsafe bundle input: {path}')
    current = bundle
    for part in Path(relative).parts:
        current = current / part
        if current.is_symlink():
            raise ValueError(f'symlink bundle input: {current}')
    return path


def input_digest(root, skip=(), tracked=False):
    """Digest relative paths and contents of every tracked or untracked source input.

    Generated evidence is excluded: Raven output, Riela sessions and the given
    path prefixes (review output and evidence directories). With tracked, only
    files known to git are digested, which tolerates untracked check output.
    """
    root = Path(root)
    try:
        # Popen, not run: the embedded verifier replaces subprocess.run with a bounded wrapper.
        process = subprocess.Popen(['git', '-C', str(root), 'ls-files', '-z', '--cached']
                                   + ([] if tracked else ['--others', '--exclude-standard']), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            out, _ = process.communicate(timeout=300)
        except subprocess.TimeoutExpired:
            process.kill()
            process.communicate()
            raise
        if process.returncode:
            raise subprocess.SubprocessError('git ls-files failed')
        listing = out.split(b'\0')
    except subprocess.TimeoutExpired as error:
        raise RuntimeError('cannot enumerate verification inputs: ' + str(error))
    except (OSError, subprocess.SubprocessError):
        # Not a repository: digest every file below the root instead.
        listing = []
        for top, dirs, names in os.walk(root):
            dirs[:] = [d for d in dirs if d not in ('.git', '.raven')]
            listing.extend(os.fsencode(os.path.relpath(os.path.join(top, n), root)) for n in names)
    digest = hashlib.sha256()
    for raw in sorted(set(item for item in listing if item)):
        name = os.fsdecode(raw)
        if (name.split('/', 1)[0] == '.raven' or name.startswith('.riela/sessions/')
                or '__pycache__' in name.split('/') or any(name.startswith(p) for p in skip)):
            continue
        path = root / name
        digest.update(raw + b'\0')
        try:
            info = os.lstat(path)
            if stat.S_ISLNK(info.st_mode):
                digest.update(b'link ' + os.fsencode(os.readlink(path)))
            elif stat.S_ISREG(info.st_mode):
                with open(path, 'rb') as stream:
                    digest.update(b'file ' + hashlib.sha256(stream.read()).digest())
            else:
                digest.update(b'other')
        except FileNotFoundError:
            digest.update(b'missing')
        digest.update(b'\0')
    return digest.hexdigest()


def checkout_binding(root):
    return hashlib.sha256(os.fsencode(Path(root).resolve())).hexdigest()[:16]


def check_receipt(directory, workflow, root, skip=()):
    """Require the newest passing verification receipt to bind this workflow, checkout and exact inputs."""
    directory = Path(directory)
    results = [p for p in directory.glob('attempt.*/result.json') if p.is_file() and not p.is_symlink()]
    if not results:
        raise ValueError('missing verification receipt')
    newest = max(results, key=lambda p: p.stat().st_mtime_ns)
    receipt = json.loads(newest.read_text())
    if (not isinstance(receipt, dict) or receipt.get('passed') is not True or receipt.get('exitCode') != 0
            or receipt.get('workflow') != workflow or receipt.get('checkout') != checkout_binding(root)
            or receipt.get('attempt') != newest.parent.name or receipt.get('errors')
            or receipt.get('missing')):
        raise ValueError('verification receipt does not match this workflow and checkout')
    if receipt.get('inputs') != input_digest(root, skip):
        raise ValueError('verification inputs changed since the passing receipt')


def receipt_required(name):
    """Generated follow-ups and PDF Bridge approve only against a verified source receipt."""
    return name == 'pdf-bridge' or name.startswith('odin-followup-')


def receipt_skip(name):
    return ('odin/pdf_bridge/review.md',) if name == 'pdf-bridge' else ('docs/' + name + '/',)


ACCEPT_PROGRAM = ('import json, os, sys\n'
                  'from pathlib import Path\n'
                  'import hashlib, stat, subprocess\n'
                  + inspect.getsource(input_digest) + inspect.getsource(checkout_binding)
                  + inspect.getsource(check_receipt) +
                  'try:\n'
                  "    check_receipt(Path(os.environ['RIELA_VERIFICATION_DIR']), sys.argv[1], Path.cwd(),\n"
                  "                  ('docs/' + sys.argv[1] + '/',))\n"
                  'except (KeyError, OSError, ValueError, RuntimeError) as error:\n'
                  "    print(json.dumps({'accepted': False, 'error': str(error)}))\n"
                  '    sys.exit(1)\n'
                  "print('{\"accepted\":true}')\n")
REVIEWER_PROOFS = ('Never author or edit Lean, Quint or other proof files. Report proof defects as findings '
                   'for the design revision step.\n')
ASTRA_PROOFS = ('Write the design only. The design-revision step authors the proof files before the proof '
                'command runs.\n')
ACCEPTED = '{"accepted":true}'
COMMAND_STEPS = ('verify', 'accepted', 'prove', 'proof-gate', 'proof-recheck')
OPTIONAL_STEPS = ('prove', 'optimize', 'proof-gate', 'proof-recheck')
ALLOWED_STEPS = frozenset(MODELS) | {'verify', 'accepted'} | frozenset(OPTIONAL_STEPS)


def check_models(bundle):
    """Fail closed unless the declared graph, roles and command gates match the contract."""
    graph = json.loads(checked_input(bundle, 'workflow.json').read_text())
    if graph['workflowId'] != bundle.name or graph['entryStepId'] != 'design':
        raise ValueError('not a design-first workflow')
    node_ids = [item['id'] for item in graph['nodes']]
    step_list = graph['steps']
    if len(set(node_ids)) != len(node_ids) or len({s['id'] for s in step_list}) != len(step_list):
        raise ValueError('duplicate node or step id')
    steps = {step['id']: step for step in step_list}
    if set(node_ids) != steps.keys() or any(s['nodeId'] != s['id'] or s.get('role', 'worker') != 'worker'
                                           for s in step_list):
        raise ValueError('unexpected step binding or terminal route')
    required = {'design', 'design-review', 'implement', 'test', 'verify', 'review', 'accepted', 'design-revision'}
    if not required <= steps.keys() or not steps.keys() <= ALLOWED_STEPS:
        raise ValueError('unexpected step set')
    assigned = {}
    commands = {}
    for item in graph['nodes']:
        path = checked_input(bundle, item['nodeFile']).resolve(strict=True)
        if not path.is_relative_to(bundle.resolve()):
            raise ValueError('foreign node file')
        node = json.loads(path.read_text())
        if node.get('id') != item['id']:
            raise ValueError('unexpected worker')
        if node.get('nodeType') == 'command':
            command = node.get('command')
            if (item['id'] not in COMMAND_STEPS or not isinstance(command, dict)
                    or not isinstance(command.get('executable'), str)
                    or not isinstance(command.get('arguments'), list)
                    or not all(isinstance(a, str) for a in command['arguments'])):
                raise ValueError(f"unexpected command node {item['id']}")
            commands[item['id']] = command
            continue
        if item['id'] in COMMAND_STEPS:
            raise ValueError(f"command impersonation: {item['id']}")
        check_node(item['id'], node, item)
        assigned[item['id']] = node['model']
    if assigned != worker_models(steps):
        raise ValueError('unexpected model assignment')
    if not {'verify', 'accepted'} <= commands.keys() or commands.keys() != steps.keys() & set(COMMAND_STEPS):
        raise ValueError('unexpected command identity')
    accepted = commands['accepted']
    echo = (accepted['executable'], accepted['arguments']) in (
        ('/bin/echo', [ACCEPTED]), ('echo', [ACCEPTED]), ('/usr/bin/env', ['echo', ACCEPTED]))
    receipt = accepted['executable'] == '/usr/bin/env' and accepted['arguments'] in (
        ['python3', '-B', '-c', ACCEPT_PROGRAM, bundle.name],
        ['python3', '-B', f'.riela/workflows/{bundle.name}/verify.py', '--accept'])
    if not receipt and (receipt_required(bundle.name) or not echo):
        raise ValueError('unexpected accepted command')
    pair = {'proof-gate', 'proof-recheck'} & steps.keys()
    if pair and len(pair) != 2:
        raise ValueError('partial proof gate pair')
    gates = [('design-review', 'approved', 'proof-gate' if pair else 'implement', 'design-revision'),
             ('review', 'approved', 'accepted', 'implement'),
             ('verify', 'passed', 'review', 'implement')]
    if pair:
        gates.extend([('proof-gate', 'passed', 'implement', 'design-revision'),
                      ('proof-recheck', 'passed', 'verify', 'design-revision')])
    if 'prove' in steps:
        gates.append(('prove', 'passed', 'design-review', 'design-revision'))
    if 'optimize' in steps and steps['optimize']['transitions'] != [{'toStepId': 'test'}]:
        raise ValueError('unexpected optimize route')
    proved = 'prove' in steps
    for step, successor in [('design', 'design-revision' if proved else 'design-review'),
                            ('design-revision', 'prove' if proved else 'design-review'),
                            ('implement', 'optimize' if 'optimize' in steps else 'test'),
                            ('test', 'proof-recheck' if pair else 'verify')]:
        if steps[step].get('transitions') != [{'toStepId': successor}]:
            raise ValueError(f'unexpected {step} route')
    if steps['accepted'].get('transitions'):
        raise ValueError('unexpected step binding or terminal route')
    for name, label, accept, retry in gates:
        routes = steps[name].get('transitions', [])
        if [(t.get('label'), t['toStepId']) for t in routes] != [(label, accept), (f'!({label})', retry)]:
            raise ValueError(f'unexpected {name} gate')
    if any(t['toStepId'] == 'design' for s in step_list for t in s.get('transitions', [])):
        raise ValueError('unexpected route to initial design')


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
            section['description'] = normalize_roles(section['description'])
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
        if ident not in models:
            raise ValueError(f'unexpected worker {ident}')
        assigned.add(ident)
        spec.update(agent_fields(ident))
        if ident == 'design-revision':
            spec['agentSandbox'] = 'workspace-write'
        for key in ('muse', 'antigravity', 'contributorMode'):
            spec.pop(key, None)
        spec['variables'] = provider_variables(spec.get('variables', {}))
        prompt = target / spec['promptTemplateFile']
        if not prompt.resolve().is_relative_to(target.resolve()):
            raise ValueError('foreign prompt')
        text = prompt.read_text()
        text += ('\nUse only your assigned model. Never launch other agents, commit, push, '
                 'or edit workflow routing. Keep existing verification and negative controls. '
                 'Preserve unrelated changes. Follow the step output schema exactly.\n')
        if ident == 'design':
            text += ('Continue from the current checkout. Inspect existing work and prior review findings. '
                     'Preserve a valid reviewed design and proofs when they still meet the requirements.\n')
        text = normalize_roles(inline_bundle_readme(text, target))
        if ident in ('design-review', 'review'):
            text += REVIEWER_PROOFS
        prompt.write_text(review_policy(ident, normalize_scratch(text)))
        write(path, spec)
    split_design(target, graph)
    if 'design-revision' not in steps:
        assigned.add('design-revision')
    if 'prove' in steps:
        initial = json.loads((target / 'nodes/node-design.json').read_text())
        prompt = target / initial['promptTemplateFile']
        prompt.write_text(prompt.read_text() + ASTRA_PROOFS)
    write(target / 'workflow.json', graph)
    if assigned != models.keys():
        raise ValueError('incomplete role assignment')
    check_models(target)
    return target


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('root', type=Path)
    args = parser.parse_args()
    print(prepare(args.source, args.root))
