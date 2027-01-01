"""Offline evaluator selection, in the helper and in each check that runs Quint.

Every HOME and cache is a fixture. Tool lookups and the children of the checks are stubbed:
nothing is evaluated, built or downloaded. Run from the repository root.

Usage: test_quint_evaluator.py SCRATCH_DIR. The directory is private to the run.
"""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path.cwd().resolve()
sys.path.insert(0, str(ROOT / "scripts"))
from mise_versions import quint_version  # noqa: E402
import quint_evaluator  # noqa: E402

RELEASE = "v99.98.97"
GOOD = b"#!/bin/sh\nexit 0\n"
# Each cache fails: nothing, only another release, and the release without its execute bit.
BAD = ("absent", "wrong-version", "nonexecutable")


def put(home, release, data, mode=0o755):
    path = home / f"rust-evaluator-{release}" / "quint_evaluator"
    path.parent.mkdir(parents=True)
    path.write_bytes(data)
    path.chmod(mode)


class Fixtures:
    def __init__(self, base):
        self.base = base
        self.quint = base / "quint"
        self.quint.write_bytes(b'const QUINT_EVALUATOR_VERSION = "' + RELEASE.encode() + b'";\n')
        self.quint.chmod(0o755)
        self.empty_home = base / "empty home"
        self.empty_home.mkdir()
        # A HOME cache that must never win over a configured one.
        self.decoy_home = base / "decoy home"
        put(self.decoy_home / ".quint", RELEASE, b"decoy")
        put(base / "wrong-version", "v0.0.1", GOOD)
        put(base / "nonexecutable", RELEASE, GOOD, 0o644)
        (base / "absent").mkdir()
        put(base / "correct", RELEASE, GOOD)
        put(base / "correct", "v0.0.1", b"other release")

    def env(self, kind, home=None):
        return dict(os.environ, HOME=str(home or self.decoy_home), QUINT_HOME=str(self.base / kind))


def refused(call):
    try:
        call()
    except (quint_evaluator.EvaluatorError, SystemExit) as err:
        assert "Rust evaluator" in str(err), err
        return True
    return False


def only_required(home):
    staged = sorted(p.relative_to(home).as_posix() for p in Path(home).rglob("*") if p.is_file())
    assert staged == [f"rust-evaluator-{RELEASE}/quint_evaluator"], staged
    path = Path(home) / staged[0]
    assert path.read_bytes() == GOOD and os.access(path, os.X_OK), path


def helper(fx):
    for kind in BAD:
        assert refused(lambda: quint_evaluator.find(fx.quint, fx.env(kind))), kind
    env = {"HOME": str(fx.empty_home)}
    assert refused(lambda: quint_evaluator.find(fx.quint, env)), "empty HOME"
    only_required(quint_evaluator.stage(fx.quint, fx.env("correct"), fx.base / "staged"))
    assert quint_evaluator.find(fx.quint, {"HOME": str(fx.decoy_home)}).read_bytes() == b"decoy"


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    module = importlib.util.module_from_spec(spec)
    sys.path.insert(0, str((ROOT / path).parent))
    spec.loader.exec_module(module)
    return module


def sprite_preflight(fx):
    module = load("sprite_check", "odin/sprite_cache/check.py")
    versions = {"odin": "dev-2026-12", "quint": quint_version(), "mise": "Lean (version 4.36.0)"}
    calls = []

    def run(*args, **_):
        calls.append([str(a) for a in args])
        return subprocess.CompletedProcess(args, 0, versions[args[0]], None)

    module.run = run
    quint_evaluator.pinned_quint = lambda cwd=None: str(fx.quint)
    module.run_dir = fx.base / "sprite run"
    module.run_dir.mkdir()
    for kind in (*BAD, "correct"):
        calls.clear()
        module.BASE_ENV = fx.env(kind)
        module.QUINT_ENV = {}
        if kind in BAD:
            assert refused(module.preflight), f"sprite accepted {kind}"
        else:
            module.preflight()
            staged = Path(module.QUINT_ENV["QUINT_HOME"])
            assert staged.is_relative_to(module.run_dir), staged
            only_required(staged)
        assert all(c[-1] in ("version", "--version") for c in calls), calls


def video_environment(fx):
    module = load("video_check", "odin/video_source/check.py")
    lean = fx.base / "lean" / "bin" / "lean"
    lean.parent.mkdir(parents=True)
    lean.write_bytes(b"")
    lean.chmod(0o755)
    kept = subprocess.check_output, dict(os.environ)
    subprocess.check_output = lambda argv, **_: str(lean.parents[1] if argv[1] == "where" else fx.quint)
    module.configured_raven_root = lambda resolver=None: fx.base
    try:
        for kind in (*BAD, "correct"):
            os.environ["QUINT_HOME"] = str(fx.base / kind)
            run = fx.base / f"video {kind}"
            run.mkdir()
            if kind in BAD:
                assert refused(lambda: module.environment(run)), f"video accepted {kind}"
                continue
            env = module.environment(run)
            assert Path(env["QUINT_HOME"]).is_relative_to(run), env["QUINT_HOME"]
            only_required(env["QUINT_HOME"])
    finally:
        subprocess.check_output = kept[0]
        os.environ.clear()
        os.environ.update(kept[1])


