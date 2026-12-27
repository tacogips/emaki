"""Writes rust-document.json with the original Rust codec, not by hand.

The input below is fed to tests/codec_oracle/reference.rs, built against the Rust modules
of the frozen commit. The file holds what Rust's to_json answered."""
import json
import sys
from pathlib import Path
from subprocess import check_output, run

HERE = Path(__file__).resolve().parent
ORACLE = HERE.parent / 'codec_oracle' / 'reference.rs'
BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
MODULES = ('canvas', 'doc', 'palette', 'rich', 'rich/json', 'rich/persist',
           'rich/persist_canvas', 'rich/playback')


def source():
    text = 'Centered \ufffc\nplain \ufffc\nright \ufffc\ufffc\ufffc'
    anchors = [len(text[:i].encode()) for i, c in enumerate(text) if c == '\ufffc']
    media = [dict(kind='image', src='/pictures/photo.png', alt='photo.png'),
             dict(kind='video', src='/movies/clip.mov', poster='/movies/clip.png', durationMs=4000,
                  playing=False, positionMs=0),
             dict(kind='custom', customKind='external', payload='{"a":1}'),
             dict(kind='canvas', canvasId=7, title='Second'),
             dict(kind='canvas', canvasId=3, title='First')]
    # Element order follows the text, not the ids.
    elements = [dict(id=i, anchor=a, media=m, display='block',
                     metrics=dict(width=320, height=180, ascent=180))
                for i, a, m in zip([5, 2, 9, 4, 1], anchors, media)]
    blocks = [dict(line=line, align=align, indent=0, spaceBefore=0, spaceAfter=0,
                   headingLevel=0, background=None)
              for line, align in ((0, 'center'), (2, 'right'))]
    canvases = [dict(id=i, title=t, camera=dict(panX=0, panY=0, zoom=1), shapes=[])
                for i, t in ((7, 'Second'), (3, 'First'))]
    return dict(format='emaki-doc-v1', docFormat='rich', language=None, text=text, spans=[],
                blocks=blocks, elements=elements, canvases=canvases)


def main(work):
    work = Path(work)
    (work / 'rich').mkdir(parents=True, exist_ok=True)
    for mod in MODULES:
        data = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/{mod}.rs'], cwd=HERE)
        (work / f'{mod}.rs').write_bytes(data)
    (work / 'main.rs').write_bytes(ORACLE.read_bytes())
    exe = work / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024', '-O',
         str(work / 'main.rs'), '-o', str(exe)], check=True)
    line = json.dumps(source(), ensure_ascii=False, separators=(',', ':')).encode()
    status, answer = check_output([str(exe)], input=line + b'\n').split(b'\t', 1)
    if status != b'ok':
        raise SystemExit(f'Rust codec refused the document: {answer!r}')
    (HERE / 'rust-document.json').write_bytes(answer.rstrip(b'\n'))


if __name__ == '__main__':
    main(sys.argv[1])
