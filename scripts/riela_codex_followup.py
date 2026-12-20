"""Generate design, design review, implementation, test, verification and review for migration follow-ups."""
from pathlib import Path
import sys

from riela_codex import MODELS, SCRATCH, review_policy, split_design, write

TASKS = {
    'gauge-parity': (
        'Audit the whole macOS AI Usage Gauge migration against Rust commit f30689398f1c79a65fde283a91ebb981c1e15643. '
        'Independently trace every settings, tray, dashboard, drag, chart, filter, offline and restart path through '
        'the original UI handlers, design plans, model, data acquisition and persisted state. Record the inventory '
        'and uncovered controls in design.md. Check controls beyond the minimum inventory, including command paths, '
        'all aggregation cycles, login, folders, directories, visibility and providers. Also test Claude and Codex credit, including disabled credit, balance without percentage, preserving balance across quota refresh and independent expanded-menu vs status icon settings after restart. Fix actual omissions. '
        'Implement tests/native_parity/run.py invoked with a fresh Raven folder then case IDs. For EVERY case '
        'drive native window or menu events on a private fixture instance. Capture <case>.before.png and '
        '<case>.after.png from the actual UI (status icon crop for refreshPixels), and <case>.json containing '
        'case, backend="AppKit", passed boolean, actions array of strings, expected and observed values. '
        'Compute expected values independently of the production implementation. Test live 1x/2x updates, '
        'absence and recovery. Never edit real settings, login items or user data. Use isolated fixture adapters. '
        'Review original vs new captures, reject simulated screenshots, self-reported success, missing evidence, '
        'skips, identical icon pixels after changing quota and untested alternative UX. Use Raven Lean and Quint. '
        'The command gate also runs the complete test suite. Focus on the first uncovered action on each retry.'
    ),
    'rich-lasso': (
        'Implement Option-drag lasso selection for the actual editable macOS Rich editor. '
        'Inspect examples/rich_editor/main.odin, odin/rich_editor, odin/lasso/layout, '
        'odin/document_host/native/viewer_lasso.odin and the Rust kit lasso_surface.rs and '
        'lasso_overlay.rs reference. Use the existing lasso controller and Gekko. Preserve '
        'ordinary selection, IME and undo. Cancel on blur, escape or document replacement. '
        'Show clipped text and media hit previews and deliver exactly one result or cancellation. '
        'Exercise actual AppKit events through Gekko and 1x/2x readbacks, a Lean ownership '
        'property, directed and random Quint production replay and a negative control. '
        'Add mise run verify:rich-lasso. Limit edits to odin/rich_editor, examples/rich_editor, '
        'tests/rich_lasso, mise.toml and evidence. No changes to the read-only viewer.'
    ),
    'neko-input': (
        'Build a reusable allocation-free streaming terminal key decoder for Neko in Odin. '
        'Emit typed arrows, page navigation, home/end, escape, control keys and UTF-8 text. '
        'Handle fragmented CSI, bounded malformed input, escape timeouts and bracketed paste '
        'without treating pasted text as commands. Keep terminal IO, clocks and application '
        'actions outside the decoder. Use Lean bounds, directed and random Quint replay against '
        'the actual decoder, chunk-boundary tests and a mutation check. Limit edits to input/, '
        'tests/input/, mise.toml, README.md and workflow evidence. Add mise run verify:input '
        'and include it in mise run test without dropping existing checks.'
    ),
    'bukko-graph-camera': (
        'Port the floating camera controls of the interactive graph window, distinct from '
        'library_window. Read ODIN-PARITY.md, odin/canvas_window and canvas_view design, and '
        'the Rust reference de61b845 src/ui/canvas_zoom_pill.rs and knowledge_view.rs. Render '
        'minus, percentage, plus and fit controls in actual graph frames through the Gekko '
        'pipeline. Use responsive full/compact/hidden layout with nonoverlapping hit regions, '
        'and the existing camera math and revision tracking for both read-only and edit modes. '
        'Prevent click through, stale capture on blur or resize, accidental save, node drag or '
        'selection loss. Include a native smoke test with frame and event evidence, directed '
        'and random Quint replay through the production controller, Lean bounds and negative '
        'controls in a new mise run verify:graph-camera task. Preserve existing smoke checks. '
        'Limit edits to odin/canvas_window, odin/canvas_view, tests/graph_camera, mise.toml and '
        'evidence. Do not implement the minimap in this increment.'),

    'gekko-picking': (
        'Implement reusable allocation-free nearest point and stroke picking on an open polyline '
        'in paths for a diagram editor. Reuse paths.Point. Specify segment index, parameter, '
        'squared distance, tolerance in logical screen points and stable ties. Handle empty, '
        'degenerate, invalid and extreme coordinates without false hits. Keep app selection, '
        'document types and Metal private to their owners. Inspect existing helpers first. '
        'Expose a small documented Odin API and a runnable consumer test with transformed '
        'connectors at multiple zooms. Prove the projection clamp and tie rule with Raven Lean '
        'and compare the real Odin code to an independent oracle. Add mise run verify:picking '
        'running the proof and focused tests in debug and speed modes. No renderer changes.'),
    'nodetto-app': (
        'Migrate the first native macOS diagram editing journey to Odin dev-2026-12. Read '
        'docs/odin-migration.md, the relevant design-docs and impl-plans, packages/core, ir, '
        'ui-solid and desktop. Implement a runnable native window in odin/cmd/nodetto using '
        'vendor/gekko only for rendering and platform input. Show two nodes and their connector. '
        'Support pointer selection, node drag with live connector update, cancel on blur, '
        'undo/redo and cursor-anchored zoom. No webview or Metal imports. Separate pure editor '
        'state and Gekko event/paint adapter. Leave stroke picking to the concurrent Gekko task. '
        'Add mise run verify:diagram requiring Raven Lean invariants, directed and random Quint '
        'traces replayed against production Odin, negative controls, debug and speed tests and '
        'native smoke checking real input routing and rendered output. Do not replace legacy tests. '
        'Keep changes within odin, tests/odin, mise.toml and evidence. Report toolkit gaps.'),

    'bukko-book-chat': (
        'Wire Bukko ai_runtime.select_chat, ask_selected and reply_visible into the actual macOS '
        'library_app/cmd and its PDF reader for opt-in book text chat. The runtime and its '
        'view proof already exist. Design the new desktop integration. Compare the pinned '
        'Rust turn_state and chat UI. Keep the existing Codex page-image consent route, '
        'page notes, find and ordinary reader unchanged. Use the existing Miko runtime for '
        'text including stored OCR. Keep disabled by default and require explicit provisioned '
        'launch settings and isolated login home. Review the book, pages, text source, '
        'history scope, model/provider and question before each send. Never dispatch from '
        'open, indexing, switching, a background callback or stale approval. The presenter '
        'must allow independent chats for the same page, switching, follow-up with retained '
        'history and cancellation. Suppress stale previews and results across navigation, '
        'reentry and teardown. Handle Japanese input. Use Emaki and its Gekko facade for '
        'custom UI, with native macOS controls where suitable. No direct GPU or WebKit. '
        'Use the existing test fixture process only. Never access real accounts or user books. '
        'Add mise task test:book-chat exercising installed launcher and reader callbacks, '
        'native controls, a real fixture child and negative controls with exact turn counts, '
        'in both Odin build modes. Extend Lean and Quint and replay new decisions. '
        'Document the opt-in command and user-visible limitations. No dependency changes.'),

    'pdf-window': (
        'Connect the existing Emaki pdf_bridge to editable native rich_editor.run_window. '
        'Expose a public window entry point that accepts an element_host.Provider from Bukko. '
        'Keep the editor independent of PDF types, retain the plain editor and read-only paths, '
        'and use the same Gekko command, pass, painter, completion and teardown as ordinary frames. '
        'Avoid uploading or remounting unchanged PDFs on typing, scrolling or selection. '
        'Reject stale frames when PDF keys change and release providers exactly once after safe draining. '
        'Cover initialization failure, missing resources, replacement, GPU failure, shutdown, and '
        'real Metal offscreen rendering of a PDF alongside editable text using the production path. '
        'Use existing bridge fixtures and extend Lean and Quint for new lifetime decisions. '
        'Keep this work in the Emaki checkout, no dependency changes or external services. '
        'Keep a public consumer in tests/pdf_window_api that type-checks a call to '
        'pdf_bridge.run_window with the caller-owned provider. First run odin check '
        'tests/pdf_window_api -vet. If it fails, complete the production integration '
        'before running broad suites. A stub or a compile-only consumer cannot demonstrate '
        'the rendering path. Have test:pdf-window exercise real rendering and teardown. '
        'Check source and logs for actual results.'),

    'music-things': 'Audit and fix real-time transport, scheduler and ring boundary behavior after the pitch ports. Test zero-frame deferral and phase continuity with independent fixtures.',
    'hako': 'Audit and improve Japanese short-query recall and ranking for one and two characters. Cover reopen and concurrent consumers. Keep the pinned SQLite FTS5 dependency and avoid LGPL additions.',
    'miko': 'Audit Codex turn cancellation, usage and terminal event delivery. Test duplicates and late events using local fake providers, including cleanup and exactly-once delivery.',
    'odin-http-client': 'Audit and improve interrupted response cleanup, chunked body boundaries and bounded timeouts in the Odin client using loopback tests. Retain TLS validation and no curl runtime.',
    'odin-graphql': 'Check input and execution limits on variables, aliases and nested selections. Add bounded regression coverage and deterministic errors for the Noko server.',
    'soko': 'Verify and improve list pagination, object key encoding and local filesystem adapter parity against hermetic fixtures. No live storage requests.',
    'raven': 'Make original proof success mandatory before a mutation can count as detected. Require the intended theorem failure. Cover timeout and unrelated failure, and verify stage9 budget reporting.',
    'ign-template': 'Check generated odin-v1 projects for hashed checkout build isolation, Raven home use and package boundary instructions. Fix gaps and add a focused generated-project regression.',
    'mise-darwin': 'Check build storage configuration for Raven and Odin on a clean HOME. Keep standalone tests independent of other checkouts. Require tests/check_build_consumers.py with explicit Raven and ign-template checkout arguments to exercise the real loader and Odin wrapper offline. Cover paths with spaces, overrides, symlinks, compiler failure, cleanup and absence of accidental ~/builds. Test in a disposable directory without applying dotfiles.',
    'riela': 'Check the Codex model and reasoning effort forwarding regression test. Exercise Astra 6.3, Sol 6.2 and Terra via the stub executor. Keep gatewayAdapterPreservesCLIExecutionControls and run gatewayAdapterForwardsCodexModelAndEffort for all 15 model/effort pairs (low, medium, high, xhigh, absent) and gatewayAdapterSurfacesCodexFailureAfterForwarding for all three models. Preserve all other providers and never contact paid services from tests.',
}
CHECKS = {
    'gauge-parity': ['sh', '-ec', 'mise run --jobs 1 build:port-raven && exec python3 -B -c "$1"',
                     'native-parity', Path(__file__).with_name('gauge_parity.py').read_text()],
    'rich-lasso': ['sh', '-ec', 'mise run --jobs 1 verify:rich-lasso && mise run --jobs 1 test:rich-editor'],
    'neko-input': ['mise', 'run', '--jobs', '1', 'test'],
    'bukko-graph-camera': ['sh', '-ec', 'for task in verify:graph-camera test:canvas-window verify:canvas-drag smoke:canvas-window; do mise run --jobs 1 "$task"; done'],
    'gekko-picking': ['mise', 'run', '--jobs', '1', 'verify:picking'],
    'nodetto-app': ['mise', 'run', '--jobs', '1', 'verify:diagram'],
    'bukko-book-chat': ['mise', 'exec', '--', 'python', '-B', '-c', '''
import subprocess
for task in ('test:book-chat', 'verify:chat-view', 'test:reader-chat', 'test:ai-runtime'):
    subprocess.run(['mise', 'run', '--jobs', '1', task], check=True)
subprocess.run(['python', '-B', '.agents/skills/odin-package-design/scripts/deps.py',
                'odin/library_app/cmd', '--require', 'odin/ai_runtime',
                '--forbid-tests-under', 'odin'], check=True)
'''],
    'pdf-window': ['mise', 'exec', '--', 'python', '-B', '-c', """
import json
import subprocess
subprocess.run(['odin', 'check', 'tests/pdf_window_api', '-vet'], check=True)
for flags in (['--prove'], []):
    evidence = subprocess.check_output(
        ['python', '-B', '.riela/workflows/pdf-bridge/verify.py', *flags], text=True)
    print(evidence, flush=True)
    if json.loads(evidence).get('passed') is not True:
        raise SystemExit('PDF bridge evidence rejected')
for task in ('test:pdf-window', 'test:rich-editor'):
    subprocess.run(['mise', 'run', '--jobs', '1', task], check=True)
"""],

    'ign-template': ['ign', 'template', 'check', './odin-v1', '-v'],
    'mise-darwin': ['sh', '-ec',
                    'mise exec python@3.13 -- python -B -m unittest discover -s tests -p test_builds_storage.py\n'
                    'mise exec python@3.13 -- python -B tests/check_build_consumers.py '
                    '"${RIELA_RAVEN_CHECKOUT:-../raven}" "${RIELA_IGN_TEMPLATE_CHECKOUT:-../ign-template}"'],
    'riela': ['swift', 'test', '--no-parallel', '--filter',
              'gatewayAdapterPreservesCLIExecutionControls|gatewayAdapterForwardsCodexModelAndEffort|'
              'gatewayAdapterSurfacesCodexFailureAfterForwarding'],
}
def parity_program():
    # Embed the inventory in the independent verification node. An application
    # patch cannot remove obligations or replace the gate on the next retry.
    inventory = Path(__file__).with_name('migration_inventory.py').read_text()
    gate = Path(__file__).with_name('gauge_parity.py').read_text()
    return inventory.split("if __name__ ==", 1)[0] + gate.replace(
        "        from migration_inventory import cases_for, BASES", "")


