"""Reconstruct the pre-culling painter locally, then compare real Metal output."""
from pathlib import Path
import os
import subprocess
import sys
import tempfile
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
VIEW = ROOT / 'odin/drawing_view'


def main():
    (ROOT / '.raven').mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / '.raven') as tmp:
        stage = Path(tmp)
        base = stage / 'odin/drawing_view_base'
        base.mkdir(parents=True)
        for pkg in ('drawing', 'drawing_input', 'drawing_view', 'history_cursor'):
            (stage / 'odin' / pkg).symlink_to(ROOT / 'odin' / pkg)
        (stage / 'vendor').symlink_to(ROOT / 'vendor')
        (base / 'lifecycle').symlink_to(VIEW / 'lifecycle')
        for name in ('build', 'frame', 'types', 'geometry'):
            src = VIEW / f'{name}.odin'
            (base / src.name).write_bytes(src.read_bytes())
        subprocess.run(['git', 'apply', '--no-index', '--unidiff-zero', HERE / 'baseline.patch'],
                       cwd=base, check=True,
                       env=dict(os.environ, GIT_CEILING_DIRECTORIES=str(stage)))
        expected = {
            'build': '310b7f3b0325f131b6c17023611ad7052420d9b8',
            'frame': '545de83f8b491b9244ed3219d90a799e144504cf',
            'types': 'f28e9bed929dfb31c63e938e6d61b6144ca1bdda',
            'geometry': 'ddd7f4723cd488cdead7ca907063fc38345e3e51',
        }
        for name, digest in expected.items():
            actual = subprocess.check_output(['git', 'hash-object', base / f'{name}.odin'],
                                             text=True).strip()
            if actual != digest:
                raise RuntimeError(f'Unexpected Metal baseline for {name}: {actual}')
        for src in base.glob('*.odin'):
            src.write_text(src.read_text().replace('package drawing_view\n',
                                                   'package drawing_view_base\n', 1))
        exe = stage / 'bench'
        mode = 'speed' if sys.argv[1:] == ["--suite"] else check_modes.product()  # check-modes: --suite measures optimized code
        subprocess.run(['odin', 'build', stage / 'odin/drawing_view/bench_interleave',
                        '-o:' + mode, '-vet', f'-out:{exe}'], check=True)
        if sys.argv[1:] == ["--suite"]:
            from stats import summarize
            results = Path(tempfile.mkdtemp(prefix="metal-pairs.", dir=ROOT / ".raven"))
            print(f"Retaining timing samples in {results}", flush=True)
            subprocess.run([exe, "--mode", "verify", "--scale", "both"],
                           env=dict(os.environ, MTL_DEBUG_LAYER="1"), check=True)
            paths = []
            for i, order in enumerate(("ab", "ba", "ab"), 1):
                paths.append(results / f"run{i}.csv")
                subprocess.run([exe, "--mode", "bench", "--scale", "both",
                                "--warmup", "12", "--pairs", "30", "--scroll-cycles", "10",
                                "--start", order, "--csv", paths[-1]],
                               env=dict(os.environ, MTL_DEBUG_LAYER="0"), check=True)
            summarize(paths)
            return
        args = sys.argv[1:] or ['--mode', 'verify', '--scale', 'both']
        env = os.environ.copy()
        if 'verify' in args:
            env['MTL_DEBUG_LAYER'] = '1'
        subprocess.run([exe, *args], env=env, check=True)


if __name__ == '__main__':
    main()
