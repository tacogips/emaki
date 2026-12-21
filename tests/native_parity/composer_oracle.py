"""Independent oracle for the native composer journey.

The Odin journey exports, per step, the completed GPU drawable bytes and a state record
read from the product. Nothing here shares code with the product: expected text, IDs and
pane geometry are written down again, and pixels are judged only by dark-ink placement.
"""

# Window layout the journey builds, in logical points.
WINDOW_W, WINDOW_H, HISTORY_H = 640, 420, 260
TYPED = '日本語𠮷'
CHUNKS = ('ストリーム', '𠮷b')
STEPS = ('Initial', 'Empty', 'Typed', 'Submitted', 'Streamed', 'Finished')
ACTIONS = ['initial', 'empty submit', 'type japanese and supplementary text',
           'submit with command return', 'stream chunks', 'finish stream']


def parse_state(text):
    fields, entries = {}, []
    for line in text.splitlines():
        key, _, value = line.partition('=')
        if key == 'entry':
            ident, role, streaming, content = value.split(',')
            entries.append(dict(id=int(ident), role=int(role), streaming=streaming == '1',
                                content=bytes.fromhex(content).decode('utf-8')))
        elif key:
            fields[key] = value
    count, ident, content = fields['submitted'].split(',')
    return dict(step=fields['step'], mode=fields['mode'], width=int(fields['width']),
                height=int(fields['height']), focused=fields['focused'] == 'true',
                responder=fields['responder'] == 'true',
                draft=bytes.fromhex(fields['draft']).decode('utf-8'),
                count=int(fields['count']), submitted=(int(count), int(ident), bytes.fromhex(content).decode('utf-8')),
                receipts=fields['receipts'], entries=entries)


def ink(pixels, width, height, top, bottom):
    """Dark-pixel count and bounding box over rows [top, bottom). BGRA input."""
    count, x0, y0, x1, y1 = 0, width, height, -1, -1
    for y in range(top, bottom):
        row = pixels[y * width * 4:(y + 1) * width * 4]
        for x in range(width):
            i = x * 4
            if row[i] < 128 and row[i + 1] < 128 and row[i + 2] < 128:
                count += 1
                x0, x1, y0, y1 = min(x0, x), max(x1, x), min(y0, y), max(y1, y)
    if not count:
        return 0, None
    return count, (x0, y0, x1 + 1, y1 + 1)


def regions(frame):
    s = frame['width'] / WINDOW_W
    split = round(HISTORY_H * s)
    h = ink(frame['pixels'], frame['width'], frame['height'], 0, split)
    e = ink(frame['pixels'], frame['width'], frame['height'], split, frame['height'])
    return s, split, h, e


def narrow(box, s):
    """True when the ink is at most a caret: absent or thin."""
    return box is None or box[2] - box[0] <= 6 * s


def check(frames, mode):
    """frames maps step name to dict(state=parse_state(...), width, height, pixels)."""
    if set(frames) != set(STEPS):
        return dict(complete=False)
    f = frames
    st = {k: v['state'] for k, v in f.items()}
    typed_hex = TYPED
    streamed = CHUNKS[0] + CHUNKS[1]
    sizes = {(v['width'], v['height']) for v in f.values()}
    scale = f['Initial']['width'] / WINDOW_W
    obs = {}
    obs['complete'] = True
    obs['stable'] = (len(sizes) == 1 and scale > 0 and abs(f['Initial']['height'] / WINDOW_H - scale) < 0.01
                     and all(s['width'] == f[k]['width'] and s['height'] == f[k]['height'] and s['mode'] == mode
                             and s['focused'] and s['responder'] for k, s in st.items())
                     and all(len(v['pixels']) == v['width'] * v['height'] * 4 for v in f.values()))
    obs['initial'] = st['Initial']['draft'] == '' and st['Initial']['count'] == 0 and st['Initial']['submitted'][0] == 0
    obs['emptySubmit'] = (st['Empty']['draft'] == '' and st['Empty']['count'] == 0 and st['Empty']['entries'] == []
                          and st['Empty']['submitted'][0] == 0 and not st['Empty']['receipts'].startswith('key:0,'))
    obs['input'] = (st['Typed']['draft'] == typed_hex and st['Typed']['count'] == 0
                    and not st['Typed']['receipts'].endswith('text:0'))
    first = st['Submitted']['entries'][0] if st['Submitted']['entries'] else None
    n, ident, text = st['Submitted']['submitted']
    obs['submitOnce'] = (n == 1 and first is not None and len(st['Submitted']['entries']) == 1 and ident >= 0
                         and first['id'] == ident and first['content'] == TYPED == text
                         and st['Submitted']['draft'] == '' and st['Submitted']['count'] == 1)
    two = st['Streamed']['entries']
    obs['stream'] = (len(two) == 2 and first is not None and two[0] == first
                     and two[1]['id'] > first['id'] and two[1]['content'] == streamed and two[1]['streaming']
                     and st['Streamed']['submitted'] == st['Submitted']['submitted'] and st['Streamed']['draft'] == '')
    done = st['Finished']['entries']
    obs['finish'] = (len(done) == 2 and done[0] == first and done[1]['id'] == two[1]['id']
                     and done[1]['content'] == streamed and not done[1]['streaming']
                     and st['Finished']['submitted'] == st['Submitted']['submitted'])
    # Pixels: visible text placement, derived only from the drawable bytes.
    r = {k: regions(v) for k, v in f.items()}
    s = r['Initial'][0]
    hist = {k: v[2] for k, v in r.items()}
    edit = {k: v[3] for k, v in r.items()}
    split = r['Initial'][1]
    width = f['Initial']['width']
    same_history = f['Initial']['pixels'][:split * width * 4] == f['Empty']['pixels'][:split * width * 4]
    typed_n, typed_box = edit['Typed']
    sub_n, sub_box = hist['Submitted']
    placed = lambda box: box is not None and box[0] <= 40 * s and box[2] - box[0] >= 30 * s and box[3] - box[1] >= 6 * s
    obs['pixels'] = (
        hist['Initial'][0] == 0 and narrow(edit['Initial'][1], s) and same_history and hist['Empty'][0] == 0
        and hist['Typed'][0] == 0 and typed_n >= 40 * s * s and placed(typed_box)
        and sub_n >= 40 * s * s and placed(sub_box) and narrow(edit['Submitted'][1], s)
        and 0.6 <= sub_n / typed_n <= 1.4
        and abs((sub_box[2] - sub_box[0]) - (typed_box[2] - typed_box[0])) <= 10 * s
        and abs((sub_box[3] - sub_box[1]) - (typed_box[3] - typed_box[1])) <= 14 * s
        and hist['Streamed'][0] > 1.3 * sub_n and hist['Streamed'][1] is not None
        and abs(hist['Finished'][0] - hist['Streamed'][0]) <= 0.05 * hist['Streamed'][0]
        and f['Typed']['pixels'] != f['Submitted']['pixels'])
    return obs