for project in ('emaki', 'bukko', 'noko'):
    from migration_inventory import BASES
    key = project + '-parity'
    TASKS[key] = (
        f'Audit and fix the entire {project} Odin migration against Rust {BASES[project]}. '
        'Read the original handlers, designs and implementation plans. Map each original user action to '
        'the new code, alternative equivalent interaction, missing behavior and executable evidence. '
        'Read the complete reference inventory in tests/native_parity/inventory.txt or the latest verify log. '
        'The inventory is a minimum. Expand each module into its real user journeys. Prioritize missing '
        'functionality over compatibility, test live success, cancellation, error, restart, persistence and '
        'interactions across features. Use Raven Lean and Quint plus real application tests. '
        'Write tests/native_parity/run.py taking a fresh output directory and all required case IDs as argv. '
        'Return nonzero for any failure. Write <case>.json with case, backend, passed boolean, actions as '
        'a nonempty array of strings, independently derived expected and observed results. For IDs starting '
        'with Cli, Command, Tui, GraphQl, WebApi, Library or service the backend equals that prefix. '
        'Run the actual command, pseudo-terminal, public API or loopback server in isolation. Capture '
        '<case>.log and the test driver exitCode integer. Other IDs require backend AppKit and actual '
        '<case>.before.png and <case>.after.png from native actions in the host app or toolkit example. '
        'No production accounts, external requests or personal data. Preserve the gate and inventory. '
        'Review actual traces and native captures. Reject self-reporting, placeholders and skipped cases. '
        'Fix omissions in batches until the gate and full tests pass. No commits by workers.'
    )
    build = 'noko:raven' if project == 'noko' else 'build:port-raven'
    CHECKS[key] = ['sh', '-ec', f'mise run --jobs 1 {build} && exec python3 -B -c "$1" "$2"',
                   'native-parity', parity_program(), project]


