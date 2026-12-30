"""Generate design, design review, implementation, test, verification and review for migration follow-ups."""
import inspect
from pathlib import Path
import sys

from riela_codex import (ACCEPT_PROGRAM, MODELS, REVIEWER_PROOFS, SCRATCH, agent_fields, check_models,
                         checkout_binding, input_digest, review_policy, split_design, write)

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
        'For mutations capture the same region at the same scale and dimensions with asymmetric content and events away from limits. '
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
        'controls in a new mise run verify:graph-camera task. Write frame.png, events.json (a nonempty event array), quint-directed.log, quint-random.log, lean.log and negative-controls.log to the empty RIELA_GRAPH_CAMERA_EVIDENCE_DIR. Review frame and event correspondence, replay, bounds and controls. Preserve existing smoke checks. '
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
def parity_gate():
    # The verifier runs this with python -c in another checkout.
    lookup = '''
def parity_output_dir():
    output = os.environ.get("RAVEN_OUTPUT_DIR")
    if output:
        return Path(output)
    cli = next((str(candidate) for candidate in (Path("bin/raven"), Path(".raven/raven"))
                if candidate.is_file() and os.access(candidate, os.X_OK)), "raven")
    result = subprocess.check_output([cli, "home"], text=True, timeout=1800)
    lines = result.splitlines()
    if len(lines) != 1:
        raise ValueError("invalid Raven home directory")
    return Path(lines[0])

'''
    gate = Path(__file__).with_name('gauge_parity.py').read_text()
    start = gate.index("if __name__ ==")
    return gate[:start] + lookup + gate[start:].replace("main()", "main(parity_output_dir)")


CHECKS = {
    'gauge-parity': ['sh', '-ec', 'mise run --jobs 1 build:port-raven && exec python3 -B -c "$1"',
                     'native-parity', parity_gate()],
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
    gate = parity_gate()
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
        'For mutations capture the same region at the same scale and dimensions with asymmetric content and events away from limits. '
        'No production accounts, external requests or personal data. Preserve the gate and inventory. '
        'Review actual traces and native captures. Reject self-reporting, placeholders and skipped cases. '
        'Fix omissions in batches until the gate and full tests pass. No commits by workers.'
    )
    build = 'noko:raven' if project == 'noko' else 'build:port-raven'
    CHECKS[key] = ['sh', '-ec', f'mise run --jobs 1 {build} && exec python3 -B -c "$1" "$2"',
                   'native-parity', parity_program(), project]


SCOPED_REVIEWS = frozenset(('emaki-parity', 'bukko-parity', 'noko-parity', 'gauge-parity',
    'rich-lasso', 'pdf-window', 'bukko-graph-camera', 'bukko-book-chat',
    'gekko-picking', 'neko-input', 'nodetto-app', 'ign-template', 'mise-darwin'))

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

RAVEN_BINARY = Path(__file__).resolve().parents[1] / "bin/raven"

