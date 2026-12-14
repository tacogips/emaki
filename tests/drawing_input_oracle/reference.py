"""Generate drawing gesture outcomes from the original Rust."""
from pathlib import Path
from subprocess import check_output, run

HERE = Path(__file__).resolve().parent
WORK = Path('.raven/drawing-input-oracle')
BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'


def generate():
    WORK.mkdir(parents=True, exist_ok=True)
    for module in ('palette', 'canvas'):
        data = check_output(['git', 'show', f'{BASE}:crates/emaki-core/src/{module}.rs'])
        (WORK / f'{module}.rs').write_bytes(data)
    code = check_output(['git', 'show', f'{BASE}:crates/emaki-gpui/src/kit/draw_canvas.rs']).decode()
    types = code[code.index('#[derive'):code.index('impl EventEmitter')]
    methods = code[code.index('    pub fn set_editable'):code.index('impl Render for DrawCanvasPart')]
    (WORK / 'handlers.rs').write_text(types+'impl DrawCanvasPart {\n'+methods)
    (WORK / 'main.rs').write_bytes((HERE / 'reference.rs').read_bytes())
    exe = WORK / 'reference'
    run(['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024',
         '-O', WORK / 'main.rs', '-o', exe], check=True)
    data = check_output([exe])
    rows = data.splitlines()
    assert len(rows) == 864
    assert {int(r.split()[1]) for r in rows} == {0, 1}
    assert any(int(r.split()[2]) == 1 for r in rows)
    path = WORK / 'cases.txt'
    path.write_bytes(data)
    return path


if __name__ == '__main__':
    print(generate())
