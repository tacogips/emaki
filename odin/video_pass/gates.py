"""Foreground checks for the video-pass verify node."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
VP = Path("odin/video_pass")
D = VP / "decisions"
RAVEN = Path(".raven/raven")
GROUPS = set("lean vectors quint replay debug speed deps native mutations editor".split())
FLAGS = ["-vet", "-strict-style", "-warnings-as-errors"]
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"


def digest(path):
    if path.is_symlink():
        return "link " + os.readlink(path)
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def fingerprint():
    def git(*args):
        return subprocess.check_output(["git", *args], timeout=90).decode()

    tools = {}
    for name in ("odin", "lean", "quint", sys.executable, str(RAVEN)):
        path = shutil.which(name)
        if not path:
            raise ValueError("missing tool " + name)
        tools[name] = [path, digest(Path(path).resolve(strict=True))]
    pins = git("submodule", "status", "--recursive")
    if any(not row.startswith(" ") for row in pins.splitlines()):
        raise ValueError("uninitialized or mismatched pin")
    for repo in ("vendor/gekko", "vendor/raven"):
        if git("-C", repo, "status", "--porcelain"):
            raise ValueError("dirty dependency " + repo)
    paths = git("ls-files", "-z", "--cached", "--others", "--exclude-standard",
                "--", "odin", "tests", "scripts", "mise.toml", ".gitmodules", DEPS)
    inputs = {p: digest(Path(p)) for p in sorted(paths.split("\0"))
              if p and not p.endswith(".md")}
    return dict(tools=tools, pins=pins, inputs=inputs)


def validate(status, output, expected, mutation=False):
    clean = re.sub(r"\x1b\[[0-9;]*m", "", output)
    if status or any(token not in clean for token in expected):
        raise ValueError(f"exit={status}, missing {[x for x in expected if x not in clean]}")
    if re.search(r"(?i)\b(skipped|inconclusive|timed out|panic|fatal error)\b", clean):
        raise ValueError("incomplete execution")
    if re.search(r"(?i)\b(?:DVTFilePathFSEvents|DVTDeveloperPaths):\s*Failed\b", clean):
        raise ValueError("native tool diagnostics")
    if not mutation and re.search(r"(?i)\[error\]|\bleaks=[1-9]|bad_frees=[1-9]|warning:|error:", clean):
        raise ValueError("unexpected diagnostics")


class Suite:
    def __init__(self, out):
        self.out = out
        self.logs = {}
        self.start = time.time_ns()

    def run(self, stage, args, *expected, **env):
        log = self.out / (stage + ".log")
        command = list(map(str, args))
        mode = "a" if stage in self.logs else "x"
        with log.open(mode) as stream:
            print(stage, command[:4], flush=True)
            print(command, env, file=stream, flush=True)
            try:
                p = subprocess.run(command, env={**os.environ, **env}, text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=900)
            except subprocess.TimeoutExpired as exc:
                print(exc.stdout, "timeout", file=stream)
                raise
            print(p.stdout, "exit", p.returncode, file=stream)
            validate(p.returncode, p.stdout, expected, stage == "mutations")
        self.logs[stage] = log.name

    def proofs(self):
        for name in ("Clip", "Conservation", "Publication", "Quarantine"):
            proof = D / (name + ".lean")
            self.run("lean", [RAVEN, "lean", "prove", proof], "axiom audit ok:",
                     RAVEN_LEAN_OUT=str(self.out), RAVEN_LEAN_OLEAN=str(self.out / "olean"))

    def model(self, name, runner, label, count):
        work = self.out / name
        work.mkdir()
        model = D / (name + ".qnt")
        self.run("quint", [RAVEN, "quint", "check", model])
        self.run("quint", ["quint", "test", model, "--match", "_run$", "--backend", "rust",
                           "--seed=17", "--out-itf", work / "{test}.itf.json"], f"{count} passing")
        traces = sorted(work.glob("*.itf.json"))
        if len(traces) != count:
            raise ValueError("wrong trace count")
        exe = work / "runner"
        self.run("replay", ["odin", "build", D / runner, "-vet", "-vet-packages:main",
                            "-show-timings", f"-out:{exe}"])
        def marker(n):
            return f"Replayed {n} traces ({label}) leaks=0 bad_frees=0"
        self.run("replay", [exe, *traces], marker(count))
        for seed in (17, 83, 211):
            self.run("replay", [RAVEN, "quint", "test", model, "safe", 100, 40, seed],
                     "No violation found", marker(100), RAVEN_RUNNER=str(D / runner))

    def tests(self, stage, pkg, count, speed=False, counters=True):
        setting = str(counters).lower()
        name = f"{stage}-{pkg.name}-{setting}"
        args = ["odin", "test", pkg, *FLAGS, "-o:speed" if speed else "-debug",
                "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                "-define:ODIN_TEST_TRACK_MEMORY=true", *([] if pkg == D else [
                    f"-define:VIDEO_SOURCE_COUNTERS={setting}", f"-define:PIXEL_BUFFER_COUNTERS={setting}"]), f"-out:{self.out / name}"]
        success = "The test was successful." if count == 1 else "All tests were successful."
        self.run(stage, args, f"Finished {count} " + ("test" if count == 1 else "tests") + " in ", success,
                 *([] if pkg == D else ["Metal API Validation Enabled"]), MTL_DEBUG_LAYER="1")

    def dependencies(self):
        for pkg, required, forbidden in (
            (D, [], ["vendor/gekko"]),
            ("odin/rich_editor", [], ["odin/media_playback", "odin/video_source", VP]),
            (VP / "editor", ["odin/rich_editor", "odin/rich_paint", "odin/media_playback",
                             "odin/video_source", "odin/media_playback/avfoundation"],
             ["vendor/gekko/gputest", "odin/media_playback/fixture_gen"]),
        ):
            args = [sys.executable, "-B", DEPS, pkg, "--forbid-tests-under", "odin"]
            for item in required:
                args.extend(["--require", item])
            for item in forbidden:
                args.extend(["--forbid", item])
            self.run("deps", args)

    def verify(self):
        before = fingerprint()
        self.proofs()
        self.tests("vectors", D, 18)
        self.model("disposition", "replay", "video_pass_disposition", 5)
        self.model("ownership", "ownership_replay", "video_ownership", 17)
        self.dependencies()
        self.run("deps", [sys.executable, "-B", "odin/video_source/verify_deps.py"],
                 "PASS 9 compiler closures")
        for speed in (False, True):
            for counters in (False, True):
                for pkg, count in ((D, 18), (VP, 6), (VP / "editor", 2)):
                    self.tests("speed" if speed else "debug", pkg, count, speed, counters)
        self.tests("native", VP, 6)
        self.tests("editor", VP / "editor", 2)
        for script, extra, names in (
            ("ownership", [self.out / "ownership"],
             "show_after_submit ready_skip transfer_failed_pending substitute_command"),
            ("native", [], "glyph_load_exterior controls_occluded negative_origin_uv failure_before_second"),
        ):
            self.run("mutations", [sys.executable, "-B", VP / (script + "_mutations.py"), *extra],
                     *(n + suffix + "\n0" for n in names.split() for suffix in ("-baseline", "-restored")), MTL_DEBUG_LAYER="1")
        self.dependencies()
        if before != fingerprint():
            raise ValueError("inputs changed during verification")
        self.publish(before)

    def publish(self, inputs):
        if set(self.logs) != GROUPS:
            raise ValueError("missing stages")
        seen = set()
        for name in self.logs.values():
            info = (self.out / name).lstat()
            if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or not info.st_size
                    or info.st_ino in seen or info.st_mtime_ns < self.start):
                raise ValueError("invalid log " + name)
            seen.add(info.st_ino)
        report = dict(complete=True, failures=[], skipped=[], stages=self.logs, **inputs)
        pending = self.out / ".pending"
        with pending.open("x") as stream:
            json.dump(report, stream, sort_keys=True)
        target = self.out / "manifest.json"
        if target.exists() or target.is_symlink():
            raise ValueError("unexpected manifest")
        pending.rename(target)


def verify(out):
    os.chdir(ROOT)
    root = subprocess.check_output(["python3", "-B", "scripts/odin_paths.py"], text=True).strip()
    with tempfile.TemporaryDirectory(prefix="run.", dir=root) as tmp:
        os.environ.update(TMPDIR=tmp, TMP=tmp, TEMP=tmp)
        Suite(out).verify()