VERIFY = """import contextlib,errno,fcntl,hashlib,json,os,secrets,shutil,stat,subprocess,sys,tempfile,time,threading
from pathlib import Path
RECEIPT_SOURCE
deadline=time.monotonic()+12*60*60-120
_original_run=subprocess.run
def bounded_run(args, **kwargs):
    remaining=deadline-time.monotonic()
    if remaining<=0:
        raise subprocess.TimeoutExpired(args, 0)
    # A pipe keeps communicate waiting until inherited output descriptors close,
    # even when the immediate wrapper exits before its descendants.
    sink=kwargs.get('stdout')
    capture=sink is not None and sink not in (subprocess.PIPE, subprocess.DEVNULL)
    if capture:
        kwargs['stdout']=subprocess.PIPE
    process=subprocess.Popen(args, start_new_session=True, **kwargs)
    reader=None
    capture_errors=[]
    def leader_exited():
        if hasattr(os, 'waitid'):
            return os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None
        listing=_original_run(['/bin/ps', '-o', 'state=', '-p', str(process.pid)],
                              capture_output=True, text=True, timeout=5)
        state=listing.stdout.strip()
        if listing.returncode or not state:
            raise RuntimeError('cannot inspect verification process')
        return state.startswith('Z')
    def signal_group(sig):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            pass
        except PermissionError:
            if sys.platform != 'darwin' or not leader_exited():
                raise
            try:
                listing=_original_run(['/bin/ps', '-axo', 'pgid=,pid=,state='],
                                      capture_output=True, text=True, check=True, timeout=5)
                for line in listing.stdout.splitlines():
                    fields=line.split()
                    if len(fields)!=3:
                        raise ValueError('invalid ps output')
                    pgid,pid=int(fields[0]),int(fields[1])
                    if pgid==process.pid and (pid!=process.pid or not fields[2].startswith('Z')):
                        raise ValueError('process group still has members')
            except (OSError, ValueError, subprocess.SubprocessError):
                raise PermissionError('cannot establish that process group is gone')
    if capture:
        def drain():
            try:
                while True:
                    chunk=process.stdout.read(65536)
                    if not chunk:
                        break
                    sink.write(chunk.decode(errors='replace') if isinstance(chunk, bytes) else chunk)
                    sink.flush()
            except (OSError, ValueError) as error:
                capture_errors.append(error)
        reader=threading.Thread(target=drain, daemon=True)
        reader.start()
    try:
        if capture:
            while not leader_exited():
                if capture_errors:
                    break
                if time.monotonic() >= deadline:
                    raise subprocess.TimeoutExpired(args, remaining)
                time.sleep(min(0.1, max(0, deadline-time.monotonic())))
        else:
            stdout,stderr=process.communicate(timeout=remaining)
    except subprocess.TimeoutExpired:
        signal_group(15)
        if reader:
            reader.join(5)
        else:
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        signal_group(9)
        process.wait()
        if reader:
            reader.join(5)
            if reader.is_alive():
                raise RuntimeError('verification output remains open after timeout')
        raise
    # A successful leader may leave children holding the evidence log open.
    signal_group(9)
    if capture:
        process.wait()
    if reader:
        reader.join(5)
        if reader.is_alive():
            raise RuntimeError('verification output remains open')
        if capture_errors:
            raise RuntimeError('verification output capture failed: '+str(capture_errors[0]))
    if capture:
        stdout=None
    return subprocess.CompletedProcess(args, process.returncode, stdout, None if capture else stderr)
subprocess.run=bounded_run
base=Path(sys.argv[1])
def private_dir(path, private=True):
    if not path.is_absolute() or path != Path(os.path.abspath(str(path))):
        raise ValueError('path must be absolute and normalized')
    current=Path(path.anchor)
    for part in path.parts[1:]:
        current=current/part
        info=os.lstat(current)
        if stat.S_ISLNK(info.st_mode):
            raise ValueError('linked path component')
    info=os.stat(path)
    if not stat.S_ISDIR(info.st_mode) or info.st_uid!=os.getuid() or info.st_mode & (0o077 if private else 0o022):
        raise ValueError('directory has unsafe ownership or permissions')
    return path
def inspect_raven(checkout):
    raven=checkout/'.raven'
    info=os.lstat(raven)
    if not stat.S_ISLNK(info.st_mode):
        return private_dir(raven, private=False)
    link=Path(os.readlink(raven))
    current=Path(link.anchor) if link.is_absolute() else raven.parent
    for part in link.parts[1:] if link.is_absolute() else link.parts:
        if part == '..':
            current=current.parent
        elif part != '.':
            current=current/part
            if stat.S_ISLNK(os.lstat(current).st_mode):
                raise ValueError('linked Raven target component')
    target=private_dir(current, private=False)
    if target == checkout or checkout in target.parents or target in checkout.parents:
        raise ValueError('Raven target overlaps checkout')
    if raven.resolve(strict=True) != target:
        raise ValueError('Raven link resolves elsewhere')
    return target
def configured_raven(checkout, env=None, *, cwd=None):
    result=subprocess.run([RAVEN_EXECUTABLE, 'builds', 'path', '--project', str(checkout)],
                          env=env, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if result.returncode:
        raise ValueError('configured Raven lookup failed: '+result.stderr.strip())
    lines=result.stdout.splitlines()
    if len(lines)!=1 or not Path(lines[0]).is_absolute():
        raise ValueError('invalid configured Raven destination')
    return Path(lines[0])
def raven_dir(checkout, scratch):
    raven=checkout/'.raven'
    env=os.environ.copy()
    env.update({name:str(scratch) for name in ('TMPDIR','TMP','TEMP')})
    if not os.path.lexists(raven):
        target=private_dir(configured_raven(checkout, env, cwd=str(scratch)), private=False)
        if target == checkout or checkout in target.parents or target in checkout.parents:
            raise ValueError('Raven target overlaps checkout')
        return target
    info=os.lstat(raven)
    admitted=inspect_raven(checkout)
    admitted_info=os.stat(admitted)
    if not stat.S_ISLNK(info.st_mode):
        return admitted
    target=private_dir(configured_raven(checkout, env, cwd=str(scratch)), private=False)
    if target != admitted or inspect_raven(checkout) != admitted:
        raise ValueError('configured Raven destination differs from admitted target')
    if target == checkout or checkout in target.parents or target in checkout.parents:
        raise ValueError('Raven target overlaps checkout')
    link=Path(os.readlink(raven))
    after=os.lstat(raven)
    if (info.st_dev, info.st_ino) != (after.st_dev, after.st_ino) or not stat.S_ISLNK(after.st_mode):
        raise ValueError('Raven link changed during lookup')
    if not link.is_absolute():
        link=raven.parent/link
    if link.resolve(strict=True) != target:
        raise ValueError('Raven link does not match configured target')
    target_info=os.stat(target)
    resolved_info=os.stat(raven)
    if ((target_info.st_dev, target_info.st_ino) != (resolved_info.st_dev, resolved_info.st_ino) or
        (target_info.st_dev, target_info.st_ino) != (admitted_info.st_dev, admitted_info.st_ino)):
        raise ValueError('Raven destination changed during lookup')
    return target
def system_temp_roots():
    # Never derive these from TMPDIR: the runner overrides it with private scratch.
    names=['/tmp','/var/tmp','/usr/tmp','/dev/shm','/private/tmp','/private/var/tmp']
    for key in ('CS_DARWIN_USER_TEMP_DIR','CS_DARWIN_USER_CACHE_DIR'):
        try:
            names.append(os.confstr(key))
        except (AttributeError,ValueError,OSError):
            pass
    roots=set()
    for name in names:
        if name:
            roots.add(Path(name).resolve())
    return roots
def reject_system_temp(path, checkout):
    resolved=Path(os.path.abspath(str(path))).resolve()
    if resolved == checkout or checkout in resolved.parents:
        return
    parts=resolved.parts
    if len(parts) >= 7 and parts[1:4] == ('private','var','folders') and parts[6] in ('T','C'):
        raise ValueError('system temporary storage is not allowed')
    for root in system_temp_roots():
        if resolved == root or root in resolved.parents:
            raise ValueError('system temporary storage is not allowed')
try:
    scratch_value=os.environ.get('TMPDIR','')
    checkout=Path.cwd().resolve()
    build_root=Path(os.environ.get('ODIN_BUILD_ROOT') or Path.home()/'.builds'/'odin').expanduser().resolve()
    if build_root == Path.home().resolve() or build_root == checkout or checkout in build_root.parents:
        raise ValueError('unsafe Odin build root')
    reject_system_temp(build_root, checkout)
    if os.environ.get('RIELA_VERIFICATION_DIR'):
        reject_system_temp(os.environ['RIELA_VERIFICATION_DIR'], checkout)
    if scratch_value and os.path.isabs(scratch_value):
        # Before any directory is created, even under a valid build root. The leaf is
        # not resolved here (no lstat before the Raven absence snapshot); it is checked
        # again after the snapshot below.
        reject_system_temp(Path(scratch_value).parent, checkout)
    if os.path.lexists(checkout/'.raven'):
        try:
            reject_system_temp(checkout/'.raven', checkout)
        except OSError:
            pass
    build_name=checkout.name+'-'+hashlib.sha256(os.fsencode(checkout)).hexdigest()[:12]
    odin_parent=build_root/build_name
    archive_value=os.environ.get('RIELA_VERIFICATION_DIR','')
    # Reject protected destinations before creating even the build parent.
    protected=[]
    if archive_value:
        archive_path=Path(archive_value).resolve()
        protected.extend((archive_path, archive_path.parent, archive_path.parent.parent))
    raven_path=checkout/'.raven'
    direct_raven=None
    mise_file=checkout/'mise.toml'
    raven_managed=(checkout/'bin/raven').is_file() or (
        mise_file.is_file() and any(
            line.strip() in ('[tasks."builds:prepare"]', "[tasks.'builds:prepare']")
            for line in mise_file.read_text().splitlines()))
    if not os.path.lexists(raven_path) and raven_managed:
        configured=configured_raven(checkout)
        if configured.is_dir():
            direct_raven=private_dir(configured, private=False)
            protected.append(direct_raven)
    if os.path.lexists(raven_path):
        try:
            protected.append(raven_path.resolve())
        except (OSError, RuntimeError):
            if not archive_value or (scratch_value and Path(scratch_value).parent != odin_parent):
                raise ValueError('invalid Raven destination')
    for destination in protected:
        if (build_root == destination or destination in build_root.parents or
            odin_parent == destination or destination in odin_parent.parents):
            raise ValueError('Odin build root overlaps protected storage')
    existing=build_root
    missing=[]
    while not existing.exists():
        missing.append(existing)
        existing=existing.parent
    private_dir(existing, private=False)
    for component in reversed(missing):
        component.mkdir(mode=0o700, exist_ok=True)
        private_dir(component)
    private_dir(build_root, private=False)
    if os.path.lexists(odin_parent):
        private_dir(odin_parent, private=False)
    else:
        odin_parent.mkdir(mode=0o700)
        private_dir(odin_parent, private=False)
    needs_raven=not archive_value or (scratch_value and Path(scratch_value).parent != odin_parent)
    raven_identity=os.lstat(raven_path) if needs_raven and os.path.lexists(raven_path) else None
    admitted=inspect_raven(checkout) if raven_identity is not None else direct_raven
    admitted_identity=os.stat(admitted) if admitted is not None else None
    if admitted is not None:
        reject_system_temp(admitted, checkout)
    if scratch_value:
        scratch=Path(scratch_value)
        if (not scratch.is_absolute() or scratch != Path(os.path.abspath(str(scratch))) or
            scratch.parent not in (odin_parent, admitted) or not scratch.name.startswith('run.')):
            if scratch.is_absolute():
                # Report system temporary storage precisely; only reached on rejection.
                reject_system_temp(scratch, checkout)
            raise ValueError('TMPDIR must be a runner run directory')
        if (scratch == checkout or checkout in scratch.parents or scratch in checkout.parents) and scratch.parent != admitted:
            raise ValueError('TMPDIR overlaps checkout')
        # Checked after the Raven absence snapshot so late links are still detected.
        reject_system_temp(scratch.parent, checkout)
        private_dir(scratch.parent, private=False)
        if os.path.lexists(scratch):
            reject_system_temp(scratch, checkout)
            private_dir(scratch)
    probe_run=None
    if admitted is not None:
        if direct_raven is not None and os.path.lexists(raven_path):
            raise ValueError('Raven link appeared during direct output admission')
        probe_run=Path(tempfile.mkdtemp(prefix='run.', dir=odin_parent))
        probe_identity=os.lstat(probe_run)
        raven=raven_dir(checkout, probe_run)
        current_link=os.lstat(raven_path) if os.path.lexists(raven_path) else None
        current_target=os.stat(raven)
        def identity(info):
            return (info.st_dev, info.st_ino) if info is not None else None
        if (identity(raven_identity) != identity(current_link) or
            (admitted_identity.st_dev, admitted_identity.st_ino) != (current_target.st_dev, current_target.st_ino) or
            raven != admitted):
            raise ValueError('Raven destination changed since scratch admission')
    else:
        raven=None
    owned_fallback=not scratch_value
    if owned_fallback:
        scratch=Path(tempfile.mkdtemp(prefix='run.', dir=odin_parent))
        scratch_identity=os.lstat(scratch)
    archive_value=os.environ.get('RIELA_VERIFICATION_DIR','')
    if not archive_value:
        if raven is None:
            raise ValueError('Raven destination was not admitted')
        archive=raven/'verification'
    else:
        archive=Path(archive_value)
        if archive.name!='verification':
            raise ValueError('archive must be a verification leaf')
        job=archive.parent
        workflow=base.name
        job_root=job.parent if job.name.startswith('retry.') else job
        if job_root.name != workflow or (job != job_root and (job.parent != job_root or len(job.name) <= len('retry.'))):
            raise ValueError('archive is outside runner workflow layout')
        private_dir(job_root, private=False)
        private_dir(job, private=False)
        record=job/'run.jsonl'
        record_info=os.lstat(record)
        if not stat.S_ISREG(record_info.st_mode) or record_info.st_uid!=os.getuid() or record_info.st_nlink!=1:
            raise ValueError('invalid runner record')
        with record.open('rb') as stream:
            lines=stream.read().splitlines(keepends=True)
        import re
        events=[json.loads(line) for line in lines if line.endswith(b'\\n')]
        start=events[0] if events else {}
        sid=start.get('sessionId')
        workflow=base.name
        if start.get('type')!='session_started' or start.get('workflowId')!=workflow or not isinstance(sid,str) or not re.fullmatch(re.escape(workflow)+r'-session-[0-9]+',sid):
            raise ValueError('invalid runner identity')
        for event in events[1:]:
            kind=event.get('type')
            if kind=='session_started':
                raise ValueError('contradictory runner start')
            if kind=='run_context' and (event.get('sessionId')!=sid or event.get('workflowName')!=workflow or Path(event.get('sessionStore','')).resolve()!=(checkout/'.riela/sessions').resolve()):
                raise ValueError('runner context mismatch')
            if kind=='step_started' and event.get('sessionId',sid)!=sid:
                raise ValueError('runner step identity mismatch')
        relevant=[event for event in events if event.get('type') in ('step_started','session_completed','session_failed','session_cancelled')]
        if relevant and (relevant[-1].get('type')!='step_started' or relevant[-1].get('stepId')!='verify'):
            raise ValueError('runner is not executing verify')
        latest=subprocess.run(['riela','session','latest','--workflow',workflow,'--scope','project','--output','json'],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        if latest.returncode:
            raise ValueError('runner session unavailable')
        current=json.loads(latest.stdout)
        if current.get('sessionId')!=sid or current.get('workflowName')!=workflow or current.get('currentStepId')!='verify' or current.get('status')!='running' or Path(current.get('sessionStore','')).resolve()!=(checkout/'.riela/sessions').resolve():
            raise ValueError('runner session mismatch')
    if checkout in archive.parents and archive.parent != checkout/'.raven':
        raise ValueError('archive overlaps checkout')
    if archive == scratch or scratch in archive.parents or archive in scratch.parents:
        raise ValueError('archive overlaps scratch')
    try:
        scratch.mkdir(mode=0o700)
    except FileExistsError:
        pass
    private_dir(scratch)
    scratch_identity=os.lstat(scratch)
    scratch_fd=os.open(scratch,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    scratch_open=os.fstat(scratch_fd)
    if (scratch_open.st_dev,scratch_open.st_ino)!=(scratch_identity.st_dev,scratch_identity.st_ino):
        raise ValueError('scratch changed during admission')
    if not archive.exists():
        private_dir(archive.parent, private=False)
        archive.mkdir(mode=0o700)
    private_dir(archive, private=False)
    archive_fd=os.open(archive,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    archive_open=os.fstat(archive_fd)
    archive_identity=os.lstat(archive)
    if (archive_open.st_dev,archive_open.st_ino)!=(archive_identity.st_dev,archive_identity.st_ino):
        raise ValueError('archive changed during admission')
    if archive == scratch or scratch in archive.parents or archive in scratch.parents:
        raise ValueError('archive overlaps scratch')
    attempt=Path(tempfile.mkdtemp(prefix='attempt.',dir=archive))
    attempt_identity=os.lstat(attempt)
    attempt_fd=os.open(attempt,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW)
    attempt_open=os.fstat(attempt_fd)
    if (attempt_open.st_dev,attempt_open.st_ino)!=(attempt_identity.st_dev,attempt_identity.st_ino):
        raise ValueError('attempt changed during admission')
    log_fd=os.open('verify.log',os.O_CREAT|os.O_EXCL|os.O_RDWR|os.O_NOFOLLOW,0o600,dir_fd=attempt_fd)
    log_identity=os.fstat(log_fd)
    if not stat.S_ISREG(log_identity.st_mode):
        raise ValueError('transcript is not a regular file')
    work=Path(tempfile.mkdtemp(prefix='verify.',dir=scratch))
    work_identity=os.lstat(work)
    for name in ('TMPDIR','TMP','TEMP'):
        os.environ[name]=str(work)
    state=work/'mise-state'
    state.mkdir(mode=0o700)
    state_identity=os.lstat(state)
    os.environ['MISE_STATE_DIR']=str(state)
except (OSError,ValueError,RuntimeError) as exc:
    print(json.dumps({'passed':False,'exitCode':127,'error':'scratch/archive admission: '+str(exc)}))
    sys.exit(0)
log=attempt/'verify.log'
errors=[]
@contextlib.contextmanager
def transcript():
    stream=os.fdopen(os.dup(log_fd),'w',buffering=1)
    try:
        yield stream
    finally:
        try:
            stream.close()
        except OSError as error:
            errors.append('transcript close failed: '+str(error))
@contextlib.contextmanager
def transcript_reader():
    with os.fdopen(os.dup(log_fd),'rb') as stream:
        stream.seek(0)
        yield stream
@contextlib.contextmanager
def transcript_append():
    with os.fdopen(os.dup(log_fd),'a') as stream:
        stream.seek(0,os.SEEK_END)
        yield stream
swift_identity=None
receipt_inputs=None
receipt_checkout=checkout_binding(Path.cwd())
with transcript() as f:
    profile=json.loads(sys.argv[2])
    cmd=sys.argv[3:]
    if cmd[:2]==['swift','test']:
        (work/'swift-build').mkdir(mode=0o700)
        swift_identity=os.lstat(work/'swift-build')
        cmd.extend(['--scratch-path',str(work/'swift-build')])
    try:
        # Bind the receipt to the exact source before any check runs.
        try:
            receipt_skip=(base.resolve().relative_to(Path.cwd().resolve()).as_posix()+'/',)
        except ValueError:
            receipt_skip=()
        receipt_inputs=input_digest(Path('.'), receipt_skip)
        receipt_tracked=input_digest(Path('.'), receipt_skip, True)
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
            inner=cmd
            preamble='mise run --jobs 1 '+profile[1]+' && exec python3 -B -c "$1"'
            if cmd[:3]==['sh','-ec',preamble] or cmd[:3]==['sh','-ec',preamble+' "$2"']:
                inner=['sh','-ec',cmd[2].split(' && ',1)[1],*cmd[3:]]
            cli=next((str(candidate) for candidate in (Path('bin/raven'), Path('.raven/raven'))
                      if candidate.is_file() and os.access(candidate, os.X_OK)), RAVEN_EXECUTABLE)
            if cli == 'bin/raven':
                cli=str(Path(cli).resolve())
            launch=['mise','exec','--',cli,'builds','run','--',*inner]
        if code==0 and base.name=='odin-followup-bukko-graph-camera':
            camera=attempt/'graph-camera'
            camera.mkdir()
            camera_identity=os.stat(camera).st_dev,os.stat(camera).st_ino
            prefix=['mise','exec','--',cli,'builds','run','--'] if managed else []
            env=os.environ.copy()
            env['RIELA_GRAPH_CAMERA_EVIDENCE_DIR']=str(camera.resolve())
            task=prefix+['mise','run','--jobs','1','verify:graph-camera']
            print('Launch:',json.dumps(task),file=f,flush=True)
            code=subprocess.run(task,env=env,stdout=f,stderr=subprocess.STDOUT).returncode
            if code==0:
                try:
                    camera_stat=os.lstat(camera)
                    if not stat.S_ISDIR(camera_stat.st_mode) or (camera_stat.st_dev,camera_stat.st_ino)!=camera_identity:
                        raise RuntimeError('evidence directory replaced')
                    if (camera/'frame.png').is_symlink():
                        raise RuntimeError('linked frame')
                    for name in ('frame.png','events.json','quint-directed.log','quint-random.log','lean.log','negative-controls.log'):
                        path=camera/name
                        if not stat.S_ISREG(os.lstat(path).st_mode) or not path.stat().st_size:
                            raise RuntimeError('invalid evidence: '+name)
                        print('Evidence:',path.relative_to(attempt),file=f,flush=True)
                    events=json.loads((camera/'events.json').read_text())
                    if not isinstance(events,list) or not events:
                        raise RuntimeError('events.json must contain a nonempty array')
                    with (camera/'frame.png').open('rb') as frame:
                        if frame.read(8) != bytes.fromhex('89504e470d0a1a0a'):
                            raise RuntimeError('frame.png is not PNG')
                    image=subprocess.run(['sips','-s','format','bmp',str(camera/'frame.png'),'--out',str(attempt/'decoded.bmp')],stdout=f,stderr=subprocess.STDOUT)
                    if image.returncode:
                        raise RuntimeError('frame.png cannot be decoded')
                except (OSError, ValueError, RuntimeError) as error:
                    print('Graph-camera evidence rejected:',error,file=f,flush=True)
                    code=1
            if code==0:
                for name in ('test:canvas-window','verify:canvas-drag','smoke:canvas-window'):
                    task=prefix+['mise','run','--jobs','1',name]
                    print('Launch:',json.dumps(task),file=f,flush=True)
                    code=subprocess.run(task,stdout=f,stderr=subprocess.STDOUT).returncode
                    if code:
                        break
        elif code==0:
            print('Launch:', json.dumps(launch), file=f, flush=True)
            code=subprocess.run(launch,stdout=f,stderr=subprocess.STDOUT).returncode
        if code==0 and input_digest(Path('.'), receipt_skip, True)!=receipt_tracked:
            raise RuntimeError('verification inputs changed during the checks')
    except subprocess.TimeoutExpired as error:
        errors.append('Deadline exceeded: '+str(error))
        code=124
    except (OSError, RuntimeError) as error:
        errors.append(str(error))
        code=127
    if errors:
        try:
            print(*errors, sep='\\n', file=f, flush=True)
        except OSError:
            pass
if errors and code==0:
    code=127
missing=[]
if code==0 and cmd[:2]==['swift','test'] and base.name=='odin-followup-riela':
    for name,cases in [('gatewayAdapterPreservesCLIExecutionControls',0),
                       ('gatewayAdapterForwardsCodexModelAndEffort',15),
                       ('gatewayAdapterSurfacesCodexFailureAfterForwarding',3)]:
        prefix=('Test '+name+'(').encode()
        suffix=(')'+(' with '+str(cases)+' test cases' if cases else '')+' passed after ').encode()
        found=False
        active=False
        tail=b''
        with transcript_reader() as source:
            for chunk in iter(lambda: source.read(65536),b''):
                for part in chunk.splitlines(keepends=True):
                    text=tail+part
                    if not active and prefix in text:
                        active=True
                        text=text.split(prefix,1)[1]
                    if active and suffix in text:
                        found=True
                        break
                    if part.endswith((b'\\n',b'\\r')):
                        active=False
                        tail=b''
                    else:
                        tail=text[-max(len(prefix),len(suffix)):]
                if found:
                    break
        if not found:
            missing.append(name)
    if missing:
        try:
            with transcript_append() as f:
                print('Missing successful Swift tests:', *missing, file=f)
        except OSError as error:
            errors.append('Swift diagnostic write failed: '+str(error))
latest=scratch/'verify.log'
lock=None
lock_error=None
try:
    if owned_fallback:
        raise StopIteration
    fd=os.open('.verify.lock',os.O_CREAT|os.O_WRONLY|os.O_NOFOLLOW|os.O_NONBLOCK,0o600,dir_fd=scratch_fd)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise RuntimeError('verification publication lock must be a regular file')
    lock=os.fdopen(fd,'a')
    lock_deadline=time.monotonic()+30
    while True:
        try:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            break
        except BlockingIOError:
            if time.monotonic()>=lock_deadline:
                raise RuntimeError('verification publication lock timed out')
            time.sleep(0.05)
except StopIteration:
    pass
except (OSError,RuntimeError) as error:
    lock_error=error
staged=[]
def stage_file(directory_fd, source):
    while True:
        name='.verify-'+secrets.token_hex(16)
        try:
            fd=os.open(name,os.O_CREAT|os.O_EXCL|os.O_WRONLY|os.O_NOFOLLOW,0o600,dir_fd=directory_fd)
            break
        except FileExistsError:
            continue
    staged.append((directory_fd,name))
    with os.fdopen(fd,'wb') as f:
        shutil.copyfileobj(source,f,1024*1024)
        f.flush()
        os.fsync(f.fileno())
    return name
def stage(directory_fd, data):
    import io
    return stage_file(directory_fd,io.BytesIO(data))
def make_result(passed):
    digest=hashlib.sha256()
    with transcript_reader() as f:
        for chunk in iter(lambda: f.read(1024*1024), b''):
            digest.update(chunk)
    digest=digest.hexdigest()
    return json.dumps(dict(passed=passed,exitCode=code,log=str(log),
                           missing=missing,sha256=digest,command=cmd,errors=errors,
                           workflow=base.name,checkout=receipt_checkout,
                           attempt=log.parent.name,inputs=receipt_inputs))
def commit_result(result):
    os.replace(stage(attempt_fd,result.encode()),'result.json',src_dir_fd=attempt_fd,dst_dir_fd=attempt_fd)
def check_publication_identity():
    # Check the exposed names as well as the objects held open at admission.
    for path, fd, admitted, kind in ((scratch, scratch_fd, scratch_open, stat.S_ISDIR),
                                      (attempt, attempt_fd, attempt_open, stat.S_ISDIR)):
        current=os.lstat(path)
        opened=os.fstat(fd)
        if (not kind(current.st_mode) or
            (current.st_dev,current.st_ino)!=(admitted.st_dev,admitted.st_ino) or
            (opened.st_dev,opened.st_ino)!=(admitted.st_dev,admitted.st_ino)):
            raise RuntimeError('publication directory changed: '+str(path))
        # Reject symlinks in every exposed ancestor, including replaced parents.
        private_dir(path, private=False)
    current=os.stat('verify.log',dir_fd=attempt_fd,follow_symlinks=False)
    opened=os.fstat(log_fd)
    if (not stat.S_ISREG(current.st_mode) or
        (current.st_dev,current.st_ino)!=(log_identity.st_dev,log_identity.st_ino) or
        (opened.st_dev,opened.st_ino)!=(log_identity.st_dev,log_identity.st_ino)):
        raise RuntimeError('publication transcript changed')
replaced=False
published_identity=None
prior=None
try:
    check_publication_identity()
    if lock_error is not None:
        raise RuntimeError(str(lock_error))
    if owned_fallback:
        result=make_result(code==0 and not missing)
        check_publication_identity()
        commit_result(result)
        check_publication_identity()
    else:
        try:
            prior_fd=os.open('verify.log',os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=scratch_fd)
        except FileNotFoundError:
            pass
        else:
            with os.fdopen(prior_fd,'rb') as source:
                if not stat.S_ISREG(os.fstat(source.fileno()).st_mode):
                    raise RuntimeError('latest verification log is not a regular file')
                prior=stage_file(scratch_fd,source)
        result=make_result(code==0 and not missing)
        with transcript_reader() as source:
            latest_stage=stage_file(scratch_fd,source)
        result_stage=stage(attempt_fd,result.encode())
        check_publication_identity()
        published_identity=os.stat(latest_stage,dir_fd=scratch_fd,follow_symlinks=False)
        os.replace(latest_stage,'verify.log',src_dir_fd=scratch_fd,dst_dir_fd=scratch_fd)
        replaced=True
        check_publication_identity()
        os.replace(result_stage,'result.json',src_dir_fd=attempt_fd,dst_dir_fd=attempt_fd)
        check_publication_identity()
except Exception as error:
    rollback_error=None
    if replaced:
        try:
            current=os.stat('verify.log',dir_fd=scratch_fd,follow_symlinks=False)
            if (current.st_dev,current.st_ino)!=(published_identity.st_dev,published_identity.st_ino):
                raise RuntimeError('latest log changed before rollback')
            if prior is None:
                os.unlink('verify.log',dir_fd=scratch_fd)
            else:
                os.replace(prior,'verify.log',src_dir_fd=scratch_fd,dst_dir_fd=scratch_fd)
        except (OSError,RuntimeError) as rollback:
            rollback_error=rollback
    errors.append('Publication failed: '+str(error))
    if rollback_error:
        errors.append('Rollback failed: '+str(rollback_error))
    try:
        with transcript_append() as f:
            print(*errors[-(2 if rollback_error else 1):], sep='\\n', file=f)
    except OSError:
        pass
    try:
        private_dir(archive, private=False)
        current=os.lstat(archive)
        if (current.st_dev,current.st_ino)!=(archive_open.st_dev,archive_open.st_ino):
            raise RuntimeError('archive changed during publication')
        name='attempt.'+secrets.token_hex(16)
        os.mkdir(name,0o700,dir_fd=archive_fd)
        recovery_fd=os.open(name,os.O_RDONLY|os.O_DIRECTORY|os.O_NOFOLLOW,dir_fd=archive_fd)
        with transcript_reader() as source:
            copied=stage_file(recovery_fd,source)
        os.replace(copied,'verify.log',src_dir_fd=recovery_fd,dst_dir_fd=recovery_fd)
        log=archive/name/'verify.log'
        result=make_result(False)
        os.replace(stage(recovery_fd,result.encode()),'result.json',src_dir_fd=recovery_fd,dst_dir_fd=recovery_fd)
        current=os.lstat(archive/name)
        opened=os.fstat(recovery_fd)
        if (current.st_dev,current.st_ino)!=(opened.st_dev,opened.st_ino) or not stat.S_ISDIR(current.st_mode):
            raise RuntimeError('recovery attempt changed')
    except (OSError,RuntimeError) as persistence:
        print('Evidence persistence failed: '+str(persistence),file=sys.stderr)
        raise
    if rollback_error:
        print('Rollback failed: '+str(rollback_error),file=sys.stderr)
finally:
    for directory_fd,name in staged:
        try:
            os.unlink(name,dir_fd=directory_fd)
        except FileNotFoundError:
            pass
    if lock is not None:
        lock.close()
# Only known disposable trees are removed, and only while their root identities match.
def cleanup_owned(path, identity, recursive=False):
    current=os.lstat(path)
    if (current.st_dev,current.st_ino)!=(identity.st_dev,identity.st_ino) or not stat.S_ISDIR(current.st_mode):
        raise RuntimeError('owned directory replaced: '+str(path))
    if recursive:
        if not shutil.rmtree.avoids_symlink_attacks:
            raise RuntimeError('safe recursive cleanup unavailable')
        shutil.rmtree(path)
    else:
        os.rmdir(path)
if json.loads(result)['passed']:
    try:
        check_publication_identity()
    except (OSError,ValueError,RuntimeError) as error:
        errors.append('Publication failed: '+str(error))
        with transcript_append() as f:
            print(errors[-1], file=f)
        result=make_result(False)
        commit_result(result)
if json.loads(result)['passed']:
    disposable=[(state,state_identity,True)]
    if probe_run is not None:
        disposable.append((probe_run,probe_identity,True))
    if swift_identity is not None:
        disposable.append((work/'swift-build',swift_identity,True))
    for path,identity,recursive in disposable:
        try:
            cleanup_owned(path,identity,recursive)
        except (OSError,RuntimeError) as error:
            print('Cleanup failed: '+str(error),file=sys.stderr)
    for path,identity in ((work,work_identity), *(([(scratch,scratch_identity)] if owned_fallback else []))):
        try:
            cleanup_owned(path,identity)
        except OSError as error:
            if error.errno not in (errno.ENOTEMPTY, errno.EEXIST):
                print('Cleanup failed: '+str(error),file=sys.stderr)
        except RuntimeError as error:
            print('Cleanup failed: '+str(error),file=sys.stderr)
os.close(log_fd)
os.close(attempt_fd)
os.close(scratch_fd)
os.close(archive_fd)
print(result)
"""
VERIFY = VERIFY.replace("RAVEN_EXECUTABLE", repr(str(RAVEN_BINARY)))
VERIFY = VERIFY.replace("RECEIPT_SOURCE", ''.join(inspect.getsource(f) for f in (input_digest, checkout_binding)))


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
            node = dict(id=ident, **agent_fields(ident),
                        agentSandbox='workspace-write', promptTemplateFile=file, variables={})
            instruction = 'Write review and planning notes only to the evidence directory. '
            if ident in ('design-review', 'review'):
                schema = {'type': 'object', 'properties': {'findings': {'type': 'string'}},
                          'required': ['findings']}
                node['output'] = dict(description='Return approval and findings', jsonSchema=schema)
                result = 'Return only JSON {"when":{"approved":false},"payload":{"findings":"details"}} with true only on explicit approval.'
            else:
                result = 'Return only JSON {"payload":{"summary":"work and evidence"}}.'
            (dest / file).write_text(review_policy(ident, f'{TASKS[repo]}\nRead applicable AGENTS.md and use project skills. '
                f'{SCRATCH}No recursive agents, commits, pushes or changes to the workflow. Use local fixtures. '
                f'Create the evidence directory {evidence} under the checkout if absent. '
                f'{evidence_instruction(ident)}{instruction}{PROMPTS[ident]}\n'
                f'{REVIEWER_PROOFS if ident in ("design-review", "review") else ""}{result}\n'))
        else:
            args = ['python3', '-B', '-c', VERIFY, str(evidence), __import__('json').dumps(PROFILES.get(repo)), *CHECKS.get(repo, ['mise', 'run', 'test'])]
            if ident == 'accepted':
                args = ['python3', '-B', '-c', ACCEPT_PROGRAM, name]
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
    check_models(dest)
    return name


if __name__ == '__main__':
    generate(sys.argv[1], Path(sys.argv[2]).resolve())