ROUTES = {
    'design': ('design-review',),
    'design-review': ('implement', 'design', 'approved'),
    'implement': ('test',),
    'test': ('verify',),
    'verify': ('review', 'implement', 'passed'),
    'review': ('accepted', 'implement', 'approved'),
    'accepted': (),
}
PROMPTS = {
    'design': 'Inspect current code, tests, migration plans and prior findings. Write a concrete invariant, affected paths, minimal fix and acceptance tests to design.md in the evidence directory. Include executable Lean and Quint obligations where applicable. Do not edit production code.',
    'design-review': 'Review design.md against actual behavior, requirements and proof obligations. Write actionable findings or approval to design-review.md. Report blockers or explicitly approve under the shared review rule.',
    'implement': 'Edit the production or regression source files required by the approved design. Start with the first missing operation and complete the correction. On retry address review.md and the last failed command. Preserve unrelated work and existing coverage. Summarize actual edits and remaining gaps in implementation.md.',
    'test': 'Write executable regression tests in the checkout for the approved design, including failure paths. If implementation is incomplete, add the reproducer now. Run focused tests and record commands and results in tests.md. Keep verification independent.',
    'review': 'Read the full git diff including untracked files, design and test notes and verification output. Check coverage, real behavior, command exit and any applicable proofs. Report blockers or explicitly approve under the shared review rule. Write findings to review.md.',
}


