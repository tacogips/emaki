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

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "scripts"))
import check_modes  # noqa: E402

VP = Path("odin/video_pass")
D = VP / "decisions"
RAVEN = raven_home.raven()
GROUPS = set("lean vectors quint replay debug deps native mutations editor".split())
if check_modes.release():
    GROUPS.add("speed")
FLAGS = ["-vet", "-strict-style", "-warnings-as-errors"]
DEPS = ".agents/skills/odin-package-design/scripts/deps.py"


def digest(path):
    if path.is_symlink():
        return "link " + os.readlink(path)
    with path.open("rb") as stream:
        file_digest = getattr(hashlib, "file_digest", None)
        if file_digest is not None:
            return file_digest(stream, "sha256").hexdigest()
        hasher = hashlib.sha256()
        for chunk in iter(lambda: stream.read(65536), b""):
            hasher.update(chunk)
        return hasher.hexdigest()


def _submodule_head(repo):
    # Resolve a submodule HEAD without invoking git (workflow rule: no git
    # operations): read the gitdir pointer, HEAD, and the loose or packed ref.
    dotgit = repo / ".git"
    if dotgit.is_file():
        text = dotgit.read_text().strip()
        if not text.startswith("gitdir:"):
            raise ValueError("bad submodule gitdir " + str(repo))
        target = Path(text.split(":", 1)[1].strip())
        gitdir = target if target.is_absolute() else Path(os.path.normpath(repo / target))
    else:
        gitdir = dotgit
    head = (gitdir / "HEAD").read_text().strip()
    if head.startswith("ref:"):
        ref = head[4:].strip()
        loose = gitdir / ref
        if loose.is_file():
            return loose.read_text().strip()
        for line in (gitdir / "packed-refs").read_text().splitlines():
            if line.endswith(" " + ref):
                return line.split(" ", 1)[0]
        raise ValueError("unresolved submodule ref " + ref)
    return head


def fingerprint():
    # Pure filesystem fingerprint: no git subprocess. Submodule pins come
    # from .gitmodules plus each submodule's resolved HEAD, and the vendor
    # trees themselves are hashed so a dirty dependency changes the inputs.
    tools = {}
    for name in ("odin", "lean", "quint", sys.executable, str(RAVEN)):
        path = shutil.which(name)
        if not path:
            raise ValueError("missing tool " + name)
        tools[name] = [path, digest(Path(path).resolve(strict=True))]
    modules = Path(".gitmodules").read_text()
    repos = re.findall(r"(?m)^\s*path\s*=\s*(\S+)\s*$", modules)
    if not repos:
        raise ValueError("no submodules in .gitmodules")
    pins = []
    for repo in repos:
        head = _submodule_head(Path(repo))
        if not re.fullmatch(r"[0-9a-f]{40}", head):
            raise ValueError("uninitialized or mismatched pin " + repo)
        pins.append(repo + " " + head)
    input_paths = set()
    for root in ("odin", "tests", "scripts", "vendor/gekko", "vendor/raven"):
        for dirpath, dirnames, filenames in os.walk(root):
            keep = []
            for name in dirnames:
                if name == ".git":
                    continue
                full = Path(dirpath) / name
                if full.is_symlink():
                    input_paths.add(str(full))
                else:
                    keep.append(name)
            dirnames[:] = keep
            for name in filenames:
                input_paths.add(str(Path(dirpath) / name))
    # The reviewed contract and workflow are inputs to the checks as much as
    # the implementation is.  Omitting them lets a manifest attest to a
    # different design from the one that was actually verified.
    input_paths.update(("mise.toml", ".gitmodules", DEPS,
                        ".riela/workflows/video-pass/README.md", "AGENTS.md"))
    inputs = {p: digest(Path(p)) for p in sorted(input_paths)}
    return dict(tools=tools, pins="\n".join(pins), inputs=inputs)


def audit_raw_metal():
    """Forbid direct raw-Metal/platform-GPU imports in production sources
    of video_pass and rich_paint (transitively linked Gekko/AVFoundation
    libraries remain the only GPU route)."""
    pattern = re.compile(r"\bMTL[A-Z]\w*|CAMetalLayer|objc_msgSend|\bdlopen\b|\bdlsym\b")
    imports = re.compile(r"(?m)^\s*import\s+.*(?:Metal|MTL|QuartzCore)")
    bad = []
    for root in (VP, Path("odin/rich_paint")):
        for path in sorted(root.rglob("*.odin")):
            if path.name.endswith("_test.odin"):
                continue
            text = path.read_text()
            if pattern.search(text) or imports.search(text):
                bad.append(str(path))
    return bad


LINKED_ALLOWLIST = {
    "Metal", "QuartzCore", "CoreGraphics", "CoreText", "CoreFoundation",
    "Foundation", "AppKit", "AVFoundation", "CoreMedia", "CoreVideo",
    "IOSurface", "UniformTypeIdentifiers", "Accelerate", "CoreImage",
    "EventKit", "IOKit", "ColorSync", "ImageIO", "CoreServices",
    "libSystem.B.dylib", "libobjc.A.dylib", "libobjc.B.dylib",
    "libc++.1.dylib", "libc++abi.dylib",
}


