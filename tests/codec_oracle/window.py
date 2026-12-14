"""Exercise the drawing app in a private working directory with disposable files."""
import json
import os
import re
from pathlib import Path
from subprocess import check_output, run
import sys
from tempfile import TemporaryDirectory

import reference

FILE = Path('.raven/drawing-window-smoke/fixture.json')
INITIAL = b'{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"drawing-window-smoke-v1","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[],"title":"Edit"},{"camera":{"panX":2,"panY":-4,"zoom":1.5},"id":2,"shapes":[],"title":"Keep"}]}'


def expected(exe):
    def canon(raw):
        result = check_output([exe], input=raw + b'\n')
        assert result.startswith(b'ok\t') and result.count(b'\n') == 1, result
        return result[3:-1]

    assert canon(INITIAL) == INITIAL
    doc = json.loads(INITIAL)
    color = dict(r=191/255, g=97/255, b=106/255, a=1)
    rect = dict(kind='rect', a=dict(x=40, y=48), b=dict(x=160, y=112))
    doc['canvases'][0]['shapes'].append(dict(id=1, kind=rect, stroke=color,
                                             fill=dict(color, a=0.18), strokeWidth=3.5))
    return canon(json.dumps(doc).encode())


def smoke(app, root, wanted):
    def invoke(*args, code=0, mode='', phases=0):
        proc = run([app, '--smoke', *args], cwd=root, timeout=30, capture_output=True,
                   env=dict(os.environ, MTL_DEBUG_LAYER='1'))
        assert proc.returncode == code, (args, proc.returncode, proc.stderr)
        if code:
            assert proc.stderr and not proc.stdout
            return
        line = rf'drawing-window smoke ok mode={mode} phases={phases} completed=([0-9]+)\n'
        m = re.fullmatch(line, proc.stdout.decode())
        assert m and phases <= int(m[1]) <= 96, proc.stdout

    fixture = root / FILE
    fixture.parent.mkdir(mode=0o700, parents=True)
    args = ('--file', str(FILE))
    with fixture.open('xb') as out:
        os.fchmod(out.fileno(), 0o600)
        out.write(INITIAL)

    def stamp():
        st = fixture.stat()
        return st.st_ino, st.st_mtime_ns, fixture.read_bytes()

    before = stamp()
    invoke('--file', './' + str(FILE), code=2)
    invoke(mode='demo', phases=8)
    assert stamp() == before
    invoke(*args, mode='fixture', phases=9)
    saved = stamp()
    assert saved[2] == wanted, saved[2]
    invoke(*args, code=1)
    assert stamp() == saved
    print('Metal demo and fixture passed, saved bytes match Rust, second write refused')


if __name__ == '__main__':
    app = Path(sys.argv[1]).resolve(strict=True)
    with TemporaryDirectory(dir='.raven') as tmp:
        root = Path(tmp).resolve()
        reference.WORK = root / 'oracle'
        exe, _, _ = reference.generate()
        smoke(app, root, expected(exe))