def evidence_instruction(ident):
    if ident == 'design-review':
        return ('Assess the proposed design before implementation. Require concrete invariants, '
                'feasible executable checks and explicit failure handling. Missing future code, '
                'tests or test results are not design defects. The final review requires them. '
                'Design review does not receive the implementation worker’s Raven write grant. '
                'A validated external .raven target is writable by implementation and test '
                'workers and the verification command. Flag genuine path mismatches. ')
    if ident == 'review':
        return ('Use the verify step result and its log for the current attempt. '
                '$TMPDIR/verify.log is a read-only copy of the latest completed check. '
                'Keep manual experiments in separate files. ')
    if ident in ('implement', 'test'):
        return ('Verification runs after implementation and tests. No previous log is required. '
                'Missing logs or unavailable commands never block independent source edits. '
                'If a build target is missing, implement the target and its backing code. '
                'Run focused checks after source edits. A status report alone cannot fix a failure. '
                'Use separate scratch logs for focused checks and preserve the verifier output. ')
    return ''


PROFILES = {
    'emaki-parity': (['vendor/raven'], 'build:port-raven'),
    'bukko-parity': (['vendor/raven'], 'build:port-raven'),
    'noko-parity': (['vendor/raven'], 'noko:raven'),
    'gauge-parity': (['vendor/raven'], 'build:port-raven'),
    'rich-lasso': (['vendor/raven'], 'build:port-raven'),
    'pdf-window': (['vendor/raven'], 'build:port-raven'),
    'bukko-graph-camera': (['vendor/raven'], 'build:port-raven'),
    'bukko-book-chat': (['vendor/raven'], 'build:port-raven'),
    'gekko-picking': (['vendor/raven'], 'build:raven'),
    'neko-input': (['vendor/raven'], 'build:raven'),
    'nodetto-app': (['vendor/emaki', 'vendor/gekko', 'vendor/raven'], 'build:raven'),
    **{name: (['vendor/raven'], target) for name, target in {
        'music-things': 'build:port-raven', 'soko': 'build:port-raven',
        'odin-http-client': 'build:port-raven', 'hako': 'build:raven',
        'miko': 'build:raven', 'odin-graphql': 'build:raven',
    }.items()},
}

