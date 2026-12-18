"""Independent audit of the two GPU fixture fixes (custom + surface).

The implement step claimed both failures were test-only setup bugs:
unfocused inserts dropped in the custom test, and short glyph strings
ending before the x>=50 pixel oracle in the surface test. These controls
lock the repaired ordering/assertions and reject reversion to the old
patterns, without weakening any checker inventory or diagnostic gate.
Metal pixel results themselves remain for the verify host.
"""
import importlib.util
import inspect
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
PKG = ROOT / 'odin/stream_composer'
spec = importlib.util.spec_from_file_location('gpu_fix_checker', PKG / 'check.py')
checker = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checker)


def audit_custom(text):
    """Return list of defects in encode_frame_drives_media_and_custom_providers."""
    bad = []
    start = text.find('encode_frame_drives_media_and_custom_providers :: proc')
    if start < 0:
        return ['missing custom test proc']
    body = text[start:]
    order = [body.find('configure(&c,box,box,m,true)'),
             body.find('insert_text(&c,"hi there this is a long line of text ")'),
             body.find('rich.Image{src="x"}'),
             body.find('render_custom_once(t,&f,&c,m,size,1)'),
             body.find('p.media_calls >= 1'),
             body.find('rich.Custom{"probe","p"}'),
             body.find('render_custom_once(t,&f,&c,m,size,2)'),
             body.find('p.route_calls >= 1 && p.custom_calls >= 1')]
    if any(i < 0 for i in order) or order != sorted(order):
        bad.append('configure/insert/encode ordering wrong: %r' % (order,))
    for snippet in ('insert_text(&c,"hi there this is a long line of text ").changed',
                    'media=rich.Image{src="x"}}).changed',
                    'media=rich.Custom{"probe","p"}}).changed'):
        if snippet not in body:
            bad.append('missing .changed assert: ' + snippet)
    if 'render_custom_once :: proc' not in text:
        bad.append('missing render_custom_once helper')
    for snippet in ('encode_frame(c,frame)', 'gt.stage_bgra(&cmd,size)',
                    'gt.take_bgra(&cmd)', 'for x in 12..<size.x', 'lower > 8'):
        if snippet not in body and snippet not in text:
            bad.append('missing helper/oracle fragment: ' + snippet)
    if 'insert_text(&c,"hi ").err' in body:
        bad.append('old unfocused short insert retained')
    if body.count('render_custom_once(t,&f,&c,m,size,') != 2:
        bad.append('expected exactly two encodes (Image then Custom visible)')
    return bad


def audit_surface(text):
    """Return list of defects in surface_pane_isolation_seam_and_caret."""
    bad = []
    start = text.find('surface_pane_isolation_seam_and_caret :: proc')
    if start < 0:
        return ['missing surface test proc']
    body = text[start:]
    for snippet in ('initial="INPUT \u3053\u3093\u306b\u3061\u306f"',
                    'append_stream(&c,sid,"HISTORY \u5c65\u6b74")',
                    'testing.expectf(t,dark_count(a,size,0,split) > 8 && dark_count(a,size,split,size.y) > 8,"mode %v first frame must paint both panes: upper=%d lower=%d"'):
        if snippet not in body:
            bad.append('missing surface fragment: ' + snippet)
    if 'initial="INPUT"' in body or 'append_stream(&c,sid,"HISTORY")' in body:
        bad.append('short-string oracle retained')
    # Same-target fixture at top of file must use identical strings.
    head = text[:start]
    for s in ('"INPUT \u3053\u3093\u306b\u3061\u306f"', '"HISTORY \u5c65\u6b74"'):
        if head.count(s) < 1 or body.count(s) < 1:
            bad.append('fixture strings diverge from same-target fixture: ' + s)
    if 'for x in 50..<size.x' not in text:
        bad.append('dark_count x>=50 oracle missing')
    for snippet in ('row_diffs(a,b,size,0,split),0', 'row_diffs(b,cc,size,split,size.y),0'):
        if snippet not in body:
            bad.append('pane-isolation diff lost: ' + snippet)
    return bad


def test_count(package):
    return sum(p.read_text().count('@(test)') for p in sorted(package.glob('*.odin')))


class GpuTestFixTests(unittest.TestCase):
    def test_custom_fixture_repaired(self):
        self.assertEqual(audit_custom((PKG / 'custom_test.odin').read_text()), [])

    def test_surface_fixture_repaired(self):
        self.assertEqual(audit_surface((PKG / 'surface_test.odin').read_text()), [])

    def test_custom_reversions_rejected(self):
        text = (PKG / 'custom_test.odin').read_text()
        # .changed weakened back to err-only assert.
        self.assertTrue(audit_custom(text.replace('.changed)', ').err,Error.None)')))
        # Single encode (both elements inserted before one render).
        self.assertTrue(audit_custom(text.replace(
            'render_custom_once(t,&f,&c,m,size,2)', 'render_custom_once(t,&f,&c,m,size,1)')))
        # Configure moved after inserts.
        lines = text
        cfg = 'testing.expect_value(t,configure(&c,box,box,m,true).err,Error.None)\n\t'
        self.assertTrue(audit_custom(lines.replace(cfg, '')))
        # Narrow pixel oracle.
        self.assertTrue(audit_custom(text.replace('for x in 12..<size.x', 'for x in 50..<size.x')))
        # Helper removed.
        self.assertTrue(audit_custom(text.replace('render_custom_once :: proc', 'render_once_removed :: proc')))

    def test_surface_reversions_rejected(self):
        text = (PKG / 'surface_test.odin').read_text()
        self.assertTrue(audit_surface(text.replace(
            'initial="INPUT \u3053\u3093\u306b\u3061\u306f"', 'initial="INPUT"')))
        self.assertTrue(audit_surface(text.replace(
            'append_stream(&c,sid,"HISTORY \u5c65\u6b74")', 'append_stream(&c,sid,"HISTORY")')))
        self.assertTrue(audit_surface(text.replace('testing.expectf(t,dark_count', 'testing.expect(t,dark_count')))
        self.assertTrue(audit_surface(text.replace(
            'row_diffs(a,b,size,0,split),0', 'row_diffs(a,b,size,0,split)>0')))

    def test_inventories_unchanged(self):
        self.assertEqual(test_count(PKG), 68)
        self.assertEqual(test_count(PKG / 'decisions'), 3)
        self.assertEqual(test_count(PKG / 'rows'), 10)
        self.assertEqual(test_count(PKG / 'example'), 6)

    def test_checker_gates_not_weakened(self):
        self.assertEqual(len(checker.STAGE_LOGS), 10)
        self.assertEqual(checker.STAGE_LOGS, ('lean', 'vectors', 'quint', 'replay',
                                              'debug', 'speed', 'deps', 'native',
                                              'mutations', 'editor'))
        build = inspect.getsource(checker.build_stage)
        for snippet in ("('composer', 'odin/stream_composer', 68)",
                        "('decisions', 'odin/stream_composer/decisions', 3)",
                        "('rows', 'odin/stream_composer/rows', 10)",
                        "('example', 'odin/stream_composer/example', 6)",
                        "summaries != [str(count)]",
                        "'Memory tracking is enabled' not in output",
                        'unavailable', 'ODIN_TEST_FAIL_ON_BAD_MEMORY=true'):
            self.assertIn(snippet, build)
        native = inspect.getsource(checker.native_test_stage)
        self.assertIn("summaries == ['68']", native)
        manifest = inspect.getsource(checker.publish_manifest)
        self.assertIn('return False', manifest)
        self.assertIn('st_size == 0', manifest)


if __name__ == '__main__':
    unittest.main()
