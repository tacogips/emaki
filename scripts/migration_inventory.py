"""Reference surfaces for the Riela migration audits. Read pinned Git objects."""
from pathlib import Path
import re
import subprocess
import sys

BASES = {
    'emaki': '6937479572a8e8fa83aecd514469fa73a44d409d',
    'bukko': '287453c81c97552c0992e9d0629314cadb9e2394',
    'noko': '3c7ee3803cbf1a57c79f0bdfd16bedb5c5fa20e7',
}


def reference(repo, *args):
    return subprocess.check_output(['git', *args], text=True)


def cases_for(repo):
    base = BASES[repo]

    def modules(folder):
        files = reference(repo, 'ls-tree', '--name-only', base + ':' + folder).splitlines()
        return {Path(f).stem for f in files if f != 'mod.rs' and 'test' not in f}

    if repo == 'noko':
        source = reference(repo, 'show', base + ':crates/core/noko-surface/src/catalog_rows.rs')
        cases = set()
        for line in source.splitlines():
            operation = re.search(r'Operation\s*\{\s*id:\s*"([^"]+)"', line)
            if operation:
                for surface in re.findall(r'SurfaceKind::(\w+), Availability::Implemented', line):
                    cases.add(surface + '.' + operation[1])
        if len(cases) != source.count('Availability::Implemented') or len(cases) < 402:
            raise ValueError('incomplete Noko surface inventory')
        top = reference(repo, 'show', base + ':src/cli/toplevel.rs').split('pub const ALL:', 1)[1].split('];', 1)[0]
        names = set(re.findall(r'Self::(\w+)', top))
        if len(names) != 42:
            raise ValueError('incomplete Noko command inventory')
        cases.update('Command.' + name for name in names)
        cases.update('Tui.' + name for name in ('resize', 'unicode', 'cancel', 'paste', 'reconnect'))
    elif repo == 'emaki':
        cases = {'kit.' + name for name in modules('crates/emaki-gpui/src/kit')}
        cases.update('crate.' + name for name in modules('crates'))
        cases.update(['editor.ime', 'editor.undoRedo', 'rich.lassoCopy', 'rich.video',
                      'terminal.selection', 'terminal.resize', 'canvas.zoomAnchor',
                      'document.search', 'document.reopen', 'editor.vim'])
    elif repo == 'bukko':
        cases = {'ui.' + name for name in modules('src/ui')}
        cases.update('service.' + name for name in modules('src') if name not in ('ui','lib','main'))
        cases.update(['pdf.rotate', 'pdf.selection', 'pdf.annotationReopen', 'epub.read',
                      'library.import', 'graph.dragSave', 'graph.zoom', 'ocr.cancel',
                      'chat.streamCancel', 'storage.reopen', 'search.japanese'])
    else:
        raise ValueError(repo)
    if len(cases) < 35 or any(not re.fullmatch(r'[A-Za-z0-9_.-]+', c) for c in cases):
        raise ValueError('invalid case inventory')
    return cases


if __name__ == '__main__':
    print(*sorted(cases_for(sys.argv[1])), sep='\n')