VERIFY = """import hashlib,json,os,stat,subprocess,sys,tempfile
from pathlib import Path
base=Path(sys.argv[1])
base.mkdir(parents=True,exist_ok=True)
scratch=Path(os.environ.get('TMPDIR',str(base)))
archive=Path(os.environ.get('RIELA_VERIFICATION_DIR',scratch/'verification'))
archive.mkdir(parents=True,exist_ok=True)
attempt=Path(tempfile.mkdtemp(prefix='attempt.',dir=archive))
log=attempt/'verify.log'
with log.open('w') as f:
    profile=json.loads(sys.argv[2])
    cmd=sys.argv[3:]
    if cmd[:2]==['swift','test']:
        cmd.extend(['--scratch-path',str(scratch/'swift-build')])
    try:
        managed=False
        print('Command:', json.dumps(cmd), file=f, flush=True)
        configured=False
        if profile:
            try:
                os.lstat('mise.toml')
            except FileNotFoundError:
                pass
            else:
                try:
                    configured=stat.S_ISREG(os.stat('mise.toml').st_mode)
                except FileNotFoundError:
                    raise RuntimeError('mise.toml is not a file')
                if not configured:
                    raise RuntimeError('mise.toml is not a file')
        if configured:
            print('Designated gitlink chain:', json.dumps(profile[0]), file=f, flush=True)
            checkout=Path('.')
            commit=None
            heads=[]
            for index,link in enumerate(profile[0]):
                if index==0:
                    entry=subprocess.run(['git','-C',str(checkout),'ls-files','--stage','-z','--',link],
                                         stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
                else:
                    entry=subprocess.run(['git','-C',str(checkout),'ls-tree','-z',commit,'--',link],
                                         stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
                if entry.returncode:
                    raise RuntimeError('gitlink selection failed: '+entry.stderr)
                records=entry.stdout.split('\\0')
                records=[record for record in records if record]
                metadata,separator,path=(records[0].partition('\\t') if len(records)==1 else ('','',''))
                fields=metadata.split()
                if path!=link or not separator or len(fields)!=3 or fields[0]!='160000' or (index==0 and fields[2]!='0'):
                    raise RuntimeError('missing designated gitlink: '+link)
                commit=fields[1] if index==0 else fields[2]
                checkout=checkout/link
                root=subprocess.run(['git','-C',str(checkout),'rev-parse','--show-toplevel'],
                                    stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
                if root.returncode or Path(root.stdout.strip()).resolve()!=checkout.resolve():
                    raise RuntimeError('designated checkout missing: '+str(checkout))
                head=subprocess.run(['git','-C',str(checkout),'rev-parse','HEAD'],
                                    stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
                heads.append((head.returncode,head.stdout.strip(),commit))
            marker=subprocess.run(['git','-C',str(checkout),'ls-tree',commit,'--','cli/run_dir.odin'],
                                  stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
            if marker.returncode:
                raise RuntimeError('marker inspection failed: '+marker.stderr)
            fields=marker.stdout.split()
            if fields and (len(fields)!=4 or fields[0] not in ('100644','100755') or fields[1]!='blob'):
                raise RuntimeError('invalid Raven marker')
            managed=bool(fields)
            if managed and any(status or head!=pin for status,head,pin in heads):
                raise RuntimeError('designated Raven checkout does not match pin')
            print('Designated Raven source:', checkout, 'managed:', managed, file=f, flush=True)
        launch=cmd
        code=0
        if managed:
            bootstrap=['mise','run','--jobs','1',profile[1]]
            print('Bootstrap:', json.dumps(bootstrap), file=f, flush=True)
            code=subprocess.run(bootstrap,stdout=f,stderr=subprocess.STDOUT).returncode
            launch=['mise','exec','--','.raven/raven','builds','run','--',*cmd]
        if code==0:
            print('Launch:', json.dumps(launch), file=f, flush=True)
            code=subprocess.run(launch,stdout=f,stderr=subprocess.STDOUT).returncode
    except (OSError, RuntimeError) as error:
        print(error,file=f)
        code=127
missing=[]
if code==0 and cmd[:2]==['swift','test'] and base.name=='odin-followup-riela':
    lines=log.read_text().splitlines()
    for name,cases in [('gatewayAdapterPreservesCLIExecutionControls',0),
                       ('gatewayAdapterForwardsCodexModelAndEffort',15),
                       ('gatewayAdapterSurfacesCodexFailureAfterForwarding',3)]:
        prefix='Test '+name+'('
        suffix=(' with '+str(cases)+' test cases' if cases else '')+' passed after '
        if not any(prefix in line and ')'+suffix in line for line in lines):
            missing.append(name)
    if missing:
        with log.open('a') as f:
            print('Missing successful Swift tests:', *missing, file=f)
digest=hashlib.sha256()
with log.open('rb') as source,tempfile.NamedTemporaryFile(dir=scratch,delete=False) as copy:
    for block in iter(lambda:source.read(1048576),b''):
        digest.update(block)
        copy.write(block)
result=json.dumps(dict(passed=code==0 and not missing,exitCode=code,log=str(log),
                       missing=missing,sha256=digest.hexdigest(),command=cmd))
(attempt/'result.json').write_text(result)
os.replace(copy.name,scratch/'verify.log')
print(result)
"""


