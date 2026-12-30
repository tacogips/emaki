#!/usr/bin/env python3
"""Executable controls for odin/media_playback/reader_guard.

Usage: python -B odin/media_playback/reader_guard/controls.py <fresh-evidence-directory>

Stages, all inside the supplied evidence directory:
  1. Lean vectors: compile proofs/ReaderGuard.lean to an olean, run an
     oracle enumerating every decide/callback row through the proved
     definitions, and feed the tagged rows to replay/ --vectors (exact
     unique coverage, nonzero failure on a tampered row; no checked-in table).
  2. Isolated mutations on a mirror copy: foreign admission, in-read
     cancellation ignored, missed release and a bypassed drain wait. Each mutant
     must compile, run, and fail its named guard test with the intended
     diagnostic (never a crash, compile error or timeout). Baseline and restored
     selections run one clean binary per package, built once and reused only
     while the mirror holds exactly the sources it was built from, those still
     match production and the binary still has its first bytes.

Prints READER_GUARD_CONTROLS_OK only after every stage passes.
"""

import hashlib
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.append(str(ROOT / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import clean_sources  # noqa: E402
PKG = "odin/media_playback/reader_guard"
# The mirrored source trees.
TREES = ("odin/media_playback", "odin/rich", "odin/document")
EVIDENCE: Path


class ControlError(RuntimeError):
    pass


def log_path(name):
    return EVIDENCE / (name + ".log")


def run(name, cmd, cwd=None, env=None):
    text = "$ " + " ".join(str(c) for c in cmd) + "\n"
    full_env = dict(os.environ)
    if env:
        full_env.update(env)
    try:
        proc = subprocess.run(
            [str(c) for c in cmd],
            cwd=str(cwd or ROOT),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=check_jobs.TIMEOUT,
            env=full_env,
        )
        out = proc.stdout or ""
        code = proc.returncode
    except subprocess.TimeoutExpired as exc:
        out = exc.stdout.decode() if isinstance(exc.stdout, bytes) else (exc.stdout or "")
        code = 124
    text += out + f"\nexit={code}\n"
    log_path(name).write_text(text, encoding="utf-8")
    print(f"stage {name}: exit={code} (log {log_path(name).name})", flush=True)
    return code, out


def expect(cond, msg):
    if not cond:
        raise ControlError(msg)


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def check_test_run(code, out, successful, label):
    summaries = [ln for ln in out.splitlines() if ln.startswith("Finished ")]
    expect(len(summaries) == 1, f"{label}: expected one Finished summary, got {summaries}")
    expect(summaries[0].startswith("Finished 1 test"), f"{label}: unexpected summary {summaries[0]!r}")
    if successful:
        expect(code == 0, f"{label}: expected exit 0, got {code}")
        expect(summaries[0].endswith("The test was successful."), f"{label}: {summaries[0]!r}")
    else:
        expect(code == 1, f"{label}: expected a failed test exit 1, got {code}")
        expect(summaries[0].endswith("The test failed."), f"{label}: {summaries[0]!r}")
        expect("panic" not in out.lower() and "sigsegv" not in out.lower(), f"{label}: mutant crashed: {out[-1000:]}")


ORACLE = r'''
import ReaderGuard

open ReaderGuard

def b2n (b : Bool) : Nat := if b then 1 else 0

def phaseIdx : Phase -> Nat
  | .ready => 0
  | .reading => 1
  | .closing => 2
  | .dead => 3

def opIdx : Op -> Nat
  | .enter => 0
  | .leave => 1
  | .emit => 2
  | .close => 3
  | .destroy => 4

def effIdx : Effect -> Nat
  | .reject => 0
  | .read => 1
  | .accept => 2
  | .discard => 3
  | .publish => 4
  | .drain => 5
  | .release => 6
  | .cancelRelease => 7

def handleIdx : Handle -> Nat
  | .live => 0
  | .signalled => 1
  | .released => 2

def main : IO Unit := do
  for p in [Phase.ready, Phase.reading, Phase.closing, Phase.dead] do
    for op in [Op.enter, Op.leave, Op.emit, Op.close, Op.destroy] do
      for ow in [false, true] do
        for st in [false, true] do
          for dr in [false, true] do
            for rn in [false, true] do
              let out := decide p op ow st dr rn
              IO.println s!"decide {phaseIdx p} {opIdx op} {b2n ow} {b2n st} {b2n dr} {b2n rn} {phaseIdx out.1} {effIdx out.2}"
  for h in [Handle.live, Handle.signalled, Handle.released] do
    for d in [false, true] do
      let out := callback h d
      IO.println s!"callback {handleIdx h} {b2n d} {handleIdx out.1} {b2n out.2}"
'''


def stage_vectors():
    olean = EVIDENCE / "olean"
    olean.mkdir()
    code, out = run(
        "lean-compile",
        ["mise", "exec", "--", "lean", "-o", str(olean / "ReaderGuard.olean"), f"{PKG}/proofs/ReaderGuard.lean"],
        env={"LEAN_PATH": str(olean)},
    )
    expect(code == 0, f"ReaderGuard.lean compile failed: {out[-2000:]}")
    oracle_dir = EVIDENCE / "oracle"
    oracle_dir.mkdir()
    oracle = oracle_dir / "Oracle.lean"
    oracle.write_text(ORACLE, encoding="utf-8")
    code, out = run(
        "lean-oracle",
        ["mise", "exec", "--", "lean", "--run", str(oracle)],
        env={"LEAN_PATH": str(olean)},
    )
    expect(code == 0, f"lean oracle failed: {out[-2000:]}")
    rows = [ln for ln in out.splitlines() if ln.strip()]
    expect(len(rows) == 326, f"oracle printed {len(rows)} rows, want 326")
    vectors = EVIDENCE / "vectors.txt"
    vectors.write_text("\n".join(rows) + "\n", encoding="utf-8")
    replay_bin = EVIDENCE / "reader-guard-replay"
    code, out = run(
        "replay-build",
        ["mise", "exec", "--", "odin", "build", f"{PKG}/replay", "-vet", f"-out:{replay_bin}"],
    )
    expect(code == 0, f"replay build failed: {out[-2000:]}")
    code, out = run("vectors-ok", [replay_bin, "--vectors", str(vectors)])
    expect(code == 0, f"vector replay failed: {out[-2000:]}")
    expect("VECTORS OK decisions=320 callbacks=6" in out, "vector replay did not confirm exact coverage")
    # A tampered row must be rejected with a mismatch, at nonzero exit.
    tampered_lines = list(rows)
    first = tampered_lines[0].split()
    first[-1] = str((int(first[-1]) + 1) % 8)
    tampered_lines[0] = " ".join(first)
    tampered = EVIDENCE / "vectors-tampered.txt"
    tampered.write_text("\n".join(tampered_lines) + "\n", encoding="utf-8")
    code, out = run("vectors-tampered", [replay_bin, "--vectors", str(tampered)])
    expect(code != 0, "tampered vectors unexpectedly passed")
    expect("MISMATCH" in out, f"tamper mismatch missing: {out[-1000:]}")
    return replay_bin


MUTATIONS = [
    (
        "foreign-admission", "odin/media_playback/avfoundation/provider.odin",
        "\t// owner (caution: never read phase/failed/eof unsynchronized here).\n\tif int(sync.current_thread_id()) != st.owner_tid {",
        "\t// owner (caution: never read phase/failed/eof unsynchronized here).\n\tif false && int(sync.current_thread_id()) != st.owner_tid {",
        "avfoundation.test_adapter_foreign_and_mismatched", "foreign next and close diagnosed",
    ),
    (
        "in-read-cancellation", "odin/media_playback/reader_guard.odin",
        "\tcase .Reading:\n\t\tif op == .Leave {",
        "\tcase .Reading:\n\t\tif op == .Close {return .Closing, .Drain}\n\t\tif op == .Leave {",
        "avfoundation.test_adapter_active_read_exclusion", "active read excludes teardown",
    ),
    (
        "missed-release", "odin/media_playback/avfoundation/provider.odin",
        "\t\t\tif drop {", "\t\t\tif drop && false {",
        "avfoundation.test_adapter_signal_release", "callback releases its cell reference",
    ),
    (
        "drain-wait-bypass", "odin/media_playback/cancel.odin",
        "\t\tif !busy {\n\t\t\tbreak\n\t\t}", "\t\tif !busy || true {\n\t\t\tbreak\n\t\t}",
        "reader_guard.test_inflight_unregister_waits_and_register_rejected",
        "unregister did not wait for the in-flight signal",
    ),
]

ADAPTER = "odin/media_playback/avfoundation"
# Defines of every guard test binary; the adapter suite also runs on one thread.
TEST_FLAGS = ["-vet", "-o:none", "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
CLEAN_FLAGS = {PKG: [], ADAPTER: ["-define:ODIN_TEST_THREADS=1", "-define:VIDEO_SOURCE_COUNTERS=false"]}


def odin_test(binary, qualified, package):
    """Build and run one selected test: the form of a mutant, which needs its own binary."""
    return [
        "mise", "exec", "--", "odin", "test", package, *TEST_FLAGS,
        f"-define:ODIN_TEST_NAMES={qualified}",
        f"-out:{binary}",
    ]


def build_clean(mirror, env):
    """Compile each package's unmutated test binary once.

    Returns path, digest and the snapshot of the sources per package."""
    try:
        sources = clean_sources.capture(mirror, ROOT, TREES)
    except clean_sources.SourcesDiffer as error:
        raise ControlError(f"first copy: {error}") from error
    clean = {}
    for package, flags in CLEAN_FLAGS.items():
        name = package.rsplit("/", 1)[1]
        binary = EVIDENCE / f"clean-{name}-test"
        code, out = run(f"clean-{name}-build", ["mise", "exec", "--", "odin", "build", package, "-build-mode:test",
                                                *TEST_FLAGS, *flags, f"-out:{binary}"], cwd=mirror, env=env)
        expect(code == 0, f"clean {name} build failed: {out[-2000:]}")
        clean[package] = binary, sha256(binary), sources
    return clean


def check_clean(mirror, clean, package, label):
    """The clean binary may run again only for the sources and bytes it was built from."""
    binary, digest, sources = clean[package]
    try:
        clean_sources.verify(mirror, ROOT, TREES, sources)
    except clean_sources.SourcesDiffer as error:
        raise ControlError(f"{label}: {error}") from error
    expect(sha256(binary) == digest, f"{label}: the clean binary changed")
    return binary


def stage_mutations(enabled=True):
    mirror = EVIDENCE / "mirror"
    (mirror / "odin").mkdir(parents=True)
    for tree in TREES:
        shutil.copytree(ROOT / tree, mirror / tree)
    (mirror / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    shutil.copyfile(ROOT / "mise.toml", mirror / "mise.toml")
    env = {"MISE_TRUSTED_CONFIG_PATHS": str(mirror)}
    # Detailed counters cover the non-nil cancelled copy in the real consumer.
    fixtures = EVIDENCE / "counter-fixtures"
    fixtures.mkdir()
    code, out = run("consumer-counters", ["mise", "exec", "--", "odin", "run", PKG + "/consumer", "-vet", "-define:VIDEO_SOURCE_COUNTERS=true", f"-out:{EVIDENCE / 'consumer-counters'}", "--", str(fixtures)])
    expect(code == 0 and out.count("READER_GUARD_CONSUMER_OK") == 1, "enabled-counter consumer failed")
    clean = build_clean(mirror, env)
    # The whole adapter suite: without counters on the clean binary, with them on its own build.
    code, out = run("adapter-tests-false", [check_clean(mirror, clean, ADAPTER, "adapter suite")], cwd=mirror, env=env)
    expect(code == 0 and "All tests were successful." in out, "adapter tests failed: false")
    code, out = run("adapter-tests-true", ["mise", "exec", "--", "odin", "test", ADAPTER, "-vet", "-define:ODIN_TEST_THREADS=1", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:VIDEO_SOURCE_COUNTERS=true", f"-out:{EVIDENCE / 'adapter-true'}"])
    expect(code == 0 and "All tests were successful." in out, "adapter tests failed: true")
    if not enabled:
        return
    for label, rel, anchor, replacement, test, diagnostic in MUTATIONS:
        prod = ROOT / rel
        copied = mirror / rel
        original = prod.read_bytes()
        text = original.decode("utf-8")
        expect(text.count(anchor) == 1, f"{label}: mutation anchor is not unique in {rel}")
        qualified = test
        package = PKG if test.startswith("reader_guard.") else ADAPTER
        binary = EVIDENCE / f"mut-{label}-test"
        selection = f"-tests:{qualified}"
        code, out = run(f"{label}-baseline", [check_clean(mirror, clean, package, f"{label} baseline"), selection], cwd=mirror, env=env)
        check_test_run(code, out, True, f"{label} baseline")
        try:
            copied.write_text(text.replace(anchor, replacement), encoding="utf-8")
            code, out = run(f"{label}-mutation", odin_test(binary, qualified, package), cwd=mirror, env=env)
        finally:
            copied.write_bytes(original)
        check_test_run(code, out, False, f"{label} mutation")
        expect(qualified in out, f"{label}: mutated run did not name {qualified}")
        expect(diagnostic in out, f"{label}: intended diagnostic missing ({diagnostic!r}): {out[-2000:]}")
        code, out = run(f"{label}-restored", [check_clean(mirror, clean, package, f"{label} restored"), selection], cwd=mirror, env=env)
        check_test_run(code, out, True, f"{label} restored")


def main():
    global EVIDENCE
    enabled = fault_controls.wanted("verify:reader-guard", [row[:3] for row in MUTATIONS])
    if len(sys.argv) != 2:
        print("usage: controls.py <fresh-evidence-directory>", file=sys.stderr)
        return 2
    EVIDENCE = Path(sys.argv[1]).resolve()
    if EVIDENCE.exists() and any(EVIDENCE.iterdir()):
        print(f"evidence directory must be fresh: {EVIDENCE}", file=sys.stderr)
        return 2
    EVIDENCE.mkdir(parents=True, exist_ok=True)
    try:
        stage_vectors()
        stage_mutations(enabled)
    except ControlError as exc:
        print(f"READER_GUARD_CONTROLS_FAILED: {exc}", file=sys.stderr)
        return 1
    print("READER_GUARD_CONTROLS_OK" if enabled else "READER_GUARD_CHECKS_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
