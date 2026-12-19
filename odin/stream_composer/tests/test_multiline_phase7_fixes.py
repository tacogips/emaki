"""Independent audit of the multiline-commit and phase-7 smoke fixes.

Implement claimed: (1) an idle Code ``insertText:`` commit carrying a hard
break now routes as one recorded ``replace_code_selection`` edit instead of
dying in the single-line IME session, while explicit ranges and active
composition keep the session refusal; (2) the native smoke phase-7 wheel
step now grows history past one viewport and drives ``dy=+3`` (toward older
rows in ``window.Scroll`` convention), with every silent phase-7 return
printing its step. These controls lock that source shape and the Odin
test's coverage, and reject reversion, without claiming a native-window
or Metal result (that remains for the verify host).
"""
import importlib.util
import inspect
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PKG = ROOT / 'odin/stream_composer'
spec = importlib.util.spec_from_file_location('multiline_checker', PKG / 'check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


def audit_delivery(text):
    """Return list of defects in the deliver_locked multiline divert."""
    bad = []
    guard = ('if op == .Insert && repl == ime.MISSING && !input_blocked(s) &&')
    if guard not in text:
        bad.append('missing multiline divert guard (Insert/MISSING/unblocked)')
    for snippet in ('(strings.contains(payload,"\\n") || strings.contains(payload,"\\r"))',
                    'r := replace_code_selection(s,payload)',
                    'b.input.text.last = .None',
                    'return {handled=true,changed=r.changed,redraw=r.redraw,err=r.err}'):
        if snippet not in text:
            bad.append('missing divert fragment: ' + snippet)
    # Divert must stay after the Rich early return and the text-input
    # allowance, and before the single-line session dispatch.
    rich = text.find('if s.options.mode == .Rich {', text.find('deliver_locked'))
    allows = text.find('engine_allows_text_input(&b.code) {return {handled=true}}')
    divert = text.find(guard)
    session = text.find('ms.native_insert(sync,payload,repl)')
    if not (0 < rich < allows < divert < session):
        bad.append('divert ordering wrong: rich=%d allows=%d divert=%d session=%d'
                   % (rich, allows, divert, session))
    if 'import "core:strings"' not in text:
        bad.append('missing core:strings import for hard-break scan')
    return bad


def audit_delivery_test(text):
    """Return list of defects in code_multiline_commit coverage."""
    bad = []
    start = text.find('code_multiline_commit_bypasses_single_line_session :: proc')
    if start < 0:
        return ['missing code_multiline_commit_bypasses_single_line_session proc']
    if '@(test)' not in text[max(0, start - 20):start]:
        bad.append('multiline commit proc is not a registered test')
    body = text[start:]
    for snippet in ('deliver(&c,.Insert,"a\\nb\\r\\nc",ime.MISSING,ime.MISSING)',
                    'r.handled && r.changed && r.err == .None',
                    'text_session(s,s.input).last,ime.Error.None',
                    'd.text,"a\\nb\\r\\nckeep"',
                    'key(&c,"z",{.Command}).changed,true',
                    'deliver(&c,.Insert,"x\\ny",{0,0},{0,0})',
                    'ime.Error.Hard_Break',
                    'deliver(&c,.Mark,',
                    'r.handled && r.err == .Invalid',
                    'd.marked && d.text == ',
                    'deliver(&c2,.Insert,',
                    'd.text,"'):
        if snippet not in body:
            bad.append('missing multiline-test fragment: ' + snippet)
    return bad


def audit_phase7(text):
    """Return list of defects in example/main.odin phase 7."""
    bad = []
    start = text.find('\tcase 7:')
    if start < 0:
        return ['missing phase 7 case']
    body = text[start:]
    nxt = body.find('\n\tcase ', 10)
    if nxt > 0:
        body = body[:nxt]
    long_reply = 'sc.append_stream(c,long_id,"r01\\nr02'
    for snippet in ('sc.start_stream(c)', long_reply,
                    'r29\\nr30")',
                    'win.send_synthetic_scroll(h.w,-3,0)',
                    'nat7.dy != -3',
                    'on_scroll(h.w,h,{x=60,y=m7.height*0.25,dy=3})',
                    'phase7 wheellock failed',
                    'scroll did not lock history',
                    'phase7 multiline insert failed'):
        if snippet not in body:
            bad.append('missing phase7 fragment: ' + snippet)
    order = [body.find(s) for s in (long_reply, 'send_synthetic_scroll(h.w,-3,0)',
                                    'on_scroll(h.w,h,{x=60,y=m7.height*0.25,dy=3})',
                                    'history_view(c)')]
    if any(i < 0 for i in order) or order != sorted(order):
        bad.append('phase7 ordering wrong (grow -> CG probe -> hook -> lock check): %r' % (order,))
    if 'dy=-3})' in body:
        bad.append('old dy=-3 hook drive retained (toward bottom, never locks)')
    if '{return false}' in body:
        bad.append('silent phase7 return retained (no step diagnostic)')
    for snippet in ('fmt.eprintln("pointer"', 'fmt.eprintln("scroll"'):
        if snippet not in text:
            bad.append('missing hook diagnostic: ' + snippet)
    # Resize await: setContentSize marks geometry stale and the new metrics
    # publish at the next frame cycle, so phase 7 must stay pending until
    # the resize hook reports the target instead of re-reading the cached
    # current_metrics in the same tick (observed 721 -> 721 on verify).
    for snippet in ('if h.await_resize {',
                    'resize_reached(h.seen_w,h.seen_h,h.resize_w,h.resize_h)',
                    'h.await_resize = true',
                    'h.resize_w,h.resize_h = m7.width-60,m7.height-40',
                    'win.resize_content_by(h.w,-60,-40)'):
        if snippet not in body:
            bad.append('missing resize-await fragment: ' + snippet)
    await_pos, resize_pos, arm_pos = (body.find('if h.await_resize {'),
                                      body.find('win.resize_content_by(h.w,-60,-40)'),
                                      body.find('h.await_resize = true'))
    if not (0 < await_pos < arm_pos < resize_pos):
        bad.append('resize await ordering wrong (guard -> arm -> request): %d %d %d'
                   % (await_pos, arm_pos, resize_pos))
    if 'm8.height == m7.height' in body or '"resize failed"' in body:
        bad.append('same-tick cached-metrics resize check retained')
    # Unreached await stays in phase 7; reaching clears the flag, then the
    # restore sequence is taken (phase 8 still needs a post-resize frame).
    for snippet in ('if !resize_reached(h.seen_w,h.seen_h,h.resize_w,h.resize_h) {return true}',
                    'h.await_resize = false',
                    'h.restore_sequence = h.sequence',
                    'h.seen_w,h.seen_h = m7.width,m7.height'):
        if snippet not in body:
            bad.append('missing resize-await state fragment: ' + snippet)
    clear_pos = body.find('h.await_resize = false')
    restore_pos = body.find('h.restore_sequence = h.sequence')
    seed_pos = body.find('h.seen_w,h.seen_h = m7.width,m7.height')
    if not (0 < await_pos < clear_pos < restore_pos < seed_pos < arm_pos < resize_pos):
        bad.append('resize await state ordering wrong '
                   '(guard -> clear -> restore -> seed -> arm -> request): %r'
                   % ((await_pos, clear_pos, restore_pos, seed_pos, arm_pos, resize_pos),))
    for snippet in ('await_resize: bool',
                    'resize_w,resize_h,seen_w,seen_h: f64',
                    'resize=on_resize', 'on_resize :: proc',
                    'resize_reached :: proc',
                    'abs(w-tw) <= 0.5 && abs(h-th) <= 0.5',
                    'h.seen_w,h.seen_h = m.width,m.height'):
        if snippet not in text:
            bad.append('missing resize hook fragment: ' + snippet)
    hook = text[text.find('on_resize :: proc'):]
    hook = hook[:hook.find('\n}') + 2] if '\n}' in hook else hook[:400]
    if 'win.request_display(w)' not in hook:
        bad.append('on_resize does not request a display for the next frame cycle')
    return bad


def audit_resize_test(text):
    """Return list of defects in resize_wait_requires_target_metrics."""
    bad = []
    start = text.find('resize_wait_requires_target_metrics :: proc')
    if start < 0:
        return ['missing resize_wait_requires_target_metrics proc']
    if '@(test)' not in text[max(0, start - 20):start]:
        bad.append('resize wait proc is not a registered test')
    body = text[start:]
    for snippet in ('resize_reached(460,681,460,681)',
                    'resize_reached(460.4,680.6,460,681)',
                    'resize_reached(459.6,681.4,460,681)',
                    '!resize_reached(520,721,460,681)',
                    '!resize_reached(460,721,460,681)',
                    '!resize_reached(520,681,460,681)',
                    '!resize_reached(0,0,460,681)',
                    '!resize_reached(460.6,681,460,681)',
                    '!h.await_resize',
                    'h.await_resize = true',
                    'h.seen_w,h.seen_h = 520,721',
                    'h.seen_w,h.seen_h = 460,681'):
        if snippet not in body:
            bad.append('missing resize-test fragment: ' + snippet)
    return bad


PROBE_STALL_LINE = ('fmt.eprintln("probe stall phase",h.phase,"shown",h.shown,'
                    '"presented",h.presented_sequence,"restore",h.restore_sequence,'
                    '"await_resize",h.await_resize,"seen",h.seen_w,h.seen_h,'
                    '"target",h.resize_w,h.resize_h,"sequence",h.sequence)')


def audit_restore_wait(text):
    """Return list of defects in the phase-8 restore-frame tick wait."""
    bad = []
    for snippet in ('awaiting_restore_frame :: proc',
                    'return h.phase == 8 && h.presented_sequence <= h.restore_sequence',
                    'probe_complete :: proc',
                    'return h.phase > 8',
                    'if awaiting_restore_frame(h) {win.request_display(h.w)}',
                    'if probe_complete(h) {win.request_close(h.w);return}',
                    'if h.phase > 8 {return true}',
                    'h.phase == 9 && h.sent == 1',
                    PROBE_STALL_LINE,
                    '\tcase 8:'):
        if snippet not in text:
            bad.append('missing restore-wait fragment: ' + snippet)
    # The phase-8 case itself must complete the probe (advance to phase 9
    # and request close); without it the >8 guard is terminal dead code.
    case8 = text.find('\tcase 8:')
    if case8 >= 0:
        body = text[case8:]
        body = body[:body.find('\n\t}', 10)] if '\n\t}' in body else body[:600]
        for snippet in ('h.phase += 1', 'win.request_close(h.w)'):
            if snippet not in body:
                bad.append('phase-8 case does not complete probe: ' + snippet)
    tick = text[text.find('tick :: proc'):]
    complete_pos = tick.find('if probe_complete(h) {win.request_close(h.w);return}')
    bound_pos = tick.find('if h.ticks > 300 || h.failed {')
    wait_pos = tick.find('if awaiting_restore_frame(h) {win.request_display(h.w)}')
    ready_pos = tick.find('if ready_to_advance(h) && !advance(h)')
    stall_pos = tick.find(PROBE_STALL_LINE)
    if not (0 < complete_pos < bound_pos):
        bad.append('completed-probe guard does not precede the tick bound')
    if not (0 < wait_pos < ready_pos):
        bad.append('restore-frame display request does not precede ready_to_advance')
    # Stall diagnostic must fire inside the tick-bound branch (after the
    # bound check, before close is requested there).
    close_pos = tick.find('win.request_close(h.w)', bound_pos) if bound_pos >= 0 else -1
    if not (0 < bound_pos < stall_pos < close_pos):
        bad.append('probe stall diagnostic not inside tick bound: bound=%d stall=%d close=%d'
                   % (bound_pos, stall_pos, close_pos))
    for line in ('if awaiting_restore_frame(h) {win.request_display(h.w)}',
                 'if probe_complete(h) {win.request_close(h.w);return}',
                 PROBE_STALL_LINE):
        if text.count(line) != 1:
            bad.append('tick restore-wait line is not unique: ' + line)
    return bad


def audit_restore_wait_test(text):
    """Return list of defects in restore_frame_wait_and_completed_probe."""
    bad = []
    start = text.find('restore_frame_wait_and_completed_probe :: proc')
    if start < 0:
        return ['missing restore_frame_wait_and_completed_probe proc']
    if '@(test)' not in text[max(0, start - 20):start]:
        bad.append('restore wait proc is not a registered test')
    end = text.find('@(test)', start + 10)
    body = text[start:end if end >= 0 else len(text)]
    for snippet in ('awaiting_restore_frame(&h)',
                    '!awaiting_restore_frame(&h)',
                    '!probe_complete(&h)',
                    'probe_complete(&h)',
                    'restore_sequence=11, presented_sequence=11',
                    'h.presented_sequence = 10',
                    'h.presented_sequence = 12',
                    'h.phase = 7',
                    'h.phase = 8',
                    'h.phase = 9'):
        if snippet not in body:
            bad.append('missing restore-wait-test fragment: ' + snippet)
    # The terminal-probe test must pin phase 9 (post-completion), not the
    # phase-8 case itself.
    term_start = text.find('completed_probe_is_terminal :: proc')
    if term_start < 0:
        bad.append('missing completed_probe_is_terminal proc')
    else:
        term = text[term_start:]
        term = term[:term.find('@(test)')] if '@(test)' in term else term[:600]
        for snippet in ('Host{phase = 9}', 'testing.expect_value(t, h.phase, 9)'):
            if snippet not in term:
                bad.append('missing terminal-test fragment: ' + snippet)
    return bad


def test_count(package):
    return sum(p.read_text().count('@(test)') for p in sorted(package.glob('*.odin')))


class MultilinePhase7FixTests(unittest.TestCase):
    def test_delivery_divert_repaired(self):
        self.assertEqual(audit_delivery((PKG / 'delivery.odin').read_text()), [])

    def test_delivery_test_covers_contract(self):
        self.assertEqual(
            audit_delivery_test((PKG / 'delivery_test.odin').read_text()), [])

    def test_phase7_repaired(self):
        self.assertEqual(audit_phase7((PKG / 'example/main.odin').read_text()), [])

    def test_resize_test_covers_contract(self):
        self.assertEqual(
            audit_resize_test((PKG / 'example/main_test.odin').read_text()), [])

    def test_delivery_reversions_rejected(self):
        text = (PKG / 'delivery.odin').read_text()
        # Guard widened to explicit replacement ranges.
        self.assertTrue(audit_delivery(text.replace(
            'repl == ime.MISSING', 'true')))
        # Guard dropped: composing commits would bypass the session.
        self.assertTrue(audit_delivery(text.replace(
            '&& !input_blocked(s)', '')))
        # CR-only payloads no longer diverted.
        self.assertTrue(audit_delivery(text.replace(
            ' || strings.contains(payload,"\\r")', '')))
        # Divert degraded to a no-op handled result.
        self.assertTrue(audit_delivery(text.replace(
            'r := replace_code_selection(s,payload)', 'r := r')))
        # Session-error bookkeeping removed.
        self.assertTrue(audit_delivery(text.replace(
            'b.input.text.last = .None', 'b.input.text.last = .Hard_Break')))

    def test_delivery_test_reversions_rejected(self):
        text = (PKG / 'delivery_test.odin').read_text()
        # Undo step dropped from the single-edit coverage.
        self.assertTrue(audit_delivery_test(text.replace(
            'key(&c,"z",{.Command}).changed,true', 'key(&c,"z",{.Command}).changed,false')))
        # Explicit-range refusal downgraded.
        self.assertTrue(audit_delivery_test(text.replace(
            'ime.Error.Hard_Break', 'ime.Error.None')))
        # Composing refusal lost.
        self.assertTrue(audit_delivery_test(text.replace(
            'd.marked && d.text == ', 'd.text == ')))
        # Test unregistered.
        start = text.find('code_multiline_commit_bypasses_single_line_session :: proc')
        head, sep, tail = text[:start].rpartition('@(test)\n')
        mutated = head + tail + text[start:]
        self.assertTrue(audit_delivery_test(mutated))

    def test_phase7_reversions_rejected(self):
        text = (PKG / 'example/main.odin').read_text()
        # Wheel direction reverted.
        self.assertTrue(audit_phase7(text.replace(
            'on_scroll(h.w,h,{x=60,y=m7.height*0.25,dy=3})',
            'on_scroll(h.w,h,{x=60,y=m7.height*0.25,dy=-3})')))
        # Long reply shortened: wheel step can never leave the bottom.
        self.assertTrue(audit_phase7(text.replace(
            'sc.append_stream(c,long_id,"r01', 'sc.append_stream(c,long_id,"only')))
        start = text.find('\tcase 7:')
        body_end = text.find('\n\tcase ', start + 10)
        shrunk = text[:start] + text[start:body_end].replace(
            'r29\\nr30', 'r02') + text[body_end:]
        self.assertTrue(audit_phase7(shrunk))
        # A silent return reintroduced.
        self.assertTrue(audit_phase7(text.replace(
            '{fmt.eprintln("phase7 wheellock failed");return false}', '{return false}')))
        # CG delivery probe dropped.
        self.assertTrue(audit_phase7(text.replace(
            'win.send_synthetic_scroll(h.w,-3,0)', 'win.send_synthetic_scroll(h.w,3,0)')))
        # Resize await disarmed: same-tick cached metrics read returns.
        self.assertTrue(audit_phase7(text.replace(
            'h.await_resize = true', 'h.await_resize = false')))
        # Await armed only after the resize request: a synchronous
        # publish inside setContentSize is overwritten by the stale seed.
        armed_before = ('h.resize_w,h.resize_h = m7.width-60,m7.height-40\n'
                        '\t\t\th.seen_w,h.seen_h = m7.width,m7.height\n'
                        '\t\t\th.await_resize = true\n'
                        '\t\t\tif !win.resize_content_by(h.w,-60,-40)')
        armed_after = ('if !win.resize_content_by(h.w,-60,-40)\n'
                       '\t\t\th.resize_w,h.resize_h = m7.width-60,m7.height-40\n'
                       '\t\t\th.seen_w,h.seen_h = m7.width,m7.height\n'
                       '\t\t\th.await_resize = true\n'
                       '\t\t\tif !win.resize_content_by(h.w,-60,-40)')
        self.assertIn(armed_before, text)
        self.assertTrue(audit_phase7(text.replace(armed_before, armed_after)))
        # Resize guard removed.
        self.assertTrue(audit_phase7(text.replace(
            'if h.await_resize {', 'if false {')))
        # Resize hook unregistered.
        self.assertTrue(audit_phase7(text.replace(
            'resize=on_resize', 'focus=on_focus')))
        # Stale-metrics expectation accepted as reached.
        self.assertTrue(audit_phase7(text.replace(
            'resize_reached(h.seen_w,h.seen_h,h.resize_w,h.resize_h)', 'true')))
        # Unreached await falls through and advances phase 7 early.
        self.assertTrue(audit_phase7(text.replace(
            'if !resize_reached(h.seen_w,h.seen_h,h.resize_w,h.resize_h) {return true}',
            'if !resize_reached(h.seen_w,h.seen_h,h.resize_w,h.resize_h) {}')))
        # Seeded baseline dropped: a zero seen size could read as reached.
        self.assertTrue(audit_phase7(text.replace(
            'h.seen_w,h.seen_h = m7.width,m7.height', 'h.seen_w,h.seen_h = 0,0')))
        # Snap tolerance widened past half a point.
        self.assertTrue(audit_phase7(text.replace(
            'abs(w-tw) <= 0.5 && abs(h-th) <= 0.5',
            'abs(w-tw) <= 5 && abs(h-th) <= 5')))
        # Resize hook no longer drives the next frame cycle.
        self.assertTrue(audit_phase7(text.replace(
            'h.seen_w,h.seen_h = m.width,m.height\n\twin.request_display(w)',
            'h.seen_w,h.seen_h = m.width,m.height')))

    def test_resize_test_reversions_rejected(self):
        text = (PKG / 'example/main_test.odin').read_text()
        # Stale pre-resize size accepted.
        self.assertTrue(audit_resize_test(text.replace(
            '!resize_reached(520,721,460,681)', 'resize_reached(520,721,460,681)')))
        # Tolerance widened past a half point.
        self.assertTrue(audit_resize_test(text.replace(
            '!resize_reached(460.6,681,460,681)', 'resize_reached(460.6,681,460,681)')))
        # Test unregistered.
        start = text.find('resize_wait_requires_target_metrics :: proc')
        head, sep, tail = text[:start].rpartition('@(test)\n')
        mutated = head + tail + text[start:]
        self.assertTrue(audit_resize_test(mutated))

    def test_restore_wait_repaired(self):
        self.assertEqual(audit_restore_wait((PKG / 'example/main.odin').read_text()), [])
        self.assertEqual(
            audit_restore_wait_test((PKG / 'example/main_test.odin').read_text()), [])

    def test_restore_wait_reversions_rejected(self):
        text = (PKG / 'example/main.odin').read_text()
        # Tick no longer re-requests a display for the restore frame.
        self.assertTrue(audit_restore_wait(text.replace(
            'if awaiting_restore_frame(h) {win.request_display(h.w)}', '')))
        # Completed probe again fails at the tick bound.
        self.assertTrue(audit_restore_wait(text.replace(
            'if probe_complete(h) {win.request_close(h.w);return}', '')))
        # Wait predicate accepts frames presented at the restore point.
        self.assertTrue(audit_restore_wait(text.replace(
            'h.presented_sequence <= h.restore_sequence',
            'h.presented_sequence < h.restore_sequence')))
        # Wait predicate loses its phase-8 gate.
        self.assertTrue(audit_restore_wait(text.replace(
            'return h.phase == 8 && h.presented_sequence <= h.restore_sequence',
            'return h.presented_sequence <= h.restore_sequence')))
        # Completed probe fires one phase early.
        self.assertTrue(audit_restore_wait(text.replace(
            'return h.phase > 8', 'return h.phase >= 8')))
        # Terminal guard again swallows the phase-8 case itself.
        self.assertTrue(audit_restore_wait(text.replace(
            'if h.phase > 8 {return true}', 'if h.phase >= 8 {return true}')))
        # Success again requires the pre-completion phase.
        self.assertTrue(audit_restore_wait(text.replace(
            'h.phase == 9 && h.sent == 1', 'h.phase == 8 && h.sent == 1')))
        # Probe-stall diagnostic removed: a future stall is silent again.
        self.assertTrue(audit_restore_wait(text.replace(PROBE_STALL_LINE, '')))
        # Stall diagnostic loses its await/seen/target fields.
        self.assertTrue(audit_restore_wait(text.replace(
            '"await_resize",h.await_resize,"seen",h.seen_w,h.seen_h,'
            '"target",h.resize_w,h.resize_h,', '')))
        # Phase-8 case renamed away: guard >8 leaves the case unreachable.
        self.assertTrue(audit_restore_wait(text.replace('\tcase 8:', '\tcase 80:')))
        # Phase-8 case no longer advances to completion.
        case8 = text[text.find('\tcase 8:'):]
        self.assertTrue(audit_restore_wait(
            text.replace('h.phase += 1\n\t\twin.request_close(h.w)',
                         'win.request_close(h.w)', 1)
            if 'h.phase += 1\n\t\twin.request_close(h.w)' in case8[:600]
            else text.replace('\tcase 8:', '\tcase 80:')))
        test_text = (PKG / 'example/main_test.odin').read_text()
        # Odin test accepts a frame presented at the restore point.
        self.assertTrue(audit_restore_wait_test(test_text.replace(
            'h.presented_sequence = 12', 'h.presented_sequence = 11')))
        # Odin test probes completion inside phase 8 itself.
        self.assertTrue(audit_restore_wait_test(test_text.replace(
            'h.phase = 9', 'h.phase = 8')))
        start = test_text.find('restore_frame_wait_and_completed_probe :: proc')
        head, sep, tail = test_text[:start].rpartition('@(test)\n')
        mutated = head + tail + test_text[start:]
        self.assertTrue(audit_restore_wait_test(mutated))

    def test_inventories_and_stages_unchanged(self):
        self.assertEqual(test_count(PKG), 68)
        self.assertEqual(test_count(PKG / 'decisions'), 3)
        self.assertEqual(test_count(PKG / 'rows'), 10)
        self.assertEqual(test_count(PKG / 'example'), 6)
        self.assertEqual(len(checker.STAGE_LOGS), 10)
        self.assertEqual(checker.STAGE_LOGS, ('lean', 'vectors', 'quint', 'replay',
                                              'debug', 'speed', 'deps', 'native',
                                              'mutations', 'editor'))
        build = inspect.getsource(checker.build_stage)
        for snippet in ("('composer', 'odin/stream_composer', 68)",
                        'summaries != [str(count)]',
                        "'Memory tracking is enabled' not in output",
                        'ODIN_TEST_FAIL_ON_BAD_MEMORY=true'):
            self.assertIn(snippet, build)
        self.assertIn("summaries == ['68']",
                      inspect.getsource(checker.native_test_stage))


if __name__ == '__main__':
    unittest.main()