def generate(repo, root):
    name = 'odin-followup-' + repo
    dest = root / name
    evidence = Path('docs') / name
    (dest / 'nodes').mkdir(parents=True)
    (dest / 'prompts').mkdir()
    nodes, steps = [], []
    for ident, route in ROUTES.items():
        path = 'nodes/node-' + ident + '.json'
        nodes.append(dict(id=ident, nodeFile=path))
        if ident in MODELS:
            file = 'prompts/' + ident + '.md'
            node = dict(id=ident, executionBackend='codex-agent', model=MODELS[ident], effort='medium',
                        agentSandbox='workspace-write', promptTemplateFile=file, variables={})
            instruction = 'Write review and planning notes only to the evidence directory. '
            if ident in ('design-review', 'review'):
                node['output'] = dict(description='Return approval and findings', jsonSchema={'type':'object'})
                result = 'Return only JSON {"when":{"approved":false},"payload":{"findings":"details"}} with true only on explicit approval.'
            else:
                result = 'Return only JSON {"payload":{"summary":"work and evidence"}}.'
            (dest / file).write_text(review_policy(ident, f'{TASKS[repo]}\nRead applicable AGENTS.md and use project skills. '
                f'{SCRATCH}No recursive agents, commits, pushes or changes to the workflow. Use local fixtures. '
                f'Create the evidence directory {evidence} under the checkout if absent. '
                f'{evidence_instruction(ident)}{instruction}{PROMPTS[ident]}\n{result}\n'))
        else:
            args = ['python3', '-B', '-c', VERIFY, str(evidence), __import__('json').dumps(PROFILES.get(repo)), *CHECKS.get(repo, ['mise', 'run', 'test'])]
            if ident == 'accepted':
                args = ['echo', '{"accepted":true}']
            node = dict(id=ident, nodeType='command', command=dict(executable='/usr/bin/env', arguments=args))
        write(dest / path, node)
        step = dict(id=ident, nodeId=ident, role='worker')
        if len(route) == 1:
            step['transitions'] = [dict(toStepId=route[0])]
        elif route:
            yes, no, label = route
            step['transitions'] = [dict(toStepId=yes, label=label), dict(toStepId=no, label=f'!({label})')]
        if ident == 'verify':
            step['timeoutMs'] = 43200000
        steps.append(step)
    graph = dict(workflowId=name, description=TASKS[repo],
          defaults=dict(maxLoopIterations=200, nodeTimeoutMs=3600000),
          loop=dict(convergence=dict(enabled=False)),
          entryStepId='design', nodes=nodes, steps=steps)
    split_design(dest, graph)
    write(dest / 'workflow.json', graph)
    return name


if __name__ == '__main__':
    generate(sys.argv[1], Path(sys.argv[2]).resolve())
