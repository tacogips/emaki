"""Generate independent EMP/1 frames alongside Rust semantic observations."""
from io import BytesIO
from pathlib import Path
from struct import pack
from subprocess import check_output, run
import tarfile
import tempfile

BASE = '6937479572a8e8fa83aecd514469fa73a44d409d'
HERE = Path(__file__).resolve().parent
RUST = ['mise', 'x', 'rust@1.100.1', '--', 'rustc', '--edition=2024']
OPS = 'reset insert back delete select undo redo scroll image seek rect remove unrect rerect compose submit start append finish history lasso'.split()


def string(value):
    raw = value.encode()
    return pack('<I', len(raw)) + raw


def frame(op, a=0, b=0, value=''):
    if op == 'reset':
        return value.encode()
    tag = 8 if op in ('video', 'custom') else OPS.index(op)
    data = b'EMP\x01' + bytes([tag])
    if tag in (1, 14):
        data += string(value)
    elif tag in (4, 9):
        data += pack('<QQ', a, b)
    elif tag in (7, 11, 17, 18, 19):
        data += pack('<Q', a)
        if tag == 17:
            data += string(value)
    elif tag == 8:
        data += pack('<Q', a)
        if op == 'video':
            data += b'\x02' + string(value) + bytes([b])
            if b:
                data += string('')
            data += pack('<QBQ', 1000, 0, 0)
        elif op == 'custom':
            data += b'\x03' + string('図') + string(value)
        else:
            data += b'\x01' + string(value) + string('画像')
    elif tag == 10:
        data += pack('<iiii', a, b, 100, 90)
    elif tag == 20:
        data += pack('<I8i', 4, 0, 0, 20, 0, 20, 20, 0, 20)
        data += pack('<I4iBQQQ', 1, 1, 1, 5, 5, 1, 0, a, b)
    return data


def corpus():
    for sample in ('日本語', '🦉a', 'e\u0301', '左\n右', 'a\tb\\c'):
        size = len(sample.encode())
        yield 'reset', 0, 0, sample
        yield 'select', size, 0, ''
        yield 'insert', 0, 0, sample + '編'
        yield 'rect', 4, 5, ''
        yield 'start', 0, 0, ''
        yield 'append', 0, 0, sample
        yield 'back', 0, 0, ''
        yield 'undo', 0, 0, ''
        yield 'finish', 0, 0, ''
        yield 'redo', 0, 0, ''
        yield 'select', 0, 0, ''
        yield 'delete', 0, 0, ''
        yield 'remove', 1, 0, ''
        yield 'unrect', 0, 0, ''
        yield 'rerect', 0, 0, ''
        yield 'compose', 0, 0, sample
        yield 'submit', 0, 0, ''
        yield 'history', 0, 0, ''
        yield 'scroll', 42, 0, ''
        yield 'reset', 0, 0, sample
        yield 'lasso', 0, size, ''
        yield 'video', 0, 1, 'clip'
        yield 'seek', 1, 5000, ''
        yield 'image', 3, 0, '絵'
        yield 'custom', 0, 0, sample
        yield 'video', 0, 0, '映画'


def generate(work):
    root = check_output(['git', 'rev-parse', '--show-toplevel'], text=True).strip()
    src = check_output(['git', '-C', root, 'archive', BASE, 'crates/emaki-core/src'])
    with tarfile.open(fileobj=BytesIO(src)) as archive:
        archive.extractall(work, filter='data')
    lib = work / 'libemaki_core.rlib'
    run([*RUST, '--crate-type=rlib', '--crate-name=emaki_core',
         work / 'crates/emaki-core/src/lib.rs', '-o', lib], check=True)
    exe = work / 'reference'
    run([*RUST, HERE / 'reference.rs', '--extern', f'emaki_core={lib}', '-o', exe], check=True)
    cases = list(corpus())
    commands = ''.join(f'{op}\t{a}\t{b}\t{s.encode().hex()}\n' for op, a, b, s in cases)
    observations = check_output([exe], input=commands, text=True).splitlines()
    frames = [frame(*case) for case in cases]
    assert {f[4] for c, f in zip(cases, frames) if c[0] != 'reset'} == set(range(1, 21))
    assert frame('insert').hex() == '454d50010100000000'
    path = work / 'cases.tsv'
    with path.open('w') as out:
        for case, raw, state in zip(cases, frames, observations, strict=True):
            print(case[0], raw.hex(), state, sep='\t', file=out)
    return path


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir='.raven', prefix='protocol-oracle.') as tmp:
        work = Path(tmp).resolve()
        cases = generate(work)
        run(['odin', 'run', HERE, '-vet', '-out:' + str(work / 'compare'), '--', cases], check=True)