class Evaluated(Exception):
    pass


def region_commands(fx):
    module = load("command_audit", "odin/video_source/region/commands/audit.py")
    quint_evaluator.pinned_quint = lambda cwd=None: str(fx.quint)
    seen = []

    def run_stage(evidence, stage, commands, env=None, **_):
        seen.append(env)
        raise Evaluated

    kept = dict(os.environ)
    try:
        for kind in (*BAD, "correct"):
            os.environ.update(fx.env(kind))
            evidence = fx.base / f"commands {kind}"
            evidence.mkdir()
            seen.clear()
            try:
                if kind in BAD:
                    assert refused(lambda: module.verify(evidence, run_stage, None)), kind
                else:
                    module.verify(evidence, run_stage, None)
            except Evaluated:
                assert kind == "correct", f"commands evaluated with {kind}"
                home = Path(seen[0]["QUINT_HOME"])
                assert home.is_relative_to(evidence), home
                only_required(home)
            assert bool(seen) == (kind == "correct"), (kind, seen)
    finally:
        os.environ.clear()
        os.environ.update(kept)


def media_environment(fx):
    module = load("media_check", "odin/media_playback/check.py")
    # The gate's status log and run directory belong to a fixture home, never to the Raven output directory.
    module.sterile_env = lambda repo, admitted, env, home, scratch=None: dict(env, HOME=str(home))
    odin = fx.base / "odin"
    odin.write_bytes(b"")
    tools = {"odin": str(odin), "quint": str(fx.quint)}
    lean = fx.base / "lean" / "bin" / "lean"
    lean.parent.mkdir(parents=True)
    lean.write_bytes(b"")
    lean.chmod(0o755)
    versions = {str(odin): "odin version dev-2026-12", str(fx.quint): quint_version(), str(lean): "Lean (version 4.36.0)"}
    kept = quint_evaluator.find, quint_evaluator.shutil.copy2
    looked, rotated = [], []

    def find(quint, env):
        looked.append(quint)
        return kept[0](quint, env)

    # The cache rotates as soon as the evaluator has been copied out of it.
    def copy_then_rotate(source, target, **options):
        done = kept[1](source, target, **options)
        cache = fx.base / "correct"
        if Path(source).is_relative_to(cache):
            cache.rename(fx.base / "rotated")
            rotated.append(Path(source))
        return done

    quint_evaluator.find, quint_evaluator.shutil.copy2 = find, copy_then_rotate
    try:
        for kind in (*BAD, "correct"):
            gate = module.Gate(fx.base / f"gate {kind}")
            raven = gate.home / "raven"
            raven.write_bytes(GOOD)
            raven.chmod(0o755)
            gate.env.update(HOME=str(fx.decoy_home), QUINT_HOME=str(fx.base / kind))
            asked = []

            def capture(argv, env=None):
                asked.append(argv)
                if argv[1] == "which":
                    return tools[argv[2]]
                return str(fx.base / "lean") if argv[1] == "where" else versions[argv[0]]

            def run_step(*args, **_):
                raise AssertionError(f"environment ran a step: {args}")

            gate.capture, gate.run_step = capture, run_step
            looked.clear()
            ready = gate.environment()
            assert len(looked) == 1, f"{kind}: {len(looked)} evaluator lookups"
            if kind in BAD:
                assert not ready and any("Rust evaluator" in str(f) for f in gate.failures), (kind, gate.failures)
                assert not any(a[-1] in ("version", "--version") for a in asked), (kind, asked)
                continue
            assert ready and not gate.failures, gate.failures
            source = fx.base.resolve() / "correct" / f"rust-evaluator-{RELEASE}" / "quint_evaluator"
            assert rotated == [source], rotated
            assert gate.facts["quint_evaluators"] == [str(source)], gate.facts["quint_evaluators"]
            home = Path(gate.env["QUINT_HOME"])
            assert home.is_relative_to(gate.scratch), home
            only_required(home)
    finally:
        quint_evaluator.find, quint_evaluator.shutil.copy2 = kept


if __name__ == "__main__":
    base = Path(sys.argv[1]).resolve()
    base.mkdir(parents=True, exist_ok=True)
    scratch = Path(tempfile.mkdtemp(prefix="evaluator.", dir=base))
    wanted = sys.argv[2:] or ["helper", "sprite_preflight", "video_environment", "region_commands",
                              "media_environment"]
    for index, name in enumerate(wanted):
        (scratch / name).mkdir()
        globals()[name](Fixtures(scratch / name))
        print("QUINT_EVALUATOR_OK", name)
