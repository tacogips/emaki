"""Byte-for-byte Rust oracle for emaki-doc-v1, including rejected input."""
from copy import deepcopy
import json
import random
import struct
from pathlib import Path
from subprocess import check_output, run

HERE = Path(__file__).resolve().parent
WORK = Path('.raven/codec-oracle')
BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
MAX = 2**64 - 1
BIG = 2**53 + 1


def envelope():
    a, b = dict(x=1.25, y=-2), dict(x=-9, y=7.5)
    ink = dict(r=1, g=0.1, b=0, a=0.625)
    kinds = [dict(kind='freehand', points=[]), dict(kind='freehand', points=[a, a, b]),
             *(dict(kind=tag, a=a, b=b) for tag in ('rect', 'line', 'arrow', 'ellipse')),
             dict(kind='text', origin=a, w=31, h=12.75, label='図「😀」')]
    shapes = [dict(id=BIG+i, kind=k, stroke=ink, strokeWidth=2.5,
                   fill=None if i % 2 else ink) for i, k in enumerate(kinds)]
    media = [dict(kind='image', src='図.png', alt='説明'),
             dict(kind='video', src='映像', poster='', durationMs=MAX,
                  playing=True, positionMs=BIG),
             dict(kind='canvas', canvasId=MAX, title='図'),
             dict(kind='custom', customKind='external', payload='\x00"\\\n\t')]
    text = '日本語\r\n😀e\u0301'
    elements = [dict(id=BIG+i, anchor=len(text.encode())+3*i, media=m,
                     display='block' if i % 2 else 'inline',
                     metrics=dict(width=37.125, height=20, ascent=19))
                for i, m in enumerate(media)]
    blocks = [dict(line=line, align=name, indent=i, spaceBefore=1.75,
                   spaceAfter=0, headingLevel=i, background=ink if i else None)
              for i, (line, name) in enumerate(zip([4, 2, 0, 1], ['left', 'center', 'right', 'justify']))]
    span = dict(bold=False, color=ink, fontSize=14.5, inclusive=True, italic=None,
                strike=True, to=9, underline=None, highlight=None)
    span['from'] = 0
    return dict(format='emaki-doc-v1', docFormat='rich', language='ja',
                text=text+'\ufffc'*4, spans=[span], blocks=blocks, elements=elements,
                canvases=[dict(id=MAX, title='図', camera=dict(panX=1, panY=-2, zoom=1.5),
                               shapes=shapes)])


def dump(x):
    return json.dumps(x, ensure_ascii=False, separators=(',', ':'))


def cases():
    doc = envelope()
    encoded = dump(doc)
    yield encoded
    yield json.dumps(doc, ensure_ascii=True)
    yield dump(dict(doc, text='', language=None, blocks=[], spans=[], elements=[], canvases=[]))
    yield dump(dict(doc, blocks=doc['blocks'] + [dict(doc['blocks'][0], indent=11)]))
    yield dump(dict(doc, unknown={'future': [1, True, None]}, language=''))
    yield '{"text":"override",' + encoded[1:]
    for raw in ['-0', '1e-45', '1.17549435e-38', '3.4028235e38', '1e-46',
                '1.000000059604644775390625', '1.000000059604644775390626',
                '-3.14159265', '1e999', '1.', '01', '+1', '1e-']:
        yield encoded.replace('"zoom":1.5', '"zoom":'+raw)
    for value in [0, BIG, MAX-1, MAX, MAX+1, -1, 1.5, '1', True, None]:
        for field in ['elements', 'shapes']:
            d = deepcopy(doc)
            items = d[field] if field == 'elements' else d['canvases'][0][field]
            items[1]['id'] = value
            yield dump(d)
    for key in doc:
        yield dump({k: v for k, v in doc.items() if k != key})
    for token in ['rich', 'left', 'inline', 'image', 'freehand', 'emaki-doc-v1']:
        yield encoded.replace('"'+token+'"', '"other"', 1)
    for value in ['"\\ud800"', '"\\udc00"', '"\\ud800\\u0061"', '"\\ud800\\udc00"',
                  '"\\u0000"', '"\\z"', '"\\u12g0"', '"\x01"']:
        yield encoded.replace('"ja"', value, 1)
    for end in range(0, len(encoded), 37):
        yield encoded[:end]
    yield encoded + 'x'
    yield '{"format": '

    # Exercise binary32 subnormals, every finite exponent, and mantissa
    # boundaries in small envelopes. Keep the generated corpus reproducible.
    tiny = dump(dict(doc, text='', blocks=[], spans=[], elements=[], canvases=[
        dict(doc['canvases'][0], shapes=[])]))
    rng = random.Random(12345)
    for exponent in range(255):
        for fraction in (0, 1, 0x7fffff, rng.randrange(1 << 23)):
            bits = (rng.randrange(2) << 31) | (exponent << 23) | fraction
            value, = struct.unpack('>f', bits.to_bytes(4, 'big'))
            yield tiny.replace('"panX":1,', '"panX":'+repr(value)+',')
    yield tiny.replace('"panX":1,', '"panX":1.'+'0'*1022+',')
    for n in (96, 256, 768, 996):
        for raw in ('1.000000059604644775390625'+'0'*n+'1',
                    '-1'+'0'*n+'e-'+str(n), '1e-'+'9'*n, '2e'+'9'*n):
            yield tiny.replace('"panX":1,', '"panX":'+raw+',')


def generate():
    WORK.mkdir(parents=True, exist_ok=True)
    (WORK / 'rich').mkdir(exist_ok=True)
    for mod in ('canvas', 'doc', 'palette', 'rich', 'rich/json', 'rich/persist',
                'rich/persist_canvas', 'rich/playback'):
        data = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/{mod}.rs'])
        (WORK / f'{mod}.rs').write_bytes(data)
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', WORK / 'main.rs', '-o', exe], check=True)
    inputs = [s.encode() for s in cases()]
    raw = b''.join(line+b'\n' for line in inputs)
    results = check_output([exe], input=raw).split(b'\n')[:-1]
    assert len(results) == len(inputs)
    assert results[0].startswith(b'ok\t') and results[0] == results[1]
    accepted = sum(r.startswith(b'ok\t') for r in results)
    assert accepted >= 1041 and len(inputs) - accepted > 60
    print(f'Rust codec: {accepted} accepted, {len(inputs)-accepted} rejected')
    source = WORK / 'source.jsonl'
    wanted = WORK / 'expected.tsv'
    source.write_bytes(raw)
    wanted.write_bytes(b''.join(r+b'\n' for r in results))
    return exe, source, wanted


if __name__ == '__main__':
    generate()
