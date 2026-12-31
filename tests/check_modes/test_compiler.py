"""Exercise compiler routing and argument forwarding without compiling."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Compiler(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory(prefix="compiler routing ")
        self.addCleanup(scratch.cleanup)
        self.parent = Path(scratch.name)
        self.root = self.parent / "checkout"
        self.wrapper = self.root / "scripts/compiler/odin"
        self.wrapper.parent.mkdir(parents=True)
        for name in ("compiler/odin", "odin_paths.py"):
            shutil.copy2(ROOT / "scripts" / name, self.root / "scripts" / name)
        (self.root / "odin/p").mkdir(parents=True)
        (self.root / "vendor/raven/cli").mkdir(parents=True)
        self.real = self.parent / "tools/odin"
        self.raven = self.root / "bin/raven"
        self.log = self.parent / "log"
        for tool, name in ((self.real, "compiler"), (self.raven, "raven")):
            tool.parent.mkdir()
            tool.write_text("#!/usr/bin/env python3\n"
                            "import json, os, sys\n"
                            f"with open(os.environ['COMPILER_LOG'], 'a') as log:\n"
                            f"    print(json.dumps([{name!r}, *sys.argv[1:]]), file=log)\n"
                            f"print({name!r})\n"
                            f"if {name!r} == 'raven':\n"
                            "    print('raven: compiler routing notice', file=sys.stderr)\n"
                            f"sys.exit(int(os.environ.get('STATUS_{name}', 0)))\n")
            tool.chmod(0o755)
        self.env = dict(os.environ, COMPILER_LOG=str(self.log),
                        PATH=os.pathsep.join(map(str, (self.wrapper.parent, self.real.parent, os.environ["PATH"]))))
        for key in ("RAVEN_TOOL_ODIN", "CHECK_ODIN_DIRECT"):
            self.env.pop(key, None)

    def invoke(self, *args, cwd=None, **env):
        self.log.unlink(missing_ok=True)
        done = subprocess.run([self.wrapper, *args], cwd=cwd or self.root, env=self.env | env,
                              text=True, capture_output=True, timeout=1800)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
        return done, calls

    def direct(self, *args, **opts):
        done, calls = self.invoke(*args, **opts)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(calls, [["compiler", *map(str, args)]])

    def test_direct(self):
        for args in (("version",), ("check", "odin/p"), ("run", "odin/p"), ("build", "odin/p")):
            self.direct(*args)
        for flag in ("-build-mode:test", "-keep-executable", "-export-dependencies:json",
                     "-overlay:x", "-file", "-warnings-as-errors"):
            with self.subTest(flag=flag):
                self.direct("test", "odin/p", flag)
        audited = ("build", "odin/p", "-vet", "-warnings-as-errors", "-o:none", "-out:x")
        done, calls = self.invoke(*audited)
        with self.subTest(audited="routing"):
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertEqual(calls, [["compiler", *audited]])
        with self.subTest(audited="stderr"):
            self.assertEqual(done.stderr, "")
        self.direct("test", "vendor/raven/cli")
        self.direct("test", "odin/p", CHECK_ODIN_DIRECT="1")
        self.raven.unlink()
        self.direct("test", "odin/p")

    def test_selection(self):
        done, calls = self.invoke("test", "odin/p", "-vet", "-out:x", "-define:ODIN_TEST_NAMES=a.b",
                                  "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_RANDOM_SEED=7",
                                  "-define:ODIN_TEST_INLINE=true")
        self.assertEqual((done.returncode, done.stdout), (0, "raven\n"))
        self.assertEqual(calls, [["raven", "builds", "odin", "test", "odin/p", "-vet",
                                  "-define:ODIN_TEST_INLINE=true", "--", "-tests:a.b", "-threads:1", "-seed:7"]])
        for status in ("1", "7"):
            done, _ = self.invoke("test", "odin/p", STATUS_raven=status)
            self.assertEqual(done.returncode, int(status))

    def test_vet(self):
        args = ("build", "odin/p", "-vet", "-vet-packages:main", "-o:none", "-out:x")
        vet = ["compiler", "check", "odin/p", "-vet", "-vet-packages:main"]
        done, calls = self.invoke(*args)
        self.assertEqual((done.returncode, done.stdout), (0, "compiler\n"))
        self.assertEqual(calls, [vet, ["raven", "builds", "odin", "build", "odin/p", "-o:none", "-out:x"]])
        done, calls = self.invoke(*args, STATUS_compiler="1")
        self.assertEqual((done.returncode, calls), (1, [vet]))
        _, calls = self.invoke("test", "odin/p", "-vet-packages:main")
        self.assertEqual(calls, [["raven", "builds", "odin", "test", "odin/p", "-vet-packages:main"]])
        done, _ = self.invoke("build", "odin/p", "-out:x")
        self.assertEqual(done.stdout, "")

    def test_outside(self):
        outside = self.parent / "outside"
        outside.mkdir()
        self.direct("test", outside)
        self.direct("test", "odin/p", f"-collection:x={outside}")

    def test_links(self):
        mutant = self.parent / "mutant"
        (mutant / "odin/p").mkdir(parents=True)
        (self.root / "out").symlink_to(mutant, target_is_directory=True)
        self.direct("test", "out/odin/p")
        (self.root / "branch").symlink_to(mutant / "odin", target_is_directory=True)
        (mutant / "p").mkdir()
        (self.root / "p").mkdir()
        self.direct("test", "branch/../p")
        self.direct("test", "odin/p", "-collection:x=out/odin")
        (mutant / "odin/p").rmdir()
        (mutant / "odin/p").symlink_to(self.root / "odin/p", target_is_directory=True)
        self.direct("test", mutant / "odin/p")
        self.direct("test", "odin/p", cwd=mutant)
        alias = self.parent / "alias"
        alias.symlink_to(self.root, target_is_directory=True)
        flag = f"-collection:x={alias / 'odin'}"
        done, calls = self.invoke("test", alias / "odin/p", flag)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(calls, [["raven", "builds", "odin", "test", str(alias / "odin/p"), flag]])
        self.direct("test", alias / "vendor/raven/cli")


if __name__ == "__main__":
    unittest.main()
