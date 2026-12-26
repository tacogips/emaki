"""One Hop proof, directed export and seeded replay per resolved task graph. Reads mise.toml only."""
from pathlib import Path
import re
import tomllib
import unittest

ROOT = Path(__file__).resolve().parents[2]
TASKS = tomllib.loads((ROOT / "mise.toml").read_text())["tasks"]
PROOF = r"lean prove odin/hop/proofs/Verified\.lean"
EXPORT = r"quint test odin/hop/session\.qnt --match 'Test\$'"
SEEDED = r"raven quint test odin/hop/session\.qnt safe 100 60 12345"
PARENTS = ["verify:hop", "verify:emcore-parity", "verify:code-editor"]


def body(name):
    run = TASKS[name].get("run", "")
    return run if isinstance(run, str) else "\n".join(run)


def plan(*names):
    seen, queue = set(), list(names)
    while queue:
        name = queue.pop()
        if name in seen:
            continue
        seen.add(name)
        queue += TASKS[name].get("depends", [])
        queue += re.findall(r"(?m)^\s*mise run ([\w:.-]+)", body(name))
    return seen


def counts(names):
    text = "\n".join(body(name) for name in sorted(names))
    return tuple(len(re.findall(pattern, text)) for pattern in (PROOF, EXPORT, SEEDED))


class HopGraph(unittest.TestCase):
    def test_shared_work_is_scheduled_once(self):
        for names, want in (
            (PARENTS, (1, 1, 1)),
            (["verify:hop"], (1, 1, 1)),
            (["verify:emcore-parity"], (1, 1, 1)),
            (["verify:code-editor"], (1, 0, 0)),
            (["test"], (1, 1, 1)),
        ):
            with self.subTest(names=names):
                self.assertEqual(counts(plan(*names)), want)

    def test_every_witness_survives_the_sharing(self):
        shared = body("replay:hop")
        for name in ("Labels", "Narrow", "ShortA", "ShortB", "Ca", "Cb", "CcMiss", "UnknownMiss"):
            self.assertRegex(shared, rf"\brustAbc{name}\b")
        declared = re.findall(r"(?m)^\s*run\s+(\w*Test)\b", (ROOT / "odin/hop/session.qnt").read_text())
        self.assertIn(f'test "$#" -ge {len(declared)}', shared)
        for needed in (
            "mktemp -d",
            "jump-immediate.itf.json",
            "docFourCTest.itf.json",
            "rust-27-ja.itf.json",
            "altered-selection.itf.json",
            'test "$code" = 1',
            "field s.sel: expected 4 actual 3",
            "odin test odin/hop/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
        ):
            self.assertIn(needed, shared)

    def test_parents_keep_their_own_work(self):
        for parent, needed in (
            ("verify:hop", ["--max-samples=1000", "odin test odin/hop -vet"]),
            ("verify:emcore-parity", ["odin/lasso/proofs/Lasso.lean", "odin test odin/hop -vet", "odin/lasso/replay"]),
            ("verify:code-editor", ["odin/code_input/proofs/Keymap.lean"]),
        ):
            for text in needed:
                self.assertIn(text, body(parent), parent)
        self.assertIn("parity:hop", plan("verify:hop"))
        self.assertIn("verify:code-ime", plan("verify:code-editor"))


if __name__ == "__main__":
    unittest.main()
