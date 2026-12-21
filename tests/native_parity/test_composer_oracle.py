"""Positive and negative controls for the composer journey oracle.

Frames here are constructed only to exercise the oracle's judgement; the native journey
itself never goes through this module's builders.
"""
import unittest

import composer_oracle as oracle

W, H = 640, 420
STREAMED = oracle.CHUNKS[0] + oracle.CHUNKS[1]


def hexed(text):
    return text.encode().hex()


def state(step, draft='', entries=(), submitted=(0, 0, ''), receipts='key:0,text:0', mode='Code'):
    lines = [f'step={step}', f'mode={mode}', 'sequence=1', f'width={W}', f'height={H}', 'focused=true',
             'responder=true', f'draft={hexed(draft)}', f'count={len(entries)}',
             f'submitted={submitted[0]},{submitted[1]},{hexed(submitted[2])}', f'receipts={receipts}']
    lines += [f'entry={i},0,{int(s)},{hexed(c)}' for i, s, c in entries]
    return oracle.parse_state('\n'.join(lines) + '\n')


def image(*boxes):
    pixels = bytearray(b'\xf8' * (W * H * 4))
    for x0, y0, x1, y1 in boxes:
        for y in range(y0, y1):
            for x in range(x0, x1):
                pixels[(y * W + x) * 4:(y * W + x) * 4 + 3] = b'\x10\x10\x10'
    return bytes(pixels)


CARET = (80, 266, 82, 282)
TEXT_EDIT = (6, 266, 80, 282)
TEXT_HIST = (6, 6, 80, 22)
STREAM_HIST = (6, 30, 100, 46)


def frames(**changes):
    entry = (7, False, oracle.TYPED)
    sub = (1, 7, oracle.TYPED)
    built = {
        'Initial': (state('Initial'), image(CARET)),
        'Empty': (state('Empty', receipts='key:1,text:0'), image(CARET)),
        'Typed': (state('Typed', oracle.TYPED, receipts='key:2,text:1'), image(TEXT_EDIT, CARET)),
        'Submitted': (state('Submitted', '', [entry], sub, 'key:3,text:1'), image(TEXT_HIST, CARET)),
        'Streamed': (state('Streamed', '', [entry, (8, True, STREAMED)], sub), image(TEXT_HIST, STREAM_HIST, CARET)),
        'Finished': (state('Finished', '', [entry, (8, False, STREAMED)], sub), image(TEXT_HIST, STREAM_HIST, CARET)),
    }
    built.update(changes)
    return {k: dict(state=s, width=W, height=H, pixels=p) for k, (s, p) in built.items()}


class ComposerOracleTest(unittest.TestCase):
    def test_pristine_journey_is_accepted(self):
        self.assertTrue(all(oracle.check(frames(), 'Code').values()))

    def test_first_history_id_zero_is_valid_and_reuse_is_not(self):
        entry, stream = (0, False, oracle.TYPED), (0, True, STREAMED)
        sub = (1, 0, oracle.TYPED)
        good = frames(Submitted=(state('Submitted', '', [entry], sub, 'key:3,text:1'), image(TEXT_HIST, CARET)),
                      Streamed=(state('Streamed', '', [entry, (1, True, STREAMED)], sub), image(TEXT_HIST, STREAM_HIST, CARET)),
                      Finished=(state('Finished', '', [entry, (1, False, STREAMED)], sub), image(TEXT_HIST, STREAM_HIST, CARET)))
        self.assertTrue(all(oracle.check(good, 'Code').values()))
        reused = frames(Submitted=(state('Submitted', '', [entry], sub, 'key:3,text:1'), image(TEXT_HIST, CARET)),
                        Streamed=(state('Streamed', '', [entry, stream], sub), image(TEXT_HIST, STREAM_HIST, CARET)))
        self.assertFalse(oracle.check(reused, 'Code')['stream'])

    def test_wrong_history_id_is_rejected(self):
        entry = (9, False, oracle.TYPED)
        sub = (1, 7, oracle.TYPED)
        bad = frames(Submitted=(state('Submitted', '', [entry], sub, 'key:3,text:1'), image(TEXT_HIST, CARET)))
        self.assertFalse(oracle.check(bad, 'Code')['submitOnce'])

    def test_dropped_or_retained_draft_is_rejected(self):
        entry = (7, False, oracle.TYPED)
        sub = (1, 7, oracle.TYPED)
        kept = frames(Submitted=(state('Submitted', oracle.TYPED, [entry], sub), image(TEXT_HIST, CARET)))
        self.assertFalse(oracle.check(kept, 'Code')['submitOnce'])
        lost = frames(Typed=(state('Typed', '', receipts='key:2,text:1'), image(TEXT_EDIT, CARET)))
        self.assertFalse(oracle.check(lost, 'Code')['input'])

    def test_duplicate_submission_and_reused_stream_id_are_rejected(self):
        entry = (7, False, oracle.TYPED)
        twice = frames(Submitted=(state('Submitted', '', [entry], (2, 7, oracle.TYPED)), image(TEXT_HIST, CARET)))
        self.assertFalse(oracle.check(twice, 'Code')['submitOnce'])
        reused = frames(Streamed=(state('Streamed', '', [entry, (7, True, STREAMED)], (1, 7, oracle.TYPED)),
                                  image(TEXT_HIST, STREAM_HIST, CARET)))
        self.assertFalse(oracle.check(reused, 'Code')['stream'])

    def test_empty_submit_must_not_create_history(self):
        entry = (3, False, '')
        bad = frames(Empty=(state('Empty', '', [entry], receipts='key:1,text:0'), image(CARET)))
        self.assertFalse(oracle.check(bad, 'Code')['emptySubmit'])

    def test_pixels_must_show_the_submitted_text_in_history(self):
        hidden = frames(Submitted=(frames()['Submitted']['state'], image(CARET)))
        self.assertFalse(oracle.check(hidden, 'Code')['pixels'])
        still_in_editor = frames(Submitted=(frames()['Submitted']['state'], image(TEXT_EDIT, TEXT_HIST, CARET)))
        self.assertFalse(oracle.check(still_in_editor, 'Code')['pixels'])
        wrong_shape = frames(Submitted=(frames()['Submitted']['state'], image((6, 6, 200, 40), CARET)))
        self.assertFalse(oracle.check(wrong_shape, 'Code')['pixels'])

    def test_missing_step_or_wrong_mode_fails_closed(self):
        partial = frames()
        del partial['Finished']
        self.assertEqual(oracle.check(partial, 'Code'), {'complete': False})
        self.assertFalse(oracle.check(frames(), 'Rich')['stable'])


if __name__ == '__main__':
    unittest.main()