def linked_bad(output):
    """Flag libraries outside the platform allowlist in `otool -L`
    output. Direct production imports stay behind Gekko/AVFoundation;
    anything else linked into the consumer/test binaries is drift."""
    bad = []
    for line in output.splitlines()[1:]:
        lib = line.strip().split(" (")[0].strip()
        if not lib or lib.endswith(":"):
            continue
        parts = lib.split("/")
        framework = next((p[:-len(".framework")] for p in parts
                          if p.endswith(".framework")), None)
        name = framework or parts[-1]
        if name in LINKED_ALLOWLIST or name.startswith(
                ("libSystem", "libobjc", "libc++", "libclang_rt")):
            continue
        bad.append(lib)
    return bad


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

    def tests(self, stage, pkg, count, speed=False, counters=True, names=None):
        setting = str(counters).lower()
        name = f"{stage}-{pkg.name}-{setting}"
        counter_defines = []
        if pkg != D:
            counter_defines.append(f"-define:PIXEL_BUFFER_COUNTERS={setting}")
            # Only closures that import video_source define its counter switch;
            # odin rejects unused defines.
            if pkg != Path("odin/rich_paint"):
                counter_defines.append(f"-define:VIDEO_SOURCE_COUNTERS={setting}")
        args = ["odin", "test", pkg, *FLAGS, "-o:speed" if speed else "-debug",  # check-modes: speed is True only in release
                "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                "-define:ODIN_TEST_TRACK_MEMORY=true", *counter_defines,
                *([f"-define:ODIN_TEST_NAMES={names}"] if names else []), "-keep-executable",
                f"-out:{self.out / name}"]
        success = "The test was successful." if count == 1 else "All tests were successful."
        self.run(stage, args, f"Finished {count} " + ("test" if count == 1 else "tests") + " in ", success,
                 *([] if pkg == D else ["Metal API Validation Enabled"]), MTL_DEBUG_LAYER="1")

    def dependencies(self, require_linked=False):
        bad = audit_raw_metal()
        if bad:
            raise ValueError("raw Metal audit failed: " + ", ".join(bad))
        self.run("deps", [sys.executable, "-B", str(Path(__file__).resolve()),
                          "--audit-raw-metal"], "raw-metal audit ok")
        self.run("deps", ["odin", "build", VP / "editor", *FLAGS, "-build-mode:object",
                          f"-out:{self.out / 'editor-object.o'}"])
        # Linked-library audit over the consumer test binaries kept by
        # tests() (-keep-executable). On the first pass they do not exist
        # yet; on the post-build pass require_linked makes a missing
        # binary a hard failure instead of silently skipping the audit.
        for name in [f"{stage}-editor-{counters}"
                     for stage in (*check_modes.select("debug", "speed"), "editor")
                     for counters in ("true", "false")]:
            binary = self.out / name
            if not binary.is_file():
                if require_linked:
                    raise ValueError("missing linked binary for audit: " + name)
                continue
            self.run("deps", ["otool", "-L", binary], name)
            linked = subprocess.check_output(["otool", "-L", str(binary)],
                                             text=True, timeout=120)
            bad = linked_bad(linked)
            if bad:
                raise ValueError("linked library audit failed: " + ", ".join(bad))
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
        if check_modes.release():
            self.tests("vectors", D, 18, speed=True)
        self.model("disposition", "replay", "video_pass_disposition", 5)
        self.model("ownership", "ownership_replay", "video_ownership", 17)
        self.dependencies()
        self.run("deps", [sys.executable, "-B", "odin/video_source/verify_deps.py"],
                 "PASS 9 compiler closures")
        check_count = max(1, len(re.findall(r"def test_", (VP / "test_check.py").read_text())))
        self.run("deps", [sys.executable, "-B", VP / "test_check.py", "-v"],
                 f"Ran {check_count} tests", "OK")
        for speed in check_modes.select(False, True):
            for counters in (False, True):
                for pkg, count in ((D, 18), (VP, 8), (VP / "editor", 3)):
                    self.tests("speed" if speed else "debug", pkg, count, speed, counters)  # check-modes: speed is True only in release
        self.tests("native", VP, 8)
        # The scoped-pass glyph scenario needs the main thread, so it runs
        # inline here in every selected build; the non-inline rich_paint suite can
        # only witness the off-main lazy rejection (see ordered_test.odin).
        for speed in check_modes.select(False, True):
            self.tests("native", Path("odin/rich_paint"), 1, speed=speed,
                       names="rich_paint.ordered_clipped_text_retains_pins_until_terminal")
        self.tests("editor", VP / "editor", 3)
        self.tests("editor", VP / "editor", 3, counters=False)
        for script, extra, names in (
            ("ownership", [self.out / "ownership"],
             "show_after_submit ready_skip transfer_failed_pending substitute_command"),
            ("native", [], "glyph_load_exterior controls_occluded negative_origin_uv failure_before_second"),
        ):
            self.run("mutations", [sys.executable, "-B", VP / (script + "_mutations.py"), *extra],
                     *(n + suffix + "\n0" for n in names.split() for suffix in ("-baseline", "-restored")), MTL_DEBUG_LAYER="1")
        self.dependencies(require_linked=True)
        if before != fingerprint():
            raise ValueError("inputs changed during verification")
        self.publish(before)

    def publish(self, inputs):
        if set(self.logs) != GROUPS:
            raise ValueError("missing stages")
        seen = set()
        for name in self.logs.values():
            if not isinstance(name, str) or not name or Path(name).name != name or name in (".", ".."):
                raise ValueError("invalid log " + str(name))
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


if __name__ == "__main__" and "--audit-raw-metal" in sys.argv:
    bad = audit_raw_metal()
    if bad:
        print("raw-metal audit failed:", ", ".join(bad))
        sys.exit(1)
    print("raw-metal audit ok")
    sys.exit(0)


def verify(out):
    os.chdir(ROOT)
    root = subprocess.check_output(["python3", "-B", "scripts/odin_paths.py"], text=True).strip()
    with tempfile.TemporaryDirectory(prefix="run.", dir=root) as tmp:
        os.environ.update(TMPDIR=tmp, TMP=tmp, TEMP=tmp)
        Suite(out).verify()
